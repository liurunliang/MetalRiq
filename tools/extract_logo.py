#!/usr/bin/env python3
"""
Extract and compose local SOMJ01 app icons, localized app display name (from
opening.bnr IMET / sys/boot.bin), tvOS parallax layers, static Top Shelf
banners, and 16:9 full-screen Top Shelf hero artwork directly from a user's
local extracted Wii disc dump (or fall back to clean-room MetalRiq placeholder
assets when no dump is present / --placeholder is set).

Uses only Python stdlib + macOS system frameworks (CoreGraphics / ImageIO).
Generated copyrighted outputs must stay under build/ (gitignored).
"""

import argparse
import ctypes
import hashlib
import json
import math
import plistlib
import shutil
import struct
import sys
import zlib
from pathlib import Path
from typing import Optional

DEFAULT_DISPLAY_NAME = "MetalRiq"
DEFAULT_SUBTITLE = "SOMJ01 · Native Metal"


# ==============================================================================
# Wii Container & Texture Decoders (Yaz0, Wii LZ77, U8, TPL, BRLYT, BRLAN)
# ==============================================================================

def decompress_yaz0(data: bytes) -> bytes:
    if data[:4] != b"Yaz0":
        raise ValueError(f"Expected Yaz0 header, got {data[:4]!r}")
    uncomp_size = struct.unpack_from(">I", data, 4)[0]
    src = 16
    out = bytearray()
    valid_bits = 0
    code_byte = 0
    n_data = len(data)
    while len(out) < uncomp_size and src < n_data:
        if valid_bits == 0:
            code_byte = data[src]
            src += 1
            valid_bits = 8
        if code_byte & 0x80:
            out.append(data[src])
            src += 1
        else:
            b1 = data[src]
            b2 = data[src + 1]
            src += 2
            dist = ((b1 & 0x0F) << 8) | b2
            copy_src = len(out) - (dist + 1)
            length = b1 >> 4
            if length == 0:
                length = data[src] + 0x12
                src += 1
            else:
                length += 2
            for _ in range(length):
                out.append(out[copy_src])
                copy_src += 1
        code_byte = (code_byte << 1) & 0xFF
        valid_bits -= 1
    return bytes(out)


def decompress_lz77_wii(data: bytes) -> bytes:
    off = 4 if data[:4] == b"LZ77" else 0
    tag = data[off]
    uncomp_size = data[off + 1] | (data[off + 2] << 8) | (data[off + 3] << 16)
    src = off + 4
    if tag == 0x11 and uncomp_size == 0:
        uncomp_size = struct.unpack_from("<I", data, src)[0]
        src += 4
    out = bytearray()
    n_data = len(data)
    if tag == 0x10:
        while len(out) < uncomp_size and src < n_data:
            flags = data[src]
            src += 1
            for bit in range(7, -1, -1):
                if len(out) >= uncomp_size or src >= n_data:
                    break
                if flags & (1 << bit):
                    b1, b2 = data[src], data[src + 1]
                    src += 2
                    length = (b1 >> 4) + 3
                    disp = (((b1 & 0x0F) << 8) | b2) + 1
                    for _ in range(length):
                        out.append(out[-disp])
                else:
                    out.append(data[src])
                    src += 1
        return bytes(out)
    if tag == 0x11:
        while len(out) < uncomp_size and src < n_data:
            flags = data[src]
            src += 1
            for bit in range(7, -1, -1):
                if len(out) >= uncomp_size or src >= n_data:
                    break
                if flags & (1 << bit):
                    b1 = data[src]
                    src += 1
                    ind = b1 >> 4
                    if ind == 0:
                        b2, b3 = data[src], data[src + 1]
                        src += 2
                        length = (((b1 & 0x0F) << 4) | (b2 >> 4)) + 0x11
                        disp = (((b2 & 0x0F) << 8) | b3) + 1
                    elif ind == 1:
                        b2, b3, b4 = data[src], data[src + 1], data[src + 2]
                        src += 3
                        length = (((b1 & 0x0F) << 12) | (b2 << 4) | (b3 >> 4)) + 0x111
                        disp = (((b3 & 0x0F) << 8) | b4) + 1
                    else:
                        b2 = data[src]
                        src += 1
                        length = ind + 1
                        disp = (((b1 & 0x0F) << 8) | b2) + 1
                    for _ in range(length):
                        out.append(out[-disp])
                else:
                    out.append(data[src])
                    src += 1
        return bytes(out)
    raise ValueError(f"Unsupported Wii LZ tag: {hex(tag)}")


def unwrap_wii_container(data: bytes) -> bytes:
    while True:
        if data[:4] == b"Yaz0":
            data = decompress_yaz0(data)
            continue
        if data[:4] == b"IMD5":
            data = data[0x20:]
            continue
        if len(data) > 0x600 and data[0x40:0x44] == b"IMET":
            u8_pos = data.find(b"U\xaa8-", 0x40)
            if u8_pos != -1:
                data = data[u8_pos:]
                continue
        if data[:4] == b"LZ77":
            data = decompress_lz77_wii(data)
            continue
        break
    return data


def parse_u8(data: bytes) -> dict[str, bytes]:
    if data[:4] != b"U\xaa8-":
        raise ValueError(f"Not a U8 archive: {data[:8]!r}")
    root_off, _, _ = struct.unpack_from(">III", data, 4)
    _, _, total_nodes = struct.unpack_from(">III", data, root_off)
    str_off = root_off + total_nodes * 12

    def read_str(rel: int) -> str:
        end = data.index(b"\x00", str_off + rel)
        return data[str_off + rel : end].decode("utf-8", errors="replace")

    files: dict[str, bytes] = {}
    dir_stack: list[tuple[int, str]] = []
    for i in range(1, total_nodes):
        while dir_stack and i >= dir_stack[-1][0]:
            dir_stack.pop()
        type_and_name, v1, v2 = struct.unpack_from(">III", data, root_off + i * 12)
        ntype = type_and_name >> 24
        name = read_str(type_and_name & 0xFFFFFF)
        prefix = "/".join(d[1] for d in dir_stack)
        full = f"{prefix}/{name}" if prefix else name
        if ntype == 1:
            dir_stack.append((v2, name))
        else:
            files[full] = data[v1 : v1 + v2]
    return files


def decode_tpl_first(data: bytes) -> tuple[int, int, int, bytes]:
    """Decode first image in a Wii TPL file. Returns (width, height, fmt, rgba_bytes)."""
    magic, num_imgs, tbl_off = struct.unpack_from(">III", data, 0)
    if magic != 0x0020AF30 or num_imgs < 1:
        raise ValueError(f"Invalid TPL header: magic={hex(magic)} count={num_imgs}")
    img_hdr_off, _ = struct.unpack_from(">II", data, tbl_off)
    h, w, fmt, img_off = struct.unpack_from(">HHII", data, img_hdr_off)
    rgba = bytearray(w * h * 4)
    pos = img_off

    if fmt == 0:  # I4 (8x8 blocks) -> store intensity in alpha (white RGB) for clean tinting/masking
        for by in range(0, h, 8):
            for bx in range(0, w, 8):
                for ty in range(8):
                    y = by + ty
                    row_ok = y < h
                    row_base = y * w * 4
                    for tx in range(0, 8, 2):
                        byte = data[pos]
                        pos += 1
                        if not row_ok:
                            continue
                        x0 = bx + tx
                        if x0 < w:
                            idx = row_base + x0 * 4
                            v0 = ((byte >> 4) & 0xF) * 17
                            rgba[idx] = 255
                            rgba[idx + 1] = 255
                            rgba[idx + 2] = 255
                            rgba[idx + 3] = v0
                        x1 = x0 + 1
                        if x1 < w:
                            idx = row_base + x1 * 4
                            v1 = (byte & 0xF) * 17
                            rgba[idx] = 255
                            rgba[idx + 1] = 255
                            rgba[idx + 2] = 255
                            rgba[idx + 3] = v1
    elif fmt == 6:  # RGBA8 (4x4 blocks: 32B AR + 32B GB)
        for by in range(0, h, 4):
            for bx in range(0, w, 4):
                ar = data[pos : pos + 32]
                gb = data[pos + 32 : pos + 64]
                pos += 64
                for i in range(16):
                    ty, tx = divmod(i, 4)
                    y = by + ty
                    x = bx + tx
                    if x < w and y < h:
                        idx = (y * w + x) * 4
                        rgba[idx] = ar[i * 2 + 1]
                        rgba[idx + 1] = gb[i * 2]
                        rgba[idx + 2] = gb[i * 2 + 1]
                        rgba[idx + 3] = ar[i * 2]
    else:
        raise ValueError(f"Unsupported TPL format for logo extraction: {fmt}")

    return w, h, fmt, bytes(rgba)


def tint_alpha_mask(w: int, h: int, white_alpha_rgba: bytes, rgb: tuple[int, int, int]) -> bytes:
    """Apply solid RGB color to a (255,255,255,A) RGBA buffer."""
    r, g, b = rgb
    out = bytearray(white_alpha_rgba)
    n = w * h
    out[0 : n * 4 : 4] = bytes([r]) * n
    out[1 : n * 4 : 4] = bytes([g]) * n
    out[2 : n * 4 : 4] = bytes([b]) * n
    return bytes(out)


def mirror_quarter_effect(w: int, h: int, quad_rgba: bytes) -> tuple[int, int, bytes]:
    """Mirror a top-left quarter-circle Wii effect texture into a full seamless 2w x 2h circle."""
    fw, fh = w * 2, h * 2
    out = bytearray(fw * fh * 4)
    row_bytes = w * 4
    for y in range(h):
        src_row = quad_rgba[y * row_bytes : (y + 1) * row_bytes]
        # Reverse pixels horizontally for right half
        rev_row = bytearray(row_bytes)
        for x in range(w):
            si = (w - 1 - x) * 4
            di = x * 4
            rev_row[di : di + 4] = src_row[si : si + 4]
        full_row = src_row + bytes(rev_row)
        # Top half & mirrored bottom half
        out[y * fw * 4 : (y + 1) * fw * 4] = full_row
        by = fh - 1 - y
        out[by * fw * 4 : (by + 1) * fw * 4] = full_row
    return fw, fh, bytes(out)


def parse_brlyt_materials_and_panes(data: bytes):
    """Parse Wii BRLYT materials (fore/back colors) and pic1 panes (positions/sizes/materials)."""
    assert data[:4] == b"RLYT"
    _, _, _, hdr_size, num_sec = struct.unpack_from(">HHIHH", data, 4)
    off = hdr_size
    materials: dict[str, dict] = {}
    mat_list: list[dict] = []
    panes: dict[str, dict] = {}
    for _ in range(num_sec):
        magic = data[off : off + 4]
        sec_size = struct.unpack_from(">I", data, off + 4)[0]
        sec = data[off : off + sec_size]
        off += sec_size
        if magic == b"mat1":
            cnt = struct.unpack_from(">H", sec, 8)[0]
            offsets = [struct.unpack_from(">I", sec, 12 + i * 4)[0] for i in range(cnt)]
            for moff in offsets:
                name = sec[moff : moff + 20].split(b"\x00")[0].decode("ascii", errors="replace")
                fore = struct.unpack_from(">hhhh", sec, moff + 20)
                back = struct.unpack_from(">hhhh", sec, moff + 28)
                entry = {"name": name, "fore": fore, "back": back}
                materials[name] = entry
                mat_list.append(entry)
        elif magic == b"pic1":
            name = sec[12:28].split(b"\x00")[0].decode("ascii", errors="replace")
            tx, ty, _ = struct.unpack_from(">fff", sec, 36)
            sx, sy = struct.unpack_from(">ff", sec, 60)
            w, h = struct.unpack_from(">ff", sec, 68)
            mat_idx = struct.unpack_from(">H", sec, 92)[0]
            mat_name = mat_list[mat_idx]["name"] if mat_idx < len(mat_list) else ""
            panes[name] = {
                "x": tx,
                "y": ty,
                "sx": sx,
                "sy": sy,
                "w": w,
                "h": h,
                "mat": mat_name,
            }
    return materials, panes


def parse_brlan_final_values(data: bytes) -> dict[str, dict[tuple[str, int], float]]:
    """Extract final keyframe values per pane from a Wii BRLAN animation."""
    assert data[:4] == b"RLAN"
    _, _, _, hdr_size, num_sec = struct.unpack_from(">HHIHH", data, 4)
    off = hdr_size
    result: dict[str, dict[tuple[str, int], float]] = {}
    for _ in range(num_sec):
        magic = data[off : off + 4]
        sec_size = struct.unpack_from(">I", data, off + 4)[0]
        sec = data[off : off + sec_size]
        off += sec_size
        if magic == b"pai1":
            _, _, _, n_entries, entry_off = struct.unpack_from(">HBxHHI", sec, 8)
            for i in range(n_entries):
                eoff = struct.unpack_from(">I", sec, entry_off + i * 4)[0]
                name = sec[eoff : eoff + 20].split(b"\x00")[0].decode("ascii", errors="replace")
                n_tags = sec[eoff + 20]
                pane_vals = result.setdefault(name, {})
                for t in range(n_tags):
                    toff = struct.unpack_from(">I", sec, eoff + 24 + t * 4)[0]
                    tbase = eoff + toff
                    tmagic = sec[tbase : tbase + 4].decode("ascii", errors="replace")
                    ncurves = sec[tbase + 4]
                    for c in range(ncurves):
                        coff = struct.unpack_from(">I", sec, tbase + 8 + c * 4)[0]
                        cbase = tbase + coff
                        _, target, dtyp, nkf = struct.unpack_from(">BBBxH", sec, cbase)
                        kf_off = struct.unpack_from(">I", sec, cbase + 8)[0]
                        if nkf > 0 and dtyp == 2:
                            _, val, _ = struct.unpack_from(">fff", sec, cbase + kf_off + (nkf - 1) * 12)
                            pane_vals[(tmagic, target)] = val
    return result


# ==============================================================================
# macOS CoreGraphics + ImageIO Native Accelerated Compositor (via ctypes)
# ==============================================================================

class CGPoint(ctypes.Structure):
    _fields_ = [("x", ctypes.c_double), ("y", ctypes.c_double)]


class CGSize(ctypes.Structure):
    _fields_ = [("width", ctypes.c_double), ("height", ctypes.c_double)]


class CGRect(ctypes.Structure):
    _fields_ = [("origin", CGPoint), ("size", CGSize)]


class _CGBridge:
    def __init__(self):
        self.cf = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
        self.cg = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
        self.iio = ctypes.CDLL("/System/Library/Frameworks/ImageIO.framework/ImageIO")

        vp = ctypes.c_void_p
        sz = ctypes.c_size_t
        u32 = ctypes.c_uint32
        dbl = ctypes.c_double

        # CoreFoundation
        self.cf.CFRelease.argtypes = [vp]
        self.cf.CFRelease.restype = None
        self.cf.CFStringCreateWithCString.argtypes = [vp, ctypes.c_char_p, u32]
        self.cf.CFStringCreateWithCString.restype = vp
        self.cf.CFURLCreateFromFileSystemRepresentation.argtypes = [vp, ctypes.c_char_p, ctypes.c_long, ctypes.c_bool]
        self.cf.CFURLCreateFromFileSystemRepresentation.restype = vp

        # CoreGraphics
        self.cg.CGColorSpaceCreateDeviceRGB.argtypes = []
        self.cg.CGColorSpaceCreateDeviceRGB.restype = vp
        self.cg.CGColorSpaceRelease.argtypes = [vp]
        self.cg.CGColorSpaceRelease.restype = None

        self.cg.CGDataProviderCreateWithData.argtypes = [vp, vp, sz, vp]
        self.cg.CGDataProviderCreateWithData.restype = vp
        self.cg.CGDataProviderRelease.argtypes = [vp]
        self.cg.CGDataProviderRelease.restype = None

        self.cg.CGImageCreate.argtypes = [sz, sz, sz, sz, sz, vp, u32, vp, vp, ctypes.c_bool, ctypes.c_int]
        self.cg.CGImageCreate.restype = vp
        self.cg.CGImageRelease.argtypes = [vp]
        self.cg.CGImageRelease.restype = None

        self.cg.CGBitmapContextCreate.argtypes = [vp, sz, sz, sz, sz, vp, u32]
        self.cg.CGBitmapContextCreate.restype = vp
        self.cg.CGBitmapContextCreateImage.argtypes = [vp]
        self.cg.CGBitmapContextCreateImage.restype = vp
        self.cg.CGContextRelease.argtypes = [vp]
        self.cg.CGContextRelease.restype = None

        self.cg.CGContextSaveGState.argtypes = [vp]
        self.cg.CGContextRestoreGState.argtypes = [vp]
        self.cg.CGContextSetInterpolationQuality.argtypes = [vp, ctypes.c_int]
        self.cg.CGContextSetAlpha.argtypes = [vp, dbl]
        self.cg.CGContextSetRGBFillColor.argtypes = [vp, dbl, dbl, dbl, dbl]
        self.cg.CGContextFillRect.argtypes = [vp, CGRect]
        self.cg.CGContextDrawImage.argtypes = [vp, CGRect, vp]
        self.cg.CGContextSetShadowWithColor.argtypes = [vp, CGSize, dbl, vp]
        self.cg.CGColorCreate.argtypes = [vp, ctypes.POINTER(dbl)]
        self.cg.CGColorCreate.restype = vp
        self.cg.CGColorRelease.argtypes = [vp]

        self.cg.CGGradientCreateWithColorComponents.argtypes = [vp, ctypes.POINTER(dbl), ctypes.POINTER(dbl), sz]
        self.cg.CGGradientCreateWithColorComponents.restype = vp
        self.cg.CGGradientRelease.argtypes = [vp]
        self.cg.CGContextDrawLinearGradient.argtypes = [vp, vp, CGPoint, CGPoint, u32]

        self.cg.CGContextBeginPath.argtypes = [vp]
        self.cg.CGContextMoveToPoint.argtypes = [vp, dbl, dbl]
        self.cg.CGContextAddLineToPoint.argtypes = [vp, dbl, dbl]
        self.cg.CGContextClosePath.argtypes = [vp]
        self.cg.CGContextClip.argtypes = [vp]
        self.cg.CGContextFillPath.argtypes = [vp]
        self.cg.CGContextAddEllipseInRect.argtypes = [vp, CGRect]
        self.cg.CGContextEOClip.argtypes = [vp]

        # ImageIO
        self.iio.CGImageDestinationCreateWithURL.argtypes = [vp, vp, sz, vp]
        self.iio.CGImageDestinationCreateWithURL.restype = vp
        self.iio.CGImageDestinationAddImage.argtypes = [vp, vp, vp]
        self.iio.CGImageDestinationFinalize.argtypes = [vp]
        self.iio.CGImageDestinationFinalize.restype = ctypes.c_bool

        self.cs = self.cg.CGColorSpaceCreateDeviceRGB()
        self.kUTTypePNG = self.cf.CFStringCreateWithCString(None, b"public.png", 0x08000100)

    def make_image_from_rgba(self, w: int, h: int, rgba: bytes):
        buf = ctypes.create_string_buffer(rgba, len(rgba))
        provider = self.cg.CGDataProviderCreateWithData(None, buf, len(rgba), None)
        # kCGImageAlphaLast = 3 (straight RGBA)
        img = self.cg.CGImageCreate(w, h, 8, 32, w * 4, self.cs, 3, provider, None, True, 0)
        self.cg.CGDataProviderRelease(provider)
        return img, buf  # keep buf alive while img is used!

    def new_canvas(self, w: int, h: int, opaque: bool = True):
        # kCGImageAlphaNoneSkipLast = 5 (opaque RGBX), kCGImageAlphaPremultipliedLast = 1 (RGBA)
        bitmap_info = 5 if opaque else 1
        buf = (ctypes.c_ubyte * (w * h * 4))()
        ctx = self.cg.CGBitmapContextCreate(buf, w, h, 8, w * 4, self.cs, bitmap_info)
        # kCGInterpolationHigh = 3
        self.cg.CGContextSetInterpolationQuality(ctx, 3)
        return ctx, buf

    def save_png(self, cg_image, path: Path):
        path.parent.mkdir(parents=True, exist_ok=True)
        raw_path = str(path).encode("utf-8")
        url = self.cf.CFURLCreateFromFileSystemRepresentation(None, raw_path, len(raw_path), False)
        dest = self.iio.CGImageDestinationCreateWithURL(url, self.kUTTypePNG, 1, None)
        self.iio.CGImageDestinationAddImage(dest, cg_image, None)
        ok = self.iio.CGImageDestinationFinalize(dest)
        self.cf.CFRelease(dest)
        self.cf.CFRelease(url)
        if not ok:
            raise RuntimeError(f"Failed to encode PNG: {path}")

    def context_to_png_bytes(self, ctx, tmp_path: Path) -> bytes:
        img = self.cg.CGBitmapContextCreateImage(ctx)
        self.save_png(img, tmp_path)
        self.cg.CGImageRelease(img)
        return tmp_path.read_bytes()

    def draw_rect_image(self, ctx, cg_img, x: float, y: float, w: float, h: float, alpha: float = 1.0):
        self.cg.CGContextSaveGState(ctx)
        if alpha < 0.999:
            self.cg.CGContextSetAlpha(ctx, alpha)
        self.cg.CGContextDrawImage(ctx, CGRect(CGPoint(x, y), CGSize(w, h)), cg_img)
        self.cg.CGContextRestoreGState(ctx)

    def draw_centered_image(
        self,
        ctx,
        cg_img,
        cx: float,
        cy: float,
        w: float,
        h: float,
        alpha: float = 1.0,
        shadow_offset: tuple[float, float] = (0.0, 0.0),
        shadow_blur: float = 0.0,
        shadow_alpha: float = 0.0,
    ):
        self.cg.CGContextSaveGState(ctx)
        if alpha < 0.999:
            self.cg.CGContextSetAlpha(ctx, alpha)
        if shadow_alpha > 0.001:
            comps = (ctypes.c_double * 4)(0.0, 0.0, 0.0, shadow_alpha)
            scol = self.cg.CGColorCreate(self.cs, comps)
            self.cg.CGContextSetShadowWithColor(ctx, CGSize(*shadow_offset), shadow_blur, scol)
            self.cg.CGColorRelease(scol)
        self.cg.CGContextDrawImage(ctx, CGRect(CGPoint(cx - w * 0.5, cy - h * 0.5), CGSize(w, h)), cg_img)
        self.cg.CGContextRestoreGState(ctx)

    def fill_linear_gradient(
        self,
        ctx,
        x0: float,
        y0: float,
        x1: float,
        y1: float,
        rgba0: tuple[float, float, float, float],
        rgba1: tuple[float, float, float, float],
        rect: CGRect,
    ):
        self.cg.CGContextSaveGState(ctx)
        self.cg.CGContextBeginPath(ctx)
        self.cg.CGContextMoveToPoint(ctx, rect.origin.x, rect.origin.y)
        self.cg.CGContextAddLineToPoint(ctx, rect.origin.x + rect.size.width, rect.origin.y)
        self.cg.CGContextAddLineToPoint(ctx, rect.origin.x + rect.size.width, rect.origin.y + rect.size.height)
        self.cg.CGContextAddLineToPoint(ctx, rect.origin.x, rect.origin.y + rect.size.height)
        self.cg.CGContextClosePath(ctx)
        self.cg.CGContextClip(ctx)
        comps = (ctypes.c_double * 8)(*rgba0, *rgba1)
        locs = (ctypes.c_double * 2)(0.0, 1.0)
        grad = self.cg.CGGradientCreateWithColorComponents(self.cs, comps, locs, 2)
        self.cg.CGContextDrawLinearGradient(ctx, grad, CGPoint(x0, y0), CGPoint(x1, y1), 0)
        self.cg.CGGradientRelease(grad)
        self.cg.CGContextRestoreGState(ctx)

    def add_squircle_path(self, ctx, cx: float, cy: float, half_size: float, exponent: float = 5.0, steps: int = 256):
        self.cg.CGContextBeginPath(ctx)
        for i in range(steps):
            theta = (2.0 * math.pi * i) / steps
            ct, st = math.cos(theta), math.sin(theta)
            x = cx + half_size * math.copysign(abs(ct) ** (2.0 / exponent), ct)
            y = cy + half_size * math.copysign(abs(st) ** (2.0 / exponent), st)
            if i == 0:
                self.cg.CGContextMoveToPoint(ctx, x, y)
            else:
                self.cg.CGContextAddLineToPoint(ctx, x, y)
        self.cg.CGContextClosePath(ctx)


# ==============================================================================
# Dump Asset Loader & Official Logo / Backdrop Compositor
# ==============================================================================

class DumpArtPack:
    def __init__(self, cg: _CGBridge, dump_dir: Path):
        self.cg = cg
        self._refs = []  # keep ctypes backing buffers alive
        self._images = []  # CGImage handles to release if needed

        title_szs = dump_dir / "files/content2/layout/layout_title.szs"
        if not title_szs.is_file():
            raise FileNotFoundError(f"Missing layout_title.szs in {dump_dir}")
        title_u8 = parse_u8(unwrap_wii_container(title_szs.read_bytes()))

        # Read official layout & resting animation coords directly from Dump
        title_mats, title_panes = parse_brlyt_materials_and_panes(title_u8["./blyt/title.brlyt"])
        title_anim = parse_brlan_final_values(title_u8["./anim/title_logo_open.brlan"])

        # Read official 7-color rainbow stripe palette & pastel glows from opening.bnr
        self.stripes = [
            (255, 91, 91),
            (255, 185, 0),
            (255, 255, 31),
            (137, 206, 0),
            (0, 160, 85),
            (39, 132, 255),
            (231, 55, 255),
        ]
        self.top_glow_rgb = (245, 255, 145)
        self.bot_glow_rgb = (239, 193, 255)

        opening_bnr = dump_dir / "files/opening.bnr"
        if opening_bnr.is_file():
            bnr_u8 = parse_u8(unwrap_wii_container(opening_bnr.read_bytes()))
            if "meta/banner.bin" in bnr_u8:
                banner_u8 = parse_u8(unwrap_wii_container(bnr_u8["meta/banner.bin"]))
                if "arc/blyt/banner.brlyt" in banner_u8:
                    bmats, _ = parse_brlyt_materials_and_panes(banner_u8["arc/blyt/banner.brlyt"])
                    # P_line_06..P_line_00 go Red -> Orange -> Yellow -> Lime -> Green -> Blue -> Purple
                    extracted_stripes = []
                    for i in range(6, -1, -1):
                        m = bmats.get(f"P_line_{i:02d}")
                        if m:
                            r, g, b, _ = m["fore"]
                            extracted_stripes.append((max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, b))))
                    if len(extracted_stripes) == 7:
                        self.stripes = extracted_stripes
                    if "gradation_00" in bmats:
                        self.top_glow_rgb = tuple(max(0, min(255, c)) for c in bmats["gradation_00"]["back"][:3])
                    if "gradation_01" in bmats:
                        self.bot_glow_rgb = tuple(max(0, min(255, c)) for c in bmats["gradation_01"]["back"][:3])

        # Decode official textures from layout_title.szs
        rw, rh, _, rainbow_rgba = decode_tpl_first(title_u8["./timg/TL_rainbow_00.tpl"])
        union_alpha = bytearray(rw * rh)
        for i in range(9):
            mw, mh, _, m_rgba = decode_tpl_first(title_u8[f"./timg/TL_mask_{i:02d}.tpl"])
            assert mw == rw and mh == rh
            for p in range(rw * rh):
                a = m_rgba[p * 4 + 3]
                if a > union_alpha[p]:
                    union_alpha[p] = a
        masked_rainbow = bytearray(rainbow_rgba)
        for p in range(rw * rh):
            masked_rainbow[p * 4 + 3] = union_alpha[p]

        maru_w, maru_h, _, maru_raw = decode_tpl_first(title_u8["./timg/TL_maru_00.tpl"])
        maru_white_img = self._make_img(maru_w, maru_h, tint_alpha_mask(maru_w, maru_h, maru_raw, (255, 255, 255)))
        maru_black_img = self._make_img(maru_w, maru_h, tint_alpha_mask(maru_w, maru_h, maru_raw, (0, 0, 0)))
        rainbow_img = self._make_img(rw, rh, bytes(masked_rainbow))

        # Complete 4-quadrant mirrored dotted/star rings & star sprite
        self.effect_rings = []
        for idx in range(3):
            ew, eh, _, eraw = decode_tpl_first(title_u8[f"./timg/TL_effects_{idx:02d}.tpl"])
            fw, fh, full_ring = mirror_quarter_effect(ew, eh, eraw)
            self.effect_rings.append(self._make_img(fw, fh, full_ring))

        sw, sh, _, star_raw = decode_tpl_first(title_u8["./timg/TL_star_00.tpl"])
        self.star_img = self._make_img(sw, sh, star_raw)

        # Render high-resolution transparent official logo at 4x Wii layout units (2240 x 1440)
        # so scaling to 4K Top Shelf / Hero images stays razor sharp!
        scale = 4.0
        base_w, base_h = 560.0, 360.0
        self.logo_w = int(round(base_w * scale))
        self.logo_h = int(round(base_h * scale))
        ctx, buf = cg.new_canvas(self.logo_w, self.logo_h, opaque=False)

        # Wii BRLYT is +X right, +Y up — exact match to CoreGraphics!
        center_x, center_y = 1.0, 25.0
        parent_y = -34.0

        def to_cg(wx: float, wy: float) -> tuple[float, float]:
            return (wx - center_x + base_w * 0.5) * scale, (wy - center_y + base_h * 0.5) * scale

        # 1. Rainbow cloud outer rim
        rx, ry = to_cg(1.0, 25.0)
        cg.draw_centered_image(ctx, rainbow_img, rx, ry, 536.0 * scale, 344.0 * scale)

        # 2. White outline cloud circles (P_maruW_09..17)
        for i in range(9, 18):
            pname = f"P_maruW_{i:02d}"
            p = title_panes[pname]
            anim = title_anim.get(pname, {})
            wx = anim.get(("RLPA", 0), p["x"])
            wy = anim.get(("RLPA", 1), p["y"])
            px, py = to_cg(wx, wy + parent_y)
            cg.draw_centered_image(ctx, maru_white_img, px, py, p["w"] * scale, p["h"] * scale)

        # 3. Black interior cloud circles (P_maruB_12..24)
        for i in range(12, 25):
            pname = f"P_maruB_{i:02d}"
            p = title_panes[pname]
            anim = title_anim.get(pname, {})
            wx = anim.get(("RLPA", 0), p["x"])
            wy = anim.get(("RLPA", 1), p["y"])
            px, py = to_cg(wx, wy + parent_y)
            cg.draw_centered_image(ctx, maru_black_img, px, py, p["w"] * scale, p["h"] * scale)

        # 4. 9 Official characters (P_logo_09..17 -> TL_logo_00..08)
        for idx in range(9):
            pname = f"P_logo_{idx + 9:02d}"
            p = title_panes[pname]
            anim = title_anim.get(pname, {})
            wx = anim.get(("RLPA", 0), p["x"])
            wy = anim.get(("RLPA", 1), p["y"])
            m = title_mats.get(p["mat"]) or title_mats.get(f"P_logo_{idx:02d}")
            col = tuple(max(0, min(255, c)) for c in m["back"][:3]) if m else (255, 212, 0)
            gw, gh, _, graw = decode_tpl_first(title_u8[f"./timg/TL_logo_{idx:02d}.tpl"])
            gimg = self._make_img(gw, gh, tint_alpha_mask(gw, gh, graw, col))
            px, py = to_cg(wx, wy + parent_y)
            cg.draw_centered_image(ctx, gimg, px, py, p["w"] * scale, p["h"] * scale)

        self.logo_img = cg.cg.CGBitmapContextCreateImage(ctx)
        self._images.append(self.logo_img)
        cg.cg.CGContextRelease(ctx)
        del buf

    def _make_img(self, w: int, h: int, rgba: bytes):
        img, buf = self.cg.make_image_from_rgba(w, h, rgba)
        self._refs.append(buf)
        self._images.append(img)
        return img

    def draw_rainbow_backdrop(
        self,
        ctx,
        w: int,
        h: int,
        include_rings: bool = True,
        include_stars: bool = True,
        ring_alpha: float = 0.30,
        star_alpha: float = 0.88,
        logo_cy_norm: float = 0.50,
        bottom_vignette: float = 0.0,
    ):
        """Paint official 7-stripe rainbow backdrop + pastel glows + complete mirrored rings + stars."""
        cg = self.cg
        n = len(self.stripes)
        for i, (r, g, b) in enumerate(self.stripes):
            x0 = math.floor(i * w / n)
            x1 = math.ceil((i + 1) * w / n)
            cg.cg.CGContextSetRGBFillColor(ctx, r / 255.0, g / 255.0, b / 255.0, 1.0)
            cg.cg.CGContextFillRect(ctx, CGRect(CGPoint(x0, 0), CGSize(x1 - x0 + 1, h)))

        # Official banner.brlyt pastel top & bottom soft glow gradients
        tr, tg, tb = [c / 255.0 for c in self.top_glow_rgb]
        br, bg_, bb = [c / 255.0 for c in self.bot_glow_rgb]
        glow_h = h * 0.28
        cg.fill_linear_gradient(
            ctx,
            0, h, 0, h - glow_h,
            (tr, tg, tb, 0.34), (tr, tg, tb, 0.0),
            CGRect(CGPoint(0, h - glow_h), CGSize(w, glow_h)),
        )
        cg.fill_linear_gradient(
            ctx,
            0, 0, 0, glow_h,
            (br, bg_, bb, 0.30), (br, bg_, bb, 0.0),
            CGRect(CGPoint(0, 0), CGSize(w, glow_h)),
        )

        # Complete 4-quadrant circular dotted & star rings radiating from behind the logo
        if include_rings:
            unit = min(w, h)
            # Two rhythmic ripple centers (upper-left & lower-right of logo, echoing banner.brlyt)
            aspect = w / float(h)
            if aspect > 2.2:  # Ultra-wide Top Shelf (1920x720 / 2320x720)
                ring_specs = [
                    (0, w * 0.25, h * 0.52, unit * 1.15, ring_alpha),
                    (1, w * 0.25, h * 0.52, unit * 0.80, ring_alpha * 0.85),
                    (0, w * 0.75, h * 0.48, unit * 1.15, ring_alpha),
                    (2, w * 0.75, h * 0.48, unit * 0.80, ring_alpha * 0.85),
                ]
            elif aspect > 1.35:  # 16:9 / 5:3 (tvOS Icon & 16:9 Full-Screen Hero)
                cy = h * logo_cy_norm
                ring_specs = [
                    (0, w * 0.26, cy + h * 0.04, unit * 0.96, ring_alpha),
                    (1, w * 0.26, cy + h * 0.04, unit * 0.66, ring_alpha * 0.85),
                    (0, w * 0.74, cy - h * 0.04, unit * 0.96, ring_alpha),
                    (2, w * 0.74, cy - h * 0.04, unit * 0.66, ring_alpha * 0.85),
                ]
            else:  # 1:1 square (iOS / macOS icon)
                ring_specs = [
                    (0, w * 0.50, h * 0.50, unit * 0.94, ring_alpha * 1.05),
                    (1, w * 0.50, h * 0.50, unit * 0.68, ring_alpha * 0.80),
                ]
            for eff_idx, rx, ry, rsize, alpha in ring_specs:
                cg.draw_centered_image(ctx, self.effect_rings[eff_idx], rx, ry, rsize, rsize, alpha=alpha)

        if include_stars:
            self.draw_stars(ctx, w, h, star_alpha=star_alpha, logo_cy_norm=logo_cy_norm)

        if bottom_vignette > 0.001:
            vig_h = h * 0.42
            cg.fill_linear_gradient(
                ctx,
                0, 0, 0, vig_h,
                (0.02, 0.02, 0.05, bottom_vignette),
                (0.02, 0.02, 0.05, 0.0),
                CGRect(CGPoint(0, 0), CGSize(w, vig_h)),
            )

    def draw_stars(self, ctx, w: int, h: int, star_alpha: float = 0.88, logo_cy_norm: float = 0.50):
        cg = self.cg
        unit = min(w, h)
        aspect = w / float(h)
        if aspect > 2.2:  # Ultra-wide Top Shelf (keep stars well balanced across center & outer edges)
            stars = [
                (0.16, 0.78, 0.105, 0.92),
                (0.24, 0.26, 0.075, 0.82),
                (0.32, 0.84, 0.065, 0.78),
                (0.68, 0.18, 0.070, 0.80),
                (0.76, 0.76, 0.095, 0.90),
                (0.84, 0.28, 0.110, 0.92),
                (0.08, 0.36, 0.080, 0.70),
                (0.92, 0.64, 0.080, 0.70),
            ]
        elif aspect > 1.35:  # 16:9 / 5:3
            # Shift stars nicely around logo_cy_norm (e.g., 0.62 in CG coords = upper 62% for 16:9 Hero)
            top_hi = min(0.88, logo_cy_norm + 0.28)
            bot_lo = max(0.14, logo_cy_norm - 0.28)
            stars = [
                (0.13, top_hi, 0.095, 0.92),
                (0.22, bot_lo + 0.06, 0.065, 0.80),
                (0.87, top_hi - 0.03, 0.085, 0.90),
                (0.82, bot_lo + 0.02, 0.100, 0.92),
                (0.11, logo_cy_norm - 0.04, 0.058, 0.74),
                (0.90, logo_cy_norm + 0.02, 0.062, 0.76),
            ]
        else:  # 1:1 square
            stars = [
                (0.15, 0.83, 0.098, 0.92),
                (0.86, 0.82, 0.082, 0.88),
                (0.16, 0.17, 0.076, 0.86),
                (0.84, 0.18, 0.102, 0.92),
            ]
        for sx, sy, sfrac, mul in stars:
            sz = unit * sfrac
            cg.draw_centered_image(ctx, self.star_img, w * sx, h * sy, sz, sz, alpha=star_alpha * mul)

    def draw_logo(
        self,
        ctx,
        cx: float,
        cy: float,
        target_w: float,
        with_shadow: bool = True,
    ):
        target_h = target_w * (self.logo_h / float(self.logo_w))
        if with_shadow:
            blur = max(6.0, target_w * 0.024)
            dy = -max(3.0, target_w * 0.010)
            self.cg.draw_centered_image(
                ctx,
                self.logo_img,
                cx,
                cy,
                target_w,
                target_h,
                shadow_offset=(0.0, dy),
                shadow_blur=blur,
                shadow_alpha=0.34,
            )
        else:
            self.cg.draw_centered_image(ctx, self.logo_img, cx, cy, target_w, target_h)


# ==============================================================================
# Clean-Room Placeholder Renderer (fallback when no Dump or --placeholder)
# ==============================================================================

def draw_placeholder_scene(cg: _CGBridge, ctx, w: int, h: int, logo_cy_norm: float = 0.50):
    """Draw the original clean-room orange-red gradient + concentric white rings placeholder."""
    cg.fill_linear_gradient(
        ctx,
        0, h, w, 0,
        (238 / 255.0, 68 / 255.0, 78 / 255.0, 1.0),
        (242 / 255.0, 178 / 255.0, 46 / 255.0, 1.0),
        CGRect(CGPoint(0, 0), CGSize(w, h)),
    )
    cx, cy = w * 0.5, h * logo_cy_norm
    unit = min(w, h)
    # Outer ring (r = 0.21..0.27)
    r_out = unit * 0.27
    r_in = unit * 0.21
    r_dot = unit * 0.12
    cg.cg.CGContextSaveGState(ctx)
    cg.cg.CGContextSetRGBFillColor(ctx, 1.0, 250 / 255.0, 244 / 255.0, 1.0)
    cg.cg.CGContextBeginPath(ctx)
    cg.cg.CGContextAddEllipseInRect(ctx, CGRect(CGPoint(cx - r_out, cy - r_out), CGSize(r_out * 2, r_out * 2)))
    cg.cg.CGContextAddEllipseInRect(ctx, CGRect(CGPoint(cx - r_in, cy - r_in), CGSize(r_in * 2, r_in * 2)))
    cg.cg.CGContextEOClip(ctx)
    cg.cg.CGContextFillRect(ctx, CGRect(CGPoint(cx - r_out, cy - r_out), CGSize(r_out * 2, r_out * 2)))
    cg.cg.CGContextRestoreGState(ctx)
    # Center circle
    cg.cg.CGContextSetRGBFillColor(ctx, 1.0, 250 / 255.0, 244 / 255.0, 1.0)
    cg.cg.CGContextBeginPath(ctx)
    cg.cg.CGContextAddEllipseInRect(ctx, CGRect(CGPoint(cx - r_dot, cy - r_dot), CGSize(r_dot * 2, r_dot * 2)))
    cg.cg.CGContextFillPath(ctx)


# ==============================================================================
# Platform Asset Generators
# ==============================================================================

def write_json(path: Path, obj: dict):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(obj, indent=2) + "\n", encoding="utf-8")


def generate_macos_icns(cg: _CGBridge, art: Optional[DumpArtPack], icns_path: Path):
    """Generate macOS AppIcon.icns (128/256/512/1024px) with macOS squircle geometry + shadow."""
    icns_path.parent.mkdir(parents=True, exist_ok=True)

    # Render master 1024x1024 icon first, then cleanly scale to 512/256/128
    master_sz = 1024
    ctx, _buf = cg.new_canvas(master_sz, master_sz, opaque=False)

    # Render squircle content into an offscreen 1024x1024 layer so we can drop-shadow the whole squircle
    sctx, _sbuf = cg.new_canvas(master_sz, master_sz, opaque=False)
    # Apple macOS icon HIG grid: 824x824 squircle centered in 1024x1024
    half = 412.0
    cx = cy = 512.0
    cg.add_squircle_path(sctx, cx, cy, half, exponent=5.0)
    cg.cg.CGContextClip(sctx)

    if art is not None:
        # Paint rainbow inside squircle bounds (so all 7 stripes fit symmetrically inside the icon!)
        cg.cg.CGContextSaveGState(sctx)
        # Translate to squircle box (100..924)
        n = len(art.stripes)
        sq_x0, sq_y0, sq_w, sq_h = 100.0, 100.0, 824.0, 824.0
        for i, (r, g, b) in enumerate(art.stripes):
            x0 = sq_x0 + i * sq_w / n
            x1 = sq_x0 + (i + 1) * sq_w / n
            cg.cg.CGContextSetRGBFillColor(sctx, r / 255.0, g / 255.0, b / 255.0, 1.0)
            cg.cg.CGContextFillRect(sctx, CGRect(CGPoint(x0, sq_y0), CGSize(x1 - x0 + 1.0, sq_h)))
        # Top/bottom glows
        tr, tg, tb = [c / 255.0 for c in art.top_glow_rgb]
        br, bg_, bb = [c / 255.0 for c in art.bot_glow_rgb]
        gh = sq_h * 0.28
        cg.fill_linear_gradient(
            sctx, 0, sq_y0 + sq_h, 0, sq_y0 + sq_h - gh,
            (tr, tg, tb, 0.34), (tr, tg, tb, 0.0),
            CGRect(CGPoint(sq_x0, sq_y0 + sq_h - gh), CGSize(sq_w, gh)),
        )
        cg.fill_linear_gradient(
            sctx, 0, sq_y0, 0, sq_y0 + gh,
            (br, bg_, bb, 0.30), (br, bg_, bb, 0.0),
            CGRect(CGPoint(sq_x0, sq_y0), CGSize(sq_w, gh)),
        )
        # Concentric mirrored rings & stars
        cg.draw_centered_image(sctx, art.effect_rings[0], cx, cy, sq_w * 0.94, sq_h * 0.94, alpha=0.34)
        cg.draw_centered_image(sctx, art.effect_rings[1], cx, cy, sq_w * 0.68, sq_h * 0.68, alpha=0.25)
        for sx, sy, sfrac, mul in [
            (0.17, 0.82, 0.105, 0.92),
            (0.84, 0.81, 0.088, 0.88),
            (0.18, 0.18, 0.082, 0.86),
            (0.82, 0.19, 0.108, 0.92),
        ]:
            ssz = sq_w * sfrac
            cg.draw_centered_image(sctx, art.star_img, sq_x0 + sq_w * sx, sq_y0 + sq_h * sy, ssz, ssz, alpha=0.88 * mul)
        art.draw_logo(sctx, cx, cy, sq_w * 0.91, with_shadow=True)
        cg.cg.CGContextRestoreGState(sctx)
    else:
        draw_placeholder_scene(cg, sctx, master_sz, master_sz)

    squircle_img = cg.cg.CGBitmapContextCreateImage(sctx)
    cg.cg.CGContextRelease(sctx)

    # Composite squircle with authentic macOS icon shadow
    cg.draw_centered_image(
        ctx, squircle_img, 512.0, 512.0, 1024.0, 1024.0,
        shadow_offset=(0.0, -14.0), shadow_blur=24.0, shadow_alpha=0.28,
    )
    cg.cg.CGImageRelease(squircle_img)
    master_img = cg.cg.CGBitmapContextCreateImage(ctx)
    cg.cg.CGContextRelease(ctx)

    entries = [
        (b"ic07", 128),
        (b"ic08", 256),
        (b"ic09", 512),
        (b"ic10", 1024),
    ]
    tmp_png = icns_path.with_suffix(".tmp.png")
    body = bytearray()
    try:
        for ostype, size in entries:
            if size == master_sz:
                cg.save_png(master_img, tmp_png)
            else:
                rctx, _rbuf = cg.new_canvas(size, size, opaque=False)
                cg.draw_rect_image(rctx, master_img, 0, 0, size, size)
                rimg = cg.cg.CGBitmapContextCreateImage(rctx)
                cg.save_png(rimg, tmp_png)
                cg.cg.CGImageRelease(rimg)
                cg.cg.CGContextRelease(rctx)
            png_bytes = tmp_png.read_bytes()
            body.extend(ostype)
            body.extend(struct.pack(">I", 8 + len(png_bytes)))
            body.extend(png_bytes)
    finally:
        if tmp_png.exists():
            tmp_png.unlink()
        cg.cg.CGImageRelease(master_img)

    icns_bytes = b"icns" + struct.pack(">I", 8 + len(body)) + bytes(body)
    icns_path.write_bytes(icns_bytes)
    print(f"[logo] macOS AppIcon.icns -> {icns_path} ({len(icns_bytes)} bytes, {'dump' if art else 'placeholder'})")


def generate_ios_assets(cg: _CGBridge, art: Optional[DumpArtPack], assets_dir: Path, fallback_src: Path):
    """Generate build-local iOS Assets.xcassets (1024x1024 opaque AppIcon)."""
    if art is None:
        if assets_dir.exists():
            shutil.rmtree(assets_dir)
        shutil.copytree(fallback_src, assets_dir)
        print(f"[logo] iOS Assets.xcassets -> {assets_dir} (placeholder copy)")
        return

    if assets_dir.exists():
        shutil.rmtree(assets_dir)
    appicon_dir = assets_dir / "AppIcon.appiconset"
    appicon_dir.mkdir(parents=True, exist_ok=True)
    write_json(assets_dir / "Contents.json", {"info": {"author": "xcode", "version": 1}})
    write_json(
        appicon_dir / "Contents.json",
        {
            "images": [
                {
                    "filename": "AppIcon-1024.png",
                    "idiom": "universal",
                    "platform": "ios",
                    "size": "1024x1024",
                }
            ],
            "info": {"author": "xcode", "version": 1},
        },
    )

    ctx, _buf = cg.new_canvas(1024, 1024, opaque=True)
    art.draw_rainbow_backdrop(ctx, 1024, 1024, include_rings=True, include_stars=True, ring_alpha=0.33, star_alpha=0.88)
    art.draw_logo(ctx, 512.0, 512.0, 1024.0 * 0.90, with_shadow=True)
    img = cg.cg.CGBitmapContextCreateImage(ctx)
    cg.save_png(img, appicon_dir / "AppIcon-1024.png")
    cg.cg.CGImageRelease(img)
    cg.cg.CGContextRelease(ctx)
    print(f"[logo] iOS Assets.xcassets -> {assets_dir} (dump 1024x1024)")


def _render_tvos_stack_layer(
    cg: _CGBridge,
    art: DumpArtPack,
    layer_dir: Path,
    specs: list[tuple[str, str, int, int]],
    kind: str,
):
    """Render Front / Middle / Back imagestacklayer PNGs and Contents.json."""
    content_dir = layer_dir / "Content.imageset"
    content_dir.mkdir(parents=True, exist_ok=True)
    write_json(layer_dir / "Contents.json", {"info": {"author": "xcode", "version": 1}})
    images_meta = []
    for scale_str, filename, w, h in specs:
        opaque = kind == "back"
        ctx, _buf = cg.new_canvas(w, h, opaque=opaque)
        if kind == "back":
            art.draw_rainbow_backdrop(
                ctx, w, h, include_rings=True, include_stars=False, ring_alpha=0.34,
            )
        elif kind == "middle":
            art.draw_stars(ctx, w, h, star_alpha=0.90)
        elif kind == "front":
            # Keep logo inside tvOS parallax safe zone (~78% width), no baked shadow (tvOS adds live 3D shadow)
            art.draw_logo(ctx, w * 0.5, h * 0.5, w * 0.78, with_shadow=False)
        img = cg.cg.CGBitmapContextCreateImage(ctx)
        cg.save_png(img, content_dir / filename)
        cg.cg.CGImageRelease(img)
        cg.cg.CGContextRelease(ctx)
        images_meta.append({"filename": filename, "idiom": "tv", "scale": scale_str})
    write_json(content_dir / "Contents.json", {"images": images_meta, "info": {"author": "xcode", "version": 1}})


def generate_tvos_assets(
    cg: _CGBridge,
    art: Optional[DumpArtPack],
    assets_dir: Path,
    topshelf_dir: Optional[Path],
    fallback_src: Path,
):
    """Generate build-local tvOS Assets.xcassets (3-layer parallax icons + 1x/2x Top Shelf) & 16:9 Hero images."""
    if art is None:
        if assets_dir.exists():
            shutil.rmtree(assets_dir)
        shutil.copytree(fallback_src, assets_dir)
        print(f"[logo] tvOS Assets.xcassets -> {assets_dir} (placeholder copy)")
        if topshelf_dir is not None:
            topshelf_dir.mkdir(parents=True, exist_ok=True)
            for fname, w, h in [("TopShelfHero-1x.png", 1920, 1080), ("TopShelfHero-2x.png", 3840, 2160)]:
                ctx, _buf = cg.new_canvas(w, h, opaque=True)
                draw_placeholder_scene(cg, ctx, w, h, logo_cy_norm=0.62)
                img = cg.cg.CGBitmapContextCreateImage(ctx)
                cg.save_png(img, topshelf_dir / fname)
                cg.cg.CGImageRelease(img)
                cg.cg.CGContextRelease(ctx)
            print(f"[logo] tvOS 16:9 TopShelfHero -> {topshelf_dir} (placeholder)")
        return

    if assets_dir.exists():
        shutil.rmtree(assets_dir)
    brand_dir = assets_dir / "App Icon & Top Shelf Image.brandassets"
    brand_dir.mkdir(parents=True, exist_ok=True)

    write_json(assets_dir / "Contents.json", {"info": {"author": "xcode", "version": 1}})
    write_json(
        brand_dir / "Contents.json",
        {
            "assets": [
                {
                    "filename": "App Icon - App Store.imagestack",
                    "idiom": "tv",
                    "role": "primary-app-icon",
                    "size": "1280x768",
                },
                {
                    "filename": "App Icon.imagestack",
                    "idiom": "tv",
                    "role": "primary-app-icon",
                    "size": "400x240",
                },
                {
                    "filename": "Top Shelf Image Wide.imageset",
                    "idiom": "tv",
                    "role": "top-shelf-image-wide",
                    "size": "2320x720",
                },
                {
                    "filename": "Top Shelf Image.imageset",
                    "idiom": "tv",
                    "role": "top-shelf-image",
                    "size": "1920x720",
                },
            ],
            "info": {"author": "xcode", "version": 1},
        },
    )

    # 1. App Icon.imagestack (400x240 @1x + 800x480 @2x) & App Icon - App Store.imagestack (1280x768 @1x)
    stacks = [
        (
            "App Icon.imagestack",
            [("1x", "400x240", 400, 240), ("2x", "800x480", 800, 480)],
        ),
        (
            "App Icon - App Store.imagestack",
            [("1x", "1280x768", 1280, 768)],
        ),
    ]
    for stack_name, size_list in stacks:
        stack_dir = brand_dir / stack_name
        stack_dir.mkdir(parents=True, exist_ok=True)
        write_json(
            stack_dir / "Contents.json",
            {
                "info": {"author": "xcode", "version": 1},
                "layers": [
                    {"filename": "Front.imagestacklayer"},
                    {"filename": "Middle.imagestacklayer"},
                    {"filename": "Back.imagestacklayer"},
                ],
            },
        )
        for layer_name, kind in [
            ("Front.imagestacklayer", "front"),
            ("Middle.imagestacklayer", "middle"),
            ("Back.imagestacklayer", "back"),
        ]:
            specs = [(sc, f"{kind}-{tag}.png", w, h) for sc, tag, w, h in size_list]
            _render_tvos_stack_layer(cg, art, stack_dir / layer_name, specs, kind)

    # 2. Static Top Shelf Image (1920x720 @1x + 3840x1440 @2x) & Wide (2320x720 @1x + 4640x1440 @2x)
    shelves = [
        (
            "Top Shelf Image.imageset",
            [("1x", "shelf-1920x720.png", 1920, 720), ("2x", "shelf-3840x1440.png", 3840, 1440)],
        ),
        (
            "Top Shelf Image Wide.imageset",
            [("1x", "shelf-2320x720.png", 2320, 720), ("2x", "shelf-4640x1440.png", 4640, 1440)],
        ),
    ]
    for set_name, variants in shelves:
        set_dir = brand_dir / set_name
        set_dir.mkdir(parents=True, exist_ok=True)
        images_meta = []
        for scale_str, filename, w, h in variants:
            ctx, _buf = cg.new_canvas(w, h, opaque=True)
            art.draw_rainbow_backdrop(ctx, w, h, include_rings=True, include_stars=True, ring_alpha=0.30, star_alpha=0.88)
            # Size logo relative to height so both 1920x720 and 2320x720 stay comfortably in the center safe zone
            logo_h = h * 0.74
            logo_w = logo_h * (art.logo_w / float(art.logo_h))
            art.draw_logo(ctx, w * 0.5, h * 0.50, logo_w, with_shadow=True)
            img = cg.cg.CGBitmapContextCreateImage(ctx)
            cg.save_png(img, set_dir / filename)
            cg.cg.CGImageRelease(img)
            cg.cg.CGContextRelease(ctx)
            images_meta.append({"filename": filename, "idiom": "tv", "scale": scale_str})
        write_json(set_dir / "Contents.json", {"images": images_meta, "info": {"author": "xcode", "version": 1}})

    print(f"[logo] tvOS Assets.xcassets -> {assets_dir} (dump 3-layer parallax + 1x/2x Top Shelf)")

    # 3. Full-Screen 16:9 Top Shelf Carousel Hero (1920x1080 @1x + 3840x2160 @2x)
    if topshelf_dir is not None:
        topshelf_dir.mkdir(parents=True, exist_ok=True)
        for filename, w, h in [("TopShelfHero-1x.png", 1920, 1080), ("TopShelfHero-2x.png", 3840, 2160)]:
            ctx, _buf = cg.new_canvas(w, h, opaque=True)
            # In CoreGraphics (+Y up), y=0.62 places logo in upper visual safe zone above the ~32% Apple TV icon dock
            art.draw_rainbow_backdrop(
                ctx,
                w,
                h,
                include_rings=True,
                include_stars=True,
                ring_alpha=0.30,
                star_alpha=0.90,
                logo_cy_norm=0.62,
                bottom_vignette=0.40,
            )
            art.draw_logo(ctx, w * 0.5, h * 0.62, w * 0.48, with_shadow=True)
            img = cg.cg.CGBitmapContextCreateImage(ctx)
            cg.save_png(img, topshelf_dir / filename)
            cg.cg.CGImageRelease(img)
            cg.cg.CGContextRelease(ctx)
        print(f"[logo] tvOS 16:9 TopShelfHero -> {topshelf_dir} (dump 1920x1080 + 3840x2160)")


# ==============================================================================
# Wii Disc Title Extraction (opening.bnr IMET / sys/boot.bin) & Plist Generation
# ==============================================================================

def extract_disc_titles(dump_dir: Path) -> tuple[Optional[str], Optional[str], Optional[str]]:
    """Extract (primary_title, subtitle, disc_id) from a local extracted Wii dump."""
    disc_id: Optional[str] = None
    boot_title: Optional[str] = None

    boot_path = dump_dir / "sys/boot.bin"
    if boot_path.is_file():
        boot = boot_path.read_bytes()
        if len(boot) >= 0x60:
            raw_id = boot[:6].decode("ascii", errors="ignore").strip("\x00").strip()
            if raw_id:
                disc_id = raw_id
            raw_bt = boot[0x20:0x60].split(b"\x00", 1)[0].decode("utf-8", errors="ignore").strip()
            if raw_bt:
                boot_title = raw_bt

    bnr_path = dump_dir / "files/opening.bnr"
    if bnr_path.is_file():
        bnr = bnr_path.read_bytes()
        imet_off = bnr.find(b"IMET", 0, min(len(bnr), 0x400))
        if imet_off != -1 and imet_off + 0x1C + 10 * 84 <= len(bnr):
            slots: list[Optional[str]] = []
            base = imet_off + 0x1C
            for i in range(10):
                raw = bnr[base + i * 84 : base + (i + 1) * 84]
                parts = [p.strip() for p in raw.decode("utf-16-be", errors="ignore").split("\x00") if p.strip()]
                slots.append(" ".join(parts) if parts else None)

            region = disc_id[3] if (disc_id and len(disc_id) >= 4) else ""
            if region == "J":
                order = [0, 1, 7, 8, 9, 2, 3, 4, 5, 6]
            elif region == "K":
                order = [9, 1, 0, 7, 8, 2, 3, 4, 5, 6]
            elif region in ("W", "C"):
                order = [8, 7, 1, 0, 9, 2, 3, 4, 5, 6]
            else:
                order = [1, 0, 2, 3, 4, 5, 6, 7, 8, 9]

            primary = next((slots[i] for i in order if slots[i]), None)
            if primary:
                english = slots[1]
                subtitle = english if (english and english != primary) else (disc_id or DEFAULT_DISPLAY_NAME)
                return primary, subtitle, disc_id

    if boot_title:
        return boot_title, (disc_id or DEFAULT_DISPLAY_NAME), disc_id

    return None, None, disc_id


def resolve_branding(use_dump: bool, dump_dir: Path, override_name: Optional[str]) -> tuple[str, str]:
    if override_name and override_name.strip():
        return override_name.strip(), DEFAULT_SUBTITLE
    if use_dump:
        title, subtitle, disc_id = extract_disc_titles(dump_dir)
        if title:
            return title, (subtitle or disc_id or DEFAULT_SUBTITLE)
    return DEFAULT_DISPLAY_NAME, DEFAULT_SUBTITLE


def write_bytes_if_changed(path: Path, data: bytes) -> bool:
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.is_file() and path.read_bytes() == data:
        return False
    path.write_bytes(data)
    return True


def write_branded_plist(template_path: Path, out_path: Path, updates: dict) -> bool:
    with template_path.open("rb") as fp:
        plist_data = plistlib.load(fp)
    plist_data.update(updates)
    encoded = plistlib.dumps(plist_data, fmt=plistlib.FMT_XML, sort_keys=True)
    return write_bytes_if_changed(out_path, encoded)


# ==============================================================================
# Stamp / Up-to-date Caching & CLI Entrypoint
# ==============================================================================

def compute_stamp(mode: str, dump_dir: Optional[Path]) -> dict:
    script_hash = hashlib.sha256(Path(__file__).read_bytes()).hexdigest()[:16]
    info: dict = {"script": script_hash, "mode": mode}
    if mode == "dump" and dump_dir is not None:
        for rel in ("files/content2/layout/layout_title.szs", "files/opening.bnr", "sys/boot.bin"):
            p = dump_dir / rel
            if p.is_file():
                st = p.stat()
                info[rel] = [st.st_size, int(st.st_mtime)]
    return info


def is_stamp_fresh(stamp_path: Path, expected: dict, required_paths: list[Path]) -> bool:
    if not stamp_path.is_file():
        return False
    for p in required_paths:
        if not p.exists():
            return False
    try:
        return json.loads(stamp_path.read_text(encoding="utf-8")) == expected
    except Exception:
        return False


def main() -> int:
    root_dir = Path(__file__).resolve().parent.parent
    parser = argparse.ArgumentParser(
        description="Extract local SOMJ01 logo, display name & Top Shelf assets from local Wii dump."
    )
    parser.add_argument(
        "--platform",
        choices=("macos", "ios", "tvos", "all"),
        required=True,
        help="Target platform assets to generate.",
    )
    parser.add_argument(
        "--dump-dir",
        type=Path,
        default=root_dir / "extracted/SOMJ01",
        help="Path to extracted SOMJ01 directory (default: extracted/SOMJ01).",
    )
    parser.add_argument(
        "--placeholder",
        action="store_true",
        help="Force clean-room placeholder artwork & MetalRiq display name (for clean BYOD distribution).",
    )
    parser.add_argument(
        "--display-name",
        type=str,
        default=None,
        help="Optional explicit app display name override (defaults to opening.bnr IMET title or MetalRiq).",
    )
    parser.add_argument("--force", action="store_true", help="Regenerate even if cache stamp matches.")
    parser.add_argument("--macos-icns", type=Path, default=root_dir / "build/macos/AppIcon.icns")
    parser.add_argument("--ios-assets", type=Path, default=root_dir / "build/ios-device/Assets.xcassets")
    parser.add_argument("--tvos-assets", type=Path, default=root_dir / "build/tvos-device/Assets.xcassets")
    parser.add_argument("--tvos-topshelf-dir", type=Path, default=root_dir / "build/tvos-device/TopShelfAssets")
    parser.add_argument("--info-plist-in", type=Path, default=None, help="Template Info.plist to brand.")
    parser.add_argument("--info-plist-out", type=Path, default=None, help="Output branded Info.plist path.")
    parser.add_argument("--topshelf-plist-in", type=Path, default=None, help="Template tvOS TopShelf Info.plist.")
    parser.add_argument("--topshelf-plist-out", type=Path, default=None, help="Output branded tvOS TopShelf Info.plist.")
    parser.add_argument("--title-out", type=Path, default=None, help="Optional output file for resolved display name.")
    parser.add_argument("--stamp", type=Path, default=None, help="Optional cache stamp JSON file.")
    args = parser.parse_args()

    title_szs = args.dump_dir / "files/content2/layout/layout_title.szs"
    use_dump = (not args.placeholder) and title_szs.is_file()
    mode = "dump" if use_dump else "placeholder"

    if not args.placeholder and not use_dump:
        print(
            f"[logo] Dump not found at {title_szs}; falling back to clean-room placeholder assets.",
            file=sys.stderr,
        )

    display_name, subtitle = resolve_branding(use_dump, args.dump_dir, args.display_name)

    if args.title_out is not None:
        write_bytes_if_changed(args.title_out, (display_name + "\n").encode("utf-8"))

    if args.info_plist_in is not None and args.info_plist_out is not None:
        plist_updates: dict = {"CFBundleDisplayName": display_name}
        if args.platform == "macos":
            plist_updates["CFBundleName"] = display_name
            if display_name != DEFAULT_DISPLAY_NAME:
                plist_updates["LSHasLocalizedDisplayName"] = True
        changed = write_branded_plist(args.info_plist_in, args.info_plist_out, plist_updates)
        state = "updated" if changed else "up-to-date"
        print(f"[logo] Info.plist ({state}): CFBundleDisplayName={display_name!r} -> {args.info_plist_out}")

    if args.topshelf_plist_in is not None and args.topshelf_plist_out is not None:
        topshelf_updates = {
            "CFBundleDisplayName": f"{display_name} Top Shelf",
            "RHFTopShelfTitle": display_name,
            "RHFTopShelfSubtitle": subtitle,
        }
        changed = write_branded_plist(args.topshelf_plist_in, args.topshelf_plist_out, topshelf_updates)
        state = "updated" if changed else "up-to-date"
        print(f"[logo] TopShelf Info.plist ({state}): title={display_name!r}, subtitle={subtitle!r} -> {args.topshelf_plist_out}")

    required: list[Path] = []
    if args.platform in ("macos", "all"):
        required.append(args.macos_icns)
    if args.platform in ("ios", "all"):
        required.append(args.ios_assets / "AppIcon.appiconset/AppIcon-1024.png")
    if args.platform in ("tvos", "all"):
        required.append(args.tvos_assets / "App Icon & Top Shelf Image.brandassets/Contents.json")
        if args.tvos_topshelf_dir is not None:
            required.append(args.tvos_topshelf_dir / "TopShelfHero-1x.png")
            required.append(args.tvos_topshelf_dir / "TopShelfHero-2x.png")

    stamp_data = compute_stamp(mode, args.dump_dir if use_dump else None)
    if args.stamp and not args.force and is_stamp_fresh(args.stamp, stamp_data, required):
        print(f"[logo] Artwork up-to-date ({mode}, title={display_name!r}); skipping regeneration.")
        return 0

    cg = _CGBridge()
    art = DumpArtPack(cg, args.dump_dir) if use_dump else None

    if args.platform in ("macos", "all"):
        generate_macos_icns(cg, art, args.macos_icns)
    if args.platform in ("ios", "all"):
        generate_ios_assets(cg, art, args.ios_assets, root_dir / "ios/Assets.xcassets")
    if args.platform in ("tvos", "all"):
        generate_tvos_assets(cg, art, args.tvos_assets, args.tvos_topshelf_dir, root_dir / "tvos/Assets.xcassets")

    if args.stamp:
        args.stamp.parent.mkdir(parents=True, exist_ok=True)
        write_json(args.stamp, stamp_data)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
