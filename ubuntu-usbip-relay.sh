#!/usr/bin/env bash
# ============================================================================
#  Run on the Ubuntu PC (192.168.1.51) with sudo.
#  Relays USB/IP (TCP 3240) to the OFFICE USB/IP server over Tailscale, so the
#  Windows PC (192.168.1.158) can attach devices while at HOME.
#
#  Usage:
#    sudo bash ubuntu-usbip-relay.sh <office-server-tailnet-addr>
#  e.g.
#    sudo bash ubuntu-usbip-relay.sh 100.99.88.77
#    sudo bash ubuntu-usbip-relay.sh xaver-thinkcentre-m720t.your-tail.ts.net
# ============================================================================
set -euo pipefail

# ---- The OFFICE USB/IP server's Tailscale address ----
# Find it ON THIS MACHINE with:  tailscale status
SERVER="${1:-}"

if [ -z "$SERVER" ]; then
  echo "ERROR: pass the office server's Tailscale address as an argument." >&2
  echo "Usage: sudo bash $0 <office-server-tailnet-addr>" >&2
  echo "Find it with: tailscale status" >&2
  exit 1
fi

PORT=3240

echo "== [1/4] Installing socat =="
sudo apt-get update -y
sudo apt-get install -y socat

echo "== [2/4] Writing systemd relay unit (-> ${SERVER}:${PORT}) =="
sudo tee /etc/systemd/system/usbip-relay.service >/dev/null <<EOF
[Unit]
Description=USB/IP TCP relay to office server ${SERVER}:${PORT}
After=network-online.target tailscaled.service
Wants=network-online.target

[Service]
ExecStart=/usr/bin/socat TCP-LISTEN:${PORT},fork,reuseaddr TCP:${SERVER}:${PORT}
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

echo "== [3/4] Enable and start =="
sudo systemctl daemon-reload
sudo systemctl enable --now usbip-relay.service
sleep 2
sudo systemctl --no-pager status usbip-relay.service | head -n 15

echo "== [4/4] Firewall (ufw) =="
if command -v ufw >/dev/null 2>&1 && sudo ufw status 2>/dev/null | grep -q 'Status: active'; then
  sudo ufw allow from 192.168.1.0/24 to any port ${PORT} proto tcp
  echo "ufw: allowed 192.168.1.0/24 -> ${PORT}/tcp"
else
  echo "ufw not active - no rule needed."
fi

echo ""
echo "Check the relay is listening:"
echo "  sudo ss -tlnp | grep ${PORT}"
echo ""
echo "Then from the Windows PC:"
echo "  Test-NetConnection 192.168.1.51 -Port ${PORT}"
