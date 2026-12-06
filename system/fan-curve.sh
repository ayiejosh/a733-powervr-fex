#!/bin/sh
# Radxa A7A fan controller: quiet idle until 75C, 65-82C curve, full at 82C,
# full-speed release at 65C. Gradual PWM steps and filtered temperature.
set -u
INTERVAL=2
PWM=""
for h in /sys/class/hwmon/hwmon*; do
  [ -r "$h/name" ] || continue
  if [ "$(cat "$h/name" 2>/dev/null)" = "pwmfan" ] && [ -w "$h/pwm1" ]; then PWM="$h/pwm1"; break; fi
done
[ -z "$PWM" ] && { echo "fan-curve: pwmfan not found"; exit 1; }
set_pwm() { echo "$1" > "$PWM" 2>/dev/null; }
trap 'set_pwm 255; exit 0' TERM INT
trap 'set_pwm 255' EXIT

for z in /sys/class/thermal/thermal_zone*; do
  case "$(cat "$z/type" 2>/dev/null)" in
    cpul_thermal_zone|cpub_thermal_zone|gpu_thermal_zone)
      grep -qw user_space "$z/available_policies" 2>/dev/null && echo user_space > "$z/policy" 2>/dev/null ;;
  esac
done
POLICIES=""
for p in /sys/devices/system/cpu/cpufreq/policy*; do POLICIES="$POLICIES $p"; done
restore_clock() { for p in $POLICIES; do cat "$p/cpuinfo_max_freq" > "$p/scaling_max_freq" 2>/dev/null; done; }
cap_clock()     { for p in $POLICIES; do echo "$1"               > "$p/scaling_max_freq" 2>/dev/null; done; }
release_clamps() {
  for c in /sys/class/thermal/cooling_device*; do
    case "$(cat "$c/type" 2>/dev/null)" in
      cpufreq-*) echo 0 > "$c/cur_state" 2>/dev/null ;;
    esac
  done
}
release_clamps
restore_clock
THROTTLE_AT=80000; THROTTLE_TO=1404000; RESTORE_BELOW=76000; capped=0

# max CPU/GPU temperature in millidegrees
cpu_mtemp() {
  m=0
  for z in /sys/class/thermal/thermal_zone*; do
    case "$(cat "$z/type" 2>/dev/null)" in
      cpul_thermal_zone|cpub_thermal_zone|gpu_thermal_zone)
        t=$(cat "$z/temp" 2>/dev/null); case "$t" in ''|*[!0-9]*) continue;; esac
        [ "$t" -gt "$m" ] && m=$t ;;
    esac
  done
  echo "$m"
}

# active curve: 65C -> 45 PWM, 82C -> 255 PWM
curve_for() {
  mc=$1
  if [ "$mc" -le 65000 ]; then echo 45
  elif [ "$mc" -ge 82000 ]; then echo 255
  else echo $(( 45 + (mc - 65000) * 210 / 17000 ))
  fi
}

mode=0       # 0 = idle/off, 1 = curve
full=0       # 1 = overheat hold
cur=0
started=0
ema=0
quiet=0
while :; do
  raw=$(cpu_mtemp)
  [ "$ema" -eq 0 ] && ema=$raw
  ema=$(( (ema * 3 + raw) / 4 ))

  if [ "$raw" -ge 82000 ]; then
    full=1; mode=1
  elif [ "$full" -eq 1 ] && [ "$ema" -le 65000 ]; then
    full=0; mode=1
  elif [ "$mode" -eq 0 ] && [ "$ema" -ge 75000 ]; then
    mode=1; cur=45; quiet=0
  fi
  if [ "$mode" -eq 1 ] && [ "$full" -eq 0 ] && [ "$ema" -lt 60000 ]; then
    quiet=$((quiet + 1))
    [ "$quiet" -ge 150 ] && { mode=0; quiet=0; }
  else
    quiet=0
  fi

  if [ "$full" -eq 1 ]; then
    target=255
  elif [ "$mode" -eq 1 ]; then
    target=$(curve_for "$ema")
  else
    target=0
  fi

  if [ "$capped" -eq 0 ] && [ "$raw" -ge "$THROTTLE_AT" ]; then cap_clock "$THROTTLE_TO"; capped=1; fi
  if [ "$capped" -eq 1 ] && [ "$raw" -lt "$RESTORE_BELOW" ]; then release_clamps; restore_clock; capped=0; fi

  # full speed immediately; otherwise ramp toward the curve
  if [ "$started" -eq 0 ] && [ "$target" -eq 0 ]; then
    set_pwm 0; cur=0
  elif [ "$full" -eq 1 ]; then
    set_pwm 255; cur=255
  elif [ "$target" -eq 0 ]; then
    if [ "$cur" -gt 0 ]; then n=$((cur - 4)); [ "$n" -lt 0 ] && n=0; set_pwm "$n"; cur=$n; fi
  elif [ "$cur" -eq 0 ]; then
    set_pwm 45; cur=45
  elif [ "$cur" -lt "$target" ]; then
    n=$((cur + 8)); [ "$n" -gt "$target" ] && n=$target; set_pwm "$n"; cur=$n
  elif [ "$cur" -gt "$target" ]; then
    n=$((cur - 4)); [ "$n" -lt "$target" ] && n=$target; set_pwm "$n"; cur=$n
  fi

  started=1
  if [ "$mode" != "${lastmode:-}" ] || [ "$full" != "${lastfull:-}" ]; then
    echo "fan: mode=$mode full=$full temp=$ema pwm=$cur" >&2
    lastmode=$mode; lastfull=$full
  fi
  sleep "$INTERVAL"
done
