"""Materialisation, idempotence and the no-secret-written guarantee."""

from __future__ import annotations

import json

from genesis_pi.contract import SCHEMA
from genesis_pi.provision import apply, merge_settings, read_frontdoor_env, validate

MANIFEST = {
    "schema": SCHEMA,
    "workspace": "/workspace",
    "endpoints": {"model_gateway": "http://bifrost.genesis.svc.cluster.local:8090/v1"},
    "frontdoor": {"port": 30141, "bind": "0.0.0.0"},
}


def write_contract(root, *, workspace=None, extra=None):
    root.mkdir(parents=True, exist_ok=True)
    manifest = dict(MANIFEST)
    if workspace is not None:
        manifest["workspace"] = workspace
    if extra:
        manifest.update(extra)
    (root / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
    return root


def write_workspace(workspace, files):
    pi_dir = workspace / ".pi"
    pi_dir.mkdir(parents=True, exist_ok=True)
    for name, payload in files.items():
        (pi_dir / name).write_text(json.dumps(payload), encoding="utf-8")
    return workspace


def test_absent_contract_is_development_mode(tmp_path):
    report = validate(None, tmp_path, tmp_path / "agent")

    assert report.ok
    assert report.mode == "development"
    assert report.warnings


def test_valid_contract_passes(tmp_path):
    contract = write_contract(tmp_path / "launcher")
    workspace = write_workspace(
        tmp_path / "workspace",
        {
            "gac-tokens.json": {"access_token": "t", "api_host": "http://gac.example:8766"},
            "genesis-tokens.json": {"access_token": "t", "api_host": "http://genesis.example:8765"},
        },
    )

    report = validate(contract, workspace, tmp_path / "agent")

    assert report.ok, report.violations
    assert report.mode == "contract"
    assert report.endpoints == ["model_gateway"]


def test_contract_root_without_a_manifest_is_not_ok(tmp_path):
    contract = tmp_path / "launcher"
    contract.mkdir()
    workspace = tmp_path / "workspace"
    workspace.mkdir()

    report = validate(contract, workspace, tmp_path / "agent")

    assert not report.ok
    assert report.violations


def test_malformed_manifest_is_not_ok(tmp_path):
    contract = tmp_path / "launcher"
    contract.mkdir()
    (contract / "manifest.json").write_text("{not json", encoding="utf-8")
    workspace = tmp_path / "workspace"
    workspace.mkdir()

    report = validate(contract, workspace, tmp_path / "agent")

    assert not report.ok
    assert report.violations


def test_missing_credential_file_is_a_violation(tmp_path):
    contract = write_contract(tmp_path / "launcher")
    workspace = tmp_path / "workspace"
    workspace.mkdir()

    report = validate(contract, workspace, tmp_path / "agent")

    assert not report.ok
    assert any("gac-tokens.json" in violation for violation in report.violations)


def test_credential_file_shipped_by_the_launcher_is_required(tmp_path):
    contract = write_contract(tmp_path / "launcher")
    cli_dir = contract / "cli"
    cli_dir.mkdir()
    (cli_dir / "web-config.json").write_text("{}", encoding="utf-8")
    workspace = write_workspace(
        tmp_path / "workspace",
        {
            "gac-tokens.json": {"api_host": "http://gac.example:8766"},
            "genesis-tokens.json": {"api_host": "http://genesis.example:8765"},
        },
    )

    report = validate(contract, workspace, tmp_path / "agent")

    assert not report.ok
    assert any("web-config.json" in violation for violation in report.violations)


def test_loopback_credential_address_is_a_violation(tmp_path):
    contract = write_contract(tmp_path / "launcher")
    workspace = write_workspace(
        tmp_path / "workspace",
        {
            "gac-tokens.json": {"api_host": "http://127.0.0.1:8766"},
            "genesis-tokens.json": {"api_host": "http://genesis.example:8765"},
        },
    )

    report = validate(contract, workspace, tmp_path / "agent")

    assert not report.ok
    assert any("loopback" in violation for violation in report.violations)


def test_models_and_settings_are_materialised(tmp_path):
    contract = write_contract(tmp_path / "launcher")
    (contract / "models.json").write_text(
        json.dumps({"providers": {"gateway": {"baseUrl": "http://gateway/v1"}}}),
        encoding="utf-8",
    )
    (contract / "settings.json").write_text(
        json.dumps({"extensions": ["+extensions/assistant"], "theme": "dark"}),
        encoding="utf-8",
    )
    workspace = write_workspace(
        tmp_path / "workspace",
        {
            "gac-tokens.json": {"api_host": "http://gac.example:8766"},
            "genesis-tokens.json": {"api_host": "http://genesis.example:8765"},
        },
    )
    agent_dir = tmp_path / "agent"
    agent_dir.mkdir()
    (agent_dir / "settings.json").write_text(
        json.dumps({"extensions": ["-extensions/assistant"], "skills": ["-skills/gac"]}),
        encoding="utf-8",
    )

    report = apply(contract, workspace, agent_dir)

    assert report.ok, report.violations
    models = json.loads((agent_dir / "models.json").read_text(encoding="utf-8"))
    assert models["providers"]["gateway"]["baseUrl"] == "http://gateway/v1"
    settings = json.loads((agent_dir / "settings.json").read_text(encoding="utf-8"))
    assert settings["extensions"] == ["+extensions/assistant"]
    assert settings["skills"] == ["-skills/gac"]
    assert settings["theme"] == "dark"


def test_apply_is_idempotent(tmp_path):
    contract = write_contract(tmp_path / "launcher")
    (contract / "models.json").write_text(json.dumps({"providers": {}}), encoding="utf-8")
    workspace = write_workspace(
        tmp_path / "workspace",
        {
            "gac-tokens.json": {"api_host": "http://gac.example:8766"},
            "genesis-tokens.json": {"api_host": "http://genesis.example:8765"},
        },
    )
    agent_dir = tmp_path / "agent"
    agent_dir.mkdir()

    first = apply(contract, workspace, agent_dir)
    second = apply(contract, workspace, agent_dir)

    assert first.ok and second.ok
    assert first.written
    assert second.written == []
    assert second.unchanged == first.written


def test_apply_never_writes_into_the_workspace(tmp_path):
    contract = write_contract(tmp_path / "launcher")
    workspace = write_workspace(
        tmp_path / "workspace",
        {
            "gac-tokens.json": {"access_token": "super-secret", "api_host": "http://gac.example:8766"},
            "genesis-tokens.json": {"access_token": "other-secret", "api_host": "http://genesis.example:8765"},
        },
    )
    (contract / "frontdoor.env").write_text("PI_WEB_PASSWORD=hunter2\nNOT_A_FRONTDOOR_KEY=leak\n", encoding="utf-8")
    agent_dir = tmp_path / "agent"
    agent_dir.mkdir()
    before = {path: path.read_bytes() for path in (workspace / ".pi").iterdir()}

    report = apply(contract, workspace, agent_dir, tmp_path / "frontdoor.env")

    assert report.ok, report.violations
    after = {path: path.read_bytes() for path in (workspace / ".pi").iterdir()}
    assert before == after
    for path in (workspace / ".pi").iterdir():
        assert path.is_file()


def test_apply_writes_no_secret_outside_the_env_file(tmp_path):
    contract = write_contract(tmp_path / "launcher")
    (contract / "frontdoor.env").write_text("PI_WEB_PASSWORD=hunter2\n", encoding="utf-8")
    workspace = write_workspace(
        tmp_path / "workspace",
        {
            "gac-tokens.json": {"access_token": "super-secret", "api_host": "http://gac.example:8766"},
            "genesis-tokens.json": {"access_token": "other-secret", "api_host": "http://genesis.example:8765"},
        },
    )
    agent_dir = tmp_path / "agent"
    agent_dir.mkdir()

    report = apply(contract, workspace, agent_dir, tmp_path / "frontdoor.env")

    assert report.ok, report.violations
    written = list(agent_dir.iterdir())
    assert written == []
    env_file = (tmp_path / "frontdoor.env").read_text(encoding="utf-8")
    assert "hunter2" in env_file
    assert report.frontdoor_env_keys == ["PI_WEB_PASSWORD"]
    for line in report.checked:
        assert "hunter2" not in line


def test_unknown_frontdoor_key_is_ignored_with_a_warning(tmp_path):
    path = tmp_path / "frontdoor.env"
    path.write_text("PORT=30141\nSOMETHING_ELSE=1\n", encoding="utf-8")

    env, warnings = read_frontdoor_env(path)

    assert env == {"PORT": "30141"}
    assert any("SOMETHING_ELSE" in warning for warning in warnings)


def test_frontdoor_env_values_are_not_reported(tmp_path):
    path = tmp_path / "frontdoor.env"
    path.write_text("PI_WEB_PASSWORD=hunter2\n", encoding="utf-8")

    env, warnings = read_frontdoor_env(path)

    assert env["PI_WEB_PASSWORD"] == "hunter2"
    assert "hunter2" not in " ".join(warnings)


def test_the_manifests_front_door_shape_reaches_the_env_file(tmp_path):
    contract = write_contract(tmp_path / "launcher", extra={"frontdoor": {"port": 31000, "bind": "0.0.0.0"}})
    workspace = write_workspace(
        tmp_path / "workspace",
        {
            "gac-tokens.json": {"api_host": "http://gac.example:8766"},
            "genesis-tokens.json": {"api_host": "http://genesis.example:8765"},
        },
    )
    agent_dir = tmp_path / "agent"
    agent_dir.mkdir()
    env_file = tmp_path / "frontdoor.env"

    report = apply(contract, workspace, agent_dir, env_file)

    assert report.ok, report.violations
    text = env_file.read_text(encoding="utf-8")
    assert "PORT=31000" in text
    assert "PI_WEB_HOSTNAME=0.0.0.0" in text


def test_the_frontdoor_env_file_overrides_the_manifests_port(tmp_path):
    contract = write_contract(tmp_path / "launcher", extra={"frontdoor": {"port": 31000, "bind": "0.0.0.0"}})
    (contract / "frontdoor.env").write_text("PORT=32000\n", encoding="utf-8")
    workspace = write_workspace(
        tmp_path / "workspace",
        {
            "gac-tokens.json": {"api_host": "http://gac.example:8766"},
            "genesis-tokens.json": {"api_host": "http://genesis.example:8765"},
        },
    )
    agent_dir = tmp_path / "agent"
    agent_dir.mkdir()
    env_file = tmp_path / "frontdoor.env"

    apply(contract, workspace, agent_dir, env_file)

    text = env_file.read_text(encoding="utf-8")
    assert "PORT=32000" in text
    assert "PORT=31000" not in text


def test_merge_settings_replaces_scalars_and_merges_objects():
    base = {"extensions": ["a"], "nested": {"one": 1, "two": 2}}
    overlay = {"extensions": ["b"], "nested": {"two": 3, "three": 4}}

    merged = merge_settings(base, overlay)

    assert merged["extensions"] == ["b"]
    assert merged["nested"] == {"one": 1, "two": 3, "three": 4}
