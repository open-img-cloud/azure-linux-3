<p align="center">
  <a href="https://openimages.cloud/images/azure-linux-3/">
    <img src="https://openimages.cloud/img/og/azure-linux-3.png" alt="Azure Linux 3 cloud image for OpenStack and Proxmox" width="720">
  </a>
</p>

<p align="center">
  <a href="https://openimages.cloud/images/azure-linux-3/"><img alt="Latest version" src="https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Fimages.openimages.cloud%2Fazure-linux-3%2Flatest%2FMANIFEST.json&query=%24.version&label=latest&color=2459c4&cacheSeconds=3600"></a>
  <a href="https://github.com/open-img-cloud/azure-linux-3/actions/workflows/release.yml"><img alt="Release" src="https://github.com/open-img-cloud/azure-linux-3/actions/workflows/release.yml/badge.svg"></a>
  <a href="https://openimages.cloud/verify/"><img alt="Signed with Sigstore cosign" src="https://img.shields.io/badge/signed-Sigstore%20cosign-2459c4"></a>
  <a href="https://openimages.cloud/quality/"><img alt="Boot-tested on OpenStack" src="https://img.shields.io/badge/boot--tested-OpenStack-2459c4"></a>
  <a href="LICENSE"><img alt="License MIT" src="https://img.shields.io/badge/license-MIT-555"></a>
</p>

<p align="center">
  <a href="https://openimages.cloud/images/azure-linux-3/"><b>Catalog page</b></a> ·
  <a href="https://images.openimages.cloud/azure-linux-3/latest/">Download</a> ·
  <a href="https://openimages.cloud/verify/">Verify</a> ·
  <a href="https://github.com/open-img-cloud/docs">Documentation</a> ·
  <a href="https://github.com/open-img-cloud/azure-linux-3/issues">Report an issue</a>
</p>

Azure Linux 3 cloud image (qcow2, UEFI) for **OpenStack** and **Proxmox**: Microsoft's official
`minimal-os` base disk (RPM-based, tdnf, kernel 6.6 LTS), verified, converted from VHDX and made
ready for both clouds with the same rules as every [openimages.cloud](https://openimages.cloud)
image, signed with Sigstore cosign and boot-tested on a real OpenStack before it becomes the
`latest/` version.

## At a glance

| | |
|---|---|
| **Upstream** | Azure Linux 3 `minimal-os` VHDX, OCI artifact `mcr.microsoft.com/azurelinux/3.0/image/minimal-os:<version>` on MCR, checked against its content digest (SHA-256) |
| **Default user** | `azurelinux`, SSH key only, passwordless `sudo` |
| **Firmware** | UEFI only (upstream disk is Hyper-V Gen2) |
| **Format** | qcow2, x86_64, root filesystem grown to the disk at first boot |
| **Version** | the upstream MCR tag, `3.0.<YYYYMMDD>`, e.g. `3.0.20261207` ([all versions](https://images.openimages.cloud/azure-linux-3/versions.json)) |
| **Support** | Azure Linux 3 is supported by Microsoft until mid-2027; Azure Linux 4 is its successor ([azure-linux-4](https://github.com/open-img-cloud/azure-linux-4)) |

## Quick start

```sh
# Latest version and its file name, from the signed manifest
M=https://images.openimages.cloud/azure-linux-3/latest/MANIFEST.json
V=$(curl -fsS $M | jq -r .version); F=$(curl -fsS $M | jq -r .filename)
curl -fLO https://images.openimages.cloud/azure-linux-3/$V/$F
```

<details>
<summary><b>OpenStack</b></summary>

```sh
openstack image create --disk-format qcow2 --container-format bare \
  --property hw_firmware_type=uefi --property hw_machine_type=q35 \
  --property os_distro=azurelinux --property os_version=3 \
  --property os_admin_user=azurelinux \
  --file "$F" "Azure Linux 3"
```

The full property set is on the
[catalog page](https://openimages.cloud/images/azure-linux-3/) and in
[`index.json`](https://images.openimages.cloud/index.json). To keep images up to date
automatically, use [oic-sync](https://github.com/open-img-cloud/oic-sync).

</details>

<details>
<summary><b>Proxmox VE</b></summary>

The commands to create a cloud-init template from this image are on the
[catalog page](https://openimages.cloud/images/azure-linux-3/). Use an OVMF (UEFI) VM with
an EFI disk.

</details>

<details>
<summary><b>Verify the signature</b></summary>

```sh
curl -fLO https://images.openimages.cloud/azure-linux-3/$V/$F.bundle
cosign verify-blob "$F" --bundle "$F.bundle" \
  --certificate-identity-regexp '^https://github.com/open-img-cloud/\.github/\.github/workflows/build-(libguestfs|dib|nix-flake|freebsd)-image\.yml@' \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
```

</details>

## What this image changes

The upstream image is built for Azure (Hyper-V, provisioned by the Azure agent). On top of it,
and nothing else:

- converts the VHDX to qcow2;
- installs `cloud-init`, `cloud-utils-growpart` and `qemu-guest-agent` when missing, and removes
  `WALinuxAgent` if present;
- sends the console to `ttyS0` as well, for the OpenStack console log;
- sets `azurelinux` as the cloud-init default user;
- adds the openimages.cloud cloud-init policy: config drive read first, then the metadata
  service; no root login, no SSH password;
- relabels the files for SELinux (enforcing upstream), cleans package caches and machine
  identity so every instance starts fresh.

Every release must pass the same [runtime contract](https://openimages.cloud/quality/) on
OpenStack: SSH with the injected key, cloud-init finished, DNS, hostname, root filesystem grown,
passwordless `sudo`, IPv6 address and egress.

## How releases happen

1. Every day at 06:43 UTC a watcher lists the MCR tags and opens a pull request that bumps
   [`VERSION`](VERSION) when a newer `3.0.<YYYYMMDD>` tag appears.
2. Merging it is all it takes: the release is tagged, built, signed, boot-tested and
   published, then `latest/` and the [catalog](https://openimages.cloud/images/) move to it.

This repository only holds what is specific to Azure Linux 3: [`VERSION`](VERSION),
[`build/customize.sh`](build/customize.sh), [`build/detect-upstream.sh`](build/detect-upstream.sh),
[`build/resolve-blob.sh`](build/resolve-blob.sh) (OCI artifact to blob URL + digest) and thin
workflows calling the shared pipeline in
[`open-img-cloud/.github`](https://github.com/open-img-cloud/.github).

## License

The build tooling in this repository is under the [MIT license](LICENSE), like Azure Linux
itself ([MIT](https://github.com/microsoft/azurelinux/blob/3.0/LICENSE)). The image keeps the
licensing terms of Azure Linux and of the packages it ships, each under its own license. Azure Linux is a trademark of
Microsoft; this project is not affiliated with Microsoft.
