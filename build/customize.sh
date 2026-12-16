#!/usr/bin/env bash
# Customize hook called by the build-libguestfs-image reusable workflow.
# Receives the qcow2 path as $1 (converted from the upstream VHDX by the
# shared pipeline, decompress: vhdx).
#
# The upstream minimal-os image targets Azure (Hyper-V Gen2, UEFI only).
# Its exact package set is not documented, so every step below is
# idempotent: packages already present are left as they are.
#
#   - cloud-init + growpart: OpenStack / Proxmox provisioning, root growth.
#     Units enabled by file: cloud-init >= 24.3 (25.2 here) replaced
#     cloud-init.service with cloud-init-main and cloud-init-network
#   - qemu-guest-agent: filesystem freeze for snapshots, IP reporting
#   - WALinuxAgent removed if present: it would fight cloud-init outside Azure
#   - serial console on ttyS0. Azure Linux 3: GRUB2 without BLS entries and
#     without grub2-mkconfig: the args go on the linux lines of the shipped
#     /boot/grub2/grub.cfg, and in GRUB_CMDLINE_LINUX for later regenerations
#   - generic initramfs with the virtio drivers (90-oic-virtio.conf): the
#     upstream one is host-only for Hyper-V and cannot find a virtio disk
#   - networkd fallback DHCP on every ethernet interface (99-oic-dhcp.network,
#     as in the Gentoo image) and systemd-resolved (resolv.conf: its stub;
#     --link, since run-command sees a read-only resolv.conf)
#   - systemd-networkd-wait-online: any one link, 90 s at most
#     (wait-online-oic.conf); upstream waits for all links with no limit
#   - sshd: public key only (50-oic-sshd.conf, keyboard-interactive off)
#   - explicit default user `azurelinux` in 99_oic-distro.cfg (passwordless
#     sudo, SSH key only), IMAGE_STANDARDS.md section C
#
# Azure Linux 3 uses tdnf, whose repogpgcheck plugin verifies the repository
# metadata against root's GnuPG keyring. azurelinux-repos fills it in %post
# (gpg --import MICROSOFT-RPM-GPG-KEY), but the minimal-os image ships it
# empty ("repo md signature check: No public key"): the key is imported
# first. Metadata (repo_gpgcheck) and packages (gpgcheck) stay
# signature-checked, and the build fails if a repository turns gpgcheck off. --selinux-relabel only acts when the guest has an
# SELinux policy.
#
# The org-wide cloud-init policy drop-in (datasource_list, disable_root,
# ssh_pwauth=false, mount_default_fields) is injected by the reusable
# workflow AFTER this script runs.

set -euo pipefail

QCOW2="${1:?usage: customize.sh <path-to-qcow2>}"
HERE="$(dirname -- "${BASH_SOURCE[0]}")"

if [[ ! -f "$QCOW2" ]]; then
  echo "::error::qcow2 not found: $QCOW2" >&2
  exit 1
fi

echo "[customize] target: $QCOW2"

# The minimal-os root partition is 443 MB with 64 MB free: too small for the
# repository metadata, let alone cloud-init and Python. Grow the disk to 2 GB
# and its last partition (root, ext4) in place. The builder's libguestfs has
# no gdisk feature, so the GPT work is done with sfdisk on a raw copy: it
# moves the backup header and resizes the partition keeping its GUID, which
# fstab (PARTUUID) points to; the ext4 UUID (grub.cfg root=UUID) is untouched.
# cloud-init grows it again to the flavor disk at boot.
DISK_SIZE=2G
command -v sfdisk >/dev/null || { echo "::error::sfdisk missing in the builder" >&2; exit 1; }
last=$(guestfish --ro -a "$QCOW2" run : part-list /dev/sda | awk '/part_num:/{n=$2} END{print n}')
root=$(guestfish --ro -a "$QCOW2" -i mountpoints | awk -F': ' '$2=="/"{print $1}')
if [[ "$root" != "/dev/sda$last" ]]; then
  echo "::error::root is $root, not the last partition /dev/sda$last: cannot grow it in place" >&2
  exit 1
fi
raw="${QCOW2%.qcow2}.raw"
qemu-img convert -f qcow2 -O raw "$QCOW2" "$raw"
truncate -s "$DISK_SIZE" "$raw"
sfdisk --relocate gpt-bak-std "$raw"
echo ', +' | sfdisk --no-reread --no-tell-kernel -N "$last" "$raw"
sfdisk -l "$raw"
guestfish -a "$raw" <<EOF
run
e2fsck-f $root
resize2fs $root
EOF
qemu-img convert -f raw -O qcow2 "$raw" "$QCOW2"
rm -f "$raw"
echo "[customize] root $root grown to fill $DISK_SIZE"

# Boot layout of the upstream disk, logged for every build (cheap, and the
# first thing to read when the serial console step below fails).
# shellcheck disable=SC2016  # $f expands in the guest shell, not here
virt-customize -a "$QCOW2" --no-network \
  --run-command 'echo "--- boot packages"; rpm -qa | grep -Ei "^(grub|shim|systemd-boot|systemd-ukify|kernel|dracut|grubby)" | sort' \
  --run-command 'echo "--- /etc/kernel/cmdline"; cat /etc/kernel/cmdline 2>/dev/null || echo none; echo "--- /etc/default/grub"; cat /etc/default/grub 2>/dev/null || echo none' \
  --run-command 'echo "--- /boot"; find /boot -maxdepth 4 2>/dev/null | head -60' \
  --run-command 'echo "--- BLS entries"; for f in /boot/loader/entries/*.conf /boot/efi/loader/entries/*.conf; do [ -f "$f" ] && { echo "$f"; cat "$f"; }; done; true' \
  --run-command 'echo "--- grub.cfg (linux lines)"; grep -nE "^[[:space:]]*linux|kernelopts|set .*cmdline" /boot/grub2/grub.cfg || true; echo "--- grubenv"; cat /boot/grub2/grubenv 2>/dev/null | grep -v "^#" || true' \
  --run-command 'echo "--- repos"; grep -HE "^(\[|enabled|gpgcheck|repo_gpgcheck|gpgkey|baseurl)" /etc/yum.repos.d/*.repo || true'

# shellcheck disable=SC2016  # $u expands in the guest shell, not here
virt-customize -a "$QCOW2" \
  --run-command 'if grep -hE "^gpgcheck[[:space:]]*=[[:space:]]*0" /etc/yum.repos.d/*.repo; then echo "a repository has gpgcheck=0" >&2; exit 1; fi' \
  --run-command 'gpg --batch --import /etc/pki/rpm-gpg/MICROSOFT-RPM-GPG-KEY' \
  --run-command 'tdnf --releasever=3.0 install -y cloud-init cloud-utils-growpart qemu-guest-agent openssh-server sudo' \
  --run-command 'rpm -q cloud-init cloud-utils-growpart qemu-guest-agent openssh-server' \
  --copy-in "$HERE/config/90-oic-virtio.conf:/etc/dracut.conf.d/" \
  --run-command 'for k in /lib/modules/*; do v=${k##*/}; dracut -f "/boot/initramfs-$v.img" "$v"; lsinitrd "/boot/initramfs-$v.img" | grep -q "virtio_blk" || { echo "virtio_blk missing from initramfs $v" >&2; exit 1; }; done' \
  --run-command 'if rpm -q WALinuxAgent >/dev/null 2>&1; then tdnf --releasever=3.0 remove -y WALinuxAgent; fi' \
  --run-command 'for u in cloud-init-local cloud-init-main cloud-init-network cloud-init cloud-config cloud-final; do if [ -f /usr/lib/systemd/system/$u.service ]; then systemctl enable $u.service; fi; done' \
  --run-command 'systemctl enable sshd.service qemu-guest-agent.service' \
  --run-command 'grep -q "console=ttyS0" /boot/grub2/grub.cfg || sed -i -E "s/^([[:space:]]*linux[[:space:]].*[^ ])[[:space:]]*$/\\1 console=tty0 console=ttyS0,115200n8/" /boot/grub2/grub.cfg' \
  --run-command 'grep -qE "^[[:space:]]*linux[[:space:]].*console=ttyS0" /boot/grub2/grub.cfg' \
  --run-command 'grep -q "console=ttyS0" /etc/default/grub || sed -i -E "s/^GRUB_CMDLINE_LINUX=\"([^\"]*)\"/GRUB_CMDLINE_LINUX=\"\\1 console=tty0 console=ttyS0,115200n8\"/" /etc/default/grub' \
  --mkdir /etc/ssh/sshd_config.d \
  --copy-in "$HERE/config/50-oic-sshd.conf:/etc/ssh/sshd_config.d/" \
  --run-command 'grep -q "^Include /etc/ssh/sshd_config.d/\*.conf" /etc/ssh/sshd_config || sed -i "1i Include /etc/ssh/sshd_config.d/*.conf" /etc/ssh/sshd_config' \
  --run-command 'grep -q "^Include /etc/ssh/sshd_config.d/\*.conf" /etc/ssh/sshd_config' \
  --mkdir /etc/systemd/network \
  --copy-in "$HERE/config/99-oic-dhcp.network:/etc/systemd/network/" \
  --run-command 'systemctl enable systemd-networkd.service' \
  --run-command 'systemctl enable systemd-resolved.service' \
  --link /run/systemd/resolve/stub-resolv.conf:/etc/resolv.conf \
  --mkdir /etc/systemd/system/systemd-networkd-wait-online.service.d \
  --copy-in "$HERE/config/wait-online-oic.conf:/etc/systemd/system/systemd-networkd-wait-online.service.d/" \
  --mkdir /etc/cloud/cloud.cfg.d \
  --copy-in "$HERE/config/99_oic-distro.cfg:/etc/cloud/cloud.cfg.d/" \
  --run-command 'rm -rf /var/cache/tdnf/* /var/cache/dnf/* /var/lib/waagent /tmp/* /var/tmp/*' \
  --selinux-relabel

# Network configuration as shipped and as customized (host side, always
# printed in the build log).
echo "--- network configuration"
guestfish --ro -a "$QCOW2" -i <<'GF' || true
-glob ls /etc/systemd/network
-glob cat /etc/systemd/network/*
-glob ls /usr/lib/systemd/network
-cat /etc/cloud/cloud.cfg
-glob cat /etc/cloud/cloud.cfg.d/*
-glob ls /etc/systemd/system/multi-user.target.wants
-glob ls /etc/sysconfig/network-scripts
-cat /etc/default/grub
GF

echo "[customize] done"
