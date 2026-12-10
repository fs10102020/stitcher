/// This is copied from Cargokit (which is the official way to use it currently)
/// Details: https://fzyzcjy.github.io/flutter_rust_bridge/manual/integrate/builtin

import 'dart:io';

import 'package:collection/collection.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as path;

import 'android_environment.dart';
import 'cargo.dart';
import 'environment.dart';
import 'options.dart';
import 'rustup.dart';
import 'target.dart';
import 'util.dart';

final _log = Logger('builder');

enum BuildConfiguration {
  debug,
  release,
  profile,
}

extension on BuildConfiguration {
  bool get isDebug => this == BuildConfiguration.debug;
  String get rustName => switch (this) {
        BuildConfiguration.debug => 'debug',
        BuildConfiguration.release => 'release',
        BuildConfiguration.profile => 'release',
      };
}

class BuildException implements Exception {
  final String message;

  BuildException(this.message);

  @override
  String toString() {
    return 'BuildException: $message';
  }
}

class BuildEnvironment {
  final BuildConfiguration configuration;
  final CargokitCrateOptions crateOptions;
  final String targetTempDir;
  final String manifestDir;
  final CrateInfo crateInfo;

  final bool isAndroid;
  final String? androidSdkPath;
  final String? androidNdkVersion;
  final int? androidMinSdkVersion;
  final String? javaHome;

  final String? glibcVersion;

  BuildEnvironment({
    required this.configuration,
    required this.crateOptions,
    required this.targetTempDir,
    required this.manifestDir,
    required this.crateInfo,
    required this.isAndroid,
    this.androidSdkPath,
    this.androidNdkVersion,
    this.androidMinSdkVersion,
    this.javaHome,
    this.glibcVersion,
  });

  static BuildConfiguration parseBuildConfiguration(String value) {
    // XCode configuration adds the flavor to configuration name.
    final firstSegment = value.split('-').first;
    final buildConfiguration = BuildConfiguration.values.firstWhereOrNull(
      (e) => e.name == firstSegment,
    );
    if (buildConfiguration == null) {
      _log.warning('Unknown build configuraiton $value, will assume release');
      return BuildConfiguration.release;
    }
    return buildConfiguration;
  }

  static BuildEnvironment fromEnvironment({
    required bool isAndroid,
  }) {
    final buildConfiguration =
        parseBuildConfiguration(Environment.configuration);
    final manifestDir = Environment.manifestDir;
    final crateOptions = CargokitCrateOptions.load(
      manifestDir: manifestDir,
    );
    final crateInfo = CrateInfo.load(manifestDir);
    return BuildEnvironment(
      configuration: buildConfiguration,
      crateOptions: crateOptions,
      targetTempDir: Environment.targetTempDir,
      manifestDir: manifestDir,
      crateInfo: crateInfo,
      isAndroid: isAndroid,
      androidSdkPath: isAndroid ? Environment.sdkPath : null,
      androidNdkVersion: isAndroid ? Environment.ndkVersion : null,
      androidMinSdkVersion:
          isAndroid ? int.parse(Environment.minSdkVersion) : null,
      javaHome: isAndroid ? Environment.javaHome : null,
    );
  }
}

class RustBuilder {
  final Target target;
  final BuildEnvironment environment;

  RustBuilder({
    required this.target,
    required this.environment,
  });

  void prepare(
    Rustup rustup,
  ) {
    final toolchain = _toolchain;
    final offline = Platform.environment['CARGOKIT_OFFLINE'] == '1';
    var installedTargets = _installedTargetsForToolchain(rustup, toolchain);
    if (installedTargets == null) {
      if (offline) {
        throw BuildException(
            'Cargokit offline mode requires the Rust toolchain to be prepared: $toolchain');
      }
      rustup.installToolchain(toolchain);
      installedTargets = _installedTargetsForToolchain(rustup, toolchain);
    }
    if (toolchain == 'nightly') {
      rustup.installRustSrcForNightly();
    }
    if (installedTargets == null || !installedTargets.contains(target.rust)) {
      if (offline) {
        throw BuildException(
            'Cargokit offline mode requires the Rust target to be prepared: ${target.rust}');
      }
      rustup.installTarget(target.rust, toolchain: toolchain);
    }
    if (environment.glibcVersion != null) {
      if (offline) {
        throw BuildException(
            'Cargokit offline mode cannot install cargo-zigbuild.');
      }
      rustup.installZigBuild(toolchain);
    }
  }

  CargoBuildOptions? get _buildOptions =>
      environment.crateOptions.cargo[environment.configuration];

  String get _toolchain =>
      _buildOptions?.toolchain.name ??
      _readRustToolchainChannel(environment.manifestDir) ??
      'stable';

  static List<String>? _installedTargetsForToolchain(
    Rustup rustup,
    String toolchain,
  ) {
    final cached = rustup.installedTargets(toolchain);
    if (cached != null) return cached;
    // Rustup.installedTargets only enumerates stable/beta/nightly channels;
    // query rustup directly for version-pinned channels from rust-toolchain.toml.
    final executable = Rustup.executablePath() ?? 'rustup';
    final result = Process.runSync(
      executable,
      ['target', 'list', '--toolchain', toolchain, '--installed'],
    );
    if (result.exitCode != 0) return null;
    return result.stdout
        .toString()
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList(growable: false);
  }

  static String? _readRustToolchainChannel(String manifestDir) {
    var current = Directory(manifestDir).absolute;
    for (var depth = 0; depth < 8; depth++) {
      final tomlFile = File(path.join(current.path, 'rust-toolchain.toml'));
      if (tomlFile.existsSync()) {
        final channel = _parseRustToolchainToml(tomlFile.readAsStringSync());
        if (channel != null) return channel;
      }
      final legacyFile = File(path.join(current.path, 'rust-toolchain'));
      if (legacyFile.existsSync()) {
        final content = legacyFile.readAsStringSync().trim();
        if (content.isNotEmpty && !content.contains('\n')) {
          return content;
        }
        final channel = _parseRustToolchainToml(content);
        if (channel != null) return channel;
      }
      final parent = current.parent;
      if (parent.path == current.path) break;
      current = parent;
    }
    return null;
  }

  static String? _parseRustToolchainToml(String contents) {
    for (final rawLine in contents.split(RegExp(r'\r?\n'))) {
      final line = rawLine.split('#').first.trim();
      final match = RegExp(
        r'''^channel\s*=\s*["']([^"']+)["']$''',
      ).firstMatch(line);
      if (match != null) {
        final value = match.group(1)?.trim();
        if (value != null && value.isNotEmpty) return value;
      }
    }
    return null;
  }

  /// Returns the path of directory containing build artifacts.
  Future<String> build() async {
    final extraArgs = _buildOptions?.flags ?? [];
    final manifestPath = path.join(environment.manifestDir, 'Cargo.toml');
    runCommand(
      'rustup',
      [
        'run',
        _toolchain,
        'cargo',
        (target.android == null && environment.glibcVersion != null)
            ? 'zigbuild'
            : 'build',
        ...extraArgs,
        '--manifest-path',
        manifestPath,
        '-p',
        environment.crateInfo.packageName,
        if (!environment.configuration.isDebug) '--release',
        '--target',
        target.rust +
            ((target.android == null && environment.glibcVersion != null)
                ? '.${environment.glibcVersion!}'
                : ""),
        '--target-dir',
        environment.targetTempDir,
        '--locked',
      ],
      environment: {
        ...await _buildEnvironment(),
        'CARGO_NET_OFFLINE': 'true',
        'CARGO_TERM_COLOR': 'never',
        if (Platform.environment['SOURCE_DATE_EPOCH'] != null)
          'SOURCE_DATE_EPOCH': Platform.environment['SOURCE_DATE_EPOCH']!,
      },
    );
    return path.join(
      environment.targetTempDir,
      target.rust,
      environment.configuration.rustName,
    );
  }

  Future<Map<String, String>> _buildEnvironment() async {
    if (target.android == null) {
      return {};
    } else {
      final sdkPath = environment.androidSdkPath;
      final ndkVersion = environment.androidNdkVersion;
      final minSdkVersion = environment.androidMinSdkVersion;
      if (sdkPath == null) {
        throw BuildException('androidSdkPath is not set');
      }
      if (ndkVersion == null) {
        throw BuildException('androidNdkVersion is not set');
      }
      if (minSdkVersion == null) {
        throw BuildException('androidMinSdkVersion is not set');
      }
      final env = AndroidEnvironment(
        sdkPath: sdkPath,
        ndkVersion: ndkVersion,
        minSdkVersion: minSdkVersion,
        targetTempDir: environment.targetTempDir,
        target: target,
      );
      if (!env.ndkIsInstalled() && environment.javaHome != null) {
        if (Platform.environment['CARGOKIT_OFFLINE'] == '1') {
          throw BuildException(
              'Cargokit offline mode requires the Android NDK to be prepared.');
        }
        env.installNdk(javaHome: environment.javaHome!);
      }
      return env.buildEnvironment();
    }
  }
}
