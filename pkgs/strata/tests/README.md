# Offline Strata–Hermes interoperability

Use the already available source trees and Python dependencies. This check is
for Strata v0.2.46 (`d339af10f7739b49ffcf49349250d7aef39a45a3`, pinned in
[`default.nix`](../default.nix)) and Hermes Agent 1.0.6
(`07169de376583a27154f00f554b2503caa58483a`, pinned in
[`flake.lock`](../../../flake.lock)). Use the installed Hermes Python
environment (OpenAI SDK **2.54.0**) with `jinja2` and `regex` importable.
If `regex` is available only in another local package directory, point
`PYTHONPATH` at its site-packages directory for the same Python ABI.

From the repository root, set `strata`, `hermes` and `python` to absolute
paths to the source trees and interpreter, respectively:

```bash
"$python" -B pkgs/strata/tests/hermes-chat.py "$strata" "$hermes"
PYTHONPATH="$strata/terminal${PYTHONPATH:+:$PYTHONPATH}" "$python" -B -m unittest \
  serve.test_qwen4_dialect serve.test_qwen4_render
```

The first command starts the real Python server on an ephemeral loopback
port with upstream `MockEngine`, `ByteTokenizer` and the vendored Qwen4 chat
template. It exercises Hermes' custom-provider Chat Completions transport,
the OpenAI SDK's JSON and SSE decoding, and Hermes' Relay chunk accumulator.
It checks reasoning separation, `medium` → `high` and `none` → thinking off,
schema-typed tool arguments (`"75001"` stays a string), and a second turn that
renders the prior reasoning, call, and matching tool result. The second command
runs upstream parser/renderer cases and compares prompt strings against the
reference Qwen4 encoder's fixtures. Neither command needs model weights,
CUDA, an inference executable, or a running service.

**Context compatibility:** Strata's `/v1/models` reports the served window.
Hermes' real resolver reads that value and its startup guard rejects 32,768
tokens for a custom route: it requires at least **64,000**. Setting
`model.context_length: 32768` still fails the guard. Claiming 65,536 in Hermes
while serving 32,768 only bypasses the client guard; the same over-32K prompt
still returns HTTP 400. With a 65,536-token engine limit, discovery, the guard,
and that request pass in the loopback test. A future Hermes cutover therefore
needs a **verified** server window of at least 64,000 (for example 65,536),
with real model and memory validation on Bandit. The byte-token fixture
doesn't establish whether the Compact model fits at that setting.
