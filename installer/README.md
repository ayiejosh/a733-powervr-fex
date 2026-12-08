# A733 open-stack installer

A single wizard for installing the open GPU stack on an existing Radxa
Cubie A7A/A7S/A7Z running the r9 Debian trixie image.

## How users get it

Use the **release tarball**, not a git clone:

```sh
wget https://github.com/ayiejosh/a733-powervr-fex/releases/download/<tag>/a733-installer-<version>.tar.gz
sha256sum -c a733-installer-<version>.tar.gz.sha256
tar xf a733-installer-<version>.tar.gz
cd a733-installer-<version>
sudo ./install.sh
```

The tarball contains the installer, the open payload, and these docs. Users do
not download the documentation separately.

`git clone --branch trixie ...` is the developer path. It contains the source
and docs but not necessarily a built payload.

Do not use `curl | bash`.

## Wizard

```text
Detect board / kernel / headers / GPU / session / SDDM / payload
  -> Main menu
  -> Driver + session
  -> Components
  -> Install root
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

Open+Wayland and vendor+X11 are the defaults. The other combinations are
offered but marked experimental in the UI until tested on that board.

## Commands

```sh
sudo ./install.sh                 # wizard
./install.sh --dry-run            # detect and show the plan
sudo ./install.sh --yes --driver open --session x11
sudo ./install.sh switch open --session wayland
sudo ./install.sh switch vendor --session x11
sudo ./install.sh rollback
sudo ./install.sh verify
```

`switch` writes the mode/session and requires a reboot. It never hot-swaps the
GPU driver while KWin or X is running.

## Payload contract

The release tarball contains:

```text
install.sh
docs/
payload/
  kernel/<kernel-release>/powervr.ko
  firmware/powervr/
  mesa/
  scripts/
  systemd/
```

The installer copies these into detected system paths, generates
`/etc/a733-open-stack.conf`, and stores state under
`/var/lib/a733-open-stack`. No `/home/radxa` path is assumed.

## Safety

- No U-Boot flash, kernel replacement, partition change, or data wipe.
- Existing SDDM/KWin/GPU configuration is backed up under
  `/var/lib/a733-open-stack/backup/`.
- Unsupported board/kernel/OS stops before writing.
- Missing payload stops before writing.
- `rollback` restores the backup and removes the open layer.
- Vendor blobs are never bundled; vendor setup remains a Radxa apt operation.
