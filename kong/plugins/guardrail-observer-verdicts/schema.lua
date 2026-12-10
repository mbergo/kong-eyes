local typedefs = require "kong.db.schema.typedefs"


local PLUGIN_NAME = "guardrail-observer-verdicts"


-- guardrail-observer-verdicts: says, for every request, what each of your guardrail plugins did with it
-- (let through, stopped, altered, failed, never reached), without touching the guardrails.
-- It reads the probe trail left by guardrail-observer and the gro-probe-<n> plugins and announces the
-- result through the ctx-events contract, so it travels in the same event to the evaluator.

local schema = {
  name = PLUGIN_NAME,
  fields = {
    { consumer = typedefs.no_consumer },
    { protocols = typedefs.protocols_http },
    { config = {
        type = "record",
        fields = {
          { guardrails = {
              type = "array", required = true, len_min = 1,
              description = "The guardrail plugins to report on. One that is not enabled on the route is skipped, so both providers can be listed even when only one runs at a time.",
              elements = {
                type = "record",
                fields = {
                  { name = { type = "string", required = true, len_min = 1,
                      description = "Plugin name of the guardrail, as in KONG_PLUGINS." } },
                  { stage = { type = "string", default = "input", one_of = { "input", "output" },
                      description = "input: judges the prompt (access phase). output: judges the model's answer (response phases)." } },
                  { mode = { type = "string", default = "block", one_of = { "block", "detect" },
                      description = "detect: the guardrail never stops a request, so letting one through says nothing about its decision and is reported as unknown." } },
                  { priority = { type = "integer", between = { 6, 789 },
                      description = "The guardrail's PRIORITY. Only needed when it cannot be read from the plugin's handler." } },
                  { timeout_ms = { type = "integer", gt = 0,
                      description = "The guardrail's own timeout. A request let through after about this long is marked suspected_fail_open." } },
                },
              },
          } },
          { skip_self_reported = { type = "boolean", default = true, required = true,
              description = "Skip a guardrail that already announced its own decision for the stage (ngx.ctx.guardrail_events). Its own word wins." } },
          { capture_block_reason = { type = "boolean", default = true, required = true,
              description = "When a guardrail stops a request, read the fields below from its JSON answer (category, code...). The prompt is never read." } },
          { block_reason_fields = { type = "array", elements = { type = "string", len_min = 1 },
              default = { "error.code", "error.type", "error.category", "category", "code", "policy", "rule" },
              description = "Dotted paths into the block response. Do not list a field in which the guardrail echoes the prompt." } },
          { block_reason_headers = { type = "array", elements = typedefs.header_name, default = {},
              description = "Response headers of the block response to copy into the evidence." } },
          { max_block_body_bytes = { type = "integer", default = 4096, between = { 64, 65536 },
              description = "A block response longer than this is not parsed." } },
          { config_cache_ttl = { type = "integer", default = 30, between = { 1, 3600 },
              description = "Seconds the route's plugin list is cached (shared with guardrail-observer)." } },
        },
      },
    },
  },
}

return schema
