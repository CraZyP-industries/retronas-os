# Cloud-Init examples

Proxmox Cloud-Init, NoCloud seed ISOs, and TrueNAS/Incus cloud-init can
provision the appliance without the console wizard.

## User data

```yaml
#cloud-config
hostname: retronas
ssh_authorized_keys:
  - ssh-ed25519 AAAA... paul@imac
runcmd:
  - - retronas-firstboot
    - --non-interactive
    - --timezone
    - America/New_York
    - --storage
    - nfs
    - --source
    - "192.168.1.10:/mnt/tank/retronas"
    - --profile
    - classic-mac-appletalk
```

## Seed ISO for KVM

```bash
cloud-localds seed.iso user-data meta-data
qemu-system-x86_64 -drive file=retronas-os-amd64.qcow2,if=virtio -drive file=seed.iso,if=virtio,format=raw
```

`meta-data` can be:

```yaml
instance-id: retronas-01
local-hostname: retronas
```
