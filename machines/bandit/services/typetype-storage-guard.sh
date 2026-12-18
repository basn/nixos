set -eu

fail() {
  printf 'TypeType storage: %s\n' "$1" >&2
  exit 1
}

component=${1:-mount}
root=${2:-/data/typetype}
if ! mount=$(findmnt -rn --mountpoint "$root" --output SOURCE,FSTYPE) || [ "$mount" != "data/typetype zfs" ]; then
  fail 'requires data/typetype mounted as ZFS at the storage root'
fi

case "$component" in
  mount) ;;
  postgres)
    if [ ! -f "$root/postgres/global/pg_control" ] ||
      [ ! -s "$root/postgres/global/pg_control" ] ||
      [ ! -f "$root/postgres/PG_VERSION" ] ||
      ! IFS= read -r major < "$root/postgres/PG_VERSION" ||
      [ "$major" != 17 ]; then
      fail 'requires an existing PostgreSQL 17 cluster; restore it before starting'
    fi
    ;;
  garage)
    for file in db.sqlite node_key node_key.pub cluster_layout; do
      [ -f "$root/garage-meta/$file" ] && [ -s "$root/garage-meta/$file" ] ||
        fail "missing or empty Garage metadata file: $file"
    done
    [ -d "$root/garage-data" ] ||
      fail 'missing Garage object directory; restore it with the metadata'
    approval="$root/.garage-resync-v2-approved"
    [ -f "$approval" ] && [ ! -L "$approval" ] ||
      fail 'Garage resync migration requires a verified cold backup and approval; see docs/typetype.md'
    ;;
  *) fail 'unknown storage component' ;;
esac
