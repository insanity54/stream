#!/usr/bin/env bash
# wifi_failover.sh - Monitor WiFi adapters and show status for fault tolerance.
# Pair with a retrying RTMP/stream process that has STALL_TIMEOUT=60 so a
# frozen ffmpeg is killed within ~1 minute and reconnects automatically.
#
# To bring up the backup adapter, run once with sudo:
#   sudo nmcli device wifi connect G5 ifname wlx24ec99a751a4
#
# Usage:  ./wifi_failover.sh [interval_seconds]   (default: 30)

set -euo pipefail

PRIMARY="${WIFI_ADAPTER_1:-wlp2s0}"
BACKUP="${WIFI_ADAPTER_2:-wlx24ec99a751a4}"
INTERVAL="${1:-30}"

log() { echo "[$(date '+%F %T')] $*"; }

show_adapter() {
  local dev=$1 label=$2
  if [[ -d "/sys/class/net/$dev" ]]; then
    local state carrier
    state=$(cat "/sys/class/net/$dev/operstate" 2>/dev/null || echo unknown)
    carrier=$(cat "/sys/class/net/$dev/carrier" 2>/dev/null || echo '?')
    log "  $label $dev: operstate=$state carrier=$carrier"
  else
    log "  $label $dev: not present"
  fi
}

log "WiFi failover monitor started (primary=$PRIMARY backup=$BACKUP, interval=${INTERVAL}s)"
while true; do
  show_adapter "$PRIMARY" "primary"
  show_adapter "$BACKUP" "backup"
  sleep "$INTERVAL"
done