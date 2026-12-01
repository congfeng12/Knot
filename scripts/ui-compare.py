#!/usr/bin/env python3
"""Compare a Knot window screenshot against a Nimble reference screenshot.

Usage:
    python3 scripts/ui-compare.py REFERENCE.png ACTUAL.png OUT_PREFIX

The script crops both images to the visible window (largest non-black region),
scales the actual screenshot to the reference size, and writes:

    <OUT_PREFIX>-side-by-side.png   reference | actual
    <OUT_PREFIX>-diff.png           per-pixel absolute difference heatmap
    <OUT_PREFIX>-report.txt         region-level mean absolute error

It is used by the P5 "pixel comparison" pass of the Nimble parity work.
"""
import sys
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageOps, ImageStat


def window_bbox(image: Image.Image, threshold: int = 24) -> tuple[int, int, int, int]:
    """Bounding box of the window: everything that is not the dark backdrop."""
    gray = ImageOps.grayscale(image)
    mask = gray.point(lambda value: 255 if value > threshold else 0)
    bbox = mask.getbbox()
    if bbox is None:
        return (0, 0, image.width, image.height)
    # Trim the soft shadow: use the largest fully-opaque plateau around the box.
    return bbox


def normalize(reference: Image.Image, actual: Image.Image) -> tuple[Image.Image, Image.Image]:
    ref_box = window_bbox(reference)
    act_box = window_bbox(actual)
    ref = reference.crop(ref_box)
    act = actual.crop(act_box)
    if act.size != ref.size:
        act = act.resize(ref.size, Image.LANCZOS)
    return ref.convert("RGB"), act.convert("RGB")


def region_error(ref: Image.Image, act: Image.Image, box: tuple[int, int, int, int]) -> float:
    diff = ImageChops.difference(ref.crop(box), act.crop(box))
    stat = ImageStat.Stat(diff)
    return sum(stat.mean) / len(stat.mean)


def main() -> int:
    if len(sys.argv) != 4:
        print(__doc__)
        return 2
    reference_path, actual_path, prefix = sys.argv[1:4]
    reference = Image.open(reference_path)
    actual = Image.open(actual_path)
    ref, act = normalize(reference, actual)

    side = Image.new("RGB", (ref.width * 2 + 8, ref.height), (24, 24, 24))
    side.paste(ref, (0, 0))
    side.paste(act, (ref.width + 8, 0))
    side.save(f"{prefix}-side-by-side.png")

    diff = ImageChops.difference(ref, act)
    diff = ImageOps.autocontrast(ImageOps.grayscale(diff)).convert("RGB")
    diff.save(f"{prefix}-diff.png")

    # Region breakdown: toolbar, sidebar, main area, bottom area.
    w, h = ref.size
    regions = {
        "toolbar (top 52pt)": (0, 0, w, int(h * 0.08)),
        "sidebar (left 20%)": (0, int(h * 0.08), int(w * 0.2), h),
        "main area": (int(w * 0.2), int(h * 0.08), w, h),
        "whole window": (0, 0, w, h),
    }
    lines = [f"reference: {reference_path} {reference.size}", f"actual: {actual_path} {actual.size}",
             f"normalised: {ref.size}", ""]
    for name, box in regions.items():
        lines.append(f"{name:24s} MAE {region_error(ref, act, box):6.2f}")
    report = "\n".join(lines) + "\n"
    Path(f"{prefix}-report.txt").write_text(report)
    print(report)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
