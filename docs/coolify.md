# The demo on a Coolify host

`docker-compose.coolify.yml` runs three services and publishes no host port:

| Service | What it is | Reached by |
|---|---|---|
| `gateway` | Konnect AI Gateway data plane with the observer plugins (no fixtures) | the domain you give it in Coolify, port 8000 |
| `collector` | the collector and its dashboard | only the other two services |
| `front` | a small Caddy in front of the dashboard | the domain you give it in Coolify, port 80 |

`front` marks every outside request with `X-Front-Door`, so the collector asks for a sign-in
(`evaluator/app/frontdoor.py`), and it answers 404 on `/ingest/*`. The gateway posts its events to
`http://collector:8000/ingest/kong` from inside the compose network.

## Create it in Coolify

1. New resource, public repository, build pack **Docker Compose**, compose file `/docker-compose.coolify.yml`.
2. Give `front` the dashboard domain on port 80 and `gateway` the proxy domain on port 8000. Leave `collector`
   without a domain.
3. Set the variables below. The deploy refuses to start while a required one is empty.

| Variable | Value |
|---|---|
| `KONNECT_CONTROL_PLANE`, `KONNECT_TELEMETRY` | the two hostnames from Konnect's data plane setup, without the port |
| `KONG_CLUSTER_CERT`, `KONG_CLUSTER_CERT_KEY` | the data plane certificate and key, as multiline values |
| `INGEST_TOKEN` | a random string; the same value goes in the `http-log` plugin on the Konnect route |
| `RUNNER_TOKEN` | a random string |
| `FRONT_DOOR_USER`, `FRONT_DOOR_HASH`, `FRONT_DOOR_SECRET` | the sign-in name, its password hash and a random signing secret |
| `KONG_PLUGINS` (optional) | override when you generate more probes with `scripts/gen-probes.sh` |

The password hash has the form `pbkdf2:<iterations>:<salt hex>:<hash hex>` and comes from `hash_password` in
`evaluator/app/frontdoor.py`. `scripts/front-door-user.sh` is for installs that keep a `.env` on the host; on
Coolify the values live in its environment variables.

## What was checked

On a local Docker host, with the compose file as committed:

- Without a session, `/dashboard`, `/chain` and the API answer 401, and a browser is sent to `/login`.
- The right password sets a `Secure`, `HttpOnly` session cookie and opens `/dashboard` and `/chain`. A wrong
  password and a forged cookie are refused.
- `/ingest/kong` answers 404 through `front`. Inside the network it answers 401 with a wrong token and 200 with
  the right one.
- `gateway` became healthy against a Konnect control plane, loaded the observer plugins on Kong 3.15.0.6 and
  logged zero errors. That control plane had no route, so no request went through a guardrail.

`tests/unit/test_coolify_compose.py` keeps the properties that do not need Docker: no published ports, required
secrets, no fixtures, and the two rules in the front's Caddyfile.
