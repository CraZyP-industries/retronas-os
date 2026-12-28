#!/bin/bash
# Boot a built RetroNAS Appliance OS image in QEMU with serial console capture
# and verify:
#   - systemd reaches multi-user.target
#   - /opt/retronas is present (pre-staged crazyp83/retronas)
#   - retronas-firstboot --help works
#   - retronas-storage-setup --check works
#   - the appletalk kernel module is available (CONFIG_ATALK=m)
#   - idle RAM is reported (target ~150-250 MB)
#
# A cloud-init NoCloud seed runs the checks inside the guest and prints
# RETRONAS_SMOKE_* markers to the serial console, then powers off.
#
#   scripts/qemu-smoke-test.sh dist/retronas-os-amd64.qcow2 [--timeout SEC] [--firmware bios|uefi]
set -euo pipefail

IMAGE=""
TIMEOUT=600
FIRMWARE="bios"
RAM_MB=1024
RAM_LIMIT_MB="${RETRONAS_SMOKE_RAM_LIMIT_MB:-350}"
LOG=""

usage() {
    cat <<'USAGE'
Usage: scripts/qemu-smoke-test.sh IMAGE.qcow2 [options]

  --timeout SEC        Seconds to wait for the guest to finish (default: 600)
  --firmware bios|uefi Firmware to boot with (default: bios)
  --ram MB             Guest RAM (default: 1024)
  --log FILE           Serial log path (default: IMAGE.serial.log)
  -h, --help           Show this help
USAGE
}

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

while [ $# -gt 0 ]; do
    case "$1" in
        --timeout) TIMEOUT="${2:-}"; shift ;;
        --firmware) FIRMWARE="${2:-}"; shift ;;
        --ram) RAM_MB="${2:-}"; shift ;;
        --log) LOG="${2:-}"; shift ;;
        -h|--help) usage; exit 0 ;;
        -*) usage >&2; die "unknown option: $1" ;;
        *) IMAGE="$1" ;;
    esac
    shift
done

[ -n "${IMAGE}" ] || { usage >&2; die "image path required"; }
[ -f "${IMAGE}" ] || die "image not found: ${IMAGE}"
[ -n "${LOG}" ] || LOG="${IMAGE}.serial.log"

QEMU="qemu-system-x86_64"
command -v "${QEMU}" >/dev/null 2>&1 || die "${QEMU} not found"

WORK="$(mktemp -d)"
QEMU_PID=""
# shellcheck disable=SC2329  # invoked by the EXIT trap
cleanup() {
    if [ -n "${QEMU_PID}" ] && kill -0 "${QEMU_PID}" 2>/dev/null; then
        kill "${QEMU_PID}" 2>/dev/null || true
        wait "${QEMU_PID}" 2>/dev/null || true
    fi
    rm -rf "${WORK}"
}
trap cleanup EXIT

cat > "${WORK}/meta-data" <<'META'
instance-id: retronas-smoke
local-hostname: retronas
META

cat > "${WORK}/user-data" <<'USERDATA'
#!/bin/bash
exec > /dev/ttyS0 2>&1
echo RETRONAS_SMOKE_START
for i in $(seq 1 60); do
    state="$(systemctl is-system-running 2>/dev/null || true)"
    case "${state}" in running|degraded) break ;; esac
    sleep 2
done
echo "RETRONAS_SMOKE_STATE=${state}"
if systemctl is-active --quiet multi-user.target; then
    echo RETRONAS_SMOKE_MULTIUSER_OK
else
    echo RETRONAS_SMOKE_MULTIUSER_FAIL
fi
if [ -x /opt/retronas/retronas.sh ] && [ -d /opt/retronas/ansible ]; then
    echo "RETRONAS_SMOKE_OPT_RETRONAS_OK $(git -C /opt/retronas rev-parse --abbrev-ref HEAD 2>/dev/null)"
else
    echo RETRONAS_SMOKE_OPT_RETRONAS_FAIL
fi
if retronas-firstboot --help >/dev/null 2>&1; then
    echo RETRONAS_SMOKE_FIRSTBOOT_HELP_OK
else
    echo RETRONAS_SMOKE_FIRSTBOOT_HELP_FAIL
fi
if retronas-storage-setup --check; then
    echo RETRONAS_SMOKE_STORAGE_CHECK_OK
else
    echo RETRONAS_SMOKE_STORAGE_CHECK_FAIL
fi
if modprobe appletalk 2>/dev/null || grep -q appletalk /lib/modules/"$(uname -r)"/modules.builtin 2>/dev/null; then
    echo RETRONAS_SMOKE_ATALK_OK
else
    echo RETRONAS_SMOKE_ATALK_FAIL
fi
if systemctl is-enabled ModemManager.service 2>/dev/null | grep -q masked; then
    echo RETRONAS_SMOKE_MODEMMANAGER_MASKED
fi
if retronas-firstboot --non-interactive --dry-run --profile console-essentials --storage none; then
    echo RETRONAS_SMOKE_FIRSTBOOT_DRYRUN_OK
fi
sleep 5
used="$(free -m | awk '/^Mem:/ { print $3 }')"
avail="$(free -m | awk '/^Mem:/ { print $7 }')"
echo "RETRONAS_SMOKE_MEM_USED_MB=${used} AVAILABLE_MB=${avail}"
systemd-analyze 2>/dev/null | head -n1 | sed 's/^/RETRONAS_SMOKE_BOOT /'
echo RETRONAS_SMOKE_DONE
poweroff
USERDATA

SEED="${WORK}/seed.iso"
if command -v cloud-localds >/dev/null 2>&1; then
    cloud-localds "${SEED}" "${WORK}/user-data" "${WORK}/meta-data"
elif command -v xorriso >/dev/null 2>&1; then
    xorriso -as mkisofs -quiet -V cidata -J -r -o "${SEED}" "${WORK}/user-data" "${WORK}/meta-data"
else
    die "need cloud-localds or xorriso to build the cloud-init seed"
fi

# Work on a snapshot so the released image is never modified.
DISK="${WORK}/disk.qcow2"
if command -v qemu-img >/dev/null 2>&1; then
    fmt="$(qemu-img info --output=json "${IMAGE}" | jq -r .format)"
    qemu-img create -q -f qcow2 -F "${fmt}" -b "$(readlink -f "${IMAGE}")" "${DISK}"
else
    cp "${IMAGE}" "${DISK}"
fi

ACCEL=()
if [ -w /dev/kvm ]; then ACCEL=(-accel kvm -cpu host); else ACCEL=(-accel tcg -cpu max); fi
FW=()
if [ "${FIRMWARE}" = "uefi" ]; then
    for f in /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_CODE.fd /usr/share/ovmf/OVMF.fd; do
        if [ -f "${f}" ]; then
            cp "${f}" "${WORK}/code.fd"
            FW=(-drive "if=pflash,format=raw,readonly=on,file=${WORK}/code.fd")
            break
        fi
    done
    [ "${#FW[@]}" -gt 0 ] || die "UEFI firmware not found (install ovmf)"
fi

: > "${LOG}"
"${QEMU}" \
    -machine q35 "${ACCEL[@]}" "${FW[@]}" \
    -m "${RAM_MB}" -smp 2 \
    -drive "file=${DISK},if=virtio,format=qcow2" \
    -drive "file=${SEED},if=virtio,format=raw,readonly=on" \
    -netdev user,id=n0 -device virtio-net-pci,netdev=n0 \
    -display none -serial "file:${LOG}" -no-reboot \
    >/dev/null 2>"${WORK}/qemu.err" &
QEMU_PID=$!

start="$(date +%s)"
while kill -0 "${QEMU_PID}" 2>/dev/null; do
    if grep -q RETRONAS_SMOKE_DONE "${LOG}"; then
        sleep 5
        break
    fi
    if [ $(( $(date +%s) - start )) -ge "${TIMEOUT}" ]; then
        echo "Timed out after ${TIMEOUT}s" >&2
        break
    fi
    sleep 3
done

fail=0
check() {
    if grep -q "$1" "${LOG}"; then
        echo "PASS: $2"
    else
        echo "FAIL: $2"
        fail=1
    fi
}
check RETRONAS_SMOKE_MULTIUSER_OK "systemd reached multi-user.target"
check RETRONAS_SMOKE_OPT_RETRONAS_OK "/opt/retronas present"
check RETRONAS_SMOKE_FIRSTBOOT_HELP_OK "retronas-firstboot --help"
check RETRONAS_SMOKE_STORAGE_CHECK_OK "retronas-storage-setup --check"
check RETRONAS_SMOKE_ATALK_OK "appletalk kernel module available"

used="$(grep -o 'RETRONAS_SMOKE_MEM_USED_MB=[0-9]*' "${LOG}" | tail -n1 | cut -d= -f2 || true)"
if [ -n "${used}" ]; then
    if [ "${used}" -le "${RAM_LIMIT_MB}" ]; then
        echo "PASS: idle RAM ${used} MB (limit ${RAM_LIMIT_MB} MB, target 150-250 MB)"
    else
        echo "FAIL: idle RAM ${used} MB exceeds ${RAM_LIMIT_MB} MB"
        fail=1
    fi
else
    echo "FAIL: idle RAM not reported"
    fail=1
fi
grep 'RETRONAS_SMOKE_BOOT' "${LOG}" || true
echo "Serial log: ${LOG}"
exit "${fail}"
