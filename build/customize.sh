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

# Diagnostic (host side): every file the 3.0 base repository metadata points to.
REPO_URL=https://packages.microsoft.com/azurelinux/3.0/prod/base/x86_64
echo "--- repomd.xml"
curl -fsS "$REPO_URL/repodata/repomd.xml" | tee /tmp/repomd.xml | grep -oE '(type="[^"]+"|href="[^"]+")' | paste - - || true
grep -oE 'href="[^"]+"' /tmp/repomd.xml | cut -d'"' -f2 | while read -r href; do
  printf '%s %s\n' "$(curl -sS -o /dev/null -w '%{http_code}' -I "$REPO_URL/$href")" "$href"
done

# Boot layout of the upstream disk, logged for every build (cheap, and the
# first thing to read when the serial console step below fails).
# shellcheck disable=SC2016  # $f expands in the guest shell, not here
virt-customize -a "$QCOW2" --no-network \
  --run-command 'echo "--- boot packages"; rpm -qa | grep -Ei "^(grub|shim|systemd-boot|systemd-ukify|kernel|dracut|grubby)" | sort' \
  --run-command 'echo "--- /etc/kernel/cmdline"; cat /etc/kernel/cmdline 2>/dev/null || echo none; echo "--- /etc/default/grub"; cat /etc/default/grub 2>/dev/null || echo none' \
  --run-command 'echo "--- /boot"; find /boot -maxdepth 4 2>/dev/null | head -60' \
  --run-command 'echo "--- BLS entries"; for f in /boot/loader/entries/*.conf /boot/efi/loader/entries/*.conf; do [ -f "$f" ] && { echo "$f"; cat "$f"; }; done; true' \
  --run-command 'echo "--- grub.cfg (linux lines)"; grep -nE "^[[:space:]]*linux|kernelopts|set .*cmdline" /boot/grub2/grub.cfg || true; echo "--- grubenv"; cat /boot/grub2/grubenv 2>/dev/null | grep -v "^#" || true' \
  --run-command 'echo "--- tdnf config"; rpm -q tdnf; ls -la /etc/tdnf /etc/tdnf/* 2>&1; grep -rvhE "^[[:space:]]*(#|$)" /etc/tdnf 2>/dev/null; env | grep -i proxy; true' \
  --run-command 'echo "--- repos"; grep -HE "^(\[|enabled|gpgcheck|repo_gpgcheck|gpgkey|baseurl)" /etc/yum.repos.d/*.repo || true'

# shellcheck disable=SC2016  # $u expands in the guest shell, not here
virt-customize -a "$QCOW2" \
  --run-command 'if grep -hE "^gpgcheck[[:space:]]*=[[:space:]]*0" /etc/yum.repos.d/*.repo; then echo "a repository has gpgcheck=0" >&2; exit 1; fi' \
  --run-command 'gpg --batch --import /etc/pki/rpm-gpg/MICROSOFT-RPM-GPG-KEY' \
  --run-command 'echo "--- makecache"; tdnf --releasever=3.0 makecache 2>&1 | tail -6; echo "--- cache tree"; find /var/cache/tdnf -type f -printf "%s %p\n" 2>/dev/null | head -20; echo "--- makecache without plugin"; tdnf --releasever=3.0 --disableplugin=tdnfrepogpgcheck makecache 2>&1 | tail -6; find /var/cache/tdnf -type f -printf "%s %p\n" 2>/dev/null | head -20; ls /var/log | grep -i tdnf; tail -20 /var/log/tdnf.log 2>/dev/null; true' \
  --run-command 'tdnf --releasever=3.0 install -y cloud-init cloud-utils-growpart qemu-guest-agent openssh-server sudo' \
  --run-command 'rpm -q cloud-init cloud-utils-growpart qemu-guest-agent openssh-server' \
  --run-command 'if rpm -q WALinuxAgent >/dev/null 2>&1; then tdnf --releasever=3.0 remove -y WALinuxAgent; fi' \
  --run-command 'for u in cloud-init-local cloud-init-main cloud-init-network cloud-init cloud-config cloud-final; do if [ -f /usr/lib/systemd/system/$u.service ]; then systemctl enable $u.service; fi; done' \
  --run-command 'systemctl enable sshd.service qemu-guest-agent.service' \
  --run-command 'grep -q "console=ttyS0" /boot/grub2/grub.cfg || sed -i -E "s/^([[:space:]]*linux[[:space:]].*[^ ])[[:space:]]*$/\\1 console=tty0 console=ttyS0,115200n8/" /boot/grub2/grub.cfg' \
  --run-command 'grep -qE "^[[:space:]]*linux[[:space:]].*console=ttyS0" /boot/grub2/grub.cfg' \
  --run-command 'grep -q "console=ttyS0" /etc/default/grub || sed -i -E "s/^GRUB_CMDLINE_LINUX=\"([^\"]*)\"/GRUB_CMDLINE_LINUX=\"\\1 console=tty0 console=ttyS0,115200n8\"/" /etc/default/grub' \
  --mkdir /etc/cloud/cloud.cfg.d \
  --copy-in "$HERE/config/99_oic-distro.cfg:/etc/cloud/cloud.cfg.d/" \
  --run-command 'rm -rf /var/cache/tdnf/* /var/cache/dnf/* /var/lib/waagent /tmp/* /var/tmp/*' \
  --selinux-relabel

echo "[customize] done"
