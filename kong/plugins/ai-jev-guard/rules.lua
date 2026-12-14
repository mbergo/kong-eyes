local _M = {}

local function num(v)
  return type(v) == "number" and v or nil
end

_M.predicates = {
  noul_gt  = function(a, v) return num(a.noul) ~= nil and a.noul > v end,
  noul_gte = function(a, v) return num(a.noul) ~= nil and a.noul >= v end,
  noul_lt  = function(a, v) return num(a.noul) ~= nil and a.noul < v end,
  noul_lte = function(a, v) return num(a.noul) ~= nil and a.noul <= v end,

  score_gt  = function(a, v) return num(a.score) ~= nil and a.score > v end,
  score_gte = function(a, v) return num(a.score) ~= nil and a.score >= v end,
  score_lt  = function(a, v) return num(a.score) ~= nil and a.score < v end,
  score_lte = function(a, v) return num(a.score) ~= nil and a.score <= v end,

  choice_eq = function(a, v) return a.choice ~= nil and a.choice == v end,
  choice_in = function(a, v)
    if a.choice == nil or type(v) ~= "table" then
      return false
    end
    for _, opt in ipairs(v) do
      if a.choice == opt then
        return true
      end
    end
    return false
  end,

  probability_gte = function(a, v)
    if type(a.probabilities) ~= "table" or a.choice == nil then
      return false
    end
    local p = a.probabilities[a.choice]
    return num(p) ~= nil and p >= v
  end,

  confidence_gte = function(a, v)
    return num(a.confidence) ~= nil and a.confidence >= v
  end,
}

--- Evaluates rules in order against the answers map.
-- @param answers table question name -> Jev answer
-- @param rules array of { when = {...}, action = ..., ... }
-- @return the first rule whose `when` fully matches, or nil
function _M.evaluate(answers, rules)
  for _, rule in ipairs(rules or {}) do
    local when = rule.when
    local answer = when and answers[when.question]
    if type(answer) == "table" then
      local matched = true
      for pred, val in pairs(when) do
        if pred ~= "question" then
          local fn = _M.predicates[pred]
          if not (fn and fn(answer, val)) then
            matched = false
            break
          end
        end
      end
      if matched then
        return rule
      end
    end
  end
  return nil
end

return _M
