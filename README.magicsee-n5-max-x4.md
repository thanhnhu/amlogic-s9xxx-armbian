# Magicsee N5 Max X4 — Armbian

**English** | [Tiếng Việt](README.magicsee-n5-max-x4.vi.md)

[← Main README](README.md) · [Build / flash / kernel upgrade flow](FLOW.magicsee-n5-max-x4.md)

Board support for the **Magicsee N5 Max X4** (Amlogic S905X4 / SC2), built on
[ophub/amlogic-s9xxx-armbian](https://github.com/ophub/amlogic-s9xxx-armbian).

| | |
|---|---|
| Model ID / Board | `602` / `magicsee-n5-max-x4` |
| BOOT_CONF | `boot.config` (devmfc bootscript, `box=magicseen5maxx4`) |
| Kernel | Release `kernel_s905x4` of this fork = ophub `kernel_s905x4` **plus** this box's drivers and DTB (see [Kernel bundle](#kernel-bundle)) |
| Branch | `magicsee-n5-max-x4/<armbian-version>`, e.g. `magicsee-n5-max-x4/27.02.0` |

---

## Approach

1. **All hardware is described in the box's DTB** (`meson-sc2-magicsee-n5-max-x4.dtb`): WiFi power, BT UART, IR, power LED, VFD, SD card detect.
   Nothing patches the DTB on the box, no overlays, no boot-time service pushing hardware settings.
2. **Drivers are built on a build host (arm64 Linux or GitHub Actions) and ship with the kernel.** The fork's `kernel_s905x4` release is ophub `kernel_s905x4` plus our drivers (WiFi, BT) plus the DTB.
   The box **never compiles anything**. No DKMS: the box is too weak for it.
3. **Kernel upgrades go through `armbian-update`.** Kernel, modules and DTB are replaced together from the fork's `kernel_s905x4` release, so the drivers always match the kernel,
   and `armbian-update` points `/boot/boot.config` at the new kernel. The Armbian kernel package left in dpkg is put on `apt-mark hold`.
4. **The image only adds the packages the hardware needs**: `bluez`, `ir-keytable`. No application packages.
5. **One branch per version**: `magicsee-n5-max-x4/<ver>`. Old branches are kept so old builds can be reproduced.

Details: [Kernel bundle](#kernel-bundle) · [FLOW](FLOW.magicsee-n5-max-x4.md).

---

## Hardware

| Component | Details |
|---|---|
| SoC | Amlogic S905X4 (SC2), 4× Cortex-A55, Mali-G31 |
| Reference board | `sc2_s905x4_ah212` (an X96 X4 clone, devmfc `box=x96x4`) |
| RAM / eMMC | 4 GB / 32 GB (`mmcblk1`) |
| Ethernet | 100 Mbit, internal PHY (`rmii`) |
| WiFi + BT | Amlogic **W1 / W155S1** (SDIO `8888:8888`), BT on UART `serial@fe080000` |
| Display | **FD6551** front panel, 2 wires (clk/dat, no strobe) |
| IR | `remote_input_d5`, NEC protocol |
| Power LED | GPIO `0x28`, wired to the board directly, not through the panel controller |
| Buttons | Only the reset/update button in the AV jack, read by u-boot. Android's `gpio_keypad` and `adc_keypad` are both `disabled` |
| Audio | HDMI/SPDIF exist in Android, **not yet** in the mainline SC2 DTS |

### GPIO map

The Android DTB (phandle `0x1b`) and the Magicsee DTB (phandle `0x13`) use the same numbering. Pin names follow `dt-bindings/gpio/meson-sc2-gpio.h`.

| GPIO | Pin | Function | Node in the Magicsee DTB |
|---|---|---|---|
| `0x18` | | SD card detect | `sd@fe08a000 cd-gpios` |
| `0x23` (35) | GPIOD_6 | Panel clock | `tm1628 clk-gpios` |
| `0x24` (36) | GPIOD_7 | Panel data | `tm1628 dat-gpios` |
| `0x28` | | Power LED | `leds/led-power` (`default-state = "keep"`) |
| `0x38` | | WiFi power/reset | `sdio-pwrseq reset-gpios`, `aml_wifi power_on-gpios` |
| `0x39` | | WiFi host wake | `aml_wifi interrupt-gpios` |
| `0x43` | | BT enable | `serial@80000/bluetooth enable-gpios` |
| `0x45` | | BT host wake | `interrupts = <0x5f …>` via gpio-intc |

### Front panel (FD6551)

- Source: Android openvfd [`magicsee-n5-max-x4-vfd.conf`](https://github.com/arthur-liberman/vfd-configurations/blob/master/magicsee-n5-max-x4-vfd.conf):
  `clk=35`, `dat=36`, no STB, `display_type=0x01,0x00,0x00,0x06` (T95, FD6551).
- Driver: the `tm16xx` driver **built into the devmfc kernels** that the kernel bundle is based on (`drivers/xtra/tm16xx`, v1.0.2, compatible `devmfc,fd6551`).
  The DTB node is `tm1628 { compatible = "devmfc,fd6551"; dat-gpios = <… 0x24 …>; clk-gpios = <… 0x23 …>; }`.
- That driver does not read a segment map from DT. `magicsee-panel.service` writes the map to `/sys/bus/platform/drivers/tm16xx/tm1628/mapping` at boot:
  `map6` of devmfc (4 digits on bytes 1–4, bits `3 4 5 0 1 2 6`) with the colon on byte 0 bit 4 (`04`; `map6` puts it on the USB icon).
  It then shows the time, blinking the colon through the digits string (`HHMM+COLON` / `HHMM-COLON`).
  Icons appear as `/sys/class/leds/tm16xx::{colon,play,pause,sd,setup,cvbs,resv1}`.
- Tested on the box with kernel 6.18.59: the driver binds, `map6` + `1234` renders correctly.
- Write anything else: `echo "1234" > /sys/bus/platform/drivers/tm16xx/tm1628/digits` (stop `magicsee-panel` first).

#### Kernels without the devmfc driver

Mainline (7.4) and the ophub stable kernels have no `tm16xx`. `magicsee/build-kernel-bundle.sh` warns when the base kernel lacks it; the panel then stays dark until a driver is added.

#### Compared with `enable-front-panel-led.sh` (wifi-amlogic-w1 repo)

That script fixes the panel **on the devmfc image**, where the X96 X4 DTB (TM1628, 3 wires, wrong pins) is booted.
Here the box's own DTB already has the right node, and there is no `linux-image` package whose DTB would need re-patching, so only its `map6` step is kept, in `magicsee-panel`.

### IR keymaps (Android DTB `custom_maps`)

| Map | customcode | Keys |
|---|---|---|
| `amlogic-remote-1` | `0xf709` | 45 (the remote that ships with the box) |
| `amlogic-remote-2` | `0xfe01` | 53 |
| `amlogic-remote-3` | `0xbd02` | 17 |

Each `keymap` entry is `(scancode << 16) | linux_keycode`. `magicsee/build-image-post.sh` converts map 1 to `/etc/rc_keymaps/magicsee.toml` (NEC address `0x09`), loaded by `ir-keytable` when `rc0` appears.

---

## Drivers

| Module | Source | Why not the one in the ophub kernel |
|---|---|---|
| `aml_sdio`, `vlsicomm` (WiFi) | [thanhnhu/wifi-amlogic-w1](https://github.com/thanhnhu/wifi-amlogic-w1) | The ophub build oopses in the rx path and hangs the box, and cannot associate on 5 GHz after a cold boot (no RF calibration) |
| `sdio_bt` | [thanhnhu/aml_bt](https://github.com/thanhnhu/aml_bt) | Built against the `aml_sdio` above |
| `hci_uart` (`hci_aml` patched for W155S1) | [thanhnhu/aml_bt](https://github.com/thanhnhu/aml_bt) `kernel/hci_aml-w155s1.patch` | The ophub build only knows `w155s2`. The W155S1 needs 600 ms after reset, otherwise it fails with `tx timeout` |
| `tm16xx` (front panel) | built into the devmfc base kernel | — |
| `meson-ir`, `leds-gpio` | in the base kernel | |

Userland packages added to the image: `bluez` (not in the base image) and `ir-keytable`.

### Kernel bundle

The box is too weak to **build drivers on the box**. A `.ko` only loads on the exact kernel it was built for:
`vermagic` must match character for character, and the ophub kernel has `MODVERSIONS` and `MODULE_FORCE_LOAD` off.
Upgrade the kernel but keep the old drivers and `modprobe` refuses them: **no WiFi, no BT, no front panel**.

So the drivers are built **on a build host** and packaged **together with the kernel**, the way ophub and AmakerGame already do it:

- ophub `kernel_s905x4` already carries `vlsicomm`, `aml_sdio`… inside `modules-<kver>.tar.gz`. The drivers ship with the kernel, not separately.
- Model 601 (X96) uses its own kernel repository (`AmakerGame/amlogic-s9xxx-armbian`, tag `kernel_s905x4`), and `armbian-update` switches to it automatically.
- Model 602 does the same with a **`kernel_s905x4`** release in the `thanhnhu/amlogic-s9xxx-armbian` fork.
  It keeps ophub's tag name on purpose: `armbian-update` only accepts the `KERNEL_TAGS` it knows (`stable`, `flippy`, `beta`, `rk3588`, `rk35xx`, `s905x4`) and resets anything else to `stable`.
  Row 602 says `s905x4/6.18.y`; `rebuild -r thanhnhu/amlogic-s9xxx-armbian` takes the fork's bundle, while a plain `rebuild` takes `ophub/kernel` (the shared S905X4 kernel with its own W1 drivers).
  Images built before branch `27.02.0` used the tag `magicsee` (release `kernel_magicsee`), which `armbian-update` rejects. Each `<kver>.tar.gz` asset holds:
  - `boot-<kver>.tar.gz`, `header-<kver>.tar.gz`: unchanged from ophub
  - `modules-<kver>.tar.gz`: ophub's, with the modules above replaced by builds from our sources, `depmod` re-run
  - `dtb-amlogic-<kver>.tar.gz`: ophub's, plus `meson-sc2-magicsee-n5-max-x4.dtb`
  - `sha256sums`, and a `BUILDINFO` recording the source commits

`rebuild` writes `KERNEL_REPO` and `KERNEL_TAGS` to `/etc/ophub-release`, so `armbian-update` on the box fetches the kernel with matching drivers by itself. Nothing is built on the box.
After installing a kernel, `armbian-update` writes its version to `release=` in `/boot/boot.config`: the devmfc bootscript loads `vmlinuz-${release}`, and the old kernel files are gone by then.
Upstream only did this for model 601; this branch does it for every `/boot/boot.config`, also in `armbian-update -s` (kernel rescue).

Built by [`magicsee/build-kernel-bundle.sh`](magicsee/build-kernel-bundle.sh) (flow A in [FLOW](FLOW.magicsee-n5-max-x4.md#a-kernel-bundle)).

#### Base kernel: 6.18.59, not 6.18.63

ophub `kernel_s905x4/6.18.63` (rebuilt by AmakerGame on a desktop host) **does not boot on SC2**: its config lacks
`CONFIG_PINCTRL_MESON_SC2`, `CONFIG_COMMON_CLK_SC2_PERIPHERALS` and `CONFIG_COMMON_CLK_SC2_PLL`
(most likely built from a tree without the non-public SC2 patches, so `olddefconfig` dropped them).
Without SC2 pinctrl and clocks, USB/eMMC/Ethernet never come up, the kernel waits for the root device forever,
and the screen stays on the vendor boot logo. Tested on this box: devmfc 6.18.40 boots the same USB rootfs and DTB, 6.18.63 hangs.
`kernel_s905x4/6.18.59` (devmfc build) has all three, so the bundle is built from it.
Before using any new `kernel_s905x4` version, check its `config-*` for those three options.

### How official Armbian handles this

- The kernel comes from apt (`linux-image-current-meson64`). Out-of-tree WiFi drivers are patched straight into the kernel source at build time (`armbian/build`, `drivers` patches), so they always ship with the kernel.
- Drivers that cannot be patched in use DKMS and build on the device. On a weak box that is slow, and it breaks when headers or RAM run short.
- The ophub image swaps the base image's kernel for the ophub kernel, but `linux-image-current-meson64` stays registered in dpkg. This image puts it on `apt-mark hold`, so `apt upgrade` cannot install the Armbian kernel over it.

---

## Status

Tested on the box with kernel `6.18.59-meson64`: image `26.11.0` from USB, image `27.02.0` from RAM and then from the eMMC (since 2026-12-23):

| Item | Status |
|---|---|
| Boot from USB, `/boot` = the USB's own partition | ✅ |
| Run from RAM, install on the eMMC without USB (`magicsee/ramtest`) | ✅ `27.02.0`: installs in about 3 minutes, boots from the eMMC in under a minute. How to: [FLOW section D2](FLOW.magicsee-n5-max-x4.md#d2-run-from-ram-and-install-on-the-emmc-without-usb) |
| Model DB `602`, `different-files`, `rebuild` | ✅ (the `26.11.0` image used the tag `magicsee/6.18.y`) |
| Kernel bundle | ✅ `6.18.59` (published as `kernel_magicsee` for `26.11.0`, as `kernel_s905x4` from `27.02.0` on); ⚠️ never use ophub `6.18.63` (see above) |
| Kernel upgrade (`armbian-update`) | ⚠️ broken on `26.11.0` (tag `magicsee` rejected, `boot.config` not updated); fixed on branch `27.02.0`, not tested on the box yet |
| Ethernet | ✅ |
| WiFi (`aml_sdio` + `vlsicomm` from wifi-amlogic-w1) | ✅ 5 GHz associates directly after a cold boot; 12/12 connect/disconnect cycles, scan stress, shutdown while connected, no oops. Needs the driver from commit `3a0d4bd` on (`kernel_s905x4` bundle and `27.02.0` image published since 2026-12-23); older ones can oops with the `fq` qdisc, the Armbian default |
| BT W155S1 (patched `hci_uart`) | ✅ `hci0` UP, `fw_version: date = 52.26`, no timeouts |
| IR + stock remote keymap | ✅ `rc0` NEC, keymap loaded by `ir-keytable` |
| Power LED | ✅ `/sys/class/leds/power`, polarity not checked |
| Front panel | ✅ clock with blinking colon (`magicsee-panel`) |
| CPU frequency scaling | ⚠️ none: the DTB has no `cpu-supply`, CPU stays at the boot clock (same DTB base as devmfc) |
| eMMC install with `armbian-install` | ❌ do not use it on this box: it repartitions from 68 MiB, over the u-boot environment at 116 MiB that holds the boot order of the devmfc multiboot. Use `magicsee/ramtest` |
| Audio | ❌ not supported by the SC2 DTS yet |

---

## Files

```
README.magicsee-n5-max-x4{,.vi}.md            # this README (EN / VI)
FLOW.magicsee-n5-max-x4{,.vi}.md              # build / flash / kernel upgrade flow (EN / VI)
magicsee/build-kernel-bundle.sh               # flow A: builds the kernel bundle (fork release kernel_s905x4)
magicsee/build-image-post.sh                  # flow B3: bluez, ir-keytable, keymap, holds, /boot UUID
magicsee/ramtest/                             # run the ROM from RAM, install it on the eMMC without USB (FLOW section D2)
.github/workflows/build-magicsee.yml          # flows A + B on GitHub Actions (arm64 runner)
magicsee/patches/<repo>/*.patch              # build-time fixes for the driver repos
magicsee/dts/                                 # DTS source + Android DTB dump (not in the image)
build-armbian/armbian-files/
├── common-files/etc/model_database.conf      # row 602
├── common-files/usr/sbin/armbian-update      # sets release= in /boot/boot.config after a kernel update
├── platform-files/amlogic/bootfs/dtb/amlogic/
│   └── meson-sc2-magicsee-n5-max-x4.dtb      # compiled DTB
└── different-files/magicsee-n5-max-x4/
    ├── bootfs/                               # → /boot
    └── rootfs/                               # → /
rebuild                                       # sets release= in boot.config (BOOT_CONF=boot.config: 601, 602)
```

The DTB needs its own name because `rebuild` unpacks the kernel's DTBs **after** `different-files`; a file with the same name would be overwritten.

### Why `different-files` is bigger than for most boxes

Most Amlogic boards in `model_database.conf` use `uEnv.txt` / `extlinux.conf` / `armbianEnv.txt` from `platform-files`, and their DTB comes with the kernel, so they need few or no `different-files`.
Only two boards use `BOOT_CONF=boot.config`: 601 (X96 Max Plus Ultra) and 602 (this box). They boot S905X4 through the devmfc boot chain, which is what this box boots with today. That chain lives in `bootfs/`:

| File | Role |
|---|---|
| `aml_autoscript`, `s905_autoscript`, `emmc_autoscript`, `cfgload` | Entry points the vendor u-boot runs (first boot via the reset button / USB / eMMC), all of them load `bootscript` |
| `bootscript`, `boot.scr` | devmfc boot script: reads `boot.config`, then `box-config/*.config`, loads kernel + DTB |
| `boot.config` | `box=magicseen5maxx4`, kernel `release=` (updated by `rebuild` and `armbian-update`) |
| `box-config/box-magicseen5maxx4.config` | Which DTB to load |
| `box-config/kernel-6.x.y*.config`, `s4-*.config` | Kernel command line; `*-debug-*` are only used with `debug=y` (serial console) |

`rootfs/` only holds what the DTB cannot express: module autoload for the W1 chip, the regulatory domain, the NEC protocol switch for the IR receiver, `magicsee-panel` (front-panel segment map + clock; enabled, like `ir-nec`, by a `multi-user.target.wants` link), and a NetworkManager drop-in that leaves `p2p0` unmanaged (its P2P scans block `wlan0` scans and delay autoconnect).

### Why there is no Armbian u-boot for S905X4

On most Amlogic boxes ophub's generic `s905_autoscript` chain-loads a mainline u-boot (`u-boot.ext` = `u-boot-<soc>.bin` from [ophub/u-boot](https://github.com/ophub/u-boot)), and that u-boot runs the standard `uEnv.txt` / `boot.scr` flow.
For SC2 there is no such u-boot: mainline U-Boot does not support the SC2 family, and official Armbian (`armbian/build`) does not support S905X4.
`u-boot-s905x4.bin` in ophub/u-boot is a 4 MB **dump of the X96 Max Plus Ultra's own bootloader partition** ([ophub/u-boot#61](https://github.com/ophub/u-boot/pull/61)), added only so `rebuild`'s overload step finds a file. `rebuild` still copies it to `/boot`, but nothing loads it.

So the box's **stock vendor u-boot** (the one on eMMC) is what boots this image. It lacks the variables `uEnv.txt` relies on (`kernel_addr_r` …), which is why `bootfs/` carries the small u-boot scripts that work with it (`aml_autoscript` → `bootscript` → `boot.config`). They were written by devmfc, but they are only boot scripts: the kernel is ophub's, the drivers are ours, the rootfs is Armbian.
