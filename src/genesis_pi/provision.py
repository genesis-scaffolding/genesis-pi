"""Materialisation of the launcher's contract into the sandbox profile.

The consumer side of the provisioning contract. It validates the
manifest, validates the credential files in the working directory, and
places the launcher's non-secret configuration where pi looks for it.

Three rules hold everywhere in this module:

* it never writes a secret (no token, no password, no credential file);
* it never writes into the working directory's ``.pi/`` (it only reads);
* it never rewrites an address (it only rejects the shapes that cannot
  work from inside the sandbox).
"""

from __future__ import annotations

import json
import os
import shlex
from dataclasses import dataclass, field
from pathlib import Path

from genesis_pi.contract import (
    CREDENTIAL_FILES,
    DEFAULT_FRONTDOOR_BIND,
    DEFAULT_FRONTDOOR_PORT,
    REQUIRED_CREDENTIAL_FILES,
    ContractError,
    Manifest,
    load_manifest,
    validate_credential_document,
    validate_credential_yaml,
)

#: The front door's environment keys the contract may set. pi-web's own
#: namespace is passed through so a new pi-web release does not need a
#: change here; anything else is ignored with a warning.
KNOWN_FRONTDOOR_KEYS = frozenset(
    {
        "PORT",
        "PI_CODING_AGENT_DIR",
        "PI_OFFLINE",
        "PI_PROVISION_REQUIRED",
        "PI_SKIP_VERSION_CHECK",
        "PI_TELEMETRY",
    }
)

#: Files in the contract root that are copied into the agent directory.
MODEL_FILE = "models.json"
SETTINGS_FILE = "settings.json"
FRONTDOOR_ENV_FILE = "frontdoor.env"


@dataclass
class Report:
    """What the consumer did, what it checked and what it refused."""

    mode: str = "contract"
    contract_root: str | None = None
    workspace: str | None = None
    agent_dir: str | None = None
    violations: list[str] = field(default_factory=list)
    warnings: list[str] = field(default_factory=list)
    written: list[str] = field(default_factory=list)
    unchanged: list[str] = field(default_factory=list)
    checked: list[str] = field(default_factory=list)
    frontdoor_env_keys: list[str] = field(default_factory=list)
    frontdoor_port: int = DEFAULT_FRONTDOOR_PORT
    frontdoor_bind: str = DEFAULT_FRONTDOOR_BIND
    endpoints: list[str] = field(default_factory=list)

    @property
    def ok(self) -> bool:
        """The contract holds when nothing violated it.

        Derived, never set: no code path can forget to update it.
        """
        return not self.violations

    def to_dict(self) -> dict[str, object]:
        """Return the report as a JSON-serialisable dictionary."""
        return {
            "ok": self.ok,
            "mode": self.mode,
            "contract_root": self.contract_root,
            "workspace": self.workspace,
            "agent_dir": self.agent_dir,
            "violations": list(self.violations),
            "warnings": list(self.warnings),
            "written": list(self.written),
            "unchanged": list(self.unchanged),
            "checked": list(self.checked),
            "frontdoor_env_keys": list(self.frontdoor_env_keys),
            "frontdoor_port": self.frontdoor_port,
            "frontdoor_bind": self.frontdoor_bind,
            "endpoints": list(self.endpoints),
        }


def read_frontdoor_env(path: Path) -> tuple[dict[str, str], list[str]]:
    """Parse a ``frontdoor.env`` file into an environment mapping.

    Returns the mapping and the list of warnings. The values are never
    reported, only the key names.
    """
    env: dict[str, str] = {}
    warnings: list[str] = []
    try:
        text = path.read_text(encoding="utf-8")
    except OSError as error:
        return env, [f"{path.name}: cannot be read ({error})"]

    for number, line in enumerate(text.splitlines(), start=1):
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        if stripped.startswith("export "):
            stripped = stripped[len("export ") :].strip()
        key, separator, value = stripped.partition("=")
        key = key.strip()
        if not separator or not key:
            warnings.append(f"{path.name}:{number}: ignored, not a KEY=VALUE line")
            continue
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
            value = value[1:-1]
        if key not in KNOWN_FRONTDOOR_KEYS and not key.startswith("PI_WEB_"):
            warnings.append(f"{path.name}:{number}: ignored unknown key {key}")
            continue
        env[key] = value
    return env, warnings


def write_env_file(path: Path, env: dict[str, str]) -> bool:
    """Write an environment mapping as a sourceable shell file.

    Returns False when the file already had that content, so the caller
    can report the file as unchanged.
    """
    lines = ["# Written by pi-provision. Contains secrets: keep it private."]
    for key in sorted(env):
        lines.append(f"export {key}={shlex.quote(env[key])}")
    payload = "\n".join(lines) + "\n"
    if path.exists() and path.read_text(encoding="utf-8") == payload:
        return False
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(payload, encoding="utf-8")
    os.chmod(path, 0o600)
    return True


def merge_settings(base: dict, overlay: dict) -> dict:
    """Merge the contract's settings overlay over the baked settings.

    Nested objects are merged key by key; every other value replaces.
    """
    merged = dict(base)
    for key, value in overlay.items():
        if isinstance(value, dict) and isinstance(merged.get(key), dict):
            merged[key] = merge_settings(merged[key], value)
        else:
            merged[key] = value
    return merged


def _write_json(path: Path, data: object, report: Report) -> None:
    """Write JSON to ``path`` unless the content is already there."""
    payload = json.dumps(data, indent=2, sort_keys=True) + "\n"
    if path.exists() and path.read_text(encoding="utf-8") == payload:
        report.unchanged.append(str(path))
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(payload, encoding="utf-8")
    report.written.append(str(path))


def required_credential_files(contract_root: Path) -> list[str]:
    """Return the credential files the workspace must carry.

    The core cluster CLIs are always required. Everything the launcher
    ships in the contract root's ``cli/`` directory is required too:
    the launcher declared it, so its absence in the workspace is a
    contract violation.
    """
    required = set(REQUIRED_CREDENTIAL_FILES)
    cli_dir = contract_root / "cli"
    if cli_dir.is_dir():
        for entry in sorted(cli_dir.iterdir()):
            if entry.is_file() and entry.name in CREDENTIAL_FILES:
                required.add(entry.name)
    return sorted(required)


def check_credentials(workspace: Path, contract_root: Path | None, report: Report) -> None:
    """Validate the credential files in the workspace's ``.pi/`` directory."""
    pi_dir = workspace / ".pi"
    required = set(REQUIRED_CREDENTIAL_FILES)
    if contract_root is not None:
        required.update(required_credential_files(contract_root))

    for name in sorted(required):
        path = pi_dir / name
        if path.is_file():
            report.checked.append(str(path))
        else:
            report.violations.append(f"{path}: required credential file is missing from the workspace")

    if not pi_dir.is_dir():
        return

    for name in sorted(CREDENTIAL_FILES):
        path = pi_dir / name
        if not path.is_file():
            continue
        if str(path) not in report.checked:
            report.checked.append(str(path))
        try:
            text = path.read_text(encoding="utf-8")
        except OSError as error:
            report.violations.append(f"{path}: cannot be read ({error})")
            continue
        if name.endswith(".yaml"):
            report.violations.extend(validate_credential_yaml(name, text))
            continue
        try:
            data = json.loads(text)
        except json.JSONDecodeError as error:
            report.violations.append(f"{path}: is not valid JSON ({error})")
            continue
        report.violations.extend(validate_credential_document(name, data))


def materialise(manifest: Manifest, contract_root: Path, agent_dir: Path, report: Report) -> None:
    """Place the contract's non-secret configuration into the profile."""
    models_source = contract_root / MODEL_FILE
    if models_source.is_file():
        try:
            models = json.loads(models_source.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError) as error:
            report.violations.append(f"{models_source}: cannot be used ({error})")
        else:
            report.checked.append(str(models_source))
            _write_json(agent_dir / MODEL_FILE, models, report)

    settings_source = contract_root / SETTINGS_FILE
    if settings_source.is_file():
        try:
            overlay = json.loads(settings_source.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError) as error:
            report.violations.append(f"{settings_source}: cannot be used ({error})")
        else:
            if not isinstance(overlay, dict):
                report.violations.append(f"{settings_source}: must be a JSON object")
            else:
                report.checked.append(str(settings_source))
                target = agent_dir / SETTINGS_FILE
                base: dict = {}
                if target.is_file():
                    try:
                        loaded = json.loads(target.read_text(encoding="utf-8"))
                    except json.JSONDecodeError:
                        loaded = {}
                    if isinstance(loaded, dict):
                        base = loaded
                _write_json(target, merge_settings(base, overlay), report)


def resolve_workspace(manifest: Manifest | None, workspace: Path | None) -> Path:
    """Pick the workspace to validate.

    An explicit workspace wins; otherwise the manifest names it; and
    the current directory is the last resort.
    """
    if workspace is not None:
        return workspace
    if manifest is not None and manifest.workspace:
        return Path(manifest.workspace)
    return Path.cwd()


def validate(
    contract_root: Path | None,
    workspace: Path | None = None,
    agent_dir: Path | None = None,
) -> Report:
    """Validate the contract without changing anything.

    An absent contract root is development mode: a warning, not a
    violation.
    """
    report = Report(mode="development" if contract_root is None else "contract")
    report.agent_dir = str(agent_dir) if agent_dir else None
    manifest: Manifest | None = None

    if contract_root is None or not contract_root.is_dir():
        report.workspace = str(resolve_workspace(None, workspace))
        report.warnings.append(f"no provisioning contract at {contract_root}; development mode")
        return report

    report.contract_root = str(contract_root)
    manifest_path = contract_root / "manifest.json"
    if not manifest_path.is_file():
        report.workspace = str(resolve_workspace(None, workspace))
        report.violations.append(f"{manifest_path}: the contract root has no manifest.json")
        return report

    try:
        result = load_manifest(manifest_path)
    except ContractError as error:
        report.workspace = str(resolve_workspace(None, workspace))
        report.violations.append(str(error))
        return report

    report.violations.extend(result.violations)
    report.warnings.extend(result.warnings)
    manifest = result.manifest
    assert manifest is not None
    report.checked.append(str(manifest_path))
    report.endpoints = sorted(manifest.endpoints)
    report.frontdoor_port = manifest.frontdoor.port
    report.frontdoor_bind = manifest.frontdoor.bind

    resolved_workspace = resolve_workspace(manifest, workspace)
    report.workspace = str(resolved_workspace)

    env_source = contract_root / FRONTDOOR_ENV_FILE
    if env_source.is_file():
        env, warnings = read_frontdoor_env(env_source)
        report.warnings.extend(warnings)
        report.frontdoor_env_keys = sorted(env)
        report.checked.append(str(env_source))

    check_credentials(resolved_workspace, contract_root, report)
    return report


def apply(
    contract_root: Path | None,
    workspace: Path | None = None,
    agent_dir: Path | None = None,
    env_file: Path | None = None,
) -> Report:
    """Validate the contract and materialise its non-secret configuration.

    Idempotent: running it twice leaves the profile in the same state
    and reports the second run's files as unchanged.
    """
    report = validate(contract_root, workspace, agent_dir)
    if contract_root is None or not contract_root.is_dir():
        return report
    if report.violations:
        return report

    manifest_path = contract_root / "manifest.json"
    result = load_manifest(manifest_path)
    manifest = result.manifest
    assert manifest is not None
    assert agent_dir is not None

    materialise(manifest, contract_root, agent_dir, report)

    env_source = contract_root / FRONTDOOR_ENV_FILE
    if env_file is not None:
        env: dict[str, str] = {}
        # The manifest states the front door's shape; the env file may
        # override it. The image's own defaults are the fallback.
        env["PORT"] = str(manifest.frontdoor.port)
        env["PI_WEB_HOSTNAME"] = manifest.frontdoor.bind
        if env_source.is_file():
            file_env, _ = read_frontdoor_env(env_source)
            env.update(file_env)
        if write_env_file(env_file, env):
            report.written.append(str(env_file))
        else:
            report.unchanged.append(str(env_file))

    return report
