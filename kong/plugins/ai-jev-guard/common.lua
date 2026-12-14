-- Helpers shared by ai-jev-guard (request side) and ai-jev-guard-response.

local _M = {}


--- Returns a header-safe scalar for a Jev answer, or nil.
-- Only plain numbers/strings are used; anything else (tables, booleans from a
-- malformed response) is dropped. Control characters are stripped so a value
-- can never smuggle extra header lines.
function _M.scalar_answer(answer)
  if type(answer) ~= "table" then
    return nil
  end
  local v = answer.noul
  if v == nil then v = answer.score end
  if v == nil then v = answer.choice end
  local t = type(v)
  if t ~= "number" and t ~= "string" then
    return nil
  end
  local s = tostring(v):gsub("[%c]", "")
  if s == "" then
    return nil
  end
  return s:sub(1, 256)
end


--- Removes client-supplied headers that this plugin owns, so an upstream can
-- trust them: every header starting with `prefix` plus any custom `route`
-- rule headers. Called before anything else in `access`, so it also runs when
-- the plugin fails open.
function _M.strip_owned_headers(prefix, rules)
  local lprefix = prefix and prefix:lower()
  if lprefix and lprefix ~= "" then
    for name in pairs(kong.request.get_headers(200)) do
      if name:sub(1, #lprefix) == lprefix then
        kong.service.request.clear_header(name)
      end
    end
  end
  for _, rule in ipairs(rules or {}) do
    if rule.action == "route" and rule.header then
      kong.service.request.clear_header(rule.header)
    end
  end
end


--- Records Jev call metadata for log plugins (model, usage, latency).
function _M.log_call(key, model, usage, latency_ms)
  kong.log.set_serialize_value(key, {
    model = model,
    usage = usage,
    latency_ms = latency_ms,
  })
end


--- Decision-service failure (Jev unreachable, 401, 5xx, bad answer...).
-- fail_mode=closed -> 503; open -> let the request through.
function _M.fail(conf, plugin_name, why)
  kong.log.set_serialize_value("ai_jev_guard.error", why)
  kong.log.err(plugin_name, ": ", why)
  if conf.fail_mode == "closed" then
    return kong.response.exit(503, {
      message = "ai-jev-guard: decision service unavailable",
    })
  end
end


--- Builds the jev_client config from a plugin config.
function _M.client_conf(conf)
  return {
    provider = conf.provider,
    api_key = conf.api_key,
    endpoint = conf.endpoint,
    model = conf.model,
    timeout_ms = conf.timeout_ms,
    retries = conf.retries,
    long_context = conf.long_context,
    questions = conf.questions,
  }
end


return _M
