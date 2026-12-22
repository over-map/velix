import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "stages"))
try:
    from common import cobble_class, cobble_surface  # needs pyyaml (tools image)
except ImportError:  # pragma: no cover
    cobble_class = None


@unittest.skipIf(cobble_class is None, "run in the tools image")
class CobbleClass(unittest.TestCase):
    def test_smoothness_decides_where_tagged(self):
        self.assertEqual(cobble_class({"highway": "tertiary", "surface": "sett", "smoothness": "good"}), "smooth")
        self.assertEqual(cobble_class({"highway": "tertiary", "surface": "sett", "smoothness": "intermediate"}), "mild")
        self.assertEqual(cobble_class({"highway": "footway", "surface": "sett", "smoothness": "bad"}), "rough")

    def test_big_stone_rough_on_streets_mild_off_them(self):
        # Filippo, 22 Dec: paving stones and milanese paving are the worst (Via Bocchetto, Via San Maurilio).
        self.assertEqual(cobble_class({"highway": "residential", "surface": "paving_stones"}), "rough")
        self.assertEqual(cobble_class({"highway": "residential", "surface": "paving_stones",
                                       "surface_bike": "milanese_paving"}), "rough")
        self.assertEqual(cobble_class({"highway": "residential", "surface": "milanese_paving"}), "rough")
        self.assertEqual(cobble_class({"highway": "residential", "surface": "sett", "surface_bike": "milanese_paving"}), "rough")
        self.assertEqual(cobble_class({"highway": "tertiary", "surface": "unhewn_cobblestone"}), "rough")
        self.assertEqual(cobble_class({"highway": "pedestrian", "surface": "unhewn_cobblestone"}), "mild")
        self.assertEqual(cobble_class({"highway": "pedestrian", "surface": "paving_stones",
                                       "surface_bike": "milanese_paving"}), "mild")
        # Via Armorari: paving stones the mapper rated intermediate.
        self.assertEqual(cobble_class({"highway": "residential", "surface": "paving_stones",
                                       "smoothness": "intermediate"}), "mild")

    def test_setts_and_cobbles_are_mild(self):
        # Filippo, 22 Dec: Via delle Asole, Via Cardinale Federico, Piazza Santa Maria Beltrade.
        self.assertEqual(cobble_class({"highway": "residential", "surface": "sett"}), "mild")
        self.assertEqual(cobble_class({"highway": "residential", "surface": "sett", "surface_bike": "sett"}), "mild")
        self.assertEqual(cobble_class({"highway": "tertiary", "surface": "cobblestone"}), "mild")
        self.assertEqual(cobble_class({"highway": "residential", "surface": "cobblestone:flattened"}), "mild")
        self.assertEqual(cobble_class({"highway": "footway", "footway": "sidewalk", "surface": "sett"}), "mild")
        # Via Ripamonti by Via Soave: setts rated bad stay rough.
        self.assertEqual(cobble_class({"highway": "tertiary", "surface": "sett", "smoothness": "bad"}), "rough")

    def test_the_bike_surface_wins(self):
        # An asphalted strip on a cobbled street is what the bike rides on.
        self.assertIsNone(cobble_class({"highway": "residential", "surface": "sett", "surface_bike": "asphalt"}))
        self.assertEqual(cobble_surface({"surface": "paving_stones", "surface_bike": "milanese_paving"}), "milanese_paving")
        self.assertEqual(cobble_surface({"surface": "cobblestone:flattened"}), "cobblestone:flattened")
        self.assertEqual(cobble_surface({"highway": "residential", "surface": "paving_stones"}), "paving_stones")
        self.assertIsNone(cobble_surface({"highway": "pedestrian", "surface": "paving_stones"}))

    def test_an_asphalt_street_stays_asphalt(self):
        # Via Laghetto, Milan: surface=asphalt, surface_bike=sett, ridden on asphalt (Filippo, 20 Dec).
        self.assertIsNone(cobble_class({"highway": "residential", "surface": "asphalt", "surface_bike": "sett"}))
        self.assertIsNone(cobble_class({"highway": "residential", "surface": "asphalt", "surface_bike": "milanese_paving"}))

    def test_not_cobbled(self):
        self.assertIsNone(cobble_class({"highway": "footway", "surface": "paving_stones"}))
        self.assertIsNone(cobble_class({"highway": "residential"}))


if __name__ == "__main__":
    unittest.main()
