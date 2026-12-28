#!/usr/bin/env bash
# proxmox-localstack — guided LocalStack LXC installer for Proxmox VE
# License: MIT
#
# Run on the Proxmox VE *host* shell (as root):
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/r0aringthunder/proxmox-localstack/main/ct/localstack.sh)"
#
# Non-interactive: preset var_* variables and LS_YES=1 (see docs/CONFIGURATION.md).

set -Eeuo pipefail

# LS_REF pins the branch/tag/commit the install script is fetched from (default: main).
REPO_RAW="${LS_REPO_RAW:-https://raw.githubusercontent.com/r0aringthunder/proxmox-localstack/${LS_REF:-main}}"
APP="LocalStack"
TITLE="LocalStack for Proxmox VE"

# ---------- defaults (override by exporting var_* before running) ----------
var_ctid="${var_ctid:-}"
var_hostname="${var_hostname:-localstack}"
var_cpu="${var_cpu:-2}"
var_ram="${var_ram:-4096}"
var_swap="${var_swap:-512}"
var_disk="${var_disk:-20}"
var_bridge="${var_bridge:-vmbr0}"
var_ip="${var_ip:-dhcp}"            # dhcp or CIDR e.g. 192.168.1.50/24
var_gw="${var_gw:-}"                # required when var_ip is static
var_vlan="${var_vlan:-}"
var_dns="${var_dns:-}"
var_unprivileged="${var_unprivileged:-1}"
var_storage="${var_storage:-}"      # rootfs storage
var_template_storage="${var_template_storage:-}"
var_os_version="${var_os_version:-13}"   # Debian release; falls back to 12
var_image="${var_image:-localstack/localstack:latest}"
var_bind="${var_bind:-0.0.0.0}"     # host address LocalStack ports bind to inside the LXC
var_persistence="${var_persistence:-1}"
var_ssh_key_file="${var_ssh_key_file:-}"
var_apparmor_unconfined="${var_apparmor_unconfined:-ask}"   # ask | 1 | 0
LOCALSTACK_AUTH_TOKEN="${LOCALSTACK_AUTH_TOKEN:-}"
LS_YES="${LS_YES:-0}"

CTID=""
CREATED=0
TMPDIR_LS="$(mktemp -d)"

# ---------- output helpers ----------
RD=$'\e[31m'; GN=$'\e[32m'; YW=$'\e[33m'; BL=$'\e[34m'; CL=$'\e[0m'
msg_info() { echo -e " ${BL}…${CL} $1"; }
msg_ok()   { echo -e " ${GN}✔${CL} $1"; }
msg_warn() { echo -e " ${YW}!${CL} $1"; }
msg_err()  { echo -e " ${RD}✘${CL} $1" >&2; }
die()      { msg_err "$1"; exit 1; }

cleanup() {
  local rc=$?
  rm -rf "$TMPDIR_LS"
  if ((rc != 0 && CREATED == 1)); then
    msg_err "Install failed. Container $CTID was left in place for debugging."
    echo "   Inspect:  pct enter $CTID"
    echo "   Remove:   pct stop $CTID; pct destroy $CTID --purge"
  fi
}
trap cleanup EXIT

INTERACTIVE=0
[[ "$LS_YES" != "1" && -t 0 && -t 1 ]] && INTERACTIVE=1
# Evaluated once at startup: -t 1 is false inside $(...) command substitutions.
interactive() { [[ "$INTERACTIVE" == "1" ]]; }

# ---------- preflight ----------
preflight() {
  [[ $EUID -eq 0 ]] || die "Run as root on the Proxmox VE host."
  command -v pveversion >/dev/null 2>&1 || die "This must run on a Proxmox VE host (pveversion not found)."
  command -v pct >/dev/null 2>&1 || die "pct not found."
  local ver
  ver="$(pveversion | sed -n 's|^pve-manager/\([0-9]*\)\..*|\1|p')"
  [[ -n "$ver" && "$ver" -ge 8 ]] || die "Proxmox VE 8.x or newer required (found: $(pveversion))."
  if [[ "$(uname -m)" != "x86_64" && "$(uname -m)" != "aarch64" ]]; then
    die "Unsupported architecture $(uname -m)."
  fi
  command -v whiptail >/dev/null 2>&1 || { apt-get update -qq && apt-get install -y -qq whiptail; }
  msg_ok "Preflight passed ($(pveversion))"
}

# ---------- whiptail wrappers ----------
ask_input() { # title prompt default
  whiptail --backtitle "$TITLE" --title "$1" --inputbox "$2" 10 64 "$3" 3>&1 1>&2 2>&3
}
ask_yesno() { whiptail --backtitle "$TITLE" --title "$1" --yesno "$2" 12 66; }

pick_storage() { # content-type label -> echoes storage name
  local content="$1" label="$2"
  local -a names=() menu=()
  mapfile -t names < <(pvesm status -content "$content" 2>/dev/null | awk 'NR>1{print $1}')
  ((${#names[@]} > 0)) || die "No storage supports '$content'. Enable it under Datacenter → Storage."
  if ((${#names[@]} == 1)) || ! interactive; then echo "${names[0]}"; return; fi
  local n
  for n in "${names[@]}"; do menu+=("$n" ""); done
  whiptail --backtitle "$TITLE" --title "$label" --menu "Select storage:" 15 60 6 "${menu[@]}" 3>&1 1>&2 2>&3
}

# ---------- guided wizard ----------
wizard() {
  if ! interactive; then
    [[ -n "$LOCALSTACK_AUTH_TOKEN" ]] || msg_warn "No LOCALSTACK_AUTH_TOKEN set; LocalStack will be installed but not started."
    return
  fi

  whiptail --backtitle "$TITLE" --title "Welcome" --msgbox \
"This wizard creates a Debian LXC container running LocalStack (AWS emulator) in Docker.

You will need:
 • A LocalStack account and Auth Token (free plan is available):
   https://app.localstack.cloud
 • ~4 GB RAM and ~20 GB disk for the container

LocalStack for AWS now requires an Auth Token for current releases (since 2026-03-23)." 17 70

  # Auth token (never echoed, never written to shell history)
  if [[ -z "$LOCALSTACK_AUTH_TOKEN" ]]; then
    LOCALSTACK_AUTH_TOKEN="$(whiptail --backtitle "$TITLE" --title "LocalStack Auth Token" --passwordbox \
"Paste your LocalStack Auth Token.\nLeave empty to install now and add it later with 'localstack-token' inside the container." 11 68 3>&1 1>&2 2>&3)" || exit 1
  fi

  local mode
  mode="$(whiptail --backtitle "$TITLE" --title "Install mode" --menu "Choose a setup mode:" 14 64 3 \
    default  "Recommended settings (2 CPU / 4 GB / 20 GB, DHCP)" \
    advanced "Choose every setting" \
    cancel   "Exit" 3>&1 1>&2 2>&3)" || exit 1
  [[ "$mode" != "cancel" ]] || exit 0

  if [[ "$mode" == "advanced" ]]; then
    var_hostname="$(ask_input "Hostname" "Container hostname:" "$var_hostname")" || exit 1
    var_cpu="$(ask_input "CPU" "CPU cores:" "$var_cpu")" || exit 1
    var_ram="$(ask_input "RAM" "Memory in MiB (4096+ recommended for Lambda/RDS):" "$var_ram")" || exit 1
    var_disk="$(ask_input "Disk" "Disk size in GB:" "$var_disk")" || exit 1
    var_bridge="$(ask_input "Network" "Bridge:" "$var_bridge")" || exit 1
    var_vlan="$(ask_input "VLAN" "VLAN tag (blank for none):" "$var_vlan")" || exit 1
    var_ip="$(ask_input "IPv4" "'dhcp' or static address in CIDR (e.g. 192.168.1.50/24):" "$var_ip")" || exit 1
    if [[ "$var_ip" != "dhcp" ]]; then
      var_gw="$(ask_input "Gateway" "IPv4 gateway:" "$var_gw")" || exit 1
    fi
    var_dns="$(ask_input "DNS" "DNS server (blank = use host settings):" "$var_dns")" || exit 1
    if whiptail --backtitle "$TITLE" --title "Container type" --yesno \
"Unprivileged (recommended): safer; Docker works with nesting+keyctl.\n\nChoose YES for unprivileged, NO for privileged.\nUse privileged only if Docker fails to start in unprivileged mode (root in the container ≈ root on the host)." 13 70; then
      var_unprivileged=1
    else
      var_unprivileged=0
    fi
    var_image="$(ask_input "LocalStack image" "Docker image (pin a tag for reproducibility):" "$var_image")" || exit 1
    var_bind="$(ask_input "Listen address" "Address LocalStack ports bind to inside the LXC.\n0.0.0.0 = reachable on your LAN (no auth on port 4566!), 127.0.0.1 = local only:" "$var_bind")" || exit 1
    if ask_yesno "Persistence" "Enable LocalStack persistence (keeps state across restarts)?"; then var_persistence=1; else var_persistence=0; fi
    var_ssh_key_file="$(ask_input "SSH key" "Path to a public key file on this host to authorize for root (blank = none):" "$var_ssh_key_file")" || exit 1
  fi

  var_storage="${var_storage:-$(pick_storage rootdir "Container storage")}"
  var_template_storage="${var_template_storage:-$(pick_storage vztmpl "Template storage")}"
}

validate() {
  [[ "$var_cpu" =~ ^[0-9]+$ ]] || die "var_cpu must be a number"
  [[ "$var_ram" =~ ^[0-9]+$ ]] || die "var_ram must be a number (MiB)"
  [[ "$var_disk" =~ ^[0-9]+$ ]] || die "var_disk must be a number (GB)"
  [[ "$var_hostname" =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?$ ]] || die "Invalid hostname: $var_hostname"
  [[ "$var_image" =~ ^[a-zA-Z0-9._/:@-]+$ ]] || die "Invalid image reference: $var_image"
  [[ "$var_bind" =~ ^[0-9.]+$ ]] || die "Invalid bind address: $var_bind"
  [[ "$var_ip" == "dhcp" || -n "$var_gw" ]] || die "Static IP requires var_gw"
  [[ -z "$var_ssh_key_file" || -r "$var_ssh_key_file" ]] || die "SSH key file not readable: $var_ssh_key_file"
  # token is interpolated into a root-only env file: reject anything but a sane charset
  [[ -z "$LOCALSTACK_AUTH_TOKEN" || "$LOCALSTACK_AUTH_TOKEN" =~ ^[A-Za-z0-9._-]+$ ]] \
    || die "Auth token contains unexpected characters."
  var_storage="${var_storage:-$(pick_storage rootdir "Container storage")}"
  var_template_storage="${var_template_storage:-$(pick_storage vztmpl "Template storage")}"
  if [[ -z "$var_ctid" ]]; then var_ctid="$(pvesh get /cluster/nextid)"; fi
  [[ "$var_ctid" =~ ^[0-9]+$ ]] || die "Invalid container ID"
  if pct status "$var_ctid" >/dev/null 2>&1 || qm status "$var_ctid" >/dev/null 2>&1; then
    die "ID $var_ctid is already in use."
  fi
  CTID="$var_ctid"
}

confirm() {
  local tok="not set (container will not start until you add one)"
  [[ -n "$LOCALSTACK_AUTH_TOKEN" ]] && tok="provided"
  local summary
  summary="ID: $CTID   Host: $var_hostname
CPU: $var_cpu   RAM: ${var_ram} MiB   Disk: ${var_disk} GB
Storage: $var_storage (templates: $var_template_storage)
Network: $var_bridge  ${var_ip}${var_gw:+ gw $var_gw}${var_vlan:+ vlan $var_vlan}
Type: $([[ $var_unprivileged == 1 ]] && echo unprivileged || echo PRIVILEGED)   nesting+keyctl on
Image: $var_image
Listen: $var_bind   Persistence: $var_persistence
Auth token: $tok"
  if interactive; then
    whiptail --backtitle "$TITLE" --title "Confirm" --yesno "$summary\n\nCreate this container?" 20 70 || exit 0
  else
    echo "$summary"
  fi
}

# ---------- template ----------
ensure_template() {
  msg_info "Updating template list"
  pveam update >/dev/null 2>&1 || msg_warn "pveam update failed; using cached list"
  local tmpl
  tmpl="$(pveam available --section system | awk -v v="debian-${var_os_version}-standard" '$2 ~ v {print $2}' | sort -V | tail -1)"
  if [[ -z "$tmpl" ]]; then
    msg_warn "Debian $var_os_version template unavailable; falling back to Debian 12"
    tmpl="$(pveam available --section system | awk '$2 ~ /debian-12-standard/ {print $2}' | sort -V | tail -1)"
  fi
  [[ -n "$tmpl" ]] || die "No Debian template found via pveam."
  if ! pveam list "$var_template_storage" | awk '{print $1}' | grep -q "/${tmpl}\$"; then
    msg_info "Downloading $tmpl"
    pveam download "$var_template_storage" "$tmpl" >/dev/null
  fi
  TEMPLATE_REF="${var_template_storage}:vztmpl/${tmpl}"
  msg_ok "Template ready: $tmpl"
}

# ---------- create container ----------
create_container() {
  local net="name=eth0,bridge=${var_bridge},firewall=0"
  if [[ "$var_ip" == "dhcp" ]]; then net+=",ip=dhcp"; else net+=",ip=${var_ip},gw=${var_gw}"; fi
  [[ -z "$var_vlan" ]] || net+=",tag=${var_vlan}"

  local args=(
    "$CTID" "$TEMPLATE_REF"
    --hostname "$var_hostname"
    --cores "$var_cpu" --memory "$var_ram" --swap "$var_swap"
    --rootfs "${var_storage}:${var_disk}"
    --net0 "$net"
    --features "nesting=1,keyctl=1"
    --unprivileged "$var_unprivileged"
    --ostype debian
    --onboot 1
    --tags "localstack;aws;docker"
  )
  [[ -z "$var_dns" ]] || args+=(--nameserver "$var_dns")
  [[ -z "$var_ssh_key_file" ]] || args+=(--ssh-public-keys "$var_ssh_key_file")

  msg_info "Creating container $CTID"
  local out
  if ! out="$(pct create "${args[@]}" 2>&1)"; then
    # Older PVE releases (e.g. 8.2) cannot create Debian 13 containers: fall back to Debian 12.
    if grep -qi "unsupported debian version" <<<"$out" && [[ "$var_os_version" != "12" ]]; then
      msg_warn "This Proxmox version does not support Debian $var_os_version containers; using Debian 12"
      var_os_version=12
      ensure_template
      args[1]="$TEMPLATE_REF"
      pct create "${args[@]}" >/dev/null || die "pct create failed"
    else
      die "pct create failed: $out"
    fi
  fi
  CREATED=1
  msg_ok "Container created"

  msg_info "Starting container"
  pct start "$CTID"
  local i
  for i in $(seq 1 60); do
    if pct exec "$CTID" -- getent hosts deb.debian.org >/dev/null 2>&1; then break; fi
    sleep 2
    ((i == 60)) && die "Container has no network/DNS after 120s. Check bridge/VLAN/gateway."
  done
  msg_ok "Container is online"
}

# ---------- run installer inside container ----------
get_install_script() {
  local dest="$TMPDIR_LS/localstack-install.sh"
  local here
  here="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd || true)"
  if [[ -n "$here" && -r "$here/../install/localstack-install.sh" ]]; then
    cp "$here/../install/localstack-install.sh" "$dest"
  else
    # The unique query string bypasses GitHub's raw CDN cache so a fresh push is served immediately.
    curl -fsSL "$REPO_RAW/install/localstack-install.sh?cb=$(date +%s)" -o "$dest" \
      || die "Could not download install script from $REPO_RAW"
  fi
  echo "$dest"
}

wait_online() {
  local i
  for i in $(seq 1 60); do
    pct exec "$CTID" -- getent hosts deb.debian.org >/dev/null 2>&1 && return 0
    sleep 2
  done
  die "Container has no network/DNS after 120s."
}

# Decide whether to relax the container's AppArmor profile. Never done silently.
allow_apparmor_unconfined() {
  case "$var_apparmor_unconfined" in
    1|yes) return 0 ;;
    0|no)  return 1 ;;
  esac
  if interactive; then
    whiptail --backtitle "$TITLE" --title "Docker blocked by AppArmor" --yesno \
"Docker cannot start containers here: runc is denied by Proxmox's default LXC AppArmor profile (common on older PVE with new Docker).

Fix: set 'lxc.apparmor.profile: unconfined' on THIS container only.
Trade-off: AppArmor no longer confines processes in this container, so it is less isolated from the host.

Apply the fix and continue?" 18 72
    return $?
  fi
  msg_warn "Docker is blocked by AppArmor. Re-run with var_apparmor_unconfined=1 to allow the fix, or update Proxmox."
  return 1
}

run_install() {
  local script envf
  script="$(get_install_script)"
  envf="$TMPDIR_LS/install.env"
  ( umask 077
    {
      printf 'LS_IMAGE=%q\n' "$var_image"
      printf 'LS_BIND=%q\n' "$var_bind"
      printf 'LS_PERSISTENCE=%q\n' "$var_persistence"
      printf 'LOCALSTACK_AUTH_TOKEN=%q\n' "$LOCALSTACK_AUTH_TOKEN"
    } >"$envf" )
  pct push "$CTID" "$script" /root/localstack-install.sh --perms 0700
  pct push "$CTID" "$envf" /root/.localstack-install.env --perms 0600
  msg_info "Running installer in container (this takes a few minutes)"
  local rc=0
  pct exec "$CTID" -- env LANG=C.UTF-8 LC_ALL=C.UTF-8 bash /root/localstack-install.sh || rc=$?

  if ((rc == 42)); then
    # Known issue: runc >= 1.3 vs Proxmox's default LXC AppArmor profile (seen on PVE 8.2).
    if allow_apparmor_unconfined; then
      msg_info "Applying lxc.apparmor.profile: unconfined and restarting container"
      pct stop "$CTID"
      grep -q '^lxc.apparmor.profile:' "/etc/pve/lxc/${CTID}.conf" \
        || echo 'lxc.apparmor.profile: unconfined' >>"/etc/pve/lxc/${CTID}.conf"
      pct start "$CTID"
      wait_online
      rc=0
      pct exec "$CTID" -- env LANG=C.UTF-8 LC_ALL=C.UTF-8 bash /root/localstack-install.sh || rc=$?
    fi
  fi

  # Always remove the installer and its env file (it holds the Auth Token), even on failure.
  pct exec "$CTID" -- rm -f /root/localstack-install.sh /root/.localstack-install.env || true
  ((rc == 0)) || exit "$rc"
}

finish() {
  local ip
  ip="$(pct exec "$CTID" -- hostname -I 2>/dev/null | awk '{print $1}')"
  echo
  msg_ok "$APP is installed in container $CTID"
  echo "   Endpoint:   http://${ip:-<container-ip>}:4566"
  echo "   Health:     curl http://${ip:-<container-ip>}:4566/_localstack/health"
  echo "   Shell:      pct enter $CTID"
  echo "   Update:     pct exec $CTID -- localstack-update"
  [[ -n "$LOCALSTACK_AUTH_TOKEN" ]] || echo "   ${YW}Add your token:${CL} pct enter $CTID  →  localstack-token"
  echo
  echo "   Use with AWS CLI:  aws --endpoint-url=http://${ip:-<ip>}:4566 s3 ls"
}

main() {
  preflight
  wizard
  validate
  confirm
  ensure_template
  create_container
  run_install
  finish
}
main "$@"
