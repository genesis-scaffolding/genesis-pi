"""The provisioning contract: manifest schema, validation rules, address rules.

Pure functions only. Nothing here touches the filesystem; the caller
(``genesis_pi.provision``) supplies the data.

The contract has one producer (the genesis agent launcher, not built
here) and one consumer (this package). The launcher knows the sandbox's
network view, so it writes the addresses that are correct from inside
the sandbox. The image never rewrites an address; it only rejects the
shapes that cannot work from inside a sandbox.
"""

from __future__ import annotations

import ipaddress
import json
from dataclasses import dataclass, field
from pathlib import Path
from urllib.parse import urlparse

SCHEMA = "genesis-pi/provision/1"

DEFAULT_FRONTDOOR_PORT = 30141
DEFAULT_FRONTDOOR_BIND = "0.0.0.0"

#: The endpoint that must be present: without a model channel the agent
#: cannot work at all.
REQUIRED_ENDPOINTS = ("model_gateway",)

#: The CLI credential files the CLIs read from the working directory.
#: Each entry maps the file name to the host fields it carries. A host
#: field that points at a loopback address means the launcher wrote an
#: address that is wrong from inside the sandbox.
CREDENTIAL_FILES: dict[str, tuple[str, ...]] = {
    "gac-tokens.json": ("api_host",),
    "genesis-tokens.json": ("api_host",),
    "gmail-config.json": (),
    "gmail-tokens.json": (),
    "ntfy-config.yaml": ("default_host",),
    "web-config.json": ("server",),
}

#: The credential files that must be present in the workspace's ``.pi/``
#: directory. The launcher can tighten this by shipping the files in the
#: contract root's ``cli/`` directory: every file it ships becomes
#: required.
REQUIRED_CREDENTIAL_FILES: tuple[str, ...] = ("gac-tokens.json", "genesis-tokens.json")


class ContractError(Exception):
    """The contract is unreadable or malformed."""


@dataclass(frozen=True)
class FrontDoor:
    """The front door's shape, as the launcher wants it."""

    port: int = DEFAULT_FRONTDOOR_PORT
    bind: str = DEFAULT_FRONTDOOR_BIND


@dataclass(frozen=True)
class Manifest:
    """A validated provisioning manifest."""

    schema: str
    workspace: str | None = None
    endpoints: dict[str, str] = field(default_factory=dict)
    frontdoor: FrontDoor = field(default_factory=FrontDoor)


@dataclass(frozen=True)
class ValidationResult:
    """The outcome of validating one manifest."""

    manifest: Manifest | None = None
    violations: tuple[str, ...] = ()
    warnings: tuple[str, ...] = ()

    @property
    def ok(self) -> bool:
        return not self.violations


def normalise_host(host: str) -> str:
    """Strip the port and the brackets from a host string.

    A credential file may hold a bare ``host:port`` (``127.0.0.1:8766``)
    as well as a URL. Both forms have to be recognised.
    """
    cleaned = host.strip().lower()
    if not cleaned:
        return ""
    if cleaned.startswith("["):
        end = cleaned.find("]")
        if end != -1:
            return cleaned[1:end]
        return cleaned
    if cleaned.count(":") == 1:
        return cleaned.split(":", 1)[0]
    return cleaned


def is_loopback_host(host: str) -> bool:
    """Return True when the host names this machine's loopback interface.

    ``127.0.0.1``, ``localhost`` and ``::1`` mean "the sandbox itself".
    An endpoint written that way is unreachable from inside the
    sandbox, so the image rejects it loudly.
    """
    cleaned = normalise_host(host)
    if not cleaned:
        return False
    if cleaned in ("localhost", "localhost.localdomain") or cleaned.endswith(".localhost"):
        return True
    try:
        address = ipaddress.ip_address(cleaned)
    except ValueError:
        return False
    return address.is_loopback


def is_unspecified_host(host: str) -> bool:
    """Return True when the host is the unspecified address.

    ``0.0.0.0`` and ``::`` mean "every interface of this machine", which
    for an endpoint is as wrong as a loopback address: it points at the
    sandbox, not at the service.
    """
    cleaned = normalise_host(host)
    if not cleaned:
        return False
    try:
        address = ipaddress.ip_address(cleaned)
    except ValueError:
        return False
    return address.is_unspecified


def is_local_host(host: str) -> bool:
    """Return True when the host means this sandbox.

    Loopback or unspecified: both point at the sandbox itself.
    """
    return is_loopback_host(host) or is_unspecified_host(host)


def validate_endpoint(name: str, value: object) -> list[str]:
    """Return the violations for one endpoint value."""
    if not isinstance(value, str) or not value.strip():
        return [f"endpoints.{name}: must be a non-empty string"]
    parsed = urlparse(value.strip())
    if parsed.scheme not in ("http", "https"):
        return [f"endpoints.{name}: must be an absolute http or https URL"]
    host = parsed.hostname or ""
    if not host:
        return [f"endpoints.{name}: has no host"]
    if is_loopback_host(host):
        return [f"endpoints.{name}: {host} is a loopback address; it points at the sandbox, not at the service"]
    if is_unspecified_host(host):
        return [f"endpoints.{name}: {host} is the unspecified address; it points at the sandbox, not at the service"]
    return []


def validate_manifest(data: object) -> ValidationResult:
    """Validate a parsed manifest document.

    Returns the manifest and the list of violations. A violation means
    the image must refuse to serve.
    """
    violations: list[str] = []
    warnings: list[str] = []

    if not isinstance(data, dict):
        return ValidationResult(violations=("manifest: must be a JSON object",))

    schema = data.get("schema")
    if schema != SCHEMA:
        violations.append(f"schema: must be {SCHEMA!r}, got {schema!r}")

    workspace = data.get("workspace")
    if workspace is not None:
        if not isinstance(workspace, str) or not workspace.startswith("/"):
            violations.append("workspace: must be an absolute path")
        else:
            workspace = workspace.rstrip("/") or "/"

    raw_endpoints = data.get("endpoints", {})
    endpoints: dict[str, str] = {}
    if not isinstance(raw_endpoints, dict):
        violations.append("endpoints: must be an object")
        raw_endpoints = {}
    for name in REQUIRED_ENDPOINTS:
        if name not in raw_endpoints:
            violations.append(f"endpoints.{name}: required")
    for name, value in raw_endpoints.items():
        endpoint_violations = validate_endpoint(str(name), value)
        violations.extend(endpoint_violations)
        if not endpoint_violations and isinstance(value, str):
            endpoints[str(name)] = value.strip()

    raw_frontdoor = data.get("frontdoor", {})
    frontdoor = FrontDoor()
    if not isinstance(raw_frontdoor, dict):
        violations.append("frontdoor: must be an object")
    else:
        port = raw_frontdoor.get("port", DEFAULT_FRONTDOOR_PORT)
        if isinstance(port, bool) or not isinstance(port, int):
            violations.append("frontdoor.port: must be an integer")
        elif not 1 <= port <= 65535:
            violations.append("frontdoor.port: must be between 1 and 65535")
        else:
            frontdoor = FrontDoor(port=port, bind=frontdoor.bind)
        bind = raw_frontdoor.get("bind", DEFAULT_FRONTDOOR_BIND)
        if not isinstance(bind, str) or not bind.strip():
            violations.append("frontdoor.bind: must be a non-empty string")
        else:
            frontdoor = FrontDoor(port=frontdoor.port, bind=bind.strip())

    unknown = sorted(set(data) - {"schema", "workspace", "endpoints", "frontdoor"})
    for key in unknown:
        warnings.append(f"manifest: unknown key {key!r} ignored")

    manifest = Manifest(
        schema=str(schema),
        workspace=workspace if isinstance(workspace, str) else None,
        endpoints=endpoints,
        frontdoor=frontdoor,
    )
    return ValidationResult(manifest=manifest, violations=tuple(violations), warnings=tuple(warnings))


def load_manifest(path: Path) -> ValidationResult:
    """Read and validate the manifest at ``path``."""
    try:
        raw = path.read_text(encoding="utf-8")
    except OSError as error:
        raise ContractError(f"cannot read {path}: {error}") from error
    try:
        data = json.loads(raw)
    except json.JSONDecodeError as error:
        raise ContractError(f"{path} is not valid JSON: {error}") from error
    return validate_manifest(data)


def validate_credential_document(name: str, data: object) -> list[str]:
    """Return the violations for one credential document.

    Only the host fields are inspected. The token values are never read
    and never reported.
    """
    fields = CREDENTIAL_FILES.get(name, ())
    if not fields:
        return []
    if not isinstance(data, dict):
        return [f"{name}: must be a JSON object"]
    violations: list[str] = []
    for field_name in fields:
        value = data.get(field_name)
        if value is None:
            continue
        if not isinstance(value, str) or not value.strip():
            violations.append(f"{name}.{field_name}: must be a non-empty string")
            continue
        host = urlparse(value.strip()).hostname or value.strip()
        if is_loopback_host(host):
            violations.append(
                f"{name}.{field_name}: {host} is a loopback address; "
                "the launcher must write the sandbox-internal address"
            )
        elif is_unspecified_host(host):
            violations.append(
                f"{name}.{field_name}: {host} is the unspecified address; "
                "the launcher must write the sandbox-internal address"
            )
    return violations


def validate_credential_yaml(name: str, text: str) -> list[str]:
    """Return the violations for a YAML credential document.

    The document is parsed as a flat ``key: value`` mapping; a full YAML
    parser is not needed for the host fields and is not worth a
    dependency in the image.
    """
    fields = CREDENTIAL_FILES.get(name, ())
    if not fields:
        return []
    values: dict[str, str] = {}
    for line in text.splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("#") or ":" not in stripped:
            continue
        key, _, value = stripped.partition(":")
        values[key.strip()] = value.strip().strip("\"'")
    violations: list[str] = []
    for field_name in fields:
        value = values.get(field_name)
        if value is None:
            continue
        host = urlparse(value).hostname or value
        if is_loopback_host(host):
            violations.append(
                f"{name}.{field_name}: {host} is a loopback address; "
                "the launcher must write the sandbox-internal address"
            )
        elif is_unspecified_host(host):
            violations.append(
                f"{name}.{field_name}: {host} is the unspecified address; "
                "the launcher must write the sandbox-internal address"
            )
    return violations
