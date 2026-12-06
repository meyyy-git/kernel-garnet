#!/system/bin/sh
MODDIR=${0%/*}
sh $MODDIR/tune.sh stop
pm uninstall id.equinox.tune >/dev/null 2>&1
rm -rf /data/adb/equinox_tune /dev/equinox_tune.*
