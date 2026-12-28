// Run from the repository root with dart run tool/replay_restart.dart.
// The child exits during transport, bypassing Hive.close and Dart finally.
import 'dart:io';

import 'package:flutter_api_client/flutter_api_client.dart';
import 'package:hive/hive.dart';

Future<void> main(List<String> args) async {
  if (args.isNotEmpty) {
    Hive.init(args.single);
    final store = HiveOfflineQueueStore(await Hive.openBox<String>('queue'));
    for (final mode in ReplaySafety.values) {
      await store.enqueue(QueuedRequest(
        id: mode.name,
        endpoint: '/items',
        method: mode == ReplaySafety.atMostOnce ? 'POST' : 'PUT',
        headers: const {},
        priority: mode == ReplaySafety.atMostOnce ? 1 : 0,
        replaySafety: mode,
        createdAt: DateTime.now(),
      ));
    }
    final mock = MockAdapter()
      ..onRequest('POST', RegExp('items'), (_) async => exit(23));
    final client = ApiClient(
        ApiClientConfig.test(baseUrl: 'https://test.invalid', adapter: mock));
    await OfflineQueueReplayer(store: store, client: client).replay();
    throw StateError('Expected to exit during POST');
  }
  final temp = await Directory.systemTemp.createTemp('fac-restart-');
  final child = await Process.run(
      Platform.resolvedExecutable, [Platform.script.toFilePath(), temp.path]);
  if (child.exitCode != 23) throw StateError('child failed ${child.stderr}');
  Hive.init(temp.path);
  try {
    final store = HiveOfflineQueueStore(await Hive.openBox<String>('queue'));
    final pending = (await store.peekAll()).single;
    final uncertain = (await store.deadLetters()).single;
    if (pending.id != 'atLeastOnce' || uncertain.id != 'atMostOnce') {
      throw StateError('Unexpected queue after interruption');
    }
    stdout.writeln('PASS interrupted POST archived, unsent PUT pending');
  } finally {
    await Hive.close();
    await temp.delete(recursive: true);
  }
}
