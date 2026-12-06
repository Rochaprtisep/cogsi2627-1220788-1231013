#!/usr/bin/env bash
# monitor VM: Prometheus server, configured from config/prometheus/prometheus.yml. Idempotent.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

CONF=/etc/prometheus/prometheus.yml
SRC=/vagrant/config/prometheus/prometheus.yml

# --- 1. Packages (Ubuntu 24.04 ships Prometheus 2.45 LTS with promtool and a systemd unit) ---
# Note: the Debian/Ubuntu package only includes the classic web UI, served at /classic/ (graph, targets, config)
missing=""
for p in prometheus curl ufw python3; do
  dpkg -s "$p" >/dev/null 2>&1 || missing="$missing $p"
done
if [ -n "$missing" ]; then
  echo "[monitor] A instalar:$missing"
  apt-get update -qq
  apt-get install -y -qq --no-install-recommends $missing
else
  echo "[monitor] Todos os pacotes ja estao instalados - nada a fazer"
fi

# --- 2. Configuration as code: validate first, install and restart only if it changed ---
new=$(mktemp --suffix=.yml)
tr -d '\r' < "$SRC" > "$new"          # the file may come from a Windows working copy
promtool check config "$new"          # never install a broken configuration
if ! cmp -s "$new" "$CONF"; then
  install -o root -g root -m 0644 "$new" "$CONF"
  systemctl enable --quiet prometheus
  systemctl restart prometheus
  echo "[monitor] prometheus.yml atualizado - Prometheus reiniciado"
else
  systemctl enable --quiet --now prometheus
  echo "[monitor] prometheus.yml sem alteracoes"
fi
rm -f "$new"

# --- 3. Firewall: SSH for Vagrant and the Prometheus UI (reached from the host through the forwarded port) ---
ufw default deny incoming  >/dev/null
ufw default allow outgoing >/dev/null
ufw allow 22/tcp >/dev/null
ufw allow 9090/tcp comment 'Prometheus UI/API' >/dev/null
ufw --force enable >/dev/null
ufw status numbered

# --- 4. Health checks: Prometheus is ready, then every target has been scraped successfully ---
for i in $(seq 1 30); do
  curl -fs http://localhost:9090/-/ready >/dev/null && break
  sleep 1
done
curl -fs http://localhost:9090/-/ready >/dev/null || { echo "[monitor] Prometheus nao arrancou. Ver: journalctl -u prometheus -n 50" >&2; exit 1; }
echo "[monitor] Prometheus UP"

summary() {
  curl -fs http://localhost:9090/api/v1/targets | python3 -c '
import json, sys
targets = json.load(sys.stdin)["data"]["activeTargets"]
for t in sorted(targets, key=lambda t: (t["labels"]["job"], t["labels"]["instance"])):
    l = t["labels"]
    print("  %-11s%-9s%-16s%-8s%s" % (l["job"], l["instance"], l.get("tier", ""), t["health"], t.get("lastError", "")))
down = [t for t in targets if t["health"] != "up"]
sys.exit(1 if down else 0)
'
}
# Wait for at least one scrape of every target (scrape interval is 10-15 s)
for i in $(seq 1 12); do
  if summary >/dev/null 2>&1; then
    summary
    echo "[monitor] Todos os targets UP. Abre http://localhost:9090/classic/targets no host"
    exit 0
  fi
  sleep 5
done
summary || true
echo "[monitor] Ha targets que nao estao UP (ver tabela acima)" >&2
exit 1
