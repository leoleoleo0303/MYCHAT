import 'package:http/http.dart' as http;

bool get downloadRemoteBeforePlay => false;

Future<String> downloadToCache(http.Client client, String url, String key) =>
    throw UnsupportedError('此平台直接在线播放');
