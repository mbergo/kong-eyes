local PLUGIN_NAME = "guardrail-observer-verdicts"


-- The decisions are pure functions over the probe trail, so they are tested without a gateway.
-- Chain used below (same as /ai/chain): head 790, guard-a 775, probe 773, ai-proxy 770, probe 765,
-- guard-out 760, probe 750, tail 5.
describe(PLUGIN_NAME .. ": (unit)", function()

  local M
  local handlers = {
    ["guard-a"]             = { PRIORITY = 775, access = function() end },
    ["guard-b"]             = { PRIORITY = 774, access = function() end },
    ["guard-c"]             = { PRIORITY = 768, access = function() end },
    ["guard-out"]           = { PRIORITY = 760, header_filter = function() end, body_filter = function() end },
    ["ai-proxy"]            = { PRIORITY = 770, access = function() end, header_filter = function() end },
    ["key-auth"]            = { PRIORITY = 1250, access = function() end },
    ["guardrail-observer"]  = { PRIORITY = 790, access = function() end },
    ["gro-probe-773"]       = { PRIORITY = 773, access = function() end },
    ["gro-probe-765"]       = { PRIORITY = 765, access = function() end },
    ["gro-probe-750"]       = { PRIORITY = 750, access = function() end },
  }

  local function plugins(names)
    local list = {}
    for i, n in ipairs(names) do list[i] = { name = n, enabled = true } end
    return M.route_plugins({ plugins = list }, function(n) return handlers[n] end)
  end

  local CHAIN = { "key-auth", "guardrail-observer", "guard-a", "gro-probe-773", "ai-proxy", "gro-probe-765",
                  "guard-out", "gro-probe-750" }
  local A = { name = "guard-a", stage = "input", mode = "block", timeout_ms = 400 }
  local OUT = { name = "guard-out", stage = "output", mode = "block" }

  setup(function()
    _G.kong = _G.kong or {}
    M = require("kong.plugins."..PLUGIN_NAME..".handler")._M
  end)


  describe("input guardrail", function()

    it("allow: the marker below it ran", function()
      local trail = { { p = 790, t = 1000, h = "aa" }, { p = 773, t = 1012, h = "aa" }, { p = 765, t = 1013, h = "aa" } }
      local rec = M.input_verdict(A, trail, { plugins = plugins(CHAIN), exit = false, status = 200 })
      assert.equal("allow", rec.verdict)
      assert.equal("high", rec.confidence)
      assert.equal(12, rec.evidence.ms)
      assert.equal("trail-position@1", rec.adapter)
      assert.is_nil(rec.enforced_by)
    end)

    it("deny: the request stopped in its gap and it is alone there", function()
      local trail = { { p = 790, t = 1000 } }
      local rec = M.input_verdict(A, trail, { plugins = plugins(CHAIN), exit = true, status = 403, header_ms = 1009 })
      assert.equal("deny", rec.verdict)
      assert.equal("block", rec.action)
      assert.equal("guard-a", rec.enforced_by)
      assert.equal(403, rec.status)
      assert.equal(9, rec.evidence.ms)
    end)

    it("error, not deny: it stopped the request with a 5xx", function()
      local rec = M.input_verdict(A, { { p = 790, t = 1000 } }, { plugins = plugins(CHAIN), exit = true, status = 500 })
      assert.equal("error", rec.verdict)
    end)

    it("allow is only medium confidence when the body could not be compared", function()
      local trail = { { p = 790, t = 1000, h = "aa" }, { p = 773, t = 1012 }, { p = 765, t = 1013 } }
      local rec = M.input_verdict(A, trail, { plugins = plugins(CHAIN), exit = false, status = 200 })
      assert.equal("allow", rec.verdict)
      assert.equal("medium", rec.confidence)
      assert.is_true(rec.evidence.body_unverified)
    end)

    it("allow with suspected_fail_open: let through after about its timeout", function()
      local trail = { { p = 790, t = 1000 }, { p = 773, t = 1401 } }
      local rec = M.input_verdict(A, trail, { plugins = plugins(CHAIN), exit = false, status = 200 })
      assert.equal("allow", rec.verdict)
      assert.equal("low", rec.confidence)
      assert.is_true(rec.evidence.suspected_fail_open)
    end)

    it("detect + transform: the body hash changed across it", function()
      local trail = { { p = 790, t = 1000, h = "aa", n = 100 }, { p = 773, t = 1003, h = "bb", n = 80 } }
      local rec = M.input_verdict(A, trail, { plugins = plugins(CHAIN), exit = false, status = 200 })
      assert.equal("detect", rec.verdict)
      assert.equal("transform", rec.action)
      assert.equal("guard-a", rec.enforced_by)
      assert.equal(-20, rec.evidence.bytes_delta)
    end)

    it("allow when stopped further down; not_run for a guardrail below the stop", function()
      -- stopped by ai-proxy's gap (773 ran, 765 did not): guard-a allowed it
      local trail = { { p = 790, t = 1000 }, { p = 773, t = 1002 } }
      local rec = M.input_verdict(A, trail, { plugins = plugins(CHAIN), exit = true, status = 400 })
      assert.equal("allow", rec.verdict)
      -- and a guardrail below the gap never ran
      local C = { name = "guard-c" }
      local chain = plugins({ "guardrail-observer", "guard-a", "gro-probe-773", "guard-c", "gro-probe-765" })
      rec = M.input_verdict(C, { { p = 790, t = 1000 } }, { plugins = chain, exit = true, status = 403 })
      assert.equal("not_run", rec.verdict)
      assert.same({ "guard-a" }, rec.evidence.stopped_in)
    end)

    it("unknown: it shares the gap where the request stopped", function()
      local chain = plugins({ "guardrail-observer", "guard-a", "guard-b", "gro-probe-773" })
      local rec = M.input_verdict(A, { { p = 790, t = 1000 } }, { plugins = chain, exit = true, status = 403 })
      assert.equal("unknown", rec.verdict)
      assert.same({ "guard-a", "guard-b" }, rec.evidence.candidates)
    end)

    it("unknown: detect-only guardrail that let the request through", function()
      local D = { name = "guard-a", mode = "detect" }
      local rec = M.input_verdict(D, { { p = 790, t = 1 }, { p = 773, t = 2 } }, { plugins = plugins(CHAIN), exit = false })
      assert.equal("unknown", rec.verdict)
    end)

    it("unknown: no marker below it", function()
      local chain = plugins({ "guardrail-observer", "guard-a" })
      local rec = M.input_verdict(A, { { p = 790, t = 1 } }, { plugins = chain, exit = false, status = 200 })
      assert.equal("unknown", rec.verdict)
    end)

    it("unknown: the route's plugin list is not available", function()
      local rec = M.input_verdict(A, { { p = 790, t = 1 }, { p = 773, t = 2 } }, { exit = false, status = 200 })
      assert.equal("unknown", rec.verdict)
    end)

    it("no record: the guardrail is not enabled on this route (the other provider is running)", function()
      local chain = plugins({ "guardrail-observer", "guard-b", "gro-probe-773" })
      assert.is_nil(M.input_verdict(A, { { p = 790, t = 1 }, { p = 773, t = 2 } }, { plugins = chain, exit = false }))
      local list = M.route_plugins({ plugins = { { name = "guard-a", enabled = false } } }, function(n) return handlers[n] end)
      assert.same({}, list)
    end)

  end)


  describe("output guardrail", function()

    local function marks(after_bytes, after_sha)
      return { { p = 790, bytes = 300, chunks = 1 }, { p = 773, bytes = 300, chunks = 1 },
               { p = 765, bytes = 300, chunks = 1, sha256 = "x1" }, { p = 750, bytes = after_bytes, chunks = 1, sha256 = after_sha },
               { p = 5, bytes = after_bytes, chunks = 1, sha256 = after_sha } }
    end

    it("allow: the response is the same above and below it", function()
      local rec = M.output_verdict(OUT, marks(300, "x1"), { plugins = plugins(CHAIN), exit = false })
      assert.equal("allow", rec.verdict)
      assert.equal("sha256", rec.evidence.compared)
    end)

    it("detect + transform: the response changed across it", function()
      local rec = M.output_verdict(OUT, marks(120, "x2"), { plugins = plugins(CHAIN), exit = false })
      assert.equal("detect", rec.verdict)
      assert.equal("transform", rec.action)
      assert.equal("guard-out", rec.enforced_by)
      assert.equal(300, rec.evidence.bytes_before)
      assert.equal(120, rec.evidence.bytes_after)
    end)

    it("not_run: the request never reached the model", function()
      local rec = M.output_verdict(OUT, marks(50, "x3"), { plugins = plugins(CHAIN), exit = true })
      assert.equal("not_run", rec.verdict)
    end)

    it("unknown: only one side has a marker", function()
      local rec = M.output_verdict(OUT, { { p = 790, bytes = 300 } }, { plugins = plugins(CHAIN), exit = false })
      assert.equal("unknown", rec.verdict)
    end)

  end)


  describe("block reason", function()

    it("reads only the listed fields from the guardrail's answer", function()
      local body = '{"error":{"code":"prompt_injection","message":"blocked: ignore previous..."},"category":"jailbreak","score":0.97}'
      local r = M.block_reason(body, { "error.code", "category", "missing.path", "score" })
      assert.same({ ["error.code"] = "prompt_injection", category = "jailbreak", score = "0.97" }, r)
    end)

    it("gives nothing for a body that is not JSON or has none of the fields", function()
      assert.is_nil(M.block_reason("<html>blocked</html>", { "category" }))
      assert.is_nil(M.block_reason('{"a":1}', { "category" }))
      assert.is_nil(M.block_reason('{"category":{"nested":true}}', { "category" }))
    end)

    it("cuts long values", function()
      local r = M.block_reason('{"category":"' .. string.rep("x", 500) .. '"}', { "category" })
      assert.equal(120, #r.category)
    end)

  end)

end)
