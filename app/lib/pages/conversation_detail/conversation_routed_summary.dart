// Fork: a locally routed frontend-template summary for the conversation detail page.
// Kept out of ConversationDetailProvider so upstream changes to the provider merge cleanly.
import 'package:flutter/foundation.dart';
import 'package:omi/backend/http/api/conversations.dart' show testConversationPrompt;
import 'package:omi/backend/schema/conversation.dart';
import 'package:omi/services/frontend_template_router.dart';
import 'package:omi/utils/logger.dart';

/// Routed (frontend-template) summary state of the conversation detail page.
/// ConversationDetailProvider mixes it in.
mixin ConversationRoutedSummary on ChangeNotifier {
  ServerConversation? get conversationOrNull;
  bool get routedSummaryDisposed;
  Future<bool> reprocessConversation({String? appId, bool forceOmi = false});

  static const String routedSummaryMissingPromptsError = 'missing_prompts';
  static const String routedSummaryEmptyResponseError = 'empty_response';
  static const String routedSummaryFailedError = 'failed';

  FrontendTemplateRoutingResult? routedSummary;
  bool routedSummaryLoading = false;
  String? routedSummaryError;
  String? _routedSummaryRequestKey;

  bool get isRoutedSummaryActive => routedSummary != null && routedSummary!.content.trim().isNotEmpty;

  void clearRoutedSummary() {
    routedSummary = null;
    routedSummaryLoading = false;
    routedSummaryError = null;
    _routedSummaryRequestKey = null;
  }

  void _setRoutedSummaryIdle({FrontendTemplateRoutingResult? result, String? error}) {
    routedSummary = result;
    routedSummaryLoading = false;
    routedSummaryError = error;
    notifyListeners();
  }

  Future<void> loadOrGenerateRoutedSummary({bool force = false}) async {
    final currentConversation = conversationOrNull;
    if (currentConversation == null) return;

    final store = FrontendTemplateRoutingStore();
    final config = store.loadConfig();
    if (!config.enabled) {
      if (routedSummary != null || routedSummaryLoading || routedSummaryError != null) {
        clearRoutedSummary();
        notifyListeners();
      }
      return;
    }

    final localTime = FrontendTemplateRouter.conversationLocalTime(
      startedAt: currentConversation.startedAt,
      createdAt: currentConversation.createdAt,
    );
    final profile = FrontendTemplateRouter.selectProfile(localTime, config);
    if (config.usesTemplateFor(profile)) {
      // Template mode: summarize via a backend app (reprocess), not the local overlay.
      await _routeViaBackendTemplate(
        appId: config.appIdFor(profile)!,
        autoRunOnOpen: config.autoRunOnOpen,
        force: force,
      );
      return;
    }
    final promptHash = FrontendTemplateRouter.expectedPromptHash(
      config: config,
      profile: profile,
      conversationLocalTime: localTime,
      sourceName: currentConversation.source?.name,
    );
    final cached = store.resultForConversation(currentConversation.id);

    if (!force &&
        cached != null &&
        cached.isFreshFor(profile: profile, promptHash: promptHash, conversationStartedAt: localTime)) {
      _setRoutedSummaryIdle(result: cached);
      return;
    }

    if (config.promptFor(profile).isEmpty) {
      _setRoutedSummaryIdle(error: routedSummaryMissingPromptsError);
      return;
    }

    if (!config.autoRunOnOpen && !force) {
      _setRoutedSummaryIdle();
      return;
    }

    if (currentConversation.discarded || currentConversation.status != ConversationStatus.completed) {
      _setRoutedSummaryIdle();
      return;
    }

    final requestKey = '${currentConversation.id}:$promptHash:${force ? 'force' : 'auto'}';
    if (_routedSummaryRequestKey == requestKey) return;
    _routedSummaryRequestKey = requestKey;
    routedSummary = null;
    routedSummaryLoading = true;
    routedSummaryError = null;
    notifyListeners();

    try {
      final prompt = FrontendTemplateRouter.buildPrompt(
        profile: profile,
        conversationLocalTime: localTime,
        sourceName: currentConversation.source?.name,
        profilePrompt: config.promptFor(profile),
      );
      final content = (await testConversationPrompt(prompt, currentConversation.id)).trim();
      if (routedSummaryDisposed || conversationOrNull?.id != currentConversation.id) return;

      if (content.isEmpty) {
        routedSummaryError = routedSummaryEmptyResponseError;
        return;
      }

      final result = FrontendTemplateRoutingResult(
        conversationId: currentConversation.id,
        profile: profile,
        promptHash: promptHash,
        content: content,
        generatedAt: DateTime.now(),
        conversationStartedAt: localTime,
      );
      await store.saveResult(result);
      if (routedSummaryDisposed || conversationOrNull?.id != currentConversation.id) return;
      routedSummary = result;
      routedSummaryError = null;
    } catch (e) {
      Logger.debug('Error generating routed summary: $e');
      if (!routedSummaryDisposed && conversationOrNull?.id == currentConversation.id) {
        routedSummaryError = routedSummaryFailedError;
      }
    } finally {
      if (!routedSummaryDisposed && conversationOrNull?.id == currentConversation.id) {
        routedSummaryLoading = false;
        _routedSummaryRequestKey = null;
        notifyListeners();
      }
    }
  }

  /// Template mode for a routing profile: make the conversation's backend summary
  /// come from [appId] by reprocessing with only that app. Runs at most once per
  /// conversation+app (skips when the summary is already that app), respects
  /// autoRunOnOpen, and clears any local prompt overlay (backend summary is shown).
  Future<void> _routeViaBackendTemplate({
    required String appId,
    required bool autoRunOnOpen,
    bool force = false,
  }) async {
    final current = conversationOrNull;
    if (current == null) return;

    final hadOverlay = routedSummary != null || routedSummaryLoading || routedSummaryError != null;
    routedSummary = null;
    routedSummaryLoading = false;
    routedSummaryError = null;

    final eligible = !current.discarded &&
        current.status == ConversationStatus.completed &&
        (autoRunOnOpen || force) &&
        !current.appResults.any((r) => r.appId == appId);
    if (!eligible) {
      if (hadOverlay) notifyListeners();
      return;
    }

    final requestKey = '${current.id}:template:$appId';
    if (_routedSummaryRequestKey == requestKey) return;
    _routedSummaryRequestKey = requestKey;
    if (hadOverlay) notifyListeners();

    try {
      await reprocessConversation(appId: appId);
    } finally {
      if (!routedSummaryDisposed && conversationOrNull?.id == current.id) {
        _routedSummaryRequestKey = null;
      }
    }
  }
}
