import 'package:flutter_api_client/flutter_api_client.dart';

ApiClientConfig build(ErrorMessageExtractor extractor) =>
    ApiClientConfig(baseUrl: 'https://api.example.com', responseHandler: extractor);
