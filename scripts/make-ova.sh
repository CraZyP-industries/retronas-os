#!/bin/bash
# Build an OVF 1.0 .ova (OVF descriptor + manifest + streamOptimized VMDK)
# from a raw or qcow2 RetroNAS Appliance OS disk image.
#
#   scripts/make-ova.sh --input retronas-os-amd64.raw --output dist/retronas-os-amd64.ova
#   scripts/make-ova.sh --ovf-only --output-dir DIR   (write only the .ovf descriptor)
set -euo pipefail

INPUT=""
OUTPUT=""
OUTPUT_DIR=""
NAME="retronas-os"
OVF_ONLY=0
CPUS=2
MEMORY_MB=1024
DISK_BYTES=""
VMDK_NAME=""

usage() {
    cat <<'USAGE'
Usage: scripts/make-ova.sh --input IMAGE [--output FILE.ova] [options]
       scripts/make-ova.sh --ovf-only --output-dir DIR [options]

  --input IMAGE       Raw or qcow2 disk image
  --output FILE       Output .ova path (default: <input basename>.ova)
  --name NAME         Virtual system name (default: retronas-os)
  --cpus N            Virtual CPUs (default: 2)
  --memory MB         Memory in MB (default: 1024)
  --disk-bytes N      Virtual disk capacity (default: detected from input)
  --ovf-only          Only write the OVF descriptor (no qemu-img needed)
  --output-dir DIR    Directory for --ovf-only output
  -h, --help          Show this help
USAGE
}

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

while [ $# -gt 0 ]; do
    case "$1" in
        --input) INPUT="${2:-}"; shift ;;
        --output) OUTPUT="${2:-}"; shift ;;
        --output-dir) OUTPUT_DIR="${2:-}"; shift ;;
        --name) NAME="${2:-}"; shift ;;
        --cpus) CPUS="${2:-}"; shift ;;
        --memory) MEMORY_MB="${2:-}"; shift ;;
        --disk-bytes) DISK_BYTES="${2:-}"; shift ;;
        --ovf-only) OVF_ONLY=1 ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; die "unknown option: $1" ;;
    esac
    shift
done

[[ "${CPUS}" =~ ^[0-9]+$ ]] || die "--cpus must be numeric"
[[ "${MEMORY_MB}" =~ ^[0-9]+$ ]] || die "--memory must be numeric"
[[ "${NAME}" =~ ^[A-Za-z0-9._-]+$ ]] || die "--name contains invalid characters"

xml_escape() {
    sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g' <<< "$1"
}

write_ovf() {
    # write_ovf <path> <vmdk filename> <vmdk size bytes> <capacity bytes>
    local path="$1" vmdk="$2" vmdk_size="$3" capacity="$4"
    local ename
    ename="$(xml_escape "${NAME}")"
    cat > "${path}" <<OVF
<?xml version="1.0" encoding="UTF-8"?>
<Envelope xmlns="http://schemas.dmtf.org/ovf/envelope/1"
          xmlns:ovf="http://schemas.dmtf.org/ovf/envelope/1"
          xmlns:rasd="http://schemas.dmtf.org/wbem/wscim/1/cim-schema/2/CIM_ResourceAllocationSettingData"
          xmlns:vssd="http://schemas.dmtf.org/wbem/wscim/1/cim-schema/2/CIM_VirtualSystemSettingData"
          xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
  <References>
    <File ovf:href="${vmdk}" ovf:id="file1" ovf:size="${vmdk_size}"/>
  </References>
  <DiskSection>
    <Info>Virtual disk information</Info>
    <Disk ovf:capacity="${capacity}" ovf:capacityAllocationUnits="byte" ovf:diskId="vmdisk1" ovf:fileRef="file1" ovf:format="http://www.vmware.com/interfaces/specifications/vmdk.html#streamOptimized"/>
  </DiskSection>
  <NetworkSection>
    <Info>The list of logical networks</Info>
    <Network ovf:name="bridged">
      <Description>Bridged LAN (required for AppleTalk, mDNS and PXE)</Description>
    </Network>
  </NetworkSection>
  <VirtualSystem ovf:id="${ename}">
    <Info>RetroNAS Appliance OS - minimal Debian 13 (trixie)</Info>
    <Name>${ename}</Name>
    <OperatingSystemSection ovf:id="96">
      <Info>The kind of installed guest operating system</Info>
      <Description>Debian GNU/Linux 13 (64-bit)</Description>
    </OperatingSystemSection>
    <VirtualHardwareSection>
      <Info>Virtual hardware requirements</Info>
      <System>
        <vssd:ElementName>Virtual Hardware Family</vssd:ElementName>
        <vssd:InstanceID>0</vssd:InstanceID>
        <vssd:VirtualSystemIdentifier>${ename}</vssd:VirtualSystemIdentifier>
        <vssd:VirtualSystemType>vmx-13</vssd:VirtualSystemType>
      </System>
      <Item>
        <rasd:AllocationUnits>hertz * 10^6</rasd:AllocationUnits>
        <rasd:Description>Number of Virtual CPUs</rasd:Description>
        <rasd:ElementName>${CPUS} virtual CPU(s)</rasd:ElementName>
        <rasd:InstanceID>1</rasd:InstanceID>
        <rasd:ResourceType>3</rasd:ResourceType>
        <rasd:VirtualQuantity>${CPUS}</rasd:VirtualQuantity>
      </Item>
      <Item>
        <rasd:AllocationUnits>byte * 2^20</rasd:AllocationUnits>
        <rasd:Description>Memory Size</rasd:Description>
        <rasd:ElementName>${MEMORY_MB} MB of memory</rasd:ElementName>
        <rasd:InstanceID>2</rasd:InstanceID>
        <rasd:ResourceType>4</rasd:ResourceType>
        <rasd:VirtualQuantity>${MEMORY_MB}</rasd:VirtualQuantity>
      </Item>
      <Item>
        <rasd:Address>0</rasd:Address>
        <rasd:Description>SCSI Controller</rasd:Description>
        <rasd:ElementName>SCSI Controller 0</rasd:ElementName>
        <rasd:InstanceID>3</rasd:InstanceID>
        <rasd:ResourceSubType>lsilogic</rasd:ResourceSubType>
        <rasd:ResourceType>6</rasd:ResourceType>
      </Item>
      <Item>
        <rasd:AddressOnParent>0</rasd:AddressOnParent>
        <rasd:ElementName>Hard Disk 1</rasd:ElementName>
        <rasd:HostResource>ovf:/disk/vmdisk1</rasd:HostResource>
        <rasd:InstanceID>4</rasd:InstanceID>
        <rasd:Parent>3</rasd:Parent>
        <rasd:ResourceType>17</rasd:ResourceType>
      </Item>
      <Item>
        <rasd:AddressOnParent>7</rasd:AddressOnParent>
        <rasd:AutomaticAllocation>true</rasd:AutomaticAllocation>
        <rasd:Connection>bridged</rasd:Connection>
        <rasd:Description>VmxNet3 ethernet adapter on the bridged network</rasd:Description>
        <rasd:ElementName>Network Adapter 1</rasd:ElementName>
        <rasd:InstanceID>5</rasd:InstanceID>
        <rasd:ResourceSubType>VmxNet3</rasd:ResourceSubType>
        <rasd:ResourceType>10</rasd:ResourceType>
      </Item>
    </VirtualHardwareSection>
  </VirtualSystem>
</Envelope>
OVF
}

if [ "${OVF_ONLY}" -eq 1 ]; then
    [ -n "${OUTPUT_DIR}" ] || die "--output-dir is required with --ovf-only"
    mkdir -p "${OUTPUT_DIR}"
    VMDK_NAME="${NAME}.vmdk"
    write_ovf "${OUTPUT_DIR}/${NAME}.ovf" "${VMDK_NAME}" "${DISK_BYTES:-0}" "${DISK_BYTES:-8589934592}"
    echo "${OUTPUT_DIR}/${NAME}.ovf"
    exit 0
fi

[ -n "${INPUT}" ] || { usage >&2; die "--input is required"; }
[ -f "${INPUT}" ] || die "input not found: ${INPUT}"
command -v qemu-img >/dev/null 2>&1 || die "qemu-img not found (install qemu-utils)"

if [ -z "${OUTPUT}" ]; then
    OUTPUT="${INPUT%.*}.ova"
fi
if [ -z "${DISK_BYTES}" ]; then
    DISK_BYTES="$(qemu-img info --output=json "${INPUT}" | jq -r '.["virtual-size"]')"
fi

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
VMDK_NAME="${NAME}-disk1.vmdk"
qemu-img convert -O vmdk -o subformat=streamOptimized "${INPUT}" "${WORK}/${VMDK_NAME}"
VMDK_SIZE="$(stat -c %s "${WORK}/${VMDK_NAME}")"
write_ovf "${WORK}/${NAME}.ovf" "${VMDK_NAME}" "${VMDK_SIZE}" "${DISK_BYTES}"

(
    cd "${WORK}"
    {
        echo "SHA256(${NAME}.ovf)= $(sha256sum "${NAME}.ovf" | awk '{print $1}')"
        echo "SHA256(${VMDK_NAME})= $(sha256sum "${VMDK_NAME}" | awk '{print $1}')"
    } > "${NAME}.mf"
    # OVA is an uncompressed tar with the .ovf descriptor first.
    tar --format=ustar -cf "${NAME}.ova" "${NAME}.ovf" "${NAME}.mf" "${VMDK_NAME}"
)
mkdir -p "$(dirname "${OUTPUT}")"
mv "${WORK}/${NAME}.ova" "${OUTPUT}"
echo "Wrote ${OUTPUT}"
