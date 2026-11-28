import json
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from select_ios_test_destination import prepare_destination, select_destination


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

    @patch("select_ios_test_destination.time.sleep")
    @patch("select_ios_test_destination.subprocess.check_output")
    def test_retries_discovery_before_creating_a_device(self, check_output, sleep) -> None:
        simulator = "00000000-0000-0000-0000-000000000001"
        check_output.side_effect = [
            "Existing CoreSimulator devices",
            "Xcode listed only placeholders",
            f"{{ platform:iOS Simulator, id:{simulator}, OS:26.5, name:iPhone 17 }}",
        ]

        self.assertEqual(prepare_destination(["xcodebuild"]), f"platform=iOS Simulator,id={simulator}")
        sleep.assert_called_once_with(2)
        self.assertEqual(check_output.call_count, 3)

    @patch("select_ios_test_destination.time.sleep")
    @patch("select_ios_test_destination.subprocess.check_output")
    def test_creates_a_phone_for_an_installed_runtime_and_checks_scheme_eligibility(self, check_output, sleep) -> None:
        simulator = "00000000-0000-0000-0000-000000000002"
        runtime = "com.apple.CoreSimulator.SimRuntime.iOS-26-5"
        device = "com.apple.CoreSimulator.SimDeviceType.iPhone-17"
        check_output.side_effect = [
            "No CoreSimulator devices",
            "Xcode listed only placeholders",
            "Xcode listed only placeholders",
            json.dumps({"runtimes": [{
                "platform": "iOS", "isAvailable": True, "identifier": runtime, "version": "26.5",
                "supportedDeviceTypes": [
                    {"productFamily": "iPad", "name": "iPad", "identifier": "ipad"},
                    {"productFamily": "iPhone", "name": "iPhone 17", "identifier": device},
                ],
            }]}),
            simulator,
            f"{{ platform:iOS Simulator, id:{simulator}, OS:26.5, name:iPhone 17 (CI) }}",
        ]

        self.assertEqual(prepare_destination(["xcodebuild"]), f"platform=iOS Simulator,id={simulator}")
        check_output.assert_any_call(
            ["xcrun", "simctl", "create", "iPhone 17 (CI)", device, runtime], text=True
        )
