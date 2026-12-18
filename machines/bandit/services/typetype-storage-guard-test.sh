#!/usr/bin/env bash
set -euo pipefail

guard=${1:?pass the path to typetype-storage-guard.sh}
root=$(mktemp -d)
trap 'rm -rf -- "$root"' EXIT
export root

findmnt() {
  [ "$*" = "-rn --mountpoint $root --output SOURCE,FSTYPE" ] || exit 99
  printf '%s' "$mount_result"
  return "$mount_status"
}
export -f findmnt
check() {
  export mount_result=$1 mount_status=$2
  actual=0
  bash "$guard" mount "$root" || actual=$?
  [ "$actual" -eq "$3" ] || { echo "Unexpected guard result: $actual" >&2; exit 1; }
}
check '' 1 1
check 'data/other zfs' 0 1
check 'data/typetype ext4' 0 1
check 'data/typetype zfs' 1 1
check $'data/typetype zfs\ndata/other zfs' 0 1
check 'data/typetype zfs' 0 0

check_data() {
  local component=$1 expected=$2 actual=0
  bash "$guard" "$component" "$root" || actual=$?
  if [ "$actual" -ne "$expected" ]; then
    printf 'Unexpected %s guard result: %s\n' "$component" "$actual" >&2
    exit 1
  fi
}

mkdir -p "$root/postgres/global" "$root/garage-meta"
check_data postgres 1
printf '17\n' > "$root/postgres/PG_VERSION"
check_data postgres 1
printf 'mock control\n' > "$root/postgres/global/pg_control"
printf '18\n' > "$root/postgres/PG_VERSION"
check_data postgres 1
printf '17\n' > "$root/postgres/PG_VERSION"
check_data postgres 0

check_data garage 1
for file in db.sqlite node_key node_key.pub cluster_layout; do
  printf 'mock metadata\n' > "$root/garage-meta/$file"
done
check_data garage 1
mkdir "$root/garage-data"
check_data garage 1
ln -s garage-meta/db.sqlite "$root/.garage-resync-v2-approved"
check_data garage 1
rm "$root/.garage-resync-v2-approved"
touch "$root/.garage-resync-v2-approved"
check_data garage 0

mount_result='data/other zfs'
check_data postgres 1
check_data garage 1
printf 'TypeType storage guard tests passed\n'
