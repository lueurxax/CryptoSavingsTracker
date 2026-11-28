import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from select_ios_test_destination import select_destination


class SelectIOSTestDestinationTests(unittest.TestCase):
    def test_selects_compact_iphone_on_newest_eligible_runtime(self) -> None:
        output = """
Available destinations for the test scheme:
    { platform:iOS Simulator, id:00000000-0000-0000-0000-000000000001, OS:26.5, name:iPhone 16e }
    { platform:iOS Simulator, id:00000000-0000-0000-0000-000000000002, OS:26.10, name:iPhone 17 }
    { platform:iOS Simulator, id:00000000-0000-0000-0000-000000000003, OS:26.10, name:iPhone 17 Pro Max }
    { platform:iOS Simulator, id:00000000-0000-0000-0000-000000000004, OS:26.11, name:iPad (A16) }
Ineligible destinations for the test scheme:
    { platform:iOS Simulator, id:00000000-0000-0000-0000-000000000005, OS:27.0, name:iPhone 18 }
"""
        self.assertEqual(
            select_destination(output),
            "platform=iOS Simulator,id=00000000-0000-0000-0000-000000000002",
        )

    def test_fails_when_only_placeholders_and_non_iphones_are_available(self) -> None:
        output = """
Destinations compatible with the test scheme:
    { platform:iOS Simulator, id:dvtdevice-DVTiOSDeviceSimulatorPlaceholder, name:Any iOS Simulator Device }
    { platform:iOS, id:00000000-0000-0000-0000-000000000001, OS:26.5, name:iPhone 17 }
    { platform:iOS Simulator, id:00000000-0000-0000-0000-000000000002, OS:26.5, name:iPad (A16) }
"""
        with self.assertRaisesRegex(ValueError, "No compatible iPhone simulator"):
            select_destination(output)
