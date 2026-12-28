# RetroNAS Appliance OS

Minimal, reproducible **Debian 13 (Trixie)** appliance images that ship
[crazyp83/retronas](https://github.com/crazyp83/retronas) (testing branch)
pre-staged in `/opt/retronas`, ready to import into TrueNAS, Proxmox,
Synology VMM / ESXi, Unraid / KVM, Hyper-V, or flash to bare metal.

Docs for the RetroNAS fork: <https://crazyp83.github.io/retronas/>

## Why

RetroNAS installs standard Debian packages (Samba, Netatalk 4, dnsmasq,
Python, Ansible). A stripped Debian 13 base keeps native glibc
compatibility, ships AppleTalk kernel support (`CONFIG_ATALK=m`), and gets
normal security updates, while staying small:

| Target | Value |
| --- | --- |
| Idle RAM | ~150–250 MB |
| Compressed image | ~1.8 GB |
| Cold boot | ~8–12 s |
| Formats | `.qcow2`, `.raw.xz`, `.ova`, `.vhdx`, installer `.iso` |

The OS disk is disposable. ROMs, ISOs, saves and configs live on
`/data/retronas`, which can be a second virtual disk, an NFS/SMB share, or a
virtiofs share, so you can replace the OS image without touching the library.

## Image formats

| File | Primary targets | Cloud-Init | Arch |
| --- | --- | --- | --- |
| `retronas-os-<arch>.qcow2` | Proxmox, Unraid, KVM, TrueNAS Incus | Yes | amd64, arm64 |
| `retronas-os-<arch>.raw.xz` | TrueNAS zvols, bare-metal SSD/SD | Yes | amd64, arm64 |
| `retronas-os-amd64.ova` | Synology VMM, VMware ESXi, VirtualBox | OVF / TUI | amd64 |
| `retronas-os-amd64.vhdx` | Windows Hyper-V | Yes | amd64 |
| `retronas-os-installer-amd64.iso` | Bare-metal PC / mini-PC install from USB | n/a | amd64 |

## Build

Requirements: Debian 13 or Ubuntu with `mkosi` (>= 25), `qemu-utils`, `xz-utils`,
and for the ISO `xorriso`, `squashfs-tools`, `mtools`, `grub-pc-bin`,
`grub-efi-amd64-bin`.

```bash
sudo apt-get install -y mkosi qemu-utils xz-utils xorriso squashfs-tools mtools grub-pc-bin grub-efi-amd64-bin
sudo scripts/build-images.sh --arch amd64      # qcow2, raw.xz, ova, vhdx + SHA256SUMS
sudo scripts/build-images.sh --arch arm64      # qcow2, raw.xz
sudo scripts/build-installer-iso.sh --offline-dir dist   # bootable USB installer ISO
scripts/qemu-smoke-test.sh dist/retronas-os-amd64.qcow2
```

Or directly: `sudo mkosi --profile amd64 build`.

### Repository layout

```
mkosi.conf                     Debian 13 base, packages, bloat removal
mkosi.profiles/amd64/          x86-64 kernel, BIOS + UEFI boot
mkosi.profiles/arm64/          arm64 kernel, UEFI boot
mkosi.profiles/installer/      live installer root tree for the USB ISO
mkosi.repart/                  GPT: 256 MB ESP, BIOS boot, auto-expanding ext4 root
mkosi.extra/                   files copied into the image (wizard, units, banner)
mkosi.postinst.chroot                 creates retronas user, stages crazyp83/retronas
mkosi.finalize.chroot                 cleanup, fresh machine-id and SSH host keys
profiles/*.json                starter bundles
installer/                     retronas-baremetal-install
scripts/                       build-images.sh, make-ova.sh, build-installer-iso.sh, qemu-smoke-test.sh
tests/test-retronas-os.sh      offline test suite
```

## Architecture

- **Layer 1 – base:** systemd, systemd-networkd (DHCP), systemd-resolved,
  openssh-server, avahi-daemon (`retronas.local`), qemu-guest-agent and
  open-vm-tools (VM only), cloud-init.
- **Layer 2 – RetroNAS:** `crazyp83/retronas` testing cloned to `/opt/retronas`
  at build time. No RetroNAS service runs until first boot selects a bundle.
- **Layer 3 – companion tools:** LanDisc, ResFork, BeigeBoot share, AI lookup,
  installed from the RetroNAS menu when wanted.
- **Layer 4 – Docker:** installed only on demand for Docker-backed modules
  such as local SearXNG/LiteLLM AI lookup or standalone RomM.

Kernel modules `appletalk` and `loop` load at boot. ModemManager is excluded
and masked so USB dial-in modems stay free. No desktop, snapd, Bluetooth,
man-db or docs.

The console banner shows the IPv4 address, `retronas.local`, the SSH host key
fingerprint, and first-boot instructions.

## First boot

The wizard runs on tty1 on first boot, or run `sudo retronas-firstboot` over
SSH. Zero-touch setups can use cloud-init:

```yaml
#cloud-config
hostname: retronas
ssh_authorized_keys:
  - ssh-ed25519 AAAA... paul@imac
runcmd:
  - [retronas-firstboot, --non-interactive, --storage, nfs,
     --source, "192.168.1.10:/mnt/tank/retronas", --profile, all-in-one]
```

The wizard:

1. Sets the `retronas` password and/or SSH keys, hostname and timezone.
2. Attaches `/data/retronas` from:
   - a secondary virtual disk (auto-detected, formatted if blank, mounted by UUID with `nofail`)
   - an NFSv3/v4 share (TrueNAS, Synology, Unraid)
   - an SMB/CIFS share
   - a virtiofs share (KVM, Unraid)
3. Checks ownership and DOS FAT loop-mount support with `retronas-storage-setup --check`.
4. Installs a starter bundle.

### Storage and permissions

`retronas-storage-setup` checks that `/data/retronas` is owned by the
`retronas` user/group. Use `--uid` / `--gid` to match a NAS dataset, for
example TrueNAS `1000:3000`. For TrueNAS NFSv4 ACL datasets, export with
mapall to the retronas UID/GID, or prefer a VirtIO zvol passed to the VM.
Loop-mount DOS FAT images inside the VM with `uid=1000,gid=1000` rather than
re-exporting a host-mounted FAT image over NFS. Network mounts get
`nofail,_netdev` so a missing NAS never blocks boot.

```bash
sudo retronas-storage-setup --check
sudo retronas-storage-setup --type nfs --source 192.168.1.10:/mnt/tank/retronas --nfs-version 3
sudo retronas-storage-setup --type disk --disk /dev/vdb
```

### Starter bundles

| ID | Contents |
| --- | --- |
| `console-essentials` | Samba, FTP, ROM Manager + RomM Bridge, PS2 / GameCube / 3DS / Vita / Switch servers |
| `classic-mac-appletalk` | Netatalk 4 AFP, AppleTalk routing, Mac OS Updates Hub, ResFork |
| `dos-win9x-beigeboot` | DOS/Win3x/Win9x Update Hubs, Install Hub + NetBoot Matrix, DOS FAT images, EtherDFS, BeigeBoot share |
| `all-in-one` | Core NAS + Update Hubs + Install Hub + ROM Manager + LanDisc + ResFork |
| `custom` | Installs nothing; opens the `/opt/retronas/retronas.sh` menu |

```bash
retronas-firstboot --list-profiles
sudo retronas-firstboot --non-interactive --profile console-essentials --storage disk
```

## Platform import guides

### TrueNAS SCALE

1. Create a 16 GB zvol and write the raw image to it:
   `xz -dc retronas-os-amd64.raw.xz | sudo dd of=/dev/zvol/<pool>/<zvol> bs=4M status=progress && sync`
   (or import the `.qcow2` into an Incus VM).
2. Create a VM using that zvol, UEFI or BIOS, with a **bridged VirtIO NIC** on
   the retro LAN (needed for AppleTalk, mDNS and PXE).
3. Add a second zvol for data, or plan to mount the ROM dataset over NFS at
   `/data/retronas`.
4. Boot and finish the first-boot wizard on the display or serial console.

### Proxmox VE

```bash
qm create 900 --name retronas --memory 1024 --cores 2 --net0 virtio,bridge=vmbr0 --bios seabios --serial0 socket
qm importdisk 900 retronas-os-amd64.qcow2 local-lvm
qm set 900 --scsihw virtio-scsi-single --scsi0 local-lvm:vm-900-disk-0 --boot order=scsi0
qm set 900 --ide2 local-lvm:cloudinit --agent enabled=1
```

Optionally set SSH keys and hostname in the Cloud-Init tab, add a second disk
for `/data/retronas`, and start the VM.

### Synology VMM / VMware ESXi

1. Import `retronas-os-amd64.ova` (OVF 1.0 + streamOptimized VMDK).
2. Map the network adapter to the LAN bridge / port group.
3. Add a second virtual disk or mount the NAS ROM folder over NFS during
   first-boot setup.

### Unraid / KVM

1. Copy `retronas-os-amd64.qcow2` to `/mnt/user/domains/retronas/`.
2. Create a Linux VM, set Primary vDisk to Manual and pick the qcow2, network
   bridge `br0`, VirtIO.
3. Optionally add a virtiofs share tagged `retronas` for `/data/retronas`.

### Hyper-V

Create a Generation 1 or 2 VM, attach `retronas-os-amd64.vhdx`, and connect an
external (bridged) virtual switch. For Generation 2, disable Secure Boot or use
the Microsoft UEFI CA template if the firmware rejects the bootloader.

### Bare metal / ARM64

- **USB installer (amd64):** see below.
- **Flash the raw image:** `xz -dc retronas-os-<arch>.raw.xz | sudo dd of=/dev/sdX bs=4M status=progress conv=fsync && sync`.
  The root filesystem grows to fill the disk on first boot.
- ARM64 SBCs need UEFI firmware (for example U-Boot with UEFI or EDK2).

## USB bare-metal installer

`retronas-os-installer-amd64.iso` is a hybrid BIOS + UEFI live ISO.

1. Write it to a USB stick:
   `sudo dd if=retronas-os-installer-amd64.iso of=/dev/sdX bs=4M status=progress conv=fsync && sync`
   (or use balenaEtcher).
2. Boot the PC or mini-PC from the USB stick. The installer starts on tty1.
3. Pick the internal target disk. The live USB itself is never listed.
4. Choose the image source:
   - latest release from GitHub (`CraZyP-industries/retronas-os`)
   - a custom URL
   - a local `retronas-os-amd64.raw.xz` on the USB stick (offline; release ISOs
     carry the image under `/images`)
5. Type the target device name to confirm. **All data on that disk is erased.**
6. The installer verifies the SHA-256 checksum against `SHA256SUMS`, streams
   `xz -dc | dd` with progress to the disk, and runs `sync`.
7. Reboot, remove the USB stick, and the RetroNAS first-boot wizard starts.

Non-interactive use:

```bash
sudo retronas-baremetal-install --list-disks
sudo retronas-baremetal-install --disk /dev/nvme0n1 --latest --dry-run --yes
sudo retronas-baremetal-install --disk /dev/nvme0n1 --image /run/live/medium/images/retronas-os-amd64.raw.xz --yes
```

## Updates

- OS security updates: `sudo apt update && sudo apt upgrade`
- RetroNAS playbooks: `retronas` menu update, or replace the OS disk image.

## Tests

```bash
bash tests/test-retronas-os.sh
```

CI runs the suite, shellcheck, and JSON/YAML lint on every push and pull
request. The release workflow builds all images and the installer ISO, runs
the QEMU smoke test, and publishes to GitHub Releases on `v*` tags or manual
dispatch.

## Credits

RetroNAS is created by the [retronas/retronas](https://github.com/retronas/retronas)
project and its contributors. This appliance packages Paul's personal fork
[crazyp83/retronas](https://github.com/crazyp83/retronas) and is not an
upstream RetroNAS release.

- RetroNAS fork docs: <https://crazyp83.github.io/retronas/>
- LanDisc: <https://github.com/CraZyP-industries/landisc>
- ResFork: <https://github.com/CraZyP-industries/resfork>

## License

MIT. See [LICENSE](LICENSE). Copyright 2026 CraZyP Industries LLC / Paul Doyle.
