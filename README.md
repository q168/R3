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
