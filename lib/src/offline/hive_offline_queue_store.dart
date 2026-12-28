import 'dart:convert';

import 'package:hive/hive.dart';

import 'offline_queue.dart';

/// Persistent Hive-backed queue store.
class HiveOfflineQueueStore implements RecoverableOfflineQueueStore {
  HiveOfflineQueueStore(this.box);

  /// The Hive box holding one JSON-encoded [QueuedRequest] per id.
  final Box<String> box;

  @override
  Future<void> enqueue(QueuedRequest request) async {
    await box.put(request.id, jsonEncode(request.toJson()));
  }

  @override
  Object get replayLock => box;

  // A single keyed put moves the record out of the pending set. The
  // envelope also keeps older readers from sending an archived request.
  @override
  Future<void> archive(QueuedRequest request) =>
      box.put(request.id, jsonEncode({'deadLetter': request.toJson()}));

  @override
  Future<List<QueuedRequest>> deadLetters() async => _decodeAll(archived: true);

  /// Parses every record defensively: a single corrupt or partially-written
  /// value (e.g. from a crash mid-write) must not throw and abandon the whole
  /// queue. Bad entries are skipped; everything decodable is still replayed.
  List<QueuedRequest> _decodeAll({bool archived = false}) {
    final out = <QueuedRequest>[];
    for (final key in box.keys) {
      QueuedRequest? parsed;
      try {
        final record = jsonDecode(box.get(key)!);
        if (record is! Map || record.containsKey('deadLetter') != archived) {
          continue;
        }
        final decoded = archived ? record['deadLetter'] : record;
        if (decoded is Map) {
          parsed = QueuedRequest.tryFromJson(decoded.cast<String, Object?>());
        }
      } catch (_) {
        parsed = null;
      }
      if (parsed != null && parsed.id == key) out.add(parsed);
    }
    return out..sort(compareQueuedRequests);
  }

  @override
  Future<List<QueuedRequest>> drain() async {
    final out = _decodeAll();
    await box.deleteAll(out.map((request) => request.id));
    return out;
  }

  @override
  Future<List<QueuedRequest>> peekAll() async => _decodeAll();

  @override
  Future<void> remove(String id) async {
    await box.delete(id);
  }

  @override
  Future<int> get length async => _decodeAll().length;
}
