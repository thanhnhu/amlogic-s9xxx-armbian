# Magicsee N5 Max X4 — Flow

[English](FLOW.magicsee-n5-max-x4.md) | **Tiếng Việt**

[← README chính](README.md) · [README box](README.magicsee-n5-max-x4.vi.md)

Có 3 quy trình tách riêng:

| Quy trình | Khi nào chạy | Kết quả |
|---|---|---|
| **A. Kernel bundle** | Mỗi khi `kernel_s905x4` của ophub có bản mới, hoặc driver/DTB thay đổi | `<kver>.tar.gz` trong release `kernel_s905x4` của fork |
| **B. Image** | Khi cần image mới (Armbian/Debian mới, đổi rootfs) | `Armbian_*_magicsee-n5-max-x4_*.img.gz` |
| **C. Nâng kernel trên box** | Sau khi có bundle mới | Box chạy kernel mới, driver khớp version |

Box **không bao giờ tự build** driver. Mọi thứ được build trên máy Linux arm64 (các mục bên dưới) hoặc trên GitHub Actions.

### Trên GitHub Actions

Workflow **Build Magicsee N5 Max X4** ([`.github/workflows/build-magicsee.yml`](.github/workflows/build-magicsee.yml)), chạy từ tab
*Actions* (*Run workflow*). Workflow chạy quy trình A và B trên runner arm64: driver build native, chroot không cần qemu.

| Tham số | Mặc định | |
|---|---|---|
| `kernel_version` | `6.18.59` | kernel gốc từ `kernel_s905x4` của ophub |
| `armbian_release` | `trixie` | base image (`*-trunk_*.img.gz` mới nhất của ophub) |
| `publish_kernel` | có | upload bundle lên release `kernel_s905x4` của fork |
| `build_image` | có | chạy `rebuild` + `build-image-post.sh` |
| `publish_image` | không | upload image lên release đặt theo tên image (`Armbian_<armbian-ver>_amlogic_magicsee-n5-max-x4_<release>_<kver>`, vd `Armbian_27.02.0_amlogic_magicsee-n5-max-x4_trixie_6.18.59`); nếu không thì giữ dạng artifact 14 ngày |
| `wifi_ref`, `aml_bt_ref` | `6.18.40` | branch hoặc tag của các repo driver |

---

## 0. Máy build (Linux arm64)

Máy arm64 build driver native và chroot image không cần qemu. Máy x86_64 cũng được (thêm cross-compiler và qemu).

```bash
# Lấy source bằng git trên Linux. Đừng copy bản checkout trên Windows: core.symlinks=false ở đó
# biến các symlink trong different-files thành file text.
git clone -b magicsee-n5-max-x4/27.02.0 git@github.com:thanhnhu/amlogic-s9xxx-armbian.git ~/amlogic-armbian
git clone -b 6.18.40 https://github.com/thanhnhu/wifi-amlogic-w1.git ~/src/wifi-amlogic-w1
git clone -b 6.18.40 https://github.com/thanhnhu/aml_bt.git          ~/src/aml_bt

sudo apt-get install -y $(curl -fsSL https://ophub.org/ubuntu2604-build-armbian-depends)
sudo apt-get install -y build-essential bc bison flex libssl-dev libelf-dev kmod device-tree-compiler pigz
# Chỉ máy x86_64:
sudo apt-get install -y gcc-aarch64-linux-gnu qemu-user-static binfmt-support
```

---

## A. Kernel bundle

Script: [`magicsee/build-kernel-bundle.sh`](magicsee/build-kernel-bundle.sh).

```bash
./magicsee/build-kernel-bundle.sh 6.18.59          # ra ~/magicsee-out/6.18.59.tar.gz
```

Biến môi trường: `WIFI_SRC`, `BT_SRC` (mặc định `~/src/...`), `OUT`, `WORK`. Script không upload gì.

Các bước script làm:

1. Tải `https://github.com/ophub/kernel/releases/download/kernel_s905x4/<kver>.tar.gz`, kiểm tra `sha256sums`.
2. Giải nén `header-<kver>-meson64.tar.gz`, rồi chạy `olddefconfig` + `scripts` với `ARCH=arm64`. Header của ophub không có sẵn `fixdep`/`modpost`.
3. Build với header đó (native trên arm64, cross-compile trên x86_64):
   - `wifi-amlogic-w1/project_w1` → `aml_sdio.ko`, `vlsicomm.ko`
   - `aml_bt` → `sdio_bt.ko`. Lấy `drivers/bluetooth` của đúng `<kver>`, áp `kernel/hci_aml-w155s1.patch`, build ra `hci_uart.ko`
   - VFD: không cần build, kernel gốc devmfc có sẵn `tm16xx` (script cảnh báo nếu không có)

   Các bản sửa lúc build nằm trong `magicsee/patches/<repo>/*.patch`, áp vào bản copy nên không sửa repo driver.
   Hiện thư mục này trống; lỗi trùng tên `michael_mic()` với kernel 6.18.59+ đã được sửa ngay trong wifi-amlogic-w1 (`1bd650f`).
4. Giải nén `modules-<kver>-meson64.tar.gz`. Ghi đè module cùng tên vào đúng chỗ (`kernel/drivers/net/wireless/amlogic/`, `kernel/drivers/bluetooth/`). Chạy `depmod -b <staging> <kver>-meson64` trên host (depmod không phụ thuộc kiến trúc). Nén lại.
5. Compile `magicsee/dts/meson-sc2-magicsee-n5-max-x4.dts`, thêm vào `dtb-amlogic-<kver>-meson64.tar.gz`.
6. Tạo lại `sha256sums`, ghi `BUILDINFO` (commit của các source), đóng gói `<kver>.tar.gz`.

Mọi module mới đều được kiểm tra: `modinfo -F vermagic` phải đúng bằng `<kver>-meson64`, sai là script dừng.

Publish (làm tay):

```bash
gh release create kernel_s905x4 --repo thanhnhu/amlogic-s9xxx-armbian --title kernel_s905x4 --notes "..."   # lần đầu
gh release upload kernel_s905x4 ~/magicsee-out/<kver>.tar.gz --repo thanhnhu/amlogic-s9xxx-armbian --clobber
```

Release giữ đúng tên tag của ophub: `armbian-update` chỉ nhận các `KERNEL_TAGS` nó biết (`stable`, `flippy`, `beta`, `rk3588`, `rk35xx`, `s905x4`).

Hoặc dùng tại chỗ, không publish: giải nén vào `build-armbian/kernel/s905x4/<kver>/`, `rebuild` sẽ lấy kernel từ đó.

---

## B. Image

### B1. Base image

Lấy từ release `Armbian_trixie_arm64_server_<YYYY.MM>` của ophub (file `*-trunk_*.img.gz`).

```bash
mkdir -p ~/amlogic-armbian/build/output/images
gzip -dc ~/armbian-base/Armbian_27.02.0-trunk_trixie_arm64_6.18.68.img.gz \
  > ~/amlogic-armbian/build/output/images/Armbian_27.02.0-trunk_trixie_arm64_6.18.68.img
```

Base image chỉ có một phân vùng ext4 (bắt đầu từ sector 8192), đã có sẵn `dkms`/`gcc`/`network-manager`/`wpasupplicant`/`iw`, **chưa có** `bluez` và `ir-keytable`.

### B2. Rebuild

```bash
cd ~/amlogic-armbian
# Dòng 602 ghi s905x4/6.18.y. -r chọn repo có release kernel_s905x4 được dùng:
#   -r thanhnhu/amlogic-s9xxx-armbian : bundle của fork (driver WiFi/BT của mình + DTB)
#   không có -r                       : ophub/kernel, kernel S905X4 dùng chung (driver W1 của họ)
sudo ./rebuild -b magicsee-n5-max-x4 -k 6.18.59 -a false -r thanhnhu/amlogic-s9xxx-armbian
```

`rebuild` tải kernel từ `<repo>/releases/download/kernel_s905x4/<kver>.tar.gz`, trừ khi bundle đã được giải nén sẵn trong `build-armbian/kernel/s905x4/<kver>/`,
ngoài ra tải `ophub/u-boot` và `ophub/firmware` (`aml/w1_bt_fw_uart.bin`, `aml_wifi_*`).
Nó cũng ghi `KERNEL_REPO` và `KERNEL_TAGS='s905x4'` vào `/etc/ophub-release`, để `armbian-update` trên box dùng đúng repo.

### B3. Hậu xử lý image (`magicsee/build-image-post.sh`)

```bash
sudo ./magicsee/build-image-post.sh build/output/images/Armbian_*_magicsee-n5-max-x4_*.img.gz
```

Script mount image rồi chroot vào (native trên arm64, qua `qemu-aarch64-static` trên x86_64):

1. `apt-get install --no-install-recommends bluez ir-keytable`
2. `apt-mark hold` các gói `linux-image-*` / `linux-dtb-*` / `linux-u-boot-*` đã cài trong base image
3. `/etc/rc_keymaps/magicsee.toml` (từ `amlogic-remote-1`, `0xf709`) và một dòng `meson-ir` trong `/etc/rc_maps.cfg`; udev rule của `ir-keytable` nạp keymap khi `rc0` xuất hiện
4. Ghim `/boot` trong `/etc/fstab` theo UUID phân vùng boot của image (rebuild để `LABEL=BOOT`, trùng với Debian devmfc trên eMMC)
5. Kiểm tra `magicsee-panel.service` đã được bật (service và symlink `multi-user.target.wants` nằm trong `different-files`)
6. `apt-get clean`, unmount, nén `.img.gz` kèm file `.sha256`

Chưa làm: `wlan-5g-warmup` (từ repo wifi).

### B4. DTB trong repo

`platform-files/amlogic/bootfs/dtb/amlogic/meson-sc2-magicsee-n5-max-x4.dtb` phải được build lại mỗi khi sửa DTS:

```bash
cd ~/amlogic-armbian/build-armbian/armbian-files
dtc -I dts -O dtb \
  -o platform-files/amlogic/bootfs/dtb/amlogic/meson-sc2-magicsee-n5-max-x4.dtb \
  ~/amlogic-armbian/magicsee/dts/meson-sc2-magicsee-n5-max-x4.dts
```

dtc in ra các cảnh báo `clocks_property` / `unit_address`. Đó là chuyện bình thường với DTS decompile từ DTB.

---

## C. Nâng kernel trên box

```bash
armbian-update              # tự lấy KERNEL_REPO / KERNEL_TAGS trong /etc/ophub-release
armbian-update -k 6.18.70   # hoặc chọn version cụ thể
```

Kernel, module (kèm driver của mình) và DTB được thay **cùng lúc**, nên không bao giờ lệch version,
và `armbian-update` ghi version mới vào `release=` trong `/boot/boot.config`.
Đừng dùng `apt` để nâng kernel. Gói kernel Armbian đã được hold sẵn.

Image build trước branch `27.02.0` không làm được việc này: `KERNEL_TAGS='magicsee'` của chúng bị từ chối (đổi về `stable`),
và `armbian-update` trong đó chỉ cập nhật `boot.config` cho model 601. Hãy ghi image mới.

---

## D. Flash và kiểm tra (USB trước, chưa động vào eMMC)

1. Ghi image ra USB (BalenaEtcher / `dd`). Thẻ SD không boot được trên box này.
2. Cắm USB, giữ nút reset trong lỗ AV, cấp nguồn, giữ khoảng 7 giây.
3. Kiểm tra:

```bash
cat /proc/device-tree/model                            # Magicsee N5 Max X4
modinfo -F vermagic vlsicomm hci_uart                  # cùng một kernel với uname -r
findmnt -no SOURCE /boot                               # là USB (/dev/sda1), không bao giờ là mmcblk1p1
ip -br link; iw dev                                    # eth0, wlan0
hciconfig; dmesg | grep -i fw_version                  # hci0 UP, có fw_version
ls /sys/class/rc/rc0; ir-keytable -t                   # bấm remote thấy scancode/key
ls /sys/class/leds                                     # power, tm16xx::colon, tm16xx::play, ...
systemctl status magicsee-panel                        # VFD hiện giờ
cat /sys/class/thermal/thermal_zone*/temp
```

4. Ổn định rồi mới cài lên eMMC, theo [mục D2](#d2-chạy-thử-từ-ram-và-cài-lên-emmc-không-cần-usb), không dùng `armbian-install`. Trước đó backup eMMC hiện tại (Debian devmfc):
   `dd if=/dev/mmcblk1 bs=4M status=progress | gzip -1 > emmc_debian_backup.img.gz`

---

## D2. Chạy thử từ RAM và cài lên eMMC, không cần USB

Bộ [`magicsee/ramtest`](magicsee/ramtest) chạy ROM mới hoàn toàn trong RAM mà không đụng tới hệ đang cài. Thấy ổn thì cài thẳng ROM đó lên eMMC từ hệ trên RAM.

**Đừng dùng `armbian-install` trên box này.** Với S905X4, lệnh đó chia lại phân vùng từ 68 MiB, đè lên vùng biến của u-boot ở 116 MiB, nơi lưu thứ tự khởi động của multiboot devmfc.

Điều kiện:

- Box đang boot từ eMMC qua multiboot của devmfc, và `/etc/fw_env.config` trỏ đúng vùng biến u-boot: `/dev/mmcblk1 0x7400000 0x10000 0x200`.
- eMMC có đúng hai phân vùng: FAT (`/boot`) và ext4 (`/`), còn trống khoảng 1,5 GB.
- Đăng nhập SSH vào box bằng khoá.

Tạo bộ nạp trên máy build arm64, rồi chép thư mục `kit` lên box:

```bash
sudo ./magicsee/ramtest/build-ramtest.sh build/output/images/Armbian_*_magicsee-n5-max-x4_*.img.gz ~/ramtest-out
```

Trên hệ đang cài:

```bash
./kit/ramtest.sh install     # chép bộ nạp vào /boot và /ramtest
./kit/ramtest.sh selftest    # chỉ lần đầu: thử cờ khởi động một lần của u-boot, rồi reboot
./kit/ramtest.sh arm         # lần boot tới chạy ROM trong RAM, lần sau nữa về lại hệ đang cài
reboot
```

Trong hệ trên RAM (cùng IP, khoá SSH và mật khẩu root với hệ đang cài; sau 30 phút tự quay về hệ đó):

```bash
ramtest-keep                             # ở lại, không tự quay về
/.ramtest/ram/ramtest.sh flash           # chỉ xem: sẽ cài gì, vào đâu
/.ramtest/ram/ramtest.sh flash --erase   # XOÁ hệ trên eMMC và cài ROM, khoảng 3 phút
reboot
```

Trên hệ mới, khi mọi thứ đã chạy đúng:

```bash
/ramtest/ramtest.sh confirm              # hệ trên eMMC lại là hệ khởi động mặc định
```

- Trước khi `confirm`, hệ trên RAM là hệ khởi động mặc định. Mất điện lúc đang cài, hoặc hệ mới không lên, thì rút điện cắm lại là có hệ trên RAM để cài lại. Chỉ khoảng 20 giây sau khi format mà mất điện thì mới phải cứu bằng USB.
- Muốn khởi động lại hệ mới khi chưa `confirm`: chạy `fw_setenv onetime_boot_order emmc` trước.
- Bảng phân vùng, bootloader, khoá SSH, mật khẩu root, múi giờ và địa chỉ MAC được giữ nguyên. Ứng dụng và cấu hình của chúng thì không: phải tự sao lưu trước.
- Dùng ổn rồi thì `/ramtest/ramtest.sh remove` xoá bộ nạp, lấy lại khoảng 700 MB.

---

## E. Lên version mới (branch)

```bash
git remote add upstream https://github.com/ophub/amlogic-s9xxx-armbian.git   # một lần
git switch magicsee-n5-max-x4/27.02.0
git switch -c magicsee-n5-max-x4/<ver-mới>
git fetch upstream && git rebase upstream/main
```

Branch cũ giữ nguyên để build lại khi cần. Sau khi rebase, kiểm tra lại: format của `model_database.conf`,
phần cập nhật `release=` của `boot.config` trong `rebuild` và `armbian-update` (upstream vẫn chỉ làm cho model 601), dòng s905x4 trong `README.md`.

---

## F. Kernel 7 (sau này)

- SC2 chưa có trong Linux mainline. `kernel_s905x4` dựa trên patch của devmfc (`devmfc/linux` public tới `meson64-6.14`).
- Cần: tree 7.x cộng patch SC2 (pinctrl, clk, pwrc, dwmac, mmc, `meson-s4-dw-hdmi`, `meson-s4-ir`), tự build kernel thay cho bước A1.
  Các bước A2–A6 giữ nguyên. Đổi cột 9 của dòng 602 thành `s905x4/<7.x>.y`.
- Driver phải port theo API 7.x. Giữ bundle 6.18 làm bản dự phòng.
