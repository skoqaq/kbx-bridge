#!/bin/sh
# Install an idempotent busybox crond entry on KernelSU / APatch / Magisk devices.
set -eu

ROLE=""
SCHEDULE="0 */12 * * *"
STATE_DIR="/data/adb/sync-keybox"
CONFIG="/data/adb/sync-keybox/sync-keybox.env"

usage() {
  echo "Usage: $0 --role <push|pull> [--schedule \"0 */12 * * *\"] [--config <file>]" >&2
  exit 1
}

while [ $# -gt 0 ]; do
  case "$1" in
    --role) ROLE="$2"; shift 2 ;;
    --schedule) SCHEDULE="$2"; shift 2 ;;
    --config) CONFIG="$2"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "Unknown argument: $1" >&2; usage ;;
  esac
done

case "$ROLE" in
  push) SCRIPT="$STATE_DIR/push-keybox.sh" ;;
  pull) SCRIPT="$STATE_DIR/pull-keybox.sh" ;;
  *) usage ;;
esac

CRON_DIR="$STATE_DIR/cron"
CRON_FILE="$CRON_DIR/root"
LOG_FILE="$STATE_DIR/sync-${ROLE}.log"
mkdir -p "$CRON_DIR"

LINE="$SCHEDULE /bin/sh $SCRIPT --config $CONFIG >> $LOG_FILE 2>&1 # sync-keybox-${ROLE}"
touch "$CRON_FILE"
grep -v "# sync-keybox-${ROLE}$" "$CRON_FILE" > "${CRON_FILE}.tmp" || true
printf '%s\n' "$LINE" >> "${CRON_FILE}.tmp"
mv -f "${CRON_FILE}.tmp" "$CRON_FILE"
chmod 600 "$CRON_FILE"

echo "Installed cron entry in $CRON_FILE:"
echo "  $LINE"
echo "Start busybox crond in your boot script (service.d):"
echo "  /data/adb/ksu/bin/busybox crond -c $CRON_DIR"
