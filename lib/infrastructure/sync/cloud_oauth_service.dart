import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

class PkceChallenge {
  const PkceChallenge({
    required this.codeVerifier,
    required this.codeChallenge,
    required this.state,
  });

  final String codeVerifier;
  final String codeChallenge;
  final String state;
}

class CloudOAuthTokens {
  const CloudOAuthTokens({
    required this.accessToken,
    this.refreshToken,
    this.expiresAt,
    this.accountName,
  });

  final String accessToken;
  final String? refreshToken;
  final int? expiresAt;
  final String? accountName;
}

/// OAuth 2.0 PKCE loopback service for Google Drive and Microsoft OneDrive,
/// compatible with desktop Netcatty's OAuth endpoints and scopes.
class CloudOAuthService {
  CloudOAuthService({
    http.Client? client,
    this.requestTimeout = const Duration(seconds: 25),
  })  : _client = client ?? http.Client(),
        _ownsClient = client == null;

  static const defaultGoogleClientId = String.fromEnvironment(
    'GOOGLE_OAUTH_CLIENT_ID',
  );
  static const defaultGoogleClientSecret = String.fromEnvironment(
    'GOOGLE_OAUTH_CLIENT_SECRET',
  );
  static const defaultOneDriveClientId = String.fromEnvironment(
    'ONEDRIVE_OAUTH_CLIENT_ID',
  );

  static const googleAuthUrl = 'https://accounts.google.com/o/oauth2/v2/auth';
  static const googleTokenUrl = 'https://oauth2.googleapis.com/token';
  static const googleUserInfoUrl =
      'https://www.googleapis.com/oauth2/v2/userinfo';
  static const googleScope = 'https://www.googleapis.com/auth/drive.appdata '
      'https://www.googleapis.com/auth/userinfo.profile '
      'https://www.googleapis.com/auth/userinfo.email';

  static const oneDriveAuthUrl =
      'https://login.microsoftonline.com/consumers/oauth2/v2.0/authorize';
  static const oneDriveTokenUrl =
      'https://login.microsoftonline.com/consumers/oauth2/v2.0/token';
  static const oneDriveUserInfoUrl = 'https://graph.microsoft.com/v1.0/me';
  static const oneDriveScope =
      'https://graph.microsoft.com/Files.ReadWrite.AppFolder '
      'https://graph.microsoft.com/User.Read '
      'offline_access';

  final http.Client _client;
  final bool _ownsClient;
  final Duration requestTimeout;

  static Future<PkceChallenge> generatePkceChallenge() async {
    final random = Random.secure();
    final verifierBytes = List<int>.generate(32, (_) => random.nextInt(256));
    final stateBytes = List<int>.generate(16, (_) => random.nextInt(256));
    final codeVerifier = _base64UrlNoPadding(verifierBytes);
    final hash = await Sha256().hash(ascii.encode(codeVerifier));
    return PkceChallenge(
      codeVerifier: codeVerifier,
      codeChallenge: _base64UrlNoPadding(hash.bytes),
      state: _base64UrlNoPadding(stateBytes),
    );
  }

  static String _base64UrlNoPadding(List<int> bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');

  static Uri buildGoogleAuthUri({
    required String clientId,
    required String redirectUri,
    required PkceChallenge pkce,
  }) =>
      Uri.parse(googleAuthUrl).replace(
        queryParameters: {
          'client_id': clientId,
          'redirect_uri': redirectUri,
          'response_type': 'code',
          'scope': googleScope,
          'code_challenge': pkce.codeChallenge,
          'code_challenge_method': 'S256',
          'state': pkce.state,
          'access_type': 'offline',
          'prompt': 'consent',
        },
      );

  static Uri buildOneDriveAuthUri({
    required String clientId,
    required String redirectUri,
    required PkceChallenge pkce,
  }) =>
      Uri.parse(oneDriveAuthUrl).replace(
        queryParameters: {
          'client_id': clientId,
          'redirect_uri': redirectUri,
          'response_type': 'code',
          'scope': oneDriveScope,
          'code_challenge': pkce.codeChallenge,
          'code_challenge_method': 'S256',
          'state': pkce.state,
          'response_mode': 'query',
          'prompt': 'consent',
        },
      );

  Future<CloudOAuthTokens> authorizeGoogle({
    required String clientId,
    String? clientSecret,
    void Function(
      void Function(String callbackUrl) submitManualUrl,
      void Function() cancel,
    )? onWaitingForCallback,
    void Function()? onCodeReceived,
  }) async {
    final trimmedId = clientId.trim();
    if (trimmedId.isEmpty) {
      throw StateError('请先填写 Google OAuth Client ID');
    }
    final pkce = await generatePkceChallenge();
    final callback = await _runLoopbackAuth(
      pkce: pkce,
      buildAuthUri: (redirectUri) => buildGoogleAuthUri(
        clientId: trimmedId,
        redirectUri: redirectUri,
        pkce: pkce,
      ),
      onWaitingForCallback: onWaitingForCallback,
      onCodeReceived: onCodeReceived,
    );
    final tokens = await exchangeGoogleCode(
      clientId: trimmedId,
      clientSecret: clientSecret?.trim(),
      code: callback.code,
      codeVerifier: pkce.codeVerifier,
      redirectUri: callback.redirectUri,
    );
    String? accountName;
    try {
      accountName = await fetchGoogleUserInfo(tokens.accessToken);
    } on Object {
      accountName = null;
    }
    return CloudOAuthTokens(
      accessToken: tokens.accessToken,
      refreshToken: tokens.refreshToken,
      expiresAt: tokens.expiresAt,
      accountName: accountName,
    );
  }

  Future<CloudOAuthTokens> authorizeOneDrive({
    required String clientId,
    void Function(
      void Function(String callbackUrl) submitManualUrl,
      void Function() cancel,
    )? onWaitingForCallback,
    void Function()? onCodeReceived,
  }) async {
    final trimmedId = clientId.trim();
    if (trimmedId.isEmpty) {
      throw StateError('请先填写 OneDrive OAuth Client ID');
    }
    final pkce = await generatePkceChallenge();
    final callback = await _runLoopbackAuth(
      pkce: pkce,
      buildAuthUri: (redirectUri) => buildOneDriveAuthUri(
        clientId: trimmedId,
        redirectUri: redirectUri,
        pkce: pkce,
      ),
      onWaitingForCallback: onWaitingForCallback,
      onCodeReceived: onCodeReceived,
    );
    final tokens = await exchangeOneDriveCode(
      clientId: trimmedId,
      code: callback.code,
      codeVerifier: pkce.codeVerifier,
      redirectUri: callback.redirectUri,
    );
    String? accountName;
    try {
      accountName = await fetchOneDriveUserInfo(tokens.accessToken);
    } on Object {
      accountName = null;
    }
    return CloudOAuthTokens(
      accessToken: tokens.accessToken,
      refreshToken: tokens.refreshToken,
      expiresAt: tokens.expiresAt,
      accountName: accountName,
    );
  }

  static String extractCodeFromCallbackUri(
    Uri uri, {
    required String expectedState,
  }) {
    final query = uri.queryParameters;
    final error = query['error'];
    final errorDescription = query['error_description'];
    if (error != null && error.isNotEmpty) {
      throw StateError('OAuth 授权失败：${errorDescription ?? error}');
    }
    final state = query['state'];
    final code = query['code'];
    if (state != expectedState || code == null || code.isEmpty) {
      throw StateError('OAuth 回调校验失败');
    }
    return code;
  }

  Future<({String code, String redirectUri})> _runLoopbackAuth({
    required PkceChallenge pkce,
    required Uri Function(String redirectUri) buildAuthUri,
    void Function(
      void Function(String callbackUrl) submitManualUrl,
      void Function() cancel,
    )? onWaitingForCallback,
    void Function()? onCodeReceived,
    Duration timeout = const Duration(minutes: 3),
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final redirectUri = 'http://127.0.0.1:${server.port}/callback';
    final completer = Completer<String>();
    var openedInApp = false;
    late final StreamSubscription<HttpRequest> subscription;
    subscription = server.listen((request) async {
      final path = request.uri.path;
      if (path != '/callback') {
        request.response.statusCode = HttpStatus.notFound;
        try {
          await request.response.close();
        } on Object {
          // Ignore client disconnect on stray requests.
        }
        return;
      }
      final query = request.uri.queryParameters;
      if (!query.containsKey('code') && !query.containsKey('error')) {
        request.response.statusCode = HttpStatus.notFound;
        try {
          await request.response.close();
        } on Object {
          // Ignore client disconnect on stray requests.
        }
        return;
      }
      request.response.headers.contentType = ContentType.html;
      request.response.headers.set(HttpHeaders.connectionHeader, 'close');
      try {
        final code = extractCodeFromCallbackUri(
          request.uri,
          expectedState: pkce.state,
        );
        request.response.write(
          '<!doctype html><html><head><meta charset="utf-8">'
          '<meta name="viewport" content="width=device-width,initial-scale=1">'
          '<title>Netcatty Mobile</title></head>'
          '<body style="font-family:sans-serif;padding:32px;text-align:center;">'
          '<h2>授权成功</h2>'
          '<p>已完成授权，请返回 Netcatty Mobile。</p>'
          '</body></html>',
        );
        try {
          await request.response.flush();
          await request.response.close();
        } on Object {
          // Browser may close the connection immediately after receiving HTML.
        }
        if (!completer.isCompleted) {
          onCodeReceived?.call();
          completer.complete(code);
        }
      } on Object catch (error) {
        request.response.statusCode = HttpStatus.badRequest;
        request.response.write(
          '<!doctype html><html><head><meta charset="utf-8"></head>'
          '<body style="font-family:sans-serif;padding:32px;text-align:center;">'
          '<h2>授权失败</h2><p>${htmlEscape.convert('$error')}</p>'
          '</body></html>',
        );
        try {
          await request.response.flush();
          await request.response.close();
        } on Object {
          // Ignore client disconnect.
        }
        // Only abort the flow when the provider returned an error for our own state.
        if (query['state'] == pkce.state && !completer.isCompleted) {
          onCodeReceived?.call();
          completer.completeError(error);
        }
      }
    });

    onWaitingForCallback?.call(
      (String rawUrl) {
        try {
          final parsed = Uri.parse(rawUrl.trim());
          final code = extractCodeFromCallbackUri(
            parsed,
            expectedState: pkce.state,
          );
          if (!completer.isCompleted) {
            onCodeReceived?.call();
            completer.complete(code);
          }
        } on Object catch (error) {
          if (!completer.isCompleted) {
            completer.completeError(error);
          }
        }
      },
      () {
        if (!completer.isCompleted) {
          completer.completeError(StateError('已取消 OAuth 授权'));
        }
      },
    );

    try {
      final authUri = buildAuthUri(redirectUri);
      openedInApp = await launchUrl(
        authUri,
        mode: LaunchMode.inAppBrowserView,
      );
      if (!openedInApp) {
        final openedExternal = await launchUrl(
          authUri,
          mode: LaunchMode.externalApplication,
        );
        if (!openedExternal) {
          throw StateError('无法打开系统浏览器进行 OAuth 授权');
        }
      }
      final code = await completer.future.timeout(
        timeout,
        onTimeout: () => throw TimeoutException('OAuth 授权超时'),
      );
      return (code: code, redirectUri: redirectUri);
    } finally {
      if (openedInApp) {
        unawaited(closeInAppWebView().catchError((_) {}));
      }
      await subscription.cancel();
      await server.close(force: true);
    }
  }

  Future<CloudOAuthTokens> exchangeGoogleCode({
    required String clientId,
    String? clientSecret,
    required String code,
    required String codeVerifier,
    required String redirectUri,
  }) async =>
      _postTokenRequest(
        Uri.parse(googleTokenUrl),
        {
          'client_id': clientId,
          if (clientSecret != null && clientSecret.isNotEmpty)
            'client_secret': clientSecret,
          'code': code,
          'code_verifier': codeVerifier,
          'grant_type': 'authorization_code',
          'redirect_uri': redirectUri,
        },
        label: 'Google 令牌交换',
      );

  Future<CloudOAuthTokens> refreshGoogleToken({
    required String clientId,
    String? clientSecret,
    required String refreshToken,
  }) async =>
      _postTokenRequest(
        Uri.parse(googleTokenUrl),
        {
          'client_id': clientId,
          if (clientSecret != null && clientSecret.isNotEmpty)
            'client_secret': clientSecret,
          'refresh_token': refreshToken,
          'grant_type': 'refresh_token',
        },
        fallbackRefreshToken: refreshToken,
        label: 'Google 令牌刷新',
      );

  Future<CloudOAuthTokens> exchangeOneDriveCode({
    required String clientId,
    required String code,
    required String codeVerifier,
    required String redirectUri,
  }) async =>
      _postTokenRequest(
        Uri.parse(oneDriveTokenUrl),
        {
          'client_id': clientId,
          'code': code,
          'code_verifier': codeVerifier,
          'grant_type': 'authorization_code',
          'redirect_uri': redirectUri,
          'scope': oneDriveScope,
        },
        label: 'OneDrive 令牌交换',
      );

  Future<CloudOAuthTokens> refreshOneDriveToken({
    required String clientId,
    required String refreshToken,
  }) async =>
      _postTokenRequest(
        Uri.parse(oneDriveTokenUrl),
        {
          'client_id': clientId,
          'refresh_token': refreshToken,
          'grant_type': 'refresh_token',
          'scope': oneDriveScope,
        },
        fallbackRefreshToken: refreshToken,
        label: 'OneDrive 令牌刷新',
      );

  Future<CloudOAuthTokens> _postTokenRequest(
    Uri uri,
    Map<String, String> body, {
    String? fallbackRefreshToken,
    required String label,
  }) async {
    final response = await _client
        .post(
          uri,
          headers: const {'accept': 'application/json'},
          body: body,
        )
        .timeout(requestTimeout);
    final json = _decodeJson(response.body);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final error = json['error']?.toString() ?? '';
      final desc = json['error_description']?.toString() ??
          json['message']?.toString() ??
          response.body;
      if (error == 'invalid_grant') {
        throw StateError('$label失败：授权已过期或被撤销，请重新登录');
      }
      throw StateError('$label失败 (${response.statusCode})：$desc');
    }
    final accessToken = json['access_token']?.toString() ?? '';
    if (accessToken.isEmpty) {
      throw StateError('$label响应缺少 access_token');
    }
    final rawExpiresIn = json['expires_in'];
    final expiresIn = rawExpiresIn is num
        ? rawExpiresIn.toInt()
        : int.tryParse(rawExpiresIn?.toString() ?? '') ?? 3600;
    final expiresAt = DateTime.now().millisecondsSinceEpoch + expiresIn * 1000;
    final nextRefresh = json['refresh_token']?.toString();
    return CloudOAuthTokens(
      accessToken: accessToken,
      refreshToken: (nextRefresh != null && nextRefresh.isNotEmpty)
          ? nextRefresh
          : fallbackRefreshToken,
      expiresAt: expiresAt,
    );
  }

  Future<String?> fetchGoogleUserInfo(String accessToken) async {
    final response = await _client.get(
      Uri.parse(googleUserInfoUrl),
      headers: {'authorization': 'Bearer $accessToken'},
    ).timeout(requestTimeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError('读取 Google 账号信息失败 (${response.statusCode})');
    }
    final json = _decodeJson(response.body);
    return (json['email'] ?? json['name'])?.toString();
  }

  Future<String?> fetchOneDriveUserInfo(String accessToken) async {
    final response = await _client.get(
      Uri.parse(oneDriveUserInfoUrl),
      headers: {'authorization': 'Bearer $accessToken'},
    ).timeout(requestTimeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError('读取 OneDrive 账号信息失败 (${response.statusCode})');
    }
    final json = _decodeJson(response.body);
    return (json['mail'] ?? json['userPrincipalName'] ?? json['displayName'])
        ?.toString();
  }

  Map<String, dynamic> _decodeJson(String body) {
    try {
      final decoded = jsonDecode(body);
      return decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
    } on FormatException {
      return <String, dynamic>{};
    }
  }

  void close() {
    if (_ownsClient) _client.close();
  }
}
