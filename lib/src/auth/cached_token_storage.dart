import 'token_storage.dart';

/// Wraps any [TokenStorage] with an in-memory cache so reads are sync-fast
/// and writes return immediately (persistence happens in the background).
///
/// The cache is populated on the first read of each token and kept in sync on
/// every write. Writes update the cache synchronously and forward to the
/// delegate without awaiting it, so a write returns before the slower backend
/// has finished persisting. Background writes are chained in order; a failed
/// delegate write is reported through [onWriteError] (and otherwise swallowed
/// so it never surfaces as an unhandled zone error).
class CachedTokenStorage implements TokenStorage {
  CachedTokenStorage(this._delegate, {this.onWriteError});

  final TokenStorage _delegate;

  /// Called when a background delegate write fails. Optional; defaults to
  /// swallowing the error.
  final void Function(Object error, StackTrace st)? onWriteError;

  String? _accessToken;
  String? _refreshToken;
  bool _accessLoaded = false;
  bool _refreshLoaded = false;
  int _generation = 0;

  /// Pending background delegate writes, chained so they land in call order
  /// and [clear] can wait them out.
  Future<void> _pendingWrites = Future<void>.value();

  void _enqueueWrite(Future<void> Function() write) {
    _pendingWrites = _pendingWrites.then((_) => write()).then(
      (_) {},
      onError: (Object e, StackTrace st) {
        try {
          onWriteError?.call(e, st);
        } catch (_) {}
      },
    );
  }

  @override
  Future<String?> getAccessToken() async {
    while (!_accessLoaded) {
      final generation = _generation;
      await _pendingWrites;
      if (_accessLoaded || generation != _generation) continue;
      final value = await _delegate.getAccessToken();
      if (_accessLoaded || generation != _generation) continue;
      _accessToken = value;
      _accessLoaded = true;
    }
    return _accessToken;
  }

  @override
  Future<void> setAccessToken(String? token) async {
    _accessToken = token;
    _accessLoaded = true;
    _enqueueWrite(() => _delegate.setAccessToken(token));
  }

  @override
  Future<String?> getRefreshToken() async {
    while (!_refreshLoaded) {
      final generation = _generation;
      await _pendingWrites;
      if (_refreshLoaded || generation != _generation) continue;
      final value = await _delegate.getRefreshToken();
      if (_refreshLoaded || generation != _generation) continue;
      _refreshToken = value;
      _refreshLoaded = true;
    }
    return _refreshToken;
  }

  @override
  Future<void> setRefreshToken(String? token) async {
    _refreshToken = token;
    _refreshLoaded = true;
    _enqueueWrite(() => _delegate.setRefreshToken(token));
  }

  /// Fire-and-forget alias for [setAccessToken] when the caller does not need
  /// the [Future]: updates the cache immediately and persists in the
  /// background.
  @Deprecated(
    'Use setAccessToken. To be removed in 2.0.0.',
  )
  void updateAccessToken(String? token) => setAccessToken(token);

  /// Fire-and-forget alias for [setRefreshToken]; see [updateAccessToken].
  @Deprecated(
    'Use setRefreshToken. To be removed in 2.0.0.',
  )
  void updateRefreshToken(String? token) => setRefreshToken(token);

  /// Drops the in-memory cache. Next read will hit the delegate.
  void clearCache() {
    _generation++;
    _accessToken = null;
    _refreshToken = null;
    _accessLoaded = false;
    _refreshLoaded = false;
  }

  /// Immediately mask both tokens. The delegate clear is ordered between
  /// earlier writes and any later login. A failed clear is reported to the
  /// caller and leaves the in-memory session signed out.
  @override
  Future<void> clear() {
    _generation++;
    _accessToken = null;
    _refreshToken = null;
    _accessLoaded = true;
    _refreshLoaded = true;
    final clearing = _pendingWrites.then((_) => _delegate.clear());
    // Failure must not poison the queue or silently drop a later login.
    _pendingWrites = clearing.catchError((Object _) {});
    return clearing;
  }
}
