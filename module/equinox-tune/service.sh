#!/system/bin/sh
MODDIR=${0%/*}
until [ "$(getprop sys.boot_completed)" = 1 ]; do sleep 2; done
echo 0 > /data/adb/equinox_tune/bootcount
sh $MODDIR/tune.sh start
