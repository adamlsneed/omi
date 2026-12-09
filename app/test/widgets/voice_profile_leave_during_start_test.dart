import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/transcript_segment.dart';
import 'package:omi/pages/voice_profile/activation_capture.dart';
import 'package:omi/providers/capture_provider.dart';
import 'package:omi/providers/conversation_provider.dart';
import 'package:omi/providers/home_provider.dart';
import 'package:omi/services/capture/capture_seams.dart';
import 'package:omi/services/capture/local_segment_store.dart';
import 'package:omi/services/wals/wal_interfaces.dart';
import 'package:omi/utils/enums.dart';

// Fork regression, carried over from the retired guided onboarding's recorder test: leaving the
// voice page while its start is still awaiting must leave nothing listening once the start
// completes. The current page listens through the Omi stream (no phone recorder), so "stopped"
// means no device audio tap, no short-capture suppression and Transcribe Later handed back.

class _NoopBle implements CaptureBleListeners {
  @override
  void addBatchRecordingFinalizedListener(void Function(String) callback) {}
  @override
  void removeBatchRecordingFinalizedListener(void Function(String) callback) {}
}

class _WalService implements IWalService {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// An Omi streaming through this phone; the awaits a test names are held open until released.
class _GatedCapture extends CaptureProvider {
  _GatedCapture({bool heard = false})
      : super(
          walService: _WalService(),
          connectivity: CaptureConnectivityBoundary(
              initiallyConnected: true, changes: const Stream.empty(), isConnected: () => true),
          bleListeners: _NoopBle(),
          inProgressConversationLoader: () async {},
          localSegmentStore: LocalSegmentStore.disabled(),
        ) {
    recordingState = RecordingState.deviceRecord;
    if (heard) {
      segments = [
        TranscriptSegment(
          id: 's1',
          text: 'Unboxing chatter before the step.',
          speaker: 'SPEAKER_00',
          isUser: false,
          personId: null,
          translations: [],
          start: 0,
          end: 3,
        ),
      ];
    }
  }

  final List<String> calls = [];
  Completer<void>? suspendGate;
  Completer<void>? forceProcessingGate;
  final suspendEntered = Completer<void>();
  final forceProcessingEntered = Completer<void>();

  @override
  String? get liveCaptureSource => 'omi';

  @override
  Future<void> suspendBatchModeForOnboarding() async {
    calls.add('suspendBatch');
    suspendEntered.complete();
    await suspendGate?.future;
  }

  @override
  Future<void> restoreBatchModeAfterOnboarding() async => calls.add('restoreBatch');

  @override
  Future<void> forceProcessingCurrentConversation(
      {bool manualFinish = false,
      String? liveConversationId,
      int? pendantEndPacket,
      DateTime? tappedAt,
      bool asIdea = false}) async {
    calls.add('forceProcessing');
    forceProcessingEntered.complete();
    await forceProcessingGate?.future;
  }
}

PipelineActivationCapture _page(_GatedCapture capture, {required bool standalone}) =>
    PipelineActivationCapture.withProviders(
      capture,
      ConversationProvider(isSignedIn: () => false),
      HomeProvider(),
      expectDevice: true,
      standalone: standalone,
    );

void _expectNothingListening(_GatedCapture capture, PipelineActivationCapture page) {
  expect(capture.deviceAudioTap, isNull, reason: 'no device audio may keep flowing to the page');
  expect(capture.suppressShortCaptureNotice, isFalse);
  expect(page.level.value, 0);
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
  });

  test('a leave that lands while Transcribe Later is being turned off: the page never listens', () async {
    final capture = _GatedCapture()..suspendGate = Completer<void>();
    final page = _page(capture, standalone: true);
    final starting = page.start();
    await capture.suspendEntered.future;
    await page.cancel();
    capture.suspendGate!.complete();
    expect(await starting, ActivationStart.failed);
    _expectNothingListening(capture, page);
    expect(capture.calls, ['suspendBatch', 'restoreBatch'], reason: 'Transcribe Later is handed back once');
  });

  test('a leave that lands while first run closes the unboxing audio removes the tap it had set', () async {
    final capture = _GatedCapture(heard: true)..forceProcessingGate = Completer<void>();
    final page = _page(capture, standalone: false);
    final starting = page.start();
    await capture.forceProcessingEntered.future;
    expect(capture.deviceAudioTap, isNotNull, reason: 'the start had attached to the Omi stream');
    await page.cancel();
    capture.forceProcessingGate!.complete();
    expect(await starting, ActivationStart.failed);
    _expectNothingListening(capture, page);
    expect(capture.calls, ['suspendBatch', 'forceProcessing'], reason: 'first run leaves Transcribe Later to Home');
  });

  test('start and leave without overlap behaves normally', () async {
    final capture = _GatedCapture();
    final page = _page(capture, standalone: true);
    expect(await page.start(), ActivationStart.listening);
    expect(capture.deviceAudioTap, isNotNull);
    await page.cancel();
    _expectNothingListening(capture, page);
    expect(capture.calls, ['suspendBatch', 'restoreBatch']);
  });
}
