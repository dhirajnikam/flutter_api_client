import 'dart:async';

import '../core/api_exception.dart';
import '../http/http_adapter.dart';
import '../interceptors/interceptor.dart';
import '../interceptors/internal_headers.dart';
import 'token_storage.dart';

/// Async function that refreshes the access token. Returns true on success.
///
/// On success it MUST have written the new access token to the same
/// [TokenStorage] the interceptor reads from, and MUST NOT complete until that
/// write is observable — the retry re-reads the token via
/// [TokenStorage.getAccessToken] immediately after this future resolves. Wrap a
/// slow backend in [CachedTokenStorage] so the new token is readable from the
/// in-memory cache the instant it is set, even while the disk write is still
/// in flight.
typedef RefreshTokenFn = Future<bool> Function();

/// Attaches the auth token, retries on 401 with concurrent-safe refresh.
///
/// When several requests fire in parallel and all receive 401, exactly one
/// refresh is invoked while the others wait on the same future.
class AuthInterceptor extends Interceptor {
  AuthInterceptor({
    required this.storage,
    this.refresh,
    this.sessionId,
    this.authScheme = 'Bearer',
    this.retryStatusCodes = const {401},
    this.headerName = 'Authorization',
  });

  final TokenStorage storage;
  final RefreshTokenFn? refresh;

  /// Non-secret login generation. Rotate on logout or account/tenant change.
  final String? Function()? sessionId;
  final String authScheme;
  final Set<int> retryStatusCodes;

  /// HTTP header the token is written to. Defaults to `Authorization`.
  ///
  /// Whatever the name, the bundled loggers redact it and the offline queue
  /// never persists it.
  final String headerName;

  ({String? session, String token, Future<String?> result})? _inFlight;

  static final _retriedKey = Object();
  static final _usedTokenKey = Object();

  String? Function()? _reader(InterceptedRequest req) =>
      sessionId ?? req.extra[sessionReaderKey] as String? Function()?;

  bool _sameLogin(InterceptedRequest req) {
    final reader = _reader(req);
    return reader == null || req.extra[sessionIdKey] == reader();
  }

  static const _changed = RejectResult(CancelError('Session changed'));

  @override
  Future<InterceptorResult> onRequest(InterceptedRequest req) async {
    req.extra[credentialHeaderKey] = headerName;
    if (!req.options.includeToken) return ProceedResult(req);
    final reader = _reader(req);
    if (reader != null) {
      req.extra.putIfAbsent(sessionIdKey, reader);
      if (!_sameLogin(req)) return _changed;
    }
    final token = await storage.getAccessToken();
    // A retry interceptor may restart the chain independently of a 401.
    // Only an explicitly authorized rotation may change the request token.
    if (!_sameLogin(req) ||
        (req.extra.containsKey(_usedTokenKey) &&
            req.extra[_usedTokenKey] != token)) {
      return _changed;
    }
    req.extra[_usedTokenKey] = token;
    if (token != null && token.isNotEmpty) {
      if (reader != null &&
          (req.extra[sessionIdKey] as String?)?.trim().isNotEmpty != true) {
        return _changed;
      }
      req.headers.removeWhere(
        (name, _) => name.toLowerCase() == headerName.toLowerCase(),
      );
      req.headers[headerName] =
          authScheme.isEmpty ? token : '$authScheme $token';
    }
    return ProceedResult(req);
  }

  @override
  Future<InterceptorResult> onResponse(
    InterceptedRequest req,
    AdapterResponse res,
  ) async {
    final used = req.extra[_usedTokenKey];
    if (!retryStatusCodes.contains(res.statusCode) ||
        refresh == null ||
        !req.options.includeToken ||
        req.extra[_retriedKey] == true ||
        used is! String ||
        used.isEmpty ||
        !_sameLogin(req)) {
      return ResolveResult(res);
    }
    final current = await storage.getAccessToken();
    if (!_sameLogin(req) || current == null || current.isEmpty) {
      return ResolveResult(res);
    }

    final String? next;
    if (current != used) {
      // External rotation is safe only within a bound login generation.
      // An unrelated login is otherwise indistinguishable from a refresh.
      if (_reader(req) == null) return ResolveResult(res);
      next = current;
    } else {
      next = await _refreshOnce(req, used);
    }
    if (!_sameLogin(req) || next == null || next.isEmpty) {
      return ResolveResult(res);
    }

    final retry = req.copy();
    retry.extra[_retriedKey] = true;
    retry.extra[_usedTokenKey] = next;
    retry.headers.remove(headerName);
    return ProceedResult(retry);
  }

  Future<String?> _refreshOnce(InterceptedRequest req, String used) {
    final session = req.extra[sessionIdKey] as String?;
    final active = _inFlight;
    if (active != null) {
      if (active.session == session && active.token == used) {
        return active.result;
      }
      // Never join or overlap refreshes from separate sessions.
      return Future.value();
    }
    final result = Future<String?>(() async {
      try {
        if (await storage.getAccessToken() != used || !_sameLogin(req)) {
          return null;
        }
        if (!await refresh!() || !_sameLogin(req)) return null;
        return await storage.getAccessToken();
      } catch (_) {
        return null;
      } finally {
        _inFlight = null;
      }
    });
    _inFlight = (session: session, token: used, result: result);
    return result;
  }
}
