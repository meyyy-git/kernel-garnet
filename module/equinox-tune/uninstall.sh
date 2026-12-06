#!/system/bin/sh
MODDIR=${0%/*}
sh $MODDIR/tune.sh stop
rm -rf /data/adb/equinox_tune /dev/equinox_tune.*
