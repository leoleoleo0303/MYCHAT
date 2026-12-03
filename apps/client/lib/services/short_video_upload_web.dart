import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:http/http.dart' as http;
import 'package:web/web.dart' as web;

final class ShortVideoUpload {
  ShortVideoUpload._(this._file);

  final web.File _file;

  String get name => _file.name;
  int get size => _file.size;

  static Future<ShortVideoUpload?> pick() async {
    final web.HTMLInputElement input =
        web.document.createElement('input') as web.HTMLInputElement
          ..type = 'file'
          ..accept = '.mp4,.mov'
          ..hidden = true.toJS;
    final Completer<ShortVideoUpload?> picked = Completer<ShortVideoUpload?>();
    input.addEventListener(
      'change',
      ((web.Event _) {
        final web.File? file = input.files?.item(0);
        picked.complete(file == null ? null : ShortVideoUpload._(file));
      }).toJS,
    );
    input.addEventListener(
      'cancel',
      ((web.Event _) => picked.complete(null)).toJS,
    );
    web.document.body!.appendChild(input);
    try {
      input.click();
      return await picked.future;
    } finally {
      input.remove();
    }
  }

  Future<http.Response> send({
    required http.Client client,
    required Uri uri,
    required String token,
    required Map<String, String> fields,
    required void Function(double) onProgress,
  }) async {
    // BrowserClient aggregates Dart multipart streams. Keep the file in the browser.
    final web.FormData form = web.FormData();
    fields.forEach((name, value) => form.append(name, value.toJS));
    form.append('video', _file, _file.name);
    final web.XMLHttpRequest request = web.XMLHttpRequest();
    final Completer<http.Response> result = Completer<http.Response>();
    request.open('POST', uri.toString());
    request.setRequestHeader('Accept', 'application/json');
    request.setRequestHeader('Authorization', 'Bearer $token');
    request.upload.addEventListener(
      'progress',
      ((web.ProgressEvent event) {
        if (event.lengthComputable && event.total > 0) {
          onProgress(event.loaded / event.total);
        }
      }).toJS,
    );
    request.addEventListener(
      'load',
      ((web.Event _) {
        result.complete(
          http.Response.bytes(
            utf8.encode(request.responseText),
            request.status,
          ),
        );
      }).toJS,
    );
    void onFailure(web.Event _) {
      result.completeError(http.ClientException('无法上传视频', uri));
    }

    request.addEventListener('error', onFailure.toJS);
    request.addEventListener('abort', onFailure.toJS);
    request.send(form);
    return result.future;
  }
}
