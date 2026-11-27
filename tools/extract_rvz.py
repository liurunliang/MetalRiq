#!/usr/bin/env python3
"""
Extract a Wii DATA partition (sys/boot.bin, sys/bi2.bin, sys/apploader.img,
sys/main.dol, sys/fst.bin, and files/*) from an RVZ image without external tools.
"""
import argparse
import hashlib
import os
import struct
import sys
from pathlib import Path

try:
    import zstandard as zstd
except ImportError:
    zstd = None


class RvzWiiExtractor:
    def __init__(self, rvz_path: Path):
        self.rvz_path = rvz_path
        self.fp = rvz_path.open("rb")
        hdr = self.fp.read(0x234)
        if hdr[0:4] != b"RVZ\x01":
            raise ValueError(f"Unsupported magic: {hdr[0:4]!r}")

        self.disc_type, self.compression, self.comp_level, self.chunk_size = struct.unpack_from(
            ">IIII", hdr, 0x48
        )
        if self.disc_type != 2:
            raise ValueError(f"Expected Wii disc (disc_type=2), got {self.disc_type}")
        if self.chunk_size % 0x8000 != 0:
            raise ValueError(f"Unexpected chunk_size: {self.chunk_size}")
        self.sectors_per_group = self.chunk_size // 0x8000

        self.dhead = hdr[0x58:0xD8]
        self.game_id = self.dhead[0:6].decode("ascii", errors="replace")
        self.title = self.dhead[0x20:0x60].split(b"\x00")[0].decode("utf-8", errors="replace")
        self.is_nkit = hdr[0x124:0x128] == b"NKIT"

        self.n_part, self.part_t_sz, self.part_off = struct.unpack_from(">IIQ", hdr, 0xD8)
        self.n_raw, self.raw_off, self.raw_sz = struct.unpack_from(">IQI", hdr, 0xFC)
        self.n_grp, self.grp_off, self.grp_sz = struct.unpack_from(">IQI", hdr, 0x10C)

        self.fp.seek(self.raw_off)
        self.raw_entries = []
        for _ in range(self.n_raw):
            r_off, r_sz, r_grp, r_ngrp = struct.unpack(">QQII", self.fp.read(24))
            self.raw_entries.append((r_off, r_sz, r_grp, r_ngrp))

        self.fp.seek(self.part_off)
        self.parts = []
        for _ in range(self.n_part):
            p = self.fp.read(self.part_t_sz)
            key = p[:16]
            pd0 = struct.unpack_from(">IIII", p, 16)
            pd1 = struct.unpack_from(">IIII", p, 32)
            self.parts.append((key, pd0, pd1))

        self.fp.seek(self.grp_off)
        self.grp_bytes = self.fp.read(self.grp_sz)
        self._group_cache = {}
        self._zstd_dctx = zstd.ZstdDecompressor() if zstd else None

        # Pick the Wii DATA partition (highest first_sector among partitions, or partition with boot.bin)
        self.data_part_idx = None
        for i, (_, pd0, pd1) in enumerate(self.parts):
            first_bytes = self._read_part_raw(pd0, pd1, 0, 0x20)
            if first_bytes[0x18:0x1C] == b"\x5d\x1c\x9e\xa3" and first_bytes[0:4] == self.game_id[:4].encode("ascii"):
                self.data_part_idx = i
                break
        if self.data_part_idx is None:
            raise RuntimeError("Could not locate Wii DATA partition in RVZ")

        _, self.pd0, self.pd1 = self.parts[self.data_part_idx]
        self.pd0_data_size = self.pd0[1] * 0x7C00

    def _read_group(self, idx: int, n_sectors: int) -> bytes:
        if idx in self._group_cache:
            return self._group_cache[idx]

        raw_off, sz_field, rvz_packed = struct.unpack_from(">III", self.grp_bytes, idx * 12)
        off = raw_off << 2
        compressed = bool(sz_field & 0x80000000)
        sz = sz_field & 0x7FFFFFFF
        expected = n_sectors * 0x7C00

        if sz == 0:
            data = b"\x00" * expected
            self._cache_group(idx, data)
            return data

        self.fp.seek(off)
        buf = self.fp.read(sz)

        # Exception list header at start of group (chunk_size <= 2 MiB -> 1 exception list)
        # In Dolphin WIA/RVZ, exception lists are stored uncompressed before the (possibly compressed) payload
        # when compression != None; for Wii partition data each chunk (min(chunk_size, 2 MiB)) has u16 n_exc.
        n_exc_lists = max(1, self.chunk_size // 0x200000)
        pos = 0
        for _ in range(n_exc_lists):
            n_exc = struct.unpack_from(">H", buf, pos)[0]
            pos += 2 + n_exc * 22
        if pos % 4:
            pos += 4 - (pos % 4)
        payload = buf[pos:]

        if compressed:
            if self.compression == 5:
                if self._zstd_dctx is None:
                    raise RuntimeError("zstandard module required to decompress Zstd RVZ")
                target_len = rvz_packed if rvz_packed else expected
                payload = self._zstd_dctx.decompress(payload, max_output_size=target_len)
            else:
                raise NotImplementedError(f"Unsupported RVZ compression type: {self.compression}")

        if rvz_packed == 0:
            if len(payload) < expected:
                payload = payload + b"\x00" * (expected - len(payload))
            data = payload[:expected]
        else:
            if len(payload) != rvz_packed:
                raise ValueError(
                    f"Group {idx}: payload len {len(payload)} != rvz_packed {rvz_packed}"
                )
            out = bytearray()
            p = 0
            while p < rvz_packed and len(out) < expected:
                val = struct.unpack_from(">I", payload, p)[0]
                p += 4
                if val & 0x80000000:
                    junk_len = val & 0x7FFFFFFF
                    p += 68  # 17 x u32 LFG seed
                    out.extend(b"\x00" * junk_len)
                else:
                    lit_len = val
                    out.extend(payload[p : p + lit_len])
                    p += lit_len
                    if p % 4:
                        p += 4 - (p % 4)
            if p != rvz_packed or len(out) != expected:
                raise ValueError(
                    f"Group {idx}: unpacked {len(out)}/{expected} bytes, consumed {p}/{rvz_packed}"
                )
            data = bytes(out)

        self._cache_group(idx, data)
        return data

    def _cache_group(self, idx: int, data: bytes):
        if len(self._group_cache) >= 32:
            self._group_cache.clear()
        self._group_cache[idx] = data

    def _read_part_raw(self, pd0, pd1, offset: int, length: int) -> bytes:
        pd0_bytes = pd0[1] * 0x7C00
        grp_bytes_len = self.sectors_per_group * 0x7C00
        out = bytearray()
        cur = offset
        end = offset + length
        while cur < end:
            if cur < pd0_bytes:
                g_local, in_g = divmod(cur, grp_bytes_len)
                n_sec = min(self.sectors_per_group, pd0[1] - g_local * self.sectors_per_group)
                g_data = self._read_group(pd0[2] + g_local, n_sec)
            else:
                rel = cur - pd0_bytes
                g_local, in_g = divmod(rel, grp_bytes_len)
                n_sec = min(self.sectors_per_group, pd1[1] - g_local * self.sectors_per_group)
                g_data = self._read_group(pd1[2] + g_local, n_sec)
            take = min(end - cur, len(g_data) - in_g)
            out.extend(g_data[in_g : in_g + take])
            cur += take
        return bytes(out)

    def _read_raw_group(self, idx: int, expected: int) -> bytes:
        raw_off, sz_field, rvz_packed = struct.unpack_from(">III", self.grp_bytes, idx * 12)
        off = raw_off << 2
        compressed = bool(sz_field & 0x80000000)
        sz = sz_field & 0x7FFFFFFF
        if sz == 0:
            return b"\x00" * expected
        self.fp.seek(off)
        payload = self.fp.read(sz)
        if compressed:
            if self.compression == 5:
                if self._zstd_dctx is None:
                    raise RuntimeError("zstandard module required to decompress Zstd RVZ")
                target_len = rvz_packed if rvz_packed else expected
                payload = self._zstd_dctx.decompress(payload, max_output_size=target_len)
            else:
                raise NotImplementedError(f"Unsupported RVZ compression type: {self.compression}")
        if rvz_packed == 0:
            return (payload + b"\x00" * expected)[:expected]
        out = bytearray()
        p = 0
        while p < len(payload) and len(out) < expected:
            val = struct.unpack_from(">I", payload, p)[0]
            p += 4
            if val & 0x80000000:
                p += 68
                out.extend(b"\x00" * (val & 0x7FFFFFFF))
            else:
                out.extend(payload[p : p + val])
                p += val
                if p % 4:
                    p += 4 - (p % 4)
        return bytes(out[:expected])

    def read_raw_disc(self, disc_offset: int, length: int) -> bytes:
        out = bytearray()
        cur = disc_offset
        end = disc_offset + length
        while cur < end:
            if cur < 0x80:
                take = min(end, 0x80) - cur
                out.extend(self.dhead[cur : cur + take])
                cur += take
                continue
            matched = False
            for r_off, r_sz, r_grp, r_ngrp in self.raw_entries:
                if r_off <= cur < r_off + r_sz:
                    rel = cur - r_off
                    g_local, in_g = divmod(rel, self.chunk_size)
                    g_expected = min(self.chunk_size, r_sz - g_local * self.chunk_size)
                    g_data = self._read_raw_group(r_grp + g_local, g_expected)
                    take = min(end - cur, len(g_data) - in_g)
                    out.extend(g_data[in_g : in_g + take])
                    cur += take
                    matched = True
                    break
            if not matched:
                out.append(0)
                cur += 1
        return bytes(out)

    def read_data(self, offset: int, length: int) -> bytes:
        return self._read_part_raw(self.pd0, self.pd1, offset, length)

    def extract(self, out_dir: Path):
        sys_dir = out_dir / "sys"
        disc_dir = out_dir / "disc"
        files_dir = out_dir / "files"
        sys_dir.mkdir(parents=True, exist_ok=True)
        disc_dir.mkdir(parents=True, exist_ok=True)
        files_dir.mkdir(parents=True, exist_ok=True)

        # 0. Wii unencrypted disc header, region data, and DATA partition metadata (ticket/tmd/cert/h3)
        unenc_hdr = bytearray(self.read_raw_disc(0x0, 0x100))
        if self.is_nkit:
            unenc_hdr[0x60:0x62] = b"\x00\x00"
        (disc_dir / "header.bin").write_bytes(bytes(unenc_hdr))
        (disc_dir / "region.bin").write_bytes(self.read_raw_disc(0x4E000, 0x20))

        # Locate DATA partition unencrypted header (starts 0x20000 bytes before pd0 first_sector * 0x8000)
        part_hdr_off = (self.pd0[0] * 0x8000) - 0x20000
        part_hdr = self.read_raw_disc(part_hdr_off, 0x20000)
        ticket = part_hdr[0x000:0x2A4]
        tmd_sz = struct.unpack_from(">I", part_hdr, 0x2A4)[0]
        tmd_off = struct.unpack_from(">I", part_hdr, 0x2A8)[0] << 2
        cert_sz = struct.unpack_from(">I", part_hdr, 0x2AC)[0]
        cert_off = struct.unpack_from(">I", part_hdr, 0x2B0)[0] << 2
        h3_off = struct.unpack_from(">I", part_hdr, 0x2B4)[0] << 2
        (out_dir / "ticket.bin").write_bytes(ticket)
        (out_dir / "tmd.bin").write_bytes(part_hdr[tmd_off : tmd_off + tmd_sz])
        (out_dir / "cert.bin").write_bytes(part_hdr[cert_off : cert_off + cert_sz])
        if h3_off and h3_off + 0x18000 <= len(part_hdr):
            (out_dir / "h3.bin").write_bytes(part_hdr[h3_off : h3_off + 0x18000])

        # 1. sys/boot.bin (0x0000..0x0440) and sys/bi2.bin (0x0440..0x2440)
        boot = bytearray(self.read_data(0, 0x440))
        if self.is_nkit:
            boot[0x200:0x21C] = b"\x00" * 0x1C
        bi2 = self.read_data(0x440, 0x2000)
        (sys_dir / "boot.bin").write_bytes(bytes(boot))
        (sys_dir / "bi2.bin").write_bytes(bi2)

        # 2. sys/apploader.img (at 0x2440)
        app_hdr = self.read_data(0x2440, 0x20)
        app_sz, app_trailer = struct.unpack_from(">II", app_hdr, 0x14)
        apploader = self.read_data(0x2440, 0x20 + app_sz + app_trailer)
        (sys_dir / "apploader.img").write_bytes(apploader)

        # 3. sys/main.dol
        dol_off = struct.unpack_from(">I", boot, 0x420)[0] << 2
        dol_hdr = self.read_data(dol_off, 0x100)
        sec_offs = struct.unpack_from(">18I", dol_hdr, 0x00)
        sec_sizes = struct.unpack_from(">18I", dol_hdr, 0x90)
        dol_end = 0x100
        for o, s in zip(sec_offs, sec_sizes):
            if s:
                dol_end = max(dol_end, o + s)
        dol_data = self.read_data(dol_off, dol_end)
        (sys_dir / "main.dol").write_bytes(dol_data)
        dol_sha1 = hashlib.sha1(dol_data).hexdigest()

        # 4. sys/fst.bin
        fst_off = struct.unpack_from(">I", boot, 0x424)[0] << 2
        fst_sz = struct.unpack_from(">I", boot, 0x428)[0] << 2
        fst = self.read_data(fst_off, fst_sz)
        (sys_dir / "fst.bin").write_bytes(fst)

        # 5. files/*
        root_entries = struct.unpack_from(">I", fst, 8)[0]
        str_table_off = root_entries * 12
        stack = [(root_entries, files_dir)]
        file_count = 0
        total_bytes = 0
        bad_magics = []

        for idx in range(1, root_entries):
            while stack and idx >= stack[-1][0]:
                stack.pop()
            flags_name, offset_or_parent, length_or_next = struct.unpack_from(">III", fst, idx * 12)
            is_dir = (flags_name >> 24) & 1
            name_off = flags_name & 0x00FFFFFF
            end_null = fst.index(b"\x00", str_table_off + name_off)
            name = fst[str_table_off + name_off : end_null].decode("shift_jis")
            parent_dir = stack[-1][1]
            target = parent_dir / name
            if is_dir:
                target.mkdir(parents=True, exist_ok=True)
                stack.append((length_or_next, target))
            else:
                file_off = offset_or_parent << 2
                file_len = length_or_next
                # Stream large files in 1 MiB chunks
                with target.open("wb") as out_fp:
                    rem = file_len
                    pos = file_off
                    first_chunk = b""
                    while rem > 0:
                        chunk_len = min(rem, 1024 * 1024)
                        chunk = self.read_data(pos, chunk_len)
                        if not first_chunk:
                            first_chunk = chunk[:16]
                        out_fp.write(chunk)
                        pos += chunk_len
                        rem -= chunk_len
                # Sanity check well-known magics
                suffix = target.suffix.lower()
                if suffix == ".szs" and not first_chunk.startswith(b"Yaz0"):
                    bad_magics.append((str(target), first_chunk[:8]))
                elif suffix == ".brsar" and not first_chunk.startswith(b"RSAR"):
                    bad_magics.append((str(target), first_chunk[:8]))
                elif suffix == ".arc" and not first_chunk.startswith(b"U\xaa8-"):
                    bad_magics.append((str(target), first_chunk[:8]))
                elif suffix == ".tpl" and not first_chunk.startswith(b"\x00\x20\xaf\x30"):
                    bad_magics.append((str(target), first_chunk[:8]))
                file_count += 1
                total_bytes += file_len

        print(f"Extracted {self.game_id} ({self.title}) -> {out_dir}")
        print(f"  sys/main.dol      : {len(dol_data)} bytes (SHA-1: {dol_sha1})")
        print(f"  sys/apploader.img : {len(apploader)} bytes")
        print(f"  sys/fst.bin       : {len(fst)} bytes ({root_entries} entries)")
        print(f"  files/            : {file_count} files ({total_bytes / 1024 / 1024:.2f} MiB)")
        if bad_magics:
            print(f"  WARNING: {len(bad_magics)} files with unexpected magic:", bad_magics[:5])
            sys.exit(1)
        else:
            print("  Magic validation  : ALL .szs/.brsar/.arc/.tpl headers verified OK!")


def main():
    parser = argparse.ArgumentParser(description="Extract Wii DATA partition from RVZ")
    parser.add_argument("rvz", type=Path, help="Input .rvz file")
    parser.add_argument("output", type=Path, help="Output directory (will contain sys/ and files/)")
    args = parser.parse_args()
    extractor = RvzWiiExtractor(args.rvz)
    extractor.extract(args.output)


if __name__ == "__main__":
    main()
