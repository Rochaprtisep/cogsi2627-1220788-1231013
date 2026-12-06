#!/usr/bin/env bash
# Every VM (alternative solution): Zabbix agent 2 (7.0 LTS) in ACTIVE mode, replacing node_exporter.
# The agent connects to the Zabbix server (monitor:10051), registers itself (autoregistration) and
# sends the values of the items the server asks for (CPU, memory, disk, network, processes, ...).
# HostMetadata ("ca6 group=<group> role=<vm>") tells the server which host group and templates to
# give the new host (autoregistration actions in config/zabbix/setup.yaml). Idempotent.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

: "${MONITOR_IP:?}" "${AGENT_HOSTNAME:?}" "${AGENT_IP:?}" "${AGENT_METADATA:?}"
ZBX_VERSION=7.0
CONF=/etc/zabbix/zabbix_agent2.conf

# --- 1. Official Zabbix APT repository (Zabbix is not in the Ubuntu 24.04 archive) ---
zabbix_repo() {
  dpkg -s zabbix-release >/dev/null 2>&1 && return 0
  # shellcheck disable=SC1091
  . /etc/os-release
  local base="https://repo.zabbix.com/zabbix/$ZBX_VERSION"
  local deb="zabbix-release_latest_${ZBX_VERSION}+ubuntu${VERSION_ID}_all.deb"
  local tmp url
  tmp=$(mktemp -d)
  # The repository layout changed over time: try the current and the older path
  for url in "$base/ubuntu/pool/main/z/zabbix-release/$deb" "$base/release/ubuntu/pool/main/z/zabbix-release/$deb"; do
    if curl -fsSL --retry 3 -o "$tmp/zabbix-release.deb" "$url"; then
      echo "[zabbix-agent] Repositorio Zabbix $ZBX_VERSION: $url"
      dpkg -i "$tmp/zabbix-release.deb" >/dev/null
      rm -rf "$tmp"
      apt-get update -qq
      return 0
    fi
  done
  rm -rf "$tmp"
  echo "[zabbix-agent] ERRO: nao foi possivel descarregar $deb de repo.zabbix.com" >&2
  exit 1
}

if ! dpkg -s zabbix-agent2 >/dev/null 2>&1; then
  zabbix_repo
  echo "[zabbix-agent] A instalar zabbix-agent2"
  apt-get install -y -qq zabbix-agent2
else
  echo "[zabbix-agent] zabbix-agent2 ja instalado"
fi

# --- 2. Configuration: the package's file + a managed block (rendered from a pristine copy) ---
[ -f "$CONF.orig" ] || cp -p "$CONF" "$CONF.orig"
new=$(mktemp)
# Drop the package defaults of the parameters we manage (a parameter defined twice is an error)
sed -E '/^(Server|ServerActive|Hostname|HostInterface|HostMetadata)=/d' "$CONF.orig" > "$new"
cat >> "$new" <<EOF

# ---------------------------------------------------------------- CA6 (managed by provision/zabbix-agent.sh)
# Passive checks (server -> agent:10050) accepted only from the Zabbix server
Server=$MONITOR_IP
# Active checks: the agent connects to the Zabbix server (monitor:10051) and pushes the values
ServerActive=$MONITOR_IP
# Must be unique: it becomes the host name in Zabbix
Hostname=$AGENT_HOSTNAME
# Address registered for the host (the private network, not the NAT interface)
HostInterface=$AGENT_IP
# Read by the autoregistration actions: host group (edge/backend/data/observability) and templates
HostMetadata=$AGENT_METADATA
EOF
changed=0
if ! cmp -s "$new" "$CONF"; then
  install -o root -g root -m 0644 "$new" "$CONF"
  changed=1
  echo "[zabbix-agent] Atualizado: $CONF"
fi
rm -f "$new"

systemctl enable --quiet zabbix-agent2
if [ "$changed" = 1 ]; then systemctl restart zabbix-agent2; else systemctl start zabbix-agent2; fi

# --- 3. Firewall: passive port only from the monitor VM (active checks are outgoing connections) ---
if command -v ufw >/dev/null 2>&1; then
  ufw allow from "$MONITOR_IP" to any port 10050 proto tcp comment 'Zabbix agent from monitor VM' >/dev/null
  echo "[zabbix-agent] ufw: 10050/tcp permitido a partir de $MONITOR_IP ($(ufw status | head -1))"
fi

# --- 4. Health check: the agent runs and can read host metrics locally ---
for _ in $(seq 1 20); do
  if systemctl is-active --quiet zabbix-agent2 \
     && zabbix_agent2 -c "$CONF" -t 'vm.memory.size[pavailable]' 2>/dev/null | grep -q '\[[a-z]|[0-9]'; then
    echo "[zabbix-agent] UP ($(zabbix_agent2 -V | head -1)): Hostname=$AGENT_HOSTNAME, HostMetadata='$AGENT_METADATA'"
    echo "[zabbix-agent] Checks ativos para $MONITOR_IP:10051 (o host aparece no Zabbix quando o servidor estiver pronto)"
    exit 0
  fi
  sleep 1
done
echo "[zabbix-agent] O agente nao arrancou. Ver: journalctl -u zabbix-agent2 -n 50" >&2
exit 1
