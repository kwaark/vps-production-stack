#!/usr/bin/env bash
# First-time TLS setup.
#
# NGINX refuses to start without a certificate, and Let's Encrypt needs NGINX
# running to answer the HTTP-01 challenge. This script breaks the loop:
#   1. create a short-lived self-signed certificate so NGINX can start
#   2. start NGINX
#   3. replace it with a real Let's Encrypt certificate (webroot challenge)
#   4. reload NGINX
# After this, the certbot service renews automatically.
#
# Usage: ./scripts/init-letsencrypt.sh [--staging]
set -euo pipefail

cd "$(dirname "$0")/.."

if [[ ! -f .env ]]; then
  echo "Missing .env. Copy .env.example to .env and fill it in first." >&2
  exit 1
fi
set -a
# shellcheck disable=SC1091
source .env
set +a

: "${DOMAIN:?DOMAIN must be set in .env}"
: "${LETSENCRYPT_EMAIL:?LETSENCRYPT_EMAIL must be set in .env}"

staging_arg=""
if [[ "${1:-}" == "--staging" ]]; then
  staging_arg="--staging"
  echo "Using the Let's Encrypt staging environment (certificate will not be trusted)."
fi

live_dir="/etc/letsencrypt/live/${DOMAIN}"

if docker compose run --rm --entrypoint sh certbot -c "test -s ${live_dir}/fullchain.pem && ! openssl x509 -in ${live_dir}/fullchain.pem -noout -issuer | grep -q localhost" 2>/dev/null; then
  echo "A real certificate for ${DOMAIN} already exists. Nothing to do."
  exit 0
fi

echo "==> Creating a temporary self-signed certificate for ${DOMAIN}"
docker compose run --rm --entrypoint sh certbot -c "
  mkdir -p ${live_dir} &&
  openssl req -x509 -nodes -newkey rsa:2048 -days 1 \
    -keyout ${live_dir}/privkey.pem -out ${live_dir}/fullchain.pem \
    -subj '/CN=localhost'"

echo "==> Starting NGINX"
docker compose up -d nginx

echo "==> Removing the temporary certificate"
docker compose run --rm --entrypoint sh certbot -c "
  rm -rf /etc/letsencrypt/live/${DOMAIN} \
         /etc/letsencrypt/archive/${DOMAIN} \
         /etc/letsencrypt/renewal/${DOMAIN}.conf"

echo "==> Requesting a Let's Encrypt certificate"
docker compose run --rm --entrypoint certbot certbot certonly \
  --webroot -w /var/www/certbot \
  -d "${DOMAIN}" \
  --email "${LETSENCRYPT_EMAIL}" \
  --agree-tos --no-eff-email --non-interactive \
  ${staging_arg}

echo "==> Reloading NGINX"
docker compose exec nginx nginx -s reload

echo "Done. https://${DOMAIN} is now served with a Let's Encrypt certificate."
