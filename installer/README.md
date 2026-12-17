# A733 open-stack installer

A single wizard for installing the open GPU stack alongside the vendor stack
on an existing Radxa Cubie A7A/A7S/A7Z running the r9 Debian trixie image.

## How users get it

Use the **release tarball**, not a git clone:

```sh
wget https://github.com/ayiejosh/a733-powervr-fex/releases/download/<tag>/a733-installer-<version>.tar.gz
sha256sum -c a733-installer-<version>.tar.gz.sha256
tar xf a733-installer-<version>.tar.gz
cd a733-installer-<version>
sudo ./install.sh
```

The tarball contains `install.sh`, the docs, and the open-stack payload. Users
do not download the documentation separately.

`git clone --branch trixie ...` is the developer path. It contains source and
docs but not a built payload.

Do not use `curl | bash`.

## Release payload

Build a release on a working A733 after the open stack is installed:

```sh
cd /path/to/a733-powervr-fex
./installer/build-release.sh --version 0.1.0
# -> dist/a733-installer-0.1.0.tar.gz
#    dist/a733-installer-0.1.0.tar.gz.sha256
```

The build script snapshots the installed open stack into:

```text
a733-installer-<version>/
  install.sh
  README.md
  PROJECT-README.md
  docs/
  payload/
    payload.conf
    files.list
    rootfs/
      lib/modules/<kernel>/extra/powervr/powervr.ko
      lib/firmware/powervr/
      opt/mesa-open/
      opt/mesa-native/
      usr/local/bin/startplasma-native
      usr/local/sbin/{open-driver-select,open-stack-libs,open-stack-guard}.sh
      usr/local/sbin/{fan-curve,cpu-mode}.sh
      usr/local/sbin/{cpu-boost.py,irq-affinity.sh}
      usr/share/wayland-sessions/plasma-native.desktop
      etc/systemd/system/...
      etc/udev/rules.d/...
      etc/modprobe.d/...
```

The payload is matched to the running kernel and checked again during install.
Binaries are release artifacts, never committed to git. Vendor proprietary
blobs are not included.

## Wizard

```text
Detect board / kernel / headers / GPU / session / SDDM / payload
  -> Main menu (install / switch / verify / rollback / exit)
  -> Driver + session
  -> Components
  -> Confirm / dry run
  -> Install
  -> Reboot
```

Driver and session are independent:

| Choice | Driver | Session |
|---|---|---|
| Open + Wayland | `powervr` | `plasma-native` |
| Open + X11 | `powervr` | `plasmax11` |
| Vendor + X11 | `pvrsrvkm` | `plasmax11` |
| Vendor + Wayland | `pvrsrvkm` | `plasma-native` |

Open+Wayland and vendor+X11 are the defaults. Other combinations are offered
but experimental until tested on the target board.

Components:

- Open GPU stack (required in the payload)
- Vendor fallback (default)
- Fan curve (optional service enabled by the wizard)
- CPU idle profile (optional `cpu-mode` + `irq-affinity` services)

The CRD bridge is not bundled: the full bridge runtime and CRD rootfs are
external assets; the repo contains only CRD service wrappers/docs.

## Commands

```sh
sudo ./install.sh                 # wizard
./install.sh --dry-run            # detect and show the plan
sudo ./install.sh --yes --driver open --session x11 --components open,vendor,fan
sudo ./install.sh switch open --session wayland
sudo ./install.sh switch vendor --session x11
sudo ./install.sh verify
sudo ./install.sh rollback
```

`--root PATH` installs into an alternate root for testing/offline image work;
normal installs use `/`.

`switch` writes the selected driver/session to the boot-mode and display
configuration. It requires a reboot and never hot-swaps the GPU driver while
KWin or X is running.

## Safety

- No U-Boot flash, kernel replacement, partition change, or data wipe.
- Existing files touched by the payload, SDDM, KWin, config, and boot mode are
  backed up under `/var/lib/a733-open-stack/backup/install-<stamp>`.
- Unsupported board/OS, missing headers, missing SDDM, missing/mismatched
  payload, or mismatched kernel stop before writing.
- `rollback` restores backed-up files, removes files added by the installer,
  removes the state/config, and leaves the vendor stack selected.
- Vendor setup remains a Radxa apt operation; it is not part of this payload.
