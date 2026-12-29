# Updating flakes with your GitHub CLI login

On battlestation and laptop, Hjem provides `nix-flake-update` in Fish. Use it
when updating a trusted flake with GitHub inputs:

```fish
nix-flake-update
nix-flake-update nixpkgs --flake ~/nixos
```

The helper passes its arguments to `nix flake update`. It uses the active
`github.com` credential from `gh` for that invocation. If `gh` has no usable
credential, the helper reports it and continues with your usual Nix settings.
Sign in on the desktop with `gh auth login --hostname github.com` if needed.

The helper supplies a fallback for `github.com` through a private runtime
configuration file. It unlinks the file before writing the credential, and Nix
reads it through an open file descriptor. The credential is not added to your
shell environment or saved in Nix configuration. If `gh` uses `GH_TOKEN` or
`GITHUB_TOKEN`, the helper omits those variables from the authenticated Nix
process. Existing Nix credentials keep precedence. Use plain `nix flake update`
for the usual behavior; the helper also uses plain Nix if you pass explicit
access-token options or request verbose or debug logging.
