import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher_domain/stitcher_domain.dart';

void main() {
  test('video selection JSON maps frame indices back to opaque IDs', () {
    final result = VideoKeyframeSelectionResult.fromJson({
      'inputFrameCount': 3,
      'removedDuplicateCount': 1,
      'selectedFrameIds': ['frame-a', 'frame-c'],
      'selection': {
        'inputFrameCount': 3,
        'removedDuplicateCount': 1,
        'selectedFrameIndices': [0, 2],
        'segments': [
          {
            'direction': 'forward',
            'keyframeIndices': [0, 2],
            'startTimestampMs': 0,
            'endTimestampMs': 800,
          },
        ],
        'boundaries': [
          {
            'kind': 'pause',
            'fromFrameIndex': 0,
            'toFrameIndex': 1,
            'timestampMs': 400,
            'durationMs': 400,
            'fromDirection': 'unknown',
            'toDirection': 'forward',
          },
        ],
        'pairDecisions': [
          {
            'comparison': 'motionProbe',
            'fromFrameIndex': 0,
            'toFrameIndex': 2,
            'fromTimestampMs': 0,
            'toTimestampMs': 800,
            'sampledDifference': 0.25,
            'alignment': null,
            'offsetY': 80,
            'overlapRatio': 0.6,
            'direction': 'forward',
            'decision': 'selectedHealthyOverlap',
          },
        ],
      },
    }, inputFrameIds: const ['frame-a', 'frame-b', 'frame-c']);

    expect(result.selectedFrameIds, ['frame-a', 'frame-c']);
    expect(result.segments.single.frameIds, ['frame-a', 'frame-c']);
    expect(result.boundaries.single.toFrameId, 'frame-b');
    expect(result.pairEvidence.single.offsetY, 80);
  });

  test('video selection rejects mismatched opaque IDs', () {
    expect(
      () => VideoKeyframeSelectionResult.fromJson({
        'inputFrameCount': 2,
        'removedDuplicateCount': 0,
        'selectedFrameIds': ['unknown'],
        'selection': {
          'selectedFrameIndices': [0],
          'segments': <Object?>[],
          'boundaries': <Object?>[],
          'pairDecisions': <Object?>[],
        },
      }, inputFrameIds: const ['frame-a', 'frame-b']),
      throwsFormatException,
    );
  });
}
