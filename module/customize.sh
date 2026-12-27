#!/bin/sh
ui_print "- Installing KBX Bridge (kbx-bridge)"
ui_print "- Preserving existing /data/adb/sync-keybox state and config"

set_perm "$MODPATH/service.sh" 0 0 0755
set_perm "$MODPATH/uninstall.sh" 0 0 0755

if [ -d /data/adb/sync-keybox ]; then
  ui_print "- Found /data/adb/sync-keybox"
else
  ui_print "! Warning: /data/adb/sync-keybox not found yet; deploy scripts/config before next boot"
fi
