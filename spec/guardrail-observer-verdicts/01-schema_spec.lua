local PLUGIN_NAME = "guardrail-observer-verdicts"


-- helper function to validate data against a schema
local validate do
  local validate_entity = require("spec.helpers").validate_plugin_config_schema
  local plugin_schema = require("kong.plugins."..PLUGIN_NAME..".schema")

  function validate(data)
    return validate_entity(data, plugin_schema)
  end
end


describe(PLUGIN_NAME .. ": (schema)", function()

  it("accepts two guardrail providers, one per stage", function()
    local ok, err = validate({
        guardrails = {
          { name = "provider-a-guard", timeout_ms = 400 },
          { name = "provider-b-guard", stage = "output", mode = "detect", priority = 760 },
        },
      })
    assert.is_nil(err)
    assert.is_truthy(ok)
    assert.equal("input", ok.config.guardrails[1].stage)
    assert.equal("block", ok.config.guardrails[1].mode)
    assert.is_true(ok.config.skip_self_reported)
  end)


  it("needs at least one guardrail", function()
    local ok, err = validate({})
    assert.is_falsy(ok)
    assert.is_truthy(err.config.guardrails)

    ok, err = validate({ guardrails = {} })
    assert.is_falsy(ok)
    assert.is_truthy(err.config.guardrails)
  end)


  it("rejects a stage or mode it does not know", function()
    local ok, err = validate({ guardrails = { { name = "g", stage = "both" } } })
    assert.is_falsy(ok)
    assert.is_truthy(err.config.guardrails)

    ok, err = validate({ guardrails = { { name = "g", mode = "audit" } } })
    assert.is_falsy(ok)
    assert.is_truthy(err.config.guardrails)
  end)


  it("rejects a priority outside the observed stretch", function()
    local ok, err = validate({ guardrails = { { name = "g", priority = 1000 } } })
    assert.is_falsy(ok)
    assert.is_truthy(err.config.guardrails)
  end)

end)
