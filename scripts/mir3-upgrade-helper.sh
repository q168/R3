# PB-BOOT for Xiaomi Mi Router 3 boots kernel0 at offset 0x200000.
# In this board's MTD map, kernel0 is the "kernel_stock" partition.
# Keep this path deliberately small: let OpenWrt's native NAND/UBI
# implementation handle erase, bad-block handling, volume recreation,
# configuration restore, and reboot.

xiaomi_miwifi_r3_do_upgrade() {
	local boot_mtd stock_mtd stock_size

	boot_mtd="$(find_mtd_index Bootloader)"
	stock_mtd="$(find_mtd_index kernel_stock)"
	[ -n "$boot_mtd" ] && [ -n "$stock_mtd" ] || {
		echo "MIR3: required Bootloader/kernel_stock MTD partitions not found"
		return 1
	}

	if ! dd if="/dev/mtd${boot_mtd}" 2>/dev/null | grep -a -qi 'PB-Boot'; then
		echo "MIR3: PB-BOOT marker not found; refusing this PB-BOOT-specific upgrade path"
		return 1
	fi

	stock_size="$(awk -v dev="mtd${stock_mtd}:" '$1 == dev { print $2 }' /proc/mtd)"
	[ "$stock_size" = "00400000" ] || {
		echo "MIR3: kernel_stock is not the expected 4 MiB partition"
		return 1
	}

	CI_KERNPART=kernel_stock
	echo "MIR3: using PB-BOOT kernel0 partition kernel_stock"
	nand_do_upgrade "$1"
}
