// CubeRemote 에이전트 등록 화면 (최초 실행 시 1회)
// Skip 시 RustDesk 뷰어 모드로만 동작
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'agent_service.dart';
import 'api_client.dart';
import 'config.dart';
import 'device_info.dart';

class CubeRemoteRegistrationPage extends StatefulWidget {
  final VoidCallback onDone;
  const CubeRemoteRegistrationPage({super.key, required this.onDone});

  @override
  State<CubeRemoteRegistrationPage> createState() => _CubeRemoteRegistrationPageState();
}

class _CubeRemoteRegistrationPageState extends State<CubeRemoteRegistrationPage> {
  final _code     = TextEditingController();
  final _shopNm   = TextEditingController();
  final _deviceNm = TextEditingController();
  bool _loading = false;
  String? _error;
  // 다른 장비가 '기존 연결 끊고 교체' 로 이 매장에 등록해서 서버가 이 장비를 끊었다
  bool _revoked = false;

  @override
  void initState() {
    super.initState();
    _prefillCurrent();
  }

  /// 재등록이면 지금 값을 채워둔다 — 장비명만 바꾸려는 경우가 대부분이고,
  /// 매장명이 한 글자라도 다르면 서버가 새 매장을 만들어 버린다.
  Future<void> _prefillCurrent() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    _code.text     = prefs.getString(PREF_PARTNER_CODE) ?? '';
    _shopNm.text   = prefs.getString(PREF_SHOP_NM) ?? '';
    _deviceNm.text = prefs.getString(PREF_DEVICE_NM) ?? '';
    setState(() => _revoked = prefs.getBool(PREF_REVOKED) ?? false);
  }

  /// 첫 실행이면 RustDesk ID 가 아직 없을 수 있어 잠깐 기다린다. 끝내 없으면 빈 값으로 보낸다 —
  /// 첫 등록이면 이 장비는 어느 매장에도 없으니 서버 판단(재등록인지)에 지장이 없다.
  Future<String> _waitRustDeskId() async {
    for (var i = 0; i < 10; i++) {
      final id = await DeviceInfoHelper.getRustDeskId();
      if (id != null) return id;
      await Future.delayed(const Duration(milliseconds: 500));
    }
    return '';
  }

  /// 매장에 다른 장비가 있다 — 'replace' / 'add' / null(취소)
  Future<String?> _askShopInUse(Map<String, dynamic> info) {
    final shopNm    = info['shop_nm']?.toString() ?? '';
    final devices   = (info['devices'] as List? ?? const []).whereType<Map>().toList();
    final anyOnline = devices.any((d) => d['online'] == true);
    const btnPad = EdgeInsets.symmetric(vertical: 14);

    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (d) => AlertDialog(
        title: const Text('이미 사용 중인 매장입니다'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('「$shopNm」에 등록된 장비', style: const TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              for (final dev in devices)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Text('· ${dev['device_nm'] ?? ''}  (${_deviceStatus(dev)})'),
                ),
              const SizedBox(height: 12),
              Text(
                '교체하면 위 장비는 연결이 끊기고 대시보드에서 빠집니다. '
                '그 장비를 다시 쓰려면 그 장비에서 다시 등록해야 합니다.'
                '${anyOnline ? '\n지금 켜져 있는 장비도 끊깁니다.' : ''}',
                style: const TextStyle(fontSize: 13, color: Colors.black54),
              ),
              const SizedBox(height: 20),
              FilledButton(
                onPressed: () => Navigator.pop(d, 'replace'),
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFFDC2626), padding: btnPad),
                child: const Text('기존 연결 끊고 이 장비로 교체'),
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: () => Navigator.pop(d, 'add'),
                style: OutlinedButton.styleFrom(padding: btnPad),
                child: const Text('장비 추가 (같이 사용)'),
              ),
              const SizedBox(height: 4),
              TextButton(
                onPressed: () => Navigator.pop(d),
                style: TextButton.styleFrom(padding: btnPad),
                child: const Text('취소'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String _deviceStatus(Map dev) {
    if (dev['online'] == true) return '온라인';
    final seen = dev['last_seen']?.toString() ?? '';   // "2026-12-01 10:00:00"
    if (seen.isEmpty) return '오프라인';
    return '오프라인, 마지막 ${seen.length >= 16 ? seen.substring(0, 16) : seen}';
  }

  Future<void> _skip() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('cuberemote_skipped', true);
    widget.onDone();
  }

  Future<void> _register() async {
    final code     = _code.text.trim().toUpperCase();
    final shopNm   = _shopNm.text.trim();
    final deviceNm = _deviceNm.text.trim();

    if (code.isEmpty || shopNm.isEmpty || deviceNm.isEmpty) {
      setState(() => _error = '대리점 코드, 매장명, 장비 닉네임은 필수입니다.');
      return;
    }

    setState(() { _loading = true; _error = null; });
    try {
      final deviceId = await _waitRustDeskId();

      // 매장에 다른 장비가 있으면 서버가 shop_in_use 로 답한다 → 사용자에게 묻고 답을 붙여 다시 보낸다
      var mode = '';
      var result = <String, dynamic>{};
      while (true) {
        result = await ApiClient.registerDevice(
            partnerCode: code, shopNm: shopNm, deviceId: deviceId, mode: mode);
        if (result['result'] != 'shop_in_use' || mode.isNotEmpty) break;
        if (!mounted) return;
        final choice = await _askShopInUse(result);
        if (choice == null) return;   // 취소 — 서버에서 바뀐 것 없음
        mode = choice;
      }
      if (!mounted) return;
      if (result['valid'] != true) {
        setState(() => _error = result['error']?.toString() ?? '서버 검증 실패');
        return;
      }

      // shop_id 는 서버가 만든 값이다 (사용자는 매장명만 입력)
      final shopId = result['shop_id']?.toString() ?? '';
      final hId    = result['h_id']?.toString() ?? '';

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(PREF_SHOP_ID, shopId);
      await prefs.setString(PREF_P_ID,   result['p_id']?.toString() ?? '');
      await prefs.setString(PREF_H_ID,   hId);
      await prefs.setString(PREF_SHOP_NM, result['shop_nm']?.toString() ?? shopNm);
      await prefs.setString(PREF_DEVICE_NM, deviceNm);
      await prefs.setString(PREF_PARTNER_CODE, code);
      await prefs.setBool('cuberemote_skipped', false);
      await prefs.remove(PREF_REVOKED);

      // v1.0.30: Rust service heartbeat 가 즉시 사용할 수 있게 ProgramData 에 mirror.
      //   AgentService._sendOnce 도 mirror 하지만 RustDesk ID 발급 전엔 skip 되어
      //   첫 heartbeat 가 늦어짐 → 등록 직후 보장 위해 여기서 한 번 기록.
      //
      // v1.0.32 fix: 재등록 시 기존 비번 보존. 이전엔 빈값으로 mirror 해서 다음
      //   60초 동안 Rust service heartbeat 가 빈 password 를 송신 → DB password
      //   덮어쓰기 → 원격 접속 실패 race window 발생했음. 이제 PREF_RD_PASSWORD 가
      //   있으면 그대로 mirror, 첫 등록이면 빈값 (정상 — _initOnce 가 곧 채움).
      if (Platform.isWindows) {
        final existingPassword = prefs.getString(PREF_RD_PASSWORD) ?? '';
        await _writeAgentJson(
          shopId: shopId,
          pId: result['p_id']?.toString() ?? '',
          hId: hId,
          shopNm: result['shop_nm']?.toString() ?? shopNm,
          deviceNm: deviceNm,
          rustdeskPassword: existingPassword,
        );
      }

      await AgentService.start();
      widget.onDone();
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  InputDecoration _dec(String label, String hint) => InputDecoration(
    labelText: label, hintText: hint,
    border: const OutlineInputBorder(),
    filled: true, fillColor: const Color(0xFFF8FAFC),
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('CubeRemote 장비 등록')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 8),
            const Text(
              '이 기기를 POS 에이전트로 등록하시겠습니까?',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 4),
            Text(
              // Android 는 등록 전에도 원격지원 대기 화면으로 원격을 받는다 (support_wait_card.dart)
              Platform.isAndroid
                  ? '등록하면 60초마다 서버로 상태를 보고하고,\n대시보드에서 언제든 바로 접속할 수 있습니다.'
                  : '등록하면 60초마다 서버로 상태를 보고합니다.\n관리자용으로만 쓰려면 건너뛰세요.',
              style: const TextStyle(fontSize: 13, color: Colors.black54),
            ),
            if (_revoked) ...[
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFFBEB),
                  border: Border.all(color: const Color(0xFFF59E0B)),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Text(
                  '같은 매장에 다른 장비가 교체로 등록되어 이 장비의 연결이 끊겼습니다.\n'
                  '이 장비를 계속 쓰려면 다시 등록해 주세요.',
                  style: TextStyle(color: Color(0xFF92400E)),
                ),
              ),
            ],
            const SizedBox(height: 20),
            TextField(
              controller: _code,
              textCapitalization: TextCapitalization.characters,
              decoration: _dec('대리점 코드 *', '대리점에서 받은 코드 (없으면 대리점 ID)'),
            ),
            const SizedBox(height: 12),
            TextField(controller: _shopNm,   decoration: _dec('매장명 *',    '예: 강남점')),
            const SizedBox(height: 12),
            TextField(controller: _deviceNm, decoration: _dec('장비 닉네임 *', '예: 카운터1')),
            const SizedBox(height: 6),
            const Text(
              '같은 매장명이 없으면 새 매장으로 등록됩니다.\n'
              '이미 장비가 있는 매장이면 교체할지 추가할지 묻습니다.',
              style: TextStyle(fontSize: 12, color: Colors.black54),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFFEF2F2),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(_error!, style: const TextStyle(color: Color(0xFFDC2626))),
              ),
            ],
            const SizedBox(height: 20),
            FilledButton(
              onPressed: _loading ? null : _register,
              style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
              child: _loading
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                  : const Text('에이전트로 등록', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: _loading ? null : _skip,
              child: Text(Platform.isAndroid ? '나중에' : '건너뛰기 (뷰어 모드로만 사용)'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _code.dispose(); _shopNm.dispose(); _deviceNm.dispose();
    super.dispose();
  }

  /// 등록/재등록 직후 ProgramData/CubeRemote/agent.json 에 즉시 mirror.
  /// rustdesk_password: 첫 등록이면 빈값 (_initOnce 가 곧 채움), 재등록이면 기존 비번 보존.
  Future<void> _writeAgentJson({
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
      final file = File('${dir.path}\\agent.json');
      final json = jsonEncode({
        'shop_id': shopId,
        'p_id': pId,
        'h_id': hId,
        'shop_nm': shopNm,
        'device_nm': deviceNm,
        'rustdesk_password': rustdeskPassword,
        'agent_version': AGENT_VERSION,
      });
      await file.writeAsString(json);
    } catch (_) {
      // 실패해도 Flutter heartbeat 는 정상 진행 — service heartbeat 만 1회 늦어짐
    }
  }
}
