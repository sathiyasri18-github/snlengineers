# SnlEngineering Offline Deployment Package

Deploys the SnlEngineering stack (Web, API, Admin UI, SQL Server 2022, Redis) on a Linux server using Docker, with Caddy providing HTTPS (automatic Let's Encrypt certificates) and domain routing.

| Domain | Routed to |
|---|---|
| `snlengineers.com`, `www.snlengineers.com` | Web app |
| `api.snlengineers.com` | API |
| `admin.snlengineers.com` | Admin UI |

## Package Contents

| File | Purpose |
|---|---|
| `snl-images.tar` | Pre-built images: `snl-api`, `snl-web`, `snl-admin`, `redis:7-alpine`, `caddy:2-alpine` |
| `docker-compose.yml` | Container stack definition |
| `Caddyfile` | Caddy reverse proxy and SSL configuration |
| `.env.example` | Configuration template (copied to `.env` on first run) |
| `import-offline.sh` | Loads images, pulls SQL Server, and starts the stack |

If `snl-images.tar` is missing, generate it on the build machine (Windows, Docker Desktop running):

```powershell
powershell -ExecutionPolicy Bypass -File docker/export-offline.ps1
```

## Prerequisites

### Server

- **OS:** Ubuntu 24.04 LTS (other recent 64-bit Linux distributions should also work)
- **CPU architecture:** x86_64 / amd64 (SQL Server images are amd64 only)
- **CPU:** 2+ cores
- **RAM:** 4 GB minimum (SQL Server requires at least 2 GB for itself)
- **Disk:** 10 GB+ free (images ~2 GB, plus database and upload volumes)
- **Access:** a user with `sudo` rights

### Software

- **Docker Engine 23 or newer**
- **Docker Compose plugin v2** (`docker compose`, not the legacy `docker-compose`)

Check:

```bash
docker --version
docker compose version
```

Install on Ubuntu 24.04 if missing:

```bash
sudo apt-get update
sudo apt-get install -y ca-certificates curl
sudo install -m 0755 -d /etc/apt/keyrings
sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
sudo chmod a+r /etc/apt/keyrings/docker.asc
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo $VERSION_CODENAME) stable" \
  | sudo tee /etc/apt/sources.list.d/docker.list > /dev/null
sudo apt-get update
sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
sudo systemctl enable --now docker
```

Optional: `openssl` (preinstalled on Ubuntu) is used to generate a random `JWT_KEY` automatically.

### DNS

Before the first start, create DNS records at your domain registrar pointing to the server's **public IP**:

| Type | Name | Value |
|---|---|---|
| A | `@` (snlengineers.com) | `<server-public-ip>` |
| A | `www` | `<server-public-ip>` |
| A | `api` | `<server-public-ip>` |
| A | `admin` | `<server-public-ip>` |

Verify from the server (each should print the server's public IP):

```bash
getent ahostsv4 snlengineers.com www.snlengineers.com api.snlengineers.com admin.snlengineers.com
curl -s https://api.ipify.org
```

Caddy cannot obtain certificates until DNS resolves to this server. If you use Cloudflare, set the records to **DNS only** (grey cloud) for the first certificate issuance.

### Network

- **Internet access** is required during install and for certificates:
  - `mcr.microsoft.com`: the SQL Server image (~500 MB) is pulled online. All other images load from `snl-images.tar`.
  - Let's Encrypt (`acme-v02.api.letsencrypt.org`): Caddy issues and renews certificates.
- **Inbound public ports:** `80/tcp` (HTTP challenge and redirect to HTTPS), `443/tcp` (HTTPS), `443/udp` (HTTP/3). Also open these in any cloud firewall or security group.
- Web (5014), API (5224), Admin (4200), SQL Server (1433), and Redis (6379) are bound to `127.0.0.1` only and are not reachable from outside.
- `START_CADDY=false` is the default. The installer does not bind ports 80 or 443, does not stop or reload the existing web application, and does not change its configuration.
- SnlEngineering listens only on `127.0.0.1` ports 5014, 5224, 4200, 1433, and 6379. If one of those ports is already taken, the installer stops and asks you to pick another port.

If UFW is enabled (the installer does this automatically):

```bash
sudo ufw allow 80/tcp
sudo ufw allow 443/tcp
sudo ufw allow 443/udp
```

## Installation

1. Copy this folder to the server:

   ```bash
   scp -r offline-package user@<server-ip>:/opt/snlengineers
   ```

2. (Optional) Pre-create `.env` to set your own values before the first start:

   ```bash
   cd /opt/snlengineers
   cp .env.example .env
   nano .env
   ```

   - `WEB_DOMAIN`, `API_DOMAIN`, `ADMIN_DOMAIN`: the domains Caddy serves (`www.` is added to `WEB_DOMAIN` automatically).
   - `ACME_EMAIL`: email for Let's Encrypt expiry notices.
   - `MSSQL_SA_PASSWORD`: at least 8 characters with uppercase, lowercase, digit, and symbol. Change it before the first start; the database keeps the password it was created with.
   - `JWT_KEY`: long random secret (auto-generated if left as the placeholder).
   - `API_PUBLIC_URL`: public URL used for media links.

3. Run the installer:

   ```bash
   cd /opt/snlengineers
   sudo bash import-offline.sh
   ```

4. Open:

   - Web app: `https://snlengineers.com`
   - API: `https://api.snlengineers.com/swagger`
   - Admin UI: `https://admin.snlengineers.com`

   Certificates are issued within a minute or so of startup; watch with `docker logs -f snl-caddy`.

The Admin UI is built to call `https://api.snlengineers.com/api`. If you change `API_DOMAIN`, also update `admin/snlengineering-admin/src/environments/environment.prod.ts` and the API's CORS origins in `src/TNCOA.Api/Program.cs`, then re-export the images.

### Another web application already uses ports 80/443

Leave that application running. Keep `START_CADDY=false` in `.env`. The installer starts only the SnlEngineering containers and removes a leftover `snl-caddy` container if one exists. It does not stop Nginx, Apache, or any other container.

```bash
docker rm -f snl-caddy
docker compose -f docker-compose.yml up -d --no-build sqlserver redis api web admin
```

The stack then listens only on the server itself:

| Domain | Forward to |
|---|---|
| `snlengineers.com`, `www.snlengineers.com` | `http://127.0.0.1:5014` |
| `api.snlengineers.com` | `http://127.0.0.1:5224` |
| `admin.snlengineers.com` | `http://127.0.0.1:4200` |

If the existing server is Nginx, add `nginx-snlengineers.conf` as a **separate** site file. Do not edit the existing application's server block. Use `certbot certonly` so Certbot does not rewrite other sites, run `nginx -t`, and reload only if the test passes. The web app needs WebSocket headers (`Upgrade` / `Connection`) because it uses Blazor Server.

## Management

```bash
docker compose -f docker-compose.yml ps        # status
docker compose -f docker-compose.yml logs -f   # logs
docker compose -f docker-compose.yml down      # stop (data is kept in volumes)
docker compose -f docker-compose.yml up -d     # start again
```

## Troubleshooting

- **`$'\r': command not found`**: the script has Windows line endings. Fix with `sed -i 's/\r$//' import-offline.sh`.
- **SQL Server container keeps restarting**: usually too little RAM (< 2 GB available) or a weak `MSSQL_SA_PASSWORD`. Check `docker logs snl-sqlserver`.
- **`docker pull` fails for SQL Server**: the server cannot reach `mcr.microsoft.com`; check DNS, proxy, and firewall settings.
- **Browser shows a certificate error or Caddy logs `challenge failed`**: DNS does not point to this server yet, or ports 80/443 are blocked by a firewall or security group. Fix it, then `docker restart snl-caddy`. Repeated failures can hit Let's Encrypt rate limits, so check DNS first.
- **`bind: address already in use` for port 80/443**: another web server is running. Leave it running and start SnlEngineering without Caddy, then forward the domains to ports 5014, 5224, and 4200 as described above.
- **Caddyfile changes**: after editing, apply with `docker compose -f docker-compose.yml restart caddy`.
