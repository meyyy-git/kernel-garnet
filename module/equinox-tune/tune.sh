#!/system/bin/sh
# Equinox Tune daemon: game profile, tiered thermal control, touch, I/O.
#   tune.sh start   start the daemon (replaces a running one)
#   tune.sh stop    stop it and hand thermal control back to mi_thermald
#   tune.sh test    run the logic self-checks
D=/data/adb/equinox_tune
CFG=$D/config.sh
GAMES=$D/games.txt
LABELS=$D/labels.txt
LOG=$D/tune.log
ST=/dev/equinox_tune.status
PID=/dev/equinox_tune.pid
P4=/sys/devices/system/cpu/cpufreq/policy4
GPU=/sys/class/kgsl/kgsl-3d0/max_pwrlevel
TM=/sys/class/thermal/thermal_message
UCLAMP=/dev/cpuctl/top-app/cpu.uclamp.min
UC_SAVE=/dev/equinox_tune.uclamp
# Board temperature from the quiet_therm skin sensor. thermal_message/board_sensor_temp is written by
# mi_thermald, so it froze while Equinox Tune had mi_thermald stopped (7 Dec 2026).
BOARD=$TM/board_sensor_temp
for z in /sys/class/thermal/thermal_zone*; do
  [ "$(cat $z/type 2>/dev/null)" = quiet_therm ] && { BOARD=$z/temp; break; }
done

log() {
  [ -f $LOG ] && [ "$(stat -c %s $LOG)" -gt 262144 ] && mv -f $LOG $LOG.1
  echo "$(date '+%m-%d %H:%M:%S') $*" >> $LOG
}

# clamp <value> <min> <max> [default]: non-numbers fall back to the default
clamp() {
  case "$1" in ''|*[!0-9]*) echo "${4:-$2}"; return ;; esac
  if [ "$1" -lt "$2" ]; then echo "$2"; elif [ "$1" -gt "$3" ]; then echo "$3"; else echo "$1"; fi
}

load_cfg() {
  BOOST=1 THERMAL=1 TOUCH=1 IO=1 ZRAM=1 TOAST=1 UCLAMP_MIN=10 NOLIMIT=0 CHARGE_NOLIMIT=0
  WARM_BATT=440 WARM_BOARD=49000 HOT_BATT=470 HOT_BOARD=53000
  BIG_CAP=1900800 GPU_CAP=3 HOT_BIG_CAP=1651200 HOT_GPU_CAP=4 IO_SCHED=adios
  [ -f $CFG ] && . $CFG
  # Safe ranges: the upper bounds keep the battery below ~48 C and the board below 55 C.
  UCLAMP_MIN=$(clamp "$UCLAMP_MIN" 0 30 10)
  WARM_BATT=$(clamp "$WARM_BATT" 380 460 440)
  HOT_BATT=$(clamp "$HOT_BATT" $((WARM_BATT + 10)) 480 470)
  WARM_BOARD=$(clamp "$WARM_BOARD" 42000 51000 49000)
  HOT_BOARD=$(clamp "$HOT_BOARD" $((WARM_BOARD + 2000)) 55000 53000)
  GPU_CAP=$(clamp "$GPU_CAP" 0 5 3)
  BIG_CAP=$(clamp "$BIG_CAP" 1344000 9999999 1900800)
  # Only a frequency the hardware actually offers, otherwise the kernel rounds it unpredictably.
  grep -qw "$BIG_CAP" $P4/scaling_available_frequencies 2>/dev/null || BIG_CAP=1900800
  # Hot caps are never looser than the warm caps.
  HOT_GPU_CAP=$(clamp "$HOT_GPU_CAP" "$GPU_CAP" 6 4)
  HOT_BIG_CAP=$(clamp "$HOT_BIG_CAP" 1190400 "$BIG_CAP" 1651200)
  grep -qw "$HOT_BIG_CAP" $P4/scaling_available_frequencies 2>/dev/null || HOT_BIG_CAP=1651200
  [ "$HOT_BIG_CAP" -gt "$BIG_CAP" ] && HOT_BIG_CAP=$BIG_CAP
}

# decide <game 0/1> <plugged 0/1> <batt deci-C> <board milli-C> <tier>  -> new tier
#   0 cool (mi_thermald off, full speed), 1 warm (off, capped), 2 hot (off, capped harder),
#   3 emergency (mi_thermald on), 9 normal (not gaming or charging: mi_thermald on).
#   Hysteresis 1.5 C on the way down. Emergency at battery 50.0 C or board 55 C, held until
#   battery < 47.0 C and board < 53 C. mi_thermald throttles to ~960 MHz, so it is the last resort.
#   CHARGE_NOLIMIT=1 treats charging like battery. NOLIMIT=1 skips warm/hot, keeps the emergency.
decide() {
  [ "$CHARGE_NOLIMIT" = 1 ] && set -- "$1" 0 "$3" "$4" "$5"
  if [ "$1" != 1 ] || [ "$2" = 1 ]; then echo 9; return; fi
  if [ "$3" -ge 500 ] || [ "$4" -ge 55000 ] || { [ "$5" = 3 ] && { [ "$3" -ge 470 ] || [ "$4" -ge 53000 ]; }; }; then
    echo 3; return
  fi
  if [ "$NOLIMIT" = 1 ]; then echo 0; return; fi
  s=$5; [ "$s" = 9 ] && s=0; [ "$s" = 3 ] && s=2
  if [ "$3" -ge "$HOT_BATT" ] || [ "$4" -ge "$HOT_BOARD" ]; then s=2
  elif [ "$s" = 2 ] && { [ "$3" -ge $((HOT_BATT - 15)) ] || [ "$4" -ge $((HOT_BOARD - 1500)) ]; }; then s=2
  elif [ "$3" -ge "$WARM_BATT" ] || [ "$4" -ge "$WARM_BOARD" ]; then s=1
  elif [ "$s" -ge 1 ] && { [ "$3" -ge $((WARM_BATT - 15)) ] || [ "$4" -ge $((WARM_BOARD - 1500)) ]; }; then s=1
  else s=0; fi
  echo $s
}

# Package of the foreground game, empty if none. Mobile Legends renders in a sub-process
# (com.mobile.legends:UnityKillsMe) that sits in the top-app cpuset only while on screen; its main
# process stays in /background. So any top-app process named "<game>" or "<game>:*" counts.
# Shell builtins only: polling dumpsys every 3 s held the ActivityManager lock ~70 ms each time
# and caused periodic frame drops in game (7 Dec 2026).
fg_game() {
  [ -s $GAMES ] || return
  gl=" $(echo $(cat $GAMES)) "
  for p in $(cat /dev/cpuset/top-app/cgroup.procs 2>/dev/null); do
    c=""; read -r c < /proc/$p/cmdline 2>/dev/null; c=${c%%:*}
    [ -n "$c" ] && case "$gl" in *" $c "*) echo "$c"; return ;; esac
  done
}

limits() {  # limits <policy4 max kHz> <gpu max_pwrlevel>
  for p in /sys/devices/system/cpu/cpufreq/policy*; do
    chmod 644 $p/scaling_max_freq; cat $p/cpuinfo_max_freq > $p/scaling_max_freq
  done
  echo "$1" > $P4/scaling_max_freq
  echo "$2" > $GPU
  # mi_thermald does not release the GPU limit it wrote through the "gpu" cooling device.
  for c in /sys/class/thermal/cooling_device*; do
    [ "$(cat $c/type)" = gpu ] && echo 0 > $c/cur_state
  done
}

touch_tune() {
  irq=$(grep -m1 focaltech_ts /proc/interrupts | cut -d: -f1 | tr -d ' ')
  # CPU4-5: core_ctl keeps them online; CPU6-7 can be paused.
  [ -n "$irq" ] && echo 4-5 > /proc/irq/$irq/smp_affinity_list 2>/dev/null
  for d in /sys/bus/spi/drivers/focaltech_ts/spi*; do
    echo on > "$(readlink -f "$d")/../../../power/control" 2>/dev/null
  done
}

io_tune() {
  for q in /sys/block/sd?/queue; do
    grep -qw "$IO_SCHED" $q/scheduler 2>/dev/null && echo "$IO_SCHED" > $q/scheduler
  done
}

# Rescue Party (Android's recovery after repeated system crashes) can reset these two flags.
# This ROM has no setup wizard, so with them at 0 the launcher waits for one forever and the
# screen stays black (happened 6 Dec 2026 after a Treat Wheel crash loop).
guard_setup() {
  [ "$(settings get global device_provisioned)" = 1 ] || {
    settings put global device_provisioned 1; log "guard: device_provisioned was reset, restored to 1"; }
  [ "$(settings get secure user_setup_complete)" = 1 ] || {
    settings put secure user_setup_complete 1; log "guard: user_setup_complete was reset, restored to 1"; }
}

label_of() {  # app name saved by the WebUI, package name if unknown
  l=$(grep -m1 "^$1=" $LABELS 2>/dev/null | cut -d= -f2-)
  echo "${l:-$1}"
}

toast() {  # needs the id.equinox.tune helper app; a root shell cannot draw toasts itself
  am broadcast -f 32 -a id.equinox.tune.TOAST -n id.equinox.tune/.ToastReceiver --es text "$1" >/dev/null 2>&1
}

# Another thermal controller is running: the old service.d script or Encore. Fighting it would
# flip limits back and forth, so the matching part of Equinox Tune stays idle and says why.
conflicts() {
  c=""
  [ -f /dev/zixine_thermal.pid ] && kill -0 "$(cat /dev/zixine_thermal.pid)" 2>/dev/null && c="$c zixine_thermal"
  [ -d /data/adb/modules/encore ] && [ ! -f /data/adb/modules/encore/disable ] && c="$c encore"
  echo $c
}

main() {
  until [ "$(getprop sys.boot_completed)" = 1 ]; do sleep 2; done
  guard_setup
  load_cfg
  FULL=$(cat $P4/cpuinfo_max_freq)
  log "start: $(grep -c . $GAMES 2>/dev/null) games, boost=$BOOST thermal=$THERMAL touch=$TOUCH io=$IO"
  sleep 10  # let vendor init finish its own scheduler/IRQ writes
  [ "$IO" = 1 ] && io_tune && log "io: $(sed 's/.*\[\(.*\)\].*/\1/' /sys/block/sda/queue/scheduler)"
  tier=9; game=""; uc_saved=""; n=0
  while true; do
    load_cfg
    conf=$(conflicts)
    n=$((n + 1))
    # Touch: vendor init sometimes rewrites the IRQ affinity minutes after boot.
    [ "$TOUCH" = 1 ] && { [ $n -le 60 ] || [ $((n % 20)) = 0 ]; } && touch_tune
    [ $((n % 100)) = 0 ] && guard_setup  # every ~5 min

    g=$(fg_game)
    if [ "$g" != "$game" ]; then
      if [ -n "$g" ]; then
        log "game: $g"
        [ "$TOAST" = 1 ] && toast "Equinox Tune · game mode on: $(label_of "$g")"
        if [ "$BOOST" = 1 ] && [ -w $UCLAMP ] && ! echo "$conf" | grep -q encore; then
          uc_saved=$(cat $UCLAMP); echo "$uc_saved" > $UC_SAVE; echo "$UCLAMP_MIN" > $UCLAMP
        fi
        [ "$TOUCH" = 1 ] && touch_tune
      else
        log "game closed: $game"
        [ -n "$uc_saved" ] && echo "$uc_saved" > $UCLAMP; uc_saved=""; rm -f $UC_SAVE
      fi
      game=$g
    fi

    plugged=0
    [ "$(cat /sys/class/power_supply/usb/online)" = 1 ] && plugged=1
    case "$(cat /sys/class/power_supply/battery/status)" in Charging|Full) plugged=1 ;; esac
    bt=$(cat /sys/class/power_supply/battery/temp); bd=$(cat $BOARD)
    isgame=0; [ -n "$game" ] && isgame=1
    if [ "$THERMAL" = 1 ] && ! echo "$conf" | grep -q zixine_thermal; then
      s=$(decide $isgame $plugged "$bt" "$bd" $tier)
    else
      s=9
    fi

    # No limit: log temperatures about once a minute so the session peak is on record.
    [ "$NOLIMIT" = 1 ] && [ -n "$game" ] && [ $((n % 20)) = 0 ] && log "nolimit: battery=$bt board=$bd charging=$plugged"

    if [ "$s" != "$tier" ]; then
      case $s in
        0|1|2)
          { [ "$tier" = 9 ] || [ "$tier" = 3 ]; } && { stop mi_thermald; sleep 1; }
          case $s in
            0) limits "$FULL" 0 ;;
            1) limits "$BIG_CAP" "$GPU_CAP" ;;
            2) limits "$HOT_BIG_CAP" "$HOT_GPU_CAP" ;;
          esac ;;
        3|9)
          case $tier in 0|1|2) limits "$FULL" 0 ;; esac
          start mi_thermald ;;
      esac
      log "thermal: $tier -> $s battery=$bt board=$bd charging=$plugged"
      tier=$s
    elif [ "$s" = 1 ] && [ "$(cat $P4/scaling_max_freq)" != "$BIG_CAP" ]; then
      limits "$BIG_CAP" "$GPU_CAP"  # something rewrote the cap, or the setting changed; put it back
    elif [ "$s" = 2 ] && [ "$(cat $P4/scaling_max_freq)" != "$HOT_BIG_CAP" ]; then
      limits "$HOT_BIG_CAP" "$HOT_GPU_CAP"
    elif [ "$s" = 0 ] && [ "$(cat $P4/scaling_max_freq)" != "$FULL" ]; then
      limits "$FULL" 0
    fi

    {
      echo "game=$game"
      echo "game_label=$([ -n "$game" ] && label_of "$game")"
      echo "tier=$tier"
      echo "battery=$bt"
      echo "board=$bd"
      echo "charging=$plugged"
      echo "big_max=$(cat $P4/scaling_max_freq)"
      echo "big_cur=$(cat $P4/scaling_cur_freq)"
      echo "gpu_level=$(cat $GPU)"
      echo "gpu_mhz=$(($(cat /sys/class/kgsl/kgsl-3d0/gpuclk) / 1000000))"
      echo "uclamp=$(cat $UCLAMP 2>/dev/null)"
      echo "thermald=$(getprop init.svc.mi_thermald)"
      echo "nolimit=$NOLIMIT"
      echo "charge_nolimit=$CHARGE_NOLIMIT"
      echo "conflicts=$conf"
      echo "updated=$(date +%H:%M:%S)"
    } > $ST.tmp && mv -f $ST.tmp $ST
    sleep 3
  done
}

stop_daemon() {
  [ -f $PID ] && kill "$(cat $PID)" 2>/dev/null
  rm -f $PID
}

case "$1" in
loop)
  echo $$ > $PID
  main
  ;;
start)
  stop_daemon
  setsid sh "$0" loop </dev/null >/dev/null 2>&1 &
  ;;
stop)
  stop_daemon
  for p in /sys/devices/system/cpu/cpufreq/policy*; do cat $p/cpuinfo_max_freq > $p/scaling_max_freq; done
  echo 0 > $GPU
  [ -f $UC_SAVE ] && cat $UC_SAVE > $UCLAMP && rm -f $UC_SAVE
  start mi_thermald
  log "stopped"
  ;;
test)
  WARM_BATT=440 WARM_BOARD=49000 HOT_BATT=470 HOT_BOARD=53000 NOLIMIT=0 CHARGE_NOLIMIT=0
  t() { r=$(decide $1 $2 $3 $4 $5); [ "$r" = "$6" ] && echo "ok   decide $*" || { echo "FAIL decide $* -> $r"; fail=1; }; }
  t 0 0 400 44000 0 9   # not gaming
  t 1 1 400 44000 0 9   # charging
  t 1 0 400 44000 9 0   # game starts, cool
  t 1 0 440 44000 0 1   # battery 44.0 -> warm
  t 1 0 400 49500 0 1   # board 49.5 -> warm
  t 1 0 430 46000 1 1   # 43.0: still warm (hysteresis)
  t 1 0 420 46000 1 0   # 42.0 and board 46 -> cool
  t 1 0 470 46000 1 2   # battery 47.0 -> hot (our own caps)
  t 1 0 400 53000 1 2   # board 53 -> hot
  t 1 0 460 46000 2 2   # 46.0: still hot (hysteresis)
  t 1 0 450 46000 2 1   # 45.0 -> back to warm
  t 1 0 500 46000 2 3   # battery 50.0 -> emergency, mi_thermald
  t 1 0 400 55000 2 3   # board 55 -> emergency
  t 1 0 475 46000 3 3   # 47.5: emergency holds
  t 1 0 400 53500 3 3   # board 53.5: emergency holds
  t 1 0 465 46000 3 2   # 46.5 and board 46 -> hot, our caps again
  CHARGE_NOLIMIT=1
  t 1 1 400 44000 9 0   # charging treated as battery: cool
  t 1 1 450 44000 0 1   # charging, 45.0 -> warm
  t 0 1 400 44000 0 9   # not gaming: still normal
  NOLIMIT=1
  t 1 1 490 54000 1 0   # no limit: 49.0 / board 54 stays full speed
  t 1 0 500 46000 0 3   # emergency at battery 50.0
  t 1 0 480 46000 3 3   # 48.0: emergency holds
  t 1 0 465 46000 3 0   # 46.5 -> full speed again
  CHARGE_NOLIMIT=0
  t 1 1 400 44000 0 9   # no limit alone still hands charging to mi_thermald
  c() { r=$(clamp "$1" "$2" "$3" "$4"); [ "$r" = "$5" ] && echo "ok   clamp $*" || { echo "FAIL clamp $* -> $r"; fail=1; }; }
  c 500 380 460 440 460
  c 300 380 460 440 380
  c abc 380 460 440 440
  c "" 0 30 10 10
  c 45 0 30 10 30
  exit ${fail:-0}
  ;;
*)
  echo "usage: $0 start|stop|test"; exit 1
  ;;
esac
