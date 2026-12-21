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

    def test_car_free_paths_are_mild_streets_rough(self):
        # Giardino Oriana Fallaci path vs Via Giuseppe Ripamonti, Milan
        self.assertEqual(cobble_class({"highway": "footway", "footway": "sidewalk", "surface": "sett"}), "mild")
        self.assertEqual(cobble_class({"highway": "tertiary", "surface": "sett"}), "rough")
        self.assertEqual(cobble_class({"highway": "pedestrian", "surface": "unhewn_cobblestone"}), "mild")

    def test_milanese_paving_and_flattened_cobblestone(self):
        # Ride of 20 Dec: Via della Chiusa, Via Olmetto, Via dei Piatti, Via San Maurilio (Milan). Setts with granite
        # strips are mild unless smoothness says otherwise (Filippo, 20 Dec).
        self.assertEqual(cobble_class({"highway": "residential", "surface": "cobblestone:flattened",
                                       "surface_bike": "milanese_paving"}), "mild")
        self.assertEqual(cobble_class({"highway": "residential", "surface": "paving_stones",
                                       "surface_bike": "milanese_paving"}), "mild")
        self.assertEqual(cobble_class({"highway": "residential", "surface": "sett",
                                       "surface_bike": "milanese_paving", "smoothness": "bad"}), "rough")
        # Plain setts stay rough, as before 20 Dec (Via Ripamonti).
        self.assertEqual(cobble_class({"highway": "residential", "surface": "sett", "surface_bike": "milanese_paving"}), "rough")
        self.assertEqual(cobble_class({"highway": "residential", "surface": "cobblestone:flattened"}), "mild")
        self.assertEqual(cobble_class({"highway": "residential", "surface": "milanese_paving"}), "mild")
        self.assertEqual(cobble_class({"highway": "residential", "surface": "cobblestone:lanes"}), "rough")

    def test_the_bike_surface_wins(self):
        # An asphalted strip on a cobbled street is what the bike rides on.
        self.assertIsNone(cobble_class({"highway": "residential", "surface": "sett", "surface_bike": "asphalt"}))
        self.assertEqual(cobble_surface({"surface": "paving_stones", "surface_bike": "milanese_paving"}), "milanese_paving")
        self.assertEqual(cobble_surface({"surface": "cobblestone:flattened"}), "cobblestone:flattened")
        self.assertIsNone(cobble_surface({"surface": "paving_stones"}))

    def test_an_asphalt_street_stays_asphalt(self):
        # Via Laghetto, Milan: surface=asphalt, surface_bike=sett, ridden on asphalt (Filippo, 20 Dec).
        self.assertIsNone(cobble_class({"highway": "residential", "surface": "asphalt", "surface_bike": "sett"}))
        self.assertIsNone(cobble_class({"highway": "residential", "surface": "asphalt", "surface_bike": "milanese_paving"}))

    def test_not_cobbled(self):
        self.assertIsNone(cobble_class({"highway": "footway", "surface": "paving_stones"}))
        self.assertIsNone(cobble_class({"highway": "residential"}))


if __name__ == "__main__":
    unittest.main()
