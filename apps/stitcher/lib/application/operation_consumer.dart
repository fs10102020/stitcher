import 'dart:async';

import 'package:stitcher_domain/stitcher_domain.dart';

/// Consumes one Rust operation stream and makes its terminal contract explicit.
///
/// A caller must observe exactly one succeeded status. Cancelling the consumer
/// cancels the Rust operation first, then closes the subscription so the
/// gateway can release its bridge-side operation state.
class OperationConsumer<T> {
  final Future<void> Function(String operationId) _cancelOperation;
  final OperationStatus Function(T value) _statusOf;
  final void Function(T value) _onValue;
  final void Function(OperationStatus status) _onStatus;
  final String _incompleteCode;
  final String _incompleteMessage;
  final bool _commitWins;
  final Duration? _cancelOperationIdTimeout;
  final Completer<void> _completer = Completer<void>();
  final Completer<void> _operationIdReady = Completer<void>();

  StreamSubscription<T>? _subscription;
  String? _operationId;
  bool _terminal = false;
  bool _cancelRequested = false;
  Future<void>? _cancelFuture;

  OperationConsumer({
    required Stream<T> stream,
    required Future<void> Function(String operationId) cancelOperation,
    required OperationStatus Function(T value) statusOf,
    required void Function(T value) onValue,
    required void Function(OperationStatus status) onStatus,
    required String incompleteCode,
    required String incompleteMessage,
    bool commitWins = false,
    Duration? cancelOperationIdTimeout,
  }) : _cancelOperation = cancelOperation,
       _statusOf = statusOf,
       _onValue = onValue,
       _onStatus = onStatus,
       _incompleteCode = incompleteCode,
       _incompleteMessage = incompleteMessage,
       _commitWins = commitWins,
       _cancelOperationIdTimeout = cancelOperationIdTimeout {
    _subscription = stream.listen(
      _handleValue,
      onError: _handleError,
      onDone: _handleDone,
    );
  }

  Future<void> get future => _completer.future;

  String? get operationId => _operationId;

  Future<void> cancel() {
    if (_terminal) {
      return _subscription?.cancel() ?? Future<void>.value();
    }
    return _cancelFuture ??= _performCancel();
  }

  Future<void> _performCancel() async {
    _cancelRequested = true;
    if (_operationId == null && !_terminal) {
      await _waitForOperationId();
    }
    if (_terminal) {
      await _subscription?.cancel();
      return;
    }

    final operationId = _operationId;
    if (_commitWins) {
      // Export follows a commit-wins contract: dispatch cancellation once an
      // operation ID is available, then stay subscribed so Rust's authoritative
      // terminal event (`succeeded` or `cancelled`) determines the outcome.
      if (operationId != null) {
        try {
          await _cancelOperation(operationId);
        } on Object {
          // A late cancel race after durable commit must not override success.
        }
      }
      if (!_terminal) {
        try {
          await _completer.future;
        } on Object {
          // Callers observe cancellation or failure via `future`.
        }
      }
      return;
    }

    Object? cancellationError;
    StackTrace? cancellationStack;
    if (operationId != null) {
      try {
        await _cancelOperation(operationId);
      } catch (error, stack) {
        cancellationError = error;
        cancellationStack = stack;
      }
    }
    await _subscription?.cancel();
    if (_terminal) return;
    _terminal = true;
    if (cancellationError != null) {
      _completeError(cancellationError, cancellationStack);
    } else {
      _completeError(
        const StitchEngineException(
          code: 'operation_cancelled',
          message: 'The operation was cancelled.',
          recoverable: true,
        ),
      );
    }
  }

  Future<void> _waitForOperationId() async {
    final timeout = _cancelOperationIdTimeout;
    if (timeout == null) {
      await _operationIdReady.future;
      return;
    }
    final timedOut = Completer<void>();
    final timer = Timer(timeout, () {
      if (!timedOut.isCompleted) timedOut.complete();
    });
    try {
      await Future.any<void>([_operationIdReady.future, timedOut.future]);
    } finally {
      timer.cancel();
    }
  }

  void _handleValue(T value) {
    if (_terminal) return;
    final status = _statusOf(value);
    _operationId ??= status.operationId;
    final isTerminalPhase =
        status.phase == OperationPhase.succeeded ||
        status.phase == OperationPhase.failed ||
        status.phase == OperationPhase.cancelled;
    if (_operationId != null || isTerminalPhase) {
      _signalOperationIdReady();
    }
    if (_cancelRequested && !_commitWins && !isTerminalPhase) {
      return;
    }
    _onValue(value);
    _onStatus(status);
    switch (status.phase) {
      case OperationPhase.succeeded:
        _completeSuccess();
        break;
      case OperationPhase.failed:
      case OperationPhase.cancelled:
        _completeError(
          StitchEngineException(
            code:
                status.failureCode ??
                (status.phase == OperationPhase.cancelled || _cancelRequested
                    ? 'operation_cancelled'
                    : 'operation_failed'),
            message: status.message.isEmpty
                ? _incompleteMessage
                : status.message,
            recoverable: status.recoverable,
            details: status.failureDetails,
          ),
        );
        break;
      case OperationPhase.idle:
      case OperationPhase.queued:
      case OperationPhase.running:
        break;
    }
  }

  void _handleError(Object error, StackTrace stack) {
    if (_terminal) return;
    _terminal = true;
    _completeError(error, stack);
    unawaited(_subscription?.cancel());
  }

  void _handleDone() {
    if (_terminal) return;
    _terminal = true;
    _signalOperationIdReady();
    _completeError(
      StitchEngineException(
        code: _cancelRequested ? 'operation_cancelled' : _incompleteCode,
        message: _cancelRequested
            ? 'The operation was cancelled.'
            : _incompleteMessage,
        recoverable: true,
      ),
    );
  }

  void _completeSuccess() {
    if (_terminal) return;
    _terminal = true;
    _signalOperationIdReady();
    if (!_completer.isCompleted) _completer.complete();
    unawaited(_subscription?.cancel());
  }

  void _completeError(Object error, [StackTrace? stack]) {
    _terminal = true;
    _signalOperationIdReady();
    if (!_completer.isCompleted) {
      if (stack == null) {
        _completer.completeError(error);
      } else {
        _completer.completeError(error, stack);
      }
    }
    unawaited(_subscription?.cancel());
  }

  void _signalOperationIdReady() {
    if (!_operationIdReady.isCompleted) _operationIdReady.complete();
  }
}
