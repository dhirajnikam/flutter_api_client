import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../core/query.dart';
import 'interceptor.dart';
import 'internal_headers.dart';

/// Package-private context supplied by ApiClient on the request path.
final Object queryEncoderKey = Object();
final Object refreshCallbackKey = Object();
final Object refreshIdentityKey = Object();

/// Starts a fresh, buffered GET through the full interceptor chain.
typedef CacheRefresh = Future<void> Function(String identity);

/// Keep only the path readable for endpoint eviction. Digest the complete
/// wire URL, session and sorted headers together so query secrets, URL
/// userinfo, cookies and custom credentials never appear in persisted keys.
/// Body-bearing requests bypass both consumers: an arbitrary serializer or
/// one-shot stream cannot safely be run a second time to predict wire bytes.
String requestIdentityKey(InterceptedRequest req, {bool conditional = false}) {
  final url = buildUri(
    baseUrl: req.options.baseUrlOverride ?? '',
    endpoint: req.endpoint,
    queryParameters: req.options.queryParameters,
    encoder:
        req.extra[queryEncoderKey] as QueryEncoder? ?? const QueryEncoder(),
  );

  final entries = <List<String>>[];
  for (final entry in req.headers.entries) {
    final lower = entry.key.toLowerCase();
    if ((!conditional && lower == 'if-none-match') || isInternalHeader(lower)) {
      continue;
    }
    entries.add([lower, entry.value]);
  }
  entries.sort((a, b) => a.first.compareTo(b.first));
  final identity =
      jsonEncode([url.toString(), req.extra[sessionIdKey], entries]);
  final digest = sha256.convert(utf8.encode(identity));
  return '${req.method.toUpperCase()} ${url.path}\nsha256:$digest';
}
