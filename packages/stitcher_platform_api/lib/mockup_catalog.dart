import 'advanced_services.dart';

/// Built-in cross-platform catalog of procedural device mockups rendered by
/// Rust `stitch_render::mockup`.
///
/// Dimensions and screen safe rectangles must match
/// `crates/stitch_render/src/mockup.rs` exactly.
class BuiltInDeviceMockupCatalogService implements DeviceMockupCatalogService {
  const BuiltInDeviceMockupCatalogService();

  static const List<DeviceMockupDefinition> builtInDefinitions = [
    DeviceMockupDefinition(
      id: 'phone-portrait',
      label: 'Phone (Portrait)',
      frameWidth: 800,
      frameHeight: 1600,
      screenLeft: 56,
      screenTop: 56,
      screenWidth: 688,
      screenHeight: 1488,
      cornerRadius: 68,
    ),
    DeviceMockupDefinition(
      id: 'tablet-landscape',
      label: 'Tablet (Landscape)',
      frameWidth: 1600,
      frameHeight: 1120,
      screenLeft: 64,
      screenTop: 64,
      screenWidth: 1472,
      screenHeight: 992,
      cornerRadius: 36,
    ),
    DeviceMockupDefinition(
      id: 'browser-window',
      label: 'Browser Window',
      frameWidth: 1600,
      frameHeight: 1120,
      screenLeft: 48,
      screenTop: 112,
      screenWidth: 1504,
      screenHeight: 960,
      cornerRadius: 16,
    ),
    DeviceMockupDefinition(
      id: 'desktop-laptop',
      label: 'Desktop Laptop',
      frameWidth: 1800,
      frameHeight: 1160,
      screenLeft: 188,
      screenTop: 72,
      screenWidth: 1424,
      screenHeight: 890,
      cornerRadius: 18,
    ),
  ];

  @override
  List<DeviceMockupDefinition> get definitions => builtInDefinitions;
}
