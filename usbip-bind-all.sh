#!/usr/bin/env bash
# ============================================================================
#  Run on the OFFICE USB/IP SERVER (xaver-ThinkCentre-M720t, Ubuntu) with sudo.
#
#  "Rebind all": (re)binds every lab USB device to usbip-host so the Windows
#  client can attach it. This is the SERVER counterpart to
#  usbip-bind-all.ps1 (which runs on the client and attaches).
#
#  Why not "usbip bind" every device blindly? Because:
#    * the root hub / host controllers / hubs cannot (and must not) be exported;
#    * binding the server's own keyboard/mouse/storage would disconnect them.
#  So we bind by a VID:PID allowlist of the known lab instruments only.
#
#  Usage:
#    sudo bash usbip-bind-all.sh              # bind (idempotent; safe to re-run)
#    sudo bash usbip-bind-all.sh --dry-run    # show what WOULD be bound
#    sudo bash usbip-bind-all.sh --persist    # also install a systemd unit that
#                                             #   re-runs this on every boot
#
#  The most common reason a device "never appears" on the client is that it is
#  NOT bound here. Re-run this script (or rely on --persist) after any server
#  reboot or device re-plug.
# ============================================================================
set -euo pipefail

# ---- Lab devices to export, by VID:PID (case-insensitive) ----
# Matched against "usbip list -l". Add new instruments here as needed.
# VID:PID is stable; bus-IDs are NOT (they change on re-plug).
ALLOWLIST=(
  '0c72:000c'   # PEAK PCAN-USB
  '0483:5740'   # STMicroelectronics Virtual COM Port (x2: COM19 + COM20)
  '0403:6015'   # FTDI FT231X Bridge (I2C/SPI/UART/FIFO)
  '0403:6001'   # FTDI FT232 Serial (UART) (x2)
  '152a:8427'   # Thesycon SiE Multiinterface
  'c251:2740'   # Keil ULINKpro D (debugger)
  '0bda:0129'   # Realtek RTS5129 card reader (exported; the CLIENT excludes it)
)

USBIP_BIN="$(command -v usbip || echo usbip)"
DRY_RUN=0
PERSIST=0

for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    --persist) PERSIST=1 ;;
    *) echo "Unknown argument: $arg" >&2; exit 2 ;;
  esac
done

is_allowed() {
  local v="${1,,}" a
  for a in "${ALLOWLIST[@]}"; do
    [[ "${a,,}" == "$v" ]] && return 0
  done
  return 1
}

echo "== usbip-host kernel module =="
if modprobe usbip-host 2>/dev/null; then
  echo "  ok"
else
  echo "  modprobe usbip-host FAILED" >&2
  echo "  -> install: sudo apt install linux-tools-generic linux-cloud-tools-generic" >&2
fi

echo "== usbipd daemon =="
if pgrep -x usbipd >/dev/null 2>&1; then
  echo "  already running"
elif command -v usbipd >/dev/null 2>&1; then
  usbipd -D && echo "  started"
else
  echo "  WARNING: usbipd not found on PATH" >&2
fi

echo "== Scanning local USB devices (usbip list -l) =="
bound=0
already=0
failed=0

while IFS= read -r line; do
  if [[ "$line" =~ ^\ -[[:space:]]busid[[:space:]]([0-9]+-[0-9.]+)[[:space:]]\(([0-9a-fA-F]{4}:[0-9a-fA-F]{4})\) ]]; then
    busid="${BASH_REMATCH[1]}"
    vidpid="${BASH_REMATCH[2],,}"

    is_allowed "$vidpid" || continue

    # A device already bound to usbip-host (whether attached or just exported)
    # must not be re-bound; re-binding would churn it.
    driver="$(readlink -f "/sys/bus/usb/devices/${busid}/driver" 2>/dev/null || true)"
    if [[ "$driver" == */usbip-host ]]; then
      echo "  already bound: $busid ($vidpid)"
      already=$((already + 1))
      continue
    fi

    if [[ $DRY_RUN -eq 1 ]]; then
      echo "  would bind:    $busid ($vidpid)"
      continue
    fi

    if out="$("$USBIP_BIN" bind -b "$busid" 2>&1)"; then
      echo "  bound:         $busid ($vidpid)"
      bound=$((bound + 1))
    else
      echo "  FAILED:        $busid ($vidpid) -> $out" >&2
      failed=$((failed + 1))
    fi
  fi
done < <("$USBIP_BIN" list -l 2>/dev/null)

echo ""
echo "== Summary =="
echo "  bound:         $bound"
echo "  already bound: $already"
echo "  failed:        $failed"
if [[ $failed -gt 0 ]]; then
  echo "  (see the FAILED lines above for why each bind was rejected)"
fi

if [[ $PERSIST -eq 1 ]]; then
  echo ""
  echo "== Installing boot-time rebind unit =="
  script="$(readlink -f "$0")"
  unit=/etc/systemd/system/usbip-bindall.service
  cat > "$unit" <<EOF
[Unit]
Description=Bind lab USB devices to usbip-host
After=systemd-udev-settle.service
Wants=systemd-udev-settle.service

[Service]
Type=oneshot
ExecStart=/bin/bash ${script}
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable usbip-bindall.service
  echo "  installed and enabled: usbip-bindall.service"
  echo "  (re-runs this script on every boot, so usbip bind survives reboots)"
fi

echo ""
echo "Verify from the client:"
echo '  & "C:\Program Files\usbip\usbip.exe" list -r xaver-ThinkCentre-M720t'
