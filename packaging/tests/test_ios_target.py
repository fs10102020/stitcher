import json
import plistlib
import re
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path

PACKAGING = Path(__file__).resolve().parents[1]
ROOT = PACKAGING.parent
IOS_DIR = ROOT / "apps" / "stitcher" / "ios"
STITCHER_IOS_DIR = ROOT / "packages" / "stitcher_ios"
RUST_BUILDER_IOS_DIR = ROOT / "apps" / "stitcher" / "rust_builder" / "ios"
PNG_MAGIC = b"\x89PNG\r\n\x1a\n"


class IOSTargetTests(unittest.TestCase):
    def test_info_plist_and_app_framework_plist(self) -> None:
        info_plist_path = IOS_DIR / "Runner" / "Info.plist"
        app_framework_plist_path = IOS_DIR / "Flutter" / "AppFrameworkInfo.plist"
        example_plist_path = STITCHER_IOS_DIR / "ios" / "Info.plist.example"

        self.assertTrue(info_plist_path.is_file(), f"Missing {info_plist_path}")
        self.assertTrue(
            app_framework_plist_path.is_file(),
            f"Missing {app_framework_plist_path}",
        )

        with info_plist_path.open("rb") as handle:
            info = plistlib.load(handle)
        with app_framework_plist_path.open("rb") as handle:
            app_framework = plistlib.load(handle)
        with example_plist_path.open("rb") as handle:
            example_info = plistlib.load(handle)

        self.assertEqual(info.get("CFBundleDisplayName"), "Stitcher")
        self.assertEqual(info.get("CFBundleName"), "stitcher")
        self.assertEqual(info.get("CFBundleShortVersionString"), "$(FLUTTER_BUILD_NAME)")
        self.assertEqual(info.get("CFBundleVersion"), "$(FLUTTER_BUILD_NUMBER)")
        self.assertTrue(info.get("LSRequiresIPhoneOS"))

        photo_usage = info.get("NSPhotoLibraryUsageDescription")
        photo_add_usage = info.get("NSPhotoLibraryAddUsageDescription")
        self.assertIsInstance(photo_usage, str)
        self.assertTrue(photo_usage.strip())
        self.assertEqual(photo_usage, example_info.get("NSPhotoLibraryUsageDescription"))
        self.assertIsInstance(photo_add_usage, str)
        self.assertTrue(photo_add_usage.strip())

        self.assertEqual(info.get("UILaunchStoryboardName"), "LaunchScreen")
        self.assertEqual(info.get("UIMainStoryboardFile"), "Main")
        orientations = info.get("UISupportedInterfaceOrientations")
        self.assertIsInstance(orientations, list)
        self.assertIn("UIInterfaceOrientationPortrait", orientations)

        scene_manifest = info.get("UIApplicationSceneManifest")
        self.assertIsInstance(scene_manifest, dict)
        configs = scene_manifest["UISceneConfigurations"]["UIWindowSceneSessionRoleApplication"]
        self.assertEqual(configs[0]["UISceneDelegateClassName"], "$(PRODUCT_MODULE_NAME).SceneDelegate")
        self.assertEqual(configs[0]["UISceneStoryboardFile"], "Main")

        self.assertEqual(app_framework.get("CFBundleExecutable"), "App")
        self.assertEqual(app_framework.get("CFBundlePackageType"), "FMWK")
        self.assertEqual(app_framework.get("CFBundleIdentifier"), "io.flutter.flutter.app")

    def test_podfile_and_xcconfigs(self) -> None:
        podfile = (IOS_DIR / "Podfile").read_text(encoding="utf-8")
        self.assertRegex(podfile, r"(?m)^platform\s+:ios,\s*'14\.0'")
        self.assertIn("ENV['COCOAPODS_DISABLE_STATS'] = 'true'", podfile)
        self.assertIn("use_frameworks!", podfile)
        self.assertIn(
            "flutter_install_all_ios_pods File.dirname(File.realpath(__FILE__))",
            podfile,
        )
        self.assertIn("flutter_additional_ios_build_settings(target)", podfile)

        debug_xcconfig = (IOS_DIR / "Flutter" / "Debug.xcconfig").read_text(encoding="utf-8")
        release_xcconfig = (IOS_DIR / "Flutter" / "Release.xcconfig").read_text(encoding="utf-8")
        self.assertIn('#include "Generated.xcconfig"', debug_xcconfig)
        self.assertIn('#include? "Pods/Target Support Files/Pods-Runner/Pods-Runner.debug.xcconfig"', debug_xcconfig)
        self.assertIn('#include "Generated.xcconfig"', release_xcconfig)
        self.assertIn('#include? "Pods/Target Support Files/Pods-Runner/Pods-Runner.release.xcconfig"', release_xcconfig)

    def test_xcode_project_workspace_and_scheme(self) -> None:
        pbxproj = (IOS_DIR / "Runner.xcodeproj" / "project.pbxproj").read_text(encoding="utf-8")
        self.assertEqual(len(re.findall(r"IPHONEOS_DEPLOYMENT_TARGET = 14\.0;", pbxproj)), 3)
        self.assertNotIn("IPHONEOS_DEPLOYMENT_TARGET = 13.0;", pbxproj)
        self.assertEqual(
            len(re.findall(r"PRODUCT_BUNDLE_IDENTIFIER = com\.stitcher\.stitcher;", pbxproj)),
            3,
        )
        self.assertEqual(len(re.findall(r'DEVELOPMENT_TEAM = "";', pbxproj)), 3)
        self.assertIn("SWIFT_VERSION = 5.0;", pbxproj)
        self.assertIn("path = Flutter/Debug.xcconfig;", pbxproj)
        self.assertIn("path = Flutter/Release.xcconfig;", pbxproj)
        self.assertIn('xcode_backend.sh\\" build', pbxproj)
        self.assertIn('xcode_backend.sh\\" embed_and_thin', pbxproj)
        for required_ref in (
            "AppDelegate.swift",
            "SceneDelegate.swift",
            "Runner-Bridging-Header.h",
            "Main.storyboard",
            "LaunchScreen.storyboard",
            "Assets.xcassets",
            "Info.plist",
        ):
            self.assertIn(required_ref, pbxproj)

        scheme_path = (
            IOS_DIR / "Runner.xcodeproj" / "xcshareddata" / "xcschemes" / "Runner.xcscheme"
        )
        scheme_root = ET.parse(scheme_path).getroot()
        self.assertEqual(scheme_root.tag, "Scheme")
        self.assertTrue(
            any(
                node.get("BlueprintName") == "Runner"
                for node in scheme_root.findall(".//BuildableReference")
            )
        )

        workspace_path = IOS_DIR / "Runner.xcworkspace" / "contents.xcworkspacedata"
        workspace_root = ET.parse(workspace_path).getroot()
        self.assertEqual(workspace_root.tag, "Workspace")
        self.assertTrue(
            any(
                node.get("location") == "group:Runner.xcodeproj"
                for node in workspace_root.findall(".//FileRef")
            )
        )

    def test_swift_runner_sources_storyboards_and_assets(self) -> None:
        app_delegate = (IOS_DIR / "Runner" / "AppDelegate.swift").read_text(encoding="utf-8")
        self.assertIn("@main", app_delegate)
        self.assertIn("@objc class AppDelegate: FlutterAppDelegate", app_delegate)
        self.assertIn("GeneratedPluginRegistrant.register(with:", app_delegate)

        scene_delegate = (IOS_DIR / "Runner" / "SceneDelegate.swift").read_text(encoding="utf-8")
        self.assertIn("class SceneDelegate: FlutterSceneDelegate", scene_delegate)

        bridging_header = (IOS_DIR / "Runner" / "Runner-Bridging-Header.h").read_text(
            encoding="utf-8"
        )
        self.assertIn('#import "GeneratedPluginRegistrant.h"', bridging_header)

        for storyboard_name in ("LaunchScreen.storyboard", "Main.storyboard"):
            storyboard = IOS_DIR / "Runner" / "Base.lproj" / storyboard_name
            self.assertEqual(ET.parse(storyboard).getroot().tag, "document")

        for asset_dir_name in ("AppIcon.appiconset", "LaunchImage.imageset"):
            asset_dir = IOS_DIR / "Runner" / "Assets.xcassets" / asset_dir_name
            contents = json.loads((asset_dir / "Contents.json").read_text(encoding="utf-8"))
            images = contents.get("images", [])
            self.assertTrue(images, f"{asset_dir_name} must list images")
            for image in images:
                filename = image.get("filename")
                self.assertTrue(filename, f"Missing filename in {asset_dir_name}")
                image_path = asset_dir / filename
                self.assertTrue(image_path.is_file(), f"Missing asset file {image_path}")
                self.assertTrue(
                    image_path.read_bytes().startswith(PNG_MAGIC),
                    f"Asset {image_path} is not a valid PNG",
                )

    def test_stitcher_ios_and_cargokit_podspecs(self) -> None:
        pubspec = (STITCHER_IOS_DIR / "pubspec.yaml").read_text(encoding="utf-8")
        self.assertRegex(pubspec, r"(?m)^\s+pluginClass:\s*StitcherIosPlugin\s*$")

        plugin_swift = (
            STITCHER_IOS_DIR / "ios" / "Classes" / "StitcherIosPlugin.swift"
        ).read_text(encoding="utf-8")
        self.assertRegex(
            plugin_swift,
            r"public\s+(?:final\s+)?class\s+StitcherIosPlugin\s*:\s*NSObject,\s*FlutterPlugin",
        )

        podspec = (STITCHER_IOS_DIR / "ios" / "stitcher_ios.podspec").read_text(
            encoding="utf-8"
        )
        self.assertIn("s.name             = 'stitcher_ios'", podspec)
        self.assertIn("s.source_files     = 'Classes/**/*'", podspec)
        self.assertIn("s.dependency       'Flutter'", podspec)
        self.assertIn("s.platform         = :ios, '14.0'", podspec)
        self.assertIn("s.swift_version    = '5.0'", podspec)
        self.assertIn("'DEFINES_MODULE' => 'YES'", podspec)
        self.assertIn("../LICENSE", podspec)
        self.assertTrue((STITCHER_IOS_DIR / "LICENSE").is_file())

        bridge_podspec = (RUST_BUILDER_IOS_DIR / "stitch_bridge.podspec").read_text(
            encoding="utf-8"
        )
        self.assertIn("s.name             = 'stitch_bridge'", bridge_podspec)
        self.assertIn("s.platform = :ios", bridge_podspec)
        self.assertIn("s.swift_version = '5.0'", bridge_podspec)
        self.assertIn("cargokit/build_pod.sh", bridge_podspec)
        self.assertIn("libstitch_bridge.a", bridge_podspec)

    def test_swift_dart_method_channel_contract_and_app_wiring(self) -> None:
        plugin_swift = (
            STITCHER_IOS_DIR / "ios" / "Classes" / "StitcherIosPlugin.swift"
        ).read_text(encoding="utf-8")
        dart_adapter = (
            STITCHER_IOS_DIR / "lib" / "stitcher_ios.dart"
        ).read_text(encoding="utf-8")

        channel = "com.crossplatformstitch/ios_media"
        self.assertIn(f'"{channel}"', plugin_swift)
        self.assertIn(f"'{channel}'", dart_adapter)
        self.assertRegex(plugin_swift, r"contractVersion\s*=\s*1\b")
        self.assertRegex(dart_adapter, r"contractVersion\s*=\s*1\b")

        for method_name in ("getCapabilities", "pickPhotos"):
            self.assertIn(f'"{method_name}"', plugin_swift)
            self.assertIn(f"'{method_name}'", dart_adapter)

        for key in (
            "contractVersion",
            "allowMultiple",
            "maximum",
            "id",
            "displayName",
            "localPath",
            "originalReference",
            "mimeType",
            "byteLength",
        ):
            self.assertIn(f'"{key}"', plugin_swift)
            self.assertIn(f"'{key}'", dart_adapter)

        app_pubspec = (ROOT / "apps" / "stitcher" / "pubspec.yaml").read_text(encoding="utf-8")
        self.assertRegex(
            app_pubspec,
            r"(?ms)stitcher_ios:\s*\n\s+path:\s*\.\./\.\./packages/stitcher_ios",
        )
        main_dart = (ROOT / "apps" / "stitcher" / "lib" / "main.dart").read_text(encoding="utf-8")
        self.assertIn("package:stitcher_ios/stitcher_ios.dart", main_dart)
        self.assertIn("TargetPlatform.iOS => await createIosPlatformServices()", main_dart)


if __name__ == "__main__":
    unittest.main()
