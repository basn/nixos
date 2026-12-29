#!/usr/bin/env bash
set +x
set -euo pipefail

# Exiting with this status distinguishes terminal throttling from a baseline
# which genuinely cannot evaluate (e.g. because it lacks a newly added host).
readonly rate_limited=75
readonly wait_budget=120
readonly rate_limit_message='(api rate limit exceeded|secondary rate limit|abuse detection)'
export LC_ALL=C

error() {
  printf '::error::%s\n' "$*" >&2
}

verify() (
  local expected=${NIX_GITHUB_TOKEN:-}
  if [[ ! "$expected" =~ ^[[:graph:]]+$ ]]; then
    error 'NIX_GITHUB_TOKEN is missing or is not a GitHub token.'
    return 1
  fi

  local tokens entry effective=
  if ! tokens="$(nix config show access-tokens 2>/dev/null)"; then
    error 'Could not read the effective Nix access-tokens setting.'
    return 1
  fi
  while read -r entry; do
    if [[ "$entry" == github.com=* ]]; then
      effective="${entry#github.com=}"
    elif [[ "$entry" == github.com/*=* ]]; then
      error 'A path-specific Nix GitHub credential would override the verified token.'
      return 1
    fi
  done < <(printf '%s\n' "$tokens" | tr ' ' '\n')
  if [[ "$effective" != "$expected" ]]; then
    error 'Effective Nix github.com credential does not match NIX_GITHUB_TOKEN.'
    return 1
  fi

  local directory headers response line name value status limit remaining reset retry_after now retry_at delay
  local attempt waited=0
  directory="$(mktemp -d)" || return 1
  trap 'rm -rf -- "$directory"' EXIT
  for attempt in 1 2 3; do
    # Match the Authorization form used by the Nix GitHub fetcher. Put it on
    # stdin, not in curl's argument list; ignore curlrc and do not follow redirects.
    : > "$directory/body"
    if ! headers="$(
      printf 'Authorization: token %s\n' "$effective" |
        curl -q --silent --proto '=https' --connect-timeout 10 --max-time 20 \
          --header @- --header 'Accept: application/vnd.github+json' \
          --max-filesize 131072 --dump-header - --output "$directory/body" \
          https://api.github.com/rate_limit 2>/dev/null
    )"; then
      error 'GitHub REST credential check could not complete its HTTPS request.'
      return 1
    fi
    status='' limit='' remaining='' reset='' retry_after=''
    while IFS= read -r line; do
      line="${line%$'\r'}"
      if [[ "$line" =~ ^HTTP/[^[:space:]]+[[:blank:]]+([0-9]{3})($|[[:blank:]]) ]]; then
        # Ignore intermediate response headers, including a proxy CONNECT.
        status="${BASH_REMATCH[1]}" limit='' remaining='' reset='' retry_after=''
        continue
      fi
      name="${line%%:*}"
      value="${line#*:}"
      value="${value#"${value%%[![:blank:]]*}"}"
      value="${value%"${value##*[![:blank:]]}"}"
      case "${name,,}" in
        x-ratelimit-limit)     if [[ "$value" =~ ^[0-9]{1,12}$ ]]; then limit=$((10#$value)); fi ;;
        x-ratelimit-remaining) if [[ "$value" =~ ^[0-9]{1,12}$ ]]; then remaining=$((10#$value)); fi ;;
        x-ratelimit-reset)     if [[ "$value" =~ ^[0-9]{1,12}$ ]]; then reset=$((10#$value)); fi ;;
        retry-after) retry_after="$value" ;;
      esac
    done <<< "$headers"
    printf 'GitHub REST: HTTP %s, quota=%s, remaining=%s, reset=%s (Unix time)\n' \
      "${status:-unknown}" "${limit:-unknown}" "${remaining:-unknown}" "${reset:-unknown}" >&2

    if [[ "$status" == 200 ]]; then
      # This endpoint also works anonymously (60 requests per hour). Require
      # an authenticated quota so a stripped header cannot pass the check.
      if [[ -z "$limit" || "$limit" -le 60 || -z "$remaining" ]]; then
        error 'GitHub REST did not report an authenticated core quota.'
        return 1
      fi
      if [[ "$remaining" != 0 ]]; then
        return 0
      fi
    elif [[ "$status" != 429 ]]; then
      response="$(< "$directory/body")"
      if [[ "$status" != 403 || ! ( "$remaining" == 0 || -n "$retry_after" || "${response,,}" =~ $rate_limit_message ) ]]; then
        error 'GitHub REST rejected the credential check or returned an unexpected response.'
        return 1
      fi
    fi

    if (( attempt == 3 )); then
      error 'GitHub REST rate limit persisted after 3 attempts.'
      return "$rate_limited"
    fi
    now="$(date +%s)"
    delay=0
    if [[ -n "$retry_after" ]]; then
      if [[ "$retry_after" =~ ^[0-9]{1,12}$ ]]; then
        delay=$((10#$retry_after))
      elif [[ "$retry_after" =~ ^[0-9]+$ ]]; then
        error "GitHub REST Retry-After exceeds the ${wait_budget}s rate-limit budget."
        return "$rate_limited"
      elif retry_at="$(date -u -d "$retry_after" +%s 2>/dev/null)"; then
        delay=$((retry_at - now))
      else
        error 'GitHub REST supplied an invalid Retry-After header.'
        return "$rate_limited"
      fi
    fi
    if [[ "$remaining" == 0 && -n "$reset" ]] && (( reset - now > delay )); then
      delay=$((reset - now))
    fi
    # For an unqualified throttle, GitHub recommends waiting at least one minute.
    if [[ -z "$retry_after" && ( "$remaining" != 0 || -z "$reset" ) ]]; then
      delay=$((60 * attempt))
    fi
    if (( delay < 2 ** attempt )); then
      delay=$((2 ** attempt))
    fi
    if (( waited + delay > wait_budget )); then
      error "GitHub REST requested a ${delay}s wait, exceeding the remaining $((wait_budget - waited))s rate-limit budget."
      return "$rate_limited"
    fi
    printf 'GitHub REST rate limited: retrying in %ss (attempt %s/3).\n' "$delay" "$((attempt + 1))" >&2
    sleep "$delay"
    waited=$((waited + delay))
  done
)

run_nix() (
  local directory pid line status=0 throttle=false exceeded=false body=false
  local retry_ms waited_ms=0 github_throttle=false github_forbidden=false
  local http_error="^[[:space:]]*(error|warning): unable to download 'https://(api[.]github[.]com|codeload[.]github[.]com|github[.]com)/[^']+': HTTP error ([0-9]{3})([^0-9]|$)"
  local retry='; retrying (from offset [0-9]+ )?in ([0-9]{1,10}) ms( [(]attempt [0-9]+/[0-9]+[)])?$'

  directory="$(mktemp -d)" || return 1
  trap 'rm -rf -- "$directory"' EXIT
  mkfifo -m 0600 "$directory/stderr" || return 1
  # Increase the base delay for Nix's native 429/503 backoff while leaving its
  # jitter and Retry-After handling in charge of the actual transfer schedule.
  nix --log-format raw --option filetransfer-retry-attempts 3 \
    --option filetransfer-retry-delay-rate-limited 30000 \
    "$@" 2>"$directory/stderr" &
  pid=$!
  trap 'kill -TERM "$pid" 2>/dev/null || true; exit 143' TERM
  trap 'kill -INT "$pid" 2>/dev/null || true; exit 130' INT
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" =~ $http_error ]]; then
      github_throttle=false github_forbidden=false
      case "${BASH_REMATCH[3]}" in
        429)
          github_throttle=true
          if [[ "${BASH_REMATCH[1]}" == error ]]; then throttle=true; fi
          ;;
        403) github_forbidden=true ;;
      esac
      printf 'Nix GitHub transfer: HTTP %s\n' "${BASH_REMATCH[3]}" >&2
    elif [[ "$line" == *'response body:'* ]]; then
      # A Nix transfer diagnostic can append a multiline server body.
      body=true
    elif [[ "$github_forbidden" == true && "$body" == true && "${line,,}" =~ $rate_limit_message ]]; then
      throttle=true
    elif [[ "$body" == false ]]; then
      printf '%s\n' "$line" >&2
    fi
    if [[ "$github_throttle" == true && "$line" =~ $retry ]]; then
      retry_ms=$((10#${BASH_REMATCH[2]}))
      waited_ms=$((waited_ms + retry_ms))
      if (( waited_ms > wait_budget * 1000 )); then
        error "Nix GitHub transfer wants to retry in ${retry_ms}ms, exceeding the ${wait_budget}s rate-limit budget."
        exceeded=true
        kill -TERM "$pid" 2>/dev/null || true
        break
      fi
      printf 'Nix GitHub transfer retry in %sms.\n' "$retry_ms" >&2
      github_throttle=false
      body=false
    fi
  done < "$directory/stderr"
  wait "$pid" || status=$?
  if [[ "$exceeded" == true || ( "$status" != 0 && "$throttle" == true ) ]]; then
    error 'Nix GitHub transfer failed due to rate limiting.'
    return "$rate_limited"
  fi
  # Reserve this status for confirmed throttling.
  if (( status == rate_limited )); then status=1; fi
  return "$status"
)

case "${1:-}" in
  verify) verify ;;
  run) shift; run_nix "$@" ;;
  *) error 'Expected verify or run.'; exit 1 ;;
esac
