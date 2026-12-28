"""Splits the logo into what the launch animation moves on its own.

Usage: prepare.py logo.png out_dir
Writes logo.png (as it is), leaves.png (the leaves without their white veins) and shapes.bin: per leaf, how far each point
is from its edge (negative inside), as 32-bit floats, four to a point, on a grid of half the logo's size with a margin.
"""
import sys
import numpy as np
from PIL import Image
from scipy import ndimage as nd

MARGIN = 256
HUB = (471, 544)

logo = np.asarray(Image.open(sys.argv[1]).convert("RGBA")).astype(np.float32) / 255
out = sys.argv[2]
rgb, alpha = logo[..., :3], logo[..., 3]
size = logo.shape[0]
low, high = rgb.min(2), rgb.max(2)
solid = alpha > 0.6
# Yellow is bright too, so white is what has blue in it.
vein = solid & (low > 0.42)
leaf = solid & ~nd.binary_dilation(vein, iterations=3) & ((high - low) > 0.35)
leaf = nd.binary_opening(leaf, iterations=1)
labels, count = nd.label(leaf)
y, x = np.mgrid[:size, :size]
owners = np.zeros((size, size), np.uint8)
for i in range(1, count + 1):
    part = labels == i
    if part.sum() < 60:
        continue
    cy, cx = nd.center_of_mass(part)
    angle = np.degrees(np.arctan2(-(cy - HUB[1]), cx - HUB[0])) % 360
    owners[part] = 1 if 40 <= angle < 160 else 2 if 160 <= angle < 290 else 3
    print(i, int(part.sum()), round(angle), owners[part].max())

shapes, colors, weights = [], np.zeros_like(rgb), np.zeros((size, size), np.float32)
for owner in (1, 2, 3):
    part = owners == owner
    closed = nd.binary_closing(np.pad(part, 40), structure=nd.generate_binary_structure(2, 1), iterations=26)[40:-40, 40:-40]
    whole = nd.binary_fill_holes(part | (closed & nd.binary_dilation(vein, iterations=4)))
    whole = nd.binary_opening(whole, iterations=4) | part
    wide = np.pad(whole, MARGIN)
    distance = nd.distance_transform_edt(~wide) - nd.distance_transform_edt(wide)
    shapes.append(nd.gaussian_filter(distance.astype(np.float32), 1.2)[::2, ::2])
    # The leaf's own colors, carried in under the veins and a little past its edge.
    inner = nd.binary_erosion(part, iterations=2)
    total, mix = np.zeros((size, size), np.float32), np.zeros_like(rgb)
    for sigma, share in ((4, 1.0), (14, 1e-2), (50, 1e-5)):
        w = nd.gaussian_filter(inner.astype(np.float32), sigma) * share
        total += w
        for c in range(3):
            mix[..., c] += nd.gaussian_filter(rgb[..., c] * inner, sigma) * share
    mix /= np.maximum(total, 1e-12)[..., None]
    near = nd.binary_dilation(whole, iterations=60)
    take = near & (nd.distance_transform_edt(~whole) < np.where(weights > 0, 0.5, 1e9))
    colors[take] = mix[take]
    weights[take] = 1
grid = np.stack(shapes + [np.zeros_like(shapes[0])], -1).astype(np.float32)
grid.tofile(f"{out}/shapes.bin")
Image.fromarray((np.clip(colors, 0, 1) * 255).astype(np.uint8)).save(f"{out}/leaves.png")
Image.fromarray((logo * 255).astype(np.uint8)).save(f"{out}/logo.png")
preview = colors * (np.minimum.reduce([s.repeat(2, 0).repeat(2, 1)[MARGIN:MARGIN + size, MARGIN:MARGIN + size] for s in shapes]) < 0)[..., None]
Image.fromarray((np.clip(preview, 0, 1) * 255).astype(np.uint8)).save(f"{out}/preview.png")
print("grid", grid.shape)
