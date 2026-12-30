# NixOS Flake

Personal NixOS flake for multiple machines and install media.

## What Is In This Repo

- Multi-host NixOS flake in `flake.nix`
- Shared modules in `common/`
- Host-specific configs in `machines/`
- Optional user environment via `hjem/`
- Per-host role and service documentation in `machines/<host>/README.md`

Hosts importing `hjem/default.nix` share the Codex Fish helper and OpenCode
configuration files from `hjem/tooling.nix`. The OpenCode package, helper
commands, and SOPS-backed MCP environment remain host-specific; currently only
battlestation provides that system setup and its credentials. The shared
OpenCode configuration on laptop and battlestation uses `astra-orchestrator` to
delegate implementation to `sol-coder` and repository research to `explore`.
The orchestrator uses `openai/gpt-6.3-astra` and the coder uses
`openai/gpt-6.2-sol`.
Both IDs are explicitly registered under `providers.openai.models` because the
OpenCode catalog may lag releases. No capabilities or limits are guessed:
[OpenCode's custom-model defaults](https://opencode.ai/docs/models#aliases)
apply until catalog metadata arrives (200k context, 32k output, text/image input,
text output, JSON tools). Existing Terra/Luna choices remain unchanged.
Offline routing declarations check: `python3 -B tests/opencode-models.py`.
Explicit remote work can use `@hermes` or requested delegation to `hermes` via
the native API at `https://api.hermes.basn.se/v1`; see
[Hermes API setup and authority](machines/hermes/README.md#opencode-api).
The shared config alone does not provision credentials on laptop or other clients.
Local agents use OpenCode's built-in permission defaults, without custom global
or local-agent permission rules. The base policy allows tools, including shell
commands, and asks before reading `.env` and `.env.*` files (except
`.env.example`). Built-in agent restrictions still apply, including read-only
`explore`. Delegation instructions and depth are unchanged, as are Hermes's
approval and security policies and saved project approvals. Repository
authorization rules in `AGENTS.md` still apply; tool access is not deployment
authority. This is not a sandbox: shell runs with the user's authority.
Built-in formatters are enabled when available; no formatter is installed here.

On laptop and battlestation, select **Skynet / Qwen4 35B A3B**
(`skynet/qwen4-35b-a3b`) in `/models` for the current session, or pass
`--model skynet/qwen4-35b-a3b` to `opencode run`. Skynet requires a valid
`SKYNET_API_KEY` in the OpenCode server environment and a source IP on the
[Skynet ingress allowlist](machines/skynet/inference.nix).
On battlestation, [`oc --standalone`](machines/battlestation/README.md#skynet-provider)
loads the shared SOPS key into a private OpenCode server.
Laptop has no `oc` wrapper or SOPS environment for OpenCode: supply the key
securely to its server environment, or launch `opencode --standalone` from a
shell where it is already exported. Keep the key out of the JSON and Nix store.

Hjem also manages `~/.config/opencode/cli.json` from
`hjem/configs/opencode-cli.json`, preserving the inspected battlestation
preferences (word-wrapped unified diffs, automatic sidebar, hidden
scrollbar, visible thinking, animations). Laptop preferences were not inspected.
The theme is explicitly `onedark-dark` in dark mode, not built-in `one-dark`:
`hjem/configs/opencode-onedark-dark.json` is installed as
`~/.config/opencode/themes/onedark-dark.json` on laptop and battlestation.
This native V2 theme matches Neovim's OneDarkPro `onedark_dark` palette
([pinned v2.29.0 palette](https://github.com/olimorris/onedarkpro.nvim/blob/v2.29.0/lua/onedarkpro/themes/onedark_dark.lua)),
with true-black `#000000` background, `#abb2bf` foreground, and dark raised
surfaces. Neovim and terminal settings are unchanged. After activation, a new
theme file requires restarting the OpenCode client for discovery.
Activation replaces existing files (`clobberFiles = true`), including laptop's
CLI preferences. Change preferences in the repository: the store-backed file
may prevent persistent UI setting changes, or activation may replace them.

Battlestation provisions the
[Home Assistant and NixOS MCPs](machines/battlestation/README.md#local-mcp-servers)
in its system closure. Laptop keeps the shared launchers, which use the locked
`nixpkgs-unstable-small` input from the checkout at `/home/basn/nixos`. The
[UniFi MCP 0.2.23](https://github.com/yo61/unifi-mcp/releases/tag/v0.2.23) and
draw.io also use that checkout path for their Node.js environment on both hosts.

## Flake Outputs

`flake.nix` is the authoritative inventory of NixOS hosts and installation
media; read it to identify affected outputs and imports.

The default NixOS and package set is the locked `nixpkgs` input
(`nixos-26.11-small`), including for both installer ISOs. Hosts with an explicit
`nixpkgsLib` override in [`flake.nix`](flake.nix) use the locked
`nixpkgs-unstable-small` input (`nixos-unstable-small`) instead. Individual
packages and module inputs can still use their separately configured sources.

### Sudo policy

Installed hosts use sudo-rs through [`common/common.nix`](common/common.nix).
The `sudo` command keeps its usual name and `wheel` remains passwordless.
The upstream NixOS module also defaults the `su` wrapper to the sudo-rs
package. The installer ISOs do not import this policy. The restricted Hermes
audit account keeps [its single command allowance](machines/hermes/README.md#restricted-audit-sudo)
only on the audit targets.

After an authorized activation, check `sudo --version` reports sudo-rs. From
a `wheel` account, check `sudo -n id -u` prints `0` without prompting.

### Build and validation

GitHub Actions is the default build path. Every push to `main` starts
[build-cache host selection](docs/github-build-cache.md), which compares system
derivations and builds only changed hosts. Documentation-only pushes can
evaluate the fleet without host builds. Manual dispatch and missing-baseline
fallbacks select the full fleet. ISO images and dedicated test outputs are not
built by this workflow, and CI is not a deployment gate.

Run installed non-build checks first. Local builds require explicit permission,
even for a generic implementation or validation request; explain why and ask
first. Avoid incidental builds from `nix shell`, `nix run`, or evaluation using
import-from-derivation. Commit, push, PR creation, workflow dispatch, and
deployment each still require explicit authorization. Report pending CI as
pending, not passed, and give the exact revision and covered outputs when known.

### Standalone validation (local or CI)

From the checkout root, use the same entry point locally or in CI:

```sh
bash scripts/validate-flake.sh
bash scripts/validate-flake.sh --host services --host hermes
bash scripts/validate-flake.sh --all-hosts
bash scripts/validate-flake.sh --json --host services
# Only with explicit build permission:
bash scripts/validate-flake.sh --build-checks --host services --build-hosts
```

The default runs `nix flake check --no-build`. There is currently no `checks`
output; this is flake validation, not a build of all system closures.
`--build-checks` allows flake check to build declared checks, if present.
`--host` separately evaluates each selected `config.system.build.toplevel.drvPath`;
`--all-hosts` discovers names from `nixosConfigurations`, including ISO configs.
`--build-hosts` requires host selection and builds their toplevels sequentially
with `--no-link`. It never activates anything. ISO images and custom
`system.build` test outputs are not built by this command.

Every Nix call forbids lock writes and updates. Evaluation-only calls also set
`allow-import-from-derivation = false`: evaluations requiring IFD fail rather
than realizing derivations, even with `--no-build`. This can block otherwise
valid configurations; it does not prohibit input downloads, store writes, or
evaluation caches. Explicit build stages retain normal Nix IFD behavior.
Independent stages continue after failures and the final status is nonzero if
any requested stage fails. Interruptions exit 130 (INT) or 143 (TERM), mark the
running stage failed, and report work not started as skipped.
Full stdout/stderr files persist in a unique ignored
`.ci/validate-flake.*` directory, with per-stage paths in the summary; review
logs before sharing them. Unknown or non-simple host names are rejected safely.
This standalone runner does not change the existing CI selection/build policy.

`--json` requires an installed `python3` (standard-library JSON encoding only;
not needed for human output). Once validation starts, stdout contains exactly
one JSON document on success, failure, or handled INT/TERM interruption; Nix
diagnostics stay in persistent logs. The top-level `exit_code` matches the
process exit code: 0 for success, 1 for validation failure, or the signal codes
above. `stages` entries contain `stage` (`flake_check`, `host_discovery`,
`host_evaluation`, `host_build`, or `host_selection` when inventory is unavailable),
`host` (string or null), `status` (`passed`, `failed`, `skipped`), `exit_code`,
`log_path`, and `detail`. Stage exit codes are actual child results (including
the terminated child on interruption), null if not run, or synthetic 64 for an
unknown/unsupported host. `log_path` is a directory containing `stdout` and
`stderr` for executed stages; skipped stages have empty directories, and
rejected hosts have a `stderr` explanation.

`--help` prints human help and exits 0 even with `--json`. Argument errors
(exit 64) and pre-validation setup failures (exit 1, including missing Python
or log-directory creation failure) may emit stderr and no JSON. JSON encoding
failure itself exits nonzero and may leave stdout empty or incomplete.

Offline runner tests: `python3 tests/validate-flake.py` (Python standard library).

Only with explicit local-build permission, build the affected host or image
without creating a `result` symlink:

```sh
nix build .#nixosConfigurations.<host>.config.system.build.toplevel --no-link
nix build .#nixosConfigurations.<iso>.config.system.build.isoImage --no-link
```

Where present, host READMEs under `machines/` describe their role, configured
services, primary configuration files, and matching build command.
The Cygate directories document their `nixos-sov` output names.

## Repository Layout

```text
.
├── flake.nix
├── flake.lock
├── common/
├── hjem/
├── machines/
│   ├── battlestation/
│   ├── laptop/
│   ├── services/
│   └── ...
├── modules/
└── secrets/
```
