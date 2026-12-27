#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# SnlEngineering One-Click Container Installer for Ubuntu 24.04 LTS
# Usage: sudo bash docker/install-ubuntu24.sh
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${SCRIPT_DIR}/.env"
ENV_EXAMPLE="${SCRIPT_DIR}/.env.example"
COMPOSE_FILE="${SCRIPT_DIR}/docker-compose.yml"

echo "============================================================"
echo "  SnlEngineering One-Click Container Installer (Ubuntu 24.04)"
echo "============================================================"

# 1. Require root / sudo
if [[ "${EUID}" -ne 0 ]]; then
  echo "Please run as root or with sudo:"
  echo "  sudo bash docker/install-ubuntu24.sh"
  exit 1
fi

# 2. Check OS version
if [[ -f /etc/os-release ]]; then
  # shellcheck disable=SC1091
  source /etc/os-release
  echo "[1/5] Detected OS: ${PRETTY_NAME:-Unknown}"
  if [[ "${ID:-}" != "ubuntu" || "${VERSION_ID:-}" != "24.04" ]]; then
    echo "Warning: This script is tailored for Ubuntu 24.04 LTS. Continuing anyway..."
  fi
fi

# 3. Install Docker Engine & Docker Compose plugin if missing
if ! command -v docker >/dev/null 2>&1 || ! docker compose version >/dev/null 2>&1; then
  echo "[2/5] Installing Docker Engine & Docker Compose plugin..."
  apt-get update -y
  apt-get install -y ca-certificates curl gnupg lsb-release openssl

  install -m 0755 -d /etc/apt/keyrings
  if [[ ! -f /etc/apt/keyrings/docker.asc ]]; then
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
    chmod a+r /etc/apt/keyrings/docker.asc
  fi

  CODENAME="${VERSION_CODENAME:-noble}"
  echo \
    "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu \
    ${CODENAME} stable" > /etc/apt/sources.list.d/docker.list

  apt-get update -y
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  systemctl enable --now docker

  if [[ -n "${SUDO_USER:-}" ]]; then
    usermod -aG docker "${SUDO_USER}" || true
  fi
else
  echo "[2/5] Docker & Docker Compose already installed: $(docker --version)"
  systemctl enable --now docker
fi

# 4. Prepare .env file
echo "[3/5] Configuring environment..."
if [[ ! -f "${ENV_FILE}" ]]; then
  cp "${ENV_EXAMPLE}" "${ENV_FILE}"
  GENERATED_JWT="$(openssl rand -hex 32)"
  sed -i "s|CHANGE_ME_TO_A_LONG_RANDOM_SECRET_KEY_64_CHARS|${GENERATED_JWT}|g" "${ENV_FILE}"
  echo "  Created ${ENV_FILE} with a generated JWT_KEY."
  echo "  Review ${ENV_FILE} to customize passwords, ports, and API_PUBLIC_URL."
else
  echo "  Using existing ${ENV_FILE}."
fi

# Load ports for summary / firewall
set -a
# shellcheck disable=SC1090
source "${ENV_FILE}"
set +a

WEB_DOMAIN="${WEB_DOMAIN:-snlengineers.com}"
API_DOMAIN="${API_DOMAIN:-api.snlengineers.com}"
ADMIN_DOMAIN="${ADMIN_DOMAIN:-admin.snlengineers.com}"

# 5. Do not change firewall rules for 80/443; the existing website already uses them.
echo "[4/5] Leaving ports 80/443 and the existing web application unchanged."

# 6. Build and launch containers without binding public web ports.
echo "[5/5] Building and starting SnlEngineering container stack..."
START_CADDY="${START_CADDY:-false}"
docker rm -f snl-caddy >/dev/null 2>&1 || true
if [[ "${START_CADDY}" == "true" ]] && command -v ss >/dev/null 2>&1 && ! ss -tln | awk '{print $4}' | grep -Eq '[:.]80$|[:.]443$'; then
  docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" --profile caddy up -d --build
  echo ""
  echo "============================================================"
  echo "  SnlEngineering is up and running behind Caddy (HTTPS)!"
  echo "============================================================"
  echo "  Web App  : https://${WEB_DOMAIN}"
  echo "  API      : https://${API_DOMAIN}/swagger"
  echo "  Admin UI : https://${ADMIN_DOMAIN}"
  echo "  Certificates: docker logs -f snl-caddy"
  echo ""
else
  if [[ "${START_CADDY}" == "true" ]]; then
    echo "  Port 80 or 443 is in use. Caddy will not be started."
  fi
  docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" up -d --build
  echo ""
  echo "============================================================"
  echo "  SnlEngineering is running on localhost. Existing site unchanged."
  echo "============================================================"
  echo "  ${WEB_DOMAIN}     -> http://127.0.0.1:${WEB_PORT:-5014}"
  echo "  ${API_DOMAIN}     -> http://127.0.0.1:${API_PORT:-5224}"
  echo "  ${ADMIN_DOMAIN}   -> http://127.0.0.1:${ADMIN_PORT:-4200}"
  echo "  Nginx example: ${SCRIPT_DIR}/nginx-snlengineers.conf"
  echo ""
fi
echo "  Useful commands:"
echo "    View logs : docker compose -f docker/docker-compose.yml logs -f"
echo "    Status    : docker compose -f docker/docker-compose.yml ps"
echo "    Stop      : docker compose -f docker/docker-compose.yml down"
echo "    Rebuild   : docker compose -f docker/docker-compose.yml up -d --build"
echo "============================================================"
