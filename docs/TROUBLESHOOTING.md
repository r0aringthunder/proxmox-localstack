# Troubleshooting

**`open sysctl net.ipv4.ip_unprivileged_port_start file: reopen fd 8: permission denied`.**
Newer `runc` (shipped with current Docker) is denied by Proxmox's default LXC AppArmor profile.
Seen on PVE 8.2.2 / kernel 6.8.4-2-pve. The installer detects this and asks before applying
`lxc.apparmor.profile: unconfined` to that one container (preset with `var_apparmor_unconfined=1`,
or refuse with `0`). Trade-off: AppArmor stops confining that container. Updating Proxmox
(`apt update && apt dist-upgrade`) may remove the need for it; this is unverified.

**Docker fails to start containers inside the LXC.** The installer needs `nesting=1,keyctl=1`
(set automatically). If an unprivileged LXC still fails (some kernel/runc combinations
reject sysctl writes), recreate it as privileged (`var_unprivileged=0`). A privileged
container's root is effectively host root, so only do this on a trusted network.
You may also need the `overlay` module on the host: `echo overlay >> /etc/modules-load.d/modules.conf && modprobe overlay`.

**`is_license_activated` is false / container exits.** Token is missing or wrong. Run
`localstack-token` inside the container. Verify: `curl -s localhost:4566/_localstack/info | jq`.

**Lambda or other container-backed services fail.** They need the Docker socket (mounted
by default) and enough RAM; raise `var_ram`.

**Port 4566 reachable by anyone on the LAN.** LocalStack has no authentication. Use
`var_bind=127.0.0.1` with an SSH tunnel or reverse proxy, or restrict via the Proxmox firewall.

**Pin an older release.** Set `var_image` to a tag, e.g. `localstack/localstack:4.12`
(LocalStack's announcement describes older tags as pinnable; confirm the tag exists on
Docker Hub before relying on it).
