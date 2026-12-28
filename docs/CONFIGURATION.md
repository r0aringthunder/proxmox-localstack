# Configuration

Every wizard question can be preset with an environment variable, which makes the
installer scriptable. Set `LS_YES=1` to skip all prompts.

| Variable | Default | Meaning |
|---|---|---|
| `LOCALSTACK_AUTH_TOKEN` | *(prompted)* | Your LocalStack Auth Token. Required to start current releases. |
| `var_ctid` | next free ID | Container ID |
| `var_hostname` | `localstack` | Hostname |
| `var_cpu` / `var_ram` / `var_disk` | `2` / `4096` MiB / `20` GB | Resources |
| `var_bridge`, `var_vlan` | `vmbr0`, none | Network |
| `var_ip`, `var_gw` | `dhcp` | Static CIDR + gateway |
| `var_unprivileged` | `1` | `0` for privileged |
| `var_image` | `localstack/localstack:latest` | Pin a tag for reproducibility |
| `var_bind` | `0.0.0.0` | Address ports bind to inside the LXC (`127.0.0.1` = local only) |
| `var_persistence` | `1` | LocalStack persistence |
| `var_storage`, `var_template_storage` | auto/prompt | Proxmox storages |
| `var_ssh_key_file` | none | Public key file to authorize for root |

Unattended example (run on the PVE host; pass the token via a file, not the command line):

```bash
export LOCALSTACK_AUTH_TOKEN="$(cat /root/.ls-token)"
LS_YES=1 var_ram=8192 var_ip=192.168.1.50/24 var_gw=192.168.1.1 bash ct/localstack.sh
```
