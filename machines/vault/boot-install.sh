vault_boot_error() {
  printf 'vault boot: %s\n' "$*" >&2
  return 1
}

vault_install() {
  local upstream=$1 table path partuuid fat identity major parttype uuid observed_fat
  local mount device fs opts root extra p primary found
  local esp_type=c12a7328-f81f-11d2-ba4b-00a0c93ec93b
  local -a paths=()
  local -A devices=()
  shift

  # Exact kernel mount-table entries only. Refuse stacked mounts and child
  # mounts too, so no wrong filesystem can receive any part of the update.
  table=$(findmnt --kernel --raw --noheadings --output TARGET,MAJ:MIN,FSTYPE,OPTIONS,FSROOT) ||
    { vault_boot_error "cannot read the mount table"; return 1; }
  while [[ $1 != -- ]]; do
    path=$1 partuuid=$2 fat=$3
    shift 3
    identity=$(lsblk --nodeps --noheadings --raw --output MAJ:MIN,PARTUUID,PARTTYPE,UUID \
      "/dev/disk/by-partuuid/$partuuid") ||
      { vault_boot_error "$path: cannot identify expected partition $partuuid"; return 1; }
    read -r major uuid parttype observed_fat extra <<< "$identity"
    if [[ $identity == *$'\n'* || ! $major =~ ^[0-9]+:[0-9]+$ ||
          $uuid != "$partuuid" || $parttype != "$esp_type" || $observed_fat != "$fat" ||
          -n $extra ||
          -n ${devices[$major]:-} ]]; then
      vault_boot_error "$path: wrong, duplicate or unidentifiable EFI partition"
      return 1
    fi
    devices[$major]=$path

    found=0
    while read -r mount device fs opts root extra; do
      case "$mount" in
        "$path")
          if [[ $device != "$major" || $fs != vfat || $root != / || -n $extra ||
                ,$opts, != *,rw,* || ,$opts, == *,ro,* ||
                ( ,$opts, == *,uid=*,* && ,$opts, != *,uid=0,* ) ||
                ( ,$opts, == *,gid=*,* && ,$opts, != *,gid=0,* ) ||
                ,$opts, != *,fmask=0077,* || ,$opts, != *,dmask=0077,* ]]; then
            vault_boot_error "$path: expected exact read-write, root-only VFAT mount, device $major"
            return 1
          fi
          found=$((found + 1))
          ;;
        "$path/"*)
          vault_boot_error "$path: unexpected mount beneath it: $mount"
          return 1
          ;;
      esac
    done <<< "$table"
    if [[ $found != 1 ]]; then
      vault_boot_error "$path: expected one exact mount, found $found"
      return 1
    fi
    paths+=("$path")
  done
  shift

  primary=${paths[0]}
  "$upstream" "$@" || return
  for p in "${paths[@]:1}"; do
    vault_mirror "$primary" "$p" || return
  done
}

vault_mirror() {
  local src=$1 dst=$2 f zeros pattern key entry rest default= hash
  local -a loader_files=(EFI/systemd/systemd-bootx64.efi EFI/BOOT/BOOTX64.EFI loader/loader.conf)
  for f in "${loader_files[@]}"; do
    [[ -s "$src/$f" ]] ||
      { vault_boot_error "$src/$f missing or empty; not mirroring"; return 1; }
  done
  # 26.11 writes content-hashed entry names. With boot counting disabled the
  # default must name an exact entry; never propagate a missing default.
  while read -r key entry rest; do
    [[ $key == default ]] || continue
    if [[ -n $default || -n $rest || ! $entry =~ ^nixos-[0-9a-f]{64}\.conf$ ]]; then
      vault_boot_error "$src: unexpected default entry; not mirroring"
      return 1
    fi
    default=$entry
  done < "$src/loader/loader.conf"
  if [[ -z $default || ! -s "$src/loader/entries/$default" ]]; then
    vault_boot_error "$src: no complete default entry; not mirroring"
    return 1
  fi
  hash=$(sha256sum "$src/loader/entries/$default") || return
  if [[ ${hash%% *}.conf != "${default#nixos-}" ]]; then
    vault_boot_error "$src: default entry failed its content-hash check; not mirroring"
    return 1
  fi
  printf -v zeros '%064d' 0
  pattern="nixos-${zeros//0/[0-9a-f]}.conf"
  install -d "$dst/EFI/nixos" "$dst/EFI/systemd" "$dst/EFI/BOOT" "$dst/loader/entries" || return
  # Copy payloads before entries, prune them only after the new entries exist,
  # and install the fallback binary last. Never mirror the loader's random seed.
  rsync -r --checksum --exclude=/.extra-files/ "$src/EFI/nixos/" "$dst/EFI/nixos/" || return
  rsync -r --checksum --delete-delay --include="/$pattern" --exclude='*' \
    "$src/loader/entries/" "$dst/loader/entries/" || return
  rsync -r --checksum "$src/loader/loader.conf" "$dst/loader/loader.conf" || return
  rsync -r --checksum --delete-delay --exclude=/.extra-files/ "$src/EFI/nixos/" "$dst/EFI/nixos/" || return
  rsync -r --checksum "$src/${loader_files[0]}" "$dst/${loader_files[0]}" || return
  rsync -r --checksum "$src/${loader_files[1]}" "$dst/${loader_files[1]}" || return
  sync -f "$dst"
}
