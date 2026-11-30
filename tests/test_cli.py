"""The command line interface: exit codes and the report format."""

from __future__ import annotations

import json

from genesis_pi.cli import main
from genesis_pi.contract import SCHEMA

MANIFEST = {
    "schema": SCHEMA,
    "workspace": "/workspace",
    "endpoints": {"model_gateway": "http://bifrost.genesis.svc.cluster.local:8090/v1"},
}


def write_contract(root):
    root.mkdir(parents=True, exist_ok=True)
    (root / "manifest.json").write_text(json.dumps(MANIFEST), encoding="utf-8")
    return root


def write_workspace(workspace):
    pi_dir = workspace / ".pi"
    pi_dir.mkdir(parents=True, exist_ok=True)
    (pi_dir / "gac-tokens.json").write_text(json.dumps({"api_host": "http://gac.example:8766"}), encoding="utf-8")
    (pi_dir / "genesis-tokens.json").write_text(
        json.dumps({"api_host": "http://genesis.example:8765"}), encoding="utf-8"
    )
    return workspace


def test_validate_exits_zero_without_a_contract(tmp_path, capsys):
    code = main(["validate", "--contract-root", str(tmp_path / "missing"), "--workspace", str(tmp_path)])

    assert code == 0
    assert "development mode" in capsys.readouterr().out


def test_validate_exits_one_on_a_violation(tmp_path, capsys):
    contract = write_contract(tmp_path / "launcher")
    workspace = tmp_path / "workspace"
    workspace.mkdir()

    code = main(["validate", "--contract-root", str(contract), "--workspace", str(workspace)])

    assert code == 1
    assert "VIOLATION" in capsys.readouterr().out


def test_validate_exits_zero_on_a_valid_contract(tmp_path, capsys):
    contract = write_contract(tmp_path / "launcher")
    workspace = write_workspace(tmp_path / "workspace")

    code = main(["validate", "--contract-root", str(contract), "--workspace", str(workspace)])

    assert code == 0
    assert "contract OK" in capsys.readouterr().out


def test_validate_exits_one_when_the_contract_root_has_no_manifest(tmp_path, capsys):
    contract = tmp_path / "launcher"
    contract.mkdir()
    workspace = tmp_path / "workspace"
    workspace.mkdir()

    code = main(["validate", "--contract-root", str(contract), "--workspace", str(workspace)])

    out = capsys.readouterr().out
    assert code == 1
    assert "VIOLATION" in out
    assert "contract OK" not in out
    assert "contract INVALID" in out


def test_validate_exits_one_on_a_malformed_manifest(tmp_path, capsys):
    contract = tmp_path / "launcher"
    contract.mkdir()
    (contract / "manifest.json").write_text("{not json", encoding="utf-8")
    workspace = tmp_path / "workspace"
    workspace.mkdir()

    code = main(["validate", "--contract-root", str(contract), "--workspace", str(workspace)])

    out = capsys.readouterr().out
    assert code == 1
    assert "VIOLATION" in out
    assert "contract OK" not in out
    assert "contract INVALID" in out


def test_apply_exits_one_when_the_contract_root_has_no_manifest(tmp_path, capsys):
    contract = tmp_path / "launcher"
    contract.mkdir()
    workspace = tmp_path / "workspace"
    workspace.mkdir()
    agent_dir = tmp_path / "agent"
    agent_dir.mkdir()

    code = main(
        [
            "apply",
            "--contract-root",
            str(contract),
            "--workspace",
            str(workspace),
            "--agent-dir",
            str(agent_dir),
        ]
    )

    out = capsys.readouterr().out
    assert code == 1
    assert "contract OK" not in out
    assert list(agent_dir.iterdir()) == []


def test_json_output_is_machine_readable(tmp_path, capsys):
    contract = write_contract(tmp_path / "launcher")
    workspace = write_workspace(tmp_path / "workspace")

    code = main(
        [
            "validate",
            "--contract-root",
            str(contract),
            "--workspace",
            str(workspace),
            "--json",
        ]
    )

    assert code == 0
    report = json.loads(capsys.readouterr().out)
    assert report["ok"] is True
    assert report["mode"] == "contract"
    assert report["endpoints"] == ["model_gateway"]


def test_apply_writes_the_env_file(tmp_path, capsys):
    contract = write_contract(tmp_path / "launcher")
    (contract / "frontdoor.env").write_text("PI_WEB_PASSWORD=hunter2\n", encoding="utf-8")
    workspace = write_workspace(tmp_path / "workspace")
    agent_dir = tmp_path / "agent"
    agent_dir.mkdir()
    env_file = tmp_path / "frontdoor.env"

    code = main(
        [
            "apply",
            "--contract-root",
            str(contract),
            "--workspace",
            str(workspace),
            "--agent-dir",
            str(agent_dir),
            "--env-file",
            str(env_file),
        ]
    )

    assert code == 0
    assert "hunter2" in env_file.read_text(encoding="utf-8")
    assert "PI_WEB_PASSWORD" in capsys.readouterr().out
