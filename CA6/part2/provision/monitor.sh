#!/usr/bin/env bash
# monitor VM (CA6 Part 2): Prometheus + recording/alerting rules, Alertmanager, a webhook receiver
# that logs the notifications (alert-logger) and Grafana provisioned from files. Idempotent.
# Every configuration file comes from /vagrant/config (version-controlled) and is validated before use.
# Each component is set up only when its configuration exists in the repository, so the script
# works at every stage of the Part 2 branches (rules -> Alertmanager -> Grafana).
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

CFG=/vagrant/config
HAS_RULES=0; compgen -G "$CFG/prometheus/rules/*.yml" >/dev/null && HAS_RULES=1
HAS_AM=0;    [ -f "$CFG/alertmanager/alertmanager.yml" ] && HAS_AM=1
HAS_GF=0;    [ -f "$CFG/grafana/provisioning/datasources/datasources.yml" ] && HAS_GF=1

# Copies a text file from the synced folder without Windows line endings (CRLF).
# Returns 0 when the destination changed, 1 when it was already up to date.
#   put_text <src> <dst> <mode> [group]
put_text() {
  local tmp rc=1
  tmp=$(mktemp)
  tr -d '\r' < "$1" > "$tmp"
  if ! cmp -s "$tmp" "$2"; then
    install -o root -g "${4:-root}" -m "$3" "$tmp" "$2"
    echo "[monitor] Atualizado: $2"
    rc=0
  fi
  rm -f "$tmp"
  return $rc
}

# ---------------------------------------------------------------- 1. Packages (Ubuntu 24.04 archive)
# prometheus 2.45 (with promtool), prometheus-alertmanager 0.26 (with amtool)
pkgs="prometheus curl ufw python3"
[ "$HAS_AM" = 1 ] && pkgs="$pkgs prometheus-alertmanager"
[ "$HAS_GF" = 1 ] && pkgs="$pkgs gpg wget"
missing=""
for p in $pkgs; do
  dpkg -s "$p" >/dev/null 2>&1 || missing="$missing $p"
done
if [ -n "$missing" ]; then
  echo "[monitor] A instalar:$missing"
  apt-get update -qq
  apt-get install -y -qq --no-install-recommends $missing
fi

# ---------------------------------------------------------------- 2. Prometheus: rules + configuration
prom_changed=0
install -d -m 0755 /etc/prometheus/rules
if [ "$HAS_RULES" = 1 ]; then
  rules_tmp=$(mktemp -d)
  for f in "$CFG"/prometheus/rules/*.yml; do
    tr -d '\r' < "$f" > "$rules_tmp/$(basename "$f")"
  done
  promtool check rules "$rules_tmp"/*.yml          # never install broken rules
  for f in "$rules_tmp"/*.yml; do
    if ! cmp -s "$f" "/etc/prometheus/rules/$(basename "$f")"; then
      install -m 0644 "$f" /etc/prometheus/rules/
      echo "[monitor] Atualizado: /etc/prometheus/rules/$(basename "$f")"
      prom_changed=1
    fi
  done
  rm -rf "$rules_tmp"
fi

new=$(mktemp --suffix=.yml)
tr -d '\r' < "$CFG/prometheus/prometheus.yml" > "$new"
promtool check config "$new"                       # also checks the rule files it references
if ! cmp -s "$new" /etc/prometheus/prometheus.yml; then
  install -m 0644 "$new" /etc/prometheus/prometheus.yml
  echo "[monitor] Atualizado: /etc/prometheus/prometheus.yml"
  prom_changed=1
fi
rm -f "$new"
systemctl enable --quiet prometheus
if [ "$prom_changed" = 1 ]; then systemctl restart prometheus; else systemctl start prometheus; fi

# ---------------------------------------------------------------- 3. Alertmanager + alert-logger
if [ "$HAS_AM" = 1 ]; then
  am_changed=0
  new=$(mktemp --suffix=.yml)
  tr -d '\r' < "$CFG/alertmanager/alertmanager.yml" > "$new"
  if command -v amtool >/dev/null 2>&1; then
    amtool check-config "$new"                     # never install a broken configuration
  else
    echo "[monitor] AVISO: amtool nao encontrado - configuracao do Alertmanager nao validada" >&2
  fi
  if ! cmp -s "$new" /etc/prometheus/alertmanager.yml; then
    install -m 0644 "$new" /etc/prometheus/alertmanager.yml
    echo "[monitor] Atualizado: /etc/prometheus/alertmanager.yml"
    am_changed=1
  fi
  rm -f "$new"

  # Single instance: explicit paths, and the HA cluster port (9094) disabled
  install -d -o prometheus -g prometheus -m 0750 /var/lib/prometheus/alertmanager
  cat > /tmp/am.default <<'EOF'
# Managed by provision/monitor.sh (CA6 Part 2)
ARGS="--config.file=/etc/prometheus/alertmanager.yml --storage.path=/var/lib/prometheus/alertmanager --web.listen-address=:9093 --web.external-url=http://localhost:9093 --cluster.listen-address="
EOF
  put_text /tmp/am.default /etc/default/prometheus-alertmanager 0644 && am_changed=1
  rm -f /tmp/am.default
  systemctl enable --quiet prometheus-alertmanager
  if [ "$am_changed" = 1 ]; then systemctl restart prometheus-alertmanager; else systemctl start prometheus-alertmanager; fi

  # Webhook receiver on 127.0.0.1:5001 that writes every notification to the journal
  logger_changed=0
  put_text /vagrant/provision/alert-logger.py /usr/local/bin/alert-logger.py 0755 && logger_changed=1
  cat > /tmp/alert-logger.service <<'UNIT'
[Unit]
Description=CA6 webhook receiver that logs Alertmanager notifications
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
fi

# ---------------------------------------------------------------- 4. Grafana: data sources + dashboards as code
if [ "$HAS_GF" = 1 ]; then
  : "${GRAFANA_PASSWORD:?GRAFANA_PASSWORD em falta (passada pelo Vagrantfile)}"
  # Grafana is not in the Ubuntu archive: official Grafana Labs APT repository (signed)
  if ! dpkg -s grafana >/dev/null 2>&1; then
    echo "[monitor] A instalar Grafana (apt.grafana.com)"
    install -d -m 0755 /etc/apt/keyrings
    wget -qO- https://apt.grafana.com/gpg.key | gpg --dearmor --yes -o /etc/apt/keyrings/grafana.gpg
    echo "deb [signed-by=/etc/apt/keyrings/grafana.gpg] https://apt.grafana.com stable main" \
      > /etc/apt/sources.list.d/grafana.list
    apt-get update -qq
    apt-get install -y -qq grafana
  fi

  gf_changed=0
  put_text "$CFG/grafana/provisioning/datasources/datasources.yml" \
           /etc/grafana/provisioning/datasources/ca6.yml 0640 grafana && gf_changed=1
  put_text "$CFG/grafana/provisioning/dashboards/dashboards.yml" \
           /etc/grafana/provisioning/dashboards/ca6.yml 0640 grafana && gf_changed=1
  install -d -o grafana -g grafana -m 0755 /var/lib/grafana/dashboards
  for f in "$CFG"/grafana/dashboards/*.json; do
    [ -e "$f" ] || continue
    python3 -m json.tool "$f" >/dev/null             # never install a broken dashboard
    put_text "$f" "/var/lib/grafana/dashboards/$(basename "$f")" 0644 grafana || true
  done
  systemctl enable --quiet grafana-server
  if [ "$gf_changed" = 1 ]; then systemctl restart grafana-server; else systemctl start grafana-server; fi

  for _ in $(seq 1 60); do
    curl -fs http://localhost:3000/api/health >/dev/null && break
    sleep 2
  done
  curl -fs http://localhost:3000/api/health >/dev/null \
    || { echo "[monitor] Grafana nao arrancou. Ver: journalctl -u grafana-server -n 50" >&2; exit 1; }
  # Admin password from part2/secrets/grafana_admin_password (generated by the Vagrantfile, never committed)
  GCLI=/usr/sbin/grafana-cli
  [ -x "$GCLI" ] || GCLI="/usr/sbin/grafana cli"
  runuser -u grafana -- $GCLI --homepath /usr/share/grafana --config /etc/grafana/grafana.ini \
    admin reset-admin-password "$GRAFANA_PASSWORD" >/dev/null 2>&1 \
    || echo "[monitor] AVISO: nao foi possivel definir a password do admin do Grafana" >&2
fi

# ---------------------------------------------------------------- 5. Firewall
ufw default deny incoming  >/dev/null
ufw default allow outgoing >/dev/null
ufw allow 22/tcp >/dev/null
ufw allow 9090/tcp comment 'Prometheus UI/API' >/dev/null
[ "$HAS_AM" = 1 ] && ufw allow 9093/tcp comment 'Alertmanager UI/API' >/dev/null
[ "$HAS_GF" = 1 ] && ufw allow 3000/tcp comment 'Grafana UI' >/dev/null
ufw --force enable >/dev/null
ufw status numbered

# ---------------------------------------------------------------- 6. Health checks
wait_ready() { # wait_ready <name> <url>
  for _ in $(seq 1 30); do curl -fs "$2" >/dev/null && { echo "[monitor] $1 UP"; return 0; }; sleep 1; done
  echo "[monitor] $1 nao responde em $2" >&2; return 1
}
wait_ready Prometheus http://localhost:9090/-/ready
curl -fs http://localhost:9090/api/v1/rules | python3 -c '
import json, sys
groups = json.load(sys.stdin)["data"]["groups"]
rec = sum(1 for g in groups for r in g["rules"] if r["type"] == "recording")
alr = sum(1 for g in groups for r in g["rules"] if r["type"] == "alerting")
print("[monitor] Regras carregadas: %d recording, %d alerting" % (rec, alr))
'
if [ "$HAS_AM" = 1 ]; then
  wait_ready Alertmanager http://localhost:9093/-/ready
  sleep 5   # Prometheus discovers the Alertmanager on its first rule evaluation
  curl -fs http://localhost:9090/api/v1/alertmanagers | python3 -c '
import json, sys
am = json.load(sys.stdin)["data"]["activeAlertmanagers"]
print("[monitor] Alertmanagers ligados ao Prometheus: %s" % [a["url"] for a in am])
'
fi
if [ "$HAS_GF" = 1 ]; then
  curl -fs -u "admin:$GRAFANA_PASSWORD" "http://localhost:3000/api/search?type=dash-db" | python3 -c '
import json, sys
print("[monitor] Dashboards provisionados no Grafana: %s" % [d["title"] for d in json.load(sys.stdin)])
' || echo "[monitor] AVISO: nao foi possivel listar os dashboards do Grafana" >&2
fi

summary() {
  curl -fs http://localhost:9090/api/v1/targets | python3 -c '
import json, sys
targets = json.load(sys.stdin)["data"]["activeTargets"]
for t in sorted(targets, key=lambda t: (t["labels"]["job"], t["labels"]["instance"])):
    l = t["labels"]
    print("  %-13s%-9s%-15s%-15s%-8s%s" % (l["job"], l["instance"], l.get("tier", ""), l.get("group", ""), t["health"], t.get("lastError", "")))
down = [t for t in targets if t["health"] != "up"]
sys.exit(1 if down else 0)
'
}
# Wait for at least one scrape of every target (scrape interval is 10-15 s)
for _ in $(seq 1 12); do
  if summary >/dev/null 2>&1; then
    summary
    echo "[monitor] Todos os targets UP."
    echo "[monitor]   Prometheus   http://localhost:9090/classic/targets"
    [ "$HAS_AM" = 1 ] && echo "[monitor]   Alertmanager http://localhost:9093"
    [ "$HAS_GF" = 1 ] && echo "[monitor]   Grafana      http://localhost:3000  (admin / part2/secrets/grafana_admin_password)"
    exit 0
  fi
  sleep 5
done
summary || true
echo "[monitor] Ha targets que nao estao UP (ver tabela acima)" >&2
exit 1