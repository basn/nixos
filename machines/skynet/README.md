# Skynet

Flake output: `skynet`. [`inference.nix`](inference.nix) configures
`Qwen/Qwen4-35B-A3B` at checkpoint revision
`c93e56b88723044caa5fb44d752795e41f7a0cc8`. The existing
`https://skynet.basn.se/v1` endpoint, bearer authentication, Unix socket,
and restricted Nginx TLS ingress are unchanged. Clients must request the exact
model ID; the previous Qwen3.8 and Qwen3.5 IDs are not aliases. When migrating
from an older model, notify external clients before activation: serving is
text-only and limited to a single concurrent sequence. The Qwen4 parser
supports OpenAI-compatible `tool_choice: "auto"` on `/v1/chat/completions`,
including streaming. vLLM returns structured calls for the client to handle;
Skynet does not execute them.

[`secrets/inference.yaml`](secrets/inference.yaml) holds only `VLLM_API_KEY`.
It is shared with [battlestation's OpenCode wrapper](../battlestation/README.md#skynet-provider).
Keep this file single-purpose: every recipient can decrypt all keys in it.

The offline container uses unquantized BF16 weights, TP2 on both H100 NVLs,
the Python frontend, pinned-host Engram offload (the image default), NVFP4 KV
cache, an FP8 indexer cache, 0.88 GPU memory utilization, and a 300 GiB memory
limit with no swap allowance. Context is capped at 262,144 tokens. Prefix
caching, FlashInfer autotuning, and speculative decoding (MTP) are off.

## Stage before activation

Skynet auto-upgrades from GitHub `main`; merging a change can lead to activation
on the next scheduled upgrade. Coordinate the deployment window and **stage
the checkpoint and image before merging the change to `main`**. CI does not
stage these artifacts or gate auto-upgrades.

Use the exact `linux/amd64` manifest for the image in the official
[Qwen4 vLLM recipe for H100/BF16](https://recipes.vllm.ai/Qwen/Qwen4-35B-A3B?hardware=h100&variant=bf16&features=tool_calling%2Creasoning%2Ctext_only).
On 2026-12-22, the
[`qwen4` Docker Hub tag](https://hub.docker.com/v2/repositories/vllm/vllm-openai/tags/qwen4)
still resolved to the pinned platform manifest through a multi-platform index.
The recipe targets vLLM 0.36.0; the latest published release was 0.35.0.
Stage the platform manifest shown here:

```sh
image=docker.io/vllm/vllm-openai@sha256:5db74326d369be645e368454e81e0fd46e5bc0b383996254838bd776ebcd88ae
sudo podman pull "$image"
sudo podman image exists "$image"
```

The unit uses `pull = "never"`; a cached mutable tag alone is not the staging
check. The tested image reported vLLM `0.1.dev26393+gf247de72b`.

As of 2026-12-22, the pinned revision was still the latest on the
[upstream BF16 checkpoint’s `main` branch](https://huggingface.co/Qwen/Qwen4-35B-A3B/commits/main).
The 113.7 GB production checkpoint goes under
`/var/lib/skynet-qwen4-bf16/c93e56b88723044caa5fb44d752795e41f7a0cc8/`.
Keep the previous Qwen4 revision and receipt if staged, the Qwen3.8 checkpoint
at `/var/lib/skynet-qwen38-fp8`, the Qwen3.5 cache at `/var/lib/skynet-inference`,
and the previous image and generation for rollback.

Run the following in an authorized root shell on Skynet with an installed
Python 3.11+ and this repository’s verifier available:

```sh
set -eu
umask 077
revision=c93e56b88723044caa5fb44d752795e41f7a0cc8
base=/var/lib/skynet-qwen4-bf16
dest="$base/$revision"
install -d -m 0700 "$base"
test ! -e "$dest" && test ! -L "$dest" || exit 1
stage=$(mktemp -d "$base/.staging.XXXXXX")
```

Populate `"$stage/checkpoint"` from the
[pinned upstream tree](https://huggingface.co/Qwen/Qwen4-35B-A3B/tree/c93e56b88723044caa5fb44d752795e41f7a0cc8)
using that revision’s `resolve` URLs and preserving relative paths. Do not
include a Git checkout’s `.git` or download client cache.

To reuse the trial files, copy them with reflinks where supported and allow
space for a full copy otherwise:

```sh
trial_revision=849378c8db0d4537b7c6731738147378729d8920
cp -a --reflink=auto "/var/lib/skynet-qwen4-bf16-trial/$trial_revision/checkpoint" "$stage/checkpoint"
```

Before verifying a reused copy, replace `README.md` and the three changed
shards (`model-00031-of-00033.safetensors`, `model-00032-of-00033.safetensors`,
and `model-00033-of-00033.safetensors`) with files from the new revision. The
upstream commit describes an MTP weights update; Skynet keeps MTP disabled.

After populating the staging directory, verify and publish it:

```sh
chown -R root:root "$stage/checkpoint"
chmod -R go-w "$stage/checkpoint"
python3 machines/skynet/verify-qwen4-checkpoint.py "$stage/checkpoint" > "$stage/verified.json"
mv -nT "$stage" "$dest"
test ! -e "$stage"
```

The [verifier](verify-qwen4-checkpoint.py) reads metadata from the pinned
upstream revision and checks every file, including all 33 safetensors shards,
the index, tokenizer, and model-supplied code. Do not copy the trial’s receipt
or publish a failed staging tree. The unit checks the new receipt and required
files, then mounts only `checkpoint/` read-only at `/model`; it does not
re-hash the checkpoint at every restart. Keep the verified production tree
root-controlled and rerun verification before replacing any artifact.

## Deploy and roll back

Build the exact intended Skynet configuration and review the generation diff
before switching. Check `nixos-upgrade.service` and its timer, and confirm an
allowlisted client is available. Drain before stopping the previous service,
and arm an independent host rollback before interrupting production. On
failure, restore the retained generation and original admission, then verify
that the previous model returns an authenticated completion and rejects
unauthenticated requests.

After switching, check local socket health and authenticated model listing, and
plain and streamed completions on the normal TLS ingress from an allowlisted
client. Verify an automatic synthetic tool call returns an ID, the expected
function name, and valid JSON arguments, then send a fixture result with that
ID and check the final response uses it without executing any generated
command. Confirm missing/invalid keys receive `401`, disallowed clients receive
`403`, and no temporary gate or watchdog remains.

In the isolated 2026-12-04 trial on the previous checkpoint revision, Qwen4
returned the exact hidden value from a 261,854-token prompt with no observed
truncation (10.55 s to first token). The trial did not cover concurrent long
requests or authenticated production TLS with Qwen4.
