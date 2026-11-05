final class FriendInviteQrParser {
  FriendInviteQrParser._();

  static final RegExp _tokenPattern = RegExp(r'^[A-Za-z0-9_-]{43}$');

  static String parseToken(String payload) {
    final Uri? uri = Uri.tryParse(payload);
    if (uri == null ||
        uri.scheme != 'mywechat' ||
        !uri.hasAuthority ||
        uri.host != 'friend-invite' ||
        uri.userInfo.isNotEmpty ||
        uri.hasPort ||
        uri.path.isNotEmpty ||
        !uri.hasQuery ||
        uri.hasFragment) {
      throw const FormatException('好友邀请二维码格式无效');
    }

    final Map<String, List<String>> parameters = uri.queryParametersAll;
    final List<String>? tokens = parameters['token'];
    if (parameters.length != 1 ||
        tokens == null ||
        tokens.length != 1 ||
        !_tokenPattern.hasMatch(tokens.single) ||
        payload != 'mywechat://friend-invite?token=${tokens.single}') {
      throw const FormatException('好友邀请二维码格式无效');
    }
    return tokens.single;
  }
}

String parseFriendInviteQrPayload(String payload) =>
    FriendInviteQrParser.parseToken(payload);
