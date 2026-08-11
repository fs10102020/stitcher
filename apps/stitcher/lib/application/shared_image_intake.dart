import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:stitcher/l10n/app_localizations.dart';
import 'package:stitcher_platform_api/stitcher_platform_api.dart';

/// A native diagnostic associated with a shared-image intake attempt.
///
/// Android includes rejection and overflow counts in the host event payload.
/// Keeping the payload here means the UI can report those details even when
/// the native queue is empty by the time it is drained.
class SharedImageIntakeNotice {
  final String? code;
  final String message;
  final int rejectedCount;
  final int overflowCount;
  final Map<String, Object?> payload;

  const SharedImageIntakeNotice({
    this.code,
    this.message = '',
    this.rejectedCount = 0,
    this.overflowCount = 0,
    this.payload = const {},
  });

  bool get hasCounts => rejectedCount > 0 || overflowCount > 0;

  String localizedMessage(AppLocalizations strings) {
    if (rejectedCount > 0 && overflowCount > 0) {
      return strings.sharedImagesPartial(rejectedCount, overflowCount);
    }
    if (rejectedCount > 0) {
      return strings.sharedImagesRejectedOnly(rejectedCount);
    }
    if (overflowCount > 0) {
      return strings.sharedImagesOverflowOnly(overflowCount);
    }
    return switch (code) {
      'shared_images_receive_failed' => strings.sharedImagesReceiveFailed,
      'shared_images_event_failed' => strings.sharedImagesEventFailed,
      _ => strings.sharedImagesCouldNotImport,
    };
  }

  /// A concise, user-facing message suitable for a SnackBar.
  String get displayMessage {
    if (message.isNotEmpty && !hasCounts) return message;
    final counts = <String>[];
    if (rejectedCount > 0) {
      counts.add('$rejectedCount rejected');
    }
    if (overflowCount > 0) {
      counts.add('$overflowCount over the native limit');
    }
    if (counts.isNotEmpty) {
      return 'Some shared images could not be imported (${counts.join(', ')}).';
    }
    if (message.isNotEmpty) return message;
    return 'Shared images could not be imported.';
  }
}

/// One ordered unit delivered to HomeShell.
class SharedImageIntakeBatch {
  final List<PlatformAsset> assets;
  final List<SharedImageIntakeNotice> notices;

  const SharedImageIntakeBatch({
    this.assets = const [],
    this.notices = const [],
  });

  bool get isEmpty => assets.isEmpty && notices.isEmpty;
}

class SharedImageIntakeState {
  final List<SharedImageIntakeBatch> pendingBatches;
  final bool isDraining;

  const SharedImageIntakeState({
    this.pendingBatches = const [],
    this.isDraining = false,
  });

  SharedImageIntakeState copyWith({
    List<SharedImageIntakeBatch>? pendingBatches,
    bool? isDraining,
  }) {
    return SharedImageIntakeState(
      pendingBatches: pendingBatches ?? this.pendingBatches,
      isDraining: isDraining ?? this.isDraining,
    );
  }
}

/// Owns the platform's shared-image queue for the lifetime of the app.
///
/// The controller is deliberately not auto-disposed. [StitcherApp] watches
/// [sharedImageIntakeProvider] before deciding whether to show onboarding, so
/// shared intents received during a cold start are retained until HomeShell is
/// mounted. A drain request made while another drain is awaiting native I/O is
/// coalesced into the same loop and always causes a subsequent receive call.
class SharedImageIntakeController
    extends StateNotifier<SharedImageIntakeState> {
  final PlatformServiceBundle _services;
  final ImportService? _importService;
  final List<Map<String, Object?>> _pendingEventPayloads = [];
  final Set<String> _knownAssetPaths = {};

  StreamSubscription<PlatformEvent>? _eventSubscription;
  Future<void>? _drainFuture;
  bool _drainRequested = false;
  bool _disposed = false;

  SharedImageIntakeController(this._services, {bool startImmediately = true})
    : _importService = _services.importService,
      super(const SharedImageIntakeState()) {
    final events = _services.platformEventService;
    if (events != null) {
      _eventSubscription = events.events.listen((event) {
        if (event.type != 'sharedImagesAvailable') return;
        requestDrain(event.payload);
      }, onError: _handleEventError);
    }
    if (startImmediately) requestDrain();
  }

  /// Requests a pending-image drain and completes when the current coalesced
  /// drain loop has become idle.
  Future<void> drainPending() {
    requestDrain();
    return _drainFuture ?? Future<void>.value();
  }

  /// Called by the platform event subscription and exposed for deterministic
  /// tests that do not need to construct a stream-backed service.
  void requestDrain([Map<String, Object?> payload = const {}]) {
    if (_disposed || !_canReceiveSharedImages) return;
    if (payload.isNotEmpty) {
      _pendingEventPayloads.add(Map<String, Object?>.unmodifiable(payload));
    }
    _drainRequested = true;
    _drainFuture ??= _drainLoop();
  }

  /// Removes the oldest batch for HomeShell. Removal before navigation keeps
  /// later batches queued while the manual importer route is open.
  SharedImageIntakeBatch? takeNextBatch() {
    if (state.pendingBatches.isEmpty) return null;
    final next = state.pendingBatches.first;
    state = state.copyWith(
      pendingBatches: List.unmodifiable(state.pendingBatches.skip(1)),
    );
    return next;
  }

  /// Releases the session-level dedupe keys after HomeShell finishes
  /// presenting a batch. The native queue remains authoritative until the
  /// importer acknowledges durable project copies, so this does not consume
  /// or delete anything. A later share event for identical content can then
  /// be offered again without immediately reopening a dismissed route.
  void completeBatch(SharedImageIntakeBatch batch) {
    for (final asset in batch.assets) {
      _knownAssetPaths.remove(asset.localPath);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _drainRequested = false;
    _pendingEventPayloads.clear();
    _knownAssetPaths.clear();
    unawaited(_eventSubscription?.cancel());
    super.dispose();
  }

  bool get _canReceiveSharedImages {
    // ImportService also owns the ordinary picker, so its presence is not
    // evidence that native share intake is implemented. Keep this gated by
    // the platform capability even if a future desktop adapter exposes an
    // unrelated event stream (for example, folder-watch notifications).
    return _importService != null &&
        _services.supports(PlatformCapability.canReceiveSharedImages);
  }

  Future<void> _drainLoop() async {
    try {
      while (!_disposed) {
        if (!_drainRequested) break;
        _drainRequested = false;
        final payloads = List<Map<String, Object?>>.unmodifiable(
          _pendingEventPayloads,
        );
        _pendingEventPayloads.clear();
        if (!_disposed) {
          state = state.copyWith(isDraining: true);
        }

        final notices = <SharedImageIntakeNotice>[
          for (final payload in payloads) _noticeFromEventPayload(payload),
        ];
        List<PlatformAsset> assets = const [];
        try {
          final received = await _importService!.receiveSharedImages();
          assets = [
            for (final asset in received)
              if (_knownAssetPaths.add(asset.localPath)) asset,
          ];
        } on PlatformServiceException catch (error) {
          notices.add(
            SharedImageIntakeNotice(code: error.code, message: error.message),
          );
        } catch (error) {
          notices.add(
            SharedImageIntakeNotice(
              code: 'shared_images_receive_failed',
              message: 'Shared images could not be imported: $error',
            ),
          );
        }

        if (!_disposed && (assets.isNotEmpty || notices.isNotEmpty)) {
          _enqueue(
            SharedImageIntakeBatch(
              assets: List.unmodifiable(assets),
              notices: List.unmodifiable(
                notices.where((notice) => !notice.isEmpty),
              ),
            ),
          );
        }
      }
    } finally {
      if (!_disposed) {
        state = state.copyWith(isDraining: false);
      }
      _drainFuture = null;
      // There is no await between clearing _drainFuture and this check, so a
      // synchronous event cannot be lost in the hand-off to a new loop.
      if (!_disposed && _drainRequested) {
        _drainFuture = _drainLoop();
      }
    }
  }

  void _enqueue(SharedImageIntakeBatch batch) {
    if (batch.isEmpty || _disposed) return;
    state = state.copyWith(
      pendingBatches: List.unmodifiable([...state.pendingBatches, batch]),
    );
  }

  void _handleEventError(Object error, StackTrace stackTrace) {
    if (_disposed) return;
    if (error is PlatformServiceException) {
      _enqueue(
        SharedImageIntakeBatch(
          notices: [
            SharedImageIntakeNotice(code: error.code, message: error.message),
          ],
        ),
      );
      return;
    }
    _enqueue(
      const SharedImageIntakeBatch(
        notices: [
          SharedImageIntakeNotice(
            code: 'shared_images_event_failed',
            message: 'Shared-image notifications could not be read.',
          ),
        ],
      ),
    );
  }

  SharedImageIntakeNotice _noticeFromEventPayload(
    Map<String, Object?> payload,
  ) {
    final rejectedCount = _int(payload['rejectedCount']);
    final overflowCount = _int(payload['overflowCount']);
    final errorCode = payload['errorCode'] is String
        ? payload['errorCode'] as String
        : null;
    final message = payload['errorMessage'] is String
        ? payload['errorMessage'] as String
        : '';
    return SharedImageIntakeNotice(
      code: errorCode,
      message: message,
      rejectedCount: rejectedCount,
      overflowCount: overflowCount,
      payload: payload,
    );
  }

  static int _int(Object? value) => value is int ? value : 0;
}

extension on SharedImageIntakeNotice {
  bool get isEmpty => code == null && message.isEmpty && !hasCounts;
}
