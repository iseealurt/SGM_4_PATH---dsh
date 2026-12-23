"""Generate the 3 distinct left/right image pairs used by the e2e_raw_3pairs scenario.

These are deterministic synthetic patterns (each pixel differs enough that any byte swap,
row/column shift, truncation or pair mix-up changes the region CRC32 and pixel compare).
Output: assets/left_A.png ... assets/right_C.png  (640x480 RGB, 8-bit PNG).
"""
from pathlib import Path
import numpy as np
from PIL import Image

HERE = Path(__file__).resolve().parent


def save(name, arr):
    arr = np.clip(arr, 0, 255).astype(np.uint8)
    img = Image.fromarray(arr, "RGB")
    img.save(HERE / name)
    print("wrote", name, arr.shape)


def main():
    W, H = 640, 480
    x = np.arange(W)[None, :].repeat(H, 0)
    y = np.arange(H)[:, None].repeat(W, 1)

    # pair A: gradient + checker / bands
    left_A = np.zeros((H, W, 3), np.uint8)
    left_A[..., 0] = (x * 255 // (W - 1))
    left_A[..., 1] = (y * 255 // (H - 1))
    left_A[..., 2] = (((x // 16) + (y // 16)) & 1) * 200
    save("left_A.png", left_A)

    right_A = np.zeros((H, W, 3), np.uint8)
    right_A[..., 0] = ((x // 32) & 1) * 240
    right_A[..., 1] = ((y // 24) & 1) * 200
    right_A[..., 2] = (x ^ y) & 0xFF
    save("right_A.png", right_A)

    # pair B: color bars + stripes / rings
    left_B = np.zeros((H, W, 3), np.uint8)
    bars = [(255, 0, 0), (0, 255, 0), (0, 0, 255), (255, 255, 0), (0, 255, 255), (255, 0, 255), (255, 255, 255), (0, 0, 0)]
    for i, c in enumerate(bars):
        m = (x >= i * W // 8) & (x < (i + 1) * W // 8)
        left_B[m] = c
    stripe = (y // 12) % 2 == 1
    left_B[stripe] = (left_B[stripe] // 2 + 60).clip(0, 255)
    save("left_B.png", left_B)

    right_B = np.zeros((H, W, 3), np.uint8)
    dx = x - W // 2
    dy = y - H // 2
    r = np.sqrt((dx * dx + dy * dy).astype(np.float64))
    ring = (r.astype(int) // 20) % 8
    palette = np.array(bars, dtype=np.uint8)
    right_B = palette[ring]
    right_B[..., 1] = (right_B[..., 1] ^ ((x // 7) & 0x3F))
    save("right_B.png", right_B)

    # pair C: deterministic pseudo-random noise (very sensitive to any corruption)
    rng = np.random.RandomState(0x5EED0001)
    left_C = rng.randint(0, 256, size=(H, W, 3), dtype=np.uint8)
    save("left_C.png", left_C)
    rng = np.random.RandomState(0x5EED0002)
    right_C = rng.randint(0, 256, size=(H, W, 3), dtype=np.uint8)
    save("right_C.png", right_C)


if __name__ == "__main__":
    main()
