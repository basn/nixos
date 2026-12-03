# Run with bash from any directory. No root, mounts, or device writes.
set -euo pipefail
source "$(dirname "$0")/boot-install.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
type=c12a7328-f81f-11d2-ba4b-00a0c93ec93b
a="/boot1 259:1 vfat rw,fmask=0077,dmask=0077 /"
b="/boot2 259:2 vfat rw,fmask=0077,dmask=0077 /"
c="/boot3 259:3 vfat rw,fmask=0077,dmask=0077 /"
root="/ 0:23 zfs rw /"

findmnt() {
  [[ $* == '--kernel --raw --noheadings --output TARGET,MAJ:MIN,FSTYPE,OPTIONS,FSROOT' ]]
  printf '%s\n' "$table"
}
lsblk() {
  case "${*: -1}" in
    */a) printf '259:1 a %s FAT-A\n' "$esp_type" ;;
    */b) printf '%s b %s FAT-B\n' "${mirror_device:-259:2}" "$type" ;;
    */c) printf '259:3 c %s %s\n' "$type" "${third_uuid:-FAT-C}" ;;
    *) return 1 ;;
  esac
}
fake_upstream() {
  printf 'upstream %s\n' "$*" >> "$tmp/trace"
}

# Verify the actual rsync filters against ordinary private directories.
mkdir -p "$tmp"/{src,dst}/{EFI/{BOOT,systemd,nixos/.extra-files},loader/entries,grub,kernels}
hash=$(printf '%s\n' 'new entry' | sha256sum)
entry="nixos-${hash%% *}.conf"
printf 'new entry\n' > "$tmp/src/loader/entries/$entry"
printf 'default %s\n' "$entry" > "$tmp/src/loader/loader.conf"
printf -v stale 'nixos-%064d.conf' 1
for f in EFI/BOOT/BOOTX64.EFI EFI/systemd/systemd-bootx64.efi EFI/nixos/kernel; do
  printf 'new %s\n' "$f" > "$tmp/src/$f"
done
for f in EFI/nixos/.extra-files/ignored loader/random-seed; do
  printf 'primary-only\n' > "$tmp/src/$f"
  printf 'secondary-only\n' > "$tmp/dst/$f"
done
for f in EFI/nixos/obsolete "loader/entries/$stale"; do
  touch "$tmp/dst/$f"
done
for f in grub/grub.cfg kernels/old loader/entries/nixos-unrelated.conf; do
  printf 'untouched\n' > "$tmp/dst/$f"
done
vault_mirror "$tmp/src" "$tmp/dst"
for f in EFI/BOOT/BOOTX64.EFI EFI/systemd/systemd-bootx64.efi EFI/nixos/kernel \
  loader/loader.conf "loader/entries/$entry"; do
  cmp "$tmp/src/$f" "$tmp/dst/$f"
done
for f in EFI/nixos/.extra-files/ignored loader/random-seed; do
  [[ $(cat "$tmp/dst/$f") = secondary-only ]]
done
for f in grub/grub.cfg kernels/old loader/entries/nixos-unrelated.conf; do
  [[ $(cat "$tmp/dst/$f") = untouched ]]
done
for f in EFI/nixos/obsolete "loader/entries/$stale"; do
  [[ ! -e "$tmp/dst/$f" ]]
done
printf 'default nixos-*\n' > "$tmp/src/loader/loader.conf"
if vault_mirror "$tmp/src" "$tmp/dst" 2>"$tmp/error"; then
  printf '%s\n' 'Unexpected mirror success with ambiguous default' >&2
  exit 1
fi
[[ $(cat "$tmp/dst/loader/loader.conf") = "default $entry" ]]

vault_mirror() {
  printf 'mirror %s\n' "$*" >> "$tmp/trace"
}
run() {
  vault_install fake_upstream /boot1 a FAT-A /boot2 b FAT-B "$@" -- generation
}
reject() {
  : > "$tmp/trace"
  if run "$@" 2>"$tmp/error"; then
    printf 'unexpected success: %s\n' "$table" >&2
    exit 1
  fi
  [[ -s "$tmp/error" && ! -s "$tmp/trace" ]]
}

for bad in "$root" "${a/259:1/259:8}" "${a/vfat/ext4}" "${a/rw,/ro,}" \
  "${a/rw,/rw,uid=1000,}" \
  "${a/fmask=0077/fmask=0022}" "${a/% \// \/wrong}" "$a"$'\n'"$a" \
  "$a"$'\n'"${a/\/boot1/\/boot1\/EFI}"; do
  table="$bad"$'\n'"$b" reject
done
table="$a" reject
table="$a"$'\n'"$b" mirror_device=259:1 reject
table="$a"$'\n'"$b" type=wrong reject
table="$a"$'\n'"$b"$'\n'"$c" third_uuid=wrong reject /boot3 c FAT-C

: > "$tmp/trace"
table="$a"$'\n'"$b" run
[[ $(cat "$tmp/trace") = $'upstream generation\nmirror /boot1 /boot2' ]]
: > "$tmp/trace"
table="$a"$'\n'"$b"$'\n'"$c" run /boot3 c FAT-C
[[ $(cat "$tmp/trace") = $'upstream generation\nmirror /boot1 /boot2\nmirror /boot1 /boot3' ]]
printf '%s\n' 'Vault boot mount guards and scoped mirror copies passed'
