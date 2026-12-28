import 'interceptor.dart';

/// Marks an interceptor whose error hook performs a terminal side effect.
/// The chain defers these hooks until all retry and recovery hooks decline.
abstract interface class TerminalErrorInterceptor implements Interceptor {}
