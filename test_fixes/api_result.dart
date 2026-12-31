import 'package:flutter_api_client/flutter_api_client.dart';

void use(ApiResult<int> result, Success<String> success) {
  final int? value = result.dataOrNull;
  final ApiException? error = result.errorOrNull;
  final String? text = success.dataOrNull;
  print('$value $error $text');
}
