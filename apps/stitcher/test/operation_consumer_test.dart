import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:stitcher/application/operation_consumer.dart';
import 'package:stitcher_domain/stitcher_domain.dart';

void main() {
  test('requires a succeeded terminal event', () async {
    final stream = StreamController<OperationStatus>();
    final consumer = OperationConsumer(
      stream: stream.stream,
      cancelOperation: (_) async {},
      statusOf: (status) => status,
      onValue: (_) {},
      onStatus: (_) {},
      incompleteCode: 'analysis_incomplete',
      incompleteMessage: 'Analysis ended without a result.',
    );

    stream.add(
      const OperationStatus(
        operationId: 'operation-1',
        phase: OperationPhase.running,
      ),
    );
    await stream.close();

    await expectLater(
      consumer.future,
      throwsA(
        isA<StitchEngineException>().having(
          (error) => error.code,
          'code',
          'analysis_incomplete',
        ),
      ),
    );
  });

  test('cancellation reaches Rust and completes the consumer', () async {
    final stream = StreamController<OperationStatus>();
    String? cancelledOperation;
    final consumer = OperationConsumer(
      stream: stream.stream,
      cancelOperation: (operationId) async {
        cancelledOperation = operationId;
      },
      statusOf: (status) => status,
      onValue: (_) {},
      onStatus: (_) {},
      incompleteCode: 'analysis_incomplete',
      incompleteMessage: 'Analysis ended without a result.',
    );
    stream.add(
      const OperationStatus(
        operationId: 'operation-2',
        phase: OperationPhase.running,
      ),
    );
    await Future<void>.delayed(Duration.zero);

    await consumer.cancel();

    expect(cancelledOperation, 'operation-2');
    await expectLater(consumer.future, throwsA(isA<StitchEngineException>()));
  });

  test(
    'cancellation waits for the operation ID before cancelling Rust',
    () async {
      final stream = StreamController<OperationStatus>();
      String? cancelledOperation;
      final consumer = OperationConsumer(
        stream: stream.stream,
        cancelOperation: (operationId) async {
          cancelledOperation = operationId;
        },
        statusOf: (status) => status,
        onValue: (_) {},
        onStatus: (_) {},
        incompleteCode: 'analysis_incomplete',
        incompleteMessage: 'Analysis ended without a result.',
      );

      final cancellation = consumer.cancel();
      await Future<void>.delayed(Duration.zero);
      expect(cancelledOperation, isNull);
      stream.add(
        const OperationStatus(
          operationId: 'operation-delayed',
          phase: OperationPhase.running,
        ),
      );

      await cancellation;
      expect(cancelledOperation, 'operation-delayed');
      await expectLater(consumer.future, throwsA(isA<StitchEngineException>()));
    },
  );

  test('success completes exactly once', () async {
    final stream = StreamController<OperationStatus>();
    var updates = 0;
    final consumer = OperationConsumer(
      stream: stream.stream,
      cancelOperation: (_) async {},
      statusOf: (status) => status,
      onValue: (_) {},
      onStatus: (_) => updates += 1,
      incompleteCode: 'analysis_incomplete',
      incompleteMessage: 'Analysis ended without a result.',
    );

    stream.add(
      const OperationStatus(
        operationId: 'operation-3',
        phase: OperationPhase.succeeded,
      ),
    );

    await consumer.future;
    expect(updates, 1);
    await stream.close();
  });
}
