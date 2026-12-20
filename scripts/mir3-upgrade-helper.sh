# MIR3 NAND sysupgrade helpers, sourced by include /lib/upgrade.

xiaomi_miwifi_r3_boots_kernel_stock() {
	local boot_mtd stock_mtd

	boot_mtd="$(find_mtd_index Bootloader)"
	stock_mtd="$(find_mtd_index kernel_stock)"
	[ -n "$boot_mtd" ] && [ -n "$stock_mtd" ] || return 1

	dd if="/dev/mtd${boot_mtd}" bs=64 count=1 2>/dev/null | grep -qi breed && return 0
	dd if="/dev/mtd${boot_mtd}" 2>/dev/null | grep -qi pb-boot && return 0
	dd if="/dev/mtd${stock_mtd}" bs=64 count=1 2>/dev/null | \
		grep -o 'MIPS.*Linux' | grep -qiE 'OPENWRT|X-WRT'
}

xiaomi_miwifi_r3_restore_kernel_stock() {
	local backup="$1"
	local verify="/tmp/mir3-kernel_stock.restore"
	local expected actual

	[ -s "$backup" ] || return 1
	mtd write "$backup" kernel_stock || return 1
	mtd dump kernel_stock > "$verify" || return 1
	[ "$(wc -c < "$verify")" -eq 4194304 ] || return 1
	expected="$(md5sum "$backup" | awk '{print $1}')"
	actual="$(md5sum "$verify" | awk '{print $1}')"
	[ "$expected" = "$actual" ]
}

xiaomi_miwifi_r3_abort_upgrade() {
	local backup="$1"

	if [ -s "$backup" ]; then
		if xiaomi_miwifi_r3_restore_kernel_stock "$backup"; then
			echo "restored previous kernel_stock image"
		else
			echo "WARNING: failed to restore kernel_stock; serial recovery may be required"
		fi
	fi

	nand_do_upgrade_failed
	return 1
}

xiaomi_miwifi_r3_do_upgrade() {
	local tar_file="$1"
	local cmd kernel_entry root_entry board_dir kernel_file backup readback
	local kernel_size root_size stock_mtd stock_size expected actual

	if ! xiaomi_miwifi_r3_boots_kernel_stock; then
		nand_do_upgrade "$tar_file"
		return
	fi

	cmd="$(identify_if_gzip "$tar_file")cat"
	nand_verify_if_gzip_file "$tar_file" "$cmd" || {
		echo "invalid compressed sysupgrade image"
		nand_do_upgrade_failed
		return 1
	}
	nand_verify_tar_file "$tar_file" "$cmd" || {
		echo "invalid sysupgrade tar archive"
		nand_do_upgrade_failed
		return 1
	}

	kernel_entry="$($cmd < "$tar_file" | tar tf - | grep -m 1 '^sysupgrade-[^/]*/kernel$')"
	root_entry="$($cmd < "$tar_file" | tar tf - | grep -m 1 '^sysupgrade-[^/]*/root
	[ -n "$kernel_entry" ] && [ "$root_entry" = "$board_dir/root" ] || {
		echo "sysupgrade archive is missing kernel or root"
		nand_do_upgrade_failed
		return 1
	}

	kernel_file="/tmp/mir3-kernel.img"
	backup="/tmp/mir3-kernel_stock.backup"
	readback="/tmp/mir3-kernel_stock.readback"
	rm -f "$kernel_file" "$backup" "$readback"
	$cmd < "$tar_file" | tar xOf - "$kernel_entry" > "$kernel_file" || {
		echo "failed to extract sysupgrade kernel"
		nand_do_upgrade_failed
		return 1
	}
	kernel_size="$(wc -c < "$kernel_file")"
	root_size="$( ($cmd < "$tar_file" | tar xOf - "$root_entry" | wc -c) 2>/dev/null)"
	case "$kernel_size:$root_size" in
		*[!0-9:]*|:*|*:) echo "invalid kernel or root payload size"; nand_do_upgrade_failed; return 1 ;;
	esac
	[ "$kernel_size" -gt 0 ] && [ "$kernel_size" -le 4194304 ] && [ "$root_size" -gt 0 ] || {
		echo "kernel/root payload size is invalid for MIR3 NAND layout"
		nand_do_upgrade_failed
		return 1
	}

	stock_mtd="$(find_mtd_index kernel_stock)"
	[ -n "$stock_mtd" ] || {
		echo "kernel_stock MTD partition not found"
		nand_do_upgrade_failed
		return 1
	}
	stock_size="$(awk -v dev="mtd${stock_mtd}:" '$1 == dev { print $2 }' /proc/mtd)"
	[ "$stock_size" = "00400000" ] || {
		echo "kernel_stock is not the expected 4 MiB partition"
		nand_do_upgrade_failed
		return 1
	}

	mtd dump kernel_stock > "$backup" || {
		echo "failed to back up kernel_stock"
		nand_do_upgrade_failed
		return 1
	}
	[ "$(wc -c < "$backup")" -eq 4194304 ] || {
		echo "kernel_stock backup is incomplete or contains unreadable blocks"
		nand_do_upgrade_failed
		return 1
	}

	echo "writing and verifying kernel_stock for PB-BOOT/Breed"
	if ! mtd write "$kernel_file" kernel_stock; then
		echo "kernel_stock write failed; restoring original kernel"
		xiaomi_miwifi_r3_abort_upgrade "$backup"
		return 1
	fi
	mtd dump kernel_stock > "$readback"
	[ "$(wc -c < "$readback")" -eq 4194304 ] || {
		echo "kernel_stock read-back is incomplete"
		xiaomi_miwifi_r3_abort_upgrade "$backup"
		return 1
	}
	expected="$(md5sum "$kernel_file" | awk '{print $1}')"
	actual="$(head -c "$kernel_size" "$readback" | md5sum | awk '{print $1}')"
	[ "$expected" = "$actual" ] || {
		echo "kernel_stock read-back verification failed"
		xiaomi_miwifi_r3_abort_upgrade "$backup"
		return 1
	}

	echo "kernel_stock verified; starting native NAND/UBI upgrade"
	sync
	if nand_do_flash_file "$tar_file" "$cmd"; then
		nand_do_upgrade_success
	else
		echo "native NAND upgrade failed; restoring previous kernel_stock"
		xiaomi_miwifi_r3_abort_upgrade "$backup"
	fi
})"
	board_dir="${kernel_entry%/kernel}"
	[ -n "$kernel_entry" ] && [ -n "$root_entry" ] || {
		echo "sysupgrade archive is missing kernel or root"
		nand_do_upgrade_failed
		return 1
	}

	kernel_file="/tmp/mir3-kernel.img"
	backup="/tmp/mir3-kernel_stock.backup"
	readback="/tmp/mir3-kernel_stock.readback"
	rm -f "$kernel_file" "$backup" "$readback"
	$cmd < "$tar_file" | tar xOf - "$kernel_entry" > "$kernel_file" || {
		echo "failed to extract sysupgrade kernel"
		nand_do_upgrade_failed
		return 1
	}
	kernel_size="$(wc -c < "$kernel_file")"
	root_size="$( ($cmd < "$tar_file" | tar xOf - "$root_entry" | wc -c) 2>/dev/null)"
	case "$kernel_size:$root_size" in
		*[!0-9:]*|:*|*:) echo "invalid kernel or root payload size"; nand_do_upgrade_failed; return 1 ;;
	esac
	[ "$kernel_size" -gt 0 ] && [ "$kernel_size" -le 4194304 ] && [ "$root_size" -gt 0 ] || {
		echo "kernel/root payload size is invalid for MIR3 NAND layout"
		nand_do_upgrade_failed
		return 1
	}

	stock_mtd="$(find_mtd_index kernel_stock)"
	[ -n "$stock_mtd" ] || {
		echo "kernel_stock MTD partition not found"
		nand_do_upgrade_failed
		return 1
	}
	stock_size="$(awk -v dev="mtd${stock_mtd}:" '$1 == dev { print $2 }' /proc/mtd)"
	[ "$stock_size" = "00400000" ] || {
		echo "kernel_stock is not the expected 4 MiB partition"
		nand_do_upgrade_failed
		return 1
	}

	mtd dump kernel_stock > "$backup" || {
		echo "failed to back up kernel_stock"
		nand_do_upgrade_failed
		return 1
	}
	[ "$(wc -c < "$backup")" -eq 4194304 ] || {
		echo "kernel_stock backup is incomplete or contains unreadable blocks"
		nand_do_upgrade_failed
		return 1
	}

	echo "writing and verifying kernel_stock for PB-BOOT/Breed"
	if ! mtd write "$kernel_file" kernel_stock; then
		echo "kernel_stock write failed; restoring original kernel"
		xiaomi_miwifi_r3_abort_upgrade "$backup"
		return 1
	fi
	mtd dump kernel_stock > "$readback"
	[ "$(wc -c < "$readback")" -eq 4194304 ] || {
		echo "kernel_stock read-back is incomplete"
		xiaomi_miwifi_r3_abort_upgrade "$backup"
		return 1
	}
	expected="$(md5sum "$kernel_file" | awk '{print $1}')"
	actual="$(head -c "$kernel_size" "$readback" | md5sum | awk '{print $1}')"
	[ "$expected" = "$actual" ] || {
		echo "kernel_stock read-back verification failed"
		xiaomi_miwifi_r3_abort_upgrade "$backup"
		return 1
	}

	echo "kernel_stock verified; starting native NAND/UBI upgrade"
	sync
	if nand_do_flash_file "$tar_file"; then
		nand_do_upgrade_success
	else
		echo "native NAND upgrade failed; restoring previous kernel_stock"
		xiaomi_miwifi_r3_abort_upgrade "$backup"
	fi
}
