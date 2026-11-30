"""The ``pi-provision`` command line interface.

Two commands:

``validate``
    check the contract and report, without changing anything.

``apply``
    check the contract, place the launcher's non-secret configuration in
    the profile, and optionally write the front door's environment to a
    file the entrypoint can source.

Exit codes: 0 when the contract holds, 1 when it does not, 2 on a usage
error.
"""

from __future__ import annotations

import argparse
import json
import os
import sys
from pathlib import Path

from genesis_pi import __version__
from genesis_pi.provision import Report, apply, validate

EXIT_OK = 0
EXIT_VIOLATION = 1
EXIT_USAGE = 2

DEFAULT_CONTRACT_ROOT = Path.home() / ".pi" / "launcher"


def default_agent_dir() -> Path:
    """Return pi's agent directory for the current home."""
    override = os.environ.get("PI_CODING_AGENT_DIR", "").strip()
    if override:
        return Path(override)
    return Path.home() / ".pi" / "agent"


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="pi-provision",
        description="Validate and materialise the genesis-pi provisioning contract.",
    )
    parser.add_argument("--version", action="version", version=f"pi-provision {__version__}")
    commands = parser.add_subparsers(dest="command", required=True)

    for name, help_text in (
        ("validate", "validate the contract without changing anything"),
        ("apply", "validate the contract and materialise its configuration"),
    ):
        command = commands.add_parser(name, help=help_text)
        command.add_argument(
            "--contract-root",
            type=Path,
            default=None,
            help="the contract root (default: $HOME/.pi/launcher)",
        )
        command.add_argument(
            "--workspace",
            type=Path,
            default=None,
            help="the workspace to validate (default: the manifest's workspace, else the cwd)",
        )
        command.add_argument(
            "--agent-dir",
            type=Path,
            default=None,
            help="pi's agent directory (default: $PI_CODING_AGENT_DIR, else $HOME/.pi/agent)",
        )
        command.add_argument(
            "--json",
            action="store_true",
            help="print the report as JSON",
        )
        command.add_argument(
            "--quiet",
            action="store_true",
            help="print nothing; use the exit code",
        )
        if name == "apply":
            command.add_argument(
                "--env-file",
                type=Path,
                default=None,
                help="write the front door's environment to this file (mode 600)",
            )
    return parser


def print_report(report: Report, as_json: bool, quiet: bool) -> None:
    if quiet:
        return
    if as_json:
        print(json.dumps(report.to_dict(), indent=2, sort_keys=True))
        return
    for line in report.violations:
        print(f"VIOLATION: {line}")
    for line in report.warnings:
        print(f"WARNING: {line}")
    for line in report.written:
        print(f"wrote {line}")
    for line in report.unchanged:
        print(f"unchanged {line}")
    for line in report.checked:
        print(f"checked {line}")
    if report.frontdoor_env_keys:
        print(f"front door environment keys: {', '.join(report.frontdoor_env_keys)}")
    print(f"front door: {report.frontdoor_bind}:{report.frontdoor_port}")
    if report.endpoints:
        print(f"endpoints: {', '.join(report.endpoints)}")
    print("contract OK" if report.ok else "contract INVALID")


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    contract_root = args.contract_root
    if contract_root is None:
        contract_root = Path(os.environ.get("PI_CONTRACT_ROOT", "") or DEFAULT_CONTRACT_ROOT)
    agent_dir = args.agent_dir if args.agent_dir is not None else default_agent_dir()

    if args.command == "validate":
        report = validate(contract_root, args.workspace, agent_dir)
    else:
        report = apply(contract_root, args.workspace, agent_dir, args.env_file)

    print_report(report, args.json, args.quiet)
    if report.violations:
        return EXIT_VIOLATION
    return EXIT_OK


if __name__ == "__main__":
    sys.exit(main())
