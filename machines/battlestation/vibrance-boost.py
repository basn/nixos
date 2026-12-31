"""On-demand Umbriel screen effect for battlestation's DP-1."""

import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys


OUTPUT = "DP-1"
# Match gamma-boost's connector and monitor identity.
DESCRIPTION = "Samsung Electric Company Odyssey G5 HNAX900314 (DP-1)"
PRESETS = {level: f"battlestation-vibrance-{level}" for level in ("natural", "vivid", "extreme")}


class VibranceError(Exception):
    pass


def umbriel(*args):
    result = subprocess.run(["umbriel", *args], capture_output=True, text=True, timeout=5)
    if result.returncode:
        raise VibranceError(result.stderr.strip() or f"umbriel {args[0]} failed")
    return result.stdout


def check_monitor():
    outputs = json.loads(umbriel("outputs", "--json"))
    matches = [
        output
        for output in outputs
        if output["name"] == OUTPUT and output["description"] == DESCRIPTION
    ]
    if len(matches) != 1:
        raise VibranceError(f"expected exactly one {OUTPUT} with the configured Odyssey G5 identity")


def effects():
    snapshot = json.loads(umbriel("effects", "--json"))
    slots = [
        owner["slots"]["screen"]
        for owner in snapshot["owners"]
        if owner["type"] == "output" and owner["name"] == OUTPUT
    ]
    if len(slots) != 1:
        raise VibranceError(f"could not inspect the {OUTPUT} screen-effect slot")
    states = {
        preset["name"]: preset["state"]
        for preset in snapshot["presets"]
        if preset["kind"] == "screen"
    }
    return slots[0], states


def owned(slot):
    return slot["source"] == "runtime" and not slot["pool"] and slot["name"] in PRESETS.values()


def remembered(state_path):
    try:
        level = state_path.read_text().strip()
    except FileNotFoundError:
        return "natural"
    return level if level in PRESETS else "natural"


def set_preset(name):
    umbriel("msg", "effect-screen-set", name, "--output", OUTPUT)


def change_vibrance(command, state_path):
    check_monitor()
    slot, states = effects()
    ours = owned(slot)
    occupied = slot["name"] or slot["pool"] or slot["suppressed"] or slot["source"] == "runtime"
    if occupied and not ours:
        raise VibranceError(f"{OUTPUT} has an unrelated screen effect or override; left it alone")

    if command == "toggle":
        command = "normal" if ours and not slot["suppressed"] else remembered(state_path)
    if command == "normal":
        if ours:
            umbriel("msg", "effect-screen-reset", OUTPUT)
        return

    name = PRESETS[command]
    if states.get(name) not in ("compiled", "unreferenced"):
        state = states.get(name, "missing")
        raise VibranceError(f"{name} is {state}; check Umbriel's effect configuration and logs")

    set_preset(name)
    check_monitor()
    selected, updated_states = effects()
    if not owned(selected) or selected["name"] != name or selected["suppressed"]:
        raise VibranceError(f"Umbriel did not leave {name} active on {OUTPUT}")
    if updated_states.get(name) != "compiled":
        # Acknowledging a selection does not mean its shader worked.
        state = updated_states.get(name, "missing")
        if ours and not slot["suppressed"] and updated_states.get(slot["name"]) == "compiled":
            set_preset(slot["name"])
        else:
            umbriel("msg", "effect-screen-reset", OUTPUT)
        raise VibranceError(f"{name} is {state}; check Umbriel's shader diagnostics")

    pending = state_path.with_suffix(".tmp")
    pending.write_text(f"{command}\n")
    pending.replace(state_path)


def main():
    parser = argparse.ArgumentParser(
        prog="vibrance-boost", description=f"Control vibrance on {OUTPUT} in the Umbriel session."
    )
    parser.add_argument("command", choices=("normal", *PRESETS, "toggle"))
    args = parser.parse_args()
    try:
        runtime = Path(os.environ.get("XDG_RUNTIME_DIR", ""))
        if not runtime.is_absolute():
            raise VibranceError("XDG_RUNTIME_DIR must be an absolute path")
        address = os.environ.get("UMBRIEL_SOCKET")
        if not address:
            display = os.environ.get("WAYLAND_DISPLAY")
            if not display:
                raise VibranceError("run inside an Umbriel session")
            address = runtime / f"umbriel-{display}.sock"
        address = str(Path(address).resolve())
        os.environ["UMBRIEL_SOCKET"] = address
        session = hashlib.sha256(os.fsencode(address)).hexdigest()[:16]
        base = runtime / f"vibrance-boost-{session}"
        # Serialize shortcuts and terminal invocations for the same compositor.
        with base.with_suffix(".lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            change_vibrance(args.command, base.with_suffix(".last"))
    except (VibranceError, OSError, subprocess.TimeoutExpired, ValueError, KeyError, TypeError) as error:
        print(f"vibrance-boost: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
