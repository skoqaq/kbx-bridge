#!/bin/sh
# Install an idempotent busybox crond entry on KernelSU / APatch / Magisk devices.
set -eu

ROLE=""
SCHEDULE="0 */12 * * *"
STATE_DIR="/data/adb/sync-keybox"
CONFIG="/data/adb/sync-keybox/sync-keybox.env"
PROVISION=0

usage() {
  echo "Usage: $0 --role <push|pull|both> [--schedule \"0 */12 * * *\"] [--config <file>] [--state-dir <dir>] [--provision]" >&2
  exit 1
}

while [ $# -gt 0 ]; do
  case "$1" in
    --role) ROLE="$2"; shift 2 ;;
    --schedule) SCHEDULE="$2"; shift 2 ;;
    --config) CONFIG="$2"; shift 2 ;;
    --state-dir) STATE_DIR="$2"; shift 2 ;;
    --provision) PROVISION=1; shift ;;
    -h|--help) usage ;;
    *) echo "Unknown argument: $1" >&2; usage ;;
  esac
done

install_one() {
  r="$1"
  sched="$2"
  script="$STATE_DIR/${r}-keybox.sh"
  log_file="$STATE_DIR/sync-${r}.log"
  extra=""
  if [ "$r" = "push" ] && [ "$PROVISION" -eq 1 ]; then
    extra=" --provision"
  fi
  line="$sched /bin/sh $script --config $CONFIG$extra >> $log_file 2>&1 # sync-keybox-${r}"
  touch "$CRON_FILE"
  grep -v "# sync-keybox-${r}$" "$CRON_FILE" > "${CRON_FILE}.tmp" || true
  printf '%s\n' "$line" >> "${CRON_FILE}.tmp"
  mv -f "${CRON_FILE}.tmp" "$CRON_FILE"
  chmod 600 "$CRON_FILE"
  echo "  $line"
}

CRON_DIR="$STATE_DIR/cron"
CRON_FILE="$CRON_DIR/root"
mkdir -p "$CRON_DIR"

echo "Installed cron entry in $CRON_FILE:"
case "$ROLE" in
  push) install_one "push" "$SCHEDULE" ;;
  pull) install_one "pull" "$SCHEDULE" ;;
  both)
    install_one "push" "$SCHEDULE"
    install_one "pull" "$SCHEDULE"
    ;;
  *) usage ;;
esac

echo "Start busybox crond in your boot script (service.d):"
echo "  /data/adb/ksu/bin/busybox crond -c $CRON_DIR"
