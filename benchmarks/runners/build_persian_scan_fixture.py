#!/usr/bin/env python3
"""Reproduce the two-page, image-only Persian OCR benchmark fixture."""

from __future__ import annotations

import argparse
import json
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont, features
from reportlab.lib.pagesizes import A4
from reportlab.lib.utils import ImageReader
from reportlab.pdfgen.canvas import Canvas


FIXTURE = Path(__file__).resolve().parents[1] / "fixtures" / "ocr" / "persian_scan.json"


def build(output: Path, font: Path) -> None:
    if not features.check_feature("raqm"):
        raise RuntimeError("Pillow must include libraqm for right-to-left shaping.")
    source = json.loads(FIXTURE.read_text(encoding="utf-8"))
    title = ImageFont.truetype(str(font), 76)
    body = ImageFont.truetype(str(font), 52)
    pdf = Canvas(str(output), pagesize=A4, invariant=1)
    pdf.setTitle("AI Station synthetic Persian OCR sample")
    for page in source["pages"]:
        raster = Image.new("RGB", (1488, 2105), "white")
        draw = ImageDraw.Draw(raster)
        draw.text((1320, 175), page["title"], anchor="rt", direction="rtl", font=title, fill="black")
        for index, value in enumerate(page["text"]):
            draw.text(
                (1320, 340 + index * 90), value,
                anchor="rt", direction="rtl", font=body, fill="black",
            )
        for row, values in enumerate([page["headers"], *page["rows"]]):
            top = 720 + row * 100
            for column, value in enumerate(values):
                right = 1320 - column * 380
                draw.rectangle((right - 380, top, right, top + 100), outline="black", width=2)
                draw.text(
                    (right - 27, top + 20), value,
                    anchor="rt", direction="rtl", font=body, fill="black",
                )
        pdf.drawImage(ImageReader(raster), 0, 0, width=A4[0], height=A4[1])
        pdf.showPage()
    pdf.save()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--font", type=Path, required=True, help="DejaVu Sans regular TTF")
    parser.add_argument("--output", type=Path, default=FIXTURE.with_suffix(".pdf"))
    args = parser.parse_args()
    build(args.output, args.font)
