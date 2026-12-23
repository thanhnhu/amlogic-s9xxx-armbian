#!/usr/bin/env bash
# Build the RAM trial kit from a finished image. Run on an arm64 Linux host:
#   sudo ./build-ramtest.sh <image.img[.gz]> <out-dir> [modules-dir]
# modules-dir: kernel modules (*.ko) to try in place of the ones in the image.
# Needs: squashfs-tools, u-boot-tools, busybox-static, zstd, and the network for two small packages
set -euo pipefail
[ $# = 2 ] || [ $# = 3 ] || { echo "usage: $0 <image.img[.gz]> <out-dir> [modules-dir]" >&2; exit 1; }
here="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$2"
out="$(cd "$2" && pwd)"
work="$(mktemp -d -p "$out" .work.XXXXXX)"
loops=()
cleanup() {
    for m in apt/dev apt new p1 p2; do
        if mountpoint -q "$work/$m"; then umount "$work/$m"; fi
    done
    for l in "${loops[@]}"; do losetup -d "$l"; done
    rm -rf -- "$work"
}
trap cleanup EXIT
busybox="$(command -v busybox)"
if ldd "$busybox" >/dev/null 2>&1; then echo "busybox is not static, install busybox-static" >&2; exit 1; fi

img="$1"
case "$img" in *.gz) gzip -dc "$img" > "$work/image.img"; img="$work/image.img" ;; esac
mkdir "$work/p1" "$work/p2"
n=0
while read -r start size; do
    n=$((n + 1))
    loops+=("$(losetup -f --show -r -o $((start * 512)) --sizelimit $((size * 512)) "$img")")
    mount -o ro "${loops[-1]}" "$work/p$n"
done < <(sfdisk -d "$img" | awk -F'[=,]' '/start=/ {gsub(/ /,"",$2); gsub(/ /,"",$4); print $2" "$4}')
p1="$work/p1" p2="$work/p2"
release="$(sed -n 's/^release=//p' "$p1/boot.config")"
dtb="$(sed -n "s/^FDTFILE='\(.*\)'/\1/p" "$p2/etc/ophub-release")"
echo "kernel $release, $dtb"
about="$release, built $(date '+%F %H:%M')"

# The ROM as one tree, with the files of its boot partition in /boot (ramtest.sh flash installs from it)
mkdir "$work/up" "$work/wk" "$work/new"
mount -t overlay -o "lowerdir=$p2,upperdir=$work/up,workdir=$work/wk" overlay "$work/new"
p2="$work/new"
rm -rf "${p2:?}/boot"
mkdir "$p2/boot"
cp -r "$p1/." "$p2/boot/"
if [ $# = 3 ]; then
    for ko in "$3"/*.ko; do
        name="$(basename "$ko")"
        [ "$(modinfo -F vermagic "$ko" | cut -d' ' -f1)" = "$release" ] || { echo "$ko is not for $release" >&2; exit 1; }
        mapfile -t old < <(find "$p2/lib/modules/$release/" -name "$name")
        [ "${#old[@]}" = 1 ] || { echo "$name: ${#old[@]} copies in the image, expected 1" >&2; exit 1; }
        install -m 644 -o 0 -g 0 "$ko" "${old[0]}"
        echo "replaced ${old[0]#"$p2"}"
        about="$about + $name"
    done
fi

kit="$out/kit"
rm -rf -- "$kit"
mkdir -p "$kit/boot/ramtest" "$kit/ramtest/debs"
cp "$p1/vmlinuz-$release" "$kit/boot/ramtest/vmlinuz"
cp "$p1/dtb/amlogic/$dtb" "$kit/boot/ramtest/box.dtb"

# initramfs: static busybox plus the two modules that are not built in
rd="$work/rd"
mkdir -p "$rd/bin" "$rd/modules" "$rd/dev"
cp "$busybox" "$rd/bin/busybox"
install -m 755 "$here/init" "$rd/init"
cp -r "$here/extra" "$rd/extra"
chmod 755 "$rd/extra/usr/local/sbin/ramtest-keep" "$rd/extra/etc/update-motd.d/99-ramtest"
mkdir -p "$rd/extra/etc/systemd/system/timers.target.wants"
ln -s ../ramtest-return.timer "$rd/extra/etc/systemd/system/timers.target.wants/ramtest-return.timer"
for m in kernel/drivers/block/loop.ko kernel/fs/overlayfs/overlay.ko; do
    grep -qx "$m:" "$p2/lib/modules/$release/modules.dep" || { echo "$m is missing or needs other modules" >&2; exit 1; }
    cp "$p2/lib/modules/$release/$m" "$rd/modules/"
    basename "$m" >> "$rd/modules/order"
done
mknod "$rd/dev/console" c 5 1
mknod "$rd/dev/null" c 1 3
chown -R 0:0 "$rd"
(cd "$rd" && find . | cpio -o -H newc --quiet | gzip -9) > "$work/initrd.gz"
mkimage -A arm64 -O linux -T ramdisk -C none -n ramtest -d "$work/initrd.gz" "$kit/boot/ramtest/uInitrd" >/dev/null

# Same command line as the ROM, minus the root device. A panic or an oops returns to the installed system,
# and so does a hang: the hardware watchdog stays armed (extra/etc/systemd/system.conf.d)
args="$(for f in kernel-6.x.y s4-default-mainline; do sed -n 's/^bootargs[0-9]*=//p' "$p1/box-config/$f.config"; done |
    tr '\n' ' ' | sed -E 's/root=\S+ rootfstype=\S+ rootwait rw ?//; s/fsck\.\w+=\w+ ?//g; s/ +$//')"
case "$args" in *'$'*) echo "unresolved variable in bootargs: $args" >&2; exit 1 ;; esac
sed "s|@BOOTARGS@|rdinit=/init panic=20 oops=panic $args|" "$here/ramtest.scr.src" > "$work/ramtest.src"
mkimage -A arm -T script -C none -d "$work/ramtest.src" "$kit/boot/ramtest.scr" >/dev/null
[ "$(stat -c %s "$kit/boot/ramtest.scr")" -le 4096 ] || { echo "ramtest.scr is over 4 KB" >&2; exit 1; }

# The ROM has no fw_setenv: take the packages of its own Debian release, without changing the tree
mkdir "$work/aptup" "$work/aptwk" "$work/apt"
mount -t overlay -o "lowerdir=$work/p2,upperdir=$work/aptup,workdir=$work/aptwk" overlay "$work/apt"
mount --bind /dev "$work/apt/dev"
rm -f "$work/apt/etc/resolv.conf"
cp /etc/resolv.conf "$work/apt/etc/resolv.conf"
chroot "$work/apt" sh -ec 'cd /tmp; apt-get update -qq; apt-get download -qq libubootenv0.1 libubootenv-tool'
cp "$work"/apt/tmp/libubootenv*.deb "$kit/ramtest/debs/"

mksquashfs "$p2" "$kit/ramtest/rootfs.squashfs" -comp zstd -Xcompression-level 12 -noappend -no-progress -quiet
(cd "$kit/ramtest" && sha256sum rootfs.squashfs > rootfs.sha256)
install -m 755 "$here/ramtest.sh" "$kit/ramtest.sh"
echo "$about" > "$kit/release"
(cd "$kit" && find . -type f ! -name SHA256SUMS | sort | xargs sha256sum > SHA256SUMS)
du -sh "$kit"
