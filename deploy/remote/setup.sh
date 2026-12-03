#!/usr/bin/env bash
# One-time, idempotent host setup. Run as root: setup.sh <public-url> <api-port>
#   e.g. setup.sh https://deeprl.cn:18080/chat 3100
# Never overwrites existing secrets or data. Everything MyWechat owns is under:
#   /opt/mywechat  /var/lib/mywechat  /etc/mywechat  /etc/systemd/system/mywechat-api.service
set -euo pipefail

PUBLIC_URL="${1:?public url}"
API_PORT="${2:?api port}"
HERE="$(cd "$(dirname "$0")" && pwd)"
ENV_FILE=/etc/mywechat/server.env

log() { printf '\n==> %s\n' "$*"; }

[[ "$PUBLIC_URL" =~ ^https://[a-z0-9.-]+(:[0-9]+)?(/[a-z0-9_-]+)?$ ]] || { echo "invalid public url: $PUBLIC_URL" >&2; exit 2; }
[[ "$API_PORT" =~ ^[0-9]+$ ]] || { echo "invalid port: $API_PORT" >&2; exit 2; }
ORIGIN="$(printf '%s' "$PUBLIC_URL" | sed -E 's#^(https://[^/]+).*#\1#')"

if ss -ltnH "sport = :$API_PORT" | grep -q . && ! systemctl is-active --quiet mywechat-api; then
  echo "port $API_PORT is already used by another process; choose another apiPort" >&2
  exit 3
fi

log "system user and directories"
id mywechat >/dev/null 2>&1 || useradd --system --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin mywechat
install -d -m 755 -o root -g root /opt/mywechat /opt/mywechat/releases
install -d -m 700 -o mywechat -g mywechat /var/lib/mywechat /var/lib/mywechat/encrypted /var/lib/mywechat/avatars
install -d -m 750 -o root -g mywechat /etc/mywechat

log "PostgreSQL role and database"
DB_PASSWORD=""
if ! sudo -u postgres psql -Atc "select 1 from pg_roles where rolname='mywechat'" | grep -q 1; then
  DB_PASSWORD="$(openssl rand -hex 24)"
  sudo -u postgres psql -v ON_ERROR_STOP=1 -q -c "CREATE ROLE mywechat LOGIN PASSWORD '$DB_PASSWORD'"
  echo "created role mywechat"
fi
if ! sudo -u postgres psql -Atc "select 1 from pg_database where datname='mywechat'" | grep -q 1; then
  sudo -u postgres psql -v ON_ERROR_STOP=1 -q -c "CREATE DATABASE mywechat OWNER mywechat ENCODING 'UTF8' TEMPLATE template0"
  echo "created database mywechat"
fi
# pgcrypto (gen_random_uuid) must be created by a superuser on PG < 13-style
# setups; it is trusted on PG 13+, but create it here so ownership is clear.
sudo -u postgres psql -d mywechat -v ON_ERROR_STOP=1 -q -c "CREATE EXTENSION IF NOT EXISTS pgcrypto"

log "server environment ($ENV_FILE)"
if [[ ! -f "$ENV_FILE" ]]; then
  if [[ -z "$DB_PASSWORD" ]]; then
    echo "role mywechat exists but $ENV_FILE is missing; refusing to guess its password" >&2
    exit 4
  fi
  umask 027
  cat > "$ENV_FILE" <<EOF
# Generated on $(date -Is) by deploy/remote/setup.sh. Keep this file on the server.
NODE_ENV=production
HOST=127.0.0.1
PORT=$API_PORT
DATABASE_URL=postgresql://mywechat:$DB_PASSWORD@127.0.0.1:5432/mywechat
DB_SYNCHRONIZE=false
REDIS_URL=
JWT_ACCESS_SECRET=$(openssl rand -hex 32)
JWT_REFRESH_SECRET=$(openssl rand -hex 32)
ACCESS_TOKEN_TTL=15m
REFRESH_TOKEN_TTL_DAYS=30
CORS_ORIGINS=$ORIGIN
PUBLIC_APP_URL=$PUBLIC_URL
FILE_STORAGE_PATH=/var/lib/mywechat/encrypted
MAX_ENCRYPTED_FILE_BYTES=26214400
AVATAR_STORAGE_PATH=/var/lib/mywechat/avatars
MAX_AVATAR_BYTES=2097152
FRIEND_INVITE_MAX_TTL_SECONDS=900
FCM_ENABLED=false
FIREBASE_PROJECT_ID=
PUSH_TOKEN_ENCRYPTION_KEY_BASE64=
EOF
  chown root:mywechat "$ENV_FILE"
  chmod 640 "$ENV_FILE"
  echo "created $ENV_FILE with fresh secrets"
else
  echo "kept existing $ENV_FILE"
fi

log "database schema"
DATABASE_URL="$(grep -E '^DATABASE_URL=' "$ENV_FILE" | cut -d= -f2-)"
psql_app() { psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q "$@"; }
if [[ "$(psql_app -Atc "select to_regclass('public.users') is not null")" != "t" ]]; then
  psql_app -1 -f "$HERE/sql/001-schema.sql"
  psql_app -c "CREATE TABLE IF NOT EXISTS schema_migrations (version varchar(64) PRIMARY KEY, applied_at timestamptz NOT NULL DEFAULT now())"
  # The fresh-install schema already contains every migration shipped with it.
  for f in "$HERE"/sql/migrations/*.sql; do
    [[ -e "$f" ]] || continue
    v="$(basename "$f" .sql)"
    psql_app -c "INSERT INTO schema_migrations(version) VALUES ('$v') ON CONFLICT DO NOTHING"
  done
  echo "loaded fresh schema"
else
  echo "schema already present"
fi

log "systemd unit"
install -m 644 "$HERE/templates/mywechat-api.service" /etc/systemd/system/mywechat-api.service
systemctl daemon-reload
systemctl enable mywechat-api >/dev/null 2>&1 || true

log "setup complete"
