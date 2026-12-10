import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import 'media_discovery.dart';



/// Resolves Windows Known Folders through the shell API
/// (`SHGetKnownFolderPath`) instead of parsing the registry. The registry
/// lookup remains as the fallback for folders the shell cannot resolve.
class WindowsShellKnownFolderResolver implements WindowsKnownFolderResolver {
  final WindowsKnownFolderResolver registryFallback;

  WindowsShellKnownFolderResolver({
    WindowsKnownFolderResolver? registryFallback,
    Map<String, String>? environment,
  }) : registryFallback =
           registryFallback ??
           WindowsRegistryKnownFolderResolver(
             environment: environment ?? Platform.environment,
           );

  @override
  Future<String?> resolve(String folderId) async {
    final path = queryWindowsKnownFolderPath(folderId);
    if (path != null && path.isNotEmpty) return path;
    return registryFallback.resolve(folderId);
  }
}

/// A query function so tests can inject shell resolutions.
typedef WindowsKnownFolderPathQuery = String? Function(String folderId);

/// Calls `SHGetKnownFolderPath` with the given FOLDERID and returns the
/// canonical path, or `null` when the folder is unavailable or the call
/// fails. Returns `null` off-Windows so adapters fall back to the registry.
String? queryWindowsKnownFolderPath(String folderId) {
  if (!Platform.isWindows) return null;
  final guid = _parseFolderId(folderId);
  if (guid == null) return null;
  try {
    final shell32 = DynamicLibrary.open('shell32.dll');
    final lookup = shell32.lookupFunction<
      Int32 Function(Pointer<Uint8>, Uint32, Pointer<Void>, Pointer<Pointer<Uint16>>),
      int Function(Pointer<Uint8>, int, Pointer<Void>, Pointer<Pointer<Uint16>>)
    >('SHGetKnownFolderPath');
    final guidBuffer = calloc<Uint8>(16);
    final pathPointer = calloc<Pointer<Uint16>>();
    try {
      for (var index = 0; index < 16; index++) {
        guidBuffer[index] = guid[index];
      }
      final result = lookup(guidBuffer, 0, nullptr, pathPointer);
      final rawPointer = pathPointer.value;
      try {
        if (result != 0 || rawPointer == nullptr) return null;
        return _readUtf16(rawPointer);
      } finally {
        if (rawPointer != nullptr) {
          try {
            DynamicLibrary.open('ole32.dll')
                .lookupFunction<
                  Void Function(Pointer<Void>),
                  void Function(Pointer<Void>)
                >('CoTaskMemFree')(rawPointer.cast<Void>());
          } catch (_) {
            // Best-effort release; the OS reclaims leaked process memory.
          }
        }
      }
    } finally {
      calloc.free(guidBuffer);
      calloc.free(pathPointer);
    }
  } catch (_) {
    return null;
  }
}

/// Parses a `{xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx}` FOLDERID into its
/// 16-byte little-endian GUID representation. Exposed for tests.
@visibleForTesting
List<int>? parseFolderIdForTest(String folderId) => _parseFolderId(folderId);

/// Parses a `{xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx}` FOLDERID into its
/// 16-byte little-endian GUID representation.
List<int>? _parseFolderId(String folderId) {
  final digits = folderId.replaceAll(RegExp(r'[{}\-]'), '');
  if (digits.length != 32) return null;
  final bytes = <int>[];
  for (var index = 0; index < 16; index++) {
    final byte = int.tryParse(digits.substring(index * 2, index * 2 + 2), radix: 16);
    if (byte == null) return null;
    bytes.add(byte);
  }
  // GUID layout: data1 (LE u32), data2 (LE u16), data3 (LE u16), data4 (raw).
  return [
    bytes[3], bytes[2], bytes[1], bytes[0], // data1 little-endian
    bytes[5], bytes[4], // data2 little-endian
    bytes[7], bytes[6], // data3 little-endian
    ...bytes.sublist(8),
  ];
}

String? _readUtf16(Pointer<Uint16> pointer) {
  final codeUnits = <int>[];
  var index = 0;
  while (true) {
    final unit = pointer[index];
    if (unit == 0) break;
    codeUnits.add(unit);
    index += 1;
  }
  return String.fromCharCodes(codeUnits);
}
