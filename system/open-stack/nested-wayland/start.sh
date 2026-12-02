#!/bin/bash
# Nested Plasma Wayland session inside the X11 desktop (windowed kwin_wayland).
# Bypasses the DRM/GBM wall: kwin uses the X11 platform, clients render via X11.
# Usage: ./start.sh [width height]   (default 1280 1024)
set -eu
W=${1:-1280}; H=${2:-1024}
R=/home/radxa/open-perf/nested-wayland
mkdir -p "$R"
export XDG_RUNTIME_DIR=/run/user/1000
export DISPLAY=:0
# XAUTHORITY must be current: Xorg restarts rotate the cookie and stale copies make
# kwin_wayland exit right after creating its socket (no X11 window).
if ! DISPLAY=:0 XAUTHORITY="${XAUTHORITY:-/nonexistent}" xdpyinfo >/dev/null 2>&1; then
    XA=$(sudo sh -c 'ls -t /run/sddm/xauth_* 2>/dev/null | head -1')
    if [ -n "$XA" ]; then
        sudo cp -f "$XA" /tmp/xa.radxa && sudo chown radxa:radxa /tmp/xa.radxa
        export XAUTHORITY=/tmp/xa.radxa
    fi
fi
# KDE session environment: without these, KService looks for applications.menu instead of
# plasma-applications.menu, so the app database and "Open With" lists come up empty.
export XDG_MENU_PREFIX=plasma-
export XDG_SESSION_TYPE=wayland
export XDG_CURRENT_DESKTOP=KDE
export KDE_FULL_SESSION=true
export KDE_SESSION_VERSION=6
export DESKTOP_SESSION=plasma
# Nested Wayland clients cannot create EGL contexts here (Mesa llvmpipe has no wl_drm path
# with this compositor), so Qt QML apps (System Settings, Display Configuration, file
# dialogs) fail with "EGL not available" / QRhiGles2 errors. Force Qt software rendering.
export QT_QUICK_BACKEND=software
export QT_OPENGL=software
export LIBGL_ALWAYS_SOFTWARE=1
SOCK=wl-nested
if [ -f "$R/pids" ]; then "$(dirname "$0")/stop.sh" || true; fi
pkill -x kwin_wayland 2>/dev/null || true
pkill -x weston-terminal 2>/dev/null || true
pkill -x glxgears 2>/dev/null || true
sleep 2
setsid nohup kwin_wayland --x11-display :0 --xwayland --socket=$SOCK --width "$W" --height "$H" >"$R/kwin.log" 2>&1 &
echo "$!" > "$R/kwin.pid"
for i in $(seq 1 20); do [ -S "$XDG_RUNTIME_DIR/$SOCK" ] && break; sleep 1; done
# Xwayland for X11 apps: pick a free display from :2 upward
N=2; while [ -e "/tmp/.X11-unix/X$N" ] && [ "$N" -lt 10 ]; do N=$((N+1)); done
setsid env WAYLAND_DISPLAY=$SOCK nohup Xwayland :$N -rootless -noreset >"$R/xwayland.log" 2>&1 &
echo "$!" > "$R/xwayland.pid"; echo "$N" > "$R/xdisplay"
# Free the org.kde.plasmashell name: the nested shell replaces the X11 one (kwin_x11 stays for window management).
systemctl --user stop plasma-plasmashell 2>/dev/null || true
sleep 1
# App database for the nested session (empty "Choose Application" otherwise)
env XDG_MENU_PREFIX=plasma- KDE_FULL_SESSION=true KDE_SESSION_VERSION=6 XDG_CURRENT_DESKTOP=KDE XDG_SESSION_TYPE=wayland kbuildsycoca6 >/dev/null 2>&1 || true
# Plasma shell software-rendered (Plasma's GL path needs EGL on Wayland; llvmpipe works with the Qt software backend)
setsid env WAYLAND_DISPLAY=$SOCK DISPLAY=:$N QT_QUICK_BACKEND=software XDG_MENU_PREFIX=plasma- XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=KDE KDE_FULL_SESSION=true KDE_SESSION_VERSION=6 DESKTOP_SESSION=plasma nohup plasmashell --no-respawn >"$R/plasma.log" 2>&1 &
echo "$!" > "$R/plasma.pid"
sleep 8
# Fullscreen the compositor window on X11
WID=$(xwininfo -root -tree 2>/dev/null | awk '/KDE Wayland Compositor/{print $1; exit}')
if [ -n "$WID" ]; then
    wmctrl -i -r "$WID" -e 0,0,0,$W,$H 2>/dev/null || true
    wmctrl -i -r "$WID" -b add,fullscreen 2>/dev/null || true
fi
echo "started: kwin=$(pgrep -c -x kwin_wayland) Xwayland=$N plasmashell=$(pgrep -c -x plasmashell) window=$WID"
