#!/bin/sh
set -eu

PLATFORM=/lib/upgrade/platform.sh
NAND=/lib/upgrade/nand.sh
STAGE2=/lib/upgrade/stage2
BACKUP=/root/platform.sh.pre-mir3-first-upgrade
PLATFORM_TMP=/tmp/platform.sh.mir3.new
HELPER_TMP=/tmp/mir3.sh.new
HELPER=/lib/upgrade/mir3.sh
HELPER_URL=https://raw.githubusercontent.com/q168/R3/work/mir3-25.12.6-safe-port/scripts/mir3-upgrade-helper.sh

fail() {
	echo "ERROR: $*" >&2
	exit 1
}

[ "$(id -u)" = 0 ] || fail "run this script as root"
[ -f "$PLATFORM" ] || fail "missing $PLATFORM"
[ -f "$NAND" ] || fail "missing $NAND"
[ -f "$STAGE2" ] || fail "missing $STAGE2"
[ "$(cat /tmp/sysinfo/board_name 2>/dev/null)" = "xiaomi,mi-router-3" ] || fail "unexpected board name"
dd if=/dev/mtd0 2>/dev/null | grep -qi 'pb-boot' || fail "PB-BOOT marker not found in Bootloader; refusing to patch"
grep -q '^mtd7: 00400000 .*"kernel_stock"$' /proc/mtd || fail "kernel_stock is not the expected mtd7 4 MiB partition"
grep -q '^mtd8: 00400000 .*"kernel"$' /proc/mtd || fail "kernel is not the expected mtd8 4 MiB partition"
grep -q '^mtd9: 07600000 .*"ubi"$' /proc/mtd || fail "UBI is not the expected mtd9 118 MiB partition"
grep -q '/lib/upgrade/\*\.sh' "$STAGE2" || fail "stage2 does not copy upgrade shell scripts into RAMFS"
grep -q 'for file in .*\$1/\*\.sh' /lib/functions.sh || fail "upgrade include loader is not the expected implementation"
grep -q 'nand_do_flash_file()' "$NAND" || fail "native nand_do_flash_file function not found"
grep -q 'nand_do_upgrade_success()' "$NAND" || fail "native nand_do_upgrade_success function not found"
grep -q 'nand_do_upgrade_failed()' "$NAND" || fail "native nand_do_upgrade_failed function not found"
grep -q 'nand_verify_tar_file()' "$NAND" || fail "native NAND tar verifier not found"
command -v fwtool >/dev/null 2>&1 || fail "fwtool is required for image metadata validation"
command -v mtd >/dev/null 2>&1 || fail "mtd utility not found"
command -v head >/dev/null 2>&1 || fail "head applet not found"
command -v md5sum >/dev/null 2>&1 || fail "md5sum applet not found"
command -v awk >/dev/null 2>&1 || fail "awk applet not found"
command -v wget >/dev/null 2>&1 || command -v uclient-fetch >/dev/null 2>&1 || fail "wget/uclient-fetch is required to fetch helper"

grep -q 'xiaomi,mi-router-3)' "$PLATFORM" || fail "MIR3 board case not found in platform.sh"
grep -q 'nand_do_upgrade "$1"' "$PLATFORM" || fail "expected native NAND upgrade call not found"
grep -q '^RAMFS_COPY_BIN=' "$PLATFORM" || fail "RAMFS_COPY_BIN assignment not found"
[ ! -e "$BACKUP" ] || fail "backup already exists at $BACKUP; inspect before continuing"
[ ! -e "$HELPER" ] || fail "$HELPER already exists; inspect before continuing"

# Read-only test: kernel_stock must be fully readable before any flash write.
mtd dump kernel_stock > /tmp/mir3-kernel_stock.preflight
[ "$(wc -c < /tmp/mir3-kernel_stock.preflight)" -eq 4194304 ] || fail "kernel_stock read test was incomplete; no changes made"
rm -f /tmp/mir3-kernel_stock.preflight

# Fetch the same helper that is included in the new firmware patch.
if command -v uclient-fetch >/dev/null 2>&1; then
	uclient-fetch -O "$HELPER_TMP" "$HELPER_URL"
else
	wget -O "$HELPER_TMP" "$HELPER_URL"
fi
grep -q '^xiaomi_miwifi_r3_do_upgrade()' "$HELPER_TMP" || fail "downloaded helper does not contain the expected MIR3 upgrade function"
sh -n "$HELPER_TMP" || fail "downloaded helper failed shell syntax validation"

cp -p "$PLATFORM" "$BACKUP"
cp -p "$PLATFORM" "$PLATFORM_TMP"

awk '
/^[[:space:]]*xiaomi,mi-router-3\)/ { in_mir3=1; seen++ }
in_mir3 && /nand_do_upgrade[[:space:]]+"\$1"/ {
	sub(/nand_do_upgrade[[:space:]]+"\$1"/, "xiaomi_miwifi_r3_do_upgrade \"$1\"")
	changed++
}
in_mir3 && /^[[:space:]]*;;/ { in_mir3=0 }
{ print }
END { if (seen != 1 || changed != 1) exit 1 }
' "$PLATFORM_TMP" > "$PLATFORM_TMP.1" || fail "could not safely replace exactly one MIR3 upgrade call"

[ "$(grep -c '^[[:space:]]*RAMFS_COPY_BIN=' "$PLATFORM_TMP.1")" -eq 1 ] || fail "expected exactly one RAMFS_COPY_BIN assignment"
sed "s|^[[:space:]]*RAMFS_COPY_BIN=.*|RAMFS_COPY_BIN='fw_printenv fw_setenv head'|" "$PLATFORM_TMP.1" > "$PLATFORM_TMP.2"

if grep -q '^REQUIRE_IMAGE_METADATA=' "$PLATFORM_TMP.2"; then
	sed 's/^REQUIRE_IMAGE_METADATA=.*/REQUIRE_IMAGE_METADATA=1/' "$PLATFORM_TMP.2" > "$PLATFORM_TMP.3"
else
	{ printf '%s\n' 'REQUIRE_IMAGE_METADATA=1'; cat "$PLATFORM_TMP.2"; } > "$PLATFORM_TMP.3"
fi

if grep -q '^PART_NAME=firmware$' "$PLATFORM_TMP.3"; then
	cp "$PLATFORM_TMP.3" "$PLATFORM_TMP"
else
	{ printf '%s\n' 'PART_NAME=firmware'; cat "$PLATFORM_TMP.3"; } > "$PLATFORM_TMP"
fi

sh -n "$PLATFORM_TMP" || fail "modified platform.sh failed shell syntax validation"
grep -q 'xiaomi_miwifi_r3_do_upgrade "\$1"' "$PLATFORM_TMP" || fail "MIR3 upgrade dispatch was not installed"
grep -q "^RAMFS_COPY_BIN='fw_printenv fw_setenv head'$" "$PLATFORM_TMP" || fail "RAMFS head utility was not added"

cp "$HELPER_TMP" "$HELPER"
chmod 644 "$HELPER"
mv "$PLATFORM_TMP" "$PLATFORM"
rm -f "$PLATFORM_TMP.1" "$PLATFORM_TMP.2" "$PLATFORM_TMP.3" "$HELPER_TMP"

echo "Prepared the one-time MIR3 first-upgrade path."
echo "No MTD partition was written. Bootloader and U-Boot environment were not changed."
echo "Backup: $BACKUP"
echo "If you have not started sysupgrade, restore with:"
echo "  cp -p $BACKUP $PLATFORM"
echo "Next, copy the verified sysupgrade image to /tmp and run: sysupgrade -T /tmp/<image>"
