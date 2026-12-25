# MIR3 NAND driver audit (2026-12-25)

## Scope and baseline

- Repository: q168/R3
- Target branch: mir3/openwrt-25.12.7
- Patch: openwrt-25127-mir3.patch
- Baseline patch blob SHA: 94e00f176f86903e2c02e4b78b63a05a8b0d8625
- This document records source-level findings only. It does not claim hardware validation.

## Confirmed source-level findings

1. `nand_block_checkbad()` derives both page and block from the caller's byte offset, but reads the marker at that derived page. It does not align the page to the block's marker page(s). The first check of an eraseblock can therefore inspect an arbitrary page and cache that result for the entire block.
2. `nand_block_markbad()` returns success immediately when the RAM BBT tag is already BAD. That early return does not establish that a persistent OOB marker was written successfully.
3. `nand_block_markbad()` reads a full page, changes one OOB byte, then calls `nfc_write_page()`; this reprograms the full page rather than using the dedicated `nfc_write_oob()` helper. The correct replacement strategy must respect the device's bad-block-marker convention and per-page program limit.
4. `nfc_write_page()` performs a second raw full-page program after write verification fails. In the 2KiB-page path it then calls `nfc_write_oob()` for 16 bytes using the failed page's OOB buffer but the block's first page address. Its return value is ignored. This recovery path needs redesign, not a local conditional.
5. `_nand_erase_nand()` sends several distinct failure causes to one exit path and marks the current block BAD in RAM for any nonzero result. Write-protect and an already-bad block are not proof of a new media failure.
6. `nand_do_read_ops()` marks a block BAD in RAM after repeated read errors, including ECC uncorrectable errors. A read/ECC failure alone does not prove eraseblock physical failure.
7. The OOB-only branch of `nand_do_write_ops()` does not consistently check the return values of OOB read, buffer preparation, and OOB programming before increasing `ops->oobretlen`.
8. `nand_do_read_ops()` returns positive `1` when corrected ECC is present. Linux MTD callers expect `-EUCLEAN` for corrected bitflips and `-EBADMSG` for uncorrectable ECC. The current positive return is not the MTD ABI contract.

## Required repair design before implementation

- Separate unknown/good/bad-in-RAM from confirmed persistent bad-block state; never report a persistent mark successful before programming and verifying the marker.
- Align marker checks to the eraseblock and follow the exact NAND part's marker-page convention (including first/second/last-page checks where required by its datasheet).
- Do not erase or overwrite existing marker bytes during ordinary OOB writes.
- Do not retry a failed page program by blindly reprogramming the same full page. Preserve the original program error and report marker-program failure independently.
- Classify write-protect, controller timeout, invalid request, already-bad block, ECC read failure, and confirmed erase/program media failure separately.
- Return MTD-compatible ECC status and update corrected/failed statistics exactly once per operation.
- Validate OOB offsets, lengths, page/block boundaries, retlen/oobretlen, and every NFC helper return value.

## Validation gates

1. Review the exact NAND datasheet marker locations and partial-program limits against the board's actual NAND ID.
2. Review MT7620 NFC command/address/status semantics for single-byte OOB programming and readback.
3. Add static/source checks for the repaired control flow and build the kernel/firmware once.
4. Inspect all six MIR3 output images and manifests.
5. Treat hardware NAND read/write/erase and boot tests as a separate gate; a successful build is not hardware proof.

No driver source has been modified by this audit document.
