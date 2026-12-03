#!/usr/bin/env bash
set -euo pipefail

# One-command connector: Suricata + CrowdSec -> mikrotik-mcp-gateway
# Usage:
#   sudo bash connect-mcp.sh <GATEWAY_URL> <INGEST_TOKEN>
# Example:
#   sudo bash connect-mcp.sh http://192.168.200.2:3000 f2c638ed...

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
  echo "ERROR: Run as root (sudo)." >&2
  exit 1
fi

GATEWAY_URL="${1:-}"
INGEST_TOKEN="${2:-}"

if [[ -z "$GATEWAY_URL" ]]; then
  read -r -p "mikrotik-mcp-gateway URL (e.g. http://192.168.200.2:3000): " GATEWAY_URL
fi
if [[ -z "$INGEST_TOKEN" ]]; then
  read -r -s -p "Ingest Bearer token: " INGEST_TOKEN
  echo
fi

GATEWAY_URL="${GATEWAY_URL%/}"
if [[ "$GATEWAY_URL" != */api/ingest/alerts ]]; then
  INGEST_URL="${GATEWAY_URL}/api/ingest/alerts"
  HEALTH_URL="${GATEWAY_URL}/healthz"
else
  INGEST_URL="$GATEWAY_URL"
  HEALTH_URL="${GATEWAY_URL%/api/ingest/alerts}/healthz"
fi

if [[ -z "$INGEST_TOKEN" ]]; then
  echo "ERROR: Ingest token is required." >&2
  exit 1
fi

echo "[1/4] Checking gateway health: $HEALTH_URL"
if command -v curl >/dev/null 2>&1; then
  curl -fsS --max-time 5 "$HEALTH_URL" || { echo "WARN: /healthz check failed (continuing anyway)" >&2; }
  echo
fi

echo "[2/4] Writing /etc/crowdsec/notifications/http.yaml"
mkdir -p /etc/crowdsec/notifications
cat > /etc/crowdsec/notifications/http.yaml <<EOF
type: http
name: http_default
log_level: info
group_wait: 5s
group_threshold: 10
max_retry: 3
timeout: 5s

format: |
  {{.|toJson}}

url: ${INGEST_URL}
method: POST

headers:
  Authorization: Bearer ${INGEST_TOKEN}
  Content-Type: application/json
EOF
chmod 0600 /etc/crowdsec/notifications/http.yaml

echo "[3/4] Ensuring http_default is enabled in /etc/crowdsec/profiles.yaml"
if [[ -f /etc/crowdsec/profiles.yaml ]]; then
  if ! grep -q "http_default" /etc/crowdsec/profiles.yaml; then
    cat >> /etc/crowdsec/profiles.yaml <<'EOF'

notifications:
  - http_default
EOF
  fi
fi

echo "[4/4] Reloading CrowdSec and testing webhook..."
systemctl restart crowdsec
sleep 2
cscli notifications test http_default

echo "OK: CrowdSec -> ${INGEST_URL} connected."
