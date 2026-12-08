# Cubie A7A — r9 U-Boot adoption and recovery plan

Date: 2026-12-08
Board: Radxa Cubie A7A (A733), UFS boot, Debian 13 trixie
Current kernel: `6.6.98-8-aw2511`
Current U-Boot: `2026.04-6` (r9, flashed to SPI 2026-12-07)
Pre-adoption U-Boot: package `2026.04-2`; running image `U-Boot 2018.07...`

Status: **applied and booting**. The SPI readback matched the expected r9 image before reboot. The old SPI image and UFS boot region are
backed up on the SD card. Keep this document for recovery, and do not reflash
without a fresh backup.

## TL;DR

- Flashing U-Boot **does not format or erase the UFS/rootfs/SD data**. It writes only the bootloader region.
- It **can make the board unbootable** if the new boot chain is incompatible or the write is interrupted.
- **UART alone is not a recovery transport.** UART lets you see logs and stop U-Boot if SPL/U-Boot still runs. If the BootROM cannot load SPL/U-Boot, use **FEL over USB-C** (hold the UBOOT key while powering on), or boot a recovery microSD.
- The A7A has an **onboard SPI flash for the bootloader**. The active U-Boot is probably in SPI, not UFS. The old 2018 U-Boot string in `/dev/sda` is likely a UFS fallback/old copy. Confirm the active source from the UART boot log before flashing either target.
- Back up **both** SPI and the UFS boot region before writing.

### Current vs candidate

| Item | Pre-r9 | r9 (now active) |
|---|---|---|
| Running U-Boot observed | `U-Boot 2018.07-17-boot-aw2501-g4c7078cfdf7` (Apr 29 2026) | `U-Boot 2026.04-6-boot-dlan17-g7358ae9f6c72` (Nov 30 2026) |
| Installed package | `u-boot-dlan17 2026.04-2`, held | `u-boot-dlan17 2026.04-6` |

| Boot chain | old `boot0_*.bin` + `boot_package.fex` + `sys_partition_nor.bin` | new single `u-boot-sunxi-with-spl.bin` (1.5 MB) |
| Source | pre-r9 patches/prebuilts | `radxa/u-boot` branch `u-boot-dlan17`, commit `7358ae9f6c72` |
| Main changes | — | 2026.04-3: new Allwinner boot chain, A733 SPI/UFS/PCIe/NVMe support, UFS boot offsets; 2026.04-4: A733-B voltage auto-config, patches moved into source; 2026.04-5/6: submodule updates |
| Update target | — | SPI: `/dev/mtd0` (`update_spinor`); UFS: `/dev/sda` (`update_bootloader /dev/sda 4096`, offset 1,056,768) |
| Data risk | — | bootloader corruption / no boot; **not** a partition format |

### Old vs new write layout

| Target | Old chain | New chain |
|---|---|---|
| SPI `/dev/mtd0` (8 MB) | `boot0_spinor.bin` at 0; `boot_package.fex` at 512 × 512; partition table at 3296 × 512 | `u-boot-sunxi-with-spl.bin` at 0 |
| UFS `/dev/sda` | boot0 at 256 × 512 (131,072); UFS boot0 at 2064 × 512 (1,056,768); boot package at 24576 × 512 (12,582,912) | `u-boot-sunxi-with-spl.bin` at 2064 × 512 (1,056,768) |

The first UFS partition starts at **134,217,728 bytes (128 MiB)**, so all bootloader writes are before user data. `dd` uses `conv=notrunc`; partitions are not modified.

## 1. Before touching U-Boot

### 1.1 Record the current state

```sh
uname -a
dpkg-query -W -f='${Package} ${Version}\n' \
  u-boot-dlan17 u-boot-radxa-a733 linux-image-radxa-a733 radxa-overlays-dkms
sudo lsblk -o NAME,SIZE,TYPE,TRAN,FSTYPE,MOUNTPOINTS,MODEL,SERIAL
sudo sfdisk -d /dev/sda
sudo cat /proc/cmdline
sha256sum /boot/extlinux/extlinux.conf
```

Save the output to `/mnt/sdcard/uboot-r9-preflight.txt`.

### 1.2 Back up the bootloader regions

Keep these on a **different** device, not only on the UFS you are about to modify.

```sh
# SPI: 8 MiB
sudo dd if=/dev/mtd0ro of=/mnt/sdcard/spi-uboot-backup-2026-12-07.bin \
  bs=1M count=8 status=progress
sha256sum /mnt/sdcard/spi-uboot-backup-2026-12-07.bin

# UFS: first 128 MiB covers the old boot chain; data partitions start at 128 MiB
sudo dd if=/dev/sda of=/mnt/sdcard/ufs-boot-backup-2026-12-07.bin \
  bs=1M count=128 status=progress
sha256sum /mnt/sdcard/ufs-boot-backup-2026-12-07.bin
```

Verify both backups are readable and the checksums are recorded. **A backup on the same UFS is not a recovery.**

### 1.3 Prepare recovery paths

- USB-to-TTL UART cable: 3.3 V levels, **do not connect VCC**.
- USB-C data cable for FEL.
- The UBOOT key location on the board.
- A known-good microSD image if microSD boot is available: `/mnt/sdcard/dl-r8/r8-kde.img` is the kept r8 image. Use a **separate** SD card; writing the image erases that card.
- Another computer with `picocom`, PhoenixSuit/LiveSuit, or a recent `sunxi-fel`.

## 2. Confirm the active boot medium

Do not flash both SPI and UFS blindly.

1. Connect UART0 with the board off:
   - Board GND (pin 6) → adapter GND
   - Board UART0_TXD (pin 8) → adapter RXD
   - Board UART0_RXD (pin 10) → adapter TXD
   - **Do not connect VCC**
   - 115200 8N1, no flow control
2. Open the console:
   ```sh
   picocom -b 115200 /dev/ttyUSB0
   ```
3. Power on and capture the first screen. The first U-Boot banner identifies the version and the device it loaded from.
4. If the banner is `2018.07...`, the old loader is still active. If it disappears after the update, the active target was wrong or the new loader failed.

The A7A product brief lists **onboard SPI flash for the bootloader**. The SPI dump does not contain plaintext U-Boot, which is consistent with a signed/compressed image. Treat **SPI as the likely active target**, but confirm with the UART banner.

## 3. Installing and flashing r9 U-Boot

### 3.1 Install the package only (no flashing)

The package installation does not flash the bootloader; it only installs the binary and `setup.sh`.

```sh
sudo apt-mark unhold u-boot-dlan17 u-boot-radxa-a733
sudo apt-get install -y u-boot-dlan17 u-boot-radxa-a733
```

Verify the installed image:

```sh
ls -lh /usr/lib/u-boot/radxa-a733/
strings /usr/lib/u-boot/radxa-a733/u-boot-sunxi-with-spl.bin \
  | grep -m2 'U-Boot 2026.04-6'
```

### 3.2 Flash exactly one target

**If UART confirms SPI is active:**

```sh
sudo /usr/lib/u-boot/radxa-a733/setup.sh update_spinor /dev/mtd0
```

**If UART confirms UFS is active:**

```sh
sudo /usr/lib/u-boot/radxa-a733/setup.sh update_bootloader /dev/sda 4096
```

Do not run both. Do not interrupt power during either command.

### 3.3 First boot

Keep UART connected, power on, and capture the full log. Success criteria:

- UART shows `U-Boot 2026.04-6-boot-dlan17...`.
- Existing extlinux entries are visible.
- Kernel `6.6.98-8-aw2511` boots.
- `lsblk`, `/config`, `/boot/efi`, `/`, and `/mnt/sdcard` are intact.
- CRD, fan service, and data are intact.

## 4. If it does not boot

### Decision tree

1. **UART shows SPL/U-Boot output and a prompt**
   - Press a key to stop autoboot.
   - Select the old `6.6.98-7` kernel entry if the menu is available.
   - If the old entry boots, restore the old bootloader from the backup and investigate.
   - UART is enough here because the bootloader is alive.

2. **UART shows SPL output but hangs before U-Boot**
   - The new SPL/DRAM init is incompatible.
   - UART cannot transfer a new image. Use FEL or boot from microSD.
   - Do not keep retrying the same write.

3. **UART shows nothing at all**
   - BootROM/SPL is not loading.
   - UART alone cannot revive it.
   - Enter **FEL mode** via USB-C and the UBOOT key, or boot a recovery microSD.

### FEL recovery (primary recovery path)

1. Power off the board.
2. Connect USB-C to the PC with a **data** cable.
3. Hold the **UBOOT** key.
4. Power on, then release the UBOOT key.
5. On the PC, verify the Allwinner FEL device appears and use Radxa's supported tool (PhoenixSuit/LiveSuit) to install the r8 image or a recovery image. A recent `sunxi-fel` may work for A733, but A733 FEL support is newer; prefer Radxa's documented tool.

This can restore the system, but a full image install may erase user data. Use it only after the backup and only when UART/SD recovery is not possible.

### microSD recovery

If the A7A boots from microSD with priority, use a separate card:

```sh
# On a host, write the known-good r8 image to the recovery SD.
# Replace /dev/sdX with the SD device, NOT the board's UFS.
sudo dd if=/mnt/sdcard/dl-r8/r8-kde.img of=/dev/sdX bs=4M status=progress
sync
```

Boot from the SD card, then restore the captured UFS boot region from the backup:

```sh
# Only from the SD recovery system; /dev/sda is the board UFS.
sudo dd if=/path/to/ufs-boot-backup-2026-12-07.bin of=/dev/sda \
  bs=1M count=128 conv=notrunc status=progress
sudo sync
```

For SPI, restore from the recovery system only if `/dev/mtd0` is exposed:

```sh
sudo flashcp /path/to/spi-uboot-backup-2026-12-07.bin /dev/mtd0
```

Verify the target device before every restore command. Restoring to the wrong disk destroys data.

## 5. What is preserved, what can be lost

| Item | U-Boot-only flash | FEL/full image reinstall |
|---|---|---|
| `/config` | preserved | may be overwritten |
| `/boot/efi` | preserved | may be overwritten |
| `/` rootfs and user data | preserved | erased/replaced |
| `/mnt/sdcard` | preserved | preserved unless you write the SD |
| extlinux entries | preserved | replaced with image defaults |
| CRD/fan configs | preserved | replaced with image defaults |
| U-Boot environment | may reset | reset |
| Bootability | at risk | restored to image state |

## 6. Answer to “can UART revive it?”

**Only if the boot ROM still loads SPL/U-Boot.** UART is a console, not a flashing interface. It can:

- show the boot log,
- stop autoboot,
- select another kernel,
- run U-Boot commands.

It cannot recover a corrupted SPL/BootROM. For that, use **FEL over USB-C** or a recovery microSD.

## References

- [Radxa A7A UBOOT key / FEL entry](https://docs.radxa.com/en/cubie/a7a/hardware-use/uboot-key)
- [Radxa A7A FEL mode](https://docs.radxa.com/en/cubie/a7a/low-level-dev/install-system/fel-install-system/fel-mode)
- [Radxa A7A serial debugging / UART0 pins](https://docs.radxa.com/en/cubie/a7a/system-config/uart-debug)
- [Radxa A7A SPI boot firmware burn](https://docs.radxa.com/cubie/a7a/getting-started/install-system/nvme-system/burn-spi)
- [Radxa A7A product brief: onboard SPI flash](https://dl2.radxa.com/cubie/a7a/docs/rad-doc-0155_radxa_cubie_a7a_product_brief__revision_1.1_g0171fe9.pdf)
- [linux-sunxi FEL overview](https://linux-sunxi.org/FEL)
