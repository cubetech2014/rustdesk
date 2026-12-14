// CubeRemote Heartbeat 서비스 (60초 주기)
// + 첫 실행 시 RustDesk 영구 비밀번호 자동 발급, 플로팅 창/인증 모드 강제
//
// v1.0.30: Rust service heartbeat (cuberemote_heartbeat.rs) 와 redundancy 구조.
//   - Flutter window 가 살아있는 동안엔 양쪽 모두 동작 (이중 송신, 부하 무관 수준)
//   - Flutter window 가 죽으면 Rust service 가 단독으로 송신 (service 는 user 가 못 죽임)
//   - Flutter 가 등록 / 비번 생성 / 옵션 강제 같은 user 컨텍스트 작업 담당
//   - Rust 가 24/7 안정 송신 담당
//   - 양쪽이 공유하는 상태: C:\ProgramData\CubeRemote\agent.json (Flutter 가 mirror, Rust 가 read)
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'api_client.dart';
import 'config.dart';
import 'device_info.dart';
import 'update_service.dart';

const PREF_RD_PASSWORD = 'cuberemote_rustdesk_password';

class AgentService {
  static Timer? _timer;
  static bool _running = false;
  static bool _initialized = false;

  /// 서버가 이 장비를 끊었다 (다른 장비가 '기존 연결 끊고 교체' 로 등록함).
  /// main_hook 의 _UpdateGate 가 보고 있다가 등록 화면을 띄운다.
  static final ValueNotifier<bool> revoked = ValueNotifier(false);

  /// 매장에 등록돼 있나 (shop_id 가 있나). Android 홈 화면은 등록 전이면 RustDesk 기본 카드 대신
  /// 원격지원 대기 카드를 보인다 (support_wait_card.dart).
  /// onAppStart 가 runApp 전에 채우고, 등록하면 start() 가 true, 끊기면(410) false.
  static final ValueNotifier<bool> registered = ValueNotifier(false);

  static bool _waitingOptionsApplied = false;

  /// 등록 전 원격지원: 임시 비밀번호(숫자 8자리)로 받는다. support flavor(main_hook _initSupport)와 같은 값.
  /// 등록하면 start() → _initOnce 가 영구 비밀번호로 되돌린다.
  ///
  /// 프로세스당 한 번만 — 홈 탭을 오갈 때마다 다시 하면 고객이 불러주는 사이 비밀번호가 바뀐다.
  /// 등록됐다가 끊기면(410) 다시 해야 하므로 start() 가 플래그를 푼다.
  static Future<void> applyWaitingOptions() async {
    if (_waitingOptionsApplied || registered.value) return;
    _waitingOptionsApplied = true;
    try {
      // 서비스 시작 때 '다른 앱 위에 표시' 권한을 묻지 않게 (등록된 agent 와 같은 값)
      await bind.mainSetLocalOption(key: 'disable-floating-window', value: 'Y');
      await bind.mainSetOption(key: 'verification-method', value: 'use-temporary-password');
      await bind.mainSetOption(key: 'approve-mode', value: 'password');
      await bind.mainSetOption(key: 'temporary-password-length', value: '8');
      await bind.mainSetOption(key: 'allow-numeric-one-time-password', value: 'Y');
      // 옵션만 바꾸면 이미 만들어진 임시 비번이 그대로 남는다 (main_hook _initSupport v1.0.34 참고)
      await bind.mainUpdateTemporaryPassword();
    } catch (_) {}
  }

  static Future<bool> isAgentMode() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getString(PREF_SHOP_ID) ?? '').isNotEmpty;
  }

  /// 1회만 실행: RustDesk 옵션 + 영구 비밀번호 자동 설정
  /// - 플로팅 창 비활성화
  /// - 비밀번호 인증 모드 (수락 불필요)
  /// - 연결 관리 창 숨김 (Windows)
  /// - 영구 비밀번호: 없으면 생성, 있으면 그대로 RustDesk에 다시 적용
  static Future<String?> _initOnce() async {
    if (_initialized) return null;
    final prefs = await SharedPreferences.getInstance();

    // 옵션 강제 (이미 같은 값이면 no-op)
    try {
      await bind.mainSetLocalOption(key: 'disable-floating-window', value: 'Y');
    } catch (_) {}
    try {
      await bind.mainSetOption(key: 'verification-method', value: 'use-permanent-password');
    } catch (_) {}
    try {
      await bind.mainSetOption(key: 'approve-mode', value: 'password');
    } catch (_) {}
    // Windows: 원격 접속 시 POS 화면에 뜨는 연결 관리 창(--cm)을 숨긴다.
    //   RustDesk 의 hide_cm() 은 이 값 + 위 두 옵션(password / use-permanent-password)
    //   셋이 모두 맞아야 켜지고, custom client(APP_NAME != RustDesk)에서만 동작한다.
    //   CM 은 이 값을 시작할 때 한 번만 읽는다 (main.dart runConnectionManagerScreen).
    //   관리자가 채팅을 보내면 CM 창이 다시 나타난다 (chat_model.receive). Android 는 무관.
    try {
      await bind.mainSetOption(key: 'allow-hide-cm', value: 'Y');
    } catch (_) {}

    // 영구 비밀번호: 저장된 게 있으면 재사용, 없으면 새로 생성
    var pwd = prefs.getString(PREF_RD_PASSWORD) ?? '';
    if (pwd.isEmpty) {
      pwd = _generatePassword(12);
      await prefs.setString(PREF_RD_PASSWORD, pwd);
    }
    try {
      await bind.mainSetPermanentPasswordWithResult(password: pwd);
    } catch (_) {}

    _initialized = true;
    return pwd;
  }

  static String _generatePassword(int length) {
    const chars = 'abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final r = Random.secure();
    return List.generate(length, (_) => chars[r.nextInt(chars.length)]).join();
  }

  static Future<void> start() async {
    if (_running) return;
    if (!await isAgentMode()) return;
    _running = true;
    revoked.value = false;
    registered.value = true;
    // 등록 전 원격지원(임시 비밀번호)을 거쳐 같은 프로세스에서 등록했을 수 있다 —
    // 첫 heartbeat 에서 영구 비밀번호 옵션을 다시 걸게 한다
    _initialized = false;
    _waitingOptionsApplied = false;

    // 시작과 함께 백그라운드 업데이트 체크 (1회)
    UpdateService.checkInBackground();

    // 즉시 1회 전송 후 주기 시작
    _sendOnce();
    _timer = Timer.periodic(
      const Duration(seconds: HEARTBEAT_INTERVAL_SECONDS),
      (_) => _sendOnce(),
    );
  }

  static void stop() {
    _timer?.cancel();
    _timer = null;
    _running = false;
  }

  /// 서버가 410 을 줬다 — 이 매장에 다른 장비가 교체로 등록됐다.
  /// 등록을 풀어서 heartbeat 를 멈추고 (Flutter + Rust service 둘 다) 등록 화면으로 보낸다.
  /// 대리점 코드 / 매장명 / 장비 닉네임은 남겨 둔다 — 재등록 화면에 미리 채워진다.
  static Future<void> _onRevoked(SharedPreferences prefs) async {
    stop();
    await prefs.remove(PREF_SHOP_ID);
    await prefs.setBool(PREF_REVOKED, true);
    if (Platform.isWindows) {
      // Rust service heartbeat 는 agent.json 이 없으면 조용히 쉰다 (cuberemote_heartbeat.rs)
      try {
        final programData = Platform.environment['PROGRAMDATA'] ?? r'C:\ProgramData';
        final file = File('$programData\\CubeRemote\\agent.json');
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
    registered.value = false;
    revoked.value = true;
  }

  static Future<void> _sendOnce() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final shopId   = prefs.getString(PREF_SHOP_ID)   ?? '';
      final pId      = prefs.getString(PREF_P_ID)      ?? '';
      final hId      = prefs.getString(PREF_H_ID)      ?? '';
      final shopNm   = prefs.getString(PREF_SHOP_NM)   ?? '';
      final deviceNm = prefs.getString(PREF_DEVICE_NM) ?? '';
      if (shopId.isEmpty) return;

      // RustDesk 가 ID 발급하기 전엔 heartbeat 보류 (fake device_id 로 row 만들지 않기 위함)
      final deviceId = await DeviceInfoHelper.getRustDeskId();
      if (deviceId == null) return;

      // 옵션 + 영구 비밀번호 1회 셋업 (RustDesk init 후 시점 보장)
      await _initOnce();
      final pwd = prefs.getString(PREF_RD_PASSWORD) ?? '';

      // RustDesk 본체 버전 (예: "1.4.6") — 호출 실패 시 빈 값
      String remoteVersion = '';
      try {
        remoteVersion = await bind.mainGetVersion();
      } catch (_) {}

      final result = await ApiClient.sendHeartbeat({
        'device_id':     deviceId,
        'p_id':          pId,
        'h_id':          hId,
        'shop_id':       shopId,
        'shop_nm':       shopNm,
        'device_nm':     deviceNm,
        'device_name':   await DeviceInfoHelper.getDeviceName(),
        'ip':            await DeviceInfoHelper.getIpAddress(),
        'battery':       await DeviceInfoHelper.getBatteryLevel(),
        'network':       await DeviceInfoHelper.getNetworkType(),
        'platform':      DeviceInfoHelper.platform,
        'agent_version': AGENT_VERSION,        // 빌드 tag (apply.sh 가 갱신)
        'remote_version': remoteVersion,       // RustDesk 본체 버전
        'app_version':   await DeviceInfoHelper.getAppVersion(),
        'os_version':    await DeviceInfoHelper.getOsVersion(),
        'rustdesk_password': pwd,
      });
      if (result == HeartbeatResult.revoked) {
        // agent.json 을 다시 쓰기 전에 멈춘다 — 쓰면 Rust service 가 계속 보낸다
        await _onRevoked(prefs);
        return;
      }

      // v1.0.30: Rust service heartbeat (cuberemote_heartbeat.rs) 가 읽을 수 있게
      //   ProgramData/CubeRemote/agent.json 에 등록 정보 + 비번 mirror.
      //   윈도우 한정 — 다른 platform 은 service 분리 안 됨.
      if (Platform.isWindows) {
        await _mirrorAgentJson(
          shopId: shopId,
          pId: pId,
          hId: hId,
          shopNm: shopNm,
          deviceNm: deviceNm,
          rustdeskPassword: pwd,
        );
      }
    } catch (_) {}
  }

  /// Flutter window 와 Rust service 가 공유하는 등록 데이터.
  /// Flutter 가 etcd-style write, Rust 가 read-only.
  /// atomic write: temp 파일 → rename 으로 partial-read race 방지.
  static Future<void> _mirrorAgentJson({
    required String shopId,
    required String pId,
    required String hId,
    required String shopNm,
    required String deviceNm,
    required String rustdeskPassword,
  }) async {
    try {
      final programData = Platform.environment['PROGRAMDATA'] ?? r'C:\ProgramData';
      final dir = Directory('$programData\\CubeRemote');
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final finalFile = File('${dir.path}\\agent.json');
      final tempFile  = File('${dir.path}\\agent.json.tmp');
      final json = jsonEncode({
        'shop_id': shopId,
        'p_id': pId,
        'h_id': hId,
        'shop_nm': shopNm,
        'device_nm': deviceNm,
        'rustdesk_password': rustdeskPassword,
        'agent_version': AGENT_VERSION,
      });
      await tempFile.writeAsString(json);
      // Windows 의 rename 은 destination 존재 시 실패 — delete + rename 패턴
      if (await finalFile.exists()) {
        await finalFile.delete();
      }
      await tempFile.rename(finalFile.path);
    } catch (_) {
      // 실패해도 Flutter 측 heartbeat 는 정상 진행 — Rust 가 한 cycle 늦게 받을 뿐
    }
  }
}
