"""DVD write safety (experimental): DiscImageStudio's WriteSafe transform, levels light / strong / zone.

DiscImageStudio v1.8 (src/DvdImageSolver/Solver/DvdReadCompatibilityGuard.cs) makes a drawing's Q bytes slightly
less pure so that drives that abort inside long single-tone areas (0xC0AA0301 / Medium Error, ASC 0C) can finish:

  light   every 4th black byte (q 0xA5) -> 3B 3C 63 64 cycling; every 4th white byte (q 0x92) -> 90 94 98 9D
  strong  every 2nd black byte         -> 58 5D B0 B7 cycling; white as light
  zone    strong for LBA 100,000..299,999, light elsewhere

This program's palette is the same byte values (its dark cells are 0xA5 and its 16T carrier 0x92), so the same
transform applies to its ISO: only these palette bytes are touched, in the scrambled (Q) domain, per 2048-byte
sector, the same phase in every sector (2048 is a multiple of the 4-byte cycle). The other carriers of this
program (0xB9, the chirped string bytes) are left alone, as DiscImageStudio leaves its non-palette bytes alone.
Set DDSTUDIO_COMPAT=1|2|3 before starting the program.
"""
import os

import numpy as np

from . import dvd_chain as dc

BLACK = (0xA5, 0xA7, 0xB1)                      # 0xA5 is the palette black; A7 B1 are this program's dark filler
WHITE = 0x92                                    # the palette white (16T carrier)
WHITE_INSERTS = (0x90, 0x94, 0x98, 0x9D)
BLACK_INSERTS = {1: (0x3B, 0x3C, 0x63, 0x64), 2: (0x58, 0x5D, 0xB0, 0xB7)}
BLOCK_BYTES = 16 * dc.PAYLOAD_BYTES
CHUNK_BLOCKS = 1024
ZONE = (100_000, 299_999)


def level_from_env():
    raw = (os.environ.get("DDSTUDIO_COMPAT") or "0").strip()
    try:
        level = int(raw)
    except ValueError:
        return 0
    return level if 1 <= level <= 3 else 0


def apply(iso_path, level, say=print, progress=None):
    """Apply the WriteSafe transform to an image in place. Returns how many bytes changed."""
    if level <= 0:
        return 0
    size = os.path.getsize(iso_path)
    n_blocks = size // BLOCK_BYTES
    if n_blocks == 0 or size % BLOCK_BYTES:
        say(f"兼容性：镜像不是完整 ECC 块的整数倍（{size} 字节），跳过。")
        return 0
    psn = 0x30000
    dark = np.array(BLACK, dtype=np.uint8)
    white_ins = np.array(WHITE_INSERTS, dtype=np.uint8)
    ins_light = np.array(BLACK_INSERTS[1], dtype=np.uint8)
    ins_strong = np.array(BLACK_INSERTS[2], dtype=np.uint8)
    ii = np.arange(dc.PAYLOAD_BYTES, dtype=np.int64)              # byte index inside one sector
    white_hit = (ii % 4 == 0)
    white_pick = white_ins[(ii // 4) % 4]
    light_hit = (ii % 4 == 0)
    light_pick = ins_light[(ii // 4) % 4]
    strong_hit = (ii % 2 == 0)
    strong_pick = ins_strong[(ii // 2) % 4]
    mm = np.memmap(iso_path, dtype=np.uint8, mode="r+")
    changed = 0
    try:
        for a in range(0, n_blocks, CHUNK_BLOCKS):
            b_end = min(n_blocks, a + CHUNK_BLOCKS)
            span = slice(a * BLOCK_BYTES, b_end * BLOCK_BYTES)
            data = np.array(mm[span]).reshape(b_end - a, 16, dc.PAYLOAD_BYTES)
            blocks = np.arange(a, b_end, dtype=np.int64)
            masks = dc.SCRAMBLER_MASKS[(blocks + psn // 16) & 0xF][:, None, :]     # (B, 1, 2048)
            q = data ^ masks
            is_black = (q == dark[0]) | (q == dark[1]) | (q == dark[2])
            is_white = q == WHITE
            if level == 2:
                black_mask, black_pick = strong_hit, strong_pick
            elif level == 3:
                in_zone = ((blocks * 16) >= ZONE[0]) & ((blocks * 16) <= ZONE[1])
                sel = in_zone[:, None, None]
                black_mask = np.where(sel, strong_hit[None, None, :], light_hit[None, None, :])
                black_pick = np.where(sel, strong_pick[None, None, :], light_pick[None, None, :])
            else:
                black_mask, black_pick = light_hit, light_pick
            hit = is_black & black_mask
            if hit.any():
                pick = np.where(hit, black_pick, q)
                q = np.where(hit, pick, q)
                changed += int(hit.sum())
            wh = is_white & white_hit
            if wh.any():
                q = np.where(wh, white_pick, q)
                changed += int(wh.sum())
            mm[span] = (q ^ masks).reshape(-1)
            if progress is not None:
                progress(b_end, n_blocks)
        mm.flush()
    finally:
        del mm
    return changed
