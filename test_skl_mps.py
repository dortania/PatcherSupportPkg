"""Exercise the checked-in development payload in memory, without a GPU or signing identity."""

import unittest
from pathlib import Path

from skl_mps import KERNELS, fix_msl, source_pairs, transform_build_input


DRIVER = (
    Path(__file__).resolve().parent
    / "Universal-Binaries/12.5-25/System/Library/Extensions"
    / "AppleIntelSKLGraphicsMTLDriver.bundle/Contents/MacOS"
    / "AppleIntelSKLGraphicsMTLDriver"
)


class SkylakeMPSTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.original = DRIVER.read_bytes()
        cls.updated = transform_build_input(cls.original)

    def test_only_the_known_declarations_change(self):
        self.assertEqual(len(self.updated), len(self.original))
        pairs = list(source_pairs(self.original))
        self.assertEqual({name for name, _, _ in pairs}, set(KERNELS))
        self.assertEqual(len(pairs), 9)
        restored = self.updated
        for name, old, new in pairs:
            with self.subTest(kernel=name):
                self.assertEqual(old.count(b'__asm("air.convert.'), 4)
                self.assertNotIn(b"__asm(", new)
                self.assertEqual(len(old), len(new))
                self.assertEqual(self.original.index(old), self.updated.index(new))
                self.assertEqual(self.updated.count(new), 1)
                before, after = old.splitlines(keepends=True), new.splitlines(keepends=True)
                self.assertEqual(len(before), len(after))
                changed = [(x, y) for x, y in zip(before, after) if x != y]
                self.assertEqual(len(changed), 4)
                for x, y in changed:
                    self.assertIn(b'__asm("air.convert.', x)
                    self.assertTrue(y.startswith(b"inline "))
                    self.assertEqual(len(x), len(y))
                restored = restored.replace(new, old, 1)
        self.assertTrue(restored == self.original, "bytes outside the matched sources changed")

    def test_unknown_or_already_converted_input(self):
        for _, old, new in source_pairs(self.original):
            self.assertEqual(fix_msl(old + b" "), old + b" ")
            self.assertEqual(fix_msl(new), new)
        for unexpected in (self.original[:-1], self.updated):
            with self.assertRaises(ValueError):
                transform_build_input(unexpected)


if __name__ == "__main__":
    unittest.main()
