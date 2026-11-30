"""The manifest schema and the address rules."""

from __future__ import annotations

import json

import pytest

from genesis_pi.contract import (
    SCHEMA,
    ContractError,
    is_local_host,
    is_loopback_host,
    is_unspecified_host,
    load_manifest,
    validate_credential_document,
    validate_credential_yaml,
    validate_manifest,
)

VALID_MANIFEST = {
    "schema": SCHEMA,
    "workspace": "/workspace",
    "endpoints": {
        "model_gateway": "http://bifrost.genesis.svc.cluster.local:8090/v1",
        "genesis_api": "http://genesis-api.genesis.svc.cluster.local:8765",
    },
    "frontdoor": {"port": 30141, "bind": "0.0.0.0"},
}


def test_valid_manifest_passes():
    result = validate_manifest(VALID_MANIFEST)

    assert result.ok
    assert result.violations == ()
    assert result.manifest is not None
    assert result.manifest.workspace == "/workspace"
    assert result.manifest.frontdoor.port == 30141
    assert result.manifest.frontdoor.bind == "0.0.0.0"


def test_wrong_schema_is_a_violation():
    manifest = dict(VALID_MANIFEST, schema="genesis-pi/provision/2")

    result = validate_manifest(manifest)

    assert not result.ok
    assert any("schema" in violation for violation in result.violations)


def test_missing_model_gateway_is_a_violation():
    manifest = dict(VALID_MANIFEST, endpoints={"genesis_api": "http://api.example.com"})

    result = validate_manifest(manifest)

    assert not result.ok
    assert any("model_gateway" in violation for violation in result.violations)


def test_loopback_endpoint_is_rejected():
    manifest = dict(
        VALID_MANIFEST,
        endpoints={"model_gateway": "http://127.0.0.1:8090/v1"},
    )

    result = validate_manifest(manifest)

    assert not result.ok
    assert any("loopback" in violation for violation in result.violations)


def test_localhost_endpoint_is_rejected():
    manifest = dict(
        VALID_MANIFEST,
        endpoints={"model_gateway": "http://localhost:8090/v1"},
    )

    result = validate_manifest(manifest)

    assert not result.ok


def test_ipv6_loopback_endpoint_is_rejected():
    manifest = dict(
        VALID_MANIFEST,
        endpoints={"model_gateway": "http://[::1]:8090/v1"},
    )

    result = validate_manifest(manifest)

    assert not result.ok


def test_relative_workspace_is_a_violation():
    manifest = dict(VALID_MANIFEST, workspace="workspace")

    result = validate_manifest(manifest)

    assert not result.ok
    assert any("workspace" in violation for violation in result.violations)


def test_relative_endpoint_is_a_violation():
    manifest = dict(VALID_MANIFEST, endpoints={"model_gateway": "/v1"})

    result = validate_manifest(manifest)

    assert not result.ok


def test_out_of_range_port_is_a_violation():
    manifest = dict(VALID_MANIFEST, frontdoor={"port": 70000, "bind": "0.0.0.0"})

    result = validate_manifest(manifest)

    assert not result.ok
    assert any("frontdoor.port" in violation for violation in result.violations)


def test_unknown_key_is_a_warning_not_a_violation():
    manifest = dict(VALID_MANIFEST, something_new={"a": 1})

    result = validate_manifest(manifest)

    assert result.ok
    assert any("something_new" in warning for warning in result.warnings)


def test_load_manifest_reports_malformed_json(tmp_path):
    path = tmp_path / "manifest.json"
    path.write_text("{not json", encoding="utf-8")

    with pytest.raises(ContractError):
        load_manifest(path)


def test_load_manifest_reads_a_valid_document(tmp_path):
    path = tmp_path / "manifest.json"
    path.write_text(json.dumps(VALID_MANIFEST), encoding="utf-8")

    result = load_manifest(path)

    assert result.ok
    assert result.manifest is not None
    assert result.manifest.endpoints["model_gateway"].endswith("/v1")


@pytest.mark.parametrize(
    "host",
    ["127.0.0.1", "127.1.2.3", "localhost", "LOCALHOST", "::1", "[::1]", "localhost.localdomain"],
)
def test_loopback_hosts_are_recognised(host):
    assert is_loopback_host(host)


@pytest.mark.parametrize("host", ["bifrost.genesis.svc.cluster.local", "10.0.0.1", "example.com"])
def test_remote_hosts_are_not_loopback(host):
    assert not is_loopback_host(host)


@pytest.mark.parametrize(
    "host",
    ["127.0.0.1:8766", "localhost:8766", "[::1]:8766", "127.0.0.1:80"],
)
def test_loopback_hosts_with_a_port_are_recognised(host):
    assert is_loopback_host(host)


@pytest.mark.parametrize("host", ["0.0.0.0", "0.0.0.0:8766", "::", "[::]:8766"])
def test_unspecified_hosts_are_not_loopback_but_are_local(host):
    assert not is_loopback_host(host)
    assert is_unspecified_host(host)
    assert is_local_host(host)


def test_an_unspecified_endpoint_is_rejected():
    manifest = dict(
        VALID_MANIFEST,
        endpoints={"model_gateway": "http://0.0.0.0:8090/v1"},
    )

    result = validate_manifest(manifest)

    assert not result.ok
    assert any("unspecified" in violation for violation in result.violations)


def test_an_unspecified_ipv6_endpoint_is_rejected():
    manifest = dict(
        VALID_MANIFEST,
        endpoints={"model_gateway": "http://[::]:8090/v1"},
    )

    result = validate_manifest(manifest)

    assert not result.ok
    assert any("unspecified" in violation for violation in result.violations)


def test_a_scheme_less_loopback_credential_address_is_rejected():
    violations = validate_credential_document("gac-tokens.json", {"api_host": "127.0.0.1:8766"})

    assert violations
    assert "loopback" in violations[0]


def test_a_scheme_less_localhost_credential_address_is_rejected():
    violations = validate_credential_document("gac-tokens.json", {"api_host": "localhost:8766"})

    assert violations
    assert "loopback" in violations[0]


def test_a_scheme_less_unspecified_credential_address_is_rejected():
    violations = validate_credential_document("gac-tokens.json", {"api_host": "0.0.0.0:8766"})

    assert violations
    assert "unspecified" in violations[0]


def test_credential_document_loopback_is_rejected():
    violations = validate_credential_document(
        "gac-tokens.json", {"access_token": "x", "api_host": "http://127.0.0.1:8766"}
    )

    assert violations
    assert "loopback" in violations[0]


def test_credential_document_remote_host_passes():
    violations = validate_credential_document(
        "gac-tokens.json",
        {"access_token": "x", "api_host": "http://gac-api.gac.svc.cluster.local:8766"},
    )

    assert violations == []


def test_credential_yaml_loopback_is_rejected():
    violations = validate_credential_yaml("ntfy-config.yaml", "default_host: 127.0.0.1:8092\n")

    assert violations
    assert "loopback" in violations[0]


def test_credential_yaml_unspecified_is_rejected():
    violations = validate_credential_yaml("ntfy-config.yaml", "default_host: 0.0.0.0:8092\n")

    assert violations
    assert "unspecified" in violations[0]
