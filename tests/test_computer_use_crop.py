import base64
from io import BytesIO
import unittest
from unittest.mock import patch

try:
    from PIL import Image
except ModuleNotFoundError:
    Image = None
else:
    from apps.voice.webui import station_desktop_crop as desktop


@unittest.skipIf(Image is None, "Pillow is installed in the Open WebUI environment")
class DesktopCropTests(unittest.TestCase):
    def setUp(self):
        with Image.new("RGBA", (4, 3), (5, 10, 15, 255)) as screenshot, BytesIO() as buffer:
            screenshot.putpixel((2, 1), (10, 20, 30, 127))
            screenshot.putpixel((3, 2), (90, 80, 70, 255))
            screenshot.save(buffer, format="PNG")
            self.screenshot = desktop.PNG_DATA_PREFIX + base64.b64encode(buffer.getvalue()).decode("ascii")

    def test_crops_exact_geometry_and_keeps_pixel_colors(self):
        result = desktop.crop_desktop_png(self.screenshot, 2, 1, 2, 2)
        self.assertTrue(result.startswith(desktop.PNG_DATA_PREFIX))
        decoded = base64.b64decode(result.removeprefix(desktop.PNG_DATA_PREFIX), validate=True)
        with Image.open(BytesIO(decoded)) as image:
            self.assertEqual(image.format, "PNG")
            self.assertEqual(image.size, (2, 2))
            self.assertEqual(image.getpixel((0, 0)), (10, 20, 30, 127))
            self.assertEqual(image.getpixel((1, 1)), (90, 80, 70, 255))
        self.assertTrue(desktop.crop_desktop_png(self.screenshot, 0, 0, 4, 3))

    def test_rejects_invalid_coordinates_and_dimensions(self):
        for rectangle in ((-1, 0, 1, 1), (0, -1, 1, 1), (0, 0, 0, 1), (0, 0, 1, -1),
                          (False, 0, 1, 1), (0, 0, True, 1), (0, 0, 1.0, 1),
                          (4, 0, 1, 1), (0, 3, 1, 1), (3, 2, 2, 2)):
            with self.subTest(rectangle=rectangle), self.assertRaises(ValueError):
                desktop.crop_desktop_png(self.screenshot, *rectangle)

    def test_rejects_wrong_type_invalid_encoding_and_corrupt_png(self):
        wrong_format = self.screenshot.replace("image/png", "image/jpeg", 1)
        for value in (None, wrong_format, desktop.PNG_DATA_PREFIX + "!!!", desktop.PNG_DATA_PREFIX + "AAAA"):
            with self.subTest(value=value), self.assertRaises(ValueError):
                desktop.crop_desktop_png(value, 0, 0, 1, 1)
        with Image.new("RGB", (1, 1)) as image, BytesIO() as buffer:
            image.save(buffer, format="JPEG")
            disguised = desktop.PNG_DATA_PREFIX + base64.b64encode(buffer.getvalue()).decode("ascii")
        with self.assertRaises(ValueError):
            desktop.crop_desktop_png(disguised, 0, 0, 1, 1)

    def test_enforces_byte_and_pixel_limits(self):
        with patch.object(desktop, "MAX_PNG_BYTES", 12), self.assertRaisesRegex(ValueError, "byte limit"):
            desktop.crop_desktop_png(self.screenshot, 0, 0, 1, 1)
        with patch.object(desktop, "MAX_IMAGE_PIXELS", 11), self.assertRaisesRegex(ValueError, "pixel limit"):
            desktop.crop_desktop_png(self.screenshot, 0, 0, 1, 1)
