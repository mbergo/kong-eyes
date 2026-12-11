#!/usr/bin/env bash
set +x
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: scripts/konnect-dp-up.sh [options]
  --control-plane HOST  Control plane hostname (KONNECT_CONTROL_PLANE)
  --telemetry HOST      Telemetry hostname (KONNECT_TELEMETRY)
  --cert FILE           Data plane certificate (KONNECT_CERT_FILE)
  --key FILE            Data plane private key (KONNECT_KEY_FILE)
  --image IMAGE         Local image (KONNECT_IMAGE, default kong-eyes:ai-gateway)
  --name NAME           Container name (KONNECT_CONTAINER, default kong-eyes-dp)
  --publish MAPPING     Docker port mapping, repeatable
  --include-fixtures    Load fixtures and stand-ins from a fixture-enabled build
  --dry-run             Print the Docker command with PEM values redacted
  --help                Show this help
USAGE
}

die() {
  printf '%s\n' "$1" >&2
  exit 2
}

control_plane=${KONNECT_CONTROL_PLANE:-}
telemetry=${KONNECT_TELEMETRY:-}
cert_file=${KONNECT_CERT_FILE:-}
key_file=${KONNECT_KEY_FILE:-}
image=${KONNECT_IMAGE:-kong-eyes:ai-gateway}
name=${KONNECT_CONTAINER:-kong-eyes-dp}
ports=()
fixtures=false
dry_run=false

while (( $# )); do
  case "$1" in
    --control-plane|--telemetry|--cert|--key|--image|--name|--publish)
      [[ -n "${2:-}" && "$2" != --* ]] || die "Missing value for $1"
      case "$1" in
        --control-plane) control_plane=$2 ;;
        --telemetry) telemetry=$2 ;;
        --cert) cert_file=$2 ;;
        --key) key_file=$2 ;;
        --image) image=$2 ;;
        --name) name=$2 ;;
        --publish) ports+=(--publish "$2") ;;
      esac
      shift 2 ;;
    --include-fixtures) fixtures=true; shift ;;
    --dry-run) dry_run=true; shift ;;
    --help|-h) usage; exit ;;
    *) die "Unknown option. See --help." ;;
  esac
done

[[ "$control_plane" =~ ^[a-zA-Z0-9.-]+$ ]] || die "Supply a control plane hostname with --control-plane."
[[ "$telemetry" =~ ^[a-zA-Z0-9.-]+$ ]] || die "Supply a telemetry hostname with --telemetry."
[[ "$image" != -* ]] || die "Invalid image name."
[[ -f "$cert_file" && -r "$cert_file" && -s "$cert_file" ]] || die "Supply a readable certificate file with --cert."
[[ -f "$key_file" && -r "$key_file" && -s "$key_file" ]] || die "Supply a readable private key file with --key."

cd "$(dirname "$0")/../kong/plugins"
plugins=bundled
for dir in */; do
  plugin=${dir%/}
  case "$plugin" in
    guardrail-observer|guardrail-observer-tail|guardrail-observer-verdicts|gro-probe-*)
      plugins+=,$plugin ;;
    fixture-input-guard|fixture-output-guard)
      if $fixtures; then plugins+=,$plugin; fi ;;
    *)
      if $fixtures && [[ -f "$dir.demo-guard" ]]; then plugins+=,$plugin; fi ;;
  esac
done

cmd=(docker run -d --pull never --name "$name" "${ports[@]}"
  -e "KONG_PLUGINS=$plugins"
  -e KONG_ROLE=data_plane -e KONG_DATABASE=off -e KONG_VITALS=off
  -e KONG_CLUSTER_MTLS=pki
  -e "KONG_CLUSTER_CONTROL_PLANE=$control_plane:443"
  -e "KONG_CLUSTER_SERVER_NAME=$control_plane"
  -e "KONG_CLUSTER_TELEMETRY_ENDPOINT=$telemetry:443"
  -e "KONG_CLUSTER_TELEMETRY_SERVER_NAME=$telemetry"
  -e KONG_LUA_SSL_TRUSTED_CERTIFICATE=system -e KONG_KONNECT_MODE=on)

if $dry_run; then
  printf '%q ' "${cmd[@]}" -e 'KONG_CLUSTER_CERT=REDACTED' -e 'KONG_CLUSTER_CERT_KEY=REDACTED'
  printf '%q\n' "$image"
  exit
fi

# Pass the PEMs by environment name so their contents stay out of Docker's argv.
KONG_CLUSTER_CERT=$(<"$cert_file")
KONG_CLUSTER_CERT_KEY=$(<"$key_file")
export KONG_CLUSTER_CERT KONG_CLUSTER_CERT_KEY
exec "${cmd[@]}" -e KONG_CLUSTER_CERT -e KONG_CLUSTER_CERT_KEY "$image"
