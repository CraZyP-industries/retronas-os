#!/bin/bash
# Build RetroNAS Appliance OS disk images with mkosi and convert the raw GPT
# disk image into every hypervisor format, plus SHA256SUMS.
#
#   sudo scripts/build-images.sh [--arch amd64|arm64|all] [--skip-build] [--out DIR]
#
# Outputs (in dist/ by default):
#   retronas-os-<arch>.qcow2    Proxmox, Unraid, KVM, TrueNAS Incus
#   retronas-os-<arch>.raw.xz   TrueNAS zvols, bare-metal SSD/SD
#   retronas-os-amd64.ova       Synology VMM, VMware ESXi, VirtualBox
#   retronas-os-amd64.vhdx      Hyper-V
#   SHA256SUMS
set -euo pipefail

HERE="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
TOP="$(dirname "${HERE}")"
ARCH="amd64"
OUT="${TOP}/dist"
SKIP_BUILD=0
VERSION="${RETRONAS_OS_VERSION:-}"

usage() {
    cat <<'USAGE'
Usage: sudo scripts/build-images.sh [options]

  --arch amd64|arm64|all   Architecture(s) to build (default: amd64)
  --out DIR                Output directory (default: dist/)
  --skip-build             Reuse existing mkosi.output/retronas-os-<arch>.raw
  --version VERSION        Image version passed to mkosi
  -h, --help               Show this help
USAGE
}

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

while [ $# -gt 0 ]; do
    case "$1" in
        --arch) ARCH="${2:-}"; shift ;;
        --out) OUT="${2:-}"; shift ;;
        --skip-build) SKIP_BUILD=1 ;;
        --version) VERSION="${2:-}"; shift ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; die "unknown option: $1" ;;
    esac
    shift
done

case "${ARCH}" in amd64|arm64|all) ;; *) die "--arch must be amd64, arm64 or all" ;; esac

need() { command -v "$1" >/dev/null 2>&1 || die "$1 not found"; }
need qemu-img
need xz
need sha256sum

# GitHub-hosted runners are ephemeral. sudo drops GITHUB_ACTIONS, so inspect
# parent processes as well to avoid changing local build behavior.
is_github_hosted() {
    [ "$(id -u)" -eq 0 ] || return 1
    local p="$$" env
    while [[ "${p}" =~ ^[0-9]+$ ]] && [ "${p}" -gt 1 ]; do
        env="$(tr '\0' '\n' < "/proc/${p}/environ" 2>/dev/null || true)"
        if grep -qx 'GITHUB_ACTIONS=true' <<< "${env}" && grep -qx 'RUNNER_ENVIRONMENT=github-hosted' <<< "${env}"; then
            return 0
        fi
        p="$(awk '/^PPid:/ {print $2}' "/proc/${p}/status" 2>/dev/null || true)"
    done
    return 1
}

build_one() {
    local arch="$1" raw base
    base="retronas-os-${arch}"
    raw="${TOP}/mkosi.output/${base}.raw"

    if [ "${SKIP_BUILD}" -eq 0 ]; then
        need mkosi
        echo "==> mkosi build (${arch})"
        local args=(--profile "${arch}" --force)
        [ -n "${VERSION}" ] && args+=(--image-version "${VERSION}")
        (cd "${TOP}" && mkosi "${args[@]}" build)
    fi
    [ -f "${raw}" ] || die "raw image not found: ${raw}"

    mkdir -p "${OUT}"
    # The workflow runs smoke tests without sudo and writes their logs to dist.
    if [ "$(id -u)" -eq 0 ] && [ -n "${SUDO_UID:-}" ] && [ -n "${SUDO_GID:-}" ] && [ "${OUT}" = "${TOP}/dist" ]; then
        chown "${SUDO_UID}:${SUDO_GID}" "${OUT}"
    fi
    echo "==> ${base}.qcow2"
    qemu-img convert -f raw -O qcow2 -c -o compression_type=zlib "${raw}" "${OUT}/${base}.qcow2"

    echo "==> ${base}.raw.xz"
    xz -T0 -6 -c "${raw}" > "${OUT}/${base}.raw.xz"

    if [ "${arch}" = "amd64" ]; then
        echo "==> ${base}.ova"
        "${HERE}/make-ova.sh" --input "${raw}" --name "${base}" --output "${OUT}/${base}.ova"

        echo "==> ${base}.vhdx"
        qemu-img convert -f raw -O vhdx -o subformat=dynamic "${raw}" "${OUT}/${base}.vhdx"
    fi

    if [ "${SKIP_BUILD}" -eq 0 ] && is_github_hosted; then
        echo "==> removing intermediate ${arch} files to free runner disk space"
        rm -f "${raw}" "${TOP}/mkosi.output/${base}" "${TOP}/mkosi.output/${base}.initrd" "${TOP}/mkosi.output/${base}.vmlinuz"
        if [ "${arch}" = "amd64" ]; then
            rm -rf /var/cache/mkosi/debian~trixie~x86-64
        else
            rm -rf /var/cache/mkosi/debian~trixie~arm64
        fi
        df -h "${TOP}"
    fi
}

if [ "${ARCH}" = "all" ]; then
    build_one amd64
    build_one arm64
else
    build_one "${ARCH}"
fi

(
    cd "${OUT}"
    # shellcheck disable=SC2035
    find . -maxdepth 1 -type f \( -name '*.qcow2' -o -name '*.raw.xz' -o -name '*.ova' -o -name '*.vhdx' -o -name '*.iso' \) -printf '%P\n' \
        | sort | xargs -r sha256sum > SHA256SUMS
    cat SHA256SUMS
)
echo "==> images in ${OUT}"
