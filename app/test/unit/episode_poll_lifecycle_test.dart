import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/backend/http/api_result.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/episode.dart';
import 'package:omi/providers/episode_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime.utc(2026, 1, 1);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });
  tearDown(() => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));

  test('mounted live surfaces stop background polls and refresh once on resume', () {
    fakeAsync((clock) {
      var reads = 0;
      final provider = EpisodeProvider(fetchLive: () async {
        reads++;
        return const ApiSuccess(EpisodeRead(enabled: false));
      });
      try {
        provider.watch();
        provider.watch();
        clock.flushMicrotasks();
        expect(reads, 1);
        clock.elapse(EpisodeProvider.pollInterval);
        expect(reads, 2);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        clock.elapse(const Duration(minutes: 5));
        expect(reads, 2, reason: 'these are presentation reads, not recording liveness');
        expect(clock.periodicTimerCount, 0);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        clock.flushMicrotasks();
        expect(reads, 3, reason: 'resumption is immediate and coalesced across watchers');
        clock.elapse(EpisodeProvider.pollInterval);
        expect(reads, 4);
        provider.unwatch();
        provider.unwatch();
        binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        clock.elapse(EpisodeProvider.pollInterval);
        expect(reads, 4, reason: 'no listeners means no UI polling');
      } finally {
        provider.dispose();
      }
      expect(clock.periodicTimerCount, 0);
    });
  });

  test('a late foreground response cannot restart polling while hidden', () {
    fakeAsync((clock) {
      final response = Completer<ApiResult<EpisodeRead>>();
      var reads = 0;
      final provider = EpisodeProvider(fetchLive: () {
        reads++;
        return response.future;
      });
      try {
        provider.watch();
        binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        response.complete(const ApiSuccess(EpisodeRead(enabled: true)));
        clock.flushMicrotasks();
        clock.elapse(const Duration(minutes: 5));
        expect(reads, 1);
        expect(clock.periodicTimerCount, 0);
      } finally {
        provider.dispose();
      }
    });
  });

  test('watching while backgrounded waits for resume', () {
    fakeAsync((clock) {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      var reads = 0;
      final provider = EpisodeProvider(fetchLive: () async {
        reads++;
        return const ApiSuccess(EpisodeRead(enabled: false));
      });
      try {
        provider.watch();
        clock.elapse(const Duration(minutes: 1));
        expect(reads, 0);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        clock.flushMicrotasks();
        expect(reads, 1);
      } finally {
        provider.dispose();
      }
    });
  });

  for (final changeOwner in [false, true]) {
    test('late A-to-B live response defers previous recovery; owner change=$changeOwner', () {
      fakeAsync((clock) {
        SharedPreferencesUtil().uid = 'owner-a';
        final a = Episode(
          id: 'episode-a',
          live: true,
          startedAt: now,
          lastActivityAt: now,
          title: 'Live A',
          conversationIds: const ['a1'],
        );
        final b = Episode(
          id: 'episode-b',
          live: true,
          startedAt: now.add(const Duration(minutes: 1)),
          lastActivityAt: now,
          title: 'Live B',
          conversationIds: const ['b1'],
        );
        final closedA = Episode(
          id: 'episode-a',
          live: false,
          startedAt: now,
          lastActivityAt: now,
          title: 'Final A',
          conversationIds: const ['a1'],
        );
        final late = Completer<ApiResult<EpisodeRead>>();
        final lookups = <String>[];
        var reads = 0;
        final provider = EpisodeProvider(
          clock: () => now,
          fetchLive: () {
            reads++;
            if (reads == 2) return late.future;
            return Future.value(ApiSuccess(EpisodeRead(enabled: true, episode: reads == 1 ? a : b)));
          },
          lookup: (id) async {
            lookups.add(id);
            return ApiSuccess(EpisodeRead(enabled: true, episode: closedA));
          },
        );
        try {
          provider.watch();
          clock.flushMicrotasks();
          expect(provider.live?.id, 'episode-a');
          clock.elapse(EpisodeProvider.pollInterval);
          expect(reads, 2);
          binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
          late.complete(ApiSuccess(EpisodeRead(enabled: true, episode: b)));
          clock.flushMicrotasks();
          expect(provider.live?.id, 'episode-b');
          expect(provider.previous?.title, 'Live A');
          clock.elapse(const Duration(minutes: 5));
          expect(lookups, isEmpty, reason: 'no new background lookup even after a late live response');
          if (changeOwner) SharedPreferencesUtil().uid = 'owner-b';
          binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          clock.flushMicrotasks();
          if (changeOwner) {
            expect(lookups, isEmpty, reason: 'deferred old-account pointers must be discarded');
            expect(provider.previous, isNull);
          } else {
            expect(lookups, ['a1'], reason: 'resume must finish the closure skipped in background');
            expect(provider.previous?.title, 'Final A');
            expect(provider.previous?.live, isFalse);
            binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
            binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
            clock.elapse(EpisodeProvider.pollInterval * 3);
            expect(lookups, ['a1'], reason: 'one deferred closure is not a recurring polling lane');
          }
        } finally {
          provider.dispose();
        }
      });
    });
  }

  test('held Home summaries suspend retry timers and resume without losing known rows', () {
    fakeAsync((clock) {
      var reads = 0;
      final waiting = Episode(
        id: 'waiting',
        live: false,
        startedAt: now,
        lastActivityAt: now,
        closedAt: now,
        conversationIds: const ['a', 'b'],
      );
      final provider = EpisodeProvider(
        clock: () => now,
        fetchPage: (_, __, {cursor}) async {
          reads++;
          return ApiSuccess(EpisodePageRead(enabled: true, episodes: [waiting]));
        },
      )..debugSetLive(null);
      try {
        unawaited(provider.refreshHome(now, now));
        clock.flushMicrotasks();
        expect(reads, 1);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        clock.elapse(const Duration(minutes: 5));
        expect(reads, 1);
        expect(provider.homeEpisodes.single.id, 'waiting');
        expect(clock.nonPeriodicTimerCount, 0);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        clock.elapse(EpisodeProvider.pollInterval);
        expect(reads, 2, reason: 'held summary recovery resumes, not abandoned');
        clock.elapse(const Duration(hours: 1));
        expect(reads, lessThanOrEqualTo(1 + EpisodeProvider.homeHoldAttempts));
      } finally {
        provider.dispose();
      }
      expect(clock.nonPeriodicTimerCount, 0);
    });
  });
}
