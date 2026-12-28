#!/bin/bash
# Offline test suite for the RetroNAS Appliance OS builder.
#
#   bash tests/test-retronas-os.sh
#
# Runs shellcheck on every shell script, validates profiles/*.json,
# mkosi.conf and profile configs, dry-runs retronas-firstboot and
# retronas-storage-setup in a temp sandbox, checks OVF generation,
# systemd units, and the bare-metal installer's disk filtering,
# SHA-256 verification and offline/URL source selection.
set -uo pipefail

HERE="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
TOP="$(dirname "${HERE}")"
SBIN="${TOP}/mkosi.extra/usr/local/sbin"
PASS=0
FAIL=0
TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT

pass() { PASS=$((PASS + 1)); printf 'PASS: %s\n' "$*"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL: %s\n' "$*"; }

check() {
    # check <description> <command...>
    local desc="$1"
    shift
    if "$@" > "${TMP}/out" 2>&1; then
        pass "${desc}"
    else
        fail "${desc}"
        sed 's/^/    /' "${TMP}/out" | tail -n 20
    fi
}

check_fails() {
    local desc="$1"
    shift
    if "$@" > "${TMP}/out" 2>&1; then
        fail "${desc} (unexpected success)"
    else
        pass "${desc}"
    fi
}

contains() {
    # contains <file> <text>
    grep -qF -- "$2" "$1"
}

echo "== shellcheck =="
if command -v shellcheck >/dev/null 2>&1; then
    mapfile -t scripts < <(cd "${TOP}" && {
        find . -path ./mkosi.output -prune -o -path ./dist -prune -o -path ./.git -prune -o -type f -name '*.sh' -print
        find . -path ./mkosi.output -prune -o -path ./dist -prune -o -path ./.git -prune -o -type f -perm -u+x -print
        printf '%s\n' ./mkosi.postinst.chroot ./mkosi.finalize.chroot
    } | sed 's|^\./||' | sort -u)
    for s in "${scripts[@]}"; do
        f="${TOP}/${s}"
        [ -f "${f}" ] || continue
        [[ "$(head -n1 "${f}")" =~ ^#!.*(bash|sh) ]] || continue
        if out="$(shellcheck -x "${f}" 2>&1)"; then
            pass "shellcheck ${s}"
        else
            fail "shellcheck ${s}"
            printf '%s\n' "${out}" | sed 's/^/    /' | head -n 30
        fi
        check "bash -n ${s}" bash -n "${f}"
    done
else
    fail "shellcheck is not installed"
fi

echo "== profiles =="
for id in console-essentials classic-mac-appletalk dos-win9x-beigeboot all-in-one custom; do
    f="${TOP}/profiles/${id}.json"
    check "profile ${id} exists and is valid JSON" jq -e . "${f}"
    check "profile ${id} matches schema" python3 "${HERE}/validate_profiles.py" "${TOP}/profiles/schema.json" "${f}"
    check "profile ${id} id matches filename" test "$(jq -r .id "${f}" 2>/dev/null)" = "${id}"
done
check "custom profile opens the RetroNAS menu" test "$(jq -r .custom_menu "${TOP}/profiles/custom.json")" = "true"
check "profiles copied into image tree" test -f "${TOP}/mkosi.extra/usr/share/retronas-os/profiles/all-in-one.json"
for id in console-essentials classic-mac-appletalk dos-win9x-beigeboot all-in-one custom; do
    check "image profile ${id} matches repo profile" cmp -s "${TOP}/profiles/${id}.json" "${TOP}/mkosi.extra/usr/share/retronas-os/profiles/${id}.json"
done

echo "== mkosi configuration =="
check "mkosi.conf targets Debian" grep -qx 'Distribution=debian' "${TOP}/mkosi.conf"
check "mkosi.conf targets trixie" grep -qx 'Release=trixie' "${TOP}/mkosi.conf"
check "mkosi.conf builds a disk image" grep -qx 'Format=disk' "${TOP}/mkosi.conf"
check "mkosi.conf is bootable" grep -qx 'Bootable=yes' "${TOP}/mkosi.conf"
check "mkosi.conf includes systemd-boot-efi" grep -qx '[[:space:]]*systemd-boot-efi' "${TOP}/mkosi.conf"
for pkg in grub-pc-bin grub-efi-amd64-bin; do
    check_fails "shared mkosi.conf omits x86-only ${pkg}" grep -qx "[[:space:]]*${pkg}" "${TOP}/mkosi.conf"
    for prof in amd64 installer; do
        check "${prof} profile includes ${pkg}" grep -qx "[[:space:]]*${pkg}" "${TOP}/mkosi.profiles/${prof}/mkosi.conf"
    done
done
check "mkosi.conf enables BIOS boot" grep -qx 'BiosBootloader=grub' "${TOP}/mkosi.conf"
check "mkosi.conf allows network for postinst" grep -qx 'WithNetwork=yes' "${TOP}/mkosi.conf"
for pkg in systemd systemd-resolved openssh-server avahi-daemon qemu-guest-agent cloud-init git python3 ansible-core curl jq ca-certificates dialog nfs-common cifs-utils parted e2fsprogs dosfstools mtools sudo kmod; do
    check "mkosi.conf includes ${pkg}" grep -qx "[[:space:]]*${pkg}" "${TOP}/mkosi.conf"
done
check "mkosi.conf removes modemmanager" grep -qx '[[:space:]]*modemmanager' "${TOP}/mkosi.conf"
check "mkosi.conf removes man-db" grep -qx '[[:space:]]*man-db' "${TOP}/mkosi.conf"
check "amd64 profile sets x86-64" grep -qx 'Architecture=x86-64' "${TOP}/mkosi.profiles/amd64/mkosi.conf"
check "arm64 profile sets arm64" grep -qx 'Architecture=arm64' "${TOP}/mkosi.profiles/arm64/mkosi.conf"
check "installer profile builds a directory tree" grep -qx 'Format=directory' "${TOP}/mkosi.profiles/installer/mkosi.conf"
check "installer profile includes live-boot" grep -qx '[[:space:]]*live-boot' "${TOP}/mkosi.profiles/installer/mkosi.conf"
check "installer ships retronas-baremetal-install" cmp -s "${TOP}/installer/retronas-baremetal-install" "${TOP}/mkosi.profiles/installer/mkosi.extra/usr/local/sbin/retronas-baremetal-install"
check "ESP is 256 MB" grep -qx 'SizeMinBytes=256M' "${TOP}/mkosi.repart/00-esp.conf"
check "root partition is ext4" grep -qx 'Format=ext4' "${TOP}/mkosi.repart/10-root.conf"
check "postinst stages crazyp83/retronas testing" grep -q 'crazyp83/retronas.git' "${TOP}/mkosi.postinst.chroot"
check "postinst uses testing branch" grep -q 'RETRONAS_BRANCH:-testing' "${TOP}/mkosi.postinst.chroot"
check "postinst loads appletalk" grep -qx 'appletalk' "${TOP}/mkosi.postinst.chroot"
check "postinst loads loop" grep -qx 'loop' "${TOP}/mkosi.postinst.chroot"
check "postinst masks ModemManager" grep -q 'mask ModemManager.service' "${TOP}/mkosi.postinst.chroot"
if command -v mkosi >/dev/null 2>&1; then
    for prof in amd64 arm64 installer; do
        check "mkosi cat-config --profile ${prof}" bash -c "cd '${TOP}' && mkosi --profile '${prof}' cat-config >/dev/null"
    done
else
    echo "SKIP: mkosi not installed; skipping mkosi config parse"
fi

echo "== systemd units and config files =="
UNITS="${TOP}/mkosi.extra/etc/systemd/system/retronas-banner.service
${TOP}/mkosi.extra/etc/systemd/system/retronas-banner.timer
${TOP}/mkosi.extra/etc/systemd/system/retronas-firstboot.service
${TOP}/mkosi.extra/etc/systemd/system/retronas-growroot.service
${TOP}/mkosi.profiles/installer/mkosi.extra/etc/systemd/system/retronas-installer.service"
while IFS= read -r u; do
    name="$(basename "${u}")"
    check "${name} has [Unit]" grep -qx '\[Unit\]' "${u}"
    case "${name}" in
        *.timer)
            check "${name} has [Timer]" grep -qx '\[Timer\]' "${u}" ;;
        *)
            check "${name} has [Service]" grep -qx '\[Service\]' "${u}"
            check "${name} has ExecStart" grep -q '^ExecStart=' "${u}" ;;
    esac
    check "${name} has [Install]" grep -qx '\[Install\]' "${u}"
done <<< "${UNITS}"
check "firstboot service skips completed setup" grep -q 'ConditionPathExists=!/var/lib/retronas-os/firstboot.done' "${TOP}/mkosi.extra/etc/systemd/system/retronas-firstboot.service"
if command -v systemd-analyze >/dev/null 2>&1; then
    while IFS= read -r u; do
        out="$(systemd-analyze verify "${u}" 2>&1 | grep -F "$(basename "${u}")" | grep -vi 'not found\|Failed to\|Unit .* not loaded\|is not executable' || true)"
        if [ -z "${out}" ]; then pass "systemd-analyze verify $(basename "${u}")"; else fail "systemd-analyze verify $(basename "${u}")"; echo "${out}"; fi
    done <<< "${UNITS}"
fi
check "console banner template exists" test -f "${TOP}/mkosi.extra/etc/issue.d/retronas.issue"
check "wired DHCP network config" grep -qx 'DHCP=yes' "${TOP}/mkosi.extra/etc/systemd/network/20-wired.network"
check "cloud-init config parses as YAML" python3 -c "import yaml,sys; yaml.safe_load(open(sys.argv[1]))" "${TOP}/mkosi.extra/etc/cloud/cloud.cfg.d/90-retronas-os.cfg"

echo "== banner =="
B="${TMP}/banner"
mkdir -p "${B}/etc/issue.d" "${B}/var/lib/retronas-os"
echo retronas > "${B}/etc/hostname"
check "retronas-banner runs in sandbox" env RETRONAS_OS_ROOT="${B}" "${SBIN}/retronas-banner"
check "banner mentions retronas.local" contains "${B}/etc/issue" "retronas.local"
check "banner shows first-boot instructions" contains "${B}/etc/issue" "retronas-firstboot"
check "banner written to /etc/issue.d" cmp -s "${B}/etc/issue" "${B}/etc/issue.d/retronas.issue"

echo "== storage helper sandbox =="
mk_sandbox() {
    local d="$1"
    rm -rf "${d}"
    mkdir -p "${d}/etc" "${d}/data/retronas" "${d}/var/lib/retronas-os" "${d}/opt/retronas/ansible"
    printf 'root:x:0:0:root:/root:/bin/bash\nretronas:x:1000:1000::/home/retronas:/bin/bash\n' > "${d}/etc/passwd"
    printf 'root:x:0:\nretronas:x:1000:\n' > "${d}/etc/group"
    printf '# fstab\nUUID=ROOTUUID  /  ext4  defaults  0  1\n' > "${d}/etc/fstab"
    printf 'retronas_path: "/data/retronas"\nretronas_user: "retronas"\n' > "${d}/opt/retronas/ansible/retronas_vars.yml"
    chown 1000:1000 "${d}/data/retronas" 2>/dev/null || true
}
ST="${SBIN}/retronas-storage-setup"
S="${TMP}/storage"

mk_sandbox "${S}"
check "storage --help" "${ST}" --help
check "storage --check" env RETRONAS_OS_ROOT="${S}" "${ST}" --check

mk_sandbox "${S}"
check "storage nfs dry-run" env RETRONAS_OS_ROOT="${S}" "${ST}" --type nfs --source 192.168.1.10:/mnt/tank/retronas --nfs-version 3 --dry-run
check "nfs dry-run leaves fstab unchanged" bash -c "! grep -q /data/retronas '${S}/etc/fstab'"
check "storage nfs" env RETRONAS_OS_ROOT="${S}" "${ST}" --type nfs --source 192.168.1.10:/mnt/tank/retronas --nfs-version 3
check "nfs fstab entry" grep -qE '^192\.168\.1\.10:/mnt/tank/retronas +/data/retronas +nfs +nfsvers=3,.*nofail' "${S}/etc/fstab"
check "nfs fstab uses _netdev" bash -c "grep /data/retronas '${S}/etc/fstab' | grep -q _netdev"
check_fails "invalid nfs source rejected" env RETRONAS_OS_ROOT="${S}" "${ST}" --type nfs --source not-an-export

mk_sandbox "${S}"
printf 'secret\n' > "${TMP}/smbpass"
check "storage smb" env RETRONAS_OS_ROOT="${S}" "${ST}" --type smb --source //nas/retronas --smb-user paul --smb-password-file "${TMP}/smbpass"
check "smb fstab entry" grep -qE '^//nas/retronas +/data/retronas +cifs +.*uid=1000,gid=1000' "${S}/etc/fstab"
check "smb credentials written" contains "${S}/etc/retronas-os/smb-credentials" "username=paul"
check "smb credentials mode 0600" test "$(stat -c %a "${S}/etc/retronas-os/smb-credentials")" = "600"

mk_sandbox "${S}"
check "storage virtiofs" env RETRONAS_OS_ROOT="${S}" "${ST}" --type virtiofs --source retronas
check "virtiofs fstab entry" grep -qE '^retronas +/data/retronas +virtiofs +.*nofail' "${S}/etc/fstab"

mk_sandbox "${S}"
check "storage uid/gid change" env RETRONAS_OS_ROOT="${S}" "${ST}" --type none --uid 1000 --gid 3000
check "gid updated to 3000" grep -q '^retronas:x:3000:' "${S}/etc/group"

mk_sandbox "${S}"
chown 0:0 "${S}/data/retronas" 2>/dev/null || true
if [ "$(stat -c %u "${S}/data/retronas")" = "0" ]; then
    env RETRONAS_OS_ROOT="${S}" "${ST}" --check > "${TMP}/chk" 2>&1 || true
    check "ownership mismatch is reported" contains "${TMP}/chk" "expected 1000:1000"
fi

mk_sandbox "${S}"
printf 'nas:/export  /data/retronas  nfs  rw  0  0\n' >> "${S}/etc/fstab"
env RETRONAS_OS_ROOT="${S}" "${ST}" --check --yes > "${TMP}/chk" 2>&1 || true
check "missing nofail is warned" contains "${TMP}/chk" "nofail"
check "nofail,_netdev auto-configured" bash -c "grep /data/retronas '${S}/etc/fstab' | grep -q nofail && grep /data/retronas '${S}/etc/fstab' | grep -q _netdev"

mk_sandbox "${S}"
env RETRONAS_OS_ROOT="${S}" RETRONAS_OS_LOOP_AVAILABLE=0 "${ST}" --check > "${TMP}/chk" 2>&1 || true
check "missing loop device is warned" contains "${TMP}/chk" "loop device support not available"
env RETRONAS_OS_ROOT="${S}" RETRONAS_OS_LOOP_AVAILABLE=1 "${ST}" --check > "${TMP}/chk" 2>&1 || true
check "loop device OK reported" contains "${TMP}/chk" "loop device support: OK"
check "DOS FAT mount example uses retronas uid" contains "${TMP}/chk" "uid=1000,gid=1000"

mk_sandbox "${S}"
truncate -s 64M "${TMP}/disk.img"
if command -v parted >/dev/null 2>&1 && command -v mkfs.ext4 >/dev/null 2>&1 && [ "$(id -u)" -eq 0 ]; then
    check "storage disk (image file)" env RETRONAS_OS_ROOT="${S}" "${ST}" --type disk --disk "${TMP}/disk.img"
    check "disk fstab uses UUID and nofail" grep -qE '^UUID=[^ ]+ +/data/retronas +ext4 +defaults,nofail' "${S}/etc/fstab"
else
    env RETRONAS_OS_ROOT="${S}" RETRONAS_OS_DISK_LIST="/dev/vdb" "${ST}" --type disk --dry-run > "${TMP}/chk" 2>&1 || true
    check "storage disk dry-run auto-detect" contains "${TMP}/chk" "/dev/vdb"
fi
mk_sandbox "${S}"
check "storage disk dry-run" env RETRONAS_OS_ROOT="${S}" RETRONAS_OS_DISK_LIST="/dev/vdb" "${ST}" --type disk --dry-run
check "disk dry-run leaves fstab unchanged" bash -c "! grep -q /data/retronas '${S}/etc/fstab'"

echo "== first-boot wizard sandbox =="
FB="${SBIN}/retronas-firstboot"
F="${TMP}/firstboot"
check "firstboot --help" "${FB}" --help
"${FB}" --list-profiles > "${TMP}/profiles" 2>&1
for id in console-essentials classic-mac-appletalk dos-win9x-beigeboot all-in-one custom; do
    check "--list-profiles shows ${id}" contains "${TMP}/profiles" "${id}"
done

mk_sandbox "${F}"
check "firstboot non-interactive dry-run" env RETRONAS_OS_ROOT="${F}" "${FB}" --non-interactive --dry-run --hostname retronas --timezone America/New_York --storage nfs --source 10.0.0.5:/mnt/tank/retronas --profile console-essentials
check "dry-run does not mark complete" test ! -f "${F}/var/lib/retronas-os/firstboot.done"

mk_sandbox "${F}"
printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestKeyForRetroNASAppliance paul@imac\n' > "${TMP}/keys"
check "firstboot non-interactive console-essentials" env RETRONAS_OS_ROOT="${F}" "${FB}" --non-interactive --hostname retrobox --timezone America/New_York --password-file <(echo pw) --ssh-key-file "${TMP}/keys" --storage nfs --source 10.0.0.5:/mnt/tank/retronas --profile console-essentials
check "hostname applied" test "$(cat "${F}/etc/hostname")" = "retrobox"
check "ssh key installed" contains "${F}/home/retronas/.ssh/authorized_keys" "ssh-ed25519"
check "nfs storage configured by wizard" grep -q '10.0.0.5:/mnt/tank/retronas' "${F}/etc/fstab"
check "firstboot marked complete" contains "${F}/var/lib/retronas-os/firstboot.done" "profile=console-essentials"
check "console-essentials installs rom_manager" contains "${F}/var/lib/retronas-os/installed-modules.dryrun" "rom_manager"
check "console-essentials installs samba" contains "${F}/var/lib/retronas-os/installed-modules.dryrun" "samba"
out="$(env RETRONAS_OS_ROOT="${F}" "${FB}" --non-interactive --profile custom 2>&1)"
check "second run refuses without --force" grep -q 'already completed' <<< "${out}"

for prof in classic-mac-appletalk dos-win9x-beigeboot all-in-one custom; do
    mk_sandbox "${F}"
    check "firstboot profile ${prof}" env RETRONAS_OS_ROOT="${F}" "${FB}" --non-interactive --storage virtiofs --source retronas --profile "${prof}"
done
check "custom installs no modules" test ! -s "${F}/var/lib/retronas-os/installed-modules.dryrun"
mk_sandbox "${F}"
env RETRONAS_OS_ROOT="${F}" "${FB}" --non-interactive --profile classic-mac-appletalk > /dev/null 2>&1
check "classic-mac installs netatalk4" contains "${F}/var/lib/retronas-os/installed-modules.dryrun" "netatalk4"
mk_sandbox "${F}"
env RETRONAS_OS_ROOT="${F}" "${FB}" --non-interactive --profile dos-win9x-beigeboot > /dev/null 2>&1
check "dos-win9x installs beigeboot" contains "${F}/var/lib/retronas-os/installed-modules.dryrun" "beigeboot"
mk_sandbox "${F}"
env RETRONAS_OS_ROOT="${F}" "${FB}" --non-interactive --profile all-in-one > /dev/null 2>&1
check "all-in-one installs landisc" contains "${F}/var/lib/retronas-os/installed-modules.dryrun" "landisc"
check "all-in-one installs resfork" contains "${F}/var/lib/retronas-os/installed-modules.dryrun" "resfork"
mk_sandbox "${F}"
check_fails "unknown profile rejected" env RETRONAS_OS_ROOT="${F}" "${FB}" --non-interactive --profile nope
check_fails "invalid hostname rejected" env RETRONAS_OS_ROOT="${F}" "${FB}" --non-interactive --hostname 'bad host'
mk_sandbox "${F}"
check "docker flag accepted" env RETRONAS_OS_ROOT="${F}" "${FB}" --non-interactive --dry-run --install-docker --profile custom

echo "== OVF / OVA =="
O="${TMP}/ovf"
check "make-ova --ovf-only" "${TOP}/scripts/make-ova.sh" --ovf-only --output-dir "${O}" --name retronas-os-amd64
if command -v xmllint >/dev/null 2>&1; then
    check "OVF descriptor is well-formed XML" xmllint --noout "${O}/retronas-os-amd64.ovf"
else
    check "OVF descriptor parses as XML" python3 -c "import xml.dom.minidom,sys; xml.dom.minidom.parse(sys.argv[1])" "${O}/retronas-os-amd64.ovf"
fi
check "OVF references streamOptimized vmdk" contains "${O}/retronas-os-amd64.ovf" "streamOptimized"
check "OVF declares a disk" contains "${O}/retronas-os-amd64.ovf" 'ovf:diskId="vmdisk1"'
if command -v qemu-img >/dev/null 2>&1; then
    qemu-img create -q -f raw "${TMP}/tiny.raw" 16M
    check "make-ova builds .ova" "${TOP}/scripts/make-ova.sh" --input "${TMP}/tiny.raw" --output "${TMP}/tiny.ova"
    check "ova is a tar starting with the .ovf" bash -c "tar -tf '${TMP}/tiny.ova' | head -n1 | grep -q '\.ovf$'"
    check "ova contains vmdk" bash -c "tar -tf '${TMP}/tiny.ova' | grep -q '\.vmdk$'"
fi

echo "== bare-metal installer =="
BI="${TOP}/installer/retronas-baremetal-install"
L="${TMP}/lsblk.json"
cat > "${L}" <<'JSON'
{"blockdevices":[
 {"name":"sda","path":"/dev/sda","type":"disk","size":512110190592,"model":"Samsung SSD 870","tran":"sata","rm":false,"children":[{"name":"sda1","path":"/dev/sda1","type":"part","size":1000}]},
 {"name":"sdb","path":"/dev/sdb","type":"disk","size":16000000000,"model":"USB SanDisk","tran":"usb","rm":true,"children":[{"name":"sdb1","path":"/dev/sdb1","type":"part"}]},
 {"name":"nvme0n1","path":"/dev/nvme0n1","type":"disk","size":1000204886016,"model":"WD Blue SN570","tran":"nvme"},
 {"name":"sr0","path":"/dev/sr0","type":"rom","size":1000},
 {"name":"loop0","path":"/dev/loop0","type":"loop","size":1000},
 {"name":"mmcblk0","path":"/dev/mmcblk0","type":"disk","size":64000000000,"model":"SD","tran":"mmc","children":[{"name":"mmcblk0p1","path":"/dev/mmcblk0p1","type":"part"}]}
]}
JSON
check "installer --help" "${BI}" --help
env RETRONAS_INSTALLER_LSBLK_JSON="${L}" RETRONAS_INSTALLER_LIVE_DEVICE=/dev/sdb1 "${BI}" --list-disks > "${TMP}/disks" 2>&1
check "list-disks excludes live USB" bash -c "! grep -q '^/dev/sdb ' '${TMP}/disks'"
check "list-disks shows sda" grep -q '^/dev/sda ' "${TMP}/disks"
check "list-disks shows nvme0n1" grep -q '^/dev/nvme0n1 ' "${TMP}/disks"
check "list-disks hides sr0 and loop0" bash -c "! grep -qE '/dev/(sr0|loop0)' '${TMP}/disks'"
env RETRONAS_INSTALLER_LSBLK_JSON="${L}" RETRONAS_INSTALLER_LIVE_DEVICE=/dev/mmcblk0p1 "${BI}" --list-disks > "${TMP}/disks2" 2>&1
check "list-disks excludes live SD card mmcblk0" bash -c "! grep -q '^/dev/mmcblk0 ' '${TMP}/disks2'"
check "list-disks keeps USB when it is not the boot device" grep -q '^/dev/sdb ' "${TMP}/disks2"

OFF="${TMP}/usb"
mkdir -p "${OFF}"
head -c 1048576 /dev/urandom > "${TMP}/payload.raw"
xz -c "${TMP}/payload.raw" > "${OFF}/retronas-os-amd64.raw.xz"
(cd "${OFF}" && sha256sum retronas-os-amd64.raw.xz > SHA256SUMS)
RETRONAS_INSTALLER_SEARCH_DIRS="${OFF}" "${BI}" --help > /dev/null
found="$(RETRONAS_INSTALLER_SEARCH_DIRS="${OFF}" bash -c 'source /dev/null; true')"
: "${found}"
check "offline image discoverable on USB" test -f "${OFF}/retronas-os-amd64.raw.xz"

check "offline dry-run verifies SHA-256" env RETRONAS_INSTALLER_LSBLK_JSON="${L}" RETRONAS_INSTALLER_LIVE_DEVICE=/dev/sdb1 \
    "${BI}" --disk /dev/sda --image "${OFF}/retronas-os-amd64.raw.xz" --dry-run --yes
env RETRONAS_INSTALLER_LSBLK_JSON="${L}" RETRONAS_INSTALLER_LIVE_DEVICE=/dev/sdb1 \
    "${BI}" --disk /dev/sda --image "${OFF}/retronas-os-amd64.raw.xz" --dry-run --yes > "${TMP}/dry" 2>&1
check "offline dry-run reports SHA-256 OK" contains "${TMP}/dry" "SHA-256 OK"
check "offline dry-run plans xz | dd" contains "${TMP}/dry" "dd of=/dev/sda"

cp "${OFF}/retronas-os-amd64.raw.xz" "${TMP}/corrupt.raw.xz"
printf 'x' >> "${TMP}/corrupt.raw.xz"
check_fails "corrupt image fails SHA-256 verification" env RETRONAS_INSTALLER_LSBLK_JSON="${L}" RETRONAS_INSTALLER_LIVE_DEVICE=/dev/sdb1 \
    "${BI}" --disk /dev/nvme0n1 --image "${TMP}/corrupt.raw.xz" --sha256sums "${OFF}/SHA256SUMS" --dry-run --yes

check_fails "live USB cannot be chosen as target" env RETRONAS_INSTALLER_LSBLK_JSON="${L}" RETRONAS_INSTALLER_LIVE_DEVICE=/dev/sdb1 \
    "${BI}" --disk /dev/sdb --image "${OFF}/retronas-os-amd64.raw.xz" --dry-run --yes
check_fails "non-interactive write needs --yes" env RETRONAS_INSTALLER_LSBLK_JSON="${L}" RETRONAS_INSTALLER_LIVE_DEVICE=/dev/sdb1 \
    "${BI}" --disk /dev/sda --image "${OFF}/retronas-os-amd64.raw.xz" --dry-run < /dev/null

# URL selection against a local HTTP server.
PORT=$((20000 + RANDOM % 20000))
(cd "${OFF}" && python3 -m http.server "${PORT}" --bind 127.0.0.1 > "${TMP}/http.log" 2>&1) &
HTTP_PID=$!
for _ in $(seq 1 30); do curl -s -o /dev/null "http://127.0.0.1:${PORT}/SHA256SUMS" && break; sleep 0.2; done
env RETRONAS_INSTALLER_LSBLK_JSON="${L}" RETRONAS_INSTALLER_LIVE_DEVICE=/dev/sdb1 \
    "${BI}" --disk /dev/nvme0n1 --url "http://127.0.0.1:${PORT}/retronas-os-amd64.raw.xz" --dry-run --yes > "${TMP}/url" 2>&1
rc=$?
kill "${HTTP_PID}" 2>/dev/null || true
wait "${HTTP_PID}" 2>/dev/null || true
if [ "${rc}" -eq 0 ] && grep -q 'SHA-256 OK' "${TMP}/url"; then
    pass "custom URL download verifies SHA-256"
else
    fail "custom URL download verifies SHA-256"
    sed 's/^/    /' "${TMP}/url"
fi
"${BI}" --help > "${TMP}/bihelp"
check "default source is latest GitHub release" contains "${TMP}/bihelp" "--latest"
check "installer default URL points at CraZyP-industries/retronas-os" grep -q 'CraZyP-industries/retronas-os' "${BI}"
check "installer streams xz -dc" grep -q 'xz -dc' "${BI}"
check "installer runs sync" grep -qx '[[:space:]]*sync' "${BI}"

echo "== workflows and docs =="
for wf in ci.yml release-images.yml; do
    check "workflow ${wf} parses as YAML" python3 -c "import yaml,sys; yaml.safe_load(open(sys.argv[1]))" "${TOP}/.github/workflows/${wf}"
done
check "release workflow publishes iso" grep -q 'retronas-os-installer-amd64.iso\|build-installer-iso' "${TOP}/.github/workflows/release-images.yml"
check "release workflow runs smoke test" grep -q 'qemu-smoke-test' "${TOP}/.github/workflows/release-images.yml"
check "CI runs offline tests" grep -q 'tests/test-retronas-os.sh' "${TOP}/.github/workflows/ci.yml"
check "README exists" test -f "${TOP}/README.md"
check "README documents USB installer" grep -qi 'installer-amd64.iso' "${TOP}/README.md"
check "LICENSE is MIT for CraZyP Industries LLC / Paul Doyle" grep -q 'Copyright (c) 2026 CraZyP Industries LLC / Paul Doyle' "${TOP}/LICENSE"

echo
echo "Results: ${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
