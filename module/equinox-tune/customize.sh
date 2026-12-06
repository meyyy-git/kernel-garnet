# Installer (sourced by the root manager; MODPATH, ui_print and set_perm come from it).
D=/data/adb/equinox_tune
ENCORE_LIST=/data/adb/.config/encore/gamelist.json

ui_print " "
ui_print "  Equinox Tune for garnet"
ui_print " "

if [ "$(getprop ro.product.device)" != garnet ]; then
  ui_print "  ! Made for garnet (Redmi Note 13 Pro 5G / POCO X6 5G)."
  ui_print "  ! This device is $(getprop ro.product.device). Installing anyway; thermal"
  ui_print "  ! paths may not exist, in which case those parts stay idle."
fi

mkdir -p $D
# Settings and the game list live outside the module so updates keep them.
[ -f $D/config.sh ] || cp $MODPATH/config.default $D/config.sh
if [ ! -s $D/games.txt ]; then
  if [ -f $ENCORE_LIST ]; then
    # Top-level keys of Encore's game list are package names.
    grep -oE '^  "[A-Za-z0-9_.]+": \{' $ENCORE_LIST | cut -d'"' -f2 > $D/games.txt
    ui_print "  - Imported $(grep -c . $D/games.txt) games from Encore"
  fi
  [ -s $D/games.txt ] || echo com.mobile.legends > $D/games.txt
fi
echo 0 > $D/bootcount

if [ -d /data/adb/modules/encore ] && [ ! -f /data/adb/modules/encore/disable ]; then
  ui_print "  ! Encore is active. Disable it, otherwise Equinox Tune leaves"
  ui_print "  ! the game profile to Encore."
fi
if [ -f /data/adb/service.d/zixine_thermal.sh ]; then
  ui_print "  ! /data/adb/service.d/zixine_thermal.sh found. Remove it,"
  ui_print "  ! otherwise Equinox Tune leaves thermal control to it."
fi

# Helper app that draws the "game mode on" toast (no launcher icon).
if pm install -r $MODPATH/toast.apk >/dev/null 2>&1; then
  ui_print "  - Toast helper installed"
else
  ui_print "  ! Toast helper not installed now; retried on next boot"
fi

set_perm_recursive $MODPATH 0 0 0755 0644
set_perm $MODPATH/tune.sh 0 0 0755
set_perm_recursive $D 0 0 0700 0600
ui_print "  - Settings: open the module's WebUI in the manager"
