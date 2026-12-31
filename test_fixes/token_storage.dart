import 'package:flutter_api_client/flutter_api_client.dart';

void use(CachedTokenStorage storage) {
  storage.updateAccessToken('access');
  storage.updateRefreshToken(null);
}
