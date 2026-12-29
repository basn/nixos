# shellcheck shell=bash
# Called by the Hjem Fish function with bash -p to ignore Bash startup hooks.
set +x

# Let explicit CLI auth and diagnostic invocations use Nix directly. Scan
# conservatively rather than reimplementing Nix's option parser.
previous=
for arg in "$@"; do
    case "$arg" in
        --access-tokens|--extra-access-tokens|--help|--version|--debug|--verbose)
            exec nix flake update "$@"
            ;;
        access-tokens|extra-access-tokens)
            if [[ $previous == --option ]]; then
                exec nix flake update "$@"
            fi
            ;;
    esac
    if [[ $arg =~ ^-[[:alpha:]]*v ]]; then
        exec nix flake update "$@"
    fi
    previous=$arg
done

unset github_token
if ! github_token=$(GH_DEBUG='' gh auth token --hostname github.com 2>/dev/null) ||
    [[ ! $github_token =~ ^[a-zA-Z0-9_]+$ ]]; then
    printf '%s\n' \
        'nix-flake-update: no usable github.com credential from gh; continuing with your normal Nix configuration.' \
        'To sign in, run gh auth login --hostname github.com.' >&2
    exec nix flake update "$@"
fi

runtime_dir=${XDG_RUNTIME_DIR:-/run/user/$UID}
if [[ $runtime_dir != /* || ! -d $runtime_dir || ! -O $runtime_dir ]] ||
    [[ $(stat -Lc '%a' -- "$runtime_dir") != 700 ]]; then
    printf '%s\n' \
        'nix-flake-update: a private user runtime directory is required.' \
        'Run nix flake update to use your normal Nix configuration.' >&2
    exit 1
fi

config_file=
trap 'if [[ -n $config_file ]]; then rm -f -- "$config_file"; fi' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
config_file=$(umask 077; mktemp -- "$runtime_dir/nix-flake-update.XXXXXXXX") || exit 1

# Unlink the empty mode-0600 file before writing the credential. Nix reads it
# through the open descriptor, which also handles cleanup on failure or signals.
exec {config_fd}<>"$config_file" || exit 1
rm -- "$config_file" || exit 1
trap - EXIT

# Nix appends missing hosts without replacing configured credentials. Keep the
# fetched credential out of the environment and use only the include path there.
printf 'extra-access-tokens = github.com=%s\n' "$github_token" >&"$config_fd" || exit 1
unset github_token GH_TOKEN GITHUB_TOKEN
NIX_CONFIG="${NIX_CONFIG:+$NIX_CONFIG$'\n'}include /proc/self/fd/$config_fd" \
    exec nix flake update "$@"
