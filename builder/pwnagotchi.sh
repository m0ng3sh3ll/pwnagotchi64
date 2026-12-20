#!/bin/bash
set -e

# ==============================================================================
# PHASE 1: INITIAL ENVIRONMENT SETUP
# ==============================================================================
VERSION=$1
HOSTNAME=pwnagotchi
NEW_USER="pwn"
OUTPUT_IMG="dist/pwnagotchi64-${VERSION}.img"
TARBALL="dist/pwnagotchi64-${VERSION}.tar.gz"
BASE_KALI_IMG="dist/base_kali.img"
# Cached checkpoint: stock Kali with the base system purge, apt-requirements
# packages, and one-time system/service config already applied -- none of
# which depends on the pwnagotchi version being built. This is what makes
# a from-scratch build take ~1hr (mostly apt purge/autoremove plus
# installing python3-torch/numpy/pandas etc.). Reusing this cache skips
# that whole phase on every build after the first.
#
# Regenerate it (e.g. after changing apt-requirements.txt or anything in
# PHASE 4A below) with: FORCE_BASE=1 make image
BASE_PWN_IMG="dist/base_pwnagotchi.img"

if [ -z "$VERSION" ]; then
    echo " [!] ERROR: Usage: $0 <version>"
    exit 1
fi

echo " [*] Step 1: Installing Host Toolchain..."
apt-get update && apt-get install -y file wget xz-utils parted kpartx qemu-user-static curl unzip e2fsprogs fdisk

mkdir -p dist

BUILD_BASE=0
if [ -n "$FORCE_BASE" ] || [ ! -f "$BASE_PWN_IMG" ]; then
    BUILD_BASE=1
fi

# ==============================================================================
# PHASE 2: BASE IMAGE PROVISIONING (fresh Kali, or the cached stripped base)
# ==============================================================================
if [ "$BUILD_BASE" = "1" ]; then
    echo " [*] No cached stripped base found (or FORCE_BASE set) -- building one now."
    echo " [*] This is the slow part (~1hr) and only needs to happen once; future"
    echo " [*] builds will reuse dist/base_pwnagotchi.img and skip straight to"
    echo " [*] installing pwnagotchi itself."

    if [ ! -f "$BASE_KALI_IMG" ]; then
        echo " [*] Step 2: Fetching Kali Linux ARM64..."
        wget -q --show-progress "https://kali.download/arm-images/kali-2026.1/kali-linux-2026.1-raspberry-pi-arm64.img.xz" -O base_kali.img.xz
        unxz -c base_kali.img.xz > "$BASE_KALI_IMG"
        rm base_kali.img.xz
    fi

    cp "$BASE_KALI_IMG" "$OUTPUT_IMG"
else
    echo " [*] Step 2: Reusing cached stripped base ($BASE_PWN_IMG) -- skipping package purge/install entirely."
    cp "$BASE_PWN_IMG" "$OUTPUT_IMG"
fi

# increase image size by 1GB -- only needed once, when actually building
# the base from stock Kali. A cached base_pwnagotchi.img is already
# expanded from when IT was first created; doing this again on top of an
# already-resized-to-100%-of-partition image corrupts the filesystem
# (confirmed live: e2fsck then refuses to auto-repair non-interactively
# and resize2fs fails outright).
if [ "$BUILD_BASE" = "1" ]; then
    dd if=/dev/zero bs=1M count=1024 >> "$OUTPUT_IMG"
    parted "$OUTPUT_IMG" resizepart 2 100%
fi

loop_dev=$(losetup -fP --show "$OUTPUT_IMG")
sleep 2
# Containers without udev do not create /dev/loopXpY partition nodes automatically.
for part in /sys/class/block/$(basename "$loop_dev")p*; do
    [ -e "$part" ] || continue
    part_name=$(basename "$part")
    part_dev=$(cat "$part/dev")
    [ -e "/dev/$part_name" ] || mknod "/dev/$part_name" b "${part_dev%:*}" "${part_dev#*:}"
done
# -y auto-confirms any repair prompts -- confirmed live that a bare -f can
# hit "need terminal for interactive repairs" and bail without actually
# fixing anything (seen against the cached base snapshot specifically,
# likely a minor journal/dirty-bit state left over from unmounting it
# after the chroot phase), which then made the following resize2fs fail
# outright too
e2fsck -fy "${loop_dev}p2" || true
resize2fs "${loop_dev}p2"

mkdir -p /mnt/boot/firmware
mount "${loop_dev}p2" /mnt
mount "${loop_dev}p1" /mnt/boot/firmware

for dir in /dev /dev/pts /proc /sys /run; do
    mount --bind $dir /mnt$dir
done

echo " [*] Step 3: Injecting QEMU and Config..."
cp /usr/bin/qemu-aarch64-static /mnt/usr/bin/

touch /mnt/boot/firmware/ssh

# DNS Fix for Chroot
mv /mnt/etc/resolv.conf /mnt/etc/resolv.conf.bak
echo "nameserver 8.8.8.8" > /mnt/etc/resolv.conf

# ==============================================================================
# PHASE 4A: BASE SYSTEM SETUP (only runs when (re)building the cached base --
# purely system/package level, nothing pwnagotchi-version-specific here)
# ==============================================================================
if [ "$BUILD_BASE" = "1" ]; then
    echo " [*] Step 3.5a: Injecting base-stage assets..."
    cp apt-requirements.txt /mnt/tmp/
    cp -r builder/assets/networkmanager /mnt/tmp/networkmanager
    cp -r builder/assets/bluetooth /mnt/tmp/bluetooth
    cp builder/patches/brcmfmac-nexmon-checkdied-deadlock.patch /mnt/tmp/
    cp builder/patches/brcmfmac-nexmon-sdio-autoreset.patch /mnt/tmp/
    cp builder/patches/mmc-sdio_irq_work-teardown-race.patch /mnt/tmp/
    cp builder/assets/boot/overlays/wifi-pwrseq.dts /mnt/tmp/

    chroot /mnt /bin/bash <<'EOF'
set -e
export DEBIAN_FRONTEND=noninteractive

echo "  -> [Chroot] Enabling QEMU high-speed I/O..."
echo "force-unsafe-io" > /etc/dpkg/dpkg.cfg.d/force-unsafe-io

echo "  -> [Chroot] Forcing apt to IPv4 (avoids hangs on IPv6-without-a-route networks)..."
echo 'Acquire::ForceIPv4 "true";' > /etc/apt/apt.conf.d/99force-ipv4

# qemu-user occasionally segfaults while executing the dh_python3 maintainer
# scripts of the desktop packages being purged. The scripts only clean pycache
# for packages that are about to be deleted anyway, so stub them for the purge
# and restore the originals for packages that remain installed.
echo "  -> [Chroot] Neutralizing Python maintainer scripts during purge (qemu-user workaround)..."
mkdir -p /tmp/dpkg-script-backup
for f in /var/lib/dpkg/info/*.prerm /var/lib/dpkg/info/*.postrm; do
    [ -f "$f" ] || continue
    if grep -qE 'py3clean|python3 -c' "$f"; then
        cp -a "$f" /tmp/dpkg-script-backup/
        printf '#!/bin/sh\nexit 0\n' > "$f"
        chmod 755 "$f"
    fi
done

echo "  -> [Chroot] PHASE 4.1: Aggressive Base System Purge..."
apt-get purge -y --allow-remove-essential \
    kali-desktop-core kali-desktop-xfce kali-linux-default x11-common kali-linux-headless \
    metasploit-framework firefox-esr openjdk-21-jre-headless postgresql-* mariadb-* \
    llvm-21* llvm-18* gcc-mingw-w64-* mingw-w64-* \
    firmware-nvidia-graphics firmware-amd-graphics firmware-marvell-prestera firmware-iwlwifi firmware-mediatek

echo "  -> [Chroot] PHASE 4.2: Sweeping up orphaned dependencies..."
apt-get autoremove --purge -y
apt-get clean

echo "  -> [Chroot] Restoring maintainer scripts for packages still installed..."
for f in /tmp/dpkg-script-backup/*; do
    [ -f "$f" ] || continue
    base="$(basename "$f")"
    pkg="${base%.*}"
    if dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q 'install ok installed'; then
        cp -a "$f" "/var/lib/dpkg/info/$base"
    fi
done
rm -rf /tmp/dpkg-script-backup

echo "  -> [Chroot] PHASE 4.3: Updating lean repository list..."
apt-get update -y

# Bytecode-compilation helpers spawn Python from package postinst hooks; under
# qemu-user those hooks occasionally segfault and abort the whole apt
# transaction. They are optional (Python compiles .pyc on demand), so stub
# them for the duration of the base package installation and restore after.
echo "  -> [Chroot] Stubbing Python bytecode hooks for qemu-user stability..."
dpkg-divert --local --rename --add /usr/bin/py3compile >/dev/null
printf '#!/bin/sh\nexit 0\n' > /usr/bin/py3compile
chmod 755 /usr/bin/py3compile
dpkg-divert --local --rename --add /usr/bin/py3clean >/dev/null
printf '#!/bin/sh\nexit 0\n' > /usr/bin/py3clean
chmod 755 /usr/bin/py3clean
if [ -d /usr/share/python3/runtime.d ]; then
    tar -C / -cf /tmp/runtime.d.tar usr/share/python3/runtime.d
    for f in /usr/share/python3/runtime.d/*.rtupdate; do
        [ -f "$f" ] || continue
        printf '#!/bin/sh\nexit 0\n' > "$f"
        chmod 755 "$f"
    done
fi

echo "  -> [Chroot] Updating brcmfmac-nexmon-dkms for kernel 6.12.119 compatibility..."
apt-get install -y --only-upgrade brcmfmac-nexmon-dkms || apt-get install -y brcmfmac-nexmon-dkms

echo "  -> [Chroot] Updating Raspberry Pi kernel packages (image base is older than kali-rolling)..."
apt-get install -y --only-upgrade linux-image-rpi-v8 linux-headers-rpi-v8 || apt-get install -y linux-image-rpi-v8 linux-headers-rpi-v8

echo "  -> [Chroot] PHASE 4.4: Installing core packages from apt-requirements.txt..."
grep -vE '^\s*#|^\s*$' /tmp/apt-requirements.txt | xargs apt-get install -y

echo "  -> [Chroot] PHASE 4.4b: Installing realtek-rtl88xxau-dkms (image-build only, see pwnagotchi.sh.md)..."
apt-get install -y realtek-rtl88xxau-dkms

echo "  -> [Chroot] PHASE 4.4c: Patching brcmfmac-nexmon (SDIO checkdied deadlock fix + in-place WL_ON crash recovery, see pwnagotchi.sh.md)..."
apt-get install -y patch
for src_dir in /usr/src/brcmfmac-nexmon-*; do
    [ -d "$src_dir" ] || continue
    changed=0
    if ! grep -q "block forever if another context" "$src_dir/sdio.c" 2>/dev/null; then
        patch -p1 -d "$src_dir" < /tmp/brcmfmac-nexmon-checkdied-deadlock.patch
        changed=1
    fi
    if ! grep -q "in-place chip power-cycle" "$src_dir/sdio.c" 2>/dev/null; then
        patch -p1 -d "$src_dir" < /tmp/brcmfmac-nexmon-sdio-autoreset.patch
        changed=1
    fi
    if [ "$changed" -eq 0 ]; then
        echo "     (already patched, skipping)"
        continue
    fi
    pkg_version="$(basename "$src_dir" | sed 's/^brcmfmac-nexmon-//')"
    for modules_dir in /lib/modules/*; do
        kernelver="$(basename "$modules_dir")"
        [ -d "$modules_dir/build" ] || continue
        dkms build "brcmfmac-nexmon/$pkg_version" -k "$kernelver" --force
        dkms install "brcmfmac-nexmon/$pkg_version" -k "$kernelver" --force
    done
done

echo "  -> [Chroot] PHASE 4.4c2: Compiling the wifi-pwrseq overlay (WL_ON in-place crash recovery, see boot/config.txt)..."
apt-get install -y device-tree-compiler
if [ -d /boot/firmware/overlays ]; then
    dtc -@ -I dts -O dtb -o /boot/firmware/overlays/wifi-pwrseq.dtbo /tmp/wifi-pwrseq.dts
    echo "     installed /boot/firmware/overlays/wifi-pwrseq.dtbo"
else
    echo "     WARNING: /boot/firmware/overlays missing -- wifi-pwrseq overlay not installed"
fi

echo "  -> [Chroot] PHASE 4.4d: Fetching and patching kernel source (compiled outside the chroot, see pwnagotchi.sh.md)..."
if [ -f /boot/firmware/kernel8-sdiofix.img ]; then
    echo "     (already built, skipping)"
else
    echo "deb-src http://http.kali.org/kali kali-rolling main contrib non-free non-free-firmware" >> /etc/apt/sources.list
    apt-get update -y
    apt-get install -y --no-install-recommends dpkg-dev quilt patch patchutils xz-utils

    kpkg_name=""
    kernel_release=""
    for p in $(dpkg-query -W -f='${Package}\n' 'linux-image-*-rpi-v8' | sort -V); do
        rel="${p#linux-image-}"
        if [ -f "/boot/config-$rel" ]; then
            kpkg_name="$p"
            kernel_release="$rel"
        fi
    done
    if [ -z "$kpkg_name" ]; then
        echo " [!] no installed linux-image-*-rpi-v8 with a matching /boot/config-* -- cannot reproduce the stock kernel config"
        exit 1
    fi
    kpkg_version="$(dpkg-query -W -f='${Version}\n' "$kpkg_name")"

    mkdir -p /root/kbuild
    cd /root/kbuild
    apt-get source "linux-rpi=$kpkg_version"
    src_dir="$(find . -maxdepth 1 -type d -iname 'linux-rpi-*')"
    cd "$src_dir"
    patch -p1 < /tmp/mmc-sdio_irq_work-teardown-race.patch
    cp "/boot/config-$kernel_release" .config
    printf '%s' "$kernel_release" > /root/kbuild/.kernelrelease
    echo "     source ready at /root/kbuild/$src_dir for $kernel_release"
fi

echo "  -> [Chroot] Downloading and installing 64-bit Pwngrid engine..."
wget -q "https://github.com/jayofelony/pwngrid/releases/download/v1.11.1/pwngrid-1.11.1-aarch64.zip" -O /tmp/pwngrid_engine.zip
unzip -q /tmp/pwngrid_engine.zip -d /tmp/engine_extract
mv /tmp/engine_extract/pwngrid /usr/bin/pwngrid
chmod +x /usr/bin/pwngrid
rm -rf /tmp/pwngrid_engine.zip /tmp/engine_extract

echo "  -> [Chroot] Enabling I2C hardware modules..."
echo -e "i2c-dev\nbnep" >> /etc/modules

echo "  -> [Chroot] Forcing Kernel Wi-Fi Regulatory Domain to BO (Max TX Power)..."
echo "options cfg80211 ieee80211_regdom=BO" > /etc/modprobe.d/cfg80211_regdomain.conf

echo "  -> [Chroot] Enabling hardware watchdog (recovers from full kernel lockups)..."
sed -i \
  -e 's/^#RuntimeWatchdogSec=off/RuntimeWatchdogSec=60s/' \
  -e 's/^#RebootWatchdogSec=10min/RebootWatchdogSec=60s/' \
  /etc/systemd/system.conf

echo "  -> [Chroot] Injecting NetworkManager scripts..."
cp /tmp/networkmanager/98-bt-gateway /etc/NetworkManager/dispatcher.d/98-bt-gateway
cp /tmp/networkmanager/99-rtc-sync /etc/NetworkManager/dispatcher.d/99-rtc-sync
chmod +x /etc/NetworkManager/dispatcher.d/98-bt-gateway
chmod +x /etc/NetworkManager/dispatcher.d/99-rtc-sync

echo "  -> [Chroot] Locking NetworkManager to ignore WiFi interfaces..."
mkdir -p /etc/NetworkManager/conf.d/
cat << 'NM_EOF' > /etc/NetworkManager/conf.d/99-unmanaged.conf
[keyfile]
unmanaged-devices=type:wifi;interface-name:wlan*;interface-name:mon*;interface-name:usb*
NM_EOF

echo "  -> [Chroot] Installing Bluetooth Tethering Wizard..."
cp /tmp/bluetooth/bt-wizard /usr/local/bin/bt-wizard
chmod +x /usr/local/bin/bt-wizard

echo "  -> [Chroot] Patching SAP plugin crash in bluetoothd..."
sed -i 's|^ExecStart=.*bluetoothd.*|ExecStart=/usr/libexec/bluetooth/bluetoothd --noplugin=sap|' /lib/systemd/system/bluetooth.service

echo "  -> [Chroot] Disabling hciuart.service (superseded by dtparam=krnbt=on)..."
systemctl disable hciuart.service 2>/dev/null || true

echo "  -> [Chroot] Restoring Python bytecode hooks..."
dpkg-divert --remove --rename /usr/bin/py3compile >/dev/null 2>&1 || true
dpkg-divert --remove --rename /usr/bin/py3clean >/dev/null 2>&1 || true
if [ -f /tmp/runtime.d.tar ]; then
    tar -C / -xf /tmp/runtime.d.tar
    rm -f /tmp/runtime.d.tar
fi

# The purge ran with py3clean stubbed, so purged Python packages can leave
# directories containing only stale __pycache__ entries. Such a directory
# becomes a namespace package and can shadow real imports (e.g. simplejson).
echo "  -> [Chroot] Removing orphaned __pycache__-only directories..."
for d in /usr/lib/python3/dist-packages/* /usr/local/lib/python3*/dist-packages/*; do
    [ -d "$d" ] || continue
    if find "$d" -name '__pycache__' -print -quit 2>/dev/null | grep -q .; then
        if [ -z "$(find "$d" -type f \( -name '*.py' -o -name '*.so' \) -print -quit 2>/dev/null)" ]; then
            rm -rf "$d"
        fi
    fi
done

echo "  -> [Chroot] Base-stage cleanup..."
rm -f /etc/dpkg/dpkg.cfg.d/force-unsafe-io
rm -rf /tmp/* /var/lib/apt/lists/*
# base Kali image leftover -- duplicates our own eth0-cfg (which is kept for
# Pi 3B+ support) and unlike it declares "auto eth0", which fails and takes
# the whole networking.service down with it on any board without a physical
# ethernet port (e.g. Pi Zero 2 W)
rm -f /etc/network/interfaces.d/eth0
EOF

    echo " [*] Step 3.5a-2: Cross-compiling the patched kernel (native amd64 -> arm64, outside the emulated chroot)..."
    if [ -f /mnt/boot/firmware/kernel8-sdiofix.img ]; then
        echo "     (already built, skipping)"
    else
        kernel_release="$(cat /mnt/root/kbuild/.kernelrelease)"
        src_dir="$(find /mnt/root/kbuild -maxdepth 1 -type d -iname 'linux-rpi-*' | head -1)"
        if [ -z "$src_dir" ] || [ -z "$kernel_release" ]; then
            echo " [!] kernel source or release marker missing under /mnt/root/kbuild"
            exit 1
        fi

        apt-get install -y --no-install-recommends \
            gcc-aarch64-linux-gnu binutils-aarch64-linux-gnu build-essential \
            bc bison flex libssl-dev libelf-dev kmod cpio rsync xz-utils lz4 python3

        kmake() { make -C "$src_dir" ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- "$@"; }

        kver="$(kmake -s kernelversion 2>/dev/null | tail -1)"
        cfg_lv="$(sed -n 's/^CONFIG_LOCALVERSION="\(.*\)"$/\1/p' "$src_dir/.config")"
        suffix="${kernel_release#"$kver"}"
        file_lv="${suffix%"$cfg_lv"}"
        if [ -z "$suffix" ] || [ "$suffix" = "$kernel_release" ]; then
            echo " [!] cannot derive a local version suffix from '$kernel_release' (kernelversion '$kver')"
            exit 1
        fi
        printf '%s' "$file_lv" > "$src_dir/localversion"

        kmake olddefconfig

        built_release="$(kmake -s kernelrelease 2>/dev/null | tail -1)"
        if [ "$built_release" != "$kernel_release" ]; then
            echo " [!] kernel release mismatch -- built '$built_release' but the image ships modules for '$kernel_release'."
            echo " [!] Installing this would leave every module unloadable. Refusing."
            exit 1
        fi
        echo "     release check OK: $built_release"

        kmake -j"$(nproc)" Image

        cp "$src_dir/arch/arm64/boot/Image" /mnt/boot/firmware/kernel8-sdiofix.img
        rm -f /mnt/boot/firmware/kernel8.img
        rm -rf /mnt/root/kbuild
        echo "     installed kernel8-sdiofix.img ($(du -h /mnt/boot/firmware/kernel8-sdiofix.img | cut -f1))"
    fi


    # Restore DNS before unmounting so the snapshot doesn't capture our
    # override -- the pwnagotchi-stage chroot below re-applies it itself
    mv /mnt/etc/resolv.conf.bak /mnt/etc/resolv.conf

    echo " [*] Snapshotting stripped base to $BASE_PWN_IMG for future builds..."
    for dir in /run /sys /proc /dev/pts /dev; do
        umount -l /mnt$dir
    done
    umount /mnt/boot/firmware
    umount /mnt
    sync
    cp "$OUTPUT_IMG" "$BASE_PWN_IMG"

    # remount to continue straight into the pwnagotchi-specific stage below
    mount "${loop_dev}p2" /mnt
    mount "${loop_dev}p1" /mnt/boot/firmware
    for dir in /dev /dev/pts /proc /sys /run; do
        mount --bind $dir /mnt$dir
    done
    mv /mnt/etc/resolv.conf /mnt/etc/resolv.conf.bak
    echo "nameserver 8.8.8.8" > /mnt/etc/resolv.conf
fi

# ==============================================================================
# PHASE 4B: PWNAGOTCHI-SPECIFIC INSTALL (runs on every build)
# ==============================================================================
echo " [*] Step 3.5b: Injecting Pwnagotchi source and assets..."
cp "$TARBALL" /mnt/tmp/
cp -r builder/assets/bettercap /mnt/tmp/bettercap_assets
cp -r builder/assets/system/ /mnt/tmp/system/
cp -r builder/assets/custom_plugins /mnt/tmp/custom_plugins
cp -r builder/assets/faces_hunt3r /mnt/tmp/faces_hunt3r
cp builder/assets/firmware/rt2870.bin /mnt/tmp/rt2870.bin

cp builder/assets/boot/config.txt /mnt/boot/firmware/config.txt

chroot /mnt /bin/bash <<EOF
set -e
export DEBIAN_FRONTEND=noninteractive

echo "  -> [Chroot] Unpacking application core..."
mkdir -p /tmp/pwn_source
tar -xzf /tmp/pwnagotchi64-${VERSION}.tar.gz -C /tmp/pwn_source --strip-components=1

echo "  -> [Chroot] Cleaning orphaned __pycache__-only directories..."
python3 - <<'PY'
import glob, os, shutil
for d in glob.glob('/usr/lib/python3/dist-packages/*') + glob.glob('/usr/local/lib/python3*/dist-packages/*'):
    if not os.path.isdir(d):
        continue
    has_pycache = False
    has_code = False
    for root, dirs, files in os.walk(d):
        if '__pycache__' in dirs:
            has_pycache = True
        for f in files:
            if f.endswith(('.py', '.so')):
                has_code = True
    if has_pycache and not has_code:
        shutil.rmtree(d, ignore_errors=True)
        print('removed orphan python dir', d)
PY

echo "  -> [Chroot] Bypassing RECORD conflicts..."
python3 -m pip install --break-system-packages --no-cache-dir --ignore-installed mpmath sympy

echo "  -> [Chroot] Installing unified Python dependencies & Modern AI Environment..."
python3 -m pip install --break-system-packages --no-cache-dir -r /tmp/pwn_source/requirements.txt

echo "  -> [Chroot] Configuring Bettercap caplets..."
# must happen BEFORE "Installing Pwnagotchi core" below -- that pip install
# runs setup.py's install_patched_bettercap(), which duplicates whatever
# caplets already exist at /usr/share/bettercap/caplets/ into the patched
# (go-built) binary's own default search path. If these haven't been
# copied in yet at that point, the patched binary starts with no caplets
# to find at all.
mkdir -p /usr/share/bettercap/caplets
cp /tmp/bettercap_assets/pwnagotchi-manual.cap /usr/share/bettercap/caplets/
cp /tmp/bettercap_assets/pwnagotchi-auto.cap /usr/share/bettercap/caplets/

echo "  -> [Chroot] Installing Pwnagotchi core..."
# this pip install also downloads and installs a patched bettercap build
# (fixes bettercap/bettercap#803, a real upstream crash) in place of the
# apt-packaged one from apt-requirements.txt -- see
# install_patched_bettercap() in setup.py for the actual logic; nothing
# further is needed here since setup.py's CustomInstall runs on every
# `pip install`, including this one.
python3 -m pip install --break-system-packages --no-deps /tmp/pwnagotchi64-${VERSION}.tar.gz

chmod +x /usr/bin/pwnagotchi-launcher /usr/bin/bettercap-launcher /usr/bin/monstart /usr/bin/monstop

echo "  -> [Chroot] Pre-creating Pwnagotchi system directories..."
mkdir -p /etc/pwnagotchi/
chmod 755 /etc/pwnagotchi/

echo "  -> [Chroot] Registering systemd network unit configurations..."
systemctl enable bettercap.service
systemctl enable pwnagotchi.service
systemctl enable pwngrid-peer.service
systemctl enable pwnagotchi-syswatchdog.timer

if ! id "$NEW_USER" &>/dev/null; then
    useradd -m -G sudo,video,input,netdev,plugdev -s /bin/bash "$NEW_USER"
fi
echo "$NEW_USER:raspberry" | chpasswd
echo "$NEW_USER ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/010_pwn-nopasswd

echo "  -> [Chroot] Installing custom plugins, faces and hardware config..."
mkdir -p /home/$NEW_USER/custom_plugins /root/faces /home/$NEW_USER/sessions /home/$NEW_USER/backups
cp /tmp/custom_plugins/*.py /home/$NEW_USER/custom_plugins/
chown -R $NEW_USER:$NEW_USER /home/$NEW_USER/custom_plugins /home/$NEW_USER/sessions /home/$NEW_USER/backups
cp /tmp/faces_hunt3r/*.png /root/faces/
install -m 644 /tmp/rt2870.bin /usr/lib/firmware/rt2870.bin
chmod 644 /root/faces/*.png
cat > /etc/pwnagotchi/config.toml <<'PWN_CONFIG'
# Hunt3rSh3ll preset: Raspberry Pi Zero 2 W + Waveshare 2.13 V3 + UPS Lite V1.2.
# Keep this file for your own overrides; /etc/pwnagotchi/default.toml is
# regenerated on every start.

main.custom_plugins = "/home/pwn/custom_plugins"
main.name = "Hunt3rSh3ll"
main.lang = "pt-BR"

[ai]
enabled = true

[main.plugins.automatic-updates]
enabled = true
repo = "m0ng3sh3ll/pwnagotchi64"
interval = 1
install = false

[main.plugins.pisugar3i2c]
enabled = false

[main.plugins.ups_lite]
enabled = true
shutdown = 8
smoothing_seconds = 20
monitor_interval = 15
low_readings = 3

[main.plugins.hunt3r_ui]
enabled = true
cycle_seconds = 20
info_seconds = 8
pwnd_seconds = 5

[main.plugins.IPDisplay]
enabled = false

[main.plugins.memtemp]
enabled = false

[main.plugins.dev-ai-trained]
enabled = false

[main.plugins.portrait-mode]
enabled = false

[main.plugins.webcfg]
enabled = true

[main.plugins.handshakes-dl]
enabled = true

[main.plugins.logtail]
enabled = true
max-lines = 4096

[main.plugins.session-stats]
enabled = true
save_directory = "/home/pwn/sessions"

[main.plugins.auto_backup]
enabled = true
backup_location = "/home/pwn/backups"
interval_seconds = 3600
max_backups_to_keep = 3
files = [
  "/etc/pwnagotchi/",
  "/home/pwn/custom_plugins/",
  "/home/pwn/handshakes/",
  "/root/brain.nn",
  "/root/brain.json",
]
exclude = [
  "/etc/pwnagotchi/log/*",
  "*.bak",
  "*.tmp",
]

[main.plugins.aircrackonly]
enabled = true

[main.plugins.pwndroid]
enabled = true
display = false
display_altitude = false
interface = "bnep0"
port = 8080

[ui]
fps = 0.25
cursor = false

[ui.display]
enabled = true
type = "waveshare_3"
color = "black"
rotation = 180
full_refresh_every = 300

[ui.faces]
png = true
image_dir = "/root/faces"
PWN_CONFIG

echo "# The standard live feed" >> /home/$NEW_USER/.bashrc
echo "alias pwnlog='tail -f -n300 /var/log/pwnagotchi.log | sed --unbuffered \"s/,[[:digit:]]\\\\{3\\\\}\\\\]//g\" | cut -d \" \" -f 2-'" >> /home/$NEW_USER/.bashrc

echo "# crash reader (No formatting destruction)" >> /home/$NEW_USER/.bashrc
echo "alias crashlog='cat /var/log/pwnagotchi_crashes.log'" >> /home/$NEW_USER/.bashrc
echo "alias crashwatch='tail -f /var/log/pwnagotchi_crashes.log'" >> /home/$NEW_USER/.bashrc
chown $NEW_USER:$NEW_USER /home/$NEW_USER/.bashrc

echo "  -> [Chroot] Generating MOTD..."
bash /tmp/system/motd-gen.sh "$HOSTNAME"

echo "  -> [Chroot] Configuring 512MB Swap Space..."
sed -i 's/^CONF_SWAPSIZE=.*$/CONF_SWAPSIZE=512/' /etc/dphys-swapfile
systemctl enable dphys-swapfile.service

echo "  -> [Chroot] Injecting USB Ethernet Gadget modules into cmdline.txt..."
sed -i 's/$/ modules-load=dwc2,g_ether/' /boot/firmware/cmdline.txt

echo "$HOSTNAME" > /etc/hostname
sed -i "s/127.0.1.1.*/127.0.1.1 $HOSTNAME/" /etc/hosts

# Remove the kali motd
sed -i '/if \[ -e \/usr\/bin\/kali-motd \]; then/,/fi/s/^/#/' /etc/profile.d/kali.sh

echo "  -> [Chroot] Enabling rc-local compatibility (needed for pishrink's first-boot autoexpand)..."
cat <<'RCLOCAL_UNIT' > /etc/systemd/system/rc-local.service
[Unit]
Description=/etc/rc.local Compatibility
ConditionFileIsExecutable=/etc/rc.local
After=network.target

[Service]
Type=forking
ExecStart=/etc/rc.local start
TimeoutSec=0
RemainAfterExit=yes
GuessMainPID=no

[Install]
WantedBy=multi-user.target
RCLOCAL_UNIT
systemctl enable rc-local.service

echo "  -> [Chroot] Final cleanup..."
rm -rf /tmp/*
EOF

# Restore DNS
mv /mnt/etc/resolv.conf.bak /mnt/etc/resolv.conf

# ==============================================================================
# PHASE 5: CLEANUP
# ==============================================================================
for dir in /run /sys /proc /dev/pts /dev; do
    umount -l /mnt$dir
done
umount /mnt/boot/firmware
umount /mnt
losetup -d "$loop_dev"

echo "========================================================================"
echo " [+] SUCCESS: PWNAGOTCHI64 IMAGE COMPILED "
echo "========================================================================"
