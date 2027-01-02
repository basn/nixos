# Bandit

Flake output: `bandit`.

Bandit is the storage, media, and automation host. It uses ZFS and runs Plex,
native Silo, Sonarr, Radarr, Prowlarr, Muxarr, qBittorrent behind VPN
confinement, Unpackerr, Immich, PinePods, Attic, rclone, and Nginx.
The repository pins [Silo build-4115](../../docs/silo.md#what-this-revision-declares);
see the [rollout record and recovery runbook](../../docs/silo.md).
Silo declares individual read-only binds for `movies`,
`movies4k`, `tvshows`, `swemovies`, and `anime` from both local ZFS and Telia,
and ties Silo's lifecycle to the existing `rclone.service`. After one-time
[public enrollment](../../docs/silo.md#public-enrollment-and-maintenance-hold),
Silo resumes public service automatically once it passes local readiness
checks. Set a persistent hold before private media, auth, or restore work.

The repository no longer configures Jellyfin on Bandit. Its state under
`/data2/files/jellyfin` is retained; see the
[retirement verification and rollback notes](../../docs/silo.md#jellyfin-retirement).

## Configured services

- Media and automation: Plex, Silo, Sonarr, Radarr, Prowlarr, Muxarr,
  Unpackerr, and qBittorrent in a WireGuard-constrained network namespace.
  Unpackerr uses the upstream NixOS module with a host-specific systemd
  sandbox and SOPS environment file configured in
  [`services/unpackerr.nix`](services/unpackerr.nix).
- Storage and applications: Attic, Immich, PinePods, rclone, ZFS scrubs, and
  Nginx. The repository pins TypeType Go 1.25.0; see the
  [upgrade record and recovery guidance](../../docs/typetype.md).
  Bandit caps ZFS ARC at 6 GiB on module load; see the
  [runtime apply and verification instructions](strata.md#zfs-arc-limit).
- Automation: ESPHome Device Builder and the host chassis-fan service.
- Default local inference: [Strata](strata.md) serves Qwen4-35B-A3B Compact
  with MTP, a 32,768-token window, and one slot on LAN TCP/8080. The
  `llama-cpp` backend remains available for rollback to Gemma 4 12B IT Q8_0.

The [Plex package override](services/plex.nix) uses the official Debian amd64
artifact for Plex Media Server `1.43.6.11212-fa660d0cd`. On 2026-12-22, Plex's
public download API still listed this release, and the downloaded artifact
matched both Plex's release checksum and the pinned Nix SHA-256. Remove the
override when Bandit's nixpkgs supplies this Plex release or newer.

## ESPHome Device Builder

The repository pins `podman-esphome.service` to the official
[ESPHome 2026.12.3 image](https://github.com/esphome/esphome/releases/tag/2026.12.3),
replacing the 2026.12.2 pin. The GHCR index, Linux/amd64 child manifest, and
image configuration were hash-verified. Device Builder remains at 1.30.2;
the release notes cover firmware and build changes and list no dashboard migration.
The [2026.12.1 camera-stream change](https://github.com/esphome/esphome/releases/tag/2026.12.1)
still applies when building firmware for affected devices.

Podman publishes the dashboard only on Bandit's `127.0.0.1:6052` and
`192.168.180.10:6052`, without adding a global firewall rule or Nginx route.
Use <http://192.168.180.10:6052/> only from the trusted LAN: it is plain HTTP
with no login, and anyone who can reach the address can use the dashboard.
Do not forward this port to untrusted networks.

For encrypted access, use your usual Bandit SSH account and hostname:

```sh
ssh -NT -o ExitOnForwardFailure=yes -L 127.0.0.1:6052:127.0.0.1:6052 bandit
```

Keep the tunnel running and open <http://127.0.0.1:6052/>. Processes running
on Bandit can also reach the loopback address directly.

Device YAML and `secrets.yaml` live in the container's `/config`, backed by
root-owned `/var/lib/esphome` (mode `0700`). Back it up privately before image
upgrades. The container has no USB passthrough: flash new devices over USB
from your workstation, then use OTA from the dashboard. The Podman bridge
does not provide LAN mDNS discovery; use a reachable IP in `use_address` (or
`manual_ip`) for OTA if `.local` resolution fails.

After deployment, `systemctl is-active podman-esphome` should report `active`
and `sudo podman port esphome 6052/tcp` should report only `127.0.0.1:6052`
and `192.168.180.10:6052`.

### Remote build receiver

Device Builder 1.30.2 uses TCP 6055 for its Noise WebSocket peer link. Podman
publishes it only at `192.168.180.10:6055`; this is not another dashboard
port. The Build Server setting is enabled by default in the standalone image.
Keep both ports on trusted networks, and approve pairing in Device Builder
only after verifying the peer's identity. No firewall rule is managed here.
`sudo podman port esphome 6055/tcp` should report only `192.168.180.10:6055`.

## Local inference networking

Use `http://192.168.180.10:8080/v1` from Bandit, Battlestation
(`192.168.195.20`), or the Silo container (`10.93.0.9`) and discover the model
ID through `/v1/models`. Strata binds only to Bandit's reserved DHCP LAN
address and uses plaintext HTTP without application authentication. Keep
both DHCP reservations in sync with the
[Strata configuration](strata.md#network-and-admission). For Silo, use the
[custom OpenAI-compatible chat provider](../../docs/silo.md#silo-chat-provider)
with a blank API key.

With the `llama-cpp` rollback selected, `llama-server` instead listens on
`0.0.0.0:8080`, with the existing host firewall rule for TCP/8080. Its
OpenAI-compatible API is available on Bandit's LAN and `wt0` addresses; the
perimeter firewall and user-managed NetBird policy are the access boundary.

qBittorrent remains available through the existing `rt.basn.se` Nginx route,
which connects directly to its VPN namespace. It has no host port mapping on
TCP/8080 because that would intercept traffic before inference.

The rollback model ID is `gemma-4-12b-local`. Its text-only configuration
keeps `--ctx-size 131072 --parallel 2`, yielding 65,536 tokens per concurrent
slot. Hermes routes, including Jared, are unchanged.

Host-specific service definitions live in `services/`; SOPS declarations are
in `sops.nix`. Keep storage and service changes local to this directory.

PinePods deployment, authentication, storage, and recovery requirements are
documented in [`../../docs/pinepods.md`](../../docs/pinepods.md).
The [Muxarr runbook](../../docs/muxarr.md) records the current 0.9.25 pin,
deployment, mount safeguards, authentication, and initial setup.
The [Sonarr and Radarr authentication trials](../../docs/sonarr-radarr.md#bandit-external-authentication-trials)
document trusted direct UI access, existing native API endpoints, and rollback.

## NVIDIA driver before/after benchmark

With the `llama-cpp` backend selected, run both passes **on Bandit** against
`llama-server.service` at `http://127.0.0.1:8080`, with
`gemma-4-12b-local` already resident. About
2,160 MiB of free VRAM was observed with the model loaded; check the current
headroom. Use the live API for all inference. A second model process (including
`llama-bench` or `llama-cli` with the GGUF) would consume that headroom.

Use the same quiet window for both passes: no other inference clients, Plex or
Silo transcodes, Immich GPU jobs, or overlapping auto-upgrade. Wait until
the server is ready and the chassis temperatures settle to similar starting
conditions. Keep the booted kernel, llama.cpp build and CUDA toolkit, GGUF bytes,
GPU UUID, workload, server launch options (including context, parallelism and
KV-cache type), and power/fan settings fixed. Record any other changes; if the
kernel or CUDA toolkit also changes, label the result a combined comparison.
This tests a warm, already-loaded server with cold *request* KV: keep the
existing model, filesystem and CUDA caches in place and use the same warm-up
sequence. Run the same blocks in order on each generation, without changing
services, fan controls, GPU clocks or power limits during either pass.

### Identify the running system and GPU

Use a Bash shell on Bandit. Run the blocks below in that same shell. Change
`phase=before` to `phase=after` for the second pass, and set `PYTHON` to the
absolute interpreter path from the baseline's `identity.txt`. The setup can
find a Python already in the current system closure if `python3` is absent from
`PATH`. If a required tool is unavailable, record the affected check as blocked.

```bash
set -euo pipefail
test "$(hostname -s)" = bandit
phase=before
umask 077
run=$(mktemp -d "$HOME/bandit-gpu-$phase.XXXXXX")
printf 'Results: %s\n' "$run"
export LC_ALL=C TZ=UTC
base=http://127.0.0.1:8080
unit=llama-server.service
python=${PYTHON:-$(command -v python3 || true)}
if [[ -z "$python" ]]; then
  while IFS= read -r pkg; do
    if [[ -x "$pkg/bin/python3" ]]; then
      python="$pkg/bin/python3"
      break
    fi
  done < <(nix-store -qR /run/current-system | grep -E '/[^/]+-python3-[0-9]+\.[0-9]+\.[0-9]+$')
fi
[[ -x "$python" ]] || { printf 'An installed Python 3 interpreter is required.\n' >&2; exit 1; }
api() { curl --noproxy '*' -fsS --max-time 10 "$base/$1"; }
service_state() {
  systemctl show "$unit" -p MainPID -p NRestarts -p InvocationID -p ActiveState -p SubState
}

since=$(date -u '+%Y-%m-%d %H:%M:%S UTC')
systemctl is-active "$unit" bandit-chassis-fans.service
systemctl list-timers --all nixos-upgrade.timer
systemctl show nixos-upgrade.service -p ActiveState -p SubState
service_state > "$run/service-start.txt"
pid=$(systemctl show "$unit" -p MainPID --value)
api health > "$run/health-start.json"
api v1/models > "$run/models.json"
api props > "$run/props.json"

# Select the GPU holding this exact service process, rather than assuming an index.
nvidia-smi --query-compute-apps=gpu_uuid,pid,used_memory --format=csv,noheader,nounits \
  > "$run/gpu-processes-start.csv"
gpu=$(awk -F ', *' -v pid="$pid" '$2 == pid { print $1 }' "$run/gpu-processes-start.csv")
[[ "$gpu" =~ ^GPU-[a-fA-F0-9-]+$ ]]
server=$(sudo readlink -f "/proc/$pid/exe")
gguf=$("$python" -c 'import json, sys; print(json.load(sys.stdin)["model_path"])' < "$run/props.json")
test -n "$gguf"
if [[ "$gguf" != /* ]]; then gguf="/proc/$pid/cwd/$gguf"; fi
{
  date -u
  uname -r
  nixos-version --json
  readlink -f /run/current-system /run/booted-system/kernel
  printf 'Python executable: %s\n' "$(readlink -f "$python")"
  "$python" --version
  printf 'llama-server executable: %s\n' "$server"
  "$server" --version
  sudo awk '$6 ~ /\/lib(cuda|cudart|cublas|ggml-cuda)[^/]*\.so/ {print $6}' "/proc/$pid/maps" \
    | sort -u
  cat /proc/driver/nvidia/version
  lspci -nnk -d 10de:
  stat -c '%A %U:%G %n' /dev/nvidiactl /dev/nvidia-uvm /dev/nvidia[0-9]*
  nvidia-smi -i "$gpu"
  nvidia-smi -i "$gpu" --query-gpu=uuid,name,pci.bus_id,driver_version,vbios_version,power.limit \
    --format=csv
} > "$run/identity.txt" 2>&1
set +e
```

Check `identity.txt` for NVIDIA bound to the intended PCI device, expected
kernel/driver versions and usable device nodes. `nvidia-smi` uses NVML; the
CUDA version in its banner is the driver's supported CUDA level. Verify the
actual CUDA toolkit stayed fixed using the running llama.cpp build and the
mapped CUDA toolkit libraries, where dynamically linked.

### Measure idle, prompt processing and decode

The idle window leaves Gemma resident. Load is one client, two discarded
warm-ups and twelve measured requests, each with the same tokenized prompt
and 256 generated tokens. The native `/completion` endpoint exposes separate
prompt/decode timings. It receives the fixed token IDs and `cache_prompt=false`;
each request must process the entire prompt. A separate OpenAI-compatible chat
request checks the normal client route and a known answer.

```bash
(
set -e
cat > "$run/inference.py" <<'PY'
import json
import math
import statistics
import sys
import time
import urllib.request
from pathlib import Path

out = Path(sys.argv[1])
stage = sys.argv[2]
alias = "gemma-4-12b-local"
http = urllib.request.build_opener(urllib.request.ProxyHandler({}))

def post(path, payload):
    request = urllib.request.Request(
        "http://127.0.0.1:8080/" + path, json.dumps(payload).encode(),
        {"Content-Type": "application/json"},
    )
    with http.open(request, timeout=120) as response:
        return json.load(response)

def require(condition, message):
    if not condition:
        raise SystemExit(message)

if stage == "prepare":
    models = json.loads((out / "models.json").read_text())["data"]
    require(any(model["id"] == alias for model in models), "Gemma alias missing")
    prompt = "".join(
        f"Record {i:03d}: the station logs a clear sky and a steady wind.\n"
        for i in range(256)
    ) + "\nThe station log continues:\n"
    ids = post("tokenize", {"content": prompt, "add_special": True})["tokens"]
    require(len(ids) >= 1024, "Unexpectedly short prompt")
    (out / "request.json").write_text(json.dumps({
        "model": alias, "prompt": ids, "n_predict": 256, "seed": 1234,
        "temperature": 0, "ignore_eos": True, "cache_prompt": False,
        "return_tokens": True, "stream": False,
    }) + "\n")
    chat = post("v1/chat/completions", {
        "model": alias, "messages": [
            {"role": "user", "content": "What is 6 times 7? Reply with only the digits."}
        ],
        "temperature": 0, "seed": 1234, "max_tokens": 64, "cache_prompt": False,
        "chat_template_kwargs": {"enable_thinking": False},
    })
    (out / "chat.json").write_text(json.dumps(chat) + "\n")
    require(chat["model"] == alias and
            chat["choices"][0]["message"]["content"].strip() == "42",
            "Chat correctness check failed; inspect chat.json")
    sys.exit(0)

payload = json.loads((out / "request.json").read_text())
count = {"warmup": 2, "measured": 12}[stage]
fields = ("prompt_ms", "prompt_per_second", "predicted_ms", "predicted_per_second", "wall_ms")
rows = []
reference = None
with (out / f"{stage}.jsonl").open("w") as log:
    for sample in range(1, count + 1):
        started = time.monotonic()
        reply = post("completion", payload)
        wall_ms = 1000 * (time.monotonic() - started)
        print(json.dumps({"sample": sample, "wall_ms": wall_ms, "reply": reply}),
              file=log, flush=True)
        timing = reply["timings"]
        require(reply["model"] == alias and not reply["truncated"] and
                reply["stop_type"] == "limit" and
                timing["prompt_n"] == len(payload["prompt"]) and
                timing["predicted_n"] == len(reply["tokens"]) == payload["n_predict"],
                f"Bad alias, cache reuse, truncation or token count on {stage} sample {sample}")
        row = dict(timing, wall_ms=wall_ms)
        require(all(math.isfinite(row[key]) and row[key] > 0 for key in fields),
                f"Invalid timing on {stage} sample {sample}")
        rows.append(row)
        if reference is None:
            reference = reply["tokens"]
            (out / f"{stage}-tokens.json").write_text(json.dumps(reference) + "\n")
        require(reply["tokens"] == reference, f"Token drift on {stage} sample {sample}")

for key in fields:
    values = [row[key] for row in rows]
    print(f"{key}: median={statistics.median(values):.2f}, "
          f"min={min(values):.2f}, max={max(values):.2f}")
PY

"$python" "$run/inference.py" "$run" prepare
query=timestamp,pstate,utilization.gpu,power.draw,temperature.gpu,memory.used,memory.free
# Allow the chat check's thermal transient to settle before the idle window.
sleep 60
api metrics > "$run/metrics-idle-start.txt"
sensors > "$run/hwmon-idle.txt"
timeout 60s nvidia-smi -i "$gpu" --query-gpu="$query" --format=csv -l 1 \
  > "$run/gpu-idle.csv" 2> "$run/gpu-idle.err" || test "$?" -eq 124
api metrics > "$run/metrics-idle-end.txt"

"$python" "$run/inference.py" "$run" warmup > "$run/warmup-summary.txt"
api metrics > "$run/metrics-load-start.txt"
(
  nvidia-smi -i "$gpu" --query-gpu="$query" --format=csv -l 1 \
    > "$run/gpu-load.csv" 2> "$run/gpu-load.err" &
  sampler=$!
  trap 'kill "$sampler" 2>/dev/null || true; wait "$sampler" 2>/dev/null || true' EXIT
  "$python" "$run/inference.py" "$run" measured | tee "$run/measured-summary.txt"
  sensors > "$run/hwmon-post-load.txt"
  kill -0 "$sampler"
)
api metrics > "$run/metrics-load-end.txt"
)
if (( $? != 0 )); then
  printf 'Inference benchmark failed; inspect %s before comparing.\n' "$run" >&2
fi
```

### Verify CUDA computation and service stability

Run this small CUDA Driver API test outside the telemetry windows, with Gemma
still resident. It uses the running generation's driver library and the same
GPU UUID. It uploads 256 signed integers, JITs and launches one block of PTX,
synchronizes, reads the 1 KiB buffer back, and checks every result against the
CPU. The context itself also uses VRAM. A timeout, CUDA error, or wrong result
fails the check. The JIT cache is disabled for this test process only.

```bash
CUDA_VISIBLE_DEVICES="$gpu" CUDA_CACHE_DISABLE=1 timeout 30s "$python" - \
  2>&1 <<'PY' | tee "$run/cuda-smoke.txt"
import ctypes as c

cuda = c.CDLL("/run/opengl-driver/lib/libcuda.so.1")
ptr, uint, devptr = c.c_void_p, c.c_uint, c.c_uint64

def call(name, types, *args):
    fn = getattr(cuda, name)
    fn.argtypes = types
    fn.restype = c.c_int
    status = fn(*args)
    if status:
        raise SystemExit(f"{name} failed: CUDA status {status}")

ptx = b"""
.version 6.0
.target sm_52
.address_size 64
.visible .entry transform(.param .u64 buffer) {
    .reg .u32 index, value;
    .reg .u64 address, offset;
    ld.param.u64 address, [buffer];
    mov.u32 index, %tid.x;
    mul.wide.u32 offset, index, 4;
    add.u64 address, address, offset;
    ld.global.u32 value, [address];
    mul.lo.s32 value, value, 7;
    sub.s32 value, value, 13;
    st.global.u32 [address], value;
    ret;
}
"""
device, context, module, kernel = c.c_int(), ptr(), ptr(), ptr()
buffer = devptr()
values = list(range(-128, 128))
data = (c.c_int32 * len(values))(*values)
call("cuInit", [uint], 0)
call("cuDeviceGet", [c.POINTER(c.c_int), c.c_int], c.byref(device), 0)
call("cuDevicePrimaryCtxRetain", [c.POINTER(ptr), c.c_int], c.byref(context), device)
call("cuCtxSetCurrent", [ptr], context)
call("cuModuleLoadData", [c.POINTER(ptr), c.c_char_p], c.byref(module), ptx)
call("cuModuleGetFunction", [c.POINTER(ptr), ptr, c.c_char_p],
     c.byref(kernel), module, b"transform")
call("cuMemAlloc_v2", [c.POINTER(devptr), c.c_size_t], c.byref(buffer), c.sizeof(data))
call("cuMemcpyHtoD_v2", [devptr, ptr, c.c_size_t], buffer, data, c.sizeof(data))
params = (ptr * 1)(c.addressof(buffer))
call("cuLaunchKernel", [ptr, *([uint] * 7), ptr, ptr, ptr],
     kernel, 1, 1, 1, len(values), 1, 1, 0, None, params, None)
call("cuCtxSynchronize", [])
call("cuMemcpyDtoH_v2", [ptr, devptr, c.c_size_t], data, buffer, c.sizeof(data))
if list(data) != [7 * value - 13 for value in values]:
    raise SystemExit("CUDA smoke FAIL: GPU/CPU result mismatch")
call("cuMemFree_v2", [devptr], buffer)
call("cuModuleUnload", [ptr], module)
call("cuCtxSetCurrent", [ptr], None)
call("cuDevicePrimaryCtxRelease_v2", [c.c_int], device)
print("CUDA smoke PASS: 256/256 GPU results match CPU")
PY
```

Collect the final state and focused logs even if a measurement failed. Hash
the loaded GGUF after timing so the storage read does not perturb the benchmark.

```bash
api health > "$run/health-end.json"
service_state > "$run/service-end.txt"
systemctl --failed --no-pager > "$run/failed-units.txt"
nvidia-smi --query-compute-apps=gpu_uuid,pid,used_memory --format=csv,noheader,nounits \
  > "$run/gpu-processes-end.csv"
sudo journalctl -b --since "$since" --no-pager -u "$unit" -u bandit-chassis-fans.service \
  -u nvidia-persistenced.service -u nixos-upgrade.service > "$run/services.log"
sudo journalctl -k -b --since "$since" --no-pager --case-sensitive=no \
  --grep='NVRM|Xid|nvidia|AER|fallen off|oom|out of memory|GPU reset' > "$run/kernel-gpu.log"
invocation=$(sed -n 's/^InvocationID=//p' "$run/service-start.txt")
sudo journalctl -b --no-pager "_SYSTEMD_INVOCATION_ID=$invocation" \
  --case-sensitive=no --grep='offload|CUDA|model buffer|KV.*buffer' > "$run/offload.log"
sudo sha256sum -- "$gguf" > "$run/model.sha256"
diff -u "$run/service-start.txt" "$run/service-end.txt"
```

### Compare the two passes

Set `before` and `after` to the printed result directories on Bandit:

```bash
diff -u "$before/identity.txt" "$after/identity.txt"
diff -u "$before/model.sha256" "$after/model.sha256"
cmp "$before/request.json" "$after/request.json"
cmp "$before/measured-tokens.json" "$after/measured-tokens.json"
diff -u "$before/measured-summary.txt" "$after/measured-summary.txt"
```

- Check both chat and CUDA results, all 12 measured samples, health, unchanged
  service invocation/PID/restart count within each pass, and offload in the
  server invocation's `offload.log`.
  Check for new Xid, AER, reset, OOM, CUDA, or service errors. Investigate token
  drift before treating the performance results as equivalent.
- Compare median and range for prompt and decode ms and tokens/s, plus
  loopback wall time; compute throughput change as
  `100 × (after / before − 1)`. Compare the `llamacpp:prompt_tokens_total` and
  `llamacpp:tokens_predicted_total` deltas: zero during idle; the load window
  should account for `12 × prompt length` and `12 × 256`. Discard a pass with
  competing work, an upgrade, a restart, or a cache hit.
- Compare idle and load CSVs separately: median power (W), peak GPU
  temperature (°C), peak used and minimum free VRAM (MiB), with GPU utilization
  and P-state for context. Treat NVML `N/A` as unavailable. Compare idle and
  immediate post-load `sensors` snapshots for temperatures, chassis fan RPM and
  any exposed NVIDIA hwmon readings. Label the idle numbers as model-resident
  and report ambient or cooling differences alongside the results.

## rclone mount cleanup

When `rclone.service` stops, it first attempts the normal FUSE unmount of
`/mnt/telia`. After the rclone process has exited, a guarded post-stop step
reads the kernel mount table without traversing the mountpoint. It lazily
detaches the mount only when exactly one `/mnt/telia` entry remains and its
source and type are `encrypted:/files/` and `fuse.rclone`. An absent mount is
successful; mount-table read errors, stacked mounts, unexpected identities,
and detach or verification failures fail visibly without touching an
unverified mount.

The lazy detach is crash recovery for the stale kernel mount. It neither
deletes `/data2/rclone-cache` nor guarantees that pending cached uploads were
flushed before rclone exited. The focused mock check is available as:

```sh
nix build .#nixosConfigurations.bandit.config.system.build.rcloneCleanupMountTest --no-link
```

## Swap

Bandit has a 64 GiB swap partition on the dedicated Intel SSDPEKKW256G7 with
serial `BTPY6325064Y256D`. The partition uses PARTUUID
`95419ba3-5534-4825-9705-13820aa59fc6`, priority 100, and NixOS random-key
encryption. NixOS opens the partition as plain dm-crypt with a new random key
and initializes swap on the encrypted mapper, so the underlying partition does
not contain persistent plaintext swap metadata. Previous swap contents become
inaccessible when that key is discarded; this is not a guarantee that the
physical flash cells are erased.

Only the first 64 GiB of the 256 GB SSD is partitioned; the remainder is left
unallocated. This swap is not suitable for hibernation because its encryption
key is regenerated. The old inactive `osdata/swap` 16 GiB zvol remains in place
until the new swap has been verified after a reboot, after which its removal is
a separate operation.

```sh
nix build .#nixosConfigurations.bandit.config.system.build.toplevel --no-link
```

Building only validates the declared system closure. It does not deploy the
configuration, open the live firewall, restart `llama-server`, or configure
NetBird.
