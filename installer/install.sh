#!/usr/bin/env bash
# Single-file A733 open-stack installer: detect, wizard, install, switch, roll back.
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="${ROOT:-}"
ROOT="${ROOT%/}"
CONFIG="${CONFIG:-/etc/a733-open-stack.conf}"
STATE="${STATE:-/var/lib/a733-open-stack}"
MODE_FILE="${MODE_FILE:-/var/lib/open-stack-health/boot-mode}"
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
PAYLOAD_KERNEL=""
PAYLOAD_ARCH=""
PAYLOAD_VERSION=""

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
rpath() {
  if [ -n "$ROOT" ]; then printf '%s%s' "$ROOT" "$1"; else printf '%s' "$1"; fi
}

usage() {
  cat <<'EOF'
Usage:
  sudo ./install.sh                 # wizard
  ./install.sh --dry-run            # detect and show the plan only
  sudo ./install.sh --yes --driver open --session x11
  sudo ./install.sh switch open --session wayland
  sudo ./install.sh switch vendor --session x11
  sudo ./install.sh rollback
  sudo ./install.sh verify

Options:
  --driver open|vendor
  --session wayland|x11
  --components open,vendor,fan,cpu
  --payload PATH
  --root PATH       # install into an alternate root (testing/offline)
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
      --components=*) COMPONENTS="${1#*=}"; shift ;;
      --components) COMPONENTS="${2:-}"; shift 2 ;;
      --payload=*) PAYLOAD="${1#*=}"; shift ;;
      --payload) PAYLOAD="${2:-}"; shift 2 ;;
      --root=*) ROOT="${1#*=}"; shift ;;
      --root) ROOT="${2:-}"; shift 2 ;;
      switch)
        ACTION=switch; shift
        if [ "$#" -gt 0 ] && [[ "$1" != -* ]]; then DRIVER="$1"; shift; fi
        ;;
      rollback) ACTION=rollback; shift ;;
      verify) ACTION=verify; shift ;;
      install) ACTION=install; shift ;;
      -h|--help) usage; exit 0 ;;
      *) die "unknown argument: $1 (try --help)" ;;
    esac
  done
  case "$DRIVER" in open|vendor) ;; *) die "--driver must be open or vendor" ;; esac
  case "$SESSION" in wayland|x11) ;; *) die "--session must be wayland or x11" ;; esac
  ROOT="${ROOT%/}"
  if [ -n "$ROOT" ]; then
    [ "$ROOT" = / ] && ROOT=""
    [ -z "$ROOT" ] || [ -d "$ROOT" ] || die "--root directory does not exist: $ROOT"
  fi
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
  WAYLAND_SESSION="plasma-native"
  X11_SESSION="plasmax11"
  if [ ! -e "$(rpath /usr/share/wayland-sessions/plasma-native.desktop)" ] &&
     [ -e "$(rpath /usr/share/wayland-sessions/plasma.desktop)" ]; then
    WAYLAND_SESSION="plasma"
  fi
  if [ ! -e "$(rpath /usr/share/xsessions/plasmax11.desktop)" ]; then
    X11_SESSION="plasma"
  fi
  if [ -e "$(rpath /etc/sddm.conf)" ] || [ -d "$(rpath /etc/sddm.conf.d)" ]; then
    SDDM_PRESENT=1
    SDDM_DIR=/etc/sddm.conf.d
  fi
  PAYLOAD_OK=0
  PAYLOAD_KERNEL=""
  PAYLOAD_ARCH=""
  PAYLOAD_VERSION=""
  if [ -f "$PAYLOAD/payload.conf" ]; then
    PAYLOAD_KERNEL="$(sed -n 's/^KERNEL=//p' "$PAYLOAD/payload.conf" | head -1)"
    PAYLOAD_ARCH="$(sed -n 's/^ARCH=//p' "$PAYLOAD/payload.conf" | head -1)"
    PAYLOAD_VERSION="$(sed -n 's/^VERSION=//p' "$PAYLOAD/payload.conf" | head -1)"
    if [ -d "$PAYLOAD/rootfs" ] &&
       [ "$PAYLOAD_KERNEL" = "$KVER" ] &&
       [ "$PAYLOAD_ARCH" = "$(uname -m)" ] &&
       [ -e "$PAYLOAD/rootfs/lib/modules/$KVER/extra/powervr/powervr.ko" ]; then
      PAYLOAD_OK=1
    fi
  fi
}

show_summary() {
  say "Detected system"
  printf '  Board        : %s\n' "${BOARD:-unknown}"
  printf '  OS           : %s\n' "${OS_ID:-unknown}"
  printf '  Kernel       : %s\n' "$KVER"
  printf '  Arch         : %s\n' "$(uname -m)"
  printf '  Headers      : %s\n' "$([ -e "$HEADERS" ] && echo present || echo MISSING)"
  printf '  GPU driver   : %s\n' "${DRIVER_NOW:-unbound}"
  printf '  User / home  : %s / %s\n' "$TARGET_USER" "$TARGET_HOME"
  printf '  SDDM         : %s\n' "$([ "$SDDM_PRESENT" -eq 1 ] && echo present || echo MISSING)"
  printf '  Install root : %s\n' "${ROOT:-/}"
  printf '  State        : %s\n' "$(rpath "$STATE")"
  printf '  Payload      : %s (%s)\n' "$PAYLOAD" "$([ "$PAYLOAD_OK" -eq 1 ] && echo "ok ${PAYLOAD_VERSION:-}" || echo missing/mismatch)"
}

check_supported() {
  case "$BOARD" in
    *Cubie*A7A*|*Cubie*A7S*|*Cubie*A7Z*) ;;
    *) die "unsupported board: ${BOARD:-unknown}; targets Cubie A7A/A7S/A7Z" ;;
  esac
  [ "$OS_ID" = "debian" ] || die "unsupported OS: ${OS_ID:-unknown}; Debian trixie is required"
  [ -e "$HEADERS" ] || die "kernel headers missing for $KVER"
  [ "$SDDM_PRESENT" -eq 1 ] || die "SDDM not found; the session switcher needs SDDM"
  if [ ! -f "$PAYLOAD/payload.conf" ]; then
    warn "payload is missing at $PAYLOAD; install will stop before writing"
  elif [ "$PAYLOAD_OK" -ne 1 ]; then
    warn "payload is for kernel=${PAYLOAD_KERNEL:-?} arch=${PAYLOAD_ARCH:-?}; running kernel=$KVER"
  fi
}

menu_main() {
  [ "$ASSUME" -eq 1 ] && return 0
  while true; do
    cat <<'EOF'
┌─ Main menu ──────────────────────────────────────────────────┐
│  1) Install open stack                                       │
│  2) Switch mode                                              │
│  3) Verify / repair                                          │
│  4) Roll back                                                │
│  5) Exit                                                     │
└──────────────────────────────────────────────────────────────┘
EOF
    printf 'Select [1]: '
    read -r n || n=1
    case "${n:-1}" in
      1) ACTION=install; return 0 ;;
      2) ACTION=switch; menu_session; return 0 ;;
      3) ACTION=verify; return 0 ;;
      4) ACTION=rollback; return 0 ;;
      5) exit 0 ;;
      *) warn "invalid selection" ;;
    esac
  done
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
    1) DRIVER=open; SESSION=wayland; SESSION_SET=1 ;;
    2) DRIVER=open; SESSION=x11; SESSION_SET=1 ;;
    3) DRIVER=vendor; SESSION=x11; SESSION_SET=1 ;;
    4) DRIVER=vendor; SESSION=wayland; SESSION_SET=1 ;;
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

show_plan() {
  say "Plan"
  printf '  Driver/session : %s + %s\n' "$DRIVER" "$SESSION"
  printf '  Components     : %s\n' "$COMPONENTS"
  printf '  Target root    : %s\n' "${ROOT:-/}"
  printf '  Payload        : %s\n' "$PAYLOAD"
  printf '  Would install  : payload rootfs (module, Mesa, scripts, units)\n'
  printf '  Would configure: SDDM session, KWin compositing, boot mode\n'
  printf '  Would not touch: U-Boot, kernel, partitions, user data\n'
}

need_root() {
  [ "$DRY" -eq 1 ] && return 0
  [ "$(id -u)" -eq 0 ] || die "run as root (sudo ./install.sh)"
}

ensure_payload() {
  [ "$PAYLOAD_OK" -eq 1 ] || die "payload missing or mismatched at $PAYLOAD; use a release tarball"
}

backup_one() {
  local rel="$1" src dst
  src="$(rpath "/$rel")"
  dst="$BACKUP/files/$rel"
  if [ -e "$src" ] || [ -L "$src" ]; then
    mkdir -p "$(dirname "$dst")"
    cp -a "$src" "$dst"
    printf '%s\n' "$rel" >> "$BACKUP/existed.list"
  else
    printf '%s\n' "$rel" >> "$BACKUP/added.list"
  fi
}

backup_start() {
  local stamp
  stamp="$(date +%Y%m%dT%H%M%S)"
  BACKUP="$(rpath "$STATE")/backup/install-$stamp"
  mkdir -p "$BACKUP/files"
  : > "$BACKUP/existed.list"
  : > "$BACKUP/added.list"
  local list="$BACKUP/input.list"
  if [ -f "$PAYLOAD/files.list" ]; then
    grep -vE '^$' "$PAYLOAD/files.list" | sort -u > "$list"
  else
    (cd "$PAYLOAD/rootfs" && find . \( -type f -o -type l \) -printf '%P\n' | sort -u) > "$list"
  fi
  for rel in \
    etc/sddm.conf etc/sddm.conf.d/autologin.conf \
    etc/sddm.conf.d/90-a733-installer.conf etc/xdg/kwinrc \
    etc/a733-open-stack.conf var/lib/open-stack-health/boot-mode; do
    printf '%s\n' "$rel" >> "$list"
  done
  sort -u -o "$list" "$list"
  while IFS= read -r rel; do
    backup_one "$rel"
  done < "$list"
}

write_file() {
  local rel="$1" content="$2" path
  path="$(rpath "/$rel")"
  if [ "$DRY" -eq 1 ]; then
    printf '  + write /%s\n' "$rel"
    return
  fi
  mkdir -p "$(dirname "$path")"
  printf '%s\n' "$content" > "$path"
  chown 0:0 "$path" 2>/dev/null || true
}

write_sddm() {
  local server session
  server="$([ "$SESSION" = wayland ] && echo wayland || echo x11)"
  session="$([ "$SESSION" = wayland ] && echo "$WAYLAND_SESSION" || echo "$X11_SESSION")"
  write_file "etc/sddm.conf.d/90-a733-installer.conf" "[General]
DisplayServer=$server

[Autologin]
User=$TARGET_USER
Session=$session
Relogin=false"
}

write_kwin() {
  local enabled
  enabled="$([ "$SESSION" = wayland ] && echo true || echo false)"
  write_file "etc/xdg/kwinrc" "[Compositing]
AllowTearing=false
Backend=OpenGL
Enabled=$enabled"
}

write_mode() {
  local path
  path="$(rpath "/$MODE_FILE")"
  if [ "$DRY" -eq 1 ]; then
    printf '  + write /%s (%s)\n' "$MODE_FILE" "$DRIVER"
    return
  fi
  mkdir -p "$(dirname "$path")"
  printf '%s\n' "$DRIVER" > "$path"
  chown 0:0 "$path" 2>/dev/null || true
}

write_config() {
  local path
  path="$(rpath "/$CONFIG")"
  if [ "$DRY" -eq 1 ]; then
    printf '  + write /%s\n' "$CONFIG"
    return
  fi
  mkdir -p "$(dirname "$path")"
  cat > "$path" <<EOF
KERNEL=$KVER
PAYLOAD=$PAYLOAD
DRIVER=$DRIVER
SESSION=$SESSION
TARGET_USER=$TARGET_USER
TARGET_HOME=$TARGET_HOME
STATE=$STATE
MODE_FILE=$MODE_FILE
CONFIG=$CONFIG
EOF
  chown 0:0 "$path" 2>/dev/null || true
}

ensure_wayland() {
  [ "$SESSION" = wayland ] || return 0
  [ -z "$ROOT" ] || return 0
  if dpkg-divert --list 2>/dev/null | grep -q 'plasma.desktop.*task-a733-xorg'; then
    run dpkg-divert --remove --rename --package task-a733-xorg \
      /usr/share/wayland-sessions/plasma.desktop
  fi
}

install_payload() {
  ensure_payload
  if [ "$DRY" -eq 1 ]; then
    printf '  + copy %s/rootfs/. -> %s/\n' "$PAYLOAD" "$(rpath /)"
    return
  fi
  mkdir -p "$(rpath /)"
  local rel src dst
  if [ -f "$PAYLOAD/files.list" ]; then
    while IFS= read -r rel; do
      [ -n "$rel" ] || continue
      src="$PAYLOAD/rootfs/$rel"
      dst="$(rpath "/$rel")"
      mkdir -p "$(dirname "$dst")"
      if [ -L "$src" ]; then
        ln -sfn "$(readlink "$src")" "$dst"
      else
        rm -f "$dst"
        cp -a --no-preserve=ownership "$src" "$dst"
        chown 0:0 "$dst" 2>/dev/null || true
      fi
    done < "$PAYLOAD/files.list"
  else
    (cd "$PAYLOAD/rootfs" && find . \( -type f -o -type l \) -printf '%P\n' | sort) |
      while IFS= read -r rel; do
        [ -n "$rel" ] || continue
        src="$PAYLOAD/rootfs/$rel"
        dst="$(rpath "/$rel")"
        mkdir -p "$(dirname "$dst")"
        if [ -L "$src" ]; then
          ln -sfn "$(readlink "$src")" "$dst"
        else
          rm -f "$dst"
          cp -a --no-preserve=ownership "$src" "$dst"
          chown 0:0 "$dst" 2>/dev/null || true
        fi
      done
  fi
}

enable_units() {
  [ -z "$ROOT" ] || return 0
  [ "$DRY" -eq 1 ] && return 0
  depmod -a "$KVER"
  systemctl daemon-reload
  local units="open-driver-select.service open-stack-guard.service"
  case ",$COMPONENTS," in *,fan,*) units="$units fan-curve.service" ;; esac
  case ",$COMPONENTS," in
    *,cpu,*) units="$units cpu-mode.service irq-affinity.service" ;;
  esac
  local u
  for u in $units; do
    [ -e "/etc/systemd/system/$u" ] && systemctl enable "$u" >/dev/null 2>&1 || true
  done
}

do_install() {
  check_supported
  [ "$DRY" -eq 1 ] || ensure_payload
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
  need_root
  backup_start
  install_payload
  ensure_wayland
  write_sddm
  write_kwin
  write_config
  write_mode
  enable_units
  say "Installed"
  echo "  Mode: $DRIVER + $SESSION"
  echo "  Reboot to activate."
  echo "  Verify:  sudo $0 verify"
  echo "  Switch:  sudo $0 switch vendor --session x11"
  echo "  Rollback: sudo $0 rollback"
}

do_switch() {
  need_root
  detect
  [ -f "$(rpath "/$CONFIG")" ] || die "installer state not found at $(rpath "/$CONFIG")"
  local req_driver="$1" req_session="$SESSION" req_session_set="$SESSION_SET"
  # shellcheck disable=SC1090
  . "$(rpath "/$CONFIG")"
  [ -n "$req_driver" ] && DRIVER="$req_driver"
  [ "$req_session_set" -eq 1 ] && SESSION="$req_session"
  [ "$DRIVER" = open ] || [ "$DRIVER" = vendor ] || die "switch needs open or vendor"
  [ "$SESSION" = wayland ] || [ "$SESSION" = x11 ] || die "switch session invalid"
  [ "$DRY" -eq 1 ] || need_root
  ensure_wayland
  write_sddm
  write_kwin
  write_config
  write_mode
  say "Switched to $DRIVER + $SESSION"
  echo "Reboot required; the driver is not hot-swapped."
}

do_rollback() {
  need_root
  detect
  [ -f "$(rpath "/$CONFIG")" ] || die "installer state not found at $(rpath "/$CONFIG")"
  # shellcheck disable=SC1090
  . "$(rpath "/$CONFIG")"
  local base latest rel
  base="$(rpath "$STATE")/backup"
  latest="$(find "$base" -mindepth 1 -maxdepth 1 -type d -name 'install-*' 2>/dev/null | sort | tail -1 || true)"
  [ -n "$latest" ] || die "no install backup found under $base"
  if [ "$DRY" -eq 1 ]; then
    echo "DRY RUN — would restore $latest and remove installed files."
    return 0
  fi
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    rm -f "$(rpath "/$rel")"
  done < "$latest/added.list"
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    mkdir -p "$(dirname "$(rpath "/$rel")")"
    cp -a --no-preserve=ownership "$latest/files/$rel" "$(rpath "/$rel")"
  done < "$latest/existed.list"
  rm -f "$(rpath "/etc/sddm.conf.d/90-a733-installer.conf")"
  rm -rf "$(rpath "$STATE")"
  if [ -z "$ROOT" ]; then
    depmod -a "$KVER" || true
    systemctl daemon-reload || true
  fi
  say "Rolled back"
  echo "Restored previous files and removed the open layer."
  echo "Reboot required."
}

do_verify() {
  detect
  printf 'root=%s\n' "${ROOT:-/}"
  printf 'kernel=%s\n' "$KVER"
  printf 'driver=%s\n' "${DRIVER_NOW:-unbound}"
  printf 'module=%s\n' "$([ -e "$(rpath "/lib/modules/$KVER/extra/powervr/powervr.ko")" ] && echo present || echo missing)"
  local mode="none"
  [ -f "$(rpath "/$MODE_FILE")" ] && mode="$(cat "$(rpath "/$MODE_FILE")")"
  printf 'mode=%s\n' "$mode"
  printf 'sddm=%s\n' "$([ -e "$(rpath "/etc/sddm.conf.d/90-a733-installer.conf")" ] && echo present || echo missing)"
  printf 'kwin=%s\n' "$([ -e "$(rpath /etc/xdg/kwinrc)" ] && grep -c 'Enabled=' "$(rpath /etc/xdg/kwinrc)" >/dev/null && echo present || echo missing)"
}

parse_args "$@"
detect
case "$ACTION" in
  install)
    show_summary
    check_supported
    menu_main
    case "$ACTION" in
      install)
        menu_session
        menu_components
        do_install
        ;;
      switch) do_switch "$DRIVER" ;;
      verify) do_verify ;;
      rollback) do_rollback ;;
    esac
    ;;
  switch) do_switch "$DRIVER" ;;
  rollback) do_rollback ;;
  verify) do_verify ;;
esac
