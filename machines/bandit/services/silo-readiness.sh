set -euo pipefail

base_url=$1
gate=$2

request() {
  curl -q --silent --noproxy '*' --proto '=http' \
    --connect-timeout 1 --max-time 4 --max-filesize 65536 "$@"
}

get_json() {
  local response metadata
  response=$(request --header 'Accept: application/json' \
    --write-out '\n%{http_code} %{content_type}' "$base_url$1") || return 1
  metadata=${response##*$'\n'}
  [[ "${metadata%%;*}" == '200 application/json' ]] || return 1
  printf '%s\n' "${response%$'\n'*}"
}

check_readiness() {
  local setup providers installation asset
  setup=$(get_json /api/v2/system/setup) || return 1
  jq -es 'length == 1 and (.[0] | type == "object" and
    .needs_setup == false and .wizard_completed == true)' \
    >/dev/null 2>&1 <<<"$setup" || return 1

  providers=$(get_json /api/v2/auth/providers) || return 1
  # Match the configured binding and its advertised native route. Installation
  # IDs are allocated by the database and can change on a fresh install.
  installation=$(jq -res '
    if length != 1 then empty else .[0].items end
    | select(type == "array")
    | map(select(type == "object" and .mode == "oauth" and .display_name == "Authentik")
      | select(.installation_id | type == "string" and test("^[1-9][0-9]*$"))
      | select(.installation_id as $id | .id == "plugin:\($id):oidc"
        and .native_start_path == "/api/v2/auth/oauth/\($id)/native/start"))
    | select(length == 1) | .[0].installation_id
  ' 2>/dev/null <<<"$providers") || return 1

  # Provider discovery reads the registry. This exact asset is embedded in the
  # pinned OIDC plugin and is served by its HTTP-routes RPC, not by Silo itself.
  asset=$(request --output /dev/null --write-out '%{http_code} %{content_type}' \
    "$base_url/api/v2/plugin-content/plugins/$installation/assets/sso.png") || return 1
  [[ "${asset%%;*}" == '200 image/png' ]]
}

rm -f -- "$gate"
state=unknown
while true; do
  if check_readiness; then
    if [[ ! -f "$gate" ]]; then
      install -m 0644 /dev/null "$gate"
    fi
    if [[ "$state" != ready ]]; then
      echo "Silo setup and Authentik plugin are ready"
      state=ready
    fi
  else
    rm -f -- "$gate"
    if [[ "$state" != waiting ]]; then
      echo "Silo is not ready for public ingress; retrying"
      state=waiting
    fi
  fi
  sleep 5
done
