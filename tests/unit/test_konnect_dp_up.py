import os
from pathlib import Path
import shlex
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[2]


def test_dry_run(tmp_path):
    scripts = tmp_path / "scripts"
    scripts.mkdir()
    script = scripts / "konnect-dp-up.sh"
    shutil.copy2(ROOT / "scripts" / script.name, script)
    plugins = tmp_path / "kong" / "plugins"
    shutil.copytree(ROOT / "kong" / "plugins", plugins)
    stand_in = plugins / "test-stand-in"
    stand_in.mkdir()
    (stand_in / ".demo-guard").touch()
    cert = tmp_path / "test cert.pem"
    key = tmp_path / "test key.pem"
    cert.write_text("sentinel certificate\n")
    key.write_text("sentinel private key\n")
    env = {
        **{k: v for k, v in os.environ.items() if not k.startswith("KONNECT_")},
        "KONNECT_CONTROL_PLANE": "env.example",
        "KONNECT_TELEMETRY": "telemetry.example",
        "KONNECT_CERT_FILE": str(cert),
        "KONNECT_KEY_FILE": str(key),
        "KONNECT_IMAGE": "env-image",
        "KONNECT_CONTAINER": "env-name",
    }

    def dry_run(*args):
        result = subprocess.run(
            [script, "--dry-run", *args], env=env, capture_output=True, text=True, check=True
        )
        assert "sentinel" not in result.stdout + result.stderr
        assert str(cert) not in result.stdout and str(key) not in result.stdout
        return shlex.split(result.stdout)

    command = dry_run()
    assert command[:2] == ["docker", "run"]
    assert command[-1] == "env-image"
    assert command[command.index("--name") + 1] == "env-name"
    assert "--publish" not in command and "-p" not in command
    assert "KONG_CLUSTER_CERT=REDACTED" in command
    assert "KONG_CLUSTER_CERT_KEY=REDACTED" in command
    assert "KONG_CLUSTER_CONTROL_PLANE=env.example:443" in command
    assert "KONG_CLUSTER_TELEMETRY_ENDPOINT=telemetry.example:443" in command
    plugin_arg = next(arg for arg in command if arg.startswith("KONG_PLUGINS="))
    assert plugin_arg.removeprefix("KONG_PLUGINS=").split(",")[0] == "bundled"
    assert set(plugin_arg.removeprefix("KONG_PLUGINS=").split(",")[1:]) == {
        "guardrail-observer", "guardrail-observer-tail", "guardrail-observer-verdicts",
        *(path.name for path in plugins.glob("gro-probe-*") if path.is_dir()),
    }

    command = dry_run(
        "--control-plane", "flag.example", "--telemetry", "flag-telemetry.example",
        "--cert", str(cert), "--key", str(key), "--image", "flag-image", "--name", "flag-name",
        "--publish", "127.0.0.1:8000:8000", "--include-fixtures",
    )
    assert command[-1] == "flag-image"
    assert command[command.index("--name") + 1] == "flag-name"
    assert command[command.index("--publish") + 1] == "127.0.0.1:8000:8000"
    assert "KONG_CLUSTER_SERVER_NAME=flag.example" in command
    assert "KONG_CLUSTER_TELEMETRY_SERVER_NAME=flag-telemetry.example" in command
    plugin_arg = next(arg for arg in command if arg.startswith("KONG_PLUGINS="))
    assert {"fixture-input-guard", "fixture-output-guard", "test-stand-in"} <= set(
        plugin_arg.removeprefix("KONG_PLUGINS=").split(",")
    )
