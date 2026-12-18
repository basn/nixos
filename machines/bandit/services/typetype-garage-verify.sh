#!/usr/bin/env bash
set -euo pipefail

fail() {
  printf 'TypeType Garage: %s\n' "$1" >&2
  exit 1
}

garage() {
  timeout --kill-after=1s 2s podman exec typetype-garage /garage -c /etc/garage.toml "$@" 2>/dev/null
}

export LC_ALL=C
secret_file=$1
access_key=
key_line='^DOWNLOADER_S3_ACCESS_KEY=(GK[0-9a-f]{24})$'
while IFS= read -r line || [[ -n $line ]]; do
  [[ $line == DOWNLOADER_S3_ACCESS_KEY=* ]] || continue
  [[ -z $access_key && $line =~ $key_line ]] ||
    fail 'invalid or duplicate downloader access key'
  access_key=${BASH_REMATCH[1]}
done < "$secret_file"
[[ -n $access_key ]] || fail 'missing downloader access key'

# Unlike `node id`, `layout show` needs the Garage RPC listener.
for ((attempt = 1; ; attempt++)); do
  if layout=$(garage layout show); then
    break
  fi
  ((attempt < 20)) || fail 'layout RPC did not become ready after 20 attempts'
  sleep 1
done

layout_version=
layout_line='^Current cluster layout version:[[:blank:]]+([1-9][0-9]*)[[:blank:]]*$'
while IFS= read -r line; do
  [[ $line != 'No nodes currently have a role in the cluster.' ]] ||
    fail 'the active layout has no storage nodes'
  [[ $line == "Current cluster layout version:"* ]] || continue
  [[ -z $layout_version && $line =~ $layout_line ]] ||
    fail 'expected one applied cluster layout version'
  layout_version=${BASH_REMATCH[1]}
done <<< "$layout"
[[ -n $layout_version ]] || fail 'could not verify an applied cluster layout'

bucket=$(garage bucket info typetype-downloads) ||
  fail 'could not read the existing typetype-downloads bucket'

grant_header='^[[:blank:]]*Permissions[[:blank:]]+Access key[[:blank:]]+Local aliases[[:blank:]]*$'
in_grants=false
grant_found=false
while IFS= read -r line; do
  if [[ $line =~ $grant_header ]]; then
    in_grants=true
  elif $in_grants; then
    read -r permissions key_id _ <<< "$line"
    [[ $key_id == "$access_key" ]] || continue
    [[ $permissions == RWO && $grant_found == false ]] ||
      fail 'expected one read, write, and owner grant for the downloader'
    grant_found=true
  fi
done <<< "$bucket"
$grant_found || fail 'could not verify the downloader bucket grant'
