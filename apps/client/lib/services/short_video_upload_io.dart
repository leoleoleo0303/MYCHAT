import 'package:file_picker/file_picker.dart';
import 'package:http/http.dart' as http;

final class ShortVideoUpload {
  ShortVideoUpload._(this.name, this.size, this._openRead);

  final String name;
  final int size;
  final Stream<List<int>> Function() _openRead;

  static Future<ShortVideoUpload?> pick() async {
    final FilePickerResult? result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: <String>['mp4', 'mov'],
    );
    if (result == null) return null;
    final file = result.xFiles.single;
    return ShortVideoUpload._(file.name, await file.length(), file.openRead);
  }

  Future<http.Response> send({
    required http.Client client,
    required Uri uri,
    required String token,
    required Map<String, String> fields,
    required void Function(double) onProgress,
  }) async {
    int sent = 0;
    final http.MultipartRequest request = http.MultipartRequest('POST', uri)
      ..headers['Accept'] = 'application/json'
      ..headers['Authorization'] = 'Bearer $token'
      ..fields.addAll(fields)
      ..files.add(
        http.MultipartFile(
          'video',
          _openRead().map((chunk) {
            sent += chunk.length;
            onProgress(sent / size);
            return chunk;
          }),
          size,
          filename: name,
        ),
      );
    final http.StreamedResponse response = await client.send(request);
    return http.Response.fromStream(response);
  }
}
