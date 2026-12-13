"""DVD write safety (experimental): near-tone byte substitution, after DiscImageStudio issue #188.

Some slim drives abort a burn (0xC0AA0301 or a Medium Error / ASC 0C) inside long single-tone
areas: a large black area records as an almost single-frequency signal (about 80 % 3T runs), and
the drive's write strategy loses lock. DiscImageStudio's test (issue #188, PR by a user) replaced
every fourth tone byte with a near-tone byte and the same drive then finished the burn. This module
does the same with the same byte families:

  level 1  every 4th black byte: 3B 3C 63 64 cycling; every 16th white 0x92 -> 0x9B
  level 2  every 2nd black byte:  58 5D B0 B7 cycling; every 16th white 0x92 -> 0x9B
  level 3  level 2 for LBA 100,000..299,999, level 1 elsewhere

Black here is the byte that draws nothing: 0xA5 of the dark cells and the dark background's
0xA7 0xB1 0xA5. White is the 16T carrier 0x92. The bytes are replaced in the scrambled domain
(the same bytes the Q-byte palette of DiscImageStudio names), so only the pit pattern changes;
the pictures' carriers other than 0x92 are not touched. Level 2 lightens the dark areas clearly
(the price of writability). Set DDSTUDIO_COMPAT=1|2|3 before starting the program.
"""
import os

import numpy as np

from . import dvd_chain as dc

BLACK = (0xA5, 0xA7, 0xB1)                     # the dark bytes of this program
BLACK_INSERTS = {1: (0x3B, 0x3C, 0x63, 0x64),  # near-tone black, every 4th / every 2nd byte
                 2: (0x58, 0x5D, 0xB0, 0xB7)}
WHITE, WHITE_INSERT = 0x92, 0x9B
BLOCK_BYTES = 16 * dc.PAYLOAD_BYTES
CHUNK_BLOCKS = 2048
ZONE = (100_000, 299_999)


def level_from_env():
    raw = (os.environ.get("DDSTUDIO_COMPAT") or "0").strip()
    try:
        level = int(raw)
    except ValueError:
        return 0
    return level if 1 <= level <= 3 else 0


def apply(iso_path, level, say=print, progress=None):
    """Replace the tone bytes of an image in place (see the module text). Returns how many bytes changed."""
    if level <= 0:
        return 0
    size = os.path.getsize(iso_path)
    n_blocks = size // BLOCK_BYTES
    if n_blocks == 0 or size % BLOCK_BYTES:
        say(f"兼容性：镜像不是完整 ECC 块的整数倍（{size} 字节），跳过。")
        return 0
    psn = 0x30000
    black = np.array(BLACK, dtype=np.uint8)
    inserts1 = np.array(BLACK_INSERTS[1], dtype=np.uint8)
    inserts2 = np.array(BLACK_INSERTS[2], dtype=np.uint8)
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
            idx = np.arange(a * BLOCK_BYTES, b_end * BLOCK_BYTES, dtype=np.int64).reshape(
                b_end - a, 16, dc.PAYLOAD_BYTES)
            is_black = (q == black[0]) | (q == black[1]) | (q == black[2])
            is_white = q == WHITE
            if level == 3:
                lba0 = blocks * 16
                in_zone = (lba0 >= ZONE[0]) & (lba0 <= ZONE[1])
                strong = in_zone[:, None, None]
                stride = np.where(strong, 2, 4)
                use = inserts2
            else:
                strong = None
                stride = 2 if level == 2 else 4
                use = inserts2 if level == 2 else inserts1
            hit = is_black & (idx % stride == 0)
            if hit.any():
                if level == 3:
                    pick = np.where(strong, inserts2[(idx // 2) % 4], inserts1[(idx // 4) % 4])
                else:
                    pick = use[(idx // stride) % 4]
                pick = np.where(pick == q, use[((idx // stride) + 1) % 4], pick)
                q = np.where(hit, pick, q)
                changed += int(hit.sum())
            whit = is_white & (idx % 16 == 0)
            if whit.any():
                q = np.where(whit, np.uint8(WHITE_INSERT), q)
                changed += int(whit.sum())
            mm[span] = (q ^ masks).reshape(-1)
            if progress is not None:
                progress(b_end, n_blocks)
        mm.flush()
    finally:
        del mm
    return changed
