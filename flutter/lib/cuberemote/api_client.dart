// CubeRemote 서버 API 클라이언트
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'config.dart';

class ApiClient {
  static final _client = http.Client();
  static const _timeout = Duration(seconds: 10);

  /// POST /register_device.php — 대리점 코드 + 매장명으로 등록.
  /// 같은 대리점에 같은 매장명이 없으면 서버가 매장을 새로 만든다.
  ///
  /// 실패하면 {valid: false, error: 등록 화면에 그대로 보일 문구} 를 돌려준다.
  /// 예전엔 모든 실패를 null 로 뭉개서 '서버 검증 실패' 만 떴고, 매장 미등록인지
  /// 인증서 문제인지 네트워크 문제인지 현장에서 알 수 없었다 (2026-09-30 BF01).
  ///
  /// 그 매장에 다른 장비가 있으면 서버가 409 로 {result: 'shop_in_use', shop_nm, devices}
  /// 를 준다. 그대로 돌려주면 등록 화면이 교체 / 추가 / 취소 를 묻고 [mode] 를 붙여 다시 부른다.
  ///   [deviceId] 이 장비의 RustDesk ID. 재등록이면 서버가 묻지 않고, 교체할 때 자신은 끊지 않는다
  ///   [mode]     '' (아직 안 물음) / 'replace' / 'add'
  static Future<Map<String, dynamic>> registerDevice({
    required String partnerCode,
    required String shopNm,
    String deviceId = '',
    String mode = '',
  }) async {
    try {
      final resp = await _client
          .post(
            Uri.parse('$API_BASE/register_device.php'),
            headers: {'Content-Type': 'application/json; charset=utf-8'},
            body: jsonEncode({
              'partner_code': partnerCode,
              'shop_nm': shopNm,
              'device_id': deviceId,
              'mode': mode,
            }),
          )
          .timeout(_timeout);
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        return jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
      }
      if (resp.statusCode == 409) {
        try {
          final body = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
          if (body['result'] == 'shop_in_use') return body;
        } catch (_) {}
      }
      // 4xx 는 서버가 화면에 그대로 보일 문구를 준다 (없는 대리점 코드, 차단된 매장 등)
      if (resp.statusCode >= 400 && resp.statusCode < 500) {
        try {
          final msg = (jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>)['error'];
          if (msg is String && msg.isNotEmpty) return _verifyFail(msg);
        } catch (_) {}
      }
      return _verifyFail('서버 오류입니다 (HTTP ${resp.statusCode}). 잠시 후 다시 시도해 주세요.');
    } on TlsException catch (e) {
      // http 패키지는 TLS 오류를 감싸지 않고 그대로 던진다
      return _verifyFail('서버 인증서를 확인하지 못했습니다.\n'
          'PC 의 날짜와 시간이 맞는지 확인해 주세요.\n(${_osDetail(e.osError, e.message)})');
    } on TimeoutException {
      return _verifyFail('서버 응답이 없습니다. 인터넷 연결을 확인해 주세요.');
    } on SocketException catch (e) {
      return _verifyFail('서버에 연결할 수 없습니다. 인터넷 연결을 확인해 주세요.\n'
          '(${_osDetail(e.osError, e.message)})');
    } catch (e) {
      return _verifyFail('서버 검증 실패\n($e)');
    }
  }

  static Map<String, dynamic> _verifyFail(String error) => {'valid': false, 'error': error};

  // OS 가 준 문구는 앞뒤에 줄바꿈/탭이 붙어 온다
  static String _osDetail(OSError? os, String fallback) => (os?.message ?? fallback).trim();

  /// 410 = 다른 장비로 교체되어 서버가 이 장비를 끊었다 (register_device.php 의 replace).
  /// 다시 등록하기 전까지 서버는 이 장비의 heartbeat 를 받지 않는다.
  static Future<HeartbeatResult> sendHeartbeat(Map<String, dynamic> data) async {
    try {
      final resp = await _client
          .post(
            Uri.parse('$API_BASE/heartbeat.php'),
            headers: {'Content-Type': 'application/json; charset=utf-8'},
            body: jsonEncode(data),
          )
          .timeout(_timeout);
      if (resp.statusCode >= 200 && resp.statusCode < 300) return HeartbeatResult.ok;
      if (resp.statusCode == 410) return HeartbeatResult.revoked;
      return HeartbeatResult.failed;
    } catch (_) {
      return HeartbeatResult.failed;
    }
  }

  /// [arch] 는 빌드 ABI (arm64 / armv7 / x64 / x86). 비우면 파라미터 자체를 생략해서
  /// 서버가 플랫폼 기본값으로 응답 — 구버전 클라이언트와 같은 동작.
  static Future<Map<String, dynamic>?> checkUpdate(
      String platform, String currentVersion, String flavor,
      {String arch = ''}) async {
    try {
      final uri = Uri.parse('$API_BASE/check_update.php').replace(
        queryParameters: {
          'platform': platform,
          'version': currentVersion,
          'flavor': flavor,
          if (arch.isNotEmpty) 'arch': arch,
        },
      );
      final resp = await _client.get(uri).timeout(_timeout);
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        return jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
      }
    } catch (_) {}
    return null;
  }

  static Future<void> sendLog(String deviceId, String level, String message) async {
    try {
      await _client
          .post(
            Uri.parse('$API_BASE/logs.php'),
            headers: {'Content-Type': 'application/json; charset=utf-8'},
            body: jsonEncode({
              'device_id': deviceId,
              'level': level,
              'message': message,
            }),
          )
          .timeout(_timeout);
    } catch (_) {}
  }

  // ────────── viewer flavor 인증 ──────────

  /// POST /viewer_login.php
  /// 응답:
  ///   { result: "ok",     token, expires_in, user: {...} }     → 성공
  ///   { result: "conflict", existing: {device_label, last_active} } → 다른 기기 활성 (HTTP 409)
  ///   { error: "..." }                                          → 실패 (401/403/500)
  static Future<Map<String, dynamic>?> viewerLogin({
    required String id,
    required String pw,
    required String deviceFingerprint,
    required String deviceLabel,
    bool forceTakeover = false,
  }) async {
    try {
      final resp = await _client
          .post(
            Uri.parse('$API_BASE/viewer_login.php'),
            headers: {'Content-Type': 'application/json; charset=utf-8'},
            body: jsonEncode({
              'id': id,
              'pw': pw,
              'device_fingerprint': deviceFingerprint,
              'device_label': deviceLabel,
              'force_takeover': forceTakeover,
            }),
          )
          .timeout(_timeout);
      // 200 (ok), 409 (conflict), 401/403/500 (error) 모두 body 파싱 시도
      final body = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
      body['_status'] = resp.statusCode;
      return body;
    } catch (_) {
      return null;
    }
  }

  /// GET /viewer_session.php (Bearer 토큰)
  /// 200 → 유효, last_active 갱신됨
  /// 401 → 만료 / 다른 기기 로그인으로 강제 로그아웃됨 / 토큰 invalid
  static Future<Map<String, dynamic>?> viewerSession(String token) async {
    try {
      final resp = await _client
          .get(
            Uri.parse('$API_BASE/viewer_session.php'),
            headers: {'Authorization': 'Bearer $token'},
          )
          .timeout(_timeout);
      if (resp.statusCode == 200) {
        return jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
      }
      // 401 → 호출자가 로그아웃 처리해야 함 (null 반환)
    } catch (_) {}
    return null;
  }

  /// POST /viewer_logout.php (Bearer 토큰)
  static Future<void> viewerLogout(String token) async {
    try {
      await _client
          .post(
            Uri.parse('$API_BASE/viewer_logout.php'),
            headers: {'Authorization': 'Bearer $token'},
          )
          .timeout(_timeout);
    } catch (_) {}
  }
}

enum HeartbeatResult {
  ok,
  failed,   // 네트워크 / 서버 오류 — 다음 주기에 다시 보낸다
  revoked,  // 410 — 다른 장비로 교체되어 끊겼다. AgentService 가 등록을 푼다
}
