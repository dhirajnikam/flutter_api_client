import 'package:flutter_api_client/flutter_api_client.dart';

/// 1.x tests called `OfflineQueueReplayer.replay()`, which always returned a
/// report. [OfflineSyncManager.syncNow] returns `null` only after `dispose`.
extension ReplayOnce on OfflineSyncManager {
  Future<OfflineReplayReport> replay() async => (await syncNow())!;
}
