#!/bin/bash
# killtest.sh NAME MODE COUNT WAIT CMD... - kill a GPU client mid-frame COUNT times in the held desktop
# (daily.sh HOLD=1) and check after every kill that the desktop still draws and the kernel reports no
# job timeout / CCCB error. Firmware context resets (FWCCB 2abc0069) are counted separately: they are
# the expected symptom of a client killed mid-frame, not a failure by themselves.
# One line per kill in the held run directory; exits 1 if any kill broke the desktop or timed out.
set -u
NAME=$1 MODE=$2 COUNT=$3 WAIT=$4; shift 4
A=$(dirname "$(readlink -f "$0")")
O=$(cat /tmp/daily-hold 2>/dev/null); [ -d "$O" ] || { echo "$NAME: no held desktop (/tmp/daily-hold)"; exit 1; }
log=$O/kill-$NAME.log
: > $log
fail=0; resets=0; timeouts=0
for i in $(seq 1 "$COUNT"); do
   t0=$(date "+%Y-%m-%d %H:%M:%S")
   setsid $A/inenv.sh "$@" >> $log 2>&1 < /dev/null & pid=$!
   sleep "$WAIT"
   alive=no; kill -0 $pid 2>/dev/null && alive=yes
   kill -KILL -- -$pid 2>/dev/null          # mid-frame, no chance to finish or flush
   wait $pid 2>/dev/null
   sleep 2
   # desktop still drawing?
   $A/inenv.sh python3 $A/shot.py $O/kill-$NAME-$i.png > /dev/null 2>&1
   if [ ! -s $O/kill-$NAME-$i.png ]; then vis="shot FAILED"; fail=$((fail + 1))
   else vis=$(python3 $A/vcheck.py "$MODE" $O/kill-$NAME-$i.png) || fail=$((fail + 1)); fi
   ps_ok=$(pgrep -u radxa -x plasmashell >/dev/null && pgrep -u radxa -x kwin_wayland >/dev/null && echo yes || echo no)
   [ "$ps_ok" = yes ] || { fail=$((fail + 1)); }
   k=$(sudo -n journalctl -k --since "$t0" | grep -v PVRDBG)
   r=$(echo "$k" | grep -c "2abc0069"); resets=$((resets + r))
   t=$(echo "$k" | grep -ciE "Job timeout|pvr_cccb|CCCB|Oops|HMM|page fault|mmu fault|lockup|hard reset|timed out")
   timeouts=$((timeouts + t)); [ "$t" = 0 ] || fail=$((fail + 1))
   echo "$(date +%T) $NAME $i/$COUNT alive-before-kill=$alive desktop=$ps_ok picture: $vis resets=$r timeouts=$t" | tee -a $O/kills.txt
done
# a fresh client must still get frames after all the kills
fps=$(setsid $A/inenv.sh timeout 20 /home/radxa/open-perf/glm2x11/bin/glmark2-es2 \
   --data-path /home/radxa/open-perf/glm2x11/share/glmark2 --benchmark build:duration=2 2>/dev/null \
   | grep -o "FPS: [0-9]*" | tail -1)
echo "$NAME: kills=$COUNT picture-fails+desktop-gone+timeouts=$fail resets=$resets timeouts=$timeouts after-kill-glmark2='${fps:-NO FRAMES}'" | tee -a $O/kills.txt
[ -n "${fps:-}" ] && [ "${fps#FPS: }" -gt 0 ] 2>/dev/null || { echo "$NAME: FAIL no frames after kills"; fail=$((fail + 1)); }
[ $fail = 0 ]
