#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 2 || $# -gt 3 ]]; then
  echo "Usage: $0 <openwrt-topdir> <recovery-packages.txt> [recovery-root]" >&2
  exit 2
fi

TOPDIR="$(cd "$1" && pwd)"
PACKAGE_LIST="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
RECOVERY_ROOT="$3"
if [[ -z "$RECOVERY_ROOT" ]]; then
  RECOVERY_ROOT="$TOPDIR/tmp/mir3-recovery-root"
fi
RECOVERY_CPIO="$TOPDIR/tmp/mir3-recovery.cpio"
RECOVERY_MANIFEST="$TOPDIR/tmp/mir3-recovery-packages.manifest"

cd "$TOPDIR"

die() {
  echo "::error::$*" >&2
  exit 1
}

[[ -s .config ]] || die "OpenWrt .config is missing"
[[ -s "$PACKAGE_LIST" ]] || die "Recovery package list is missing: $PACKAGE_LIST"
grep -Fxq 'CONFIG_PACKAGE_wpad-mbedtls=y' .config || die "Full Sysupgrade must keep wpad-mbedtls=y"
grep -Fxq 'CONFIG_PACKAGE_wpad-basic-mbedtls=m' .config || die "Recovery must build wpad-basic-mbedtls=m"

RECOVERY_PACKAGES="$(sed -e 's/[[:space:]]*#.*$//' -e '/^[[:space:]]*$/d' "$PACKAGE_LIST" | tr '\n' ' ')"
[[ -n "$RECOVERY_PACKAGES" ]] || die "Recovery package list is empty"

for package in $RECOVERY_PACKAGES; do
  grep -Eq "^CONFIG_PACKAGE_$package=(y|m)$" .config || die "Recovery package was not built: $package"
done

forbidden_packages="luci luci-base luci-ssl luci-app-samba4 samba4-server luci-app-p910nd p910nd mesh11sd wpad-mbedtls kmod-usb-printer"
for forbidden in $forbidden_packages; do
  if printf '%s\n' "$RECOVERY_PACKAGES" | tr ' ' '\n' | grep -Fxq "$forbidden"; then
    die "Forbidden package is listed for Recovery: $forbidden"
  fi
done

STAGING_DIR="$(find "$TOPDIR/staging_dir" -maxdepth 1 -type d -name 'target-*' -print -quit)"
PACKAGE_INDEX="$(find "$TOPDIR/staging_dir/packages" -name packages.adb -print -quit)"
APK="$TOPDIR/staging_dir/host/bin/apk"
FAKEROOT="$TOPDIR/staging_dir/host/bin/fakeroot"
CPIO="$TOPDIR/staging_dir/host/bin/cpio"

[[ -n "$STAGING_DIR" && -d "$STAGING_DIR" ]] || die "Target staging directory not found"
[[ -n "$PACKAGE_INDEX" && -f "$PACKAGE_INDEX" ]] || die "Merged APK package index not found"
[[ -x "$APK" ]] || die "Host apk binary not found: $APK"
[[ -x "$FAKEROOT" ]] || die "fakeroot binary not found: $FAKEROOT"
[[ -x "$CPIO" ]] || die "host cpio binary not found: $CPIO"

for version_file in base-files.version libc.version kernel.version; do
  [[ -s "$STAGING_DIR/$version_file" ]] || die "Missing version pin: $STAGING_DIR/$version_file"
done

BASE_FILES_VERSION="$(cat "$STAGING_DIR/base-files.version")"
LIBC_VERSION="$(cat "$STAGING_DIR/libc.version")"
KERNEL_VERSION="$(sed 's/-rc/_rc/g' "$STAGING_DIR/kernel.version")"
ARCH_PACKAGES="mipsel_24kc"

rm -rf "$RECOVERY_ROOT"
mkdir -p "$RECOVERY_ROOT" "$TOPDIR/tmp"

echo "=== Install minimal MIR3 Recovery packages ==="
if grep -Fxq 'CONFIG_SIGNED_PACKAGES=y' .config; then
  IPKG_INSTROOT="$RECOVERY_ROOT" "$FAKEROOT" "$APK" \
    --root "$RECOVERY_ROOT" --keys-dir "$TOPDIR" --no-logfile --preserve-env \
    add --no-cache --initdb --no-scripts --arch "$ARCH_PACKAGES" \
    --repositories-file /dev/null --repository "file://$PACKAGE_INDEX" \
    "base-files=$BASE_FILES_VERSION" "libc=$LIBC_VERSION" "kernel=$KERNEL_VERSION" \
    $RECOVERY_PACKAGES
else
  IPKG_INSTROOT="$RECOVERY_ROOT" "$FAKEROOT" "$APK" \
    --root "$RECOVERY_ROOT" --keys-dir "$TOPDIR" --no-logfile --preserve-env \
    add --no-cache --initdb --no-scripts --arch "$ARCH_PACKAGES" \
    --repositories-file /dev/null --repository "file://$PACKAGE_INDEX" --allow-untrusted \
    "base-files=$BASE_FILES_VERSION" "libc=$LIBC_VERSION" "kernel=$KERNEL_VERSION" \
    $RECOVERY_PACKAGES
fi

# The normal OpenWrt image rule copies this file into TARGET_DIR. An external
# CPIO bypasses TARGET_DIR, so Recovery must carry /init itself.
install -D -m 0755 "$TOPDIR/target/linux/generic/other-files/init" "$RECOVERY_ROOT/init"
mkdir -p "$RECOVERY_ROOT/dev" "$RECOVERY_ROOT/proc" "$RECOVERY_ROOT/sys" \
  "$RECOVERY_ROOT/tmp" "$RECOVERY_ROOT/run" "$RECOVERY_ROOT/root" "$RECOVERY_ROOT/mnt"

# Reuse OpenWrt's own rootfs preparation logic: run APK post-install scripts,
# enable init scripts, clean temporary files, and strip unused shared libraries.
PREPARE_MK="$TOPDIR/tmp/prepare-recovery-root.mk"
cat > "$PREPARE_MK" <<'MAKE'
TOPDIR:=$(CURDIR)
include $(TOPDIR)/rules.mk
include $(TOPDIR)/include/rootfs.mk

.PHONY: prepare-recovery-root
prepare-recovery-root:
	$(call prepare_rootfs,$(RECOVERY_ROOT))
MAKE

make -f "$PREPARE_MK" \
  RECOVERY_ROOT="$RECOVERY_ROOT" \
  STAGING_DIR_ROOT="$RECOVERY_ROOT" \
  prepare-recovery-root

[[ -x "$RECOVERY_ROOT/init" ]] || die "Recovery /init is missing or not executable"
[[ -f "$RECOVERY_ROOT/lib/apk/db/installed" ]] || die "Recovery APK database is missing"

awk '/^P:/ { print substr($0, 3) }' "$RECOVERY_ROOT/lib/apk/db/installed" | LC_ALL=C sort -u > "$RECOVERY_MANIFEST"
for package in $RECOVERY_PACKAGES; do
  grep -Fxq "$package" "$RECOVERY_MANIFEST" || die "Recovery package was not installed: $package"
done

for forbidden in $forbidden_packages; do
  if grep -Fxq "$forbidden" "$RECOVERY_MANIFEST"; then
    die "Forbidden package leaked into Recovery: $forbidden"
  fi
done

# Validate rescue functionality, not just Kconfig selection.
[[ -x "$RECOVERY_ROOT/sbin/wifi" ]] || die "Wi-Fi control script is missing"
[[ -x "$RECOVERY_ROOT/usr/sbin/dropbear" || -x "$RECOVERY_ROOT/sbin/dropbear" ]] || die "Dropbear SSH server is missing"
[[ -x "$RECOVERY_ROOT/usr/sbin/nandwrite" ]] || die "nandwrite is missing"
[[ -x "$RECOVERY_ROOT/usr/sbin/ubiformat" ]] || die "ubiformat is missing"

# Build an uncompressed newc archive; the kernel applies XZ compression when
# CONFIG_TARGET_INITRAMFS_COMPRESSION_XZ=y.
(
  cd "$RECOVERY_ROOT"
  LC_ALL=C find . -print0 | LC_ALL=C sort -z | "$CPIO" --null -o -H newc --owner=0:0
) > "$RECOVERY_CPIO"

[[ -s "$RECOVERY_CPIO" ]] || die "Recovery CPIO archive is empty"
"$CPIO" -it < "$RECOVERY_CPIO" >/dev/null

echo "=== MIR3 Recovery root prepared ==="
echo "Recovery packages: $RECOVERY_MANIFEST"
echo "Recovery CPIO: $RECOVERY_CPIO"
du -h "$RECOVERY_CPIO"
