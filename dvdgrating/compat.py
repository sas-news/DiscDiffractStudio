"""DVD compatibility (experimental): the equivalent of DiscImageStudio's WriteSafe for this program.

Most of the image is filled with one of three dark byte values (0xA5 off cells, and the 0xA7 0xB1 0xA5
cycle of the dark background). Long runs of one value are hard for some drives to record near their
speed-zone changes: the marks come out wrong even though the data still reads back. DiscImageStudio's
"DVD compatibility (experimental)" replaces drawing-owned bytes with tone-equivalent ones at fixed
positions for the same reason. Here the dark bytes (the ones that draw nothing) are rotated among the
same dark family at fixed positions; the carriers that make the pictures are not touched, so the image
should not change.

Levels (like DiscImageStudio): 1 = every fourth dark byte, 2 = every second, 3 = level 2 on LBA
100,000..299,999 and level 1 elsewhere. Set DDSTUDIO_COMPAT=1|2|3 before starting the program.
"""
import os

import numpy as np

from . import dvd_chain as dc

DARK = (0xA5, 0xA7, 0xB1)
BLOCK_BYTES = 16 * dc.PAYLOAD_BYTES          # one ECC block of user data, as the ISO stores it
CHUNK_BLOCKS = 2048                          # 64 MiB per pass


def level_from_env():
    """The level asked for in this environment (0: off)."""
    raw = (os.environ.get("DDSTUDIO_COMPAT") or "0").strip()
    try:
        level = int(raw)
    except ValueError:
        return 0
    return level if 1 <= level <= 3 else 0


def apply(iso_path, level, near=None, frame_of=None, say=print, progress=None):
    """Rotate the dark bytes of an image in place (see the module text). Returns how many bytes changed.

    near: (n_frames,) bool from holo.rows.plan(): True where a frame lies close to a picture. When it is given,
    only the background is touched, so the dark cells that draw the pictures keep the filler 0xA5 and the image
    itself does not change. frame_of: (2048,) the frame each payload byte lies in (holo.post.frame_of_byte)."""
    if level <= 0:
        return 0
    size = os.path.getsize(iso_path)
    n_blocks = size // BLOCK_BYTES
    if n_blocks == 0 or size % BLOCK_BYTES:
        say(f"兼容性：镜像不是完整 ECC 块的整数倍（{size} 字节），跳过。")
        return 0
    psn = 0x30000
    dark = np.array(DARK, dtype=np.uint8)
    bg = None
    if near is not None:
        from .holo import channel
        if frame_of is None:
            from .holo.post import frame_of_byte
            frame_of, _ = frame_of_byte()
        bg = ~np.asarray(near, dtype=bool)
        fpb = 16 * channel.FRAMES_PER_SECTOR
    mm = np.memmap(iso_path, dtype=np.uint8, mode="r+")
    changed = 0
    try:
        for a in range(0, n_blocks, CHUNK_BLOCKS):
            b_end = min(n_blocks, a + CHUNK_BLOCKS)
            span = slice(a * BLOCK_BYTES, b_end * BLOCK_BYTES)
            data = np.array(mm[span]).reshape(b_end - a, 16, dc.PAYLOAD_BYTES)
            blocks = np.arange(a, b_end, dtype=np.int64)
            masks = dc.SCRAMBLER_MASKS[(blocks + psn // 16) & 0xF][:, None, :]       # (B, 1, 2048)
            q = data ^ masks
            lba0 = blocks * 16
            if level == 1:
                stride = np.full(blocks.shape, 4, dtype=np.int64)
            elif level == 2:
                stride = np.full(blocks.shape, 2, dtype=np.int64)
            else:
                stride = np.where((lba0 >= 100_000) & (lba0 <= 299_999), 2, 4)
            # position of every byte along the image: the stride is taken on it
            idx = (np.arange(a * BLOCK_BYTES, b_end * BLOCK_BYTES, dtype=np.int64).reshape(b_end - a, 16, dc.PAYLOAD_BYTES)
                   // stride[:, None, None])
            is_dark = (q == dark[0]) | (q == dark[1]) | (q == dark[2])
            if bg is not None:
                clean = bg[a * fpb:(b_end * fpb)].reshape(b_end - a, 16, channel.FRAMES_PER_SECTOR)[:, :, frame_of]
                is_dark &= clean
            hit = is_dark & (np.arange(a * BLOCK_BYTES, b_end * BLOCK_BYTES, dtype=np.int64).reshape(b_end - a, 16, dc.PAYLOAD_BYTES)
                             % stride[:, None, None] == 0)
            if hit.any():
                k = (idx % 3).astype(np.uint8)
                pick = dark[k]
                # never keep the value that is already there: move to the next member of the family
                pick = np.where(pick == q, dark[(k + 1) % 3], pick)
                q = np.where(hit, pick, q)
                changed += int(hit.sum())
            mm[span] = (q ^ masks).reshape(-1)
            if progress is not None:
                progress(b_end, n_blocks)
        mm.flush()
    finally:
        del mm
    return changed
