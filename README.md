# proxmox-localstack

A guided, one-command installer that creates a Debian LXC on **Proxmox VE** running
**[LocalStack](https://localstack.cloud)** (local AWS emulator) in Docker.

There is no LocalStack script in the community Proxmox helper-scripts collection, so this
repo provides one in the same spirit: a whiptail wizard on the PVE host, then an automated
install inside the container.

> **Important:** since 23 Mar 2026 current LocalStack for AWS releases require a free
> account and an **Auth Token** ([details](https://blog.localstack.cloud/localstack-single-image-next-steps/)).
> Get one at <https://app.localstack.cloud>. The installer asks for it with a hidden prompt.

## Install

On the Proxmox VE host shell (as root; PVE 8.x or newer):

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/r0aringthunder/proxmox-localstack/main/ct/localstack.sh)"
```

The wizard offers **Default** (2 CPU / 4 GB / 20 GB, DHCP) or **Advanced** (hostname,
resources, bridge/VLAN, static IP, DNS, privileged vs unprivileged, image tag, listen
address, persistence, SSH key). It then downloads a Debian template, creates the LXC with
`nesting=1,keyctl=1`, installs Docker CE from Docker's official repo, deploys LocalStack
with Docker Compose, and verifies health and license activation.

## Connect to it

LocalStack's dashboard and Resource Browser are not served by the container. They run in your
browser at <https://app.localstack.cloud> (sign in with the account your Auth Token came from).
By default that site looks for LocalStack at `localhost.localstack.cloud:4566`, which is your own
machine, so for a LocalStack running on a Proxmox box, forward the port with an SSH tunnel
(run on your PC; keep it open):

```bash
ssh -N -L 4566:<container-ip>:4566 root@<proxmox-host-ip>
```

Then open the web app: your instance should appear under the default address. LocalStack's docs
also describe an Instance Bookmark with a local proxy for remote instances
([instance management](https://docs.localstack.cloud/aws/connecting/console/instance-management/)).
The tunnel approach is the same idea; it has not been tested against every setup.

Check from a PC without installing anything extra:

```powershell
# Windows PowerShell
Invoke-RestMethod http://<container-ip>:4566/_localstack/info
```

```bash
# Linux / macOS (jq optional)
curl -s http://<container-ip>:4566/_localstack/info
```

`is_license_activated` should be `true`. AWS CLI and SDKs can talk to
`http://<container-ip>:4566` directly over your LAN; no tunnel needed.

## After install

```bash
curl http://<container-ip>:4566/_localstack/health
aws --endpoint-url=http://<container-ip>:4566 s3 mb s3://demo
pct exec <CTID> -- localstack-update     # pull newest image
pct enter <CTID> && localstack-token     # set/replace the Auth Token
```

Config lives in `/opt/localstack` (`.env` is mode 600 and holds your token).

## Security notes

- LocalStack has **no authentication**. The default listens on all container interfaces; use
  `var_bind=127.0.0.1` or the Proxmox firewall if the LAN is not trusted.
- The Docker socket is mounted into LocalStack (needed for Lambda etc.), which gives it
  control of the container's Docker daemon.
- The token is passed through a mode-600 file, never on a command line.

## Docs

[Configuration & unattended installs](docs/CONFIGURATION.md) · [Troubleshooting](docs/TROUBLESHOOTING.md)

## Status

Verified end to end on Proxmox VE 8.2.2 (kernel 6.8.4-2-pve), which uses the Debian 12
fallback and the AppArmor workaround described in [Troubleshooting](docs/TROUBLESHOOTING.md).
Other versions are untested; please open issues with your PVE version and `pct config <CTID>`
output. MIT licensed.
