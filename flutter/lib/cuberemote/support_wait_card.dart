// Android agent 홈 화면(ServerPage) 맨 위 — 등록 전 "원격지원 대기" 카드
//
// 왜: 아무것도 없는 태블릿에 고객이 직접 agent 를 깔고, 등록 폼(대리점 코드·매장명)과
// 권한 설정(화면 캡처·접근성)까지 혼자 하는 것이 너무 어려웠다. 상담원은 전화로
// 안내하면서 고객 화면을 볼 수 없었다.
//
// 그래서 고객이 할 일을 "상담원이 화면을 볼 수 있게 되는 데까지"로 줄인다:
//   1. [원격지원 시작] → 화면 공유 허용 (시스템 확인창 1번)
//   2. 화면에 나온 ID + 임시 비밀번호를 상담원에게 불러준다
// 상담원이 뷰어로 접속하면 화면이 보인다 (접근성 없이도 보기는 된다). 원격 조작 허용
// (접근성, Android 13+ 는 '제한된 설정' 해제까지)은 상담원이 보면서 말로 안내하고,
// 조작이 되면 매장 등록은 상담원이 직접 한다.
//
// 등록 전에는 이 카드가 RustDesk 기본 카드(서비스 시작 / ID·비밀번호 / 권한)를 대신한다
// (server_page.dart 의 CubeRemote 분기). 등록되면 사라지고 화면은 예전과 같다.
//
// 기본 [서비스 시작] 과 다른 점: 사기 경고 창, '서비스를 시작합니다' 경고 창,
// '모든 파일 액세스' 권한 요청을 건너뛴다. 셋 다 고객이 전화로 안내받으며 넘기기 어려운
// 단계이고, 원격지원에 필요하지 않다 (파일 전송은 안 쓴다).
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/server_model.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'agent_service.dart';
import 'config.dart';
import 'registration_page.dart';

class SupportWaitCard extends StatefulWidget {
  const SupportWaitCard({super.key});

  /// ServerPage 가 기본 카드 대신 이 카드를 보일지
  static bool get active => isAgentFlavor && !AgentService.registered.value;

  @override
  State<SupportWaitCard> createState() => _SupportWaitCardState();
}

class _SupportWaitCardState extends State<SupportWaitCard> {
  static const _accent = Color(0xFFE53935);
  static const _muted = Color(0xFF64748B);

  bool _starting = false;
  // 같은 매장에 다른 장비가 교체로 등록되어 이 장비가 끊겼다 (heartbeat 410)
  bool _revoked = false;

  @override
  void initState() {
    super.initState();
    AgentService.applyWaitingOptions();
    SharedPreferences.getInstance().then((prefs) {
      if (mounted) setState(() => _revoked = prefs.getBool(PREF_REVOKED) ?? false);
    });
  }

  Future<void> _start(ServerModel model) async {
    if (_starting) return;
    setState(() => _starting = true);
    try {
      // Android 13+: 서비스 알림을 띄우려면 알림 권한이 있어야 한다 (기본 흐름과 같음)
      await model.checkRequestNotificationPermission();
      // → 시스템 '화면 공유' 확인창. 취소하면 server_page 의 on_media_projection_canceled 가
      //   서비스를 다시 멈추고 이 카드는 1단계로 돌아온다
      await model.startService();
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  void _openRegistration() {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (ctx) => CubeRemoteRegistrationPage(
        onDone: () => Navigator.of(ctx).pop(),
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final model = Provider.of<ServerModel>(context);
    return SizedBox(
      width: double.maxFinite,
      child: Card(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
        margin: const EdgeInsets.fromLTRB(12, 10, 12, 0),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                '원격지원',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
              ),
              if (_revoked) ...[
                const SizedBox(height: 12),
                _notice(
                  '같은 매장에 다른 장비가 교체로 등록되어 이 장비의 연결이 끊겼습니다. '
                  '계속 쓰려면 상담원에게 다시 등록을 요청하세요.',
                ),
              ],
              const SizedBox(height: 14),
              if (!model.isStart) ..._startStep(model) else ..._runningSteps(model),
            ],
          ),
        ),
      ),
    );
  }

  // ── 1단계: 서비스가 꺼져 있다 ─────────────────────────────
  List<Widget> _startStep(ServerModel model) => [
        const Text(
          '상담원 안내에 따라 아래 버튼을 눌러 주세요.',
          style: TextStyle(fontSize: 16),
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: _starting ? null : () => _start(model),
          style: FilledButton.styleFrom(
            backgroundColor: _accent,
            minimumSize: const Size.fromHeight(56),
          ),
          icon: _starting
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
              : const Icon(Icons.play_arrow),
          label: const Text(
            '원격지원 시작',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
        ),
        const SizedBox(height: 10),
        // 버튼 이름은 2026-12-15 실기(Android 13) 화면 그대로. 기기·버전마다 달라 다른 이름은 괄호로
        const Text(
          '알림을 물으면 [허용], 화면 녹화·전송을 물으면 [시작하기] 를 누르세요 (기기에 따라 [지금 시작]).\n'
          '"앱 하나 / 전체 화면" 을 고르라고 하면 [전체 화면] 을 고르세요.',
          style: TextStyle(fontSize: 14, color: _muted, height: 1.5),
        ),
      ];

  // ── 2단계 이후: 서비스가 켜졌다 ───────────────────────────
  List<Widget> _runningSteps(ServerModel model) => [
        const Text(
          '아래 번호를 상담원에게 불러주세요.',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 12),
        _numberRow('ID', model.serverId.text),
        const SizedBox(height: 10),
        _numberRow('비밀번호', model.serverPasswd.text),
        const SizedBox(height: 12),
        _status(model),
        const Divider(height: 32),
        _inputStep(model),
        const Divider(height: 32),
        const Text(
          '매장 등록',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 4),
        const Text(
          '이 기기를 계속 관리하려면 등록합니다. 보통 상담원이 접속해서 진행합니다.',
          style: TextStyle(fontSize: 14, color: _muted, height: 1.5),
        ),
        const SizedBox(height: 10),
        OutlinedButton(
          onPressed: _openRegistration,
          style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
          child: const Text('매장 등록', style: TextStyle(fontSize: 15)),
        ),
        const SizedBox(height: 16),
        // 등록 전에는 기본 권한 카드(서비스 중지 버튼 포함)를 숨기므로 여기서 끈다.
        // 등록하지 않고 1회만 지원받은 기기(고객 개인 태블릿 등)가 쓴다. 확인 창은 기본 흐름 그대로.
        TextButton(
          onPressed: model.toggleService,
          style: TextButton.styleFrom(minimumSize: const Size.fromHeight(44)),
          child: const Text('원격지원 끝내기',
              style: TextStyle(fontSize: 15, color: _muted)),
        ),
      ];

  Widget _numberRow(String label, String value) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: const Color(0x0F64748B),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 72,
              child: Text(label, style: const TextStyle(fontSize: 15, color: _muted)),
            ),
            Expanded(
              child: SelectableText(
                value.trim().isEmpty ? '-' : value,
                style: const TextStyle(
                  fontSize: 30,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1.5,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
      );

  Widget _status(ServerModel model) {
    final Widget icon;
    final String text;
    if (model.clients.isNotEmpty) {
      icon = const Icon(Icons.check_circle, color: Colors.green);
      text = '상담원이 접속했습니다';
    } else if (model.connectStatus > 0) {
      icon = const Icon(Icons.check, color: Colors.green);
      text = '접속 대기 중';
    } else if (model.connectStatus == 0) {
      icon = const SizedBox(
          width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2));
      text = '서버에 연결하는 중…';
    } else {
      icon = const Icon(Icons.warning_amber_rounded, color: Colors.orange);
      text = '인터넷 연결을 확인해 주세요';
    }
    return Row(children: [
      icon,
      const SizedBox(width: 10),
      Expanded(child: Text(text, style: const TextStyle(fontSize: 15))),
    ]);
  }

  /// 원격 조작(접근성). 없어도 상담원이 화면은 본다 — 이 단계는 상담원이 보면서 안내한다.
  ///
  /// 앱이 접근성을 대신 켤 수는 없다 (Android 보안 정책). 줄일 수 있는 건 거기까지 가는 길이다:
  /// RustDesk 기본 [입력 제어](model.toggleInput)는 안내 창 두 개 — "권한은 다시 연결할 때까지
  /// 바뀌지 않을 수 있습니다" + "Android 입력 권한을 얻는 방법은?" — 를 거쳐서야 접근성 설정을 연다.
  /// 둘 다 정보 창이라 건너뛰고 곧장 연다 (탭 7번 → 4번).
  /// - 첫 창의 경고는 실기에서 해당 없었다: 상담원 접속 중에 켜도 재접속 없이 바로 조작됐다 (2026-12-15)
  /// - CubeRemote Input 항목으로 바로 가는 intent(ACCESSIBILITY_DETAILS_SETTINGS)는
  ///   OPEN_ACCESSIBILITY_DETAILS_SETTINGS(시스템 권한)가 필요해 못 쓴다 — 접근성 첫 화면까지가 한계
  /// 돌아오면 MainActivity.onResume 이 input 상태를 다시 보내 '허용됨' 으로 바뀐다.
  static void _openAccessibilitySettings() {
    AndroidPermissionManager.startAction(kActionAccessibilitySettings);
  }

  Widget _inputStep(ServerModel model) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: [
          const Expanded(
            child: Text(
              '원격 조작 허용',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
          ),
          if (model.inputOk)
            const Row(children: [
              Icon(Icons.check_circle, color: Colors.green, size: 20),
              SizedBox(width: 4),
              Text('허용됨', style: TextStyle(fontSize: 15, color: Colors.green)),
            ]),
        ]),
        if (!model.inputOk) ...[
          const SizedBox(height: 4),
          const Text(
            '상담원이 화면을 보면서 안내해 드립니다.\n'
            '[허용하기] → 목록에서 [CubeRemote Input] → 스위치 켜기 → [허용]\n'
            '([제거] 는 앱을 지우니 누르지 마세요)',
            style: TextStyle(fontSize: 14, color: _muted, height: 1.5),
          ),
          const SizedBox(height: 10),
          OutlinedButton(
            onPressed: _openAccessibilitySettings,
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
            child: const Text('허용하기', style: TextStyle(fontSize: 15)),
          ),
          // Android 13+: 브라우저로 받은 APK 는 접근성 목록에서 회색으로 막혀 있다
          if (androidVersion >= 33) ...[
            const SizedBox(height: 10),
            const Text(
              '목록에서 CubeRemote 가 회색으로 눌리지 않으면:\n'
              '[앱 정보 열기] → 오른쪽 위 ⋮ → [제한된 설정 허용] 후 다시 [허용하기]',
              style: TextStyle(fontSize: 14, color: _muted, height: 1.5),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => AndroidPermissionManager.startAction(
                    kActionApplicationDetailsSettings),
                style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
                child: const Text('앱 정보 열기', style: TextStyle(fontSize: 15)),
              ),
            ),
          ],
        ],
      ],
    );
  }

  Widget _notice(String text) => Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xFFFFFBEB),
          border: Border.all(color: const Color(0xFFF59E0B)),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(text, style: const TextStyle(color: Color(0xFF92400E), fontSize: 14)),
      );
}
