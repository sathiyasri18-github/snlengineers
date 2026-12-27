#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# SnlEngineering Offline Image Importer & Launcher for Linux (Ubuntu 24.04)
# Usage: sudo bash import-offline.sh
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TAR_FILE="${SCRIPT_DIR}/snl-images.tar"
MSSQL_IMAGE="mcr.microsoft.com/mssql/server:2022-latest"
COMPOSE_FILE="${SCRIPT_DIR}/docker-compose.yml"
ENV_FILE="${SCRIPT_DIR}/.env"
ENV_EXAMPLE="${SCRIPT_DIR}/.env.example"

echo "============================================================"
echo "  SnlEngineering Offline Container Importer"
echo "============================================================"

if ! command -v docker >/dev/null 2>&1; then
  echo "Error: Docker is not installed on this server."
  echo "Install Docker Engine first, then re-run this script."
  exit 1
fi

if ! docker compose version >/dev/null 2>&1; then
  echo "Error: Docker Compose plugin is not installed."
  exit 1
fi

if [[ ! -f "${TAR_FILE}" ]]; then
  echo "Error: Image archive not found at ${TAR_FILE}"
  exit 1
fi

echo "[1/4] Loading offline app & Redis images from ${TAR_FILE}..."
docker load -i "${TAR_FILE}"

echo "[2/4] Pulling SQL Server image online (${MSSQL_IMAGE})..."
docker pull "${MSSQL_IMAGE}"

echo "[3/4] Preparing .env configuration..."
if [[ ! -f "${ENV_FILE}" ]]; then
  cp "${ENV_EXAMPLE}" "${ENV_FILE}"
  if command -v openssl >/dev/null 2>&1; then
    GENERATED_JWT="$(openssl rand -hex 32)"
    sed -i "s|CHANGE_ME_TO_A_LONG_RANDOM_SECRET_KEY_64_CHARS|${GENERATED_JWT}|g" "${ENV_FILE}"
  fi
  echo "  Created ${ENV_FILE}. Edit it if you need custom passwords, ports, or API_PUBLIC_URL."
else
  echo "  Using existing ${ENV_FILE}."
fi

# Windows copies leave CR characters, which bash treats as commands when sourcing .env.
sed -i 's/\r$//' "${ENV_FILE}"
if [[ -f "${ENV_EXAMPLE}" ]]; then
  sed -i 's/\r$//' "${ENV_EXAMPLE}"
fi

set -a
# shellcheck disable=SC1090
source "${ENV_FILE}"
set +a

WEB_DOMAIN="${WEB_DOMAIN:-snlengineers.com}"
API_DOMAIN="${API_DOMAIN:-api.snlengineers.com}"
ADMIN_DOMAIN="${ADMIN_DOMAIN:-admin.snlengineers.com}"

HOST_IP="$(hostname -I | awk '{print $1}')"
HOST_IP="${HOST_IP:-localhost}"

# Caddy needs DNS pointing here to obtain Let's Encrypt certificates.
if command -v getent >/dev/null 2>&1; then
  PUBLIC_IP="$(curl -fsS --max-time 5 https://api.ipify.org 2>/dev/null || true)"
  for d in "${WEB_DOMAIN}" "www.${WEB_DOMAIN}" "${API_DOMAIN}" "${ADMIN_DOMAIN}"; do
    RESOLVED="$(getent ahostsv4 "${d}" | awk 'NR==1{print $1}' || true)"
    if [[ -z "${RESOLVED}" ]]; then
      echo "  Warning: ${d} does not resolve. Create an A record pointing to this server."
    elif [[ -n "${PUBLIC_IP}" && "${RESOLVED}" != "${PUBLIC_IP}" ]]; then
      echo "  Warning: ${d} resolves to ${RESOLVED}, but this server's public IP is ${PUBLIC_IP}."
    fi
  done
fi

START_CADDY="${START_CADDY:-false}"
WEB_PORT="${WEB_PORT:-5014}"
API_PORT="${API_PORT:-5224}"
ADMIN_PORT="${ADMIN_PORT:-4200}"
SQL_PORT="${SQL_PORT:-1433}"
REDIS_PORT="${REDIS_PORT:-6379}"

port_in_use() {
  local port="$1"
  if command -v ss >/dev/null 2>&1; then
    ss -tln | awk '{print $4}' | grep -Eq "[:.]${port}$"
  else
    return 1
  fi
}

# Never touch the existing website: do not stop it, reload it, or bind 80/443
# unless Caddy was explicitly requested and those ports are free.
USE_CADDY=false
case "${START_CADDY}" in
  true|yes|1)
    if port_in_use 80 || port_in_use 443; then
      echo "Error: START_CADDY=true, but port 80 or 443 is already in use."
      echo "Leaving the existing web application running. Set START_CADDY=false in .env."
      exit 1
    fi
    USE_CADDY=true
    ;;
  *)
    echo "  START_CADDY=false: ports 80/443 stay with the existing web application."
    ;;
esac

for pair in "web:${WEB_PORT}" "api:${API_PORT}" "admin:${ADMIN_PORT}" "sql:${SQL_PORT}" "redis:${REDIS_PORT}"; do
  name="${pair%%:*}"
  port="${pair##*:}"
  if port_in_use "${port}"; then
    owner="$(docker ps --format '{{.Names}} {{.Ports}}' | grep -E "127.0.0.1:${port}->|0.0.0.0:${port}->" || true)"
    if [[ "${owner}" != snl-* ]]; then
      echo "Error: localhost port ${port} (${name}) is already used by another application."
      echo "Change ${name^^}_PORT in .env to a free port, then run this script again."
      exit 1
    fi
  fi
done

echo "[4/4] Starting containers (--no-build)..."
# Remove only a leftover SnlEngineering Caddy container. Other containers are left running.
docker rm -f snl-caddy >/dev/null 2>&1 || true
if [[ "${USE_CADDY}" == "true" ]]; then
  docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" --profile caddy up -d --no-build
else
  docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" up -d --no-build
fi

echo ""
echo "============================================================"
if [[ "${USE_CADDY}" == "true" ]]; then
  echo "  SnlEngineering is running behind Caddy (HTTPS)!"
  echo "============================================================"
  echo "  Web App  : https://${WEB_DOMAIN}"
  echo "  API      : https://${API_DOMAIN}/swagger"
  echo "  Admin UI : https://${ADMIN_DOMAIN}"
  echo ""
  echo "  Certificates are issued automatically on first request;"
  echo "  check progress with: docker logs -f snl-caddy"
else
  echo "  SnlEngineering is running on localhost (Caddy skipped)."
  echo "============================================================"
  echo "  Point the existing web server at:"
  echo "    ${WEB_DOMAIN}        -> http://127.0.0.1:${WEB_PORT}"
  echo "    www.${WEB_DOMAIN}    -> http://127.0.0.1:${WEB_PORT}"
  echo "    ${API_DOMAIN}        -> http://127.0.0.1:${API_PORT}"
  echo "    ${ADMIN_DOMAIN}      -> http://127.0.0.1:${ADMIN_PORT}"
  echo ""
  echo "  Nginx example: ${SCRIPT_DIR}/nginx-snlengineers.conf"
fi
echo ""
echo "  Useful commands:"
echo "    Status : docker compose -f docker-compose.yml ps"
echo "    Logs   : docker compose -f docker-compose.yml logs -f"
echo "    Stop   : docker compose -f docker-compose.yml down"
echo "============================================================"
