local typedefs = require "kong.db.schema.typedefs"


local PLUGIN_NAME = "ai-jev-guard"


local NUMERIC_PREDICATES = {
  "noul_gt", "noul_gte", "noul_lt", "noul_lte",
  "score_gt", "score_gte", "score_lt", "score_lte",
  "probability_gte", "confidence_gte",
}

local ALL_PREDICATES = {
  "noul_gt", "noul_gte", "noul_lt", "noul_lte",
  "score_gt", "score_gte", "score_lt", "score_lte",
  "choice_eq", "choice_in", "probability_gte", "confidence_gte",
}


local when_fields = {
  { question = { type = "string", required = true } },
}
for _, pred in ipairs(NUMERIC_PREDICATES) do
  when_fields[#when_fields + 1] = { [pred] = { type = "number" } }
end
when_fields[#when_fields + 1] = { choice_eq = { type = "string" } }
when_fields[#when_fields + 1] = { choice_in = { type = "array", elements = { type = "string" } } }


local when_record = {
  type = "record",
  required = true,
  fields = when_fields,
  entity_checks = {
    { at_least_one_of = ALL_PREDICATES },
  },
}

local rule_record = {
  type = "record",
  fields = {
    { when = when_record },
    { action = { type = "string", required = true,
                 one_of = { "block", "allow", "tag", "route" } } },
    { status = { type = "integer", between = { 400, 599 } } },
    { message = { type = "string" } },
    { header = typedefs.header_name },
  },
}

local rules_array = {
  type = "array",
  elements = rule_record,
  default = {},
}

local question_record = {
  type = "record",
  fields = {
    { type = { type = "string", required = true,
               one_of = { "noul", "choice", "score" } } },
    { instructions = {
        type = "json",
        json_schema = { inline = { type = { "string", "array", "object", "null" } } },
    } },
    { criteria = {
        type = "json",
        json_schema = { inline = { type = { "object", "array", "null" } } },
    } },
  },
}

-- Question names become header suffixes (X-Jev-<name>), so keep them token-safe.
local HEADER_TOKEN = "^[A-Za-z0-9_-]+$"

local config_questions_map = {
  type = "map",
  keys = { type = "string", match = HEADER_TOKEN, len_max = 64 },
  values = question_record,
  required = true,
}

local STATE_SOURCES = {
  "raw_body", "json_path", "openai_last_user", "openai_messages",
}


local schema = {
  name = PLUGIN_NAME,
  fields = {
    { consumer = typedefs.no_consumer },
    { protocols = typedefs.protocols_http },
    { config = {
        type = "record",
        fields = {
          -- decision service dialect: "typesafe" = TypeSafe System One (Jev),
          -- "gemini" = Gemini Decisions API (set endpoint and model to match)
          { provider = { type = "string", default = "typesafe",
                         one_of = { "typesafe", "gemini" } } },
          { api_key = { type = "string", required = true, encrypted = true, referenceable = true } },
          { endpoint = typedefs.url { required = true,
                                     default = "https://api.typesafe.ai/v1/systemone" } },
          { model = { type = "string", required = true, default = "jev-latest" } },
          -- total budget for the Jev call, retries and backoff included
          { timeout_ms = { type = "integer", default = 2000, between = { 1, 60000 } } },
          { retries = { type = "integer", default = 1, between = { 0, 3 } } },
          { long_context = { type = "boolean", default = false } },
          { fail_mode = { type = "string", default = "closed",
                          one_of = { "open", "closed" } } },
          { state = {
              type = "record",
              default = { source = "openai_last_user" },
              fields = {
                { source = { type = "string", default = "openai_last_user",
                             one_of = STATE_SOURCES } },
                { json_path = { type = "string" } },
                { max_bytes = { type = "integer", default = 262144, gt = 0 } },
              },
              entity_checks = {
                { conditional = {
                    if_field = "source",
                    if_match = { match = "^json_path$" },
                    then_field = "json_path",
                    then_match = { required = true },
                } },
              },
          } },
          { questions = config_questions_map },
          { rules = rules_array },
          { headers = {
              type = "record",
              default = { upstream_prefix = "X-Jev-", expose_to_client = false },
              fields = {
                { upstream_prefix = { type = "string", default = "X-Jev-",
                                      match = "^[A-Za-z0-9-]+$" } },
                { expose_to_client = { type = "boolean", default = false } },
              },
          } },
          { log_answers = { type = "boolean", default = true } },
        },
        custom_validator = function(config)
          for name, q in pairs(config.questions or {}) do
            if (q.type == "choice" or q.type == "score")
               and (q.criteria == nil or q.criteria == ngx.null) then
              return nil,
                "questions." .. name .. ": criteria is required for "
                .. q.type .. " questions"
            end
          end
          return true
        end,
      },
    },
  },
}

return schema
