#!/bin/bash
# Build the bootable bare-metal installer ISO (UEFI + BIOS hybrid):
#   retronas-os-installer-amd64.iso
#
# 1. Builds the live installer root tree with the mkosi "installer" profile
#    (Format=directory).
# 2. Packs it into live/filesystem.squashfs with the kernel and initrd.
# 3. Adds GRUB for BIOS (El Torito) and GRUB EFI (embedded EFI boot image),
#    and optionally copies offline images (retronas-os-amd64.raw.xz +
#    SHA256SUMS) onto the ISO for installs without internet.
#
#   sudo scripts/build-installer-iso.sh [--skip-build] [--offline-dir dist] [--out dist]
set -euo pipefail

HERE="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
TOP="$(dirname "${HERE}")"
OUT="${TOP}/dist"
SKIP_BUILD=0
OFFLINE_DIR=""
ISO_NAME="retronas-os-installer-amd64.iso"
ROOT_TREE="${TOP}/mkosi.output/retronas-os-installer-root"

usage() {
    cat <<'USAGE'
Usage: sudo scripts/build-installer-iso.sh [options]

  --skip-build         Reuse mkosi.output/retronas-os-installer-root
  --offline-dir DIR    Copy retronas-os-amd64.raw.xz and SHA256SUMS from DIR onto the ISO
  --out DIR            Output directory (default: dist/)
  -h, --help           Show this help
USAGE
}

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

while [ $# -gt 0 ]; do
    case "$1" in
        --skip-build) SKIP_BUILD=1 ;;
        --offline-dir) OFFLINE_DIR="${2:-}"; shift ;;
        --out) OUT="${2:-}"; shift ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; die "unknown option: $1" ;;
    esac
    shift
done

need() { command -v "$1" >/dev/null 2>&1 || die "$1 not found (install $2)"; }
need mksquashfs squashfs-tools
need xorriso xorriso
need grub-mkstandalone grub-common
need mformat mtools

if [ "${SKIP_BUILD}" -eq 0 ]; then
    need mkosi mkosi
    echo "==> mkosi build (installer profile)"
    (cd "${TOP}" && mkosi --profile installer --force build)
fi
[ -d "${ROOT_TREE}" ] || die "installer root tree not found: ${ROOT_TREE}"

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
ISO="${WORK}/iso"
mkdir -p "${ISO}/live" "${ISO}/boot/grub"

echo "==> squashfs"
mksquashfs "${ROOT_TREE}" "${ISO}/live/filesystem.squashfs" -comp xz -noappend -quiet

kernel="$(find "${ROOT_TREE}/boot" -maxdepth 1 -name 'vmlinuz-*' | sort -V | tail -n1)"
initrd="$(find "${ROOT_TREE}/boot" -maxdepth 1 -name 'initrd.img-*' | sort -V | tail -n1)"
[ -n "${kernel}" ] || kernel="$(find "${ROOT_TREE}/usr/lib/modules" -maxdepth 2 -name vmlinuz | sort -V | tail -n1)"
[ -n "${kernel}" ] || die "kernel not found in installer tree"
[ -n "${initrd}" ] || die "initrd not found in installer tree"
cp "${kernel}" "${ISO}/live/vmlinuz"
cp "${initrd}" "${ISO}/live/initrd.img"

if [ -n "${OFFLINE_DIR}" ]; then
    [ -f "${OFFLINE_DIR}/retronas-os-amd64.raw.xz" ] || die "offline image missing in ${OFFLINE_DIR}"
    mkdir -p "${ISO}/images"
    cp "${OFFLINE_DIR}/retronas-os-amd64.raw.xz" "${ISO}/images/"
    [ -f "${OFFLINE_DIR}/SHA256SUMS" ] && cp "${OFFLINE_DIR}/SHA256SUMS" "${ISO}/images/"
fi

cat > "${ISO}/boot/grub/grub.cfg" <<'GRUB'
set default=0
set timeout=5
insmod all_video
# UEFI GRUB starts from the EFI boot image, whose root is not the ISO9660
# filesystem. Find the live kernel so /live/vmlinuz resolves on UEFI and BIOS.
insmod iso9660
search --no-floppy --set=root --file /live/vmlinuz

menuentry "Install RetroNAS Appliance OS (bare-metal installer)" {
    linux /live/vmlinuz boot=live components quiet console=tty0
    initrd /live/initrd.img
}
menuentry "Install RetroNAS Appliance OS (serial console)" {
    linux /live/vmlinuz boot=live components console=tty0 console=ttyS0,115200n8
    initrd /live/initrd.img
}
menuentry "Boot from first hard disk" {
    insmod chain
    set root=(hd1)
    chainloader +1
}
GRUB

echo "==> GRUB EFI image"
mkdir -p "${WORK}/efi/EFI/BOOT"
grub-mkstandalone --format=x86_64-efi --output="${WORK}/efi/EFI/BOOT/BOOTX64.EFI" \
    --locales="" --fonts="" \
    "boot/grub/grub.cfg=${ISO}/boot/grub/grub.cfg"
(
    cd "${WORK}/efi"
    dd if=/dev/zero of="${WORK}/efiboot.img" bs=1M count=8 status=none
    mformat -i "${WORK}/efiboot.img" ::
    mmd -i "${WORK}/efiboot.img" ::/EFI ::/EFI/BOOT
    mcopy -i "${WORK}/efiboot.img" EFI/BOOT/BOOTX64.EFI ::/EFI/BOOT/
)

echo "==> GRUB BIOS El Torito image"
BIOS_DIR="/usr/lib/grub/i386-pc"
[ -d "${BIOS_DIR}" ] || die "GRUB BIOS modules not found (install grub-pc-bin)"
mkdir -p "${ISO}/boot/grub/i386-pc"
cp "${BIOS_DIR}"/*.mod "${BIOS_DIR}"/*.lst "${ISO}/boot/grub/i386-pc/" 2>/dev/null || true
cat > "${WORK}/grub-eltorito.cfg" <<'GRUB'
search --no-floppy --set=root --file /live/vmlinuz
set prefix=($root)/boot/grub
configfile /boot/grub/grub.cfg
GRUB
grub-mkstandalone --format=i386-pc --output="${WORK}/core.img" \
    --install-modules="linux normal iso9660 biosdisk configfile search search_fs_file test all_video echo" \
    --modules="linux normal iso9660 biosdisk configfile search search_fs_file" \
    --locales="" --fonts="" \
    "boot/grub/grub.cfg=${WORK}/grub-eltorito.cfg"
cat "${BIOS_DIR}/cdboot.img" "${WORK}/core.img" > "${ISO}/boot/grub/bios.img"

echo "==> xorriso"
mkdir -p "${OUT}"
xorriso -as mkisofs \
    -iso-level 3 -full-iso9660-filenames -volid "RETRONAS_INSTALL" \
    -eltorito-boot boot/grub/bios.img \
    -no-emul-boot -boot-load-size 4 -boot-info-table --grub2-boot-info \
    -eltorito-alt-boot \
    -e --interval:appended_partition_2:all:: \
    -no-emul-boot \
    -append_partition 2 0xef "${WORK}/efiboot.img" \
    -appended_part_as_gpt \
    -partition_offset 16 \
    -output "${WORK}/${ISO_NAME}" \
    "${ISO}"

mv "${WORK}/${ISO_NAME}" "${OUT}/${ISO_NAME}"
(
    cd "${OUT}"
    find . -maxdepth 1 -type f \( -name '*.qcow2' -o -name '*.raw.xz' -o -name '*.ova' -o -name '*.vhdx' -o -name '*.iso' \) -printf '%P\n' \
        | sort | xargs -r sha256sum > SHA256SUMS
)
echo "Wrote ${OUT}/${ISO_NAME}"
