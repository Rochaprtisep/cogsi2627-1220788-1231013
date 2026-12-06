#!/usr/bin/env bash
# Every VM: Prometheus Node Exporter (host-level metrics on :9100). Idempotent.
# Each VM's own provisioning script owns its firewall policy; this script only adds
# the rule that lets the monitor VM (Prometheus) reach port 9100.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

: "${MONITOR_IP:?}"
PORT=9100

# --- 1. Package (Ubuntu 24.04 ships node_exporter 1.7 with its systemd unit and service user) ---
# --no-install-recommends: skip the optional textfile collectors (smartmontools, etc.), not needed here
if ! dpkg -s prometheus-node-exporter >/dev/null 2>&1; then
  echo "[node-exporter] A instalar prometheus-node-exporter"
  apt-get update -qq
  apt-get install -y -qq --no-install-recommends prometheus-node-exporter
else
  echo "[node-exporter] prometheus-node-exporter ja instalado"
fi
systemctl enable --quiet --now prometheus-node-exporter

# --- 2. Firewall: port 9100 only from the monitor VM (the rule is kept even while ufw is inactive) ---
if command -v ufw >/dev/null 2>&1; then
  ufw allow from "$MONITOR_IP" to any port "$PORT" proto tcp comment 'node_exporter from monitor VM' >/dev/null
  echo "[node-exporter] ufw: $PORT/tcp permitido a partir de $MONITOR_IP ($(ufw status | head -1))"
fi

# --- 3. Health check: the exporter answers with real host metrics ---
# grep without -q reads the whole output: with pipefail, "grep -q" would close the pipe early
# and curl would fail with exit code 23 (write error), making the check fail although the exporter is UP
for i in $(seq 1 20); do
  if curl -fs "http://localhost:$PORT/metrics" | grep '^node_cpu_seconds_total' >/dev/null; then
    echo "[node-exporter] UP em :$PORT ($(dpkg-query -W -f='${Version}' prometheus-node-exporter))"
    exit 0
  fi
  sleep 1
done
echo "[node-exporter] Nao responde em :$PORT. Ver: journalctl -u prometheus-node-exporter -n 50" >&2
exit 1
