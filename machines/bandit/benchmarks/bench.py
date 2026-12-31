#!/usr/bin/env python3
"""Serial Bandit inference comparison; stdlib only, never manages a server."""

import argparse
import json
import os
import platform
import re
import socket
import sys
from datetime import datetime, timezone
from pathlib import Path

from openai_wire import CheckError, Endpoint, integer, require, strict_json
from resources import Monitor, balanced_gate, boot_id, quiet_window, validate_gpu
from workloads import CONTEXTS, PROTOCOL, contract, performance, quality, summaries


PROFILES = ("gemma", "compact-mtp", "compact-dflash2", "balanced")
HERMES_MIN_CONTEXT = 64000  # Pinned Hermes Agent 1.0.6


def bounded_integer(lower, upper):
    def parse(value):
        try:
            number = int(value)
        except ValueError as error:
            raise argparse.ArgumentTypeError("expected an integer") from error
        if not lower <= number <= upper:
            raise argparse.ArgumentTypeError(f"expected {lower} through {upper}")
        return number

    return parse


def arguments():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    headroom = commands.add_parser("headroom", help="measure before loading Balanced")
    headroom.add_argument("--gpu", required=True)
    headroom.add_argument("--out", required=True, type=Path, help="new evidence JSON file")
    headroom.add_argument("--ram-mib", required=True, type=bounded_integer(1, 1_000_000))
    headroom.add_argument("--vram-mib", required=True, type=bounded_integer(1, 1_000_000))

    run = commands.add_parser("run", help="check one already-running profile")
    run.add_argument("--profile", required=True, choices=PROFILES)
    run.add_argument("--gpu", required=True)
    run.add_argument("--out", required=True, type=Path, help="new result directory")
    run.add_argument("--identity", required=True, type=Path, help="sanitized JSON provenance")
    run.add_argument("--url", default="http://127.0.0.1:8080/v1")
    run.add_argument("--model", default=None, help="exact ID in /v1/models (required for Strata)")
    run.add_argument("--key-env", help="name of environment variable holding the bearer token")
    run.add_argument("--headroom", type=Path, help="required for Balanced")
    run.add_argument("--reasoning-field", choices=("reasoning_content", "reasoning"),
                     default="reasoning_content")
    run.add_argument("--timeout", type=bounded_integer(5, 600), default=180, metavar="SECONDS")
    run.add_argument("--suite", choices=("all", "performance", "contract", "quality"), default="all")
    return parser.parse_args()


def provenance(path, profile, suite):
    info = strict_json(path.read_bytes())
    require(isinstance(info, dict) and info.get("profile") == profile
            and isinstance(info.get("engine"), str) and info["engine"].strip(),
            "identity must specify this profile and its engine version/revision")
    weights = info.get("weights")
    require(isinstance(weights, dict) and weights and all(
        name and "/" not in name and isinstance(digest, str) and re.fullmatch(r"[a-f0-9]{64}", digest)
        for name, digest in weights.items()
    ), "identity must identify model and draft artifacts with file names and SHA-256 digests")
    settings = info.get("settings")
    require(isinstance(settings, dict) and settings and integer(settings.get("context_per_slot"), 1),
            "identity must describe settings including context_per_slot")
    if suite in ("all", "performance"):
        require(settings["context_per_slot"] >= max(CONTEXTS), "configured slot is below 32k")
    return info


def write_json(path, data):
    with path.open("x", encoding="utf-8") as file:
        json.dump(data, file, indent=2, allow_nan=False)
        file.write("\n")


def collect_headroom(args):
    require(not args.out.exists(), "headroom output file already exists")
    evidence = {"schema": 1, "boot_id": boot_id(), "gpu": args.gpu,
                "budget_mib": {"ram": args.ram_mib, "vram": args.vram_mib},
                "samples": quiet_window(args.gpu)}
    write_json(args.out, evidence)
    balanced_gate(args.out, args.gpu)
    print(f"Balanced allocation budgets fit measured pre-load headroom: {args.out}")
    return 0


def run(args):
    info = provenance(args.identity, args.profile, args.suite)
    model = args.model
    if model is None and args.profile == "gemma":
        model = "gemma-4-12b-local"
    require(model and model.strip(), "specify --model for this Strata endpoint")
    require((args.profile == "balanced") == (args.headroom is not None),
            "--headroom is required only for Balanced")
    gate = balanced_gate(args.headroom, args.gpu) if args.headroom else None
    key = os.environ.get(args.key_env) if args.key_env else None
    require(not args.key_env or (key and all(32 < ord(char) < 127 for char in key)),
            "bearer token environment variable missing or invalid")

    # Validate everything, including the numeric same-host URL, before creating
    # artifacts or contacting the inference service.
    endpoint = Endpoint(args.url, model, key, args.reasoning_field, None, args.timeout)
    endpoint.check_local()
    args.out.mkdir(mode=0o700)
    write_json(args.out / "run.json", {
        "protocol": PROTOCOL, "created_utc": datetime.now(timezone.utc).isoformat(),
        "boot_id": boot_id(), "kernel": platform.release(), "machine": platform.machine(),
        "python": platform.python_version(), "endpoint": args.url, "model": model,
        "gpu": args.gpu, "identity": info, "suite": args.suite,
        "timeout_s": args.timeout, "reasoning_field": args.reasoning_field,
        "uses_bearer": bool(key),
    })
    if gate is not None:
        write_json(args.out / "balanced-headroom.json", gate)
    results = []
    failures = []
    outcome = "complete"
    with (args.out / "requests.jsonl").open("x", encoding="utf-8") as requests, \
            (args.out / "resources.jsonl").open("x", encoding="utf-8") as telemetry:
        def emit(row):
            print(json.dumps(row, allow_nan=False), file=requests, flush=True)
            if row["phase"] == "performance" and "failure" not in row:
                results.append(row)
            if row["phase"] == "verdict" and not row["passed"]:
                failures.append((row["mode"], row["case"], row["failure"]))

        try:
            quiet = quiet_window(args.gpu)
            write_json(args.out / "quiet.json", quiet)
            if args.headroom:
                balanced_gate(args.headroom, args.gpu)
            with Monitor(args.gpu, telemetry, quiet[0]) as guard:
                endpoint.guard = guard
                ids, model_entry = endpoint.models()
                discovery = {"phase": "models", "ids": ids}
                if args.profile != "gemma":
                    reported = model_entry.get("context_length")
                    require(integer(reported, 1), "Strata /v1/models lacks a valid served context")
                    expected = info["settings"]["context_per_slot"]
                    require(reported == expected,
                            f"Strata advertises {reported} context tokens; identity specifies {expected}")
                    discovery.update(context_length=reported,
                                     hermes_context_minimum_met=reported >= HERMES_MIN_CONTEXT)
                emit(discovery)
                if args.suite in ("all", "performance"):
                    performance(endpoint, args.profile, emit)
                if args.suite in ("all", "contract"):
                    contract(endpoint, args.profile, emit)
                if args.suite in ("all", "quality"):
                    quality(endpoint, args.profile, emit)
        except (CheckError, OSError, KeyboardInterrupt) as error:
            reason = "interrupted" if isinstance(error, KeyboardInterrupt) else str(error)
            emit({"phase": "abort", "failure": reason})
            outcome = "aborted"
            print(f"Run aborted: {reason}", file=sys.stderr)

    speed = summaries(results) if args.suite in ("all", "performance") else []
    missing_comparison = any(group[metric]["n"] < group["planned"]
                             for group in speed for metric in ("ttft_ms", "prefill_tps", "decode_tps"))
    write_json(args.out / "summary.json", {
        "status": outcome, "performance": speed,
        "incomplete_comparison": missing_comparison,
        "contract_failures": failures,
    })
    print(f"{outcome}: {args.profile}; results: {args.out / 'summary.json'}")
    return 2 if outcome != "complete" or failures or missing_comparison else 0


def main():
    os.umask(0o077)
    args = arguments()
    try:
        require(socket.gethostname().split(".", 1)[0] == "bandit", "run on Bandit itself")
        validate_gpu(args.gpu)
        if args.command == "headroom":
            return collect_headroom(args)
        return run(args)
    except (CheckError, OSError) as error:
        print(f"Cannot proceed: {error}", file=sys.stderr)
        return 2
    except KeyboardInterrupt:
        return 130


if __name__ == "__main__":
    sys.exit(main())
