#!/usr/bin/env bash
set -euo pipefail

script=${1:?pass the path to typetype-garage-verify.sh}
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

export TEST_CALLS="$work/calls"
export TEST_KEY="GK0123456789abcdef01234567"
printf 'DOWNLOADER_S3_ACCESS_KEY=%s\nDOWNLOADER_S3_SECRET_KEY=mock-secret\n' "$TEST_KEY" > "$work/secrets"

cat > "$work/timeout" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
[[ $1 == --kill-after=1s && $2 == 2s ]]
shift 2
exec "$@"
MOCK
cat > "$work/sleep" <<'MOCK'
#!/usr/bin/env bash
[[ $# == 1 && $1 == 1 ]]
MOCK
cat > "$work/podman" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
[[ $# -ge 7 && $1 == exec && $2 == typetype-garage && $3 == /garage && $4 == -c && $5 == /etc/garage.toml ]]
shift 5
printf '%s\n' "$*" >> "$TEST_CALLS"
case "$*" in
  'layout show')
    case "$TEST_CASE" in
      delayed)
        if [[ $(wc -l < "$TEST_CALLS") == 1 ]]; then
          # Even a plausible version printed by a failed call is not readiness.
          printf 'Current cluster layout version: 1\n'
          printf 'mock-secret\n' >&2
          exit 1
        fi
        ;;
      unavailable) exit 124 ;;
      invalid) printf 'Unexpected layout output\n'; exit 0 ;;
      empty) printf 'Current cluster layout version: 0\n'; exit 0 ;;
      no-roles) printf 'No nodes currently have a role in the cluster.\n' ;;
      duplicate) printf 'Current cluster layout version: 2\n' ;;
    esac
    printf 'Current cluster layout version: 1\n'
    ;;
  'bucket info typetype-downloads')
    [[ $TEST_CASE != no-bucket ]] || exit 1
    printf '==== KEYS FOR THIS BUCKET ====\n'
    printf 'Permissions  Access key                              Local aliases\n'
    case "$TEST_CASE" in
      no-grant) ;;
      partial-grant) printf 'RW           %s  downloader\n' "$TEST_KEY" ;;
      duplicate-grant) printf 'RWO          %s  downloader\n' "$TEST_KEY" "$TEST_KEY" ;;
      *) printf 'RWO          %s  downloader\n' "$TEST_KEY" ;;
    esac
    ;;
  *) exit 99 ;;
esac
MOCK
chmod +x "$work/"{timeout,sleep,podman}
export PATH="$work:$PATH"

check() {
  export TEST_CASE=$1
  local expected_status=$2 expected_layouts=$3 expected_buckets=$4
  local status=0
  : > "$TEST_CALLS"
  bash "$script" "$work/secrets" > "$work/output" 2>&1 || status=$?
  if [[ $status != "$expected_status" ]] ||
    [[ $(grep -cFx 'layout show' "$TEST_CALLS" || true) != "$expected_layouts" ]] ||
    [[ $(grep -cFx 'bucket info typetype-downloads' "$TEST_CALLS" || true) != "$expected_buckets" ]] ||
    grep -qvEx 'layout show|bucket info typetype-downloads' "$TEST_CALLS" ||
    grep -qF -e "$TEST_KEY" -e mock-secret "$work/output"; then
    printf 'Failed Garage verification case: %s\n' "$TEST_CASE" >&2
    exit 1
  fi
}

check ready 0 1 1
check delayed 0 2 1
check unavailable 1 20 0
check invalid 1 1 0
check empty 1 1 0
check no-roles 1 1 0
check duplicate 1 1 0
check no-bucket 1 1 1
check no-grant 1 1 1
check partial-grant 1 1 1
check duplicate-grant 1 1 1
printf 'TypeType Garage verification tests passed\n'
