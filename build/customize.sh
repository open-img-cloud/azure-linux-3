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
#   - serial console on ttyS0. GRUB2 + BLS, no grubby upstream: the args go
#     in the BLS entry, /etc/kernel/cmdline (kernel-install, later kernels)
#     and GRUB_CMDLINE_LINUX in /etc/default/grub
#   - explicit default user `azurelinux` in 99_oic-distro.cfg (passwordless
#     sudo, SSH key only), IMAGE_STANDARDS.md section C
#
# Azure Linux 3 uses tdnf. --selinux-relabel only acts when the guest has an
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

# Boot layout of the upstream disk, logged for every build (cheap, and the
# first thing to read when the serial console step below fails).
# shellcheck disable=SC2016  # $f expands in the guest shell, not here
virt-customize -a "$QCOW2" --no-network \
  --run-command 'echo "--- boot packages"; rpm -qa | grep -Ei "^(grub|shim|systemd-boot|systemd-ukify|kernel|dracut|grubby)" | sort' \
  --run-command 'echo "--- /etc/kernel/cmdline"; cat /etc/kernel/cmdline 2>/dev/null || echo none; echo "--- /etc/default/grub"; cat /etc/default/grub 2>/dev/null || echo none' \
  --run-command 'echo "--- /boot"; find /boot -maxdepth 4 2>/dev/null | head -60' \
  --run-command 'echo "--- BLS entries"; for f in /boot/loader/entries/*.conf /boot/efi/loader/entries/*.conf; do [ -f "$f" ] && { echo "$f"; cat "$f"; }; done; true'

# shellcheck disable=SC2016  # $u expands in the guest shell, not here
virt-customize -a "$QCOW2" \
  --run-command 'tdnf install -y cloud-init cloud-utils-growpart qemu-guest-agent openssh-server sudo' \
  --run-command 'rpm -q cloud-init cloud-utils-growpart qemu-guest-agent openssh-server' \
  --run-command 'if rpm -q WALinuxAgent >/dev/null 2>&1; then tdnf remove -y WALinuxAgent; fi' \
  --run-command 'for u in cloud-init-local cloud-init-main cloud-init-network cloud-init cloud-config cloud-final; do if [ -f /usr/lib/systemd/system/$u.service ]; then systemctl enable $u.service; fi; done' \
  --run-command 'systemctl enable sshd.service qemu-guest-agent.service' \
  --run-command 'for f in /boot/loader/entries/*.conf; do grep -q "console=ttyS0" "$f" || sed -i -E "s/^(options .*[^ ]) *$/\\1 console=tty0 console=ttyS0,115200n8/" "$f"; done' \
  --run-command 'grep -q "console=ttyS0" /boot/loader/entries/*.conf' \
  --run-command 'if [ -f /etc/kernel/cmdline ]; then grep -q "console=ttyS0" /etc/kernel/cmdline || sed -i -E "1s/ *$/ console=tty0 console=ttyS0,115200n8/" /etc/kernel/cmdline; fi' \
  --run-command 'grep -q "^GRUB_CMDLINE_LINUX=" /etc/default/grub || echo "GRUB_CMDLINE_LINUX=\"console=tty0 console=ttyS0,115200n8\"" >> /etc/default/grub' \
  --mkdir /etc/cloud/cloud.cfg.d \
  --copy-in "$HERE/config/99_oic-distro.cfg:/etc/cloud/cloud.cfg.d/" \
  --run-command 'rm -rf /var/cache/tdnf/* /var/cache/dnf/* /var/lib/waagent /tmp/* /var/tmp/*' \
  --selinux-relabel

echo "[customize] done"
