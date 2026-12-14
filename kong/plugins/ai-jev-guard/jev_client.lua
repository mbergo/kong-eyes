local http = require "resty.http"
local cjson = require "cjson.safe"

local _M = {}

-- 429 rate limit, 529 overloaded, plus transient upstream 5xx.
local RETRYABLE_STATUS = {
  [429] = true,
  [500] = true,
  [502] = true,
  [503] = true,
  [504] = true,
  [529] = true,
}

local MIN_BACKOFF = 0.05   -- seconds
local MAX_BACKOFF = 5      -- seconds; also caps an upstream Retry-After

--- Delay before the next attempt. Retry-After comes from the network, so it is
-- clamped to [MIN_BACKOFF, MAX_BACKOFF]; garbage or negative values fall back
-- to exponential backoff.
function _M.retry_delay(attempt, res_headers)
  local delay = tonumber(res_headers and res_headers["Retry-After"])
  if not delay or delay ~= delay or delay < 0 then   -- nil, NaN or negative
    delay = 0.2 * (2 ^ attempt)
  end
  return math.max(MIN_BACKOFF, math.min(delay, MAX_BACKOFF))
end

local function post_once(conf, body, timeout_ms)
  local httpc = http.new()
  httpc:set_timeouts(timeout_ms, timeout_ms, timeout_ms)

  local headers = {
    ["Content-Type"] = "application/json",
    ["Accept"] = "application/json",
  }
  if conf.provider == "gemini" then
    headers["x-goog-api-key"] = conf.api_key
  else
    headers["Authorization"] = "Bearer " .. conf.api_key
  end
  if conf.long_context and conf.provider ~= "gemini" then
    headers["TypeSafe-Danger-Zone-Long-Context"] = "true"
  end

  return httpc:request_uri(conf.endpoint, {
    method = "POST",
    headers = headers,
    body = body,
    ssl_verify = true,
  })
end

--- Sends one System One request with all configured questions.
-- `timeout_ms` is the budget for the WHOLE call, retries and backoff included:
-- no attempt or sleep starts once the budget is spent.
-- @param conf plugin config (api_key, endpoint, model, timeout_ms, retries,
--             long_context, questions)
-- @param state string|table the state extracted from the request
-- @return answers, model, usage, latency_ms on success
-- @return nil, err, http_status on failure
--- Builds the request table for the configured decision service. TypeSafe
-- System One takes the screened content as `state`; the Gemini Decisions API
-- takes it as `input`, which must be text (a table state is sent as JSON).
function _M.build_request(conf, state)
  if conf.provider == "gemini" then
    local input = state
    if type(input) ~= "string" then
      input = cjson.encode(input)
    end
    return { model = conf.model, input = input, questions = conf.questions }
  end
  return { model = conf.model, state = state, questions = conf.questions }
end

function _M.ask(conf, state)
  local body, err = cjson.encode(_M.build_request(conf, state))
  if not body then
    return nil, "failed to encode Jev request: " .. tostring(err)
  end

  ngx.update_time()
  local started = ngx.now()
  local deadline = started + (conf.timeout_ms or 2000) / 1000
  local max_attempts = 1 + (conf.retries or 0)
  local res, rerr

  for attempt = 0, max_attempts - 1 do
    ngx.update_time()
    local remaining_ms = math.floor((deadline - ngx.now()) * 1000)
    if remaining_ms <= 0 then
      rerr = rerr or "timeout budget exhausted"
      break
    end

    res, rerr = post_once(conf, body, remaining_ms)
    if res and res.status == 200 then
      local decoded, derr = cjson.decode(res.body or "")
      if type(decoded) ~= "table" or type(decoded.answers) ~= "table" then
        return nil, "invalid Jev response: " .. tostring(derr or "missing answers"), 200
      end
      ngx.update_time()
      return decoded.answers, decoded.model, decoded.usage,
             math.floor((ngx.now() - started) * 1000)
    end

    -- transport errors (res == nil) and transient statuses are retried
    local retryable = res == nil or RETRYABLE_STATUS[res.status] == true
    if not retryable or attempt == max_attempts - 1 then
      break
    end

    local delay = _M.retry_delay(attempt, res and res.headers)
    ngx.update_time()
    if ngx.now() + delay >= deadline then
      break    -- sleeping would blow the budget; stop here
    end
    ngx.sleep(delay)
  end

  if not res then
    return nil, "Jev request failed: " .. tostring(rerr)
  end
  return nil, "Jev responded with status " .. tostring(res.status), res.status
end

return _M
