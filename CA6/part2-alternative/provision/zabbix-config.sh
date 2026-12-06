#!/usr/bin/env bash
# monitor VM (alternative solution): notification receiver + monitoring configuration as code.
#   1. alert-logger: webhook receiver on 127.0.0.1:5001 that writes the notifications to the journal
#   2. zabbix-config.py: applies config/zabbix (templates, autoregistration, routing, dashboard) through
#      the Zabbix API and validates the result (hosts registered, items with data)
# Idempotent: running it again only updates what changed.
set -euo pipefail

: "${ZABBIX_PASSWORD:?ZABBIX_PASSWORD em falta (passada pelo Vagrantfile)}"

# Copies a text file from the synced folder without Windows line endings. 0 = changed, 1 = unchanged.
put_text() { # put_text <src> <dst> <mode>
  local tmp rc=1
  tmp=$(mktemp)
  tr -d '\r' < "$1" > "$tmp"
  if ! cmp -s "$tmp" "$2"; then
    install -o root -g root -m "$3" "$tmp" "$2"
    echo "[zabbix-config] Atualizado: $2"
    rc=0
  fi
  rm -f "$tmp"
  return $rc
}

# ---------------------------------------------------------------- 1. alert-logger (receiver of the webhook)
logger_changed=0
put_text /vagrant/provision/alert-logger.py /usr/local/bin/alert-logger.py 0755 && logger_changed=1
cat > /tmp/alert-logger.service <<'UNIT'
[Unit]
Description=CA6 webhook receiver that logs the Zabbix notifications
After=network.target

[Service]
DynamicUser=yes
ExecStart=/usr/bin/python3 /usr/local/bin/alert-logger.py
Restart=on-failure

[Install]
WantedBy=multi-user.target
UNIT
put_text /tmp/alert-logger.service /etc/systemd/system/alert-logger.service 0644 && logger_changed=1
rm -f /tmp/alert-logger.service
systemctl daemon-reload
systemctl enable --quiet alert-logger
if [ "$logger_changed" = 1 ]; then systemctl restart alert-logger; else systemctl start alert-logger; fi

# ---------------------------------------------------------------- 2. configuration through the API
# YAML files are validated before anything is sent (the API validates the content itself)
for f in /vagrant/config/zabbix/*.yaml; do
  python3 -c 'import sys, yaml; yaml.safe_load(open(sys.argv[1], encoding="utf-8"))' "$f" \
    || { echo "[zabbix-config] ERRO: YAML invalido em $f" >&2; exit 1; }
done
tmp=$(mktemp --suffix=.py)
tr -d '\r' < /vagrant/provision/zabbix-config.py > "$tmp"
ZABBIX_URL=http://localhost/api_jsonrpc.php \
CONFIG_DIR=/vagrant/config/zabbix \
EXPECTED_HOSTS="db app proxy monitor" \
ZABBIX_PASSWORD="$ZABBIX_PASSWORD" \
  python3 "$tmp" && rc=0 || rc=$?
rm -f "$tmp"

echo "[zabbix-config]   Zabbix frontend http://localhost:8081  (Admin / part2-alternative/secrets/zabbix_admin_password)"
echo "[zabbix-config]   Notificacoes:   vagrant ssh monitor -c 'journalctl -u alert-logger -f'"
exit $rc
