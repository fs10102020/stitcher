import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

void main() {
  test('progress is bounded, monotonic, and uses the first valid total', () {
    final updates = <VideoImportProgress>[];
    final reporter = VideoImportProgressReporter(
      totalFrameLimit: 10,
      byteQuota: 100,
      onProgress: updates.add,
    );

    reporter.report(extractedFrames: 4, totalFrames: 20, stagedBytes: 120);
    reporter.report(extractedFrames: 2, totalFrames: 5, stagedBytes: 20);

    expect(updates, hasLength(2));
    expect(updates[0].extractedFrames, 4);
    expect(updates[0].totalFrames, 10);
    expect(updates[0].stagedBytes, 100);
    expect(updates[1].extractedFrames, 4);
    expect(updates[1].totalFrames, 10);
    expect(updates[1].stagedBytes, 100);
  });

  test('callback failures do not escape the reporter', () {
    final reporter = VideoImportProgressReporter(
      totalFrameLimit: 10,
      byteQuota: 100,
      onProgress: (_) => throw StateError('consumer failed'),
    );

    expect(
      () => reporter.report(extractedFrames: 1, totalFrames: 2, stagedBytes: 3),
      returnsNormally,
    );
  });
}
