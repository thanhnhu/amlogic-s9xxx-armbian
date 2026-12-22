# Magicsee N5 Max X4 (S905X4 / SC2)

Model ID `602`, board `magicsee-n5-max-x4`.

| | |
|---|---|
| SoC / RAM / eMMC | Amlogic S905X4 (SC2), 4 GB, 32 GB |
| Ethernet | 100 Mbit, internal PHY |
| WiFi / BT | Amlogic W1 (W155S1, SDIO `8888:8888`), BT on UART `serial@fe080000` |
| Front panel | FD6551, 2 wires (clk `GPIOD_6`, dat `GPIOD_7`), driven by the `tm16xx` driver built into the `kernel_s905x4` kernels |
| IR | `meson-s4-ir`, NEC |
| Kernel | `kernel_s905x4`; it must have `CONFIG_PINCTRL_MESON_SC2`, `CONFIG_COMMON_CLK_SC2_PERIPHERALS` and `CONFIG_COMMON_CLK_SC2_PLL` |

## Boot

SC2 has no mainline u-boot, so the box boots the image with its stock u-boot, through the devmfc boot chain in `bootfs/`
(`aml_autoscript` → `bootscript` → `boot.config` + `box-config/`), the same as model 601.
`boot.config` selects `box=magicseen5maxx4`, whose config loads `dtb/amlogic/meson-sc2-magicsee-n5-max-x4.dtb`.
Its `release=` names the kernel the bootscript loads (`vmlinuz-${release}`); `rebuild` and `armbian-update` keep it in step with the installed kernel.

First boot from USB: write the image to a USB stick, hold the reset button in the AV jack while powering on, and keep holding for about 7 seconds.
SD cards do not boot on this box.

## rootfs

- `modules-load.d/magicsee-w1.conf`: loads `aml_sdio`, `vlsicomm`, `sdio_bt`.
- `ir-nec.service`: enables the NEC protocol on `rc0`. Key mapping needs `ir-keytable` and a keymap of the remote.
- `magicsee-panel.service`: the `tm16xx` driver reads no segment map from the device tree, so the service writes this panel's map
  (devmfc `map6`, colon on byte 0 bit 4) and shows a clock with a blinking colon.
- `NetworkManager/conf.d/90-magicsee-p2p0.conf`: leaves the W1 `p2p0` interface unmanaged. Its P2P scans make the driver
  reject `wlan0` scans for a while, which delays autoconnect after boot.

The base image has no `bluez` and no `ir-keytable`: `apt install bluez ir-keytable`.

## Not supported

- Audio: the mainline-based SC2 kernels have no audio support.
- CPU frequency scaling: the DTB has no `cpu-supply`, the CPU stays at the boot clock.
- `armbian-install` to eMMC is not tested.

DTS source and more notes on this box:
[thanhnhu/amlogic-s9xxx-armbian, branch `magicsee-n5-max-x4/27.02.0`](https://github.com/thanhnhu/amlogic-s9xxx-armbian/tree/magicsee-n5-max-x4/27.02.0).
