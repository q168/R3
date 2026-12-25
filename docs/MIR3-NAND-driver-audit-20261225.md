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


## Additional call-chain findings (verified against the exact patch)

9. `nand_block_checkbad()` treats any `nfc_read_oob()` failure as a bad-block marker and caches `BBT_TAG_BAD`. A controller timeout or transient read failure can therefore poison the RAM BBT. It must propagate an I/O error distinctly from a confirmed marker.
10. `nand_block_markbad()` sets the RAM BBT to BAD even when reading the marker page failed and no physical marker could be written. It returns the read error, but the in-memory state is still changed; after reboot that state disappears.
11. The OOB-only write path is more severely incomplete than a missing return check: it invokes `nfc_read_oob()` and `nfc_write_oob()` without checking either result, ignores `nand_write_oob_buf()`'s return value, and sets `ops->oobretlen = ooblen` regardless. It also has a special `ooblen == 8` path that skips the program operation but still reports success/length. This requires redesign and explicit validation of the intended 8-byte special case.
12. `nfc_read_oob()` and `nfc_write_oob()` use `BUG_ON` for caller-supplied offset/length crossing page or block boundaries. MTD requests are external inputs and must be rejected with an error, not crash the kernel.
13. In `nand_write_oob_buf()` and `nand_read_oob_buf()`, the AUTO_OOB loops need careful bounds review: the write helper advances `buf` by one OOB page after processing free regions, while the caller's requested length may span pages. The callers currently do not robustly validate all offsets/lengths against available OOB space and operation boundaries.
14. In `nand_do_read_ops()`, after the second read failure the code marks the block BAD before classifying the error; this includes `-EBADMSG` and other controller/read errors. It then deliberately continues copying data for ECC errors. The final positive return value `1` is not the Linux MTD corrected-bitflip status; it must be `-EUCLEAN`.
15. In `_nand_erase_nand()`, the write-protect and already-bad-block branches converge on `erase_exit`, where the same RAM-BBT BAD update is performed as for a real erase failure. In addition, the update uses `addr` after the loop/failed operation, so its target must be audited against `instr->fail_addr` and the exact failed eraseblock before any replacement is designed.

## Revised implementation order

A safe implementation should first repair API/input validation and status propagation (OOB bounds, read/write/erase error classification), then the marker/BBT state machine, then page-program recovery. Do not implement physical bad-block marking until the exact marker-page policy and NFC program semantics are proven for the detected NAND device. The existing workflow's package build is not a substitute for driver runtime tests.


## First conservative driver-fix pass (2026-12-25)

Committed on the isolated hardening branch; not yet compiled or run on hardware:

- Corrected-read status now returns `-EUCLEAN`, not positive `1`.
- Unknown eraseblocks are scanned at the first, second and last page. The address is aligned to the containing eraseblock before scanning.
- A marker-read/controller error is returned as an I/O error and is not cached as `BBT_TAG_BAD`.
- Explicit `block_markbad` now writes the bad-block marker as a one-byte OOB program on the first two pages, reads it back, and only then caches the block as BAD.
- Page-program verification failure no longer triggers a second full-page program or copies 16 bytes of unrelated OOB data into the block's first page.
- Removed the three unconditional RAM-BBT BAD updates on generic read, write and erase failures. Those paths do not have enough evidence to distinguish media failure from controller, ECC, write-protect or transient errors. Explicit marker handling is now the only path that sets the RAM BBT BAD tag.

Important remaining limitations before this can be called safe:
- The OOB public-operation bounds/BUG_ON paths and AUTO_OOB length accounting still need repair.
- OOB-only writes still contain unchecked helper results and the unexplained 8-byte special case.
- ECC readback failure classification and ECC statistics semantics need further review.
- The physical marker policy must be validated against the exact NAND revision/boot ROM expectations; this change is based on the S34ML01G1 data sheet and must still be tested on the actual router.
- Patch application, compile, six-image build and device read/write/erase tests have not yet been run for this revision.


### OOB path hardening added in the same fix series

- Replaced the multi-page AUTO_OOB write-buffer loop with a one-page bounded mapper. The old loop advanced the OOB pointer beyond the single-page buffer allocation.
- Removed the unexplained `ooblen == 8` skip-write branch.
- OOB-only writes now process one NAND page at a time, preserve existing OOB bytes, reject attempts to overwrite the bad-block marker, program the OOB area, read it back, and only then increment `oobretlen`.
- Combined data/OOB writes are limited to full data pages, preserve the existing OOB contents before overlaying the requested fields, and update `oobretlen` only after the page program succeeds.
- OOB read/write wrappers validate buffers, offsets, and the number of pages against the MTD device size. The write wrapper now uses `FL_WRITING` rather than the previous `FL_READING` state.
- Multi-page OOB reads now apply `ooboffs` only to the first page.
- NFC OOB transfers reject invalid page/offset/length inputs with `-EINVAL` instead of `BUG_ON`.

These are source-level changes only. They have not yet passed the pinned-source patch-application workflow, a kernel compile, or hardware tests.


### Follow-up review corrections

- The marker scan and markbad routines explicitly select the NAND chip before issuing OOB commands. This is necessary for direct MTD `block_isbad` / `block_markbad` callbacks, which do not pass through the normal read/write page loop.
- The RX-buffer workaround path now chunks OOB reads larger than 60 bytes after validating page bounds; it no longer relies on a kernel BUG for this condition.
- RAW and PLACE_OOB page writes use byte-for-byte readback verification rather than comparing caller-supplied ECC bytes against newly generated ECC.
- Program-verification readback I/O errors remain `-EIO`; they are not collapsed into `-EBADMSG`.
- Corrected and uncorrectable ECC events are both accumulated into the MTD `ecc_stats` counters.
- MTD block-markbad accepts any in-range offset and aligns internally to its containing eraseblock, preserving the usual MTD callback contract.

## Current validation status

- Unified-diff hunk counts have been checked against the patch body and are consistent.
- Static source invariants have been checked from the retrieved patch text.
- The pinned OpenWrt `git apply --check` and kernel compile have not yet run. The repository's default branch is `main`, while the MIR3 build workflows currently exist on the MIR3 development branch; the available GitHub connector does not expose a workflow-dispatch action. No firmware build or hardware test is claimed.
