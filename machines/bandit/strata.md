# Strata on Bandit

[`services.banditInference.backend`](nvidia.nix) defaults to `strata`. The
configuration starts `strata.service` at boot and masks `llama-server`.
It only serves after the model has been prepared. Both backends use TCP/8080;
allow downtime between them. To return to the existing Gemma configuration and
state, select `llama-cpp`. Hermes (including Jared), OpenCode, and other
provider configurations do not change as part of this rollout.

## What this runs

- [`pkgs/strata`](../../pkgs/strata/default.nix) builds the
  [Strata v0.2.46 source release](https://github.com/Niko1221/Strata/releases/tag/v0.2.46)
  with CUDA 12.9 for Bandit's Turing GPU (`sm_75`) only. It uses the `q4_lite`
  geometry, exposes GPU 0 and relies on Bandit's NVIDIA driver at runtime.
- The preset uses the [older official Compact model](https://huggingface.co/strata-engine/Qwen4-35B-A3B-Strata)
  (`Qwen4-35B-A3B-Compact.strata`, about 11.49 GB). The larger
  `Qwen4-35B-A3B-Compact-v3.strata` is not a substitute. Compact uses the Q4
  PLE n-gram table (`Qwen4-35B-A3B-PLE-Q4.gguf`, about 11.52 GB) on the host
  side, so host memory and storage I/O matter in addition to VRAM. Allow extra
  disk space for the draft sidecar, temporary downloads, and generated files.
- The default profile uses 32,768 tokens, one request at a time, and MTP
  drafting. DFlash2 is a separate trial; change the draft mode only after
  measuring the MTP baseline. This is a text inference endpoint. Use the model
  ID returned by `/v1/models`; the Gemma alias belongs to `llama-server`.
- [`strata-prepare.service`](../../modules/strata.nix) is a manual download
  and preparation step under the `strata` account. State is in `/var/lib/strata`
  and the cache, including CUDA cache, is in `/var/cache/strata`; both are
  private to the service. Inference uses the prepared files offline.
  Both units use idle I/O scheduling with `IOWeight=10`, a 14 GiB host RAM
  hard limit, and no swap or `MemoryHigh` throttling. Inference sets
  `STRATA_HC_WIDE=0`. These limits do not cap GPU VRAM.

## What the Bandit trial verified

On 2026-12-31, the Compact MTP trial on Bandit's Quadro RTX 5000 passed the
HTTP contract checks. The NixOS quality rubric scored 1/9: two answers hit
the output cap and one gave the wrong list override. The native engine log
confirmed MTP. Across
three approximately 32.5K-token prompts, the median prefill was 927 tokens/s,
median decode was 89.7 tokens/s, median time to first token was 35.1 seconds,
and median request time was 36.9 seconds. The service reached its 14 GiB
cgroup cap without a cgroup OOM or service swap in the recorded run; about
3.1 GiB of VRAM was free when the engine reported ready.

The trial used a transient unit, a loopback listener and a temporary 6 GiB
ZFS ARC cap, which was restored afterward. The production configuration
now declares the same cap persistently. The trial did not validate the
production LAN listener, a cold boot, or behavior under routine media and
storage load. DFlash2, higher context, and Hermes routing are outside the
production profile.

## ZFS ARC limit

Bandit's [`boot.extraModprobeConfig`](configuration.nix) sets
`zfs_arc_max=6442450944` (6 GiB) when ZFS loads at boot, regardless of the
selected inference backend. Switching generations does not reconfigure a
ZFS module that is already loaded. To apply the same cap immediately without
a reboot, run the following on Bandit during the authorized rollout:

```sh
printf '%s\n' 6442450944 | sudo tee /sys/module/zfs/parameters/zfs_arc_max
cat /sys/module/zfs/parameters/zfs_arc_max
awk '$1 == "c_max" || $1 == "size" { print $1, $3 }' /proc/spl/kstat/zfs/arcstats
```

Verify the parameter and `c_max` both report `6442450944`. ARC `size` can
take time to shrink after the cap is lowered.

## Network and admission

Use `http://192.168.180.10:8080/v1`. Strata binds to Bandit's LAN address
only. The systemd IP allowlist permits exactly Bandit (`192.168.180.10/32`),
Battlestation (`192.168.195.20/32`), and Silo (`10.93.0.9/32`) on its
dedicated Podman bridge. The API is plaintext HTTP with no application
authentication. See the [Silo chat provider setup](../../docs/silo.md#silo-chat-provider).

Bandit's and Battlestation's addresses are reserved through UniFi DHCP. If
either assignment changes, update the bind or allowlist and the documented
client endpoint as applicable. Keep Silo's static Podman address and its
allowlist entry in sync.
The service waits up to three minutes per start attempt for Bandit's exact
address on a local interface other than `wt0` (`enp6s0` when verified). There
is no Strata listener on NetBird or loopback. The existing firewall is
unchanged.

## Validate and obtain the exact closure

From the checkout root, use Bash. These are evaluation-only checks with
import-from-derivation disabled. The first evaluates the default boot
configuration; the second stages the same backend without starting it:

```bash
opts=(--option allow-import-from-derivation false --no-update-lock-file --no-write-lock-file)
ref=.
nix eval "${opts[@]}" --raw "$ref#nixosConfigurations.bandit.config.system.build.toplevel.drvPath"
stage='bandit: (bandit.extendModules {
  modules = [{
    services.strata.startAtBoot = false;
  }];
}).config.system.build.toplevel'
nix eval "${opts[@]}" --raw "$ref#nixosConfigurations.bandit" \
  --apply "bandit: (($stage) bandit).drvPath"
stage_system=$(nix eval "${opts[@]}" --raw "$ref#nixosConfigurations.bandit" \
  --apply "bandit: (($stage) bandit).outPath")
```

For rollout, set `ref` to the approved, exact flake revision and use the same
extension. Build only on an approved builder or with explicit local-build
approval. Obtain the exact closure from the trusted Attic cache
(`https://attic.basn.se/nixos`) if published there. The default Bandit closure,
the staged closure, and the Gemma rollback closure are different outputs. A
cache entry for one does not cover the others. Model files and converted state
are outside the Nix closure. Prepare a fresh cache using the production paths
on the approved `nixos-sov` builder, and verify it is in place before starting
inference. After approval to stage the exact closure on Bandit, fetch it with
`sudo nix copy --from https://attic.basn.se/nixos "$stage_system"` if it
isn't already present. Evaluation and Attic availability do not verify GPU
inference.

## First maintenance window

Get explicit approval for activation, model preparation and download, and
starting inference. On `bandit`, check `nixos-upgrade.service` and
`nixos-upgrade.timer` so a nightly switch cannot race the trial. Save the
known-good system path with `readlink -f /run/current-system`, confirm
`llama-server` is healthy, and have the rollback path available. Check free disk
space, host memory, and GPU headroom; use a quiet window without transcodes or
other GPU jobs.

1. Activate the approved, already realized closure with
   `sudo "$stage_system/bin/switch-to-configuration" test`, where
   `stage_system` is the exact evaluated output path. `test` activates now
   without installing the boot default. This takes the old API offline.
   Verify the running path and confirm neither inference service is active.
2. Verify the fresh prepared cache is in place and readable by `strata`. If
   preparing directly on Bandit instead, obtain download and preparation
   approval, then run `sudo systemctl start strata-prepare.service`. Check
   `sudo journalctl -b -u strata-prepare.service -n 80 --no-pager` and
   `systemctl show strata-prepare.service -p Result -p ExecMainStatus`.
   Continue only after a successful exit; a completed oneshot is normally
   inactive. Keep the prepared files for subsequent starts.
3. With inference start approved, run `sudo systemctl start strata.service`.
   Check that `strata.service` is active and `llama-server.service` is inactive,
   then check `systemctl --failed`, the
   Strata journal, and `ss -ltn 'sport = :8080'`. From Battlestation and Bandit,
   check `/health`, `/v1/models`, and a small `/v1/chat/completions` request.
   Check a small chat request from Silo. Verify that other source IPs cannot
   reach Strata and that nothing is listening on NetBird or loopback TCP/8080.
   Inspect service memory, OOM events, host memory pressure,
   NVIDIA utilization/VRAM, and kernel GPU errors during the trial.
4. Run the [inference benchmark and API checks](benchmarks/README.md) in the
   approved window. Record the exact generation, model, and draft mode and
   compare with the Gemma baseline. These models differ, so performance
   comparisons do not establish equivalent output quality. Do not treat
   readiness alone as evidence that the full 32K context or tool calls work
   for a particular client.
5. To persist a successful rollout, obtain separate approval to activate the
   exact default closure. It starts Strata at boot; the preparation unit
   remains manual. Repeat the listener and API checks after activation.

## Separate 65,536-token trial

The default 32,768-token profile is blocked for Hermes. In the interoperability
test, Hermes Agent 1.0.6 read the context from `/v1/models` and rejected custom
routes below 64,000 tokens. Setting a larger context only in Hermes can
bypass its startup guard, but Strata still rejects requests beyond its actual window. The
[offline interoperability checks](../../pkgs/strata/tests/README.md) passed the
Chat Completions protocol checks using upstream's Python server and fake
engine, including streaming reasoning and tool calls. With the fake engine
actually configured for 65,536 tokens, discovery, the Hermes startup guard,
and an over-32K request passed. Those checks do not establish that Compact
serves that window on Bandit's GPU within its memory limits.

Keep the first maintenance window at 32,768. If that baseline is stable, get
separate approval to build or obtain the exact 65,536-token closure, activate
it, and run inference and long-context checks. For this trial only, add the
following module in place of `modules` in the `stage` expression above.
`lib.mkForce` overrides Bandit's explicit `32768` assignment:

```nix
modules = [ ({ lib, ... }: {
  services.strata.startAtBoot = false;
  services.strata.context = lib.mkForce 65536;
}) ];
```

Re-evaluate and use the new exact closure path. Keep the same model, MTP,
single request, and memory limits. If Strata is still running from the
baseline trial, stop it with approval before the test switch. Reuse prepared
assets if present and valid. On Bandit, check that `/v1/models` reports
65,536, then run a prompt that tokenizes above 32,768 and near the new limit,
leaving room for output. Check that the request completes without truncation
and monitor host RAM, cgroup memory events, VRAM and GPU errors. Roll back if
the launcher rejects the available VRAM or the workload cannot run within the
existing limits. This trial leaves all provider configurations unchanged.

## Rollback

For an ongoing rollback, set this in Bandit's configuration and activate the
exact approved closure:

```nix
services.banditInference.backend = "llama-cpp";
```

Agree on rollback authority before the window. Roll back if preparation or
inference fails, memory or GPU pressure affects other services, or the API is
reachable outside the intended boundary. For a `test` activation, on Bandit
reactivate the recorded known-good system:
`sudo "$previous_system/bin/switch-to-configuration" test`. After a persistent
switch, select the recorded prior system generation and switch back (use
`sudo nixos-rebuild switch --rollback` only if that is the immediately
previous generation). Verify `/run/current-system`, `systemctl is-active
llama-server.service`, `systemctl --failed`, and Gemma's health and model ID
at `http://127.0.0.1:8080`. Confirm Strata no longer serves TCP/8080. Keep
the Strata state and cache for diagnosis.
