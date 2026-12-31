"""Bounded, in-memory crops of desktop PNG screenshots."""

import base64
import binascii
from io import BytesIO

from PIL import Image


PNG_DATA_PREFIX = "data:image/png;base64,"
MAX_PNG_BYTES = 32 * 1024 * 1024
MAX_IMAGE_PIXELS = 40_000_000


def crop_desktop_png(data_url: str, x: int, y: int, width: int, height: int) -> str:
    """Return a PNG data URI for the exact rectangle in screenshot pixels."""
    if any(type(value) is not int for value in (x, y, width, height)):
        raise ValueError("Crop coordinates and dimensions must be integers.")
    if x < 0 or y < 0 or width <= 0 or height <= 0:
        raise ValueError("Crop coordinates must be nonnegative and dimensions positive.")
    max_encoded_size = 4 * ((MAX_PNG_BYTES + 2) // 3)
    if not isinstance(data_url, str) or not data_url.startswith(PNG_DATA_PREFIX):
        raise ValueError("Expected a PNG screenshot data URI.")
    if len(data_url) > len(PNG_DATA_PREFIX) + max_encoded_size:
        raise ValueError("PNG screenshot exceeds the byte limit.")
    try:
        source = base64.b64decode(data_url[len(PNG_DATA_PREFIX):], validate=True)
    except (binascii.Error, ValueError) as error:
        raise ValueError("Invalid PNG screenshot encoding.") from error
    if len(source) > MAX_PNG_BYTES:
        raise ValueError("PNG screenshot exceeds the byte limit.")

    try:
        with Image.open(BytesIO(source), formats=["PNG"]) as image:
            if image.width * image.height > MAX_IMAGE_PIXELS:
                raise ValueError("PNG screenshot exceeds the pixel limit.")
            right, bottom = x + width, y + height
            if right > image.width or bottom > image.height:
                raise ValueError("Crop rectangle is outside the screenshot.")
            with image.crop((x, y, right, bottom)) as crop, BytesIO() as output:
                crop.save(output, format="PNG")
                if output.tell() > MAX_PNG_BYTES:
                    raise ValueError("PNG crop exceeds the byte limit.")
                return PNG_DATA_PREFIX + base64.b64encode(output.getbuffer()).decode("ascii")
    except Image.DecompressionBombError as error:
        raise ValueError("PNG screenshot exceeds the pixel limit.") from error
    except (OSError, SyntaxError) as error:
        raise ValueError("Invalid PNG screenshot.") from error
