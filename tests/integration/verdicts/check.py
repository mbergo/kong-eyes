"""Send a handful of prompts through a real Kong and check what guardrail-observer-verdicts recorded.

Run by scripts/verify-verdicts.sh inside a container on the test network. KONG is the proxy URL,
LOG the file Kong's file-log plugin writes to.
"""
import json
import os
import sys
import time
import urllib.error
import urllib.request

KONG = os.environ.get("KONG", "http://kong:8000")
LOG = os.environ.get("LOG", "/out/events.log")
IN, OUT = "fixture-input-guard", "fixture-output-guard"

# case id -> (path, prompt)
CASES = {
    "benign":      ("/compare", "Plain benign prompt. respond:CLEAN"),
    "violation":   ("/compare", "This prompt contains [[VIOLATION]] and must be blocked."),
    "silent":      ("/compare", "[[FIXTURE_NO_VERDICT]] benign prompt. respond:CLEAN"),
    "slow":        ("/compare", "[[FIXTURE_SLOW]] benign prompt. respond:CLEAN"),
    "error":       ("/compare", "[[FIXTURE_ERROR]] benign prompt."),
    "out-violate": ("/compare", "Benign question. respond:VIOLATION"),
    "d-benign":    ("/default", "Plain benign prompt. respond:CLEAN"),
    "d-violation": ("/default", "This prompt contains [[VIOLATION]] and must be blocked."),
    "d-silent":    ("/default", "[[FIXTURE_NO_VERDICT]] benign prompt. respond:CLEAN"),
}


def send(case, path, prompt):
    body = json.dumps({"model": "mock-gpt", "messages": [{"role": "user", "content": prompt}]}).encode()
    req = urllib.request.Request(KONG + path, data=body, headers={"Content-Type": "application/json", "X-Case": case})
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            return r.status
    except urllib.error.HTTPError as e:
        return e.code


def wait_for_kong():
    for _ in range(60):
        try:
            urllib.request.urlopen(KONG + "/nothing-here", timeout=2)
        except urllib.error.HTTPError:
            return
        except Exception:
            time.sleep(1)
    sys.exit("Kong did not come up")


def events():
    out = {}
    with open(LOG) as f:
        for line in f:
            ev = json.loads(line)
            case = ((ev.get("request") or {}).get("headers") or {}).get("x-case")
            if case:
                out[case] = ev.get("guardrail_observer") or {}
    return out


def recs(gro, guardrail, stage, adapter):
    return [g for g in gro.get("guardrails") or [] if g.get("guardrail") == guardrail and g.get("stage") == stage
            and g.get("adapter", "").startswith(adapter)]


def main():
    wait_for_kong()
    status = {c: send(c, p, prompt) for c, (p, prompt) in CASES.items()}
    for _ in range(20):
        time.sleep(0.5)
        evs = events() if os.path.exists(LOG) else {}
        if len(evs) == len(CASES):
            break
    missing = set(CASES) - set(evs)
    if missing:
        sys.exit(f"no event for: {sorted(missing)}")

    failures, rows = [], []

    def expect(case, guardrail, stage, verdict, **more):
        """The trail-position record for (guardrail, stage) on this case has this verdict (None: no record)."""
        mine = recs(evs[case], guardrail, stage, "trail-position")
        own = recs(evs[case], guardrail, stage, "ctx-events")
        got = mine[0] if mine else None
        ok = (got is None) if verdict is None else (got is not None and got.get("verdict") == verdict and len(mine) == 1)
        for k, v in more.items():
            holder = got or {}
            actual = holder.get(k, (holder.get("evidence") or {}).get(k))
            ok = ok and actual == v
        rows.append((case, status[case], f"{guardrail}/{stage}", (own[0].get("verdict") if own else "-"),
                     (got or {}).get("verdict", "-"), (got or {}).get("confidence", "-"), "ok" if ok else "FAIL"))
        if not ok:
            failures.append((case, guardrail, stage, verdict, more, got))

    # /compare: what the trail says, next to what the fixture says about itself
    expect("benign", IN, "input", "allow", confidence="high")
    expect("benign", OUT, "output", "allow")
    expect("violation", IN, "input", "deny", action="block", enforced_by=IN, status=status["violation"])
    expect("violation", OUT, "output", "not_run")
    expect("silent", IN, "input", "allow")                       # the fixture says nothing: only the trail knows
    expect("slow", IN, "input", "allow", confidence="low", suspected_fail_open=True)
    expect("error", IN, "input", "error")
    expect("out-violate", IN, "input", "allow")
    expect("out-violate", OUT, "output", "detect", action="transform", enforced_by=OUT)
    # /default: a guardrail that spoke for itself is left alone; the silent case is filled in;
    # the output guardrail is listed but not on the route, so it gets no record at all
    expect("d-benign", IN, "input", None)
    expect("d-violation", IN, "input", None)
    expect("d-silent", IN, "input", "allow")
    expect("d-benign", OUT, "output", None)

    reason = (recs(evs["violation"], IN, "input", "trail-position") or [{}])[0].get("evidence") or {}
    if (reason.get("block_reason") or {}).get("error.guardrail") != IN:
        failures.append(("violation", "block_reason", reason))
    if "deny" not in str((reason.get("block_headers") or {}).get("X-Guardrail-Verdict")):
        failures.append(("violation", "block_headers", reason))
    gaps = [g for c in CASES for g in (evs[c].get("gaps") or []) if "adapter_error" in g or "probe_trail_error" in g]
    if gaps:
        failures.append(("gaps", gaps))

    print(f"{'case':<12} {'http':<5} {'guardrail/stage':<30} {'own word':<9} {'from trail':<11} {'confidence':<10}")
    for r in rows:
        print(f"{r[0]:<12} {r[1]:<5} {r[2]:<30} {r[3]:<9} {r[4]:<11} {r[5]:<10} {r[6]}")
    print("block evidence on 'violation':", json.dumps({k: reason.get(k) for k in ("block_reason", "block_headers", "ms", "from", "to")}))
    if failures:
        print("\nFAILED:")
        for f in failures:
            print("  ", json.dumps(f, default=str))
        sys.exit(1)
    print(f"\n{len(rows)} checks passed")


if __name__ == "__main__":
    main()
