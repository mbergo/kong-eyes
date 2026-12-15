local jev_client = require "kong.plugins.ai-jev-guard.jev_client"
local state_mod  = require "kong.plugins.ai-jev-guard.state"
local rules_mod  = require "kong.plugins.ai-jev-guard.rules"
local common     = require "kong.plugins.ai-jev-guard.common"


local NAME = "ai-jev-guard"

local plugin = {
  PRIORITY = 776,
  VERSION = "0.1.0",
}


local BODYLESS_METHODS = { GET = true, HEAD = true, OPTIONS = true }


-- A GET/HEAD/OPTIONS without a body (CORS preflight, health checks) carries no
-- prompt to screen. A body on those methods is still screened.
local function nothing_to_screen()
  if not BODYLESS_METHODS[kong.request.get_method()] then
    return false
  end
  local cl = tonumber(kong.request.get_header("Content-Length"))
  return (cl == nil or cl == 0)
     and kong.request.get_header("Transfer-Encoding") == nil
end


local function set_upstream_headers(prefix, answers)
  if not prefix then
    return
  end
  for name, answer in pairs(answers) do
    local value = common.scalar_answer(answer)
    if value then
      kong.service.request.set_header(prefix .. name, value)
    end
  end
end


function plugin:access(conf)
  local prefix = conf.headers and conf.headers.upstream_prefix

  -- Never forward client-supplied X-Jev-* / route headers: upstreams must be
  -- able to trust them. Done first so it also applies when failing open.
  common.strip_owned_headers(prefix, conf.rules)

  if nothing_to_screen() then
    return
  end

  local st, serr, kind = state_mod.extract(conf.state)
  if st == nil then
    kong.log.set_serialize_value("ai_jev_guard.error", serr)
    if kind == state_mod.TOO_LARGE then
      -- Client's doing: never let an oversized body bypass screening.
      kong.log.info(NAME, ": ", serr)
      return kong.response.exit(413, {
        message = "ai-jev-guard: request body too large to screen",
      })
    end
    -- Malformed / empty / no content: a client error, not an outage.
    kong.log.warn(NAME, ": ", serr)
    if conf.fail_mode == "closed" then
      return kong.response.exit(400, {
        message = "ai-jev-guard: request could not be screened",
      })
    end
    return
  end

  local answers, model, usage, latency_ms = jev_client.ask(common.client_conf(conf), st)
  if not answers then
    return common.fail(conf, NAME, tostring(model))   -- 2nd value is the error
  end
  common.log_call("ai_jev_guard.jev", model, usage, latency_ms)

  kong.ctx.plugin.answers = answers
  if conf.log_answers then
    kong.log.set_serialize_value("ai_jev_guard.answers", answers)
  end

  local rule = rules_mod.evaluate(answers, conf.rules)

  if rule then
    kong.log.set_serialize_value("ai_jev_guard.rule", {
      action = rule.action,
      question = rule.when and rule.when.question,
    })

    if rule.action == "tag" then
      -- Alert only: the request goes on, and the detection is announced to guardrail-observer through the
      -- ctx-events contract (ngx.ctx.guardrail_events), so a let-through that raised a flag can be told
      -- from a clean pass.
      local question = rule.when and rule.when.question
      ngx.update_time()
      local evs = ngx.ctx.guardrail_events or {}
      evs[#evs + 1] = {
        guardrail = NAME, stage = "input", verdict = "detect", mode = "detect", action = "none",
        ts_ms = math.floor(ngx.now() * 1000),
        reason = "flagged by " .. tostring(question) .. " and let through (alert only)",
        evidence = { question = question },
      }
      ngx.ctx.guardrail_events = evs
    end

    if rule.action == "block" then
      return kong.response.exit(rule.status or 400, {
        message = rule.message or "blocked by ai-jev-guard",
      })
    end

    if rule.action == "route" then
      local value = common.scalar_answer(answers[rule.when and rule.when.question])
      if value then
        kong.service.request.set_header(
          rule.header or ((prefix or "X-Jev-") .. "Route"), value)
      end
    end
  end

  set_upstream_headers(prefix, answers)
end


-- NOTE: deliberately no `response` handler here. In Kong 3.x the mere presence
-- of `handler.response` makes the plugins iterator set ctx.buffered_proxying for
-- every request the plugin runs on (runloop/plugins_iterator.lua:398), which
-- buffers the whole upstream body and breaks SSE streaming. Upstream-response
-- inspection lives in the separate `ai-jev-guard-response` plugin.
function plugin:header_filter(conf)
  local answers = kong.ctx.plugin.answers
  if answers and conf.headers and conf.headers.expose_to_client then
    local prefix = conf.headers.upstream_prefix or "X-Jev-"
    for name, answer in pairs(answers) do
      local value = common.scalar_answer(answer)
      if value then
        kong.response.set_header(prefix .. name, value)
      end
    end
  end
end


return plugin
