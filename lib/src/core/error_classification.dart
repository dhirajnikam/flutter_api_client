import 'api_exception.dart';

/// How the resilience features (retry, cache fallback, circuit breaker,
/// offline queue) read an [ApiException].
extension ApiExceptionClassification on ApiException {
  /// The origin may simply have been unreachable: trying again later can
  /// succeed without the request itself changing.
  bool get isTransient => this is NetworkError || this is TimeoutError;

  /// The request provably never left the device, so re-sending it cannot
  /// duplicate it.
  bool get neverSent {
    final self = this;
    return self is NetworkError && !self.sent;
  }
}

/// Whether the current attempt of a request may have reached the origin.
///
/// Kept in `InterceptedRequest.extra` under [sendStateKey]: the chain clears it
/// when an attempt starts and sets [maybeSent] just before the transport runs;
/// an interceptor that rejects an attempt before transport (the circuit
/// breaker) sets [neverSent]. Unset means unknown and is read as [maybeSent].
enum SendState { neverSent, maybeSent }

/// `InterceptedRequest.extra` key holding the attempt's [SendState].
final Object sendStateKey = Object();
