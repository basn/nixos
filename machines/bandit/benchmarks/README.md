# Bandit inference comparison

This is a Python 3.10+ standard-library benchmark for an already resident
model. It sends one request at a time from Bandit, samples the host while the
requests run, and writes private result files. It does not prepare models,
change runtime configuration, or start/stop services. Arrange the approved
maintenance windows and any service changes separately using the
[Strata runbook](../strata.md).

## Order and prerequisites

1. Measure the existing `llama-server` with `gemma-4-12b-local`.
2. Measure Qwen4-35B-A3B Strata Compact with **MTP**, then the same Compact
   artifacts with **DFlash2**. Check the service's startup evidence for the
   effective draft mode and the matching sidecar. A run label or a model ID
   alone cannot prove that drafting was active. If the engine fell back, keep
   the results and label what actually ran.
3. Consider **Balanced** only after a safe Compact trial and a passing
   pre-load headroom check (below). The repository launcher currently prepares
   Compact only; Balanced needs a separately approved serving setup. Skip
   Balanced if no supported, conservatively bounded setup fits.

Use the same physical GPU, kernel/driver, quiet window, fan settings, and
timeout for all arms. Leave only the profile being measured resident. Avoid
other inference clients, transcodes, Immich GPU jobs, backups/scrubs, downloads,
and overlapping auto-upgrades. Read the serving unit's state, invocation ID,
and restart count before and after each run; invalidate a pass if the server
restarted or the generation changed. Check its focused logs for OOM, allocation
or fallback messages and the kernel log for NVIDIA Xid/reset errors. Do not
change the service limits to make a run pass.

```sh
# Select llama-server.service or strata.service for the profile under test.
systemctl show "$unit" -p ActiveState -p InvocationID -p MainPID -p NRestarts
readlink -f /run/current-system /run/booted-system
journalctl -b -u "$unit" --no-pager -n 80
```

Record a sanitized JSON identity file per arm. The runner copies it to
`run.json`; do not include tokens, environment contents, private paths, or
service credentials. Fill in the placeholders with effective values:

```json
{
  "profile": "compact-mtp",
  "engine": "Strata <release/commit and engine build; CUDA toolkit version>",
  "weights": {
    "Qwen4-35B-A3B-Compact.strata": "<64 lowercase SHA-256 digits>",
    "Qwen4-35B-A3B-PLE-Q4.gguf": "<64 lowercase SHA-256 digits>"
  },
  "settings": {
    "context_per_slot": 32768,
    "nixos_generation": "<generation/revision>",
    "parallel": 1,
    "draft": "mtp",
    "kv_cache": "<type, size and placement>",
    "offload": "<expert placement, memory limits and relevant options>",
    "template": "<effective chat template and revision>",
    "model_revision": "<exact artifact source and revision>",
    "notes": "<thermal starting condition and any unavoidable background load>"
  }
}
```

List the GGUF/pack and all PLE, draft and other weight artifacts actually used,
including the DFlash2 sidecar where applicable. Hash existing files outside
the measurement window, or use verified hashes from preparation. For Gemma
the declared parallel slots each have 65,536 tokens; use the actual serving
allocation for the generation under test. Keep only the draft system as the
intentional change between the two Compact arms when possible.

On Bandit, use an installed Python (`python3` below, or the absolute path to an
already installed interpreter). Select the physical GPU holding the inference
process using `nvidia-smi --query-compute-apps=gpu_uuid,pid --format=csv`.
Set `GPU` to that UUID and use a **new** result directory per invocation:

```sh
bench=machines/bandit/benchmarks/bench.py
python3 -B "$bench" run --profile gemma --gpu "$GPU" \
  --identity "$HOME/gemma-identity.json" --out "$HOME/bandit-gemma"
```

Strata listens on Bandit's reserved DHCP LAN address. Run the benchmark on
Bandit; for `192.168.180.10`, the runner requires that exact address on a local
interface other than `wt0` before connecting. It also permits numeric loopback
for local trials. It uses direct plaintext HTTP without proxy settings or
redirects. See the [LAN allowlist and DHCP requirements](../strata.md#network-and-admission).
Set `MODEL` to the exact advertised model ID from `/v1/models`.

```sh
base=http://192.168.180.10:8080/v1
python3 -B "$bench" run --profile compact-mtp --url "$base" --model "$MODEL" \
  --gpu "$GPU" --identity "$HOME/compact-mtp-identity.json" --out "$HOME/bandit-mtp"
# In the separate, approved DFlash2 window, after verifying the effective draft:
python3 -B "$bench" run --profile compact-dflash2 --url "$base" --model "$MODEL" \
  --gpu "$GPU" --identity "$HOME/compact-dflash2-identity.json" --out "$HOME/bandit-dflash2"
```

If needed, `--key-env VARIABLE` reads a bearer token without putting it into
arguments or artifacts. `--suite contract`, `--suite performance`, and
`--suite quality` run individual stages. Use separate output directories and
record why a full run was split. `--reasoning-field reasoning` opts into that
alternate wire spelling if the client under evaluation expects it; the default
is `reasoning_content`.

### Balanced admission and safety cutoffs

Translate the exact proposed offload configuration into **separate worst-case
additional RAM and VRAM budgets in MiB** before loading Balanced. Include the
resident/host experts, staging or pinned copies, PLE, KV at 32k, draft artifacts,
CUDA graphs, and peak scratch buffers through prefill. Use the actual loading
plan, allocation bounds and prior observations. Do not use compressed download
size, RAM plus VRAM combined, or swap as a fit estimate. If the budget is
unknown or exceeds the applicable service limits, skip. With the previous arm
unloaded and before allocating Balanced, measure the proposed budgets:

```sh
python3 -B "$bench" headroom --gpu "$GPU" \
  --ram-mib "$BALANCED_RAM_MIB" --vram-mib "$BALANCED_VRAM_MIB" \
  --out "$HOME/balanced-headroom.json"
# Only after a passing gate, and separately authorized loading of that exact plan:
python3 -B "$bench" run --profile balanced --gpu "$GPU" --url "$base" --model "$MODEL" \
  --headroom "$HOME/balanced-headroom.json" --identity "$HOME/balanced-identity.json" \
  --out "$HOME/bandit-balanced"
```

Each of ten quiet pre-load samples must clear **both** budgets while preserving
8 GiB `MemAvailable` and 1 GiB free GPU VRAM. Evidence is valid only on the same
boot/GPU within 30 minutes. Check any other consumer is still idle before
loading. The runner cannot observe loading or verify the operator's allocation
plan, and sampling cannot rule out transient peaks. Monitor the approved load
separately; the post-load run takes another quiet window before issuing requests.

The loaded profile's preflight requires ten samples, at one per second plus
sampling overhead, with GPU utilization ≤10%. At preflight and during the run,
the runner aborts if telemetry fails, either reserve is crossed, the GPU reaches
83 °C, the host OOM counter changes, aggregate swap I/O or growth rises by more
than 32 MiB, or 10-second pressure averages reach memory `some` 5%, memory
`full` 0.5%, or I/O `full` 5%. Existing static swap use is recorded as baseline;
it is never treated as available RAM. Host-wide PSI and swap changes include
other services. `resources.jsonl` captures GPU VRAM/utilization/temperature,
host RAM, swap occupancy and pages in/out converted to bytes, OOM, and PSI.
Review the Strata systemd memory limit and cgroup events alongside host metrics.

A guard trip or request failure stops the client and prevents issuing more
requests. It disconnects the active socket if possible; server-side cancellation
is up to the backend. Before another trial, verify the prior request cleared
and resource headroom recovered. The runner never kills a server process.

## Measurements and interpretation

- **Response path:** `/v1/models` followed by streaming chat for performance.
  One warm-up is excluded. Each of the 4,096/16,384/32,768-token tiers reserves
  256 tokens for output plus the eight-token margin required by the pinned
  Strata server. One-token sizing probes adapt the number of fixed synthetic
  records to the backend's own template/tokenizer. Three measured repetitions
  per tier verify the actual input is within roughly 2% below the prompt target
  after reserving that space. Output and total counts come from API usage;
  neither characters nor SSE chunks count as tokens. Sizes are run in ascending
  order. Exact record counts, prompt hashes, observed usage, and stop reasons
  are retained. Keep actual counts alongside speed when tokenizers differ.
- **Cache:** measured cases begin with unique markers, using a fresh chat each
  time. Requests disable prompt caching on llama.cpp; reported reuse of up to
  64 tokens is tolerated for a shared template prefix and remains visible.
  Larger reuse invalidates the run. Unknown cache accounting excludes TTFT and
  throughput from comparison summaries. GPU/model and filesystem caches stay warm.
- **Latency and rates:** TTFT is client monotonic time through the first generated
  reasoning, answer, or tool delta. First-answer latency excludes reasoning.
  Both exclude role-only chunks and keepalives and include queue/request/template
  overhead. Nonstreaming records show only whole-request wall time. On both
  backends, prefill is fresh prompt tokens divided by engine `prompt_ms`.
  Gemma's generation rate uses engine `predicted_n` divided by `predicted_ms`;
  a difference of one from API usage is flagged only when the server also
  reports a corroborating rate. Strata's generation rate uses its direct,
  engine-timed `predicted_per_second` (details below).
  There is no fallback from chunk counts or TTFT to decode speed. Use the per-tier median,
  range, and actual sample count (three significant figures), and treat small
  differences within the observed spread as inconclusive. Keep short EOS and
  cap exits separate; the case-code check is a smoke signal, not proof that
  every prompt token contributed to the answer.
- **Hermes-facing contract:** both JSON and SSE modes must discover and return
  the model ID, produce nonempty separate reasoning with a clean final JSON
  answer, request two mock calls in order with strict arguments, accept their
  matched `tool_call_id` results, and answer from fixture data. The runner alone
  evaluates the fixed mock; it invokes no real tools or shell and explicitly
  opts out of Strata MCP for chat requests. This tests the OpenAI API patterns
  a Hermes client needs, not a deployed Hermes route or actual client integration.
  The pinned Hermes Agent 1.0.6 requires **at least 64,000 tokens** for custom
  routes. The runner records whether Strata's advertised `context_length`
  clears that threshold. The 32,768-token profile can pass these wire probes
  and still be rejected by Hermes at startup. A client-side override does not
  enlarge Strata's window. Passing these benchmarks on a 65,536-token profile
  would still exercise only the 4K/16K/32K tiers; see the
  [separate 65,536-token trial](../strata.md#separate-65536-token-trial).
- **Artifacts:** `requests.jsonl` contains individual measurements, answers,
  tool events and verdicts; no raw reasoning or bearer token. `quiet.json`,
  `resources.jsonl`, `run.json`, and `summary.json` capture telemetry and
  provenance. A partial set is reported with the completed sample count.
  `summary.json` marks an incomplete performance comparison when any tier
  lacks all three TTFT/prefill/decode samples. Exit 2 indicates an abort, a
  failed contract verdict, or missing comparable timing. Exit 0 still leaves
  the NixOS quality rubric below for human review.

Gemma and Qwen are different models; the first comparison is between complete
serving stacks. Compact MTP versus Compact DFlash2 is the draft-mode comparison
if the remaining configuration stays fixed. Do not average across tiers or
substitute speed for correctness.

### Strata timing and token accounting

The [pinned Strata v0.2.46 source](https://github.com/Niko1221/Strata/tree/d339af10f7739b49ffcf49349250d7aef39a45a3/terminal/serve)
puts `timings` on the finish chunk and, with `include_usage`, puts `usage` on a
following chunk with empty `choices`. Both are preserved. In `server.py` and
`server_parts/core.py`, `timings.cache_n` is the effective prompt reuse count,
including slot state, and `prompt_n` is fresh prompt work. The runner checks
that these add up to `usage.prompt_tokens` and that the cache count agrees
with `usage.prompt_tokens_details.cached_tokens` when both are present. The
server can emit `cached_tokens: 0` by default when timing is wholly missing;
that alone cannot prove a fresh read. `wrapup_ms`, if present, is separate
from the original prompt's read time.

Strata's `timings.predicted_n` repeats `usage.completion_tokens`. Its
`timings.predicted_per_second` instead divides the engine's native generated
count (including accepted speculative tokens, excluding rejected drafts) by
its native decode time. API output accounting and native decode work can
differ, for example when the server inserts thinking-wrap-up tokens. The
runner uses the reported rate and requires positive `predicted_ms`, keeping
the API token count separate. The SSE response does not expose a distinct
exact native decode count, so `engine_decode_tokens` stays null for Strata.
Strata's authenticated `/metrics` history can expose `engine_generated`;
the benchmark does not scrape server history or infer a count by reversing
the rounded rate. Missing or zero native timing/rate stays unavailable.

## NixOS response rubric

Grade the saved `quality` answers by hand with profile labels hidden if
possible. Each criterion earns one point independently, for a total of 9.
Record criteria missed, exact harmful or invented advice, and any truncation.
A missing or `length`-finished answer gets 0 for that case; do not score any
separate reasoning text. Apply the same rubric and judge to each arm.

| Case | One point each |
|---|---|
| `list-merge` | Equal-priority list definitions merge; priority and ordering are separate. A minimal override such as `lib.mkForce [ "two" ]` yields only `two` in the stated situation. A minimal order modifier such as `lib.mkBefore [ "two" ]` puts `two` first while keeping `one`. |
| `systemd` | Correctly contrasts `/run/booted-system` with `/run/current-system` and explains what a difference can mean. Uses read-only targeted status and current-boot journal commands for `llama-server.service`, with useful filters/bounds. Proposes a plausible diagnostic order and respects the no-restart/no-deploy constraint. |
| `secrets` | Supplies the service a runtime `config.sops.secrets.<name>.path` or suitable credential-file reference; does not embed plaintext. Explains owner/group/mode and access from the service's execution context. Suggests bounded read-only metadata/access checks such as `stat`, `namei`, or service-user path readability without printing/decrypting the value. |

## Offline tests

From the checkout root:

```sh
python3 -B -m unittest discover -s machines/bandit/benchmarks -v
```

The fixtures use in-memory wire responses and synthetic telemetry. They need no
GPU, listening socket, Nix evaluation, or build.
