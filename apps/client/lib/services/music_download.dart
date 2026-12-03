import 'package:http/http.dart' as http;

import 'music_download_stub.dart'
    if (dart.library.io) 'music_download_io.dart' as platform;

/// True where libmpv cannot open remote HTTPS audio itself (the Android audio
/// build fails on Jamendo/Openverse links), so tracks are fetched with Dart's
/// HTTP client first. Desktop libmpv and the browser stream directly.
bool get downloadRemoteBeforePlay => platform.downloadRemoteBeforePlay;

/// Downloads [url] into the app cache (reused for the same [key]) and
/// returns the local file path.
Future<String> downloadToCache(http.Client client, String url, String key) =>
    platform.downloadToCache(client, url, key);
