import '../core/request_options.dart';

/// Package-internal (not exported): entries `ApiClient` copies into the
/// [InterceptedRequest.extra] of a request sent with this exact
/// [RequestOptions] instance. It lets package code above the client (the
/// offline outbox) hand state to interceptors without new public surface.
///
/// Tag only a fresh instance you just built, never a caller-owned or `const`
/// one: every request sent with a tagged instance gets the entries.
///
// ponytail: keyed by instance, so code that copies the options before
// `ApiClient` sends them (e.g. a subclass overriding `request`) drops the
// entries. Move to a real field if that ever needs to work.
final Expando<Map<Object, Object?>> seededExtra = Expando('seededExtra');
