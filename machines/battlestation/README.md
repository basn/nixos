# Battlestation

Flake output: `battlestation`.

Battlestation is the AMD desktop and gaming workstation. It runs Wayland
sessions for Plasma 6 and Umbriel/Noctalia, Steam with 32-bit graphics support,
PipeWire, and the CachyOS kernel with ZFS support. The optional VR
specialisation is retained in `specialisation.nix`; it is currently disabled.

The pinned [CachyOS kernel package](https://github.com/xddxdd/nix-cachyos-kernel/issues/115)
disables Rust for ThinLTO builds with `pahole` older than 1.33 to avoid BTF failures
in Rust modules. The pinned CachyOS 7.4.0-5 kernel uses `pahole` 1.32.
Battlestation pairs the BORE/ThinLTO x86-64-v3 variant with `zfs_cachyos` 2.4.5
and keeps BTF enabled.

`audio.nix` contains PipeWire and device rules, `desktop.nix` contains the
Wayland desktop and greeter setup, `cachyos-proton.nix` provides the local
Proton helper, and `opencode.nix` defines the OpenCode integration.
Battlestation uses the [shared sudo-rs policy](../../README.md#sudo-policy),
which keeps passwordless sudo for `wheel`.
The OpenCode server configuration, CLI preferences, custom theme, and certificate are managed
through the shared `hjem/tooling.nix` module, while this host alone provides the
OpenCode package, helper commands, and SOPS-backed MCP environment.
Edit CLI preferences in `hjem/configs/opencode-cli.json`, not the store-backed
live file; see the [shared permission and preference behavior](../../README.md#what-is-in-this-repo).
The shared `hjem/configs/opencode-onedark-dark.json` installs
`~/.config/opencode/themes/onedark-dark.json`, selected in dark mode and matching
Neovim's OneDarkPro `onedark_dark` colors with a true-black background.

For interactive flake updates, see
[using your GitHub CLI login in Fish](../../docs/desktop-flake-updates.md).

## Local MCP servers

The Home Assistant and NixOS MCP executables are part of battlestation's
system closure, so the host build and cache include them. Hjem generates
battlestation's OpenCode config from the shared JSON with direct executable
paths for these two servers. This avoids launching `nix run` when OpenCode
connects. The NixOS MCP uses the same locked upstream `mcp-nixos` input as Hermes.
The host package for `ha-mcp` 9.1.0 uses the locked pytest 9.1.1 `monkeypatch`
module during its pytest 9.2.0 checks so teardown can restore attributes on
test proxies and mocks. The existing test selection and runtime dependencies
are unchanged. Remove the workaround once the package passes its suite with
the pinned pytest unmodified.

Home Assistant still gets `HOMEASSISTANT_URL` and `HOMEASSISTANT_TOKEN` from the
existing SOPS environment. Use `oc --standalone` if the shared OpenCode server
was started without it. After activation, `/mcps` shows each server's connection
status.

## Hermes client

`oc` exports the mode-0400 SOPS `opencode-mcp-env` file, now including
`HERMES_API_KEY` for the native remote provider. After an authorized deployment,
use `oc --standalone` when the V2 shared background server was started without
that environment: exporting a key in a later client does not update an existing
server's environment. No background service is restarted by this change.
Use `@hermes` or explicitly ask Astra to delegate remote work to Hermes.
See [remote authority and prerequisites](../hermes/README.md#opencode-api).

Laptop receives the shared JSON but has no corresponding SOPS environment or
`oc` wrapper. Before using Hermes there, securely provision the same
`HERMES_API_KEY` into its OpenCode server environment (or an authorized provider
connection); do not copy it into the JSON or the Nix store.

## Skynet provider

After activation, `oc` reads `VLLM_API_KEY` from the runtime secret shared with
[Skynet](../skynet/secrets/inference.yaml) and exports it as `SKYNET_API_KEY`.
Run `oc --standalone` so the private OpenCode server inherits the key, then select
**Skynet / Qwen4 35B A3B** in `/models`. The source IP must be on the
[Skynet ingress allowlist](../skynet/inference.nix).

## Configured services

Umbriel defaults to dwindle with nine fixed workspaces numbered `1`–`9` on each
monitor (DP-1 and DP-2). Empty workspaces are retained; there is no named Discord
workspace. Existing numeric shortcuts select or move windows to positions `1`–`9`.
Master layout settings remain available when switching layouts.

Noctalia's workspace widget is a taskbar grouped by workspace, showing app icons
on both active and inactive workspaces with one icon per app. Empty workspaces
remain visible. Numeric labels are always shown inside groups, including occupied
ones.
Workspace group backgrounds and outlines are disabled; icons, labels, and grouping
are retained.
The host-local Hjem-managed `~/.config/noctalia/workspaces.toml` requests
`icon_scale = 1.125` (about 18px from a 16px base, subject to bar fit); bar thickness
is unchanged.
UI settings in `~/.local/state/noctalia/settings.toml` merge last and can override
these declarative defaults.

- Noctalia Greeter on greetd, Plasma 6, and the Umbriel/Noctalia session.
- [Luciole](https://github.com/noctalia-dev/luciole) is available through Hjem
  without changing file manager defaults or portals.
- NetworkManager, PipeWire/WirePlumber, and GNOME Keyring for Umbriel sessions.
- Steam, Gamescope support, and 32-bit graphics; the VR specialisation remains
  available but disabled.

## DP-1 gamma boost

After activation, run `gamma-boost` from the Umbriel session or use these
battlestation-only shortcuts:

| Shortcut | Command | Effect |
| --- | --- | --- |
| Super+F9 | `gamma-boost normal` | Release gamma control and restore the original ramp |
| Super+F10 | `gamma-boost dusk` | Mild boost (1.35) |
| Super+F11 | `gamma-boost night` | Stronger boost (1.8) |
| Super+F12 | `gamma-boost extreme` | Maximum boost (3.0) |
| Super+G | `gamma-boost toggle` | Switch between normal and the last successful boost (initially dusk) |

Use `gamma-boost set 1.8` for a custom value from 1.0 to 3.0 inclusive.
`set 1.0` is equivalent to `normal`. Toggle remembers custom values too, for
the current Wayland socket in the login runtime directory.

The native Wayland gamma ramp affects everything shown on the 180 Hz Samsung
Odyssey G5 on DP-1, including the desktop, games, and video. DP-2 is never
selected. There are no Steam Launch Options or vkBasalt changes.

Nothing controls the display until a boost is requested. Press Super+F9 or run
`gamma-boost normal` for a manual reset; the boost also ends when its client
exits or you leave the session. If the shortcut appears to do nothing, run the
command in a terminal to see whether the compositor lacks gamma control, the
DP-1 monitor is unavailable, or control was denied (for example, another
client already owns it). If a boost drops after it was applied, check
`journalctl -t gamma-boost` for a disconnect or revoked gamma control.

## DP-1 vibrance boost

After activation, run `vibrance-boost` with one of these commands from the
Umbriel session, or use the matching battlestation-only shortcut:

| Shortcut | Command | Effect |
| --- | --- | --- |
| Super+Shift+F9 | `vibrance-boost normal` | Remove the vibrance shader |
| Super+Shift+F10 | `vibrance-boost natural` | Mild boost, up to 1.15× chroma |
| Super+Shift+F11 | `vibrance-boost vivid` | Stronger boost, up to 1.35× chroma |
| Super+Shift+F12 | `vibrance-boost extreme` | Maximum boost, up to 1.6× chroma |
| Super+Shift+G | `vibrance-boost toggle` | Switch between normal and the last successful boost (initially natural) |

Vibrance is off by default. It runs independently of gamma boost and targets
only DP-1 when the configured Samsung Odyssey G5 is connected. The shader adds
chroma to muted colors, protects highly saturated colors, and preserves neutral
grays and alpha. Umbriel's selection is transient; the last successful preset is
remembered per Umbriel socket in the login runtime directory.

While enabled, the shader adds a fullscreen composition pass and disables
direct scanout on DP-1. Use `vibrance-boost normal` to remove that pass. Umbriel
excludes screen shaders from screencopy and image-copy captures by default
(`effects.in_capture = false`); capturing DP-1 with the shader visible can
require an extra composition. Recordings, replays, and screen shares may look
different from the physical display depending on the capture path.

The command leaves other DP-1 screen effects alone. If a shortcut appears to do
nothing, run its command in a terminal to see errors and use `umbriel effects`
to inspect the selected preset and shader state.

## GPU Screen Recorder replay shortcut

On battlestation, Umbriel binds **Alt+F10** to `gsr-ui-cli replay-save`.
Replay must already be running for this shortcut to save a clip.

After activating the configuration, clear only the **Save replay** shortcut in
GPU Screen Recorder's hotkey settings. Leave the other GSR shortcuts enabled
as configured. This prevents GSR and Umbriel from both handling Alt+F10.

## Raw HID access

[`hid.nix`](hid.nix) grants the active local seat user access to `hidraw`
nodes for the Pulsar X2 CrazyLight (`3710:3414`), its 8K receiver
(`3710:5406`), and the reported firmware update IDs `3554:f403` and
`3554:f40a`. It also matches the wired Keychron Q3 HE (`3434:0b31`)
as an explicit fallback for QMK detection. Each rule matches an exact USB
vendor/product pair.

## Temporary i686 Mesa workaround

[nixpkgs PR #604863](https://github.com/NixOS/nixpkgs/pull/604863) enabled
Panfrost virtio and exposed a build failure on i686 in Mesa 26.3.2: a Panfrost
virtio function used `size_t` where the interface requires `uint64_t`. The
overlay in [`default.nix`](default.nix) disables only `panfrost-virtio` in the
32-bit Mesa used by graphics and Steam. AMD and Intel virtio support, the
rest of 32-bit graphics, and x86_64 Mesa keep their existing settings.

The pinned `nixpkgs-unstable-small` revision `b81e9f8b143b` applies
[upstream fix `e47f53b9`](https://gitlab.freedesktop.org/mesa/mesa/-/commit/e47f53b945d1e9e1fe1d1ed617835c9d7aa0d470).
The overlay stays in place until battlestation's `pkgs.pkgsi686Linux.mesa`
builds with Panfrost virtio enabled and the overlay removed.

## Boot console

Bootvine replaces Plymouth with a live systemd dependency tree on tty12 during
the systemd initrd, stage 2, and shutdown. Its default ANSI colors use the
OneDarkPro `onedark_dark` terminal palette, matching Neovim: black background
(`#000000`) and foreground `#abb2bf`. `console.colors` also applies this palette
to all virtual consoles. Quiet/log parameters, the kernel, ZFS credential
requests, and the greeter are unchanged.

Keep a known-good boot generation before trying this on hardware. Real boot
has not been tested: check encrypted ZFS unlock through systemd-ask-password,
the Swedish console keymap (including password punctuation), wrong-password
retry, handoff to the Noctalia greeter, and the shutdown display. Build success
alone does not verify the ZFS password interaction or console handoff.

```sh
nix build .#nixosConfigurations.battlestation.config.system.build.toplevel --no-link
```
