import 'package:flutter_api_client/flutter_api_client.dart';

// Only the dot-shorthand form is fixed: a qualified `ResponseType.stream`
// reports undefined_enum_constant, which does not run data-driven fixes.
const options = RequestOptions(responseType: .stream);
