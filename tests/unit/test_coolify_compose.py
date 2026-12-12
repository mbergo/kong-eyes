from pathlib import Path
import re

import yaml

ROOT = Path(__file__).resolve().parents[2]
COMPOSE = yaml.safe_load((ROOT / "docker-compose.coolify.yml").read_text())
CADDYFILE = (ROOT / "deploy" / "coolify" / "front" / "Caddyfile").read_text()
SERVICES = COMPOSE["services"]


def test_no_service_publishes_a_host_port():
    assert set(SERVICES) == {"gateway", "collector", "front"}
    for name, service in SERVICES.items():
        assert "ports" not in service, f"{name} publishes a host port"
        assert "network_mode" not in service


def test_the_deploy_refuses_to_start_without_its_secrets():
    """An empty sign-in variable would leave the dashboard open, so each one must be required."""
    collector = SERVICES["collector"]["environment"]
    for var in ("FRONT_DOOR_USER", "FRONT_DOOR_HASH", "FRONT_DOOR_SECRET", "INGEST_TOKEN", "RUNNER_TOKEN"):
        assert collector[var] == "${%s:?}" % var
    gateway = SERVICES["gateway"]["environment"]
    for var in ("KONG_CLUSTER_CERT", "KONG_CLUSTER_CERT_KEY"):
        assert gateway[var] == "${%s:?}" % var
    assert gateway["KONG_CLUSTER_CONTROL_PLANE"] == "${KONNECT_CONTROL_PLANE:?}:443"
    assert collector["DEMO_CONSOLE"] == "false"


def test_gateway_is_a_konnect_data_plane_without_fixtures():
    gateway = SERVICES["gateway"]
    assert gateway["build"]["args"]["INSTALL_FIXTURES"] == "0"
    env = gateway["environment"]
    assert (env["KONG_ROLE"], env["KONG_DATABASE"], env["KONG_KONNECT_MODE"]) == ("data_plane", "off", "on")
    default_plugins = re.fullmatch(r"\$\{KONG_PLUGINS:-(.+)\}", env["KONG_PLUGINS"]).group(1).split(",")
    assert default_plugins[0] == "bundled"
    installed = {p.name for p in (ROOT / "kong" / "plugins").iterdir() if p.is_dir()}
    assert set(default_plugins[1:]) <= installed
    assert not any(p.startswith("fixture-") for p in default_plugins)


def test_front_marks_outside_requests_and_refuses_ingest():
    assert SERVICES["front"]["build"]["context"] == "./deploy/coolify/front"
    assert re.search(r"reverse_proxy collector:8000 \{\s*header_up X-Front-Door 1\s*\}", CADDYFILE)
    assert re.search(r"@ingest path /ingest /ingest/\*\s*respond @ingest 404", CADDYFILE)
    # the block for ingest must come before the proxy to the collector
    assert CADDYFILE.index("respond @ingest") < CADDYFILE.index("reverse_proxy")
    assert "trusted_proxies static private_ranges" in CADDYFILE


def test_the_model_key_reaches_only_the_gateway_and_has_no_default():
    """A Konnect env vault reads the provider key from the gateway's environment, so Konnect never stores it."""
    env = SERVICES["gateway"]["environment"]
    assert env["KOE_SECRET_KIMI_AUTHORIZATION"] == "${KOE_SECRET_KIMI_AUTHORIZATION:-}"
    assert not any(key.startswith("KOE_SECRET_") for key in SERVICES["collector"]["environment"])


def test_the_live_demo_button_is_off_until_it_is_given_a_route_and_its_access_key():
    env = SERVICES["collector"]["environment"]
    assert env["LIVE_DEMO_URL"] == "${LIVE_DEMO_URL:-}"
    assert env["LIVE_DEMO_APIKEY"] == "${LIVE_DEMO_APIKEY:-}"
    assert not any(key.startswith("LIVE_DEMO_") for key in SERVICES["gateway"]["environment"])


def test_the_gateway_reaches_the_collector_through_a_vault_reference_with_the_ingest_token():
    """http-log in Konnect points at {vault://<vault>/ingest-endpoint}; the token never sits in Konnect."""
    endpoint = SERVICES["gateway"]["environment"]["KOE_SECRET_INGEST_ENDPOINT"]
    assert endpoint == "http://kong:${INGEST_TOKEN:?}@collector:8000/ingest/kong"
