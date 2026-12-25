import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/l10n/l10n.dart';

/// Coarse network classification used to enforce [AutoDownloadPolicy].
enum NetworkConnectionType {
  /// Unmetered connection (Wi-Fi, Ethernet, or equivalent).
  unmetered,

  /// Metered cellular connection (mobile data, optionally over VPN).
  cellular,

  /// No active network interface.
  offline,

  /// Connection type could not be determined (e.g. headless tests).
  unknown,
}

/// Outcome of checking whether an automatic background download may proceed.
enum AutoDownloadCheckResult {
  /// Automatic download is allowed to proceed.
  allowed,

  /// Blocked because [AutoDownloadPolicy.off] is selected.
  blockedOff,

  /// Blocked because [AutoDownloadPolicy.wifiOnly] is active on cellular.
  blockedCellular,

  /// Device reports no network connectivity.
  offline,
}

/// Async probe returning the current [NetworkConnectionType].
typedef NetworkTypeChecker = Future<NetworkConnectionType> Function();

/// Default [NetworkTypeChecker] backed by `connectivity_plus`.
Future<NetworkConnectionType> defaultNetworkTypeChecker() async {
  try {
    final results = await Connectivity().checkConnectivity();
    if (results.contains(ConnectivityResult.wifi) ||
        results.contains(ConnectivityResult.ethernet)) {
      return NetworkConnectionType.unmetered;
    }
    if (results.contains(ConnectivityResult.mobile)) {
      return NetworkConnectionType.cellular;
    }
    if (results.isEmpty || results.every((r) => r == ConnectivityResult.none)) {
      return NetworkConnectionType.offline;
    }
    return NetworkConnectionType.unmetered;
  } on Object {
    return NetworkConnectionType.unknown;
  }
}

/// Centralizes [AutoDownloadPolicy] checks, one-time mobile cellular notice,
/// session-scoped failed shard suppression, and single-flight gating for
/// speculative poem downloads.
class AutoDownloadGuard {
  AutoDownloadGuard({
    this.preferences,
    NetworkTypeChecker? checkNetwork,
    this.isWeb = kIsWeb,
    this.targetPlatform,
  }) : _checkNetwork = checkNetwork ?? defaultNetworkTypeChecker;

  final AppPreferencesCubit? preferences;
  final NetworkTypeChecker _checkNetwork;
  final bool isWeb;
  final TargetPlatform? targetPlatform;

  final Set<String> _failedShards = <String>{};
  bool _speculativeInFlight = false;
  bool _cellularPromptShownInMemory = false;

  /// True while a speculative (search / recitation) download is in flight.
  bool get isSpeculativeInFlight => _speculativeInFlight;

  /// Returns `true` when [shardKey] (`<lang>/<shardId>`) failed earlier in
  /// this session and should not be retried automatically.
  bool isShardFailed(String shardKey) => _failedShards.contains(shardKey);

  /// Records [shardKey] as failed for the remainder of this session.
  void markShardFailed(String shardKey) {
    _failedShards.add(shardKey);
  }

  /// Clears a previous failure marker for [shardKey] (e.g. after a manual
  /// download succeeds).
  void clearFailedShard(String shardKey) {
    _failedShards.remove(shardKey);
  }

  /// Attempts to acquire the single speculative download slot.
  ///
  /// Returns `true` if acquired; callers must pair it with
  /// [releaseSpeculativeSlot] in a `finally` block.
  bool tryAcquireSpeculativeSlot() {
    if (_speculativeInFlight) return false;
    _speculativeInFlight = true;
    return true;
  }

  /// Releases the single speculative download slot.
  void releaseSpeculativeSlot() {
    _speculativeInFlight = false;
  }

  /// Checks whether an automatic background download is currently allowed.
  Future<AutoDownloadCheckResult> checkPermission() async {
    if (isWeb) return AutoDownloadCheckResult.allowed;
    final policy =
        preferences?.state.autoDownloadPolicy ??
        defaultAutoDownloadPolicy(isWeb: isWeb, platform: targetPlatform);
    if (policy == AutoDownloadPolicy.off) {
      return AutoDownloadCheckResult.blockedOff;
    }
    final connection = await _checkNetwork();
    return switch (connection) {
      NetworkConnectionType.offline => AutoDownloadCheckResult.offline,
      NetworkConnectionType.cellular =>
        policy == AutoDownloadPolicy.wifiOnly
            ? AutoDownloadCheckResult.blockedCellular
            : AutoDownloadCheckResult.allowed,
      NetworkConnectionType.unmetered ||
      NetworkConnectionType.unknown => AutoDownloadCheckResult.allowed,
    };
  }

  /// Shows a non-blocking, one-time `SnackBar` informing the user on cellular
  /// networks that auto-download is set to Wi-Fi only, with an action button
  /// that switches to [AutoDownloadPolicy.always] and invokes [onAllowAlways].
  void maybeNotifyCellularBlocked(
    BuildContext context, {
    required VoidCallback onAllowAlways,
  }) {
    final prefs = preferences;
    if (isWeb ||
        prefs == null ||
        _cellularPromptShownInMemory ||
        prefs.state.cellularAutoDownloadPromptShown) {
      return;
    }
    _cellularPromptShownInMemory = true;
    unawaited(prefs.markCellularAutoDownloadPromptShown());
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    final l10n = context.l10n;
    messenger.showSnackBar(
      SnackBar(
        content: Text(l10n.autoDownloadWifiOnlyNotice),
        action: SnackBarAction(
          label: l10n.autoDownloadAllowAlways,
          onPressed: () {
            unawaited(prefs.setAutoDownloadPolicy(AutoDownloadPolicy.always));
            onAllowAlways();
          },
        ),
      ),
    );
  }
}
