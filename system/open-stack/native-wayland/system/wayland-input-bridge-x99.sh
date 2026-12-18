#!/bin/bash
# Absolute-pointer libei input relay for the :99 Xwayland CRD capture screen.
B=/home/radxa/wayland-x11-bridge
LOG=/tmp/wayland-input-libei-x99.log
export DISPLAY=:99
unset XAUTHORITY
export XDG_RUNTIME_DIR=/run/user/1000
export DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus
# Waits for the session bus, Wayland socket and :99 X server.
for i in $(seq 1 300); do
  [ -S /run/user/1000/bus ] && [ -S /run/user/1000/wayland-0 ] && break
  sleep 1
done
for i in $(seq 1 300); do
  DISPLAY=:99 xdpyinfo >/dev/null 2>&1 && break
  sleep 1
done
cd "$B"
: > "$LOG"
python3 -u tools/input_bridge.py --backend libei --display :99 --cookie "" >>"$LOG" 2>&1 &
PID=$!
# Runs a tiny KWin script that focuses the portal Remote control dialog.
focus_remote() {
  local js="/tmp/wayland-input-focus-$$.js"
  cat > "$js" <<'JS'
var wins = workspace.windowList();
for (var i = 0; i < wins.length; ++i) {
  var cap = wins[i].caption || "";
  if (cap.indexOf("Remote control requested") === 0) {
    workspace.activeWindow = wins[i];
  }
}
JS
  qdbus6 org.kde.KWin /Scripting loadScript "$js" >/dev/null 2>&1 || true
  qdbus6 org.kde.KWin /Scripting start >/dev/null 2>&1 || true
  sleep 0.4
}
# Waits up to 8s for libei; accepts the portal dialogs via uinput if still pending.
for i in $(seq 1 8); do
  grep -q 'libei: READY' "$LOG" 2>/dev/null && break
  sleep 1
done
if ! grep -q 'libei: READY' "$LOG" 2>/dev/null; then
  echo "accepting RemoteDesktop portal dialog via uinput" >>"$LOG"
  focus_remote
  sudo -n python3 tools/inject.py key enter >>"$LOG" 2>&1 || true
  sleep 2
  if ! grep -q 'libei: READY' "$LOG" 2>/dev/null; then
    echo "selecting HDMI output in Screen Sharing chooser" >>"$LOG"
    # 1280x1024 layout: click the HDMI output card, then accept Remote control.
    sudo -n python3 tools/inject.py abs 739 559 sleep 0.3 tapabs 739 559 >>"$LOG" 2>&1 || true
    sleep 1.5
    focus_remote
    sudo -n python3 tools/inject.py key enter >>"$LOG" 2>&1 || true
    sleep 2
  fi
  if ! grep -q 'libei: READY' "$LOG" 2>/dev/null; then
    focus_remote
    sudo -n python3 tools/inject.py key enter >>"$LOG" 2>&1 || true
    sleep 2
  fi
fi
wait "$PID"
