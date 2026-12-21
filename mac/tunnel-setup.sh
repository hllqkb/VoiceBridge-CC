#!/usr/bin/env bash
# Sets up public access for VoiceBridge through a Cloudflare Tunnel named "voicebridge".
# Usage: mac/tunnel-setup.sh <hostname> [port]
#   hostname  a name in a zone on your Cloudflare account, e.g. vb.example.com
#   port      VoiceBridge's http port (default 48627); the tunnel forwards to port+4 and port+5
# Needs cloudflared (brew install cloudflared) and a login (cloudflared tunnel login).
# Safe to run again: it reuses the tunnel and its credentials. It does not switch public access
# on; do that in the VoiceBridge window or menu.
set -euo pipefail

HOST="${1:-}"
PORT="${2:-48627}"
if [ -z "$HOST" ] || ! [[ "$PORT" =~ ^[0-9]+$ ]]; then
  echo "usage: $0 <hostname> [port]" >&2; exit 2
fi
HOST="$(printf '%s' "$HOST" | tr '[:upper:]' '[:lower:]')"
if ! [[ "$HOST" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$ ]]; then
  echo "not a host name: $HOST (no scheme, port or path)" >&2; exit 2
fi
CF="$(command -v cloudflared || true)"
for c in /opt/homebrew/bin/cloudflared /usr/local/bin/cloudflared; do [ -z "$CF" ] && [ -x "$c" ] && CF="$c"; done
if [ -z "$CF" ]; then echo "cloudflared not found: brew install cloudflared" >&2; exit 1; fi
if [ ! -f "$HOME/.cloudflared/cert.pem" ]; then
  echo "Not logged in to Cloudflare: run 'cloudflared tunnel login' first, then run this again." >&2; exit 1
fi

NAME=voicebridge
SUPPORT="$HOME/Library/Application Support/VoiceBridge"
mkdir -p "$SUPPORT"
CRED="$SUPPORT/tunnel-credentials.json"

# Reuse the tunnel if it exists; its credentials are wherever an earlier run put them.
tunnel_id() { local list; list="$("$CF" tunnel list --name "$NAME" --output json)"; printf '%s' "$list" | plutil -extract 0.id raw -o - - 2>/dev/null || true; }
ID="$(tunnel_id)"
if [ -z "$ID" ]; then
  "$CF" tunnel create --credentials-file "$CRED" "$NAME"
  ID="$(tunnel_id)"
  [ -n "$ID" ] || { echo "created the tunnel but cannot find its id" >&2; exit 1; }
elif [ ! -f "$CRED" ]; then
  if [ -f "$HOME/.cloudflared/$ID.json" ]; then cp "$HOME/.cloudflared/$ID.json" "$CRED"
  else "$CF" tunnel token --credentials-file "$CRED" "$NAME"; fi
fi
chmod 600 "$CRED"
"$CF" tunnel route dns --overwrite-dns "$NAME" "$HOST"

# /ws goes to the WebSocket listener, everything else for the host to the page listener.
# Both listen on 127.0.0.1 only. httpHostHeader pins the Host header VoiceBridge checks.
cat > "$SUPPORT/tunnel.yml" <<EOF
tunnel: $ID
credentials-file: "$CRED"
ingress:
  - hostname: $HOST
    path: ^/ws\$
    service: http://127.0.0.1:$((PORT + 5))
    originRequest:
      httpHostHeader: $HOST
  - hostname: $HOST
    service: http://127.0.0.1:$((PORT + 4))
    originRequest:
      httpHostHeader: $HOST
  - service: http_status:404
EOF
defaults write io.github.diegoyleowu.VoiceBridge publicHost "$HOST"
echo "Done: https://$HOST/ -> tunnel $NAME ($ID)."
echo "Turn on Public access in the VoiceBridge window or menu bar menu."
