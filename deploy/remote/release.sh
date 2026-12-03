#!/usr/bin/env bash
# Activates an uploaded release. Run as root: release.sh <tarball> <release-id> <api-port>
# Migrations run before the switch; a failed health check rolls back the symlink.
set -euo pipefail

TARBALL="${1:?tarball}"
RELEASE_ID="${2:?release id}"
API_PORT="${3:?api port}"
ROOT=/opt/mywechat
DIR="$ROOT/releases/$RELEASE_ID"
ENV_FILE=/etc/mywechat/server.env

[[ "$RELEASE_ID" =~ ^[0-9A-Za-z._-]+$ ]] || { echo "invalid release id" >&2; exit 2; }
[[ -f "$ENV_FILE" ]] || { echo "$ENV_FILE missing: run setup first" >&2; exit 3; }

echo "==> unpack $RELEASE_ID"
rm -rf "$DIR.tmp"
install -d -m 755 "$DIR.tmp"
tar -xzf "$TARBALL" -C "$DIR.tmp" --no-same-owner
chown -R root:root "$DIR.tmp"
find "$DIR.tmp" -type d -exec chmod 755 {} +
find "$DIR.tmp" -type f -exec chmod 644 {} +
rm -rf "$DIR"
mv "$DIR.tmp" "$DIR"
rm -f "$TARBALL"

echo "==> server dependencies"
PREVIOUS="$(readlink -f "$ROOT/current" 2>/dev/null || true)"
if [[ -n "$PREVIOUS" && -d "$PREVIOUS/server/node_modules" && "$PREVIOUS" != "$DIR" ]] \
   && cmp -s "$PREVIOUS/server/package-lock.json" "$DIR/server/package-lock.json"; then
  cp -a "$PREVIOUS/server/node_modules" "$DIR/server/"
  echo "reused node_modules from $(basename "$PREVIOUS") (package-lock.json unchanged)"
else
  # package-lock.json pins every tarball's sha512, so a mirror cannot alter
  # what gets installed. Install scripts are not needed (sharp ships prebuilt
  # binaries as optional dependencies) and are skipped.
  (cd "$DIR/server" && npm ci --omit=dev --ignore-scripts --no-audit --no-fund \
      --registry "${NPM_REGISTRY:-https://registry.npmmirror.com}")
  rm -rf "$DIR/server/node_modules/@mywechat"
  echo "installed node_modules with npm ci"
fi
[[ -d "$DIR/server/node_modules/@img/sharp-linux-x64" ]] || { echo "sharp linux-x64 binary missing" >&2; exit 8; }
chown -R root:root "$DIR/server/node_modules"

echo "==> database migrations"
DATABASE_URL="$(grep -E '^DATABASE_URL=' "$ENV_FILE" | cut -d= -f2-)"
psql_app() { psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q "$@"; }
psql_app -c "CREATE TABLE IF NOT EXISTS schema_migrations (version varchar(64) PRIMARY KEY, applied_at timestamptz NOT NULL DEFAULT now())"
for f in "$DIR"/sql/migrations/*.sql; do
  [[ -e "$f" ]] || continue
  v="$(basename "$f" .sql)"
  if [[ "$(psql_app -Atc "select 1 from schema_migrations where version='$v'")" == "1" ]]; then
    continue
  fi
  echo "applying $v"
  # One transaction per file, recorded only if the whole file succeeds.
  { cat "$f"; echo; echo "INSERT INTO schema_migrations(version) VALUES ('$v');"; } | psql_app -1
done

echo "==> switch current -> $RELEASE_ID"
ln -sfn "$DIR" "$ROOT/current.new"
mv -T "$ROOT/current.new" "$ROOT/current"
systemctl restart mywechat-api

healthy=false
for _ in $(seq 1 30); do
  if curl -fsS --max-time 2 "http://127.0.0.1:$API_PORT/api/health" >/dev/null 2>&1; then
    healthy=true
    break
  fi
  sleep 1
done

if ! $healthy; then
  echo "health check failed; recent log:" >&2
  journalctl -u mywechat-api -n 40 --no-pager >&2 || true
  if [[ -n "$PREVIOUS" && -d "$PREVIOUS" && "$PREVIOUS" != "$DIR" ]]; then
    echo "rolling back to $(basename "$PREVIOUS")" >&2
    ln -sfn "$PREVIOUS" "$ROOT/current.new"
    mv -T "$ROOT/current.new" "$ROOT/current"
    systemctl restart mywechat-api
  fi
  exit 7
fi

echo "==> healthy; pruning old releases (keeping 3)"
ls -1dt "$ROOT"/releases/*/ 2>/dev/null | tail -n +4 | while read -r old; do
  [[ "$(readlink -f "$old")" == "$(readlink -f "$ROOT/current")" ]] || rm -rf "$old"
done
echo "release $RELEASE_ID is live"
