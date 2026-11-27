#!/usr/bin/env python3
"""
Rhythm Heaven Fever (SOMJ01 / みんなのリズム天国) Save File Unlocker (Riq.dat)

Verified directly against SOMJ01 main.dol (CSaveData @ 0x8007757C..0x80078C58
and NAND loader/checksum @ 0x80084414..0x80085C98):
  - Total size: 2592 bytes (0xA20)
  - 4 save slots x 640 bytes (0x280) at 0x000..0x9FF
  - Footer (32 bytes) at 0xA00..0xA1F:
      0xA00..0xA03: big-endian CRC32 (IEEE 802.3 / zlib.crc32) of bytes 0x000..0x9FF
      0xA04..0xA07: big-endian CRC32 of sibling banner.bin
  - Per-slot offsets (640 bytes):
      [0]       : Mii/Guest slot status (0xFF = empty, 0..5 = Guest A..F, 99 = Mii)
      [9]       : Unlocked column count (0..10; 10 = all 10 columns + post-credits scroll)
      [10]      : Last selected GameSelect cursor (5..54)
      [11..60]  : 50 single-player stages (0=hidden, 1=?, 2=NEW, 3=OK, 4=Medal, 5=Perfect)
      [61]      : Bottom menu row unlocked flag (0/1)
      [166..170]: Perfect campaign state
      [171..220]: 50-byte shuffled Perfect campaign order (0..49)
      [224..231]: 8 two-player (2P) stages (0=locked, 1=pending, 2=NEW, 3=OK, 4=2P Medal)
      [592..595]: One-time cutscene/menu flags
"""

from __future__ import annotations

import argparse
import os
import shutil
import struct
import sys
import zlib
from pathlib import Path

SAVE_SIZE = 0xA20       # 2592 bytes
DATA_SIZE = 0xA00       # 2560 bytes (4 * 640)
SLOT_SIZE = 0x280       # 640 bytes
NUM_SLOTS = 4
NUM_1P_STAGES = 50
NUM_2P_STAGES = 8

OFF_SLOT_STATUS = 0
OFF_CLEAR_COLUMNS = 9
OFF_CURSOR = 10
OFF_1P_STAGES = 11
OFF_BOTTOM_MENU = 61
OFF_PENDING_RESULT = 162
OFF_PERFECT_ACTIVE = 166
OFF_PERFECT_CUR = 167
OFF_PERFECT_NEXT = 168
OFF_PERFECT_TRIES = 169
OFF_PERFECT_COUNTDOWN = 170
OFF_PERFECT_ORDER = 171
OFF_2P_STAGES = 224
OFF_INTRO_FLAG = 592

MODE_TARGETS = {
    # All 50 1P stages + all 8 2P stages unlocked & playable (state 3 = OK, 0 Medals, 0 Perfects).
    # State 3 is required instead of state 2 so out-of-order play / Remix clears never trigger
    # linear column re-locking or Remix 10 out-of-bounds stage writes, and unlocks all bottom menus.
    "stages": (3, 3),
    # All 50 1P Superb Medals + 8 2P Medals (unlocks all Toys, 1P/2P Endless, and GBA Extra games;
    # Perfect Campaigns remain available to play).
    "medals": (4, 4),
    # 100% completion: 50 Perfects + 8 2P Medals (also unlocks all 88 Cafe music tracks & readings).
    "perfect": (5, 4),
}

TITLE_DATA_REL = Path("Wii/title/00010000/534f4d4a/data")
BACKUP_NAME = "Riq.dat.orig.bak"


def crc32_u32(buf: bytes | bytearray) -> int:
    return zlib.crc32(buf) & 0xFFFFFFFF


def resolve_paths(user_dir: Path, save_override: Path | None) -> tuple[Path, Path, Path]:
    if save_override is not None:
        save_path = save_override
        data_dir = save_path.parent
    else:
        data_dir = user_dir / TITLE_DATA_REL
        save_path = data_dir / "Riq.dat"
    banner_path = data_dir / "banner.bin"
    backup_path = data_dir / BACKUP_NAME
    return save_path, banner_path, backup_path


def inspect_slot(buf: bytes | bytearray, slot_idx: int) -> dict[str, int | bool]:
    base = slot_idx * SLOT_SIZE
    status = buf[base + OFF_SLOT_STATUS]
    active = status != 0xFF
    stages_1p = buf[base + OFF_1P_STAGES : base + OFF_1P_STAGES + NUM_1P_STAGES]
    stages_2p = buf[base + OFF_2P_STAGES : base + OFF_2P_STAGES + NUM_2P_STAGES]
    return {
        "slot": slot_idx + 1,
        "active": active,
        "mii_status": status,
        "columns": buf[base + OFF_CLEAR_COLUMNS],
        "bottom_menu": buf[base + OFF_BOTTOM_MENU],
        "playable_1p": sum(1 for v in stages_1p if v >= 2),
        "cleared_1p": sum(1 for v in stages_1p if v >= 3),
        "medals_1p": sum(1 for v in stages_1p if v >= 4),
        "perfects_1p": sum(1 for v in stages_1p if v >= 5),
        "playable_2p": sum(1 for v in stages_2p if v >= 2),
        "medals_2p": sum(1 for v in stages_2p if v >= 4),
    }


def print_status(save_path: Path, banner_path: Path, backup_path: Path) -> int:
    if not save_path.is_file():
        print(f"Save file not found: {save_path}")
        return 1
    raw = save_path.read_bytes()
    if len(raw) != SAVE_SIZE:
        print(f"Invalid Riq.dat size: {len(raw)} bytes (expected {SAVE_SIZE})")
        return 1

    stored_save_crc, stored_banner_crc = struct.unpack(">II", raw[DATA_SIZE : DATA_SIZE + 8])
    calc_save_crc = crc32_u32(raw[:DATA_SIZE])
    save_ok = stored_save_crc == calc_save_crc

    banner_status = "banner.bin missing"
    if banner_path.is_file():
        calc_banner_crc = crc32_u32(banner_path.read_bytes())
        banner_ok = stored_banner_crc == calc_banner_crc
        banner_status = (
            f"0x{stored_banner_crc:08x} "
            f"({'OK' if banner_ok else f'MISMATCH, banner=0x{calc_banner_crc:08x}'})"
        )

    print(f"Save file : {save_path}")
    print(f"Save CRC32: 0x{stored_save_crc:08x} ({'OK' if save_ok else f'MISMATCH, calc=0x{calc_save_crc:08x}'})")
    print(f"Banner CRC: {banner_status}")
    print(f"Backup    : {backup_path if backup_path.is_file() else '(none yet)'}")
    for i in range(NUM_SLOTS):
        info = inspect_slot(raw, i)
        if not info["active"]:
            print(f"  Slot {info['slot']}: [Empty]")
        else:
            kind = "Mii" if info["mii_status"] == 99 else f"Guest #{info['mii_status'] + 1}"
            print(
                f"  Slot {info['slot']} ({kind}): "
                f"1P playable {info['playable_1p']}/50 (OK {info['cleared_1p']}, "
                f"Medals {info['medals_1p']}, Perfect {info['perfects_1p']}) | "
                f"2P playable {info['playable_2p']}/8 (Medals {info['medals_2p']}) | "
                f"cols={info['columns']} bottom={info['bottom_menu']}"
            )
    return 0


def unlock_slot_in_place(buf: bytearray, slot_idx: int, mode: str) -> None:
    target_1p, target_2p = MODE_TARGETS[mode]
    base = slot_idx * SLOT_SIZE

    if buf[base + OFF_SLOT_STATUS] == 0xFF:
        # Activate empty slot as built-in Guest A (works with no Wii Mii database).
        buf[base + OFF_SLOT_STATUS] = 0
        buf[base + 1 : base + 9] = b"\x00" * 8
        buf[base + OFF_CURSOR] = 5
        buf[base + OFF_PENDING_RESULT : base + OFF_PENDING_RESULT + 4] = b"\x00" * 4
        buf[base + OFF_INTRO_FLAG] = 1
        # Ensure shuffled Perfect order contains a valid 0..49 permutation.
        order = buf[base + OFF_PERFECT_ORDER : base + OFF_PERFECT_ORDER + NUM_1P_STAGES]
        if sorted(order) != list(range(NUM_1P_STAGES)):
            buf[base + OFF_PERFECT_ORDER : base + OFF_PERFECT_ORDER + NUM_1P_STAGES] = bytes(
                range(NUM_1P_STAGES)
            )

    if buf[base + OFF_CLEAR_COLUMNS] < 10:
        buf[base + OFF_CLEAR_COLUMNS] = 10

    cursor = buf[base + OFF_CURSOR]
    if cursor < 5 or cursor >= 55:
        buf[base + OFF_CURSOR] = 5

    for i in range(NUM_1P_STAGES):
        off = base + OFF_1P_STAGES + i
        if buf[off] < target_1p:
            buf[off] = target_1p

    buf[base + OFF_BOTTOM_MENU] = 1

    for i in range(NUM_2P_STAGES):
        off = base + OFF_2P_STAGES + i
        if buf[off] < target_2p:
            buf[off] = target_2p

    if target_1p >= 5:
        # Clear any pending Perfect Campaign once all 50 stages are already Perfect.
        buf[base + OFF_PERFECT_ACTIVE] = 0
        buf[base + OFF_PERFECT_CUR] = 0xFF
        buf[base + OFF_PERFECT_NEXT] = 0xFF
        buf[base + OFF_PERFECT_TRIES] = 0
        buf[base + OFF_PERFECT_COUNTDOWN] = 0


def unlock_save(
    save_path: Path,
    banner_path: Path,
    backup_path: Path,
    mode: str,
    slot_choice: int | None,
    no_backup: bool,
) -> int:
    if not save_path.is_file():
        print(
            f"ERROR: Save file not found at {save_path}\n"
            "Launch the game once to the title screen so it creates banner.bin and Riq.dat.",
            file=sys.stderr,
        )
        return 1

    raw = bytearray(save_path.read_bytes())
    if len(raw) != SAVE_SIZE:
        print(
            f"ERROR: Unexpected Riq.dat size {len(raw)} bytes (expected {SAVE_SIZE}).",
            file=sys.stderr,
        )
        return 1

    # Preserve original pre-unlock backup once so --restore can always revert cleanly.
    if not no_backup and not backup_path.exists():
        shutil.copy2(save_path, backup_path)
        print(f"Created original backup: {backup_path}")

    if slot_choice is not None:
        target_slots = [slot_choice]
    else:
        target_slots = [i for i in range(NUM_SLOTS) if raw[i * SLOT_SIZE + OFF_SLOT_STATUS] != 0xFF]
        if not target_slots:
            target_slots = [0]

    for idx in target_slots:
        unlock_slot_in_place(raw, idx, mode)

    if banner_path.is_file():
        banner_crc = crc32_u32(banner_path.read_bytes())
        struct.pack_into(">I", raw, DATA_SIZE + 4, banner_crc)

    save_crc = crc32_u32(raw[:DATA_SIZE])
    struct.pack_into(">I", raw, DATA_SIZE, save_crc)

    tmp_path = save_path.with_suffix(".dat.tmp")
    tmp_path.write_bytes(raw)
    os.replace(tmp_path, save_path)

    print(f"Unlocked slot(s) {[i + 1 for i in target_slots]} in mode '{mode}'.")
    return print_status(save_path, banner_path, backup_path)


def restore_save(save_path: Path, banner_path: Path, backup_path: Path) -> int:
    if not backup_path.is_file():
        print(f"ERROR: Backup file not found: {backup_path}", file=sys.stderr)
        return 1
    raw = bytearray(backup_path.read_bytes())
    if len(raw) != SAVE_SIZE:
        print(f"ERROR: Backup file has invalid size {len(raw)} bytes.", file=sys.stderr)
        return 1
    if banner_path.is_file():
        struct.pack_into(">I", raw, DATA_SIZE + 4, crc32_u32(banner_path.read_bytes()))
    struct.pack_into(">I", raw, DATA_SIZE, crc32_u32(raw[:DATA_SIZE]))
    tmp_path = save_path.with_suffix(".dat.tmp")
    tmp_path.write_bytes(raw)
    os.replace(tmp_path, save_path)
    print(f"Restored original save from: {backup_path}")
    return print_status(save_path, banner_path, backup_path)


def main() -> int:
    repo_root = Path(__file__).resolve().parent.parent
    parser = argparse.ArgumentParser(
        description="Unlock all stages in Rhythm Heaven Fever (SOMJ01) Riq.dat save file."
    )
    parser.add_argument(
        "--user-dir",
        type=Path,
        default=repo_root / "build" / "user-dir",
        help="ModernGekko / Dolphin user directory (default: build/user-dir)",
    )
    parser.add_argument(
        "--save",
        type=Path,
        default=None,
        help="Explicit path to Riq.dat (overrides --user-dir)",
    )
    parser.add_argument(
        "--mode",
        choices=("stages", "medals", "perfect"),
        default="stages",
        help="Unlock level: stages (50 1P + 8 2P playable, no medals/perfects), medals (all medals), perfect (100%%)",
    )
    parser.add_argument(
        "--slot",
        type=int,
        choices=(1, 2, 3, 4),
        default=None,
        help="Specific save slot 1..4 to unlock (default: all active slots, or slot 1 if all empty)",
    )
    parser.add_argument("--status", action="store_true", help="Inspect save file without modifying it")
    parser.add_argument("--restore", action="store_true", help="Restore Riq.dat from Riq.dat.orig.bak")
    parser.add_argument("--no-backup", action="store_true", help="Do not create Riq.dat.orig.bak")
    args = parser.parse_args()

    save_path, banner_path, backup_path = resolve_paths(args.user_dir, args.save)
    if args.status:
        return print_status(save_path, banner_path, backup_path)
    if args.restore:
        return restore_save(save_path, banner_path, backup_path)

    slot_idx = (args.slot - 1) if args.slot is not None else None
    return unlock_save(save_path, banner_path, backup_path, args.mode, slot_idx, args.no_backup)


if __name__ == "__main__":
    raise SystemExit(main())
