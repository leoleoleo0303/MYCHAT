import 'package:flutter_test/flutter_test.dart';
import 'package:mywechat_client/config/app_config.dart';

void main() {
  test('socket path follows the API path prefix', () {
    expect(AppConfig.socketPathForApiBase('http://localhost:3000/api'), '/socket.io');
    expect(AppConfig.socketPathForApiBase('https://deeprl.cn:18080/chat/api'), '/chat/socket.io');
    expect(AppConfig.socketPathForApiBase('https://deeprl.cn/chat/api/'), '/chat/socket.io');
    expect(AppConfig.socketPathForApiBase('https://a.example/x/y/api'), '/x/y/socket.io');
  });
}
