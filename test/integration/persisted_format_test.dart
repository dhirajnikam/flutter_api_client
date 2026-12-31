// 2.0 keeps the on-disk formats of 1.12: a queued request and a cache entry
// written by 1.12 must still be read (and the request replayed). The records
// below are hand-written literals in the exact shape 1.12 wrote, so a format
// change breaks this test rather than silently orphaning users' data.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_api_client/flutter_api_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive_ce.dart';

Future<Box<String>> _openBox(String name) async {
  final dir = await Directory.systemTemp.createTemp('persisted_$name');
  Hive.init(dir.path);
  final box = await Hive.openBox<String>(name);
  addTearDown(() async {
    if (box.isOpen) await box.close();
    if (dir.existsSync()) await dir.delete(recursive: true);
  });
  return box;
}

/// A `QueuedRequest` as 1.12's `toJson` wrote it, every field present.
const _queued112 = <String, Object?>{
  'id': 'q-112',
  'method': 'POST',
  'endpoint': 'todos',
  'headers': {'X-Client': 'app', 'Content-Type': 'application/json'},
  'body': {'title': 'buy milk', 'done': false},
  'createdAt': '2026-11-30T10:15:00.000',
  'attempts': 1,
  'queryParameters': {'list': 'home'},
  'baseUrlOverride': 'https://alt.example.com',
  'priority': 2,
  'replaySafety': 'atMostOnce',
  'includeToken': false,
};

/// A minimal 1.12 record: the optional fields absent, as `toJson` omits them.
const _queued112Minimal = <String, Object?>{
  'id': 'q-min',
  'method': 'DELETE',
  'endpoint': 'todos/1',
  'headers': <String, String>{},
  'body': null,
  'createdAt': '2026-11-30T10:16:00.000',
  'attempts': 0,
  'priority': 0,
  'replaySafety': 'atLeastOnce',
};

void main() {
  // The fixtures were written by hive 2.2.3, the library 1.x used, so these
  // catch hive_ce failing to read the box files already on users' devices.
  group('box files written by hive 2.2.3', () {
    Future<Box<String>> openFixture(String name, {HiveCipher? cipher}) async {
      final dir = await Directory.systemTemp.createTemp(name);
      await File(
        'test/integration/fixtures/$name.hive',
      ).copy('${dir.path}/$name.hive');
      Hive.init(dir.path);
      final box = await Hive.openBox<String>(name, encryptionCipher: cipher);
      addTearDown(() async {
        await box.close();
        await dir.delete(recursive: true);
      });
      return box;
    }

    test('keep their queued requests', () async {
      final box = await openFixture('hive_2_2_3_queue');
      final r = (await HiveOfflineQueueStore(box).peekAll()).single;
      expect(r.id, 'q-112');
      expect(r.body, {'title': 'acheter du café ☕', 'done': false});
      expect(r.replaySafety, ReplaySafety.atMostOnce);
      // The overwritten and deleted records in the file stay gone.
      expect(box.keys, ['q-112']);
    });

    test('keep their cached responses', () async {
      final box = await openFixture('hive_2_2_3_cache');
      const key = 'GET https://api.example.com/profile';
      final e = (await HiveCacheStore(box).read(key))!;
      expect(utf8.decode(e.bodyBytes), '{"name":"cached"}');
      expect(e.etag, '"v7"');
      expect(e.savedAt, DateTime.utc(2026, 11, 30, 9));
    });

    test('open when encrypted', () async {
      final box = await openFixture(
        'hive_2_2_3_encrypted',
        cipher: HiveAesCipher(List.generate(32, (i) => i)),
      );
      expect(box.get('q'), '{"id":"q-112"}');
    });
  });

  group('1.12 QueuedRequest JSON', () {
    test('round-trips through fromJson / toJson unchanged', () {
      for (final json in [_queued112, _queued112Minimal]) {
        final r = QueuedRequest.fromJson(json);
        expect(r.toJson(), json);
      }
      final r = QueuedRequest.fromJson(_queued112);
      expect(r.attempts, 1);
      expect(r.priority, 2);
      expect(r.replaySafety, ReplaySafety.atMostOnce);
      expect(r.includeToken, isFalse);
      expect(r.createdAt, DateTime(2026, 11, 30, 10, 15));
    });

    test('a record in a Hive box is replayed', () async {
      final box = await _openBox('queue_112');
      await box.put('q-112', jsonEncode(_queued112));
      await box.put('q-min', jsonEncode(_queued112Minimal));

      final mock = MockAdapter()
        ..on('POST', RegExp(r'/todos'), statusCode: 201, body: const {})
        ..on('DELETE', RegExp(r'/todos/1$'), statusCode: 204, body: '');
      final store = HiveOfflineQueueStore(box);
      final client = ApiClient(
        ApiClientConfig(
          baseUrl: 'https://api.example.com',
          adapter: mock,
          getAccessToken: () async => 'token',
          offlineQueue: OfflineQueueInterceptor(store: store),
        ),
      );

      final report = (await OfflineSyncManager(client: client).syncNow())!;

      expect(report.succeeded, 2);
      expect(await store.length, 0);
      final post = mock.received.singleWhere((r) => r.method == 'POST');
      expect(post.url.toString(), 'https://alt.example.com/todos?list=home');
      expect(jsonDecode(utf8.decode(post.body! as List<int>)), {
        'title': 'buy milk',
        'done': false,
      });
      expect(post.headers['X-Client'], 'app');
      expect(
        post.headers.keys.map((k) => k.toLowerCase()),
        isNot(contains('authorization')),
        reason: 'includeToken: false survives',
      );
      final delete = mock.received.singleWhere((r) => r.method == 'DELETE');
      expect(delete.url.toString(), 'https://api.example.com/todos/1');
      expect(delete.headers['Authorization'], 'Bearer token');
    });
  });

  group('1.12 HiveCacheStore entry', () {
    String entry112(String key, {String? savedAt}) => jsonEncode({
      'key': key,
      'statusCode': 200,
      'headers': {'content-type': 'application/json', 'etag': '"v7"'},
      'body': base64Encode(utf8.encode('{"name":"cached"}')),
      'savedAt': savedAt ?? DateTime.now().toIso8601String(),
      'etag': '"v7"',
    });
    String boxKey(String key) => sha256.convert(utf8.encode(key)).toString();

    test('is read back field for field', () async {
      final box = await _openBox('cache_112');
      const key = 'GET https://api.example.com/profile';
      await box.put(
        boxKey(key),
        entry112(key, savedAt: '2026-11-30T09:00:00.000Z'),
      );

      final e = await HiveCacheStore(box).read(key);
      expect(e, isNotNull);
      expect(e!.key, key);
      expect(e.statusCode, 200);
      expect(e.headers['content-type'], 'application/json');
      expect(e.bodyBytes, Uint8List.fromList(utf8.encode('{"name":"cached"}')));
      expect(e.etag, '"v7"');
      expect(e.savedAt, DateTime.utc(2026, 11, 30, 9));
      expect(await HiveCacheStore(box).keys(), [key]);
    });

    test('is served by the cache interceptor', () async {
      final box = await _openBox('cache_112_served');
      final store = HiveCacheStore(box);
      var network = 0;
      final mock = MockAdapter()
        ..onRequest('GET', RegExp(r'/profile$'), (_) async {
          network++;
          return AdapterResponse(
            statusCode: 200,
            headers: const {'content-type': 'application/json'},
            bodyBytes: Uint8List.fromList(utf8.encode('{"name":"origin"}')),
          );
        });
      final client = ApiClient(
        ApiClientConfig.test(
          baseUrl: 'https://api.example.com',
          adapter: mock,
          cache: CacheInterceptor(
            store: store,
            defaultPolicy: CachePolicy.cacheFirst(
              ttl: const Duration(hours: 1),
            ),
          ),
        ),
      );
      // Learn the identity key this request is filed under, then replace
      // the record with a hand-written 1.12 one.
      await client.get<dynamic>('profile');
      final key = (await store.keys()).single;
      await box.put(boxKey(key), entry112(key));

      final res = await client.get<dynamic>('profile');
      expect(network, 1);
      expect(res.data, {'name': 'cached'});
      expect((res as Success).fromCache, isTrue);
    });
  });
}
