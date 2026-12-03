#!/usr/bin/env bash
# Mounts MyWechat under a path of an existing nginx server block.
# Run as root: site.sh <public-url> <nginx-site-file> <listen-port> <api-port>
#   e.g. site.sh https://deeprl.cn:18080/chat /etc/nginx/sites-enabled/deeprl.cn 18080 3100
# Writes /etc/nginx/snippets/mywechat-chat.conf and adds one marked `include`
# line to the server block listening on <listen-port>. The site file is backed
# up first and restored automatically if `nginx -t` fails.
set -euo pipefail

PUBLIC_URL="${1:?public url}"
SITE_FILE="${2:?nginx site file}"
LISTEN_PORT="${3:?listen port}"
API_PORT="${4:?api port}"
HERE="$(cd "$(dirname "$0")" && pwd)"
SNIPPET=/etc/nginx/snippets/mywechat-chat.conf
MARK='# mywechat-include'
INCLUDE_LINE="include $SNIPPET; $MARK"
AI_CONNECT_SRC="${AI_CONNECT_SRC:-https://api.openai.com https://api.deepseek.com https://dashscope.aliyuncs.com https://api.moonshot.cn https://open.bigmodel.cn}"

PREFIX="/${PUBLIC_URL#*://*/}"
[[ "$PUBLIC_URL" == *://*/* ]] || { echo "public url needs a path, e.g. https://host:port/chat" >&2; exit 2; }
[[ "$PREFIX" =~ ^/[a-z0-9_-]+$ ]] || { echo "unsupported path prefix: $PREFIX" >&2; exit 2; }
[[ "$LISTEN_PORT" =~ ^[0-9]+$ && "$API_PORT" =~ ^[0-9]+$ ]] || { echo "invalid port" >&2; exit 2; }

REAL_SITE="$(readlink -f "$SITE_FILE")"
[[ -f "$REAL_SITE" ]] || { echo "nginx site not found: $SITE_FILE" >&2; exit 3; }

BACKUP_DIR=/etc/nginx/mywechat-backup
install -d -m 700 "$BACKUP_DIR"
STAMP="$(date +%Y%m%d%H%M%S)"
cp -p "$REAL_SITE" "$BACKUP_DIR/$(basename "$REAL_SITE").$STAMP"
[[ -f "$SNIPPET" ]] && cp -p "$SNIPPET" "$BACKUP_DIR/mywechat-chat.conf.$STAMP"

restore() {
  echo "nginx config test failed; restoring previous files" >&2
  cp -p "$BACKUP_DIR/$(basename "$REAL_SITE").$STAMP" "$REAL_SITE"
  if [[ -f "$BACKUP_DIR/mywechat-chat.conf.$STAMP" ]]; then
    cp -p "$BACKUP_DIR/mywechat-chat.conf.$STAMP" "$SNIPPET"
  else
    rm -f "$SNIPPET"
  fi
  nginx -t >/dev/null 2>&1 && echo "previous configuration restored" >&2
  exit 6
}

sed -e "s#__PREFIX__#$PREFIX#g" -e "s#__API_PORT__#$API_PORT#g" \
    -e "s#__AI_CONNECT_SRC__#$AI_CONNECT_SRC#g" \
    "$HERE/templates/mywechat-chat.conf" > "$SNIPPET.new"
mv "$SNIPPET.new" "$SNIPPET"
chmod 644 "$SNIPPET"

if grep -qF "$MARK" "$REAL_SITE"; then
  echo "include already present in $REAL_SITE"
else
  # Insert after server_name inside the server block that listens on LISTEN_PORT.
  awk -v port="$LISTEN_PORT" -v line="    $INCLUDE_LINE" '
    /^[[:space:]]*server[[:space:]]*\{/ { in_block = 1; matched = 0; done = 0 }
    { print }
    in_block && $0 ~ ("^[[:space:]]*listen[[:space:]]+(\\[::\\]:)?" port "([[:space:];]|$)") { matched = 1 }
    in_block && matched && !done && $0 ~ /^[[:space:]]*server_name[[:space:]]/ { print line; done = 1; inserted++ }
    END { if (inserted != 1) exit 9 }
  ' "$REAL_SITE" > "$REAL_SITE.mywechat-new" || {
    rm -f "$REAL_SITE.mywechat-new"
    echo "could not find exactly one server block listening on $LISTEN_PORT in $REAL_SITE" >&2
    exit 4
  }
  cat "$REAL_SITE.mywechat-new" > "$REAL_SITE"
  rm -f "$REAL_SITE.mywechat-new"
  echo "added include to the :$LISTEN_PORT server block of $REAL_SITE"
fi

nginx -t || restore
systemctl reload nginx
echo "MyWechat is mounted at $PUBLIC_URL/ (backup: $BACKUP_DIR/*.$STAMP)"
