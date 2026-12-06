#!/system/bin/sh
MODDIR=${0%/*}
D=/data/adb/equinox_tune

# Safe mode: service.sh resets the counter once boot completes. Two boots in a row that never
# got there and the module disables itself on the third.
n=$(cat $D/bootcount 2>/dev/null); n=$((${n:-0} + 1))
echo $n > $D/bootcount
if [ $n -ge 3 ]; then
  touch $MODDIR/disable
  echo "$(date '+%m-%d %H:%M:%S') safe mode: $((n - 1)) boots did not complete, module disabled" >> $D/tune.log
  echo 0 > $D/bootcount
  exit 0
fi

# zram algorithm must be set before the device gets a size, which happens later in boot.
ZRAM=1; ZRAM_ALGO=lz4
[ -f $D/config.sh ] && . $D/config.sh
Z=/sys/block/zram0
if [ "$ZRAM" = 1 ] && [ -d $Z ] && [ "$(cat $Z/disksize)" = 0 ]; then
  grep -qw "$ZRAM_ALGO" $Z/comp_algorithm && echo "$ZRAM_ALGO" > $Z/comp_algorithm
fi
