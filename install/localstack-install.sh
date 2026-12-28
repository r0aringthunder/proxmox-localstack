#!/usr/bin/env bash
# Runs INSIDE the LXC container (pushed + executed by ct/localstack.sh).
# Installs Docker CE from Docker's official apt repo and deploys LocalStack via compose.
# License: MIT
set -Eeuo pipefail

export DEBIAN_FRONTEND=noninteractive
INSTALL_DIR=/opt/localstack

msg() { echo " → $*"; }
trap 'echo " ✘ install failed at line $LINENO" >&2' ERR

# shellcheck disable=SC1091
source /root/.localstack-install.env
: "${LS_IMAGE:=localstack/localstack:latest}"
: "${LS_BIND:=0.0.0.0}"
: "${LS_PERSISTENCE:=1}"
: "${LOCALSTACK_AUTH_TOKEN:=}"

msg "Updating OS and installing prerequisites"
apt-get update -qq
apt-get upgrade -y -qq
apt-get install -y -qq ca-certificates curl gnupg jq >/dev/null

msg "Adding Docker official apt repository"
# shellcheck disable=SC1091
. /etc/os-release
install -m 0755 -d /etc/apt/keyrings
curl -fsSL "https://download.docker.com/linux/${ID}/gpg" -o /etc/apt/keyrings/docker.asc
chmod a+r /etc/apt/keyrings/docker.asc
cat >/etc/apt/sources.list.d/docker.sources <<EOF
Types: deb
URIs: https://download.docker.com/linux/${ID}
Suites: ${VERSION_CODENAME}
Components: stable
Signed-By: /etc/apt/keyrings/docker.asc
EOF
apt-get update -qq
msg "Installing Docker Engine + Compose plugin"
apt-get install -y -qq docker-ce docker-ce-cli containerd.io docker-compose-plugin >/dev/null
systemctl enable --now docker >/dev/null 2>&1

# Docker must work inside the LXC before we go further; fail early with guidance.
if ! hw_out="$(docker run --rm hello-world 2>&1)"; then
  echo " ✘ Docker cannot run containers in this LXC." >&2
  echo "--- docker run output ---" >&2
  echo "$hw_out" | tail -n 15 >&2
  echo "--- docker.service status ---" >&2
  systemctl status docker --no-pager -n 15 2>&1 | tail -n 20 >&2 || true
  echo "--- docker info (storage driver / runtimes) ---" >&2
  docker info 2>&1 | grep -Ei 'storage driver|cgroup|runtimes|error' >&2 || true
  # Exit code 42 tells the host script this is the known runc-vs-AppArmor denial it can offer to fix.
  if grep -q 'ip_unprivileged_port_start' <<<"$hw_out"; then
    echo "Detected the runc/AppArmor sysctl denial (see docs/TROUBLESHOOTING.md)." >&2
    exit 42
  fi
  echo "Typical causes: unprivileged LXC without nesting/keyctl, or no overlay support." >&2
  echo "Try a privileged container, or see docs/TROUBLESHOOTING.md." >&2
  exit 1
fi
docker image rm hello-world >/dev/null 2>&1 || true

msg "Writing LocalStack configuration to ${INSTALL_DIR}"
install -d -m 0755 "$INSTALL_DIR" "$INSTALL_DIR/volume"

( umask 077
  cat >"$INSTALL_DIR/.env" <<EOF
# LocalStack runtime config. Contains your Auth Token: keep this file private (mode 600).
LOCALSTACK_IMAGE=${LS_IMAGE}
LOCALSTACK_BIND=${LS_BIND}
LOCALSTACK_AUTH_TOKEN=${LOCALSTACK_AUTH_TOKEN}
PERSISTENCE=${LS_PERSISTENCE}
DEBUG=0
EOF
)
chmod 600 "$INSTALL_DIR/.env"

cat >"$INSTALL_DIR/docker-compose.yml" <<'EOF'
services:
  localstack:
    container_name: localstack-main
    image: ${LOCALSTACK_IMAGE}
    restart: unless-stopped
    ports:
      - "${LOCALSTACK_BIND}:4566:4566"            # LocalStack gateway
      - "${LOCALSTACK_BIND}:4510-4559:4510-4559"  # external service ports
    environment:
      - LOCALSTACK_AUTH_TOKEN=${LOCALSTACK_AUTH_TOKEN:?run localstack-token to set it}
      - DEBUG=${DEBUG:-0}
      - PERSISTENCE=${PERSISTENCE:-0}
    volumes:
      - ./volume:/var/lib/localstack
      - /var/run/docker.sock:/var/run/docker.sock   # required for Lambda and other container-backed services
    healthcheck:
      test: ["CMD", "python3", "-c", "import urllib.request; urllib.request.urlopen('http://localhost:4566/_localstack/health', timeout=2)"]
      interval: 10s
      timeout: 5s
      retries: 20
      start_period: 20s
EOF

msg "Installing helper commands"
cat >/usr/local/bin/localstack-update <<'EOF'
#!/usr/bin/env bash
# Pull the latest (or currently pinned) LocalStack image and recreate the container.
set -euo pipefail
cd /opt/localstack
docker compose pull
docker compose up -d
docker image prune -f >/dev/null
echo "Updated. Health: $(curl -fsS http://localhost:4566/_localstack/health | jq -r '.version // "unknown"')"
EOF

cat >/usr/local/bin/localstack-token <<'EOF'
#!/usr/bin/env bash
# Set or replace the LocalStack Auth Token and (re)start LocalStack.
set -euo pipefail
read -rsp "LocalStack Auth Token: " tok; echo
[[ "$tok" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "Token has unexpected characters." >&2; exit 1; }
cd /opt/localstack
umask 077
if grep -q '^LOCALSTACK_AUTH_TOKEN=' .env; then
  sed -i "s|^LOCALSTACK_AUTH_TOKEN=.*|LOCALSTACK_AUTH_TOKEN=${tok}|" .env
else
  echo "LOCALSTACK_AUTH_TOKEN=${tok}" >>.env
fi
chmod 600 .env
docker compose up -d
echo "Token saved. Check: curl -s localhost:4566/_localstack/info | jq"
EOF
chmod +x /usr/local/bin/localstack-update /usr/local/bin/localstack-token

if [[ -n "$LOCALSTACK_AUTH_TOKEN" ]]; then
  msg "Pulling image and starting LocalStack"
  (cd "$INSTALL_DIR" && docker compose pull && docker compose up -d)
  msg "Waiting for LocalStack to become healthy (up to 3 min)"
  for _ in $(seq 1 36); do
    if curl -fsS http://localhost:4566/_localstack/health >/dev/null 2>&1; then
      info="$(curl -fsS http://localhost:4566/_localstack/info 2>/dev/null || true)"
      if jq -e '.is_license_activated == true' <<<"$info" >/dev/null 2>&1; then
        msg "LocalStack is up and license is activated"
      else
        echo " ! LocalStack is up but the license did not report as activated. Check your token (localstack-token)."
      fi
      break
    fi
    sleep 5
  done
else
  echo " ! No Auth Token supplied: LocalStack was NOT started. Run: localstack-token"
fi

cat >/etc/motd <<'EOF'

  LocalStack (Docker) — managed in /opt/localstack
    status : docker ps ; curl localhost:4566/_localstack/health
    update : localstack-update
    token  : localstack-token

EOF

apt-get autoremove -y -qq >/dev/null
apt-get clean
msg "Done"
