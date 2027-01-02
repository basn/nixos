"""Read-only, fail-closed monitoring of the Bandit inference host."""

import json
import os
import re
import subprocess
import threading
import time
from contextlib import contextmanager
from pathlib import Path

from openai_wire import CheckError, integer, require, shutdown, strict_json


RAM_RESERVE = 8192
VRAM_RESERVE = 1024
QUIET_SAMPLES = 10
POLL_SECONDS = 1
SWAP_BUDGET = 32 * 1024 * 1024
HEADROOM_MAX_AGE = 30 * 60


def proc(path):
    return Path("/proc", path).read_text()


def psi(text):
    values = {}
    for line in text.splitlines():
        kind, *items = line.split()
        fields = dict(item.split("=", 1) for item in items)
        values[kind] = float(fields["avg10"])
    for kind in ("some", "full"):
        require(0 <= values[kind] <= 100, "invalid PSI sample")
    return values


def sample(gpu):
    try:
        fields = ("uuid,memory.total,memory.free,utilization.gpu,temperature.gpu,"
                  "driver_version,name")
        query = subprocess.run(
            ["nvidia-smi", "-i", gpu, f"--query-gpu={fields}", "--format=csv,noheader,nounits"],
            text=True, capture_output=True, timeout=3, check=True,
        )
        uuid, total, free, utilization, temperature, driver, name = (
            field.strip() for field in query.stdout.strip().split(",", 6))
        require(uuid == gpu, "nvidia-smi reported a different GPU UUID")
        mem = {parts[0].rstrip(":"): int(parts[1])
               for line in proc("meminfo").splitlines() if (parts := line.split())}
        vm = dict(line.split() for line in proc("vmstat").splitlines())
        page_bytes = os.sysconf("SC_PAGE_SIZE")
        result = {
            "monotonic_s": time.monotonic(),
            "gpu": uuid,
            "gpu_name": name,
            "gpu_driver": driver,
            "vram_total_mib": int(total),
            "vram_free_mib": int(free),
            "gpu_util_percent": int(utilization),
            "gpu_temp_c": int(temperature),
            "ram_total_mib": mem["MemTotal"] // 1024,
            "ram_available_mib": mem["MemAvailable"] // 1024,
            "swap_used_mib": (mem["SwapTotal"] - mem["SwapFree"]) // 1024,
            "swap_in_bytes": int(vm["pswpin"]) * page_bytes,
            "swap_out_bytes": int(vm["pswpout"]) * page_bytes,
            "oom_kills": int(vm["oom_kill"]),
            "memory_psi_avg10": psi(proc("pressure/memory")),
            "io_psi_avg10": psi(proc("pressure/io")),
        }
        require(0 <= result["gpu_util_percent"] <= 100
                and 0 <= result["vram_free_mib"] <= result["vram_total_mib"]
                and 0 <= result["ram_available_mib"] <= result["ram_total_mib"]
                and result["swap_used_mib"] >= 0, "invalid resource sample")
        return result
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        raise CheckError(f"resource telemetry unavailable: {type(error).__name__}") from error


def enforce(current, initial, quiet=False):
    require(current["vram_free_mib"] >= VRAM_RESERVE, "VRAM below 1 GiB reserve")
    require(current["ram_available_mib"] >= RAM_RESERVE, "available RAM below 8 GiB reserve")
    require(current["memory_psi_avg10"]["some"] < 5
            and current["memory_psi_avg10"]["full"] < 0.5, "memory PSI exceeded limit")
    require(current["io_psi_avg10"]["full"] < 5, "I/O PSI exceeded limit")
    require(current["gpu_temp_c"] < 83, "GPU reached 83 °C limit")
    require(current["oom_kills"] == initial["oom_kills"], "host OOM counter changed")
    swap_in = current["swap_in_bytes"] - initial["swap_in_bytes"]
    swap_out = current["swap_out_bytes"] - initial["swap_out_bytes"]
    require(swap_in >= 0 and swap_out >= 0 and swap_in + swap_out <= SWAP_BUDGET,
            "swap traffic exceeded 32 MiB or counter reset")
    require(current["swap_used_mib"] - initial["swap_used_mib"] <= 32,
            "swap use grew by over 32 MiB")
    if quiet:
        require(current["gpu_util_percent"] <= 10, "GPU busy in quiet preflight")


def quiet_window(gpu, collect=sample, wait=time.sleep):
    rows = []
    for index in range(QUIET_SAMPLES):
        if index:
            wait(POLL_SECONDS)
        current = collect(gpu)
        enforce(current, rows[0] if rows else current, quiet=True)
        rows.append(current)
    return rows


def boot_id():
    return proc("sys/kernel/random/boot_id").strip()


def validate_gpu(gpu):
    require(re.fullmatch(r"GPU-[0-9a-fA-F-]+", gpu), "specify a physical NVIDIA GPU UUID")


def balanced_gate(path, gpu, now=None, boot=None):
    evidence = strict_json(Path(path).read_bytes())
    now = time.monotonic() if now is None else now
    boot = boot_id() if boot is None else boot
    require(isinstance(evidence, dict) and evidence.get("schema") == 1
            and evidence.get("boot_id") == boot and evidence.get("gpu") == gpu,
            "Balanced headroom evidence must match GPU and current boot")
    budgets = evidence.get("budget_mib", {})
    require(isinstance(budgets, dict)
            and all(integer(budgets.get(kind), 1) for kind in ("ram", "vram")),
            "Balanced requires positive RAM and VRAM allocation budgets")
    rows = evidence.get("samples")
    require(isinstance(rows, list) and len(rows) == QUIET_SAMPLES,
            "Balanced requires a complete quiet-window sample")
    try:
        times = [row["monotonic_s"] for row in rows]
        require(all(0 <= now - timestamp <= HEADROOM_MAX_AGE for timestamp in times)
                and all(b - a >= 0.9 * POLL_SECONDS for a, b in zip(times, times[1:])),
                "Balanced headroom evidence is stale or lacks a full observation window")
        for row in rows:
            require(row["gpu"] == gpu, "mismatched GPU in headroom sample")
            enforce(row, rows[0], quiet=True)
            require(row["ram_available_mib"] >= RAM_RESERVE + budgets["ram"]
                    and row["vram_free_mib"] >= VRAM_RESERVE + budgets["vram"],
                    "Balanced allocation budgets would consume reserved headroom")
    except (KeyError, TypeError) as error:
        raise CheckError("invalid Balanced headroom sample") from error
    return evidence


class Monitor:
    """Poll during requests and interrupt the client's active socket on a guard trip."""

    def __init__(self, gpu, stream, initial):
        self.gpu = gpu
        self.stream = stream
        self.initial = initial
        self.failure = None
        self.active = None
        self.deadline = None
        self.lock = threading.Lock()
        self.stop = threading.Event()
        self.thread = threading.Thread(target=self.poll, daemon=True)

    def __enter__(self):
        self.thread.start()
        return self

    def __exit__(self, error_type, *_):
        self.stop.set()
        self.thread.join()
        self.check()
        if error_type is None:
            self.observe()

    def trip(self, message):
        with self.lock:
            self.failure = message
            if self.active is not None:
                shutdown(self.active)

    def poll(self):
        while not self.stop.is_set():
            try:
                self.observe()
                self.check()
            except (CheckError, OSError) as error:
                self.trip(str(error))
                return
            self.stop.wait(POLL_SECONDS)

    def observe(self):
        current = sample(self.gpu)
        print(json.dumps(current, allow_nan=False), file=self.stream, flush=True)
        enforce(current, self.initial)

    def check(self):
        with self.lock:
            require(self.failure is None, self.failure)
            require(self.deadline is None or time.monotonic() < self.deadline,
                    "request wall deadline exceeded")

    @contextmanager
    def watch(self, sock, deadline):
        with self.lock:
            require(self.failure is None, self.failure)
            require(self.active is None, "parallel request refused")
            self.active, self.deadline = sock, deadline
        try:
            self.check()
            yield
            self.check()
        finally:
            with self.lock:
                self.active, self.deadline = None, None
