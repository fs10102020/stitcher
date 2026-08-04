import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher/bridge/stitch_engine_gateway.dart';
import 'package:stitcher_domain/stitcher_domain.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  test(
    'project path resolution never falls back to a cached indexed path',
    () async {
      final storage = _FailingProjectStorage();
      final gateway = FrbStitchEngineGateway(storage);

      await expectLater(
        gateway.resolveProjectPathForTesting('project-id'),
        throwsA(
          isA<StitchEngineException>()
              .having((error) => error.code, 'code', 'project_not_found')
              .having((error) => error.recoverable, 'recoverable', isTrue),
        ),
      );
      expect(storage.resolveCalls, 1);
    },
  );
}

class _FailingProjectStorage implements ProjectStorageService {
  int resolveCalls = 0;

  @override
  Future<String> allocateProjectDirectory() async => '/managed/new';

  @override
  Future<List<ManagedProjectDirectory>> listManagedProjectDirectories() async =>
      const [];

  @override
  Future<String> projectDirectoryForId(String projectId) async {
    resolveCalls += 1;
    throw const PlatformServiceException(
      code: 'project_not_found',
      message: 'Managed project directory was not found.',
    );
  }
}
