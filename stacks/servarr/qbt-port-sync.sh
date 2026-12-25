#!/bin/sh
# Syncs gluetun's ProtonVPN forwarded port into qBittorrent's listening port.
# ProtonVPN assigns a random port that can change on reconnect, and qBittorrent
# resets to TORRENTING_PORT on every start, so each poll compares qBittorrent's
# actual listen_port with gluetun's port file and corrects any difference.

PORT_FILE="/gluetun/forwarded_port"
QBT_URL="http://localhost:8080"
INTERVAL=60

api_down=""

log() {
  echo "$(date '+%Y-%m-%d %H:%M:%S') $1"
}

actual_port() {
  curl -s --max-time 10 "$QBT_URL/api/v2/app/preferences" 2>/dev/null \
    | sed -n 's/.*"listen_port":\([0-9]*\).*/\1/p'
}

while true; do
  if [ -s "$PORT_FILE" ]; then
    port=$(cat "$PORT_FILE" 2>/dev/null | tr -d '[:space:]')

    case "$port" in
      ''|*[!0-9]*) port="" ;;
    esac

    if [ -n "$port" ]; then
      actual=$(actual_port)

      if [ -z "$actual" ]; then
        # qBittorrent is starting or unreachable; retry next cycle, log once.
        if [ -z "$api_down" ]; then
          log "qBittorrent API unavailable, will retry"
          api_down=1
        fi
      else
        api_down=""
        if [ "$actual" != "$port" ]; then
          curl -s --max-time 10 \
            --data "json={\"listen_port\":$port,\"random_port\":false,\"upnp\":false}" \
            "$QBT_URL/api/v2/app/setPreferences" >/dev/null 2>&1
          verified=$(actual_port)
          if [ "$verified" = "$port" ]; then
            log "synced qBittorrent listen_port $actual -> $port"
          else
            log "failed to set port $port (qBittorrent reports ${verified:-nothing}), will retry"
          fi
        fi
      fi
    fi
  fi
  sleep "$INTERVAL"
done
