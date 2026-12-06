#!/usr/bin/env bash
# monitor VM (alternative solution): Zabbix 7.0 LTS server + PostgreSQL + frontend (Nginx/PHP-FPM).
# Replaces Prometheus (collection, storage, alert rules), Alertmanager (actions) and Grafana (dashboards).
# Only the platform is installed here; the monitoring configuration (templates, triggers, actions,
# dashboard) is code in config/zabbix and is applied through the API by zabbix-config.sh. Idempotent.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

: "${ZABBIX_DB_PASSWORD:?ZABBIX_DB_PASSWORD em falta (passada pelo Vagrantfile)}" "${AGENT_IPS:?}"
ZBX_VERSION=7.0
SERVER_CONF=/etc/zabbix/zabbix_server.conf
WEB_CONF=/etc/zabbix/web/zabbix.conf.php
NGINX_CONF=/etc/zabbix/nginx.conf
FPM_CONF=/etc/zabbix/php-fpm.conf
TIMEZONE=Europe/Lisbon

# Installs <src> at <dst> only when the content changed. Returns 0 when it changed, 1 otherwise.
#   put <src> <dst> <mode> [group]
put() {
  if ! cmp -s "$1" "$2"; then
    install -o root -g "${4:-root}" -m "$3" "$1" "$2"
    echo "[zabbix-server] Atualizado: $2"
    return 0
  fi
  return 1
}

# Renders a config file from the package's pristine copy: removes the parameters we manage and
# appends them in a managed block.   render_conf <file> <block> <param>...
render_conf() {
  local file=$1 block=$2 out
  shift 2
  [ -f "$file.orig" ] || cp -p "$file" "$file.orig"
  out=$(mktemp)
  local re
  re=$(IFS='|'; echo "$*")
  sed -E "/^($re)=/d" "$file.orig" > "$out"
  printf '\n# ---------------------------------------------------------------- CA6 (managed by provision/zabbix-server.sh)\n%s\n' "$block" >> "$out"
  echo "$out"
}

# ---------------------------------------------------------------- 1. Packages
zabbix_repo() {
  dpkg -s zabbix-release >/dev/null 2>&1 && return 0
  # shellcheck disable=SC1091
  . /etc/os-release
  local base="https://repo.zabbix.com/zabbix/$ZBX_VERSION"
  local deb="zabbix-release_latest_${ZBX_VERSION}+ubuntu${VERSION_ID}_all.deb"
  local tmp url
  tmp=$(mktemp -d)
  for url in "$base/ubuntu/pool/main/z/zabbix-release/$deb" "$base/release/ubuntu/pool/main/z/zabbix-release/$deb"; do
    if curl -fsSL --retry 3 -o "$tmp/zabbix-release.deb" "$url"; then
      echo "[zabbix-server] Repositorio Zabbix $ZBX_VERSION: $url"
      dpkg -i "$tmp/zabbix-release.deb" >/dev/null
      rm -rf "$tmp"
      apt-get update -qq
      return 0
    fi
  done
  rm -rf "$tmp"
  echo "[zabbix-server] ERRO: nao foi possivel descarregar $deb de repo.zabbix.com" >&2
  exit 1
}

pkgs="postgresql zabbix-server-pgsql zabbix-frontend-php php-pgsql zabbix-nginx-conf zabbix-sql-scripts python3 python3-yaml curl ufw"
missing=""
for p in $pkgs; do
  dpkg -s "$p" >/dev/null 2>&1 || missing="$missing $p"
done
if [ -n "$missing" ]; then
  zabbix_repo
  echo "[zabbix-server] A instalar:$missing"
  apt-get update -qq
  apt-get install -y -qq $missing
else
  echo "[zabbix-server] Todos os pacotes ja estao instalados - nada a fazer"
fi

# ---------------------------------------------------------------- 2. PostgreSQL: role, database, schema
systemctl enable --quiet --now postgresql
psql_admin() { runuser -u postgres -- psql -v ON_ERROR_STOP=1 -qtA "$@"; }
if [ "$(psql_admin -c "SELECT 1 FROM pg_roles WHERE rolname='zabbix'")" != 1 ]; then
  psql_admin -c "CREATE ROLE zabbix LOGIN PASSWORD '$ZABBIX_DB_PASSWORD'"
  echo "[zabbix-server] Role PostgreSQL 'zabbix' criado"
else
  # keeps the role in sync with secrets/zabbix_db_password
  psql_admin -c "ALTER ROLE zabbix PASSWORD '$ZABBIX_DB_PASSWORD'"
fi
if [ "$(psql_admin -c "SELECT 1 FROM pg_database WHERE datname='zabbix'")" != 1 ]; then
  psql_admin -c "CREATE DATABASE zabbix OWNER zabbix ENCODING 'UTF8' TEMPLATE template0"
  echo "[zabbix-server] Base de dados 'zabbix' criada"
fi
if [ "$(psql_admin -d zabbix -c "SELECT to_regclass('public.users') IS NOT NULL")" != t ]; then
  schema=$(dpkg -L zabbix-sql-scripts | grep -E '/postgresql/server\.sql\.gz$' | head -1)
  [ -n "$schema" ] || { echo "[zabbix-server] ERRO: server.sql.gz nao encontrado em zabbix-sql-scripts" >&2; exit 1; }
  echo "[zabbix-server] A importar o esquema inicial ($schema), demora ~1 min"
  zcat "$schema" | PGPASSWORD="$ZABBIX_DB_PASSWORD" psql -h localhost -U zabbix -d zabbix -q -v ON_ERROR_STOP=1 >/dev/null
else
  echo "[zabbix-server] Esquema da base de dados ja importado"
fi

# ---------------------------------------------------------------- 3. Zabbix server
srv_changed=0
new=$(render_conf "$SERVER_CONF" "DBHost=localhost
DBName=zabbix
DBUser=zabbix
DBPassword=$ZABBIX_DB_PASSWORD" DBHost DBName DBUser DBPassword)
put "$new" "$SERVER_CONF" 0640 zabbix && srv_changed=1
rm -f "$new"
systemctl enable --quiet zabbix-server
if [ "$srv_changed" = 1 ]; then systemctl restart zabbix-server; else systemctl start zabbix-server; fi

# ---------------------------------------------------------------- 4. Frontend (Nginx + PHP-FPM)
web_changed=0
tmp=$(mktemp)
# Writing zabbix.conf.php skips the frontend's setup wizard
cat > "$tmp" <<EOF
<?php
// Managed by provision/zabbix-server.sh (CA6 alternative solution)
\$DB['TYPE']            = 'POSTGRESQL';
\$DB['SERVER']          = 'localhost';
\$DB['PORT']            = '0';
\$DB['DATABASE']        = 'zabbix';
\$DB['USER']            = 'zabbix';
\$DB['PASSWORD']        = '$ZABBIX_DB_PASSWORD';
\$DB['SCHEMA']          = '';
\$DB['ENCRYPTION']      = false;
\$DB['KEY_FILE']        = '';
\$DB['CERT_FILE']       = '';
\$DB['CA_FILE']         = '';
\$DB['VERIFY_HOST']     = false;
\$DB['CIPHER_LIST']     = '';
\$DB['VAULT']           = '';
\$DB['VAULT_URL']       = '';
\$DB['VAULT_PREFIX']    = '';
\$DB['VAULT_DB_PATH']   = '';
\$DB['VAULT_TOKEN']     = '';
\$DB['VAULT_CERT_FILE'] = '';
\$DB['VAULT_KEY_FILE']  = '';
\$DB['DOUBLE_IEEE754']  = true;

\$ZBX_SERVER_NAME       = 'CA6 Zabbix';
\$IMAGE_FORMAT_DEFAULT  = IMAGE_FORMAT_PNG;
EOF
# The frontend reads conf/zabbix.conf.php, which the package links to /etc/zabbix/web/zabbix.conf.php
for link in /usr/share/zabbix/conf/zabbix.conf.php /usr/share/zabbix/ui/conf/zabbix.conf.php; do
  [ -L "$link" ] && { WEB_CONF=$(readlink -f "$link"); break; }
done
install -d -m 0755 "$(dirname "$WEB_CONF")"
put "$tmp" "$WEB_CONF" 0640 www-data && web_changed=1
rm -f "$tmp"

# Nginx site shipped by zabbix-nginx-conf: listen on port 80 (host: localhost:8081)
[ -f "$NGINX_CONF" ] || { echo "[zabbix-server] ERRO: $NGINX_CONF nao existe (pacote zabbix-nginx-conf)" >&2; exit 1; }
[ -f "$NGINX_CONF.orig" ] || cp -p "$NGINX_CONF" "$NGINX_CONF.orig"
tmp=$(mktemp)
sed -E -e 's/^#?([[:space:]]*)listen[[:space:]]+[0-9]+;/\1listen 80 default_server;/' \
       -e 's/^#?([[:space:]]*)server_name[[:space:]]+[^;]+;/\1server_name _;/' "$NGINX_CONF.orig" > "$tmp"
put "$tmp" "$NGINX_CONF" 0644 && web_changed=1
rm -f "$tmp"
if [ -e /etc/nginx/sites-enabled/default ]; then
  rm -f /etc/nginx/sites-enabled/default   # would also claim port 80
  web_changed=1
fi

# PHP-FPM pool shipped with the frontend: time zone of the frontend (optional in 7.0)
if [ -f "$FPM_CONF" ]; then
  [ -f "$FPM_CONF.orig" ] || cp -p "$FPM_CONF" "$FPM_CONF.orig"
  tmp=$(mktemp)
  sed -E "s|^;?[[:space:]]*php_value\[date.timezone\].*|php_value[date.timezone] = $TIMEZONE|" "$FPM_CONF.orig" > "$tmp"
  put "$tmp" "$FPM_CONF" 0644 && web_changed=1
  rm -f "$tmp"
fi

FPM_SERVICE=$(systemctl list-unit-files 'php*-fpm.service' --no-legend | awk '{print $1}' | head -1)
nginx -t -q                                              # never restart with a broken configuration
systemctl enable --quiet nginx "$FPM_SERVICE"
if [ "$web_changed" = 1 ]; then
  systemctl restart "$FPM_SERVICE" nginx
else
  systemctl start "$FPM_SERVICE" nginx
fi

# ---------------------------------------------------------------- 5. Firewall
ufw default deny incoming  >/dev/null
ufw default allow outgoing >/dev/null
ufw allow 22/tcp >/dev/null
ufw allow 80/tcp comment 'Zabbix frontend' >/dev/null
for ip in $AGENT_IPS; do
  ufw allow from "$ip" to any port 10051 proto tcp comment 'Zabbix active agent' >/dev/null
done
ufw --force enable >/dev/null
ufw status numbered

# ---------------------------------------------------------------- 6. Health checks
for _ in $(seq 1 60); do
  ss -ltn | grep -q ':10051 ' && break
  sleep 1
done
ss -ltn | grep -q ':10051 ' \
  || { echo "[zabbix-server] O servidor nao esta a escutar em 10051. Ver: tail -50 /var/log/zabbix/zabbix_server.log" >&2; exit 1; }
echo "[zabbix-server] zabbix-server UP em :10051 ($(zabbix_server -V | head -1))"

api_version=""
for _ in $(seq 1 30); do
  api_version=$(curl -fs -H 'Content-Type: application/json-rpc' \
    -d '{"jsonrpc":"2.0","method":"apiinfo.version","params":{},"id":1}' \
    http://localhost/api_jsonrpc.php | python3 -c 'import json,sys; print(json.load(sys.stdin)["result"])' 2>/dev/null || true)
  [ -n "$api_version" ] && break
  sleep 2
done
[ -n "$api_version" ] \
  || { echo "[zabbix-server] Frontend/API nao responde em http://localhost/api_jsonrpc.php. Ver: journalctl -u nginx -u $FPM_SERVICE" >&2; exit 1; }
echo "[zabbix-server] Frontend e API UP (API $api_version): http://localhost:8081 no host"
