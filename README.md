# Xiaomi Mi Router 3 (MIR3) — OpenWrt 25.12.7

This branch carries the MIR3-specific platform work on top of the exact upstream
OpenWrt source commit:

- Version: **25.12.7**
- Upstream commit: [9b2171e9c4934faed2e074f9075c26686b55b505](https://github.com/openwrt/openwrt/commit/9b2171e9c4934faed2e074f9075c26686b55b505)
- MIR3 work branch: `mir3/openwrt-25.12.7`

## What is carried forward

- Dedicated `ramips/mt7620_nand` subtarget for Xiaomi Mi Router 3.
- MIR3 device tree, network setup, NAND image definitions and device-specific upgrade handling.
- MT7620 NAND controller port for Linux 6.12, including OOB/ECC layout updates.
- Minimal image configuration with LuCI, HTTPS and Simplified Chinese.
- Explicit checks for the internal 2.4 GHz radio package and generated image manifest.

## Wireless device mapping

The current device tree and image package selection assume the stock dual-radio layout:

- **2.4 GHz (MT7620A integrated WMAC):** `kmod-rt2800-soc`; the DTS maps its EEPROM to the `factory` NVMEM cell at offset `0x0000` (length `0x200`) and configures the PA pin states.
- **5 GHz (PCIe MT7612E / MT76x2):** `kmod-mt76x2`; the DTS maps its EEPROM to `factory` offset `0x8000` (length `0x200`) and constrains the node to 5 GHz frequencies.
- **Ethernet MAC:** the DTS reads six bytes at `factory` offset `0x28`.

These are board-layout assumptions encoded in the current MIR3 DTS, not proof that every hardware revision has identical factory data. CI will verify that both radio driver stacks and their dependencies are present in the generated image manifest. Actual EEPROM contents, RF calibration, transmit power, both bands, and stability still require validation against a backup of the router's own factory partition on real hardware.

## Build and validation

GitHub Actions workflows:

- `.github/workflows/validate-mir3-25.12.7.yml` — patch application and resolved configuration.
- `.github/workflows/R3-25.12.7.yml` — full firmware build and image checks.

Both workflows fetch the exact upstream commit above. They do not track a moving branch or tag.

## Hardware safety status

A successful patch/configuration check or firmware build is not proof of safe device operation.
NAND read/write/ECC, bad-block handling, Wi-Fi calibration, Ethernet, USB, boot selection,
and recovery behavior still require controlled hardware validation.

**Do not flash this experimental build yet.** First identify the installed bootloader and
version, verify the actual MTD partition map and active kernel slot, make a complete NAND
backup, and confirm a recovery path. Never overwrite the bootloader or factory calibration/MAC data.
