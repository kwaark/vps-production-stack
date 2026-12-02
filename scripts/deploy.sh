#!/usr/bin/env bash
# Zero-surprise deploy of a new app version, with automatic rollback.
#
#   ./scripts/deploy.sh <image-tag>
#
# 1. pull the new image
# 2. restart only the app container on the new tag
# 3. wait for its health check; if it fails, put the previous tag back
# 4. confirm the public HTTPS endpoint answers
#
# CI runs this over SSH (see .github/workflows/deploy.yml); it also works by hand.
set -euo pipefail

cd "$(dirname "$0")/.."
new_tag="${1:?usage: deploy.sh <image-tag>}"

set -a
# shellcheck disable=SC1091
source .env
set +a
: "${DOMAIN:?DOMAIN must be set in .env}"

previous_tag="${APP_TAG:-latest}"
echo "==> Deploying app ${new_tag} (current: ${previous_tag})"

set_tag() {
  if grep -q '^APP_TAG=' .env; then
    sed -i "s/^APP_TAG=.*/APP_TAG=$1/" .env
  else
    echo "APP_TAG=$1" >> .env
  fi
}

wait_healthy() {
  local id status
  for _ in $(seq 1 30); do
    id="$(docker compose ps -q app)"
    status="$(docker inspect -f '{{.State.Health.Status}}' "${id}" 2>/dev/null || echo starting)"
    [[ "${status}" == "healthy" ]] && return 0
    [[ "${status}" == "unhealthy" ]] && return 1
    sleep 2
  done
  return 1
}

APP_TAG="${new_tag}" docker compose pull app
set_tag "${new_tag}"
docker compose up -d --no-deps app

if ! wait_healthy; then
  echo "!! New version is not healthy. Rolling back to ${previous_tag}." >&2
  docker compose logs --tail=50 app >&2 || true
  set_tag "${previous_tag}"
  docker compose up -d --no-deps app
  wait_healthy || echo "!! Rollback version is not healthy either. Investigate now." >&2
  exit 1
fi

# The rest of the stack is reconciled too (picks up compose/config changes).
docker compose up -d --remove-orphans

echo "==> Checking https://${DOMAIN}/health"
for _ in $(seq 1 10); do
  if curl -fsS --max-time 5 "https://${DOMAIN}/health" >/dev/null; then
    echo "==> Deployed ${new_tag}"
    exit 0
  fi
  sleep 3
done

echo "!! App is healthy but https://${DOMAIN}/health is not reachable. Check NGINX and DNS." >&2
exit 1
