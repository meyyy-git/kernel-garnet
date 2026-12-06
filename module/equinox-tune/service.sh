#!/system/bin/sh
MODDIR=${0%/*}
until [ "$(getprop sys.boot_completed)" = 1 ]; do sleep 2; done
echo 0 > /data/adb/equinox_tune/bootcount
# Toast helper: installed by customize.sh, but pm can fail during install from recovery.
pm path id.equinox.tune >/dev/null 2>&1 || pm install -r $MODDIR/toast.apk >/dev/null 2>&1
sh $MODDIR/tune.sh start
