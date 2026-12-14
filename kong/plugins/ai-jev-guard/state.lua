local cjson = require "cjson.safe"

local _M = {}

local function json_path_get(root, path)
  local node = root
  for key in (path or ""):gmatch("[^%.]+") do
    if type(node) ~= "table" then
      return nil
    end
    node = node[key]
  end
  return node
end

local function openai_last_user_content(messages)
  for i = #messages, 1, -1 do
    local msg = messages[i]
    if type(msg) == "table" and msg.role == "user" then
      return msg.content
    end
  end
  return nil
end

local function is_empty(state)
  if state == nil then
    return true
  end
  if type(state) == "string" then
    return state == ""
  end
  if type(state) == "table" then
    return next(state) == nil
  end
  return false
end

local function openai_choice_contents(body)
  local choices = body.choices
  if type(choices) ~= "table" then
    return nil, "body has no choices array"
  end
  local contents = {}
  for _, choice in ipairs(choices) do
    if type(choice) == "table"
       and type(choice.message) == "table"
       and not is_empty(choice.message.content) then
      contents[#contents + 1] = choice.message.content
    end
  end
  if #contents == 0 then
    return nil, "no message content in choices"
  end
  if #contents == 1 then
    return contents[1]
  end
  return contents
end

local function extract_from_table(body, source, json_path)
  if source == "json_path" then
    local value = json_path_get(body, json_path)
    if is_empty(value) then
      return nil, "json_path produced no state: " .. tostring(json_path)
    end
    return value
  end

  if source == "openai_choice_content" then
    return openai_choice_contents(body)
  end

  local messages = body.messages
  if type(messages) ~= "table" then
    return nil, "body has no messages array"
  end

  if source == "openai_messages" then
    return messages
  end

  local content = openai_last_user_content(messages)
  if is_empty(content) then
    return nil, "no user message content in body"
  end
  return content
end

-- Error kinds returned as the 3rd value of extract():
--   "too_large" - body exceeds max_bytes (client's fault -> 413, never bypassed)
--   "client"    - body empty / not JSON / no usable content (client's fault)
_M.TOO_LARGE = "too_large"
_M.CLIENT = "client"

--- Reads the raw request body and enforces max_bytes on EVERY body, whether
-- nginx kept it in memory or spooled it to disk.
local function read_body(max_bytes)
  local cl = tonumber(kong.request.get_header("Content-Length"))
  if max_bytes and cl and cl > max_bytes then
    return nil, ("request body too large: %d > %d"):format(cl, max_bytes), _M.TOO_LARGE
  end

  local raw, err = kong.request.get_raw_body(max_bytes)
  if raw == nil then
    if err and err:find("too big", 1, true) then
      return nil, err, _M.TOO_LARGE
    end
    return nil, "unreadable request body: " .. tostring(err), _M.CLIENT
  end
  if max_bytes and #raw > max_bytes then
    return nil, ("request body too large: %d > %d"):format(#raw, max_bytes), _M.TOO_LARGE
  end
  return raw
end

--- Extracts the Jev `state` from the current request per conf.state.source.
-- @param conf_state the conf.state record (source, json_path, max_bytes)
-- @return state string|table
-- @return nil, err, kind (kind is _M.TOO_LARGE or _M.CLIENT)
function _M.extract(conf_state)
  local source = conf_state and conf_state.source or "openai_last_user"
  local max_bytes = conf_state and conf_state.max_bytes

  local raw, rerr, kind = read_body(max_bytes)
  if raw == nil then
    return nil, rerr, kind
  end
  if is_empty(raw) then
    return nil, "empty request body", _M.CLIENT
  end

  if source == "raw_body" then
    return raw
  end

  local body, derr = cjson.decode(raw)
  if type(body) ~= "table" then
    return nil, "request body is not a JSON object: " .. tostring(derr), _M.CLIENT
  end

  local st, eerr = extract_from_table(body, source, conf_state.json_path)
  if st == nil then
    return nil, "request " .. tostring(eerr), _M.CLIENT
  end
  return st
end

--- Extracts the Jev `state` from a buffered upstream response body.
-- @param conf the ai-jev-guard-response config (state_source, json_path)
-- @param raw the raw response body string (already decompressed)
-- @return state string|table, or nil + err
function _M.extract_response(conf, raw)
  local source = conf and conf.state_source or "openai_choice_content"

  if is_empty(raw) then
    return nil, "empty upstream response body"
  end

  if source == "raw_body" then
    return raw
  end

  local body, err = cjson.decode(raw)
  if type(body) ~= "table" then
    return nil, "undecodable JSON response body: " .. tostring(err)
  end

  local st, eerr = extract_from_table(body, source, conf.json_path)
  if st == nil then
    return nil, "response " .. tostring(eerr)
  end
  return st
end

return _M
