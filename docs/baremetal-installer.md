# Bare-metal USB installer

See the README section "USB bare-metal installer".

The installer ISO is built from `mkosi.profiles/installer/` (a live Debian 13
directory tree with `live-boot`) by `scripts/build-installer-iso.sh`, which
creates a hybrid BIOS (El Torito GRUB) and UEFI (GRUB EFI boot image) ISO.

`retronas-baremetal-install`:

1. Lists whole disks except the live boot device, optical drives and loop devices.
2. Requires typing the target device name before writing.
3. Downloads `retronas-os-amd64.raw.xz` and `SHA256SUMS` from the latest
   GitHub release, a custom URL, or a local file.
4. Verifies SHA-256 and refuses to write on mismatch.
5. Streams `xz -dc | dd of=<disk> bs=4M status=progress conv=fsync`, then `sync`.
6. Offers to reboot into the first-boot wizard.
