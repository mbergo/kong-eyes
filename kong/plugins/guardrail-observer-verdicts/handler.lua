-- guardrail-observer-verdicts: one explicit record per guardrail per request.
--
-- Vendor guardrails do not say what they decided, so the evaluator only saw "unknown" for them. This
-- plugin works the decision out from where the request went, using the probe trail that
-- guardrail-observer (790) and the gro-probe-<n> plugins leave in ngx.ctx (docs/probes.md):
--
--   input guardrail                                          verdict
--   the marker below it ran                                  allow     (it let the request through)
--   ... and the request body changed across it               detect    action=transform (it rewrote the prompt)
--   ... after about its own timeout                          allow     evidence.suspected_fail_open
--   the request stopped in its gap, alone, with a 4xx        deny      action=block
--   the request stopped in its gap, alone, with a 5xx        error     (it failed; not a decision)
--   the request stopped in a gap it shares                   unknown   evidence.candidates
--   the request stopped before reaching it                   not_run
--   not enabled on this route                                (no record)
--
--   output guardrail
--   the response is the same above and below it              allow
--   the response changed across it                           detect    action=transform
--   the request never reached the model                      not_run
--
-- Records are appended to ngx.ctx.guardrail_events (the ctx-events contract, docs/adapters.md), which the
-- head plugin copies into the event in its log phase. Nothing is sent from here and nothing is changed:
-- no header, no body, no routing. A guardrail that announces its own decision is left alone.
--
-- Phases:
--   header_filter  input guardrails (access is over, so the trail is complete; runs on blocked requests too)
--   body_filter    the category/code a guardrail gave when it blocked; output guardrails at end of body
--
-- A position is evidence of what happened to the request, not of whether that was right. Whether a block
-- was an overcatch or a pass was a slip is decided by the evaluator against labels (docs/verdicts.md).

local cjson = require "cjson.safe"

local ngx = ngx
local kong = kong

local plugin = {
  PRIORITY = 4,       -- below every guardrail, the probes and the tail (5): last to look at each phase
  VERSION = "0.1.0",
}

local ADAPTER = "trail-position@1"
local PROVENANCE = "probe-trail"
local HEAD_PRIORITY, TAIL_PRIORITY = 790, 5
local FAIL_OPEN_RATIO = 0.9
local MAX_REASON_VALUE = 120

local function now_ms()
  ngx.update_time()
  return math.floor(ngx.now() * 1000)
end

local handler_cache = {}
local function handler_of(name)
  local h = handler_cache[name]
  if h == nil then
    local ok, mod = pcall(require, "kong.plugins." .. name .. ".handler")
    h = ok and type(mod) == "table" and mod or false
    handler_cache[name] = h
  end
  return h or nil
end

local function is_probe(name)
  return name:sub(1, 10) == "gro-probe-"
end

local function is_ours(name)
  return name:sub(1, 18) == "guardrail-observer" or is_probe(name)
end

---------------------------------------------------------------------------
-- pure helpers (no Kong API): unit-tested in spec/guardrail-observer-verdicts
---------------------------------------------------------------------------
local M = {}

-- Enabled plugins on the route, each with its priority and the phases it implements.
-- `configured` is what guardrail-observer's trace.configured_plugins returns. nil when it is not usable.
function M.route_plugins(configured, handler_lookup)
  if type(configured) ~= "table" or type(configured.plugins) ~= "table" or configured.error then
    return nil
  end
  handler_lookup = handler_lookup or handler_of
  local out, seen = {}, {}
  for _, p in ipairs(configured.plugins) do
    if p.enabled and p.name and not seen[p.name] then
      seen[p.name] = true
      local h = handler_lookup(p.name)
      out[#out + 1] = {
        name = p.name,
        priority = h and h.PRIORITY or nil,
        access = h ~= nil and type(h.access) == "function",
        response = h ~= nil and (type(h.header_filter) == "function" or type(h.body_filter) == "function"),
        probe = is_probe(p.name),
        ours = is_ours(p.name),
      }
    end
  end
  return out
end

local function find_plugin(plugins, name)
  for _, p in ipairs(plugins) do
    if p.name == name then return p end
  end
end

-- names of third-party plugins with lo < priority < hi that implement `phase` ("access" | "response")
local function others_between(plugins, hi, lo, phase, except)
  local out = {}
  for _, p in ipairs(plugins) do
    if not p.ours and p.name ~= except and p[phase] and p.priority and p.priority < hi and p.priority > lo then
      out[#out + 1] = p
    end
  end
  table.sort(out, function(a, b) return a.priority > b.priority end)
  local names = {}
  for i, p in ipairs(out) do names[i] = p.name end
  return names
end

local function neighbours(marks, pg)
  local upper, lower
  for _, e in ipairs(marks) do
    if e.p > pg and (not upper or e.p < upper.p) then upper = e end
    if e.p < pg and (not lower or e.p > lower.p) then lower = e end
  end
  return upper, lower
end

local function new_record(g, pg)
  return {
    guardrail = g.name, stage = g.stage or "input", mode = g.mode or "block",
    adapter = ADAPTER, provenance = PROVENANCE,
    evidence = { priority = pg },
  }
end

local function unknown(rec, reason)
  rec.verdict, rec.reason = "unknown", reason
  return rec
end

-- g      one entry of config.guardrails
-- trail  ngx.ctx.gro_trail: markers that ran in access, { p = priority, t = ms, n = body bytes, h = body hash }
-- st     { plugins = M.route_plugins(), exit = bool, status = int, header_ms = ms }
-- Returns a record, or nil when the guardrail is not enabled on this route.
function M.input_verdict(g, trail, st)
  local plugins = st.plugins
  local me = plugins and find_plugin(plugins, g.name)
  if plugins and not me then
    return nil
  end
  local pg = g.priority or (me and me.priority)
  local rec = new_record(g, pg)
  local ev = rec.evidence
  if not plugins then
    return unknown(rec, "the route's plugin list was not available, so a position cannot be read as a decision")
  end
  if not pg then
    return unknown(rec, "priority of this plugin could not be read: set guardrails[].priority")
  end
  local upper, lower = neighbours(trail, pg)
  if not upper then
    return unknown(rec, "runs above the head plugin, outside the observed stretch")
  end
  ev.from = upper.p

  if lower then
    -- the request got past this guardrail
    local shared = others_between(plugins, upper.p, lower.p, "access", g.name)
    local alone = #shared == 0
    ev.to, ev.ms = lower.p, lower.t - upper.t
    if not alone then ev.shared_with = shared end
    if g.timeout_ms and alone and ev.ms >= FAIL_OPEN_RATIO * g.timeout_ms then
      ev.suspected_fail_open, ev.timeout_ms = true, g.timeout_ms
    end
    if alone and upper.h and lower.h and upper.h ~= lower.h then
      rec.verdict, rec.action, rec.enforced_by, rec.confidence = "detect", "transform", g.name, "medium"
      rec.reason = "the request body changed while crossing this guardrail"
      if upper.n and lower.n then ev.bytes_delta = lower.n - upper.n end
    elseif rec.mode == "detect" then
      unknown(rec, "detect-only guardrail: letting the request through says nothing about what it decided")
    elseif ev.suspected_fail_open then
      rec.verdict, rec.action, rec.confidence = "allow", "none", "low"
      rec.reason = "let through after about its timeout: it may have failed open instead of deciding"
    elseif not (upper.h and lower.h) then
      -- it let the request through, but with no hash on one side (body over the hash limit, hashing off)
      -- nobody checked that it left the body alone
      rec.verdict, rec.action, rec.confidence = "allow", "none", "medium"
      rec.reason = "the marker below this guardrail ran; the body could not be compared, so a rewrite is not ruled out"
      ev.body_unverified = true
    else
      rec.verdict, rec.action, rec.confidence = "allow", "none", "high"
      rec.reason = "the marker below this guardrail ran"
    end
    return rec
  end

  if not st.exit then
    return unknown(rec, "no marker ran below this guardrail: generate a probe under it (scripts/gen-probes.sh)")
  end

  -- the request was stopped. `upper` is the last marker that ran; the highest probe below it that did
  -- not run closes the gap the request stopped in.
  local ran = {}
  for _, e in ipairs(trail) do ran[e.p] = true end
  local lo = -math.huge
  for _, p in ipairs(plugins) do
    if p.probe and p.priority and p.priority < upper.p and p.priority > lo and not ran[p.priority] then
      lo = p.priority
    end
  end
  ev.status = st.status
  if lo ~= -math.huge then ev.to = lo end
  local cands = others_between(plugins, upper.p, lo, "access")
  if pg < lo then
    rec.verdict = "not_run"
    rec.reason = "the request was stopped before reaching this guardrail"
    ev.stopped_in = cands
    return rec
  end
  local listed = false
  for _, n in ipairs(cands) do listed = listed or n == g.name end
  if not listed then cands[#cands + 1] = g.name end
  if #cands > 1 then
    ev.candidates = cands
    return unknown(rec, "the request stopped in a gap this guardrail shares with other plugins: put a probe between them")
  end
  rec.status, rec.action, rec.enforced_by, rec.confidence = st.status, "block", g.name, "high"
  if st.header_ms then ev.ms = st.header_ms - upper.t end
  if st.status and st.status >= 500 then
    rec.verdict = "error"
    rec.reason = "the request stopped at this guardrail with a " .. st.status .. ": a failure, not a decision"
  else
    rec.verdict = "deny"
    rec.reason = "the request stopped at this guardrail: it is the only plugin between the last marker that ran and the first that did not"
  end
  return rec
end

-- marks: response-side positions, { p = priority, bytes = n, chunks = n, sha256 = hex|nil }
function M.output_verdict(g, marks, st)
  local plugins = st.plugins
  local me = plugins and find_plugin(plugins, g.name)
  if plugins and not me then
    return nil
  end
  local pg = g.priority or (me and me.priority)
  local rec = new_record(g, pg)
  local ev = rec.evidence
  if not plugins then
    return unknown(rec, "the route's plugin list was not available, so a position cannot be read as a decision")
  end
  if not pg then
    return unknown(rec, "priority of this plugin could not be read: set guardrails[].priority")
  end
  if st.exit then
    rec.verdict = "not_run"
    rec.reason = "the request was stopped inside the gateway, so there was no model answer to judge"
    return rec
  end
  local upper, lower = neighbours(marks, pg)
  if not upper or not lower then
    return unknown(rec, "needs a marker on both sides of this guardrail on the response path")
  end
  ev.from, ev.to = upper.p, lower.p
  local shared = others_between(plugins, upper.p, lower.p, "response", g.name)
  if #shared > 0 then
    ev.shared_with = shared
    return unknown(rec, "shares its stretch of the response path with other plugins: put a probe between them")
  end
  ev.bytes_before, ev.bytes_after = upper.bytes, lower.bytes
  local changed
  if upper.sha256 and lower.sha256 then
    ev.compared, changed = "sha256", upper.sha256 ~= lower.sha256
  else
    ev.compared, changed = "bytes", (upper.bytes or 0) ~= (lower.bytes or 0)
  end
  if changed then
    rec.verdict, rec.action, rec.enforced_by, rec.confidence = "detect", "transform", g.name, "medium"
    rec.reason = "the response changed while crossing this guardrail"
  elseif rec.mode == "detect" then
    unknown(rec, "detect-only guardrail: an untouched response says nothing about what it decided")
  else
    rec.verdict, rec.action = "allow", "none"
    rec.confidence = ev.compared == "sha256" and "high" or "medium"
    rec.reason = "the response is the same above and below this guardrail"
  end
  return rec
end

-- Scalars found at the dotted `paths` of a JSON document, each cut to a short length. nil when nothing matches.
function M.block_reason(body, paths)
  if type(body) ~= "string" or body == "" then return nil end
  local doc = cjson.decode(body)
  if type(doc) ~= "table" then return nil end
  local out, n = {}, 0
  for _, path in ipairs(paths or {}) do
    local v = doc
    for key in path:gmatch("[^%.]+") do
      if type(v) ~= "table" then v = nil break end
      v = v[key]
    end
    local tv = type(v)
    if tv == "string" or tv == "number" or tv == "boolean" then
      out[path] = tostring(v):sub(1, MAX_REASON_VALUE)
      n = n + 1
    end
  end
  return n > 0 and out or nil
end

plugin._M = M

---------------------------------------------------------------------------
-- Kong side
---------------------------------------------------------------------------
local function load_route_plugins(conf, gro)
  -- the head plugin already keeps the route's plugin list in kong.cache; same key, same loader
  local ok, trace = pcall(require, "kong.plugins.guardrail-observer.trace")
  if not ok then return nil end
  local ok2, configured = pcall(trace.configured_plugins, { config_cache_ttl = conf.config_cache_ttl },
                                gro._route_id, gro._service_id, gro._consumer_id)
  if not ok2 then return nil end
  return M.route_plugins(configured)
end

local function self_reported(ctx)
  local set = {}
  local evs = ctx.guardrail_events
  if type(evs) == "table" then
    for _, ev in ipairs(evs) do
      if type(ev) == "table" and ev.guardrail then
        set[tostring(ev.guardrail) .. "|" .. tostring(ev.stage)] = true
      end
    end
  end
  return set
end

local function push(ctx, rec)
  rec.ts_ms = now_ms()
  local evs = ctx.guardrail_events
  if type(evs) ~= "table" then
    evs = {}
    ctx.guardrail_events = evs
  end
  evs[#evs + 1] = rec
end

function plugin:header_filter(conf)
  local ctx = ngx.ctx
  local trail, gro = ctx.gro_trail, ctx.gro
  if type(trail) ~= "table" or #trail == 0 or type(gro) ~= "table" then
    return                                   -- head plugin not on this request: stay silent
  end
  local st = {
    plugins = load_route_plugins(conf, gro),
    exit = kong.response.get_source() == "exit",
    status = kong.response.get_status(),
    header_ms = now_ms(),
  }
  local reported = conf.skip_self_reported and self_reported(ctx) or {}
  for _, g in ipairs(conf.guardrails) do
    if g.stage ~= "output" and not reported[g.name .. "|input"] then
      local rec = M.input_verdict(g, trail, st)
      if rec then
        if rec.verdict == "deny" or rec.verdict == "error" then
          st.block_rec = rec
          for _, h in ipairs(conf.block_reason_headers or {}) do
            local v = kong.response.get_header(h)
            if v then
              rec.evidence.block_headers = rec.evidence.block_headers or {}
              rec.evidence.block_headers[h] = tostring(v):sub(1, MAX_REASON_VALUE)
            end
          end
        end
        push(ctx, rec)
      end
    end
  end
  ctx.gro_verdicts = st
end

local function response_marks(ctx, gro)
  local marks = {}
  if type(gro.stream) == "table" then
    -- the head's hash is still open (it closes it in log), so this position is compared by size
    marks[#marks + 1] = { p = HEAD_PRIORITY, bytes = gro.stream.bytes, chunks = gro.stream.chunks }
  end
  if type(ctx.gro_rtrail) == "table" then
    for _, s in ipairs(ctx.gro_rtrail) do
      marks[#marks + 1] = { p = s.p, bytes = s.bytes, chunks = s.chunks, sha256 = s.sha256 }
    end
  end
  if type(ctx.gro_tail) == "table" then
    local s = ctx.gro_tail
    marks[#marks + 1] = { p = TAIL_PRIORITY, bytes = s.bytes, chunks = s.chunks, sha256 = s.sha256 }
  end
  return marks
end

function plugin:body_filter(conf)
  local ctx = ngx.ctx
  local st = ctx.gro_verdicts
  if not st or st.done then return end
  local chunk, eof = ngx.arg[1], ngx.arg[2]

  if st.block_rec and conf.capture_block_reason and chunk and #chunk > 0 and not st.body_too_long then
    st.body_bytes = (st.body_bytes or 0) + #chunk
    if st.body_bytes > conf.max_block_body_bytes then
      st.body_too_long, st.body_parts = true, nil
    else
      st.body_parts = st.body_parts or {}
      st.body_parts[#st.body_parts + 1] = chunk
    end
  end
  if not eof then return end
  st.done = true

  if st.block_rec and st.body_parts then
    local ok, reason = pcall(M.block_reason, table.concat(st.body_parts), conf.block_reason_fields)
    if ok and reason then st.block_rec.evidence.block_reason = reason end
    st.body_parts = nil
  end

  local gro = ctx.gro
  if type(gro) ~= "table" then return end
  local reported = conf.skip_self_reported and self_reported(ctx) or {}
  local marks
  for _, g in ipairs(conf.guardrails) do
    if g.stage == "output" and not reported[g.name .. "|output"] then
      marks = marks or response_marks(ctx, gro)
      local ok, rec = pcall(M.output_verdict, g, marks, st)
      if ok and rec then push(ctx, rec) end
    end
  end
end

return plugin
