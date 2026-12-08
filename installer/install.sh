#!/usr/bin/env bash
# Single-file A733 open-stack installer: detect, wizard, install, switch, roll back.
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PREFIX="${PREFIX:-/opt/a733-open-stack}"
STATE="${STATE:-/var/lib/a733-open-stack}"
CONFIG="${CONFIG:-/etc/a733-open-stack.conf}"
PAYLOAD="${PAYLOAD:-$SELF_DIR/payload}"
DRY=0
ASSUME=0
ACTION=install
DRIVER=open
SESSION=wayland
SESSION_SET=0
COMPONENTS="open,vendor"
BOARD=""
OS_ID=""
KVER=""
HEADERS=""
DRIVER_NOW=""
TARGET_USER=""
TARGET_HOME=""
SDDM_DIR=""
SDDM_PRESENT=0
WAYLAND_SESSION="plasma-native"
X11_SESSION="plasmax11"
PAYLOAD_OK=0

say() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m!! %s\033[0m\n' "$*"; }
die() { printf '\033[1;31mERROR: %s\033[0m\n' "$*" >&2; exit 1; }
ask() {
  local prompt="$1" default="${2:-y}" answer
  if [ "$ASSUME" -eq 1 ]; then return 0; fi
  printf '%s [%s] ' "$prompt" "$default"
  read -r answer || answer=""
  [ -z "$answer" ] && answer="$default"
  [[ "$answer" =~ ^[Yy] ]]
}
run() {
  if [ "$DRY" -eq 1 ]; then printf '  + %s\n' "$*"; else "$@"; fi
}

usage() {
  cat <<'EOF'
Usage:
  sudo ./install.sh                 # wizard
  sudo ./install.sh --dry-run       # detect and show the plan only
  sudo ./install.sh --yes --driver open --session x11
  sudo ./install.sh switch open --session wayland
  sudo ./install.sh switch vendor --session x11
  sudo ./install.sh rollback
  sudo ./install.sh verify

Options:
  --driver open|vendor
  --session wayland|x11
  --prefix PATH
  --payload PATH
  --components open,vendor,fan,cpu
EOF
}

parse_args() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --dry-run) DRY=1; shift ;;
      --yes|-y) ASSUME=1; shift ;;
      --driver=*) DRIVER="${1#*=}"; shift ;;
      --driver) DRIVER="${2:-}"; shift 2 ;;
      --session=*) SESSION="${1#*=}"; SESSION_SET=1; shift ;;
      --session) SESSION="${2:-}"; SESSION_SET=1; shift 2 ;;
      --prefix=*) PREFIX="${1#*=}"; shift ;;
      --prefix) PREFIX="${2:-}"; shift 2 ;;
      --payload=*) PAYLOAD="${1#*=}"; shift ;;
      --payload) PAYLOAD="${2:-}"; shift 2 ;;
      --components=*) COMPONENTS="${1#*=}"; shift ;;
      switch)
        ACTION=switch; shift
        if [ "$#" -gt 0 ] && [[ "$1" != -* ]]; then DRIVER="$1"; shift; fi
        ;;
      rollback) ACTION=rollback; shift ;;
      verify) ACTION=verify; shift ;;
      -h|--help) usage; exit 0 ;;
      install) ACTION=install; shift ;;
      *) die "unknown argument: $1 (try --help)" ;;
    esac
  done
  case "$DRIVER" in open|vendor) ;; *) die "--driver must be open or vendor" ;; esac
  case "$SESSION" in wayland|x11) ;; *) die "--session must be wayland or x11" ;; esac
}


detect() {
  BOARD="$(tr -d '\0' < /proc/device-tree/model 2>/dev/null || true)"
  OS_ID="$(. /etc/os-release 2>/dev/null; printf '%s' "${ID:-unknown}")"
  KVER="$(uname -r)"
  HEADERS="/lib/modules/$KVER/build"
  DRIVER_NOW="$(basename "$(readlink -f /sys/bus/platform/devices/1800000.gpu/driver 2>/dev/null)" 2>/dev/null || true)"
  TARGET_USER="${SUDO_USER:-$(id -un)}"
  TARGET_HOME="$(getent passwd "$TARGET_USER" 2>/dev/null | cut -d: -f6)"
  [ -n "$TARGET_HOME" ] || TARGET_HOME="$HOME"
  if [ -e /usr/share/wayland-sessions/plasma.desktop ] && [ ! -e /usr/share/wayland-sessions/plasma-native.desktop ]; then
    WAYLAND_SESSION="plasma"
  fi
  if [ -e /usr/share/wayland-sessions/plasma-native.desktop ]; then
    WAYLAND_SESSION="plasma-native"
  fi
  if [ -d /etc/sddm.conf.d ] || [ -e /etc/sddm.conf ]; then
    SDDM_PRESENT=1
    SDDM_DIR=/etc/sddm.conf.d
  fi
  if [ -f "$PAYLOAD/kernel/$KVER/powervr.ko" ] || [ -d "$PAYLOAD/mesa" ]; then
    PAYLOAD_OK=1
  fi
}

show_summary() {
  say "Detected system"
  printf '  Board        : %s\n' "${BOARD:-unknown}"
  printf '  OS           : %s\n' "${OS_ID:-unknown}"
  printf '  Kernel       : %s\n' "$KVER"
  printf '  Headers      : %s\n' "$([ -e "$HEADERS" ] && echo present || echo MISSING)"
  printf '  GPU driver   : %s\n' "${DRIVER_NOW:-unbound}"
  printf '  User / home  : %s / %s\n' "$TARGET_USER" "$TARGET_HOME"
  printf '  SDDM         : %s\n' "$([ "$SDDM_PRESENT" -eq 1 ] && echo present || echo MISSING)"
  printf '  Install root : %s\n' "$PREFIX"
  printf '  State        : %s\n' "$STATE"
  printf '  Payload      : %s (%s)\n' "$PAYLOAD" "$([ "$PAYLOAD_OK" -eq 1 ] && echo present || echo missing)"
}

check_supported() {
  case "$BOARD" in
    *Cubie*A7A*|*Cubie*A7S*|*Cubie*A7Z*) ;;
    *) die "unsupported board: ${BOARD:-unknown}; this installer targets Cubie A7A/A7S/A7Z" ;;
  esac
  [ "$OS_ID" = "debian" ] || die "unsupported OS: ${OS_ID:-unknown}; Debian trixie is required"
  [ -e "$HEADERS" ] || die "kernel headers missing for $KVER"
  [ "$SDDM_PRESENT" -eq 1 ] || die "SDDM not found; the session switcher needs SDDM"
  [ "$PAYLOAD_OK" -eq 1 ] || warn "payload is missing; install/switch will stop before writing"
}

menu_session() {
  [ "$ASSUME" -eq 1 ] && return 0
  cat <<'EOF'
┌─ Driver and session ─────────────────────────────────────────┐
│  1) Open + Wayland      (default open stack)                 │
│  2) Open + X11                                               │
│  3) Vendor + X11        (default vendor stack)               │
│  4) Vendor + Wayland    (experimental)                       │
│  5) Back                                                     │
└──────────────────────────────────────────────────────────────┘
EOF
  printf 'Select [1]: '
  read -r n || n=1
  case "${n:-1}" in
    1) DRIVER=open; SESSION=wayland ;;
    2) DRIVER=open; SESSION=x11 ;;
    3) DRIVER=vendor; SESSION=x11 ;;
    4) DRIVER=vendor; SESSION=wayland ;;
    5) exit 0 ;;
    *) die "invalid selection" ;;
  esac
}

menu_components() {
  [ "$ASSUME" -eq 1 ] && return 0
  cat <<'EOF'
┌─ Components ─────────────────────────────────────────────────┐
│  [x] Open GPU stack (required)                               │
│  [x] Vendor fallback                                         │
│  [ ] Fan curve                                               │
│  [ ] CPU idle profile                                        │
│                                                              │
│  1) Install with defaults                                    │
│  2) Add fan curve                                            │
│  3) Add fan + CPU profile                                    │
│  4) Back                                                     │
└──────────────────────────────────────────────────────────────┘
EOF
  printf 'Select [1]: '
  read -r n || n=1
  case "${n:-1}" in
    1) COMPONENTS="open,vendor" ;;
    2) COMPONENTS="open,vendor,fan" ;;
    3) COMPONENTS="open,vendor,fan,cpu" ;;
    4) exit 0 ;;
    *) die "invalid selection" ;;
  esac
}

menu_prefix() {
  [ "$ASSUME" -eq 1 ] && return 0
  printf '\nInstall root [%s]: ' "$PREFIX"
  read -r p || p=""
  [ -n "$p" ] && PREFIX="$p"
}

show_plan() {
  say "Plan"
  printf '  Driver/session : %s + %s\n' "$DRIVER" "$SESSION"
  printf '  Components     : %s\n' "$COMPONENTS"
  printf '  Install root   : %s\n' "$PREFIX"
  printf '  Payload        : %s\n' "$PAYLOAD"
  printf '  Would install  : open kernel module, Mesa, scripts, units\n'
  printf '  Would configure: SDDM session, KWin compositing, boot mode\n'
  printf '  Would not touch: U-Boot, kernel, partitions, user data\n'
}

need_root() {
  [ "$DRY" -eq 1 ] && return 0
  [ "$(id -u)" -eq 0 ] || die "run as root (sudo ./install.sh)"
}

backup_state() {
  local stamp dest
  stamp="$(date +%Y%m%dT%H%M%S)"
  dest="$STATE/backup/$stamp"
  run mkdir -p "$dest"
  for f in /etc/sddm.conf "$SDDM_DIR" /etc/xdg/kwinrc; do
    [ -e "$f" ] && run cp -a "$f" "$dest/" || true
  done
  run sh -c "printf '%s\n' '$DRIVER' '$SESSION' > '$dest/mode'"
}

ensure_wayland() {
  [ "$SESSION" = wayland ] || return 0
  if dpkg-divert --list 2>/dev/null | grep -q 'plasma.desktop.*task-a733-xorg'; then
    run dpkg-divert --remove --rename --package task-a733-xorg       /usr/share/wayland-sessions/plasma.desktop
  fi
}

write_sddm() {
  local server session
  server="$([ "$SESSION" = wayland ] && echo wayland || echo x11)"
  session="$([ "$SESSION" = wayland ] && echo "$WAYLAND_SESSION" || echo "$X11_SESSION")"
  run mkdir -p "$SDDM_DIR"
  if [ "$DRY" -eq 1 ]; then
    printf '  + write %s/90-a733-installer.conf (%s/%s)\n' "$SDDM_DIR" "$server" "$session"
    return
  fi
  cat > "$SDDM_DIR/90-a733-installer.conf" <<EOF
[General]
DisplayServer=$server

[Autologin]
User=$TARGET_USER
Session=$session
Relogin=false
EOF
}

write_kwin() {
  local enabled
  enabled="$([ "$SESSION" = wayland ] && echo true || echo false)"
  run mkdir -p /etc/xdg
  if [ "$DRY" -eq 1 ]; then
    printf '  + write /etc/xdg/kwinrc (Compositing Enabled=%s)\n' "$enabled"
    return
  fi
  cat > /etc/xdg/kwinrc <<EOF
[Compositing]
AllowTearing=false
Backend=OpenGL
Enabled=$enabled
EOF
}

write_config() {
  run mkdir -p "$(dirname "$CONFIG")" "$STATE"
  if [ "$DRY" -eq 1 ]; then
    printf '  + write %s\n' "$CONFIG"
    return
  fi
  cat > "$CONFIG" <<EOF
PREFIX=$PREFIX
STATE=$STATE
PAYLOAD=$PAYLOAD
DRIVER=$DRIVER
SESSION=$SESSION
TARGET_USER=$TARGET_USER
KERNEL=$KVER
EOF
  printf '%s\n' "$DRIVER" > "$STATE/boot-mode"
}

install_payload() {
  [ "$PAYLOAD_OK" -eq 1 ] || die "payload missing at $PAYLOAD; use a release tarball"
  run install -D -m 644 "$PAYLOAD/kernel/$KVER/powervr.ko" \
    "/lib/modules/$KVER/extra/powervr/powervr.ko"
  if [ -d "$PAYLOAD/firmware/powervr" ]; then
    run mkdir -p /lib/firmware/powervr
    run cp -a "$PAYLOAD/firmware/powervr/." /lib/firmware/powervr/
  fi
  run mkdir -p "$PREFIX/mesa" /usr/local/sbin /etc/systemd/system
  [ -d "$PAYLOAD/mesa" ] && run cp -a "$PAYLOAD/mesa/." "$PREFIX/mesa/"
  [ -d "$PAYLOAD/scripts" ] && run cp -a "$PAYLOAD/scripts/." /usr/local/sbin/
  [ -d "$PAYLOAD/systemd" ] && run cp -a "$PAYLOAD/systemd/." /etc/systemd/system/
  if [ "$DRY" -eq 0 ]; then
    depmod -a "$KVER"
    systemctl daemon-reload
    for u in open-driver-select.service fan-curve.service; do
      [ -e "/etc/systemd/system/$u" ] && systemctl enable "$u" >/dev/null 2>&1 || true
    done
  fi
}

do_install() {
  check_supported
  show_plan
  if ! ask "Proceed with the install?"; then
    echo "Cancelled; no changes made."
    exit 0
  fi
  if [ "$DRY" -eq 1 ]; then
    echo
    echo "DRY RUN — no changes made."
    return 0
  fi
  [ "$PAYLOAD_OK" -eq 1 ] || die "payload missing at $PAYLOAD; use a release tarball"
  need_root
  backup_state
  install_payload
  ensure_wayland
  write_sddm
  write_kwin
  write_config
  say "Installed"
  echo "  Mode: $DRIVER + $SESSION"
  echo "  Reboot to activate."
  echo "  Switch later: sudo $0 switch vendor --session x11"
  echo "  Roll back:    sudo $0 rollback"
}

do_switch() {
  need_root
  detect
  [ -f "$CONFIG" ] || die "installer state not found at $CONFIG"
  local req_driver="$1" req_session="$SESSION"
  # shellcheck disable=SC1090
  . "$CONFIG"
  [ -n "$req_driver" ] && DRIVER="$req_driver"
  [ "$SESSION_SET" -eq 1 ] && SESSION="$req_session"
  [ "$DRIVER" = open ] || [ "$DRIVER" = vendor ] || die "switch needs open or vendor"
  backup_state
  ensure_wayland
  write_sddm
  write_kwin
  write_config
  say "Switched to $DRIVER + $SESSION"
  echo "Reboot required; the driver is not hot-swapped."
}

do_rollback() {
  need_root
  detect
  [ -f "$CONFIG" ] || die "installer state not found at $CONFIG"
  # shellcheck disable=SC1090
  . "$CONFIG"
  local latest
  latest="$(find "$STATE/backup" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort | tail -1)"
  [ -n "$latest" ] || die "no backup found under $STATE/backup"
  say "Restoring $latest"
  if [ "$DRY" -eq 0 ]; then
    [ -e "$latest/sddm.conf" ] && cp -a "$latest/sddm.conf" /etc/sddm.conf 2>/dev/null || true
    [ -e "$latest/kwinrc" ] && cp -a "$latest/kwinrc" /etc/xdg/kwinrc 2>/dev/null || true
    [ -d "$latest/sddm.conf.d" ] && cp -a "$latest/sddm.conf.d/." /etc/sddm.conf.d/
    rm -f /etc/sddm.conf.d/90-a733-installer.conf
    rm -rf "$PREFIX" "/lib/modules/$KVER/extra/powervr" /etc/a733-open-stack.conf
    rm -f /etc/systemd/system/open-driver-select.service
    depmod -a "$KVER"
    systemctl daemon-reload
  fi
  echo "Rolled back; vendor stack is selected. Reboot required."
}

do_verify() {
  detect
  printf 'driver=%s kernel=%s\n' "${DRIVER_NOW:-unbound}" "$KVER"
  printf 'module=%s\n' "$([ -e "/lib/modules/$KVER/extra/powervr/powervr.ko" ] && echo present || echo missing)"
  printf 'session-config=%s\n' "$([ -e "$SDDM_DIR/90-a733-installer.conf" ] && echo present || echo missing)"
  printf 'state=%s\n' "$([ -f "$STATE/boot-mode" ] && cat "$STATE/boot-mode" || echo none)"
}

parse_args "$@"
detect
case "$ACTION" in
  install)
    show_summary
    check_supported
    menu_session
    menu_components
    menu_prefix
    do_install
    ;;
  switch)
    do_switch "$DRIVER"
    ;;
  rollback)
    do_rollback
    ;;
  verify)
    do_verify
    ;;
esac
