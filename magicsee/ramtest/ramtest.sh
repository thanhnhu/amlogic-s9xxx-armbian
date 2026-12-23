#!/usr/bin/env bash
# Try a new ROM from RAM, once, on a box that already boots from eMMC through the devmfc multiboot.
# When the ROM is good, install it on the eMMC from there, without a USB stick.
# On the installed system:
#   ./ramtest.sh install    copy the kit to /boot and /ramtest (the installed system is not changed)
#   ./ramtest.sh selftest   check that u-boot clears the one-time flag: run, reboot, then run "arm"
#   ./ramtest.sh arm        the NEXT boot starts the RAM trial, the one after it the installed system
#   ./ramtest.sh disarm | status | remove
# In the RAM trial:
#   /.ramtest/ram/ramtest.sh flash           show what is on the eMMC, change nothing
#   /.ramtest/ram/ramtest.sh flash --erase   ERASE the installed system and install the ROM
# On the new system, once it works:
#   /ramtest/ramtest.sh confirm
# None of the commands reboots.
set -euo pipefail
self="$(readlink -f "$0")"
here="$(dirname "$self")"
dst=/ramtest
flag=onetime_boot_order
# Look for ramtest.scr on the eMMC; if it returns, boot the installed system as usual
boot_cmd='setenv boot_script_order ramtest.scr; run cmd_boot_emmc; setenv boot_script_order "bootscript cfgload s905_autoscript boot.scr"; run cmd_boot_emmc'

die() { echo "ERROR: $*" >&2; exit 1; }
step() { echo "[$(date +%T)] $*"; }
usage() { sed -n '2,15s/^# \{0,1\}//p' "$self"; exit 1; }
env_get() { fw_printenv -n "$1" 2>/dev/null || true; }
env_set() {
    fw_setenv "$@"
    [ "$(env_get "$1")" = "${2:-}" ] || die "u-boot variable $1 was not stored correctly"
}
check_env() {
    fw_printenv >/dev/null 2>&1 || die "cannot read the u-boot environment, see /etc/fw_env.config"
    case "$(env_get cmd_boot_get_order)" in
        *'boot_order=${onetime_boot_order}; setenv onetime_boot_order; saveenv;'*) ;;
        *) die "u-boot has no devmfc multiboot with $flag" ;;
    esac
    [ -n "$(env_get cmd_boot_emmc)" ] || die "u-boot has no cmd_boot_emmc"
}

install_kit() {
    check_env
    [ "$(tr -d '\0' < /proc/device-tree/compatible | grep -c sc2)" -ge 1 ] || die "not an S905X4 (SC2) box"
    (cd "$here" && sha256sum -c --quiet SHA256SUMS) || die "damaged kit"
    mountpoint -q /boot || die "/boot is not mounted"
    [ "$(df --output=avail -m /boot | tail -1)" -gt 60 ] || die "less than 60 MB free on /boot"
    [ "$(df --output=avail -m / | tail -1)" -gt 1500 ] || die "less than 1.5 GB free on /"
    mkdir -p "$dst"
    chmod 700 "$dst"
    [ -f "$dst/uboot-env.bin" ] || {
        read -r dev off size _ < <(grep -v '^#' /etc/fw_env.config)
        dd if="$dev" of="$dst/uboot-env.bin" bs=1 skip=$((off)) count=$((size)) status=none
    }
    rm -rf "$dst/debs"
    cp -r "$here"/ramtest/* "$dst/"
    cp "$here/release" "$here/ramtest.sh" "$dst/"
    mkdir -p /boot/ramtest
    cp "$here"/boot/ramtest/* /boot/ramtest/
    cp "$here/boot/ramtest.scr" /boot/ramtest.scr

    # Settings of this box, for the trial and for "flash": SSH keys, root password, time zone, the place of
    # the u-boot environment and the MAC address (same IP from the router)
    ov="$(mktemp -d)"
    trap 'rm -rf -- "$ov"' EXIT
    mkdir -p "$ov/root/.ssh" "$ov/etc/ssh" "$ov/etc/NetworkManager/system-connections"
    chmod 700 "$ov/root" "$ov/root/.ssh"
    cp -p /root/.ssh/authorized_keys "$ov/root/.ssh/" || die "no SSH key in /root/.ssh/authorized_keys"
    cp -p /etc/ssh/ssh_host_* "$ov/etc/ssh/"
    cp /etc/fw_env.config "$ov/etc/"
    ln -s "$(realpath /etc/localtime)" "$ov/etc/localtime"
    printf '%s\n' '[connection]' id=ramtest-eth0 uuid=6f0d7b52-5a0c-4f0e-9a43-0d6a5f1c2e10 type=ethernet \
        interface-name=eth0 autoconnect-priority=10 '' '[ethernet]' \
        "cloned-mac-address=$(cat /sys/class/net/eth0/address)" '' '[ipv4]' method=auto '' '[ipv6]' method=auto \
        > "$ov/etc/NetworkManager/system-connections/ramtest-eth0.nmconnection"
    chmod 600 "$ov"/etc/NetworkManager/system-connections/*
    (umask 077; grep '^root:' /etc/shadow > "$dst/root.shadow")
    tar -C "$ov" --owner=0 --group=0 --numeric-owner -cf "$dst/overlay.tar" \
        root/.ssh etc/ssh etc/fw_env.config etc/localtime etc/NetworkManager
    chmod 600 "$dst/overlay.tar"
    sync
    (cd /boot && cmp ramtest.scr "$here/boot/ramtest.scr" && cd ramtest &&
        for f in *; do cmp "$f" "$here/boot/ramtest/$f"; done) || die "copy on /boot differs"
    (cd "$dst" && sha256sum -c --quiet rootfs.sha256) || die "copy of the root filesystem differs"
    if [ -f "$dst/selftest" ]; then echo "Installed. Next: $0 arm"; else echo "Installed. Next: $0 selftest"; fi
}

# ---------------------------------------------------------------- flash: runs in the RAM trial

ram=/.ramtest/ram   # the kit, copied from the eMMC at boot
ro=/.ramtest/ro     # the ROM: root filesystem with the files of its boot partition in /boot
new=/run/ramtest-new
flash_log=/run/ramtest-flash.log

flash_check() {
    [ "$(findmnt -no FSTYPE /)" = overlay ] && mountpoint -q "$ro" || die "this is not the RAM trial"
    [ -f "$ro/boot/bootscript" ] || die "this kit cannot flash: the boot files are missing, build it again"
    [ -s "$ram/root.shadow" ] || die "this kit has no root password for the new system, run install again"
    command -v fw_setenv >/dev/null || dpkg -i "$ram"/debs/*.deb >/dev/null || die "cannot install fw_setenv"
    check_env

    read -r disk env_off env_size _ < <(grep -v '^#' /etc/fw_env.config)
    env_off=$((env_off)) env_size=$((env_size))
    name="${disk##*/}" p1="${disk}p1" p2="${disk}p2"
    [ "$(cat "/sys/block/$name/device/type" 2>/dev/null)" = MMC ] || die "$disk is not an eMMC"
    [ "$(find "/sys/block/$name/" -maxdepth 1 -name "${name}p*" | wc -l)" = 2 ] || die "$disk does not have 2 partitions"
    [ "$(blkid -p -o value -s TYPE "$p1")/$(blkid -p -o value -s TYPE "$p2")" = vfat/ext4 ] || die "expected vfat and ext4 on $disk"
    p1_start=$(($(cat "/sys/block/$name/${name}p1/start") * 512))
    [ $((env_off + env_size)) -le $p1_start ] || die "the u-boot environment is not in front of $p1"
    [ "$(cat "/sys/block/$name/${name}p2/start")" -gt $((p1_start / 512)) ] || die "$p2 is in front of $p1"
    [ "$(blockdev --getsize64 "$p1")" -ge $((250 << 20)) ] || die "$p1 is too small"
    [ "$(blockdev --getsize64 "$p2")" -ge $((8 << 30)) ] || die "$p2 is too small"
    if grep -q "^$disk" /proc/mounts /proc/swaps; then die "$disk is in use"; fi

    mkdir -p "$new"
    mount -o ro,noload "$p2" "$new"
    local system; system="$(sed -n 's/^PRETTY_NAME="\(.*\)"/\1/p' "$new/etc/os-release" 2>/dev/null || true)"
    umount "$new"
    mount -o ro "$p1" "$new"
    local kit=yes; [ -s "$new/ramtest.scr" ] && [ -s "$new/ramtest/uInitrd" ] && [ -s "$new/ramtest/vmlinuz" ] || kit=no
    umount "$new"
    [ $kit = yes ] || die "the RAM trial is not on $p1"

    echo "eMMC:       $disk, $(cat "/sys/block/$name/device/name"), $(lsblk -dno SIZE "$disk" | tr -d ' ')"
    echo "On it now:  ${system:-no complete system}"
    echo "This ROM:   $(sed -n 's/^PRETTY_NAME="\(.*\)"/\1/p' "$ro/etc/os-release"), $(cat "$ram/release")"
    echo "Boot order: $(env_get default_boot_order)"
}

# Checksum of everything in front of the partitions (bootloader, partition tables), except the environment
outside() {
    echo 3 > /proc/sys/vm/drop_caches
    {
        dd if="$disk" bs=1M iflag=count_bytes count=$env_off status=none
        dd if="$disk" bs=1M iflag=skip_bytes,count_bytes skip=$((env_off + env_size)) \
            count=$((p1_start - env_off - env_size)) status=none
    } | sha256sum
}

remount() { umount "$new" && echo 3 > /proc/sys/vm/drop_caches && mount "$@" "$new"; }

flash_run() {
    local before uuid old order
    trap 'rc=$?; if [ $rc != 0 ]; then
        for m in "$new/dev" "$new/boot" "$new"; do if mountpoint -q "$m"; then umount "$m"; fi; done
        echo "FAILED. The RAM trial is still running; read the messages above and run it again."
        echo "After the first write it is also the default boot, so a power cycle brings it back."; fi' EXIT
    systemctl stop ramtest-return.timer 2>/dev/null || true
    step "Checking the ROM in RAM"
    (cd "$ram" && sha256sum -c --quiet rootfs.sha256) || die "the ROM in RAM is damaged"
    before="$(outside)"

    step "Making the RAM trial the default boot"
    echo 0 > "/sys/block/$name/force_ro"
    env_set cmd_boot_ramtest "$boot_cmd"
    order="$(env_get default_boot_order)"
    case " $order " in
        *' ramtest '*) ;;
        *' emmc '*) env_set default_boot_order "${order/emmc/ramtest emmc}" ;;
        *) die "unexpected default_boot_order: $order" ;;
    esac

    step "Formatting $p2"
    uuid="$(cat /proc/sys/kernel/random/uuid)"
    mkfs.ext4 -F -q -b 4096 -m 0 -L ROOTFS_EMMC -U "$uuid" "$p2"
    mount "$p2" "$new"
    # The RAM trial first: once it is back, a power cut does no harm. The remount empties the journal.
    cp -a "$ram" "$new$dst"
    chmod 700 "$new$dst"
    remount "$p2"
    (cd "$new$dst" && sha256sum -c --quiet rootfs.sha256) || die "$p2 does not read back what was written"

    step "Copying the root filesystem"
    find "$ro" -mindepth 1 -maxdepth 1 ! -name boot ! -name lost+found -exec cp -a -t "$new" {} +
    mkdir "$new/boot"
    remount "$p2"
    step "Comparing it with the ROM"
    old="$(rsync -aHAXnc --numeric-ids --delete --omit-dir-times --out-format='%i %n' \
        --exclude=/boot/ --exclude=/lost+found/ --exclude="$dst/" "$ro/" "$new/")"
    [ -z "$old" ] || { echo "$old" | head -20; die "the copy differs from the ROM"; }

    step "Settings of this box"
    tar -xf "$ram/overlay.tar" -C "$new"
    old="$(grep -v '^root:' "$new/etc/shadow")"
    { cat "$ram/root.shadow"; echo "$old"; } > "$new/etc/shadow"
    old="$(sed -n 's|^UUID=\([^ ]*\) *\(/boot\) .*|\1|p' "$new/etc/fstab")"
    sed -i "s|^UUID=$old |UUID=$(blkid -p -o value -s UUID "$p1") |" "$new/etc/fstab"
    old="$(sed -n 's|^UUID=\([^ ]*\) */ .*|\1|p' "$new/etc/fstab")"
    sed -i "s|^UUID=$old |UUID=$uuid |" "$new/etc/fstab"
    [ "$(grep -cE "^UUID=($uuid +/ |$(blkid -p -o value -s UUID "$p1") +/boot )" "$new/etc/fstab")" = 2 ] || die "cannot adapt fstab"
    sed -i "s|^DISK_TYPE=.*|DISK_TYPE='emmc'|" "$new/etc/ophub-release"
    # The partitions already have their final size, and the SSH host keys and the root password are set.
    # So the first-login setup of Armbian does not run; do here what it does next to its questions:
    # no more automatic root login on the consoles, and wait for the network at boot
    echo no > "$new/root/.no_rootfs_resize"
    rm -f "$new/root/.not_logged_in_yet" "$new"/etc/systemd/system/{,serial-}getty@*.service.d/override.conf
    systemctl --root="$new" -q enable NetworkManager-wait-online
    # The first boot reads this setting from both files; the second one wins
    sed -i 's|OPENSSHD_REGENERATE_HOST_KEYS=true|OPENSSHD_REGENERATE_HOST_KEYS=false|' \
        "$new/etc/default/armbian-firstrun" "$new/usr/sbin/armbian-fix"
    ! grep -rqs 'OPENSSHD_REGENERATE_HOST_KEYS=true' "$new/etc/default" "$new/usr/sbin" "$new/usr/lib/armbian" ||
        die "the first boot would replace the SSH host keys"
    mount --bind /dev "$new/dev"
    dpkg --root="$new" -i "$new$dst"/debs/*.deb >/dev/null
    umount "$new/dev"

    step "Copying the boot files to $p1"
    fsck.vfat -a "$p1" >/dev/null || [ $? = 1 ] || die "$p1 is damaged"
    fatlabel "$p1" BOOT_EMMC >/dev/null
    mount "$p1" "$new/boot"
    find "$new/boot" -mindepth 1 -maxdepth 1 ! -name ramtest ! -name ramtest.scr -exec rm -rf {} +
    cp -r "$ro/boot/." "$new/boot/"
    umount "$new/boot"
    remount "$p2"
    mount "$p1" "$new/boot"
    diff -r -x ramtest -x ramtest.scr "$ro/boot" "$new/boot" || die "the boot files differ from the ROM"
    if [ -f "$new/boot/uEnv.txt" ]; then sed -i "s|root=UUID=[^ ]*|root=UUID=$uuid|" "$new/boot/uEnv.txt"; fi
    umount "$new/boot"
    umount "$new"

    step "Final checks"
    e2fsck -fn "$p2" >/dev/null 2>&1 || die "$p2 has errors"
    fsck.vfat -n "$p1" >/dev/null || die "$p1 has errors"
    [ "$(outside)" = "$before" ] || die "something in front of the partitions has changed"
    env_set $flag emmc
    sync
    echo 1 > "/sys/block/$name/force_ro"
    step "DONE. The next boot starts the new system."
    echo "If it does not come up, switch the power off and on: this RAM trial starts again."
    echo "When it works, run there: $dst/ramtest.sh confirm"
}

flash() {
    case "${1:-}" in
        '') flash_check; echo "Nothing was changed. To install: $self flash --erase" ;;
        --erase)
            if [ -n "${RAMTEST_WORKER:-}" ]; then flash_check; flash_run; return; fi
            # As a service, so that a broken SSH connection does not stop it half-way
            ! systemctl is-active -q ramtest-flash || die "already running, see $flash_log"
            : > "$flash_log"
            systemd-run -q --collect --unit=ramtest-flash --setenv=RAMTEST_WORKER=1 --setenv=PATH="$PATH" \
                -p StandardOutput="append:$flash_log" -p StandardError="append:$flash_log" "$self" flash --erase
            tail -n +1 -f "$flash_log" & local t=$!
            while systemctl is-active -q ramtest-flash; do sleep 1; done
            sleep 1; kill $t
            grep -q 'DONE\. ' "$flash_log"
            ;;
        *) usage ;;
    esac
}

# --------------------------------------------------------------------------------------------

[ "$(id -u)" = 0 ] || die "run as root"
if [ -d /.ramtest ]; then
    case "${1:-}" in flash) ;; *) die "this is the RAM trial itself; only \"flash\" works here" ;; esac
fi

case "${1:-}" in
install) install_kit ;;
flash) flash "${@:2}" ;;
selftest)
    check_env
    [ -d "$dst" ] || die "run install first"
    env_set $flag emmc
    cat /proc/sys/kernel/random/boot_id > "$dst/selftest"
    echo "Reboot now. The installed system starts as usual; then run: $0 arm"
    ;;
arm)
    check_env
    [ -f "$dst/selftest" ] || die "run selftest and reboot first"
    [ "$(cat "$dst/selftest")" != "$(cat /proc/sys/kernel/random/boot_id)" ] || die "reboot first"
    if [ -n "$(env_get $flag)" ]; then
        env_set $flag
        die "u-boot did not clear the one-time flag. The trial could loop, so it is not armed."
    fi
    (cd "$dst" && sha256sum -c --quiet rootfs.sha256) || die "damaged $dst/rootfs.squashfs"
    [ -s /boot/ramtest.scr ] && [ -s /boot/ramtest/uInitrd ] || die "run install first"
    env_set cmd_boot_ramtest "$boot_cmd"
    env_set $flag ramtest
    sync
    echo "Armed: the next reboot starts the RAM trial."
    ;;
disarm)
    check_env
    env_set $flag
    echo "Disarmed."
    ;;
confirm)
    check_env
    order="$(env_get default_boot_order)"
    case " $order " in *' ramtest '*) ;; *) die "nothing to confirm, the boot order is: $order" ;; esac
    env_set default_boot_order "${order/ramtest /}"
    env_set $flag
    echo "Confirmed. Default boot order: $(env_get default_boot_order)"
    ;;
remove)
    check_env
    env_set $flag
    order="$(env_get default_boot_order)"
    env_set default_boot_order "${order/ramtest /}"
    env_set cmd_boot_ramtest
    rm -rf /ramtest /boot/ramtest /boot/ramtest.scr
    sync
    echo "Removed."
    ;;
status)
    echo "kit:    $(cat "$dst/release" 2>/dev/null || echo 'not installed')"
    echo "$flag: '$(env_get $flag)'"
    echo "default_boot_order: '$(env_get default_boot_order)'"
    echo "cmd_boot_ramtest: '$(env_get cmd_boot_ramtest)'"
    ;;
*) usage ;;
esac
