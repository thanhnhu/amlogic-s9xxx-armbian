# Magicsee N5 Max X4 — Flow

**English** | [Tiếng Việt](FLOW.magicsee-n5-max-x4.vi.md)

[← Main README](README.md) · [Box README](README.magicsee-n5-max-x4.md)

Three separate flows:

| Flow | When | Output |
|---|---|---|
| **A. Kernel bundle** | Whenever ophub `kernel_s905x4` has a new version, or a driver/DTB changes | `<kver>.tar.gz` in the fork's `kernel_s905x4` release |
| **B. Image** | When a new image is needed (new Armbian/Debian, rootfs changes) | `Armbian_*_magicsee-n5-max-x4_*.img.gz` |
| **C. Kernel upgrade on the box** | After a new bundle is published | Box runs the new kernel, drivers match it |

The box **never builds** drivers. Everything is built either on an arm64 Linux host (sections below) or on GitHub Actions.

### On GitHub Actions

Workflow **Build Magicsee N5 Max X4** ([`.github/workflows/build-magicsee.yml`](.github/workflows/build-magicsee.yml)), started from the
*Actions* tab (*Run workflow*). It runs flow A and B on an arm64 runner: drivers build natively, the image chroot needs no qemu.

| Input | Default | |
|---|---|---|
| `kernel_version` | `6.18.59` | base kernel from ophub `kernel_s905x4` |
| `armbian_release` | `trixie` | base image (latest ophub `*-trunk_*.img.gz`) |
| `publish_kernel` | yes | upload the bundle to the fork's `kernel_s905x4` release |
| `build_image` | yes | run `rebuild` + `build-image-post.sh` |
| `publish_image` | no | upload the image to a release named after it (`Armbian_<armbian-ver>_amlogic_magicsee-n5-max-x4_<release>_<kver>`, e.g. `Armbian_27.02.0_amlogic_magicsee-n5-max-x4_trixie_6.18.59`); otherwise a 14-day artifact |
| `wifi_ref`, `aml_bt_ref` | `6.18.40` | driver repo branches or tags |

---

## 0. Build host (arm64 Linux)

An arm64 host builds the drivers natively and runs the image chroot without qemu. An x86_64 host also works (cross-compiler + qemu).

```bash
# Get the tree with git on Linux. Do not copy a Windows checkout: core.symlinks=false there
# turns the symlinks in different-files into text files.
git clone -b magicsee-n5-max-x4/27.02.0 git@github.com:thanhnhu/amlogic-s9xxx-armbian.git ~/amlogic-armbian
git clone -b 6.18.40 https://github.com/thanhnhu/wifi-amlogic-w1.git ~/src/wifi-amlogic-w1
git clone -b 6.18.40 https://github.com/thanhnhu/aml_bt.git          ~/src/aml_bt

sudo apt-get install -y $(curl -fsSL https://ophub.org/ubuntu2604-build-armbian-depends)
sudo apt-get install -y build-essential bc bison flex libssl-dev libelf-dev kmod device-tree-compiler pigz
# x86_64 host only:
sudo apt-get install -y gcc-aarch64-linux-gnu qemu-user-static binfmt-support
```

---

## A. Kernel bundle

Script: [`magicsee/build-kernel-bundle.sh`](magicsee/build-kernel-bundle.sh).

```bash
./magicsee/build-kernel-bundle.sh 6.18.59          # -> ~/magicsee-out/6.18.59.tar.gz
```

Environment variables: `WIFI_SRC`, `BT_SRC` (default `~/src/...`), `OUT`, `WORK`. The script uploads nothing.

What it does:

1. Downloads `https://github.com/ophub/kernel/releases/download/kernel_s905x4/<kver>.tar.gz` and checks its `sha256sums`.
2. Unpacks `header-<kver>-meson64.tar.gz` and runs `olddefconfig` + `scripts` for `ARCH=arm64`. The ophub header package carries no host tools (`fixdep`, `modpost`).
3. Builds against those headers (natively on arm64, cross-compiled on x86_64):
   - `wifi-amlogic-w1/project_w1` → `aml_sdio.ko`, `vlsicomm.ko`
   - `aml_bt` → `sdio_bt.ko`; `drivers/bluetooth` of the exact `<kver>` from kernel.org + `kernel/hci_aml-w155s1.patch` → `hci_uart.ko`
   - front panel: nothing to build, the devmfc base kernel has `tm16xx` built in (the script warns if it does not)

   Build-time fixes live in `magicsee/patches/<repo>/*.patch` and are applied to a copy, so the driver repos stay untouched.
   The directory is empty today; the `michael_mic()` clash with 6.18.59+ is fixed in wifi-amlogic-w1 itself (`1bd650f`).
4. Unpacks `modules-<kver>-meson64.tar.gz`, replaces the same-named modules in place (`kernel/drivers/net/wireless/amlogic/`, `kernel/drivers/bluetooth/`), and runs `depmod -b … -F System.map` on the host (depmod is architecture independent).
5. Compiles `magicsee/dts/meson-sc2-magicsee-n5-max-x4.dts` and adds it to `dtb-amlogic-<kver>-meson64.tar.gz`.
6. Regenerates `sha256sums`, writes `BUILDINFO` (source commits) and packs `<kver>.tar.gz`.

Every new module is checked: `modinfo -F vermagic` must equal `<kver>-meson64`, otherwise the script stops.

Publish (manual step):

```bash
gh release create kernel_s905x4 --repo thanhnhu/amlogic-s9xxx-armbian --title kernel_s905x4 --notes "..."   # once
gh release upload kernel_s905x4 ~/magicsee-out/<kver>.tar.gz --repo thanhnhu/amlogic-s9xxx-armbian --clobber
```

The release keeps ophub's tag name: `armbian-update` only accepts the `KERNEL_TAGS` it knows (`stable`, `flippy`, `beta`, `rk3588`, `rk35xx`, `s905x4`).

Or use it locally without publishing: unpack it to `build-armbian/kernel/s905x4/<kver>/`, and `rebuild` will take the kernel from there.

---

## B. Image

### B1. Base image

From the ophub release `Armbian_trixie_arm64_server_<YYYY.MM>` (file `*-trunk_*.img.gz`).

```bash
mkdir -p ~/amlogic-armbian/build/output/images
gzip -dc ~/armbian-base/Armbian_27.02.0-trunk_trixie_arm64_6.18.68.img.gz \
  > ~/amlogic-armbian/build/output/images/Armbian_27.02.0-trunk_trixie_arm64_6.18.68.img
```

The base image has a single ext4 partition (starting at sector 8192). It already has `dkms`/`gcc`/`network-manager`/`wpasupplicant`/`iw`, but **not** `bluez` or `ir-keytable`.

### B2. Rebuild

```bash
cd ~/amlogic-armbian
# Row 602 says s905x4/6.18.y. -r picks the repository whose kernel_s905x4 release is used:
#   -r thanhnhu/amlogic-s9xxx-armbian : this fork's bundle (our WiFi/BT drivers + DTB)
#   no -r                             : ophub/kernel, the shared S905X4 kernel (its own W1 drivers)
sudo ./rebuild -b magicsee-n5-max-x4 -k 6.18.59 -a false -r thanhnhu/amlogic-s9xxx-armbian
```

`rebuild` downloads the kernel from `<repo>/releases/download/kernel_s905x4/<kver>.tar.gz`, unless the bundle is already unpacked in `build-armbian/kernel/s905x4/<kver>/`,
plus `ophub/u-boot` and `ophub/firmware` (`aml/w1_bt_fw_uart.bin`, `aml_wifi_*`).
It writes `KERNEL_REPO` and `KERNEL_TAGS='s905x4'` to `/etc/ophub-release`, so `armbian-update` on the box uses the right repository.

### B3. Image post-processing (`magicsee/build-image-post.sh`)

```bash
sudo ./magicsee/build-image-post.sh build/output/images/Armbian_*_magicsee-n5-max-x4_*.img.gz
```

It mounts the image and works in a chroot (natively on arm64, through `qemu-aarch64-static` on x86_64):

1. `apt-get install --no-install-recommends bluez ir-keytable`
2. `apt-mark hold` on the installed `linux-image-*` / `linux-dtb-*` / `linux-u-boot-*` packages of the base image
3. `/etc/rc_keymaps/magicsee.toml` (from `amlogic-remote-1`, `0xf709`) plus a `meson-ir` line in `/etc/rc_maps.cfg`; `ir-keytable`'s udev rule loads it when `rc0` appears
4. Pins `/boot` in `/etc/fstab` to the image's own boot partition UUID (rebuild leaves `LABEL=BOOT`, which matches the eMMC's devmfc Debian too)
5. Checks that `magicsee-panel.service` is enabled (the service and its `multi-user.target.wants` link ship in `different-files`)
6. `apt-get clean`, unmount, compress to `.img.gz` with a `.sha256`

Not done yet: `wlan-5g-warmup` (from the wifi repo).

### B4. DTB in the repo

`platform-files/amlogic/bootfs/dtb/amlogic/meson-sc2-magicsee-n5-max-x4.dtb` must be rebuilt after every DTS change:

```bash
cd ~/amlogic-armbian/build-armbian/armbian-files
dtc -I dts -O dtb \
  -o platform-files/amlogic/bootfs/dtb/amlogic/meson-sc2-magicsee-n5-max-x4.dtb \
  ~/amlogic-armbian/magicsee/dts/meson-sc2-magicsee-n5-max-x4.dts
```

dtc prints `clocks_property` / `unit_address` warnings. That is normal for a DTS decompiled from a DTB.

---

## C. Kernel upgrade on the box

```bash
armbian-update              # uses KERNEL_REPO / KERNEL_TAGS from /etc/ophub-release
armbian-update -k 6.18.70   # or a specific version
```

Kernel, modules (with our drivers) and DTB are replaced **together**, so they never drift apart,
and `armbian-update` writes the new version to `release=` in `/boot/boot.config`.
Do not upgrade the kernel with `apt`. The Armbian kernel package is already on hold.

Images built before branch `27.02.0` cannot do this: their `KERNEL_TAGS='magicsee'` is rejected (reset to `stable`),
and their `armbian-update` only updates `boot.config` for model 601. Flash a newer image instead.

---

## D. Flash and test (USB first, leave the eMMC alone)

1. Write the image to a USB stick (BalenaEtcher / `dd`). SD cards do not boot on this box.
2. Plug in the stick, hold the reset button in the AV jack, power on, keep holding for about 7 seconds.
3. Check:

```bash
cat /proc/device-tree/model                            # Magicsee N5 Max X4
modinfo -F vermagic vlsicomm hci_uart                  # same kernel as uname -r
findmnt -no SOURCE /boot                               # the USB (/dev/sda1), never mmcblk1p1
ip -br link; iw dev                                    # eth0, wlan0
hciconfig; dmesg | grep -i fw_version                  # hci0 UP, fw_version present
ls /sys/class/rc/rc0; ir-keytable -t                   # remote key presses show scancodes/keys
ls /sys/class/leds                                     # power, tm16xx::colon, tm16xx::play, ...
systemctl status magicsee-panel                        # front panel shows the time
cat /sys/class/thermal/thermal_zone*/temp
```

4. Install to the eMMC only once it is stable, as described in [section D2](#d2-run-from-ram-and-install-on-the-emmc-without-usb), not with `armbian-install`. Back up the current eMMC (devmfc Debian) first:
   `dd if=/dev/mmcblk1 bs=4M status=progress | gzip -1 > emmc_debian_backup.img.gz`

---

## D2. Run from RAM and install on the eMMC, without USB

The [`magicsee/ramtest`](magicsee/ramtest) kit runs a new ROM entirely from RAM and leaves the installed system alone. When the ROM is good, it is installed on the eMMC from there.

**Do not use `armbian-install` on this box.** On S905X4 it repartitions from 68 MiB, over the u-boot environment at 116 MiB that holds the boot order of the devmfc multiboot.

Requirements:

- The box boots from the eMMC through the devmfc multiboot, and `/etc/fw_env.config` points at the u-boot environment: `/dev/mmcblk1 0x7400000 0x10000 0x200`.
- The eMMC has exactly two partitions, FAT (`/boot`) and ext4 (`/`), with about 1.5 GB free.
- You log in to the box over SSH with a key.

Build the kit on the arm64 host, then copy the `kit` folder to the box:

```bash
sudo ./magicsee/ramtest/build-ramtest.sh build/output/images/Armbian_*_magicsee-n5-max-x4_*.img.gz ~/ramtest-out
```

On the installed system:

```bash
./kit/ramtest.sh install     # copy the kit to /boot and /ramtest
./kit/ramtest.sh selftest    # first time only: test u-boot's one-time boot flag, then reboot
./kit/ramtest.sh arm         # the next boot runs the ROM from RAM, the one after it the installed system
reboot
```

In the RAM system (same IP, SSH keys and root password as the installed one; it returns to that one after 30 minutes):

```bash
ramtest-keep                             # stay, do not return automatically
/.ramtest/ram/ramtest.sh flash           # only show what would be installed, and where
/.ramtest/ram/ramtest.sh flash --erase   # ERASE the system on the eMMC and install the ROM, about 3 minutes
reboot
```

On the new system, once everything works:

```bash
/ramtest/ramtest.sh confirm              # the system on the eMMC is the default boot again
```

- Until `confirm`, the RAM system is the default boot. If the power fails during the installation, or the new system does not come up, switch the power off and on and install again from the RAM system. Only a power cut in the first 20 seconds or so after formatting needs a USB stick.
- To reboot the new system before `confirm`, run `fw_setenv onetime_boot_order emmc` first.
- The partition table, bootloader, SSH keys, root password, time zone and MAC address are kept. Applications and their settings are not: back them up yourself.
- When all is well, `/ramtest/ramtest.sh remove` deletes the kit and frees about 700 MB.

---

## E. Moving to a new version (branch)

```bash
git remote add upstream https://github.com/ophub/amlogic-s9xxx-armbian.git   # once
git switch magicsee-n5-max-x4/27.02.0
git switch -c magicsee-n5-max-x4/<new-ver>
git fetch upstream && git rebase upstream/main
```

The old branch stays as it is, to rebuild old images when needed. After the rebase, re-check the `model_database.conf` format,
the `boot.config` `release=` handling in `rebuild` and `armbian-update` (upstream still keys it on model 601), and the s905x4 row in `README.md`.

---

## F. Kernel 7 (later)

- SC2 is not in mainline Linux. `kernel_s905x4` is based on devmfc's patches (`devmfc/linux` is public up to `meson64-6.14`).
- Needed: a 7.x tree plus the SC2 patches (pinctrl, clk, pwrc, dwmac, mmc, `meson-s4-dw-hdmi`, `meson-s4-ir`), with a self-built kernel replacing step A1.
  Steps A2–A6 stay the same. Change column 9 of row 602 to `s905x4/<7.x>.y`.
- The drivers must be ported to the 7.x API. Keep the 6.18 bundle as a fallback.
