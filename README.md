# Production-ready VPS stack

[![Build and deploy](https://github.com/kwaark/vps-production-stack/actions/workflows/deploy.yml/badge.svg)](https://github.com/kwaark/vps-production-stack/actions/workflows/deploy.yml)

Everything a small web app needs to run in production on a single Linux server, with Docker Compose:

- **NGINX** reverse proxy with HTTPS, HTTP→HTTPS redirect, HSTS, security headers and rate limiting
- **Let's Encrypt** certificates issued once by a script and renewed automatically
- **Monitoring**: Prometheus (app, host and container metrics), an external HTTPS probe that also tracks certificate expiry, and alert rules with unit tests
- **Centralized logs**: every container's logs in Loki, collected by Grafana Alloy
- **Grafana** at `/grafana/`, with data sources and a dashboard provisioned as code
- **CI/CD** with GitHub Actions: tests and config validation on every change, image pushed to GHCR, deploy over SSH with **automatic rollback** if the new version is unhealthy
- **Backups** of Grafana data, certificates and configuration, with retention and optional copy to S3

The app in `app/` is a small FastAPI service that exposes `/health` and Prometheus metrics. It stands in for your application: replace it and the rest of the stack stays the same.

## Architecture

```mermaid
flowchart LR
    user([Visitor]) -->|HTTPS 443| nginx
    user -.->|HTTP 80: redirect / ACME| nginx

    subgraph edge [edge network]
        nginx[NGINX<br/>TLS, headers, rate limit]
        certbot[Certbot<br/>renews every 12h]
        app[App<br/>FastAPI]
        grafana[Grafana<br/>/grafana/]
    end

    subgraph monitoring ["monitoring network (internal only)"]
        prometheus[Prometheus<br/>+ alert rules]
        loki[Loki]
        alloy[Alloy]
        node[node-exporter]
        cadvisor[cAdvisor]
        blackbox[Blackbox exporter]
    end

    nginx --> app
    nginx --> grafana
    certbot -. webroot challenge .- nginx
    prometheus -->|scrape| app & node & cadvisor & blackbox
    blackbox -->|probe https://DOMAIN/health| nginx
    alloy -->|container logs| loki
    grafana --> prometheus & loki
```

Only NGINX publishes ports. Prometheus, Loki and the exporters sit on an `internal` Docker network with no route to the outside, and the app's `/metrics` endpoint is blocked at NGINX.

## Repository layout

```
├── app/                        sample service (FastAPI) + Dockerfile + tests
├── nginx/templates/            NGINX config template (DOMAIN filled in at start)
├── monitoring/
│   ├── prometheus/             scrape config, alert rules, alert unit tests
│   ├── loki/                   single-node Loki, 7-day retention
│   ├── alloy/                  container log collection
│   ├── blackbox/               HTTPS probe module
│   └── grafana/                provisioned data sources + dashboard
├── scripts/
│   ├── init-letsencrypt.sh     first certificate
│   ├── deploy.sh               deploy a tag, health-check, roll back on failure
│   └── backup.sh               backups with retention (+ optional S3)
├── .github/workflows/          CI and build/deploy pipelines
├── docker-compose.yml
└── .env.example
```

## Running it on a server

Requirements: a Linux server with Docker Engine and the Compose plugin, ports 80 and 443 open, and a domain whose DNS points at the server.

```bash
git clone https://github.com/kwaark/vps-production-stack.git /opt/vps-stack
cd /opt/vps-stack
cp .env.example .env            # set DOMAIN, LETSENCRYPT_EMAIL, GRAFANA_ADMIN_PASSWORD
docker compose build app        # or pull the image CI published
./scripts/init-letsencrypt.sh   # add --staging the first time to test safely
docker compose up -d
```

Then open `https://<your-domain>/` for the app and `https://<your-domain>/grafana/` for the dashboard.

Shortcuts are in the [`Makefile`](Makefile): `make ps`, `make logs s=nginx`, `make backup`, `make deploy tag=<sha>`.

## How certificates work

NGINX will not start without a certificate, and Let's Encrypt needs NGINX running to answer the HTTP-01 challenge. [`init-letsencrypt.sh`](scripts/init-letsencrypt.sh) breaks that loop: it creates a one-day self-signed certificate, starts NGINX, swaps in the real certificate and reloads NGINX.

After that, the `certbot` container runs `certbot renew` every 12 hours and NGINX reloads every 6 hours to pick up renewed files. If renewal ever stops working, the `CertificateExpiringSoon` alert fires 14 days before expiry, measured from the outside by the blackbox probe.

## Monitoring and alerts

The **VPS production stack** dashboard is provisioned automatically and is Grafana's home page:

- site up/down, probe latency and days left on the TLS certificate
- requests per second, p50/p95/p99 latency and 5xx ratio for the app
- host CPU, memory and disk
- CPU and memory per container
- container logs, filterable by service, with a search box

Alert rules ([`alerts.yml`](monitoring/prometheus/alerts.yml)):

| Alert                     | Fires when                                    |
|---------------------------|-----------------------------------------------|
| `TargetDown`              | a scrape target is down for 2 minutes         |
| `SiteUnreachable`         | the public HTTPS probe fails for 2 minutes    |
| `AppHighErrorRate`        | more than 5% of requests return 5xx for 5 min |
| `AppSlowResponses`        | p95 latency above 500 ms for 10 minutes       |
| `CertificateExpiringSoon` | certificate expires in less than 14 days      |
| `HostHighCpu`             | CPU above 90% for 10 minutes                  |
| `HostLowMemory`           | less than 10% memory available                |
| `HostDiskFillingUp`       | less than 15% free space on `/`               |

The rules have unit tests ([`alerts.test.yml`](monitoring/prometheus/alerts.test.yml)) that CI runs with `promtool test rules`, so a broken expression fails the build instead of silently never firing.

## CI/CD

**On every pull request** ([`ci.yml`](.github/workflows/ci.yml)):

- app tests (pytest)
- Dockerfile lint (hadolint) and image build
- `shellcheck` on the scripts
- `docker compose config`
- `nginx -t` on the rendered NGINX config
- `promtool` on the Prometheus config and rules, plus the alert unit tests
- Loki `-verify-config` and Alloy `fmt` on their configs
- dashboard JSON sanity check

**On every push to `main`** ([`deploy.yml`](.github/workflows/deploy.yml)): the same checks, then the image is pushed to GHCR tagged with the commit SHA, then the workflow connects over SSH and runs [`deploy.sh`](scripts/deploy.sh):

1. pull the new image and restart only the app container
2. wait for the container health check
3. if it is not healthy, **restore the previous tag** and fail the pipeline
4. confirm `https://DOMAIN/health` answers from outside

To turn deploys on, add to the repository settings:

| Type     | Name                  | Value                                              |
|----------|-----------------------|----------------------------------------------------|
| Secret   | `DEPLOY_HOST`         | server address                                     |
| Secret   | `DEPLOY_USER`         | SSH user (in the `docker` group)                   |
| Secret   | `DEPLOY_SSH_KEY`      | private key for that user                          |
| Secret   | `DEPLOY_KNOWN_HOSTS`  | output of `ssh-keyscan <server>`                   |
| Variable | `DEPLOY_ENABLED`      | `true`                                             |
| Variable | `DEPLOY_PATH`         | repo folder on the server (default `/opt/vps-stack`) |

The server pulls the image from GHCR, so either make the package public or run `docker login ghcr.io` on the server once.

Dependabot keeps GitHub Actions, Python packages and image versions up to date.

## Backups

[`backup.sh`](scripts/backup.sh) archives the Grafana volume (paused briefly for a consistent SQLite copy), the Let's Encrypt volume and `.env`, writes SHA-256 checksums, deletes local backups older than `BACKUP_KEEP_DAYS` and, if `BACKUP_S3_URI` is set, copies the backup to S3. Run it daily from cron:

```
15 3 * * * /opt/vps-stack/scripts/backup.sh >> /var/log/vps-stack-backup.log 2>&1
```

Prometheus and Loki data are deliberately left out: they refill on their own and would make every backup large.

To restore a volume:

```bash
docker compose stop grafana
docker run --rm -v vps-stack_grafana-data:/data -v /var/backups/vps-stack/<backup>:/backup \
  alpine sh -c 'rm -rf /data/* && tar xzf /backup/grafana-data.tar.gz -C /data'
docker compose start grafana
```

## Security notes

- Only ports 80 and 443 are published; metrics, logs and exporters are on an internal network.
- TLS 1.2/1.3 only, HSTS, `X-Content-Type-Options`, `X-Frame-Options`, `Referrer-Policy`, `server_tokens off`.
- Request rate limits on the app and a stricter one on the Grafana login.
- The app container runs as a non-root user with CPU and memory limits.
- Container logs are rotated (10 MB × 3 per container) so they cannot fill the disk.
- Secrets live in `.env` (git-ignored) and GitHub Secrets; SSH deploys verify the host key.

## Troubleshooting

| Symptom | Where to look |
|---|---|
| `init-letsencrypt.sh` fails | DNS must already point at the server and port 80 must be reachable from the internet. Retry with `--staging` to avoid rate limits. |
| 502 Bad Gateway | `docker compose ps` — is `app` healthy? Then `make logs s=app`. |
| Grafana shows "No data" | `docker compose ps prometheus`, then Prometheus targets: `docker compose exec prometheus wget -qO- localhost:9090/api/v1/targets`. |
| Deploy rolled back | The pipeline log prints the last 50 lines of the failing container. |

## Tech stack

Docker · Docker Compose · NGINX · Let's Encrypt / Certbot · Prometheus · Grafana · Loki · Grafana Alloy · node-exporter · cAdvisor · Blackbox exporter · GitHub Actions · GHCR · Python / FastAPI · Bash
