#!/usr/bin/env bash
# Back up the stack's persistent data: Grafana (users, settings, alert state),
# Let's Encrypt certificates and account, and the .env file.
#
# Prometheus and Loki data are not included: they are rebuilt by collecting
# again, and including them would make every backup large.
#
# Run daily from cron, e.g.:
#   15 3 * * * /opt/vps-stack/scripts/backup.sh >> /var/log/vps-stack-backup.log 2>&1
set -euo pipefail

cd "$(dirname "$0")/.."
set -a
# shellcheck disable=SC1091
source .env
set +a

BACKUP_DIR="${BACKUP_DIR:-/var/backups/vps-stack}"
BACKUP_KEEP_DAYS="${BACKUP_KEEP_DAYS:-7}"
project="vps-stack"
stamp="$(date -u +%Y%m%dT%H%M%SZ)"
target="${BACKUP_DIR}/${project}-${stamp}"

mkdir -p "${target}"
echo "[$(date -u +%FT%TZ)] backup started -> ${target}"

# Archive a named volume through a throwaway container, so it works whatever
# user owns the files inside.
backup_volume() {
  local volume="${project}_$1"
  docker run --rm \
    -v "${volume}:/data:ro" \
    -v "${target}:/backup" \
    alpine:3.20 tar czf "/backup/$1.tar.gz" -C /data .
  echo "  saved volume $1"
}

# Grafana writes to SQLite; pause it briefly for a consistent copy.
docker compose pause grafana >/dev/null
trap 'docker compose unpause grafana >/dev/null 2>&1 || true' EXIT
backup_volume grafana-data
docker compose unpause grafana >/dev/null
trap - EXIT

backup_volume certbot-etc

cp .env "${target}/env"
chmod 600 "${target}/env"

(cd "${target}" && sha256sum ./* > SHA256SUMS)

if [[ -n "${BACKUP_S3_URI:-}" ]]; then
  aws s3 cp --recursive --only-show-errors "${target}" "${BACKUP_S3_URI%/}/${project}-${stamp}/"
  echo "  copied to ${BACKUP_S3_URI}"
fi

# Local retention.
find "${BACKUP_DIR}" -maxdepth 1 -type d -name "${project}-*" -mtime +"${BACKUP_KEEP_DAYS}" -print -exec rm -rf {} +

echo "[$(date -u +%FT%TZ)] backup finished"
