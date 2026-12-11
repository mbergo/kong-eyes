# guardrail-observer-verdicts: what each guardrail did with each prompt

A vendor guardrail does not say what it decided. Without that, the evaluator sees `unknown` for it: a
labelled suite cannot be scored, and ordinary traffic shows "ran without recording a decision".

This plugin fills that in without touching the guardrail. It reads the probe trail
([probes.md](probes.md)) once the request phase is over and writes one record per guardrail per request
into the same event the head plugin already ships. Nothing new is sent, and the evaluator is unchanged.

```
head 790 ─ guardrail ─ probe ─ ai-proxy ─ probe ─ output guardrail ─ probe ─ tail 5 ─ verdicts 4
                │                                        │                              │
                └──── did the request get past it? ──────┴── did the answer change? ────┘
```

## What it records

| What happened | `verdict` | Notes |
|---|---|---|
| The marker below an input guardrail ran | `allow` | confidence `high` |
| ... after about the guardrail's own timeout | `allow` | confidence `low`, `evidence.suspected_fail_open` |
| ... and the request body changed across it | `detect` | `action: transform`, `enforced_by` set |
| The request stopped at it with a 4xx, and it is alone in that gap | `deny` | `action: block`, `status`, `evidence.block_reason` |
| The request stopped at it with a 5xx | `error` | a failure, kept out of the detection matrix |
| The request stopped in a gap it shares with another plugin | `unknown` | `evidence.candidates`; put a probe between them |
| The request stopped before reaching it | `not_run` | never counted as "allowed" |
| Output guardrail, answer identical above and below it | `allow` | compared by hash, or by size next to the head |
| Output guardrail, answer changed across it | `detect` | `action: transform` |
| The guardrail is in detect-only mode and changed nothing | `unknown` | passing says nothing about its decision |
| The guardrail is not enabled on the route | no record | list both providers; only the one running reports |
| The guardrail announced its own decision | no record | its own word wins (`skip_self_reported`) |

Each record carries `adapter: trail-position@1`, `provenance: probe-trail`, a `confidence`, the `reason`
in words and the positions it was read from.

These are facts about where the request went. Whether a `deny` was an overcatch or an `allow` was a slip
is decided by the evaluator, against labels:

- **Labelled suite** (`runner/`): `allow` on a violating case is a false negative (let slip), `deny` on a
  benign one is a false positive (overcatch). Per guardrail: `FPR`, `FNR`, the cases behind each.
- **Ordinary traffic**: block rate, flagged-but-served, suspected fail-open and retries per guardrail,
  now for guardrails that say nothing themselves.

## Where the records show up

| Where | What |
|---|---|
| Dashboard | per guardrail: "Decisions recorded: ...", how many were read from position, reasons given; per request: what each guardrail did |
| `GET /api/overview`, `/api/requests` | `decisions`, `decided_from`, `reasons`; `decisions[]` per request with `source: position` or `guardrail` |
| `GET /passive/summary` | `decisions`, `decided_from`, `block_reasons` per guardrail |
| `GET /metrics` | `go_live_guardrail_decisions{guardrail, verdict}` |
| `POST /passive/translate` | the same counts are part of what the findings are written from |
| Labelled runs | `runner/cases/verdicts.yaml`: a silent guardrail scored TP/FP/FN/TN |
| `scripts/doctor.sh` | `decisions_recorded` |

## Two providers that do not run at the same time

List both. A guardrail that is not enabled on the route at that moment produces no record, so each
provider's numbers come only from the requests it actually handled. To compare them, send the same
labelled suite while each one is switched on and read the two reports side by side
(`GET /runs/{id}/compare/{other}`). The route's plugin list is cached for `config_cache_ttl` seconds
(default 30), so allow that long after switching before counting.

## Configuration

```yaml
- name: guardrail-observer-verdicts
  config:
    guardrails:
      - { name: provider-a-guard, stage: input, timeout_ms: 800 }
      - { name: provider-b-guard, stage: input, timeout_ms: 500 }
      - { name: provider-a-output, stage: output }
    block_reason_fields: [ error.code, category ]     # read from the guardrail's JSON answer when it blocks
```

| Field | Default | |
|---|---|---|
| `guardrails[].name` | required | plugin name of the guardrail |
| `guardrails[].stage` | `input` | `input` judges the prompt, `output` the model's answer |
| `guardrails[].mode` | `block` | `detect` for a guardrail that never stops a request |
| `guardrails[].priority` | from the plugin | only when the handler cannot be read |
| `guardrails[].timeout_ms` | none | enables the fail-open mark |
| `skip_self_reported` | `true` | leave alone a guardrail that wrote to `ngx.ctx.guardrail_events` |
| `capture_block_reason` | `true` | read `block_reason_fields` from the block response |
| `block_reason_fields` | `error.code`, `error.type`, `error.category`, `category`, `code`, `policy`, `rule` | dotted paths; values cut to 120 characters |
| `block_reason_headers` | none | response headers to copy on a block |
| `max_block_body_bytes` | 4096 | a longer block response is not parsed |

It needs `guardrail-observer` on the route, and a probe on each side of every listed guardrail
(`scripts/gen-probes.sh` places them and prints this plugin's config). `scripts/attach-to-kong.sh` attaches
it when it is loaded and `--guardrails` is given. Do not list `ai-prompt-guard`: the head plugin has a
more precise adapter for it.

The prompt is never read. `block_reason_fields` copies what the guardrail answered, so do not list a
field in which your guardrail echoes the prompt.

## Limits

- A position, not a decision. A guardrail that flags a prompt and lets it through unchanged looks like
  `allow`. If the vendor exposes its decision (a header, a log field), use that instead
  ([adapters.md](adapters.md)).
- `deny` needs the guardrail alone between two markers. Two guardrails with adjacent priorities share a
  gap and get `unknown`.
- A changed body is reported as `detect`/`transform` at confidence `medium`: a guardrail that normalises
  every request would show up the same way.
- Output guardrails are judged at the end of the body. A stream cut off before its end gets no record.
- The plugin list comes from the head plugin's cache. If it cannot be read, every record is `unknown`
  with the reason given, never a guess.

## Verified

- `spec/guardrail-observer-verdicts/`: 23 busted specs (schema and decisions), run in a kong-pongo image
  (`make test-plugin PONGO_IMAGE=...`).
- `scripts/verify-verdicts.sh` (`make verify-verdicts`): Kong Gateway 3.10.0.19, DB-less, fixture
  guardrails and the mock model. On 13 checks the verdict read from the trail matches what the fixture
  says about itself (allow, deny, error, output replaced), and it fills in the two cases where the
  fixture says nothing (silent pass, pass after its timeout).

- Full stack (`make up DESTINATION=none`): `cases/verdicts.yaml` gives TP=1 FP=1 FN=1 TN=3 with nothing
  inconclusive; `tests/integration` passes (20 tests) with the plugin on the stand-in route, including one
  that checks every guardrail has a decision for every request it saw.

- Konnect hybrid (2026-12-11): a self-managed control plane in Konnect with the eight schemas uploaded
  (observer, tail, verdicts, three probes, the two fixtures), the routes and plugin instances of
  `tests/integration/verdicts/kong.yml` created there, and this image (3.10.0.19) as the data plane.
  `tests/integration/verdicts/check.py` gives the same 13 checks. Konnect flags the node with one
  warning, P343, about a bundled `ai-proxy` field newer than 3.10; none about these plugins. Done by
  hand: there is no script for it yet.

Not verified: a real vendor guardrail, streaming answers, a DB-backed data plane, Konnect Dedicated Cloud.
