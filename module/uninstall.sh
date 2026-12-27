#!/bin/sh
CRON_DIR="/data/adb/sync-keybox/cron"

# Stop running crond instance managed by this module
for pid in $(ps -ef 2>/dev/null | grep -F "crond -c $CRON_DIR" | grep -v grep | awk '{print $2}'); do
  kill "$pid" 2>/dev/null || true
done
if [ -x /data/adb/ksu/bin/busybox ]; then
  for pid in $(/data/adb/ksu/bin/busybox ps -ef 2>/dev/null | grep -F "crond -c $CRON_DIR" | grep -v grep | awk '{print $1}'); do
    kill "$pid" 2>/dev/null || true
  done
fi
