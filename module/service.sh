#!/bin/sh
STATE_DIR="/data/adb/sync-keybox"
CRON_DIR="$STATE_DIR/cron"
ENV_FILE="$STATE_DIR/sync-keybox.env"
INSTALL_CRON="$STATE_DIR/install-cron.sh"

# Wait for boot completion (up to 120s)
count=0
while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ] && [ "$count" -lt 60 ]; do
  sleep 2
  count=$((count + 1))
done

# Locate busybox
BUSYBOX=""
for cand in /data/adb/ksu/bin/busybox /data/adb/magisk/busybox /data/adb/ap/bin/busybox; do
  if [ -x "$cand" ]; then
    BUSYBOX="$cand"
    break
  fi
done
if [ -z "$BUSYBOX" ] && command -v busybox >/dev/null 2>&1; then
  BUSYBOX="$(command -v busybox)"
fi
[ -n "$BUSYBOX" ] || exit 0

# Ensure crontab exists if scripts and config are present
if [ ! -s "$CRON_DIR/root" ] && [ -f "$INSTALL_CRON" ] && [ -f "$ENV_FILE" ]; then
  PRODUCER_MODEL="$(sed -n 's/^PRODUCER_MODEL=//p' "$ENV_FILE" | head -n 1 | tr -d '\r"'\''')"
  ACTUAL_MODEL="$(getprop ro.product.model 2>/dev/null | tr -d '\r')"
  if [ -n "$PRODUCER_MODEL" ] && [ "$ACTUAL_MODEL" = "$PRODUCER_MODEL" ]; then
    sh "$INSTALL_CRON" --role both --provision >/dev/null 2>&1 || true
  else
    sh "$INSTALL_CRON" --role pull >/dev/null 2>&1 || true
  fi
fi

[ -s "$CRON_DIR/root" ] || exit 0

# Avoid starting duplicate crond instances
if "$BUSYBOX" ps -ef 2>/dev/null | grep -F "crond -c $CRON_DIR" | grep -qv grep; then
  exit 0
fi
if ps -ef 2>/dev/null | grep -F "crond -c $CRON_DIR" | grep -qv grep; then
  exit 0
fi

"$BUSYBOX" crond -c "$CRON_DIR"
