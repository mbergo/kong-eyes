# Konnect AI Gateway data plane

The `kong/kong-ai-gateway:2.3-distroless` image runs AI Gateway 2.3.3 on Kong
3.15.0.6. In a manual check with read-only plugin mounts, Konnect showed the
data plane as **Connected / In sync / Compatible**. The packaged image, started
by `scripts/konnect-dp-up.sh` against the same control plane, logged
`guardrail-observer 0.2.0 on Kong 3.15.0.6`, negotiated config sync and logged
zero errors.

## Build

Generate any additional probes before building, then run:

```bash
make build-ai-gateway
```

This builds `kong-eyes:ai-gateway` with the observer plugins and probes. The
target excludes fixtures and stand-ins. Set `AI_GATEWAY_IMAGE` to change the
tag and pass the same tag to the launcher with `--image`.

## Start the data plane

Upload the custom plugin schemas to your Konnect control plane (see
`scripts/konnect-upload-schema.sh`). Use the hostnames and data plane PEM
files from Konnect's data plane setup:

```bash
scripts/konnect-dp-up.sh \
  --control-plane "$CP_HOST" --telemetry "$TELEMETRY_HOST" \
  --cert ./dp-cert.pem --key ./dp-key.pem
```

Run the launcher from the checkout used to build the image so its plugin list
matches the build. Add `--dry-run` to preview the command with both PEM values
redacted. By default the launcher publishes zero ports. Add
`--publish 127.0.0.1:8000:8000` for local access to the proxy. Run
`scripts/konnect-dp-up.sh --help` for equivalent environment variables.

## Verification limits

On Kong 3.15 the internal-ctx adapter for `ai-prompt-guard` reports `unknown`
until it is re-verified. The packaged image and launcher were checked against a
control plane with the plugin schemas registered and zero routes: the check
covers plugin loading and config sync, read from the data plane's log. The
Konnect console was not read for that run. Routing traffic through the packaged
Konnect data plane and running the full evaluator stack with it remain
unverified.
