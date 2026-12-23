import 'package:flutter/material.dart';

import '../../../shared/widgets/simple_input_dialog.dart';
import '../models/filter_models.dart';

class FilterCreateWizardPage extends StatefulWidget {
  const FilterCreateWizardPage({
    super.key,
    required this.nextIndex,
    this.initialDraft,
  });

  final int nextIndex;
  final FilterDraft? initialDraft;

  @override
  State<FilterCreateWizardPage> createState() => _FilterCreateWizardPageState();
}

class _FilterCreateWizardPageState extends State<FilterCreateWizardPage> {
  static const List<String> _stepLabels = ['조건', '대상', '설정', '요약'];

  late final TextEditingController _nameController;

  int _step = 0;
  bool _allowSms = true;
  bool _allowMms = true;
  bool _forwardAll = true;
  bool _ignoreCase = true;
  bool _useWildcard = false;
  bool _enabled = true;
  bool _keepHistory = true;
  bool _notifyResult = true;
  final List<String> _senderConditions = [];
  final List<String> _messageConditions = [];
  final List<String> _destinations = [];

  bool get _isEditMode => widget.initialDraft != null;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialDraft;
    _nameController = TextEditingController(
      text: initial?.title ?? '필터 ${widget.nextIndex}',
    );

    if (initial != null) {
      _allowSms = initial.allowSms;
      _allowMms = initial.allowMms;
      _forwardAll = initial.forwardAll;
      _ignoreCase = initial.ignoreCase;
      _useWildcard = initial.useWildcard;
      _enabled = initial.enabled;
      _keepHistory = initial.keepHistory;
      _notifyResult = initial.notifyResult;
      _senderConditions.addAll(initial.senderConditions);
      _messageConditions.addAll(initial.messageConditions);
      _destinations.addAll(initial.destinations);
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  String _stepTitle() {
    final prefix = _isEditMode ? '필터 수정' : '새 필터 만들기';
    return '$prefix · ${_step + 1}/4';
  }

  String _messageTypeLabel() {
    if (_allowSms && _allowMms) {
      return 'SMS/MMS';
    }
    if (_allowSms) {
      return 'SMS';
    }
    return 'MMS';
  }

  Future<void> _addItemTo(
    List<String> target, {
    required String title,
    required String hint,
    String? helperText,
    List<({String label, String value})> quickTemplates = const [],
  }) async {
    final value = await showDialog<String>(
      context: context,
      builder: (_) => SimpleInputDialog(
        title: title,
        hint: hint,
        helperText: helperText,
        quickTemplates: quickTemplates,
      ),
    );
    if (value == null || value.trim().isEmpty || !mounted) {
      return;
    }
    setState(() {
      target.add(value.trim());
    });
  }

  void _showValidation(String message) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  bool _validateStep() {
    if (_step == 0) {
      if (!_allowSms && !_allowMms) {
        _showValidation('SMS 또는 MMS 중 하나 이상 선택해 주세요.');
        return false;
      }
      if (!_forwardAll &&
          _senderConditions.isEmpty &&
          _messageConditions.isEmpty) {
        _showValidation('조건 확인 모드에서는 최소 1개 조건이 필요합니다.');
        return false;
      }
    }
    if (_step == 1 && _destinations.isEmpty) {
      _showValidation('포워딩 대상을 1개 이상 추가해 주세요.');
      return false;
    }
    if (_step == 2 && _nameController.text.trim().isEmpty) {
      _showValidation('필터 이름을 입력해 주세요.');
      return false;
    }
    return true;
  }

  void _nextOrSubmit() {
    if (!_validateStep()) {
      return;
    }
    if (_step < 3) {
      setState(() {
        _step += 1;
      });
      return;
    }

    Navigator.of(context).pop(
      FilterWizardResult.saved(
        FilterDraft(
          title: _nameController.text.trim(),
          enabled: _enabled,
          allowSms: _allowSms,
          allowMms: _allowMms,
          forwardAll: _forwardAll,
          ignoreCase: _ignoreCase,
          useWildcard: _useWildcard,
          senderConditions: List<String>.from(_senderConditions),
          messageConditions: List<String>.from(_messageConditions),
          destinations: List<String>.from(_destinations),
          keepHistory: _keepHistory,
          notifyResult: _notifyResult,
        ),
      ),
    );
  }

  Future<void> _deleteCurrentFilter() async {
    final shouldDelete = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('필터 삭제'),
        content: const Text('현재 필터를 삭제할까요?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('취소'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('삭제'),
          ),
        ],
      ),
    );

    if (shouldDelete == true && mounted) {
      Navigator.of(context).pop(const FilterWizardResult.deleted());
    }
  }

  Widget _buildStepIndicator(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final progress = (_step + 1) / _stepLabels.length;

    return Column(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(begin: 0, end: progress),
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeOutCubic,
            builder: (context, value, _) {
              return LinearProgressIndicator(
                value: value,
                minHeight: 6,
                backgroundColor: scheme.surfaceContainerHighest,
                color: scheme.primary,
              );
            },
          ),
        ),
        const SizedBox(height: 8),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: List.generate(_stepLabels.length, (i) {
            final isCurrent = i == _step;
            final isPassed = i < _step;
            return Text(
              '${i + 1}. ${_stepLabels[i]}',
              style: theme.textTheme.labelSmall?.copyWith(
                fontWeight: isCurrent ? FontWeight.w800 : FontWeight.w600,
                color: isCurrent
                    ? scheme.primary
                    : isPassed
                        ? scheme.onSurface
                        : scheme.onSurfaceVariant,
              ),
            );
          }),
        ),
      ],
    );
  }

  Widget _buildSectionCard(
    BuildContext context, {
    required String title,
    String? subtitle,
    required Widget child,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w800,
            ),
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 4),
            Text(
              subtitle,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }

  Widget _buildConditionStep(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildSectionCard(
          context,
          title: '수신 메시지 유형',
          subtitle: '어떤 종류의 수신 문자를 감지할지 선택하세요.',
          child: Row(
            children: [
              Expanded(
                child: FilterChip(
                  selected: _allowSms,
                  onSelected: (v) => setState(() => _allowSms = v),
                  label: const Center(child: Text('SMS')),
                  showCheckmark: true,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilterChip(
                  selected: _allowMms,
                  onSelected: (v) => setState(() => _allowMms = v),
                  label: const Center(child: Text('MMS / LMS')),
                  showCheckmark: true,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _buildSectionCard(
          context,
          title: '전달 방식',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: double.infinity,
                child: SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment<bool>(value: true, label: Text('모두 전달')),
                    ButtonSegment<bool>(value: false, label: Text('조건 일치 시')),
                  ],
                  selected: {_forwardAll},
                  onSelectionChanged: (selected) {
                    setState(() {
                      _forwardAll = selected.first;
                    });
                  },
                ),
              ),
              if (!_forwardAll) ...[
                const SizedBox(height: 8),
                SwitchListTile(
                  value: _ignoreCase,
                  onChanged: (value) => setState(() => _ignoreCase = value),
                  title: const Text('영어 대소문자 무시'),
                  contentPadding: EdgeInsets.zero,
                ),
                SwitchListTile(
                  value: _useWildcard,
                  onChanged: (value) => setState(() => _useWildcard = value),
                  title: const Text('와일드카드(*) 사용'),
                  contentPadding: EdgeInsets.zero,
                ),
              ],
            ],
          ),
        ),
        if (!_forwardAll) ...[
          const SizedBox(height: 12),
          _buildSectionCard(
            context,
            title: '전화번호 조건',
            subtitle: '발신번호에 포함된 숫자 또는 패턴을 추가하세요.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_senderConditions.isNotEmpty) ...[
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: _senderConditions
                        .map(
                          (item) => InputChip(
                            avatar: const Icon(Icons.phone_outlined, size: 16),
                            label: Text(item),
                            onDeleted: () =>
                                setState(() => _senderConditions.remove(item)),
                          ),
                        )
                        .toList(),
                  ),
                  const SizedBox(height: 10),
                ],
                OutlinedButton.icon(
                  onPressed: () => _addItemTo(
                    _senderConditions,
                    title: '전화번호 조건 추가',
                    hint: '예: 1588* 또는 01012345678',
                  ),
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('발신번호 추가'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          _buildSectionCard(
            context,
            title: '메시지 내용 조건',
            subtitle: '본문에 포함될 키워드를 추가하세요.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_messageConditions.isNotEmpty) ...[
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: _messageConditions
                        .map(
                          (item) => InputChip(
                            avatar: const Icon(Icons.text_fields_rounded, size: 16),
                            label: Text(item),
                            onDeleted: () =>
                                setState(() => _messageConditions.remove(item)),
                          ),
                        )
                        .toList(),
                  ),
                  const SizedBox(height: 10),
                ],
                OutlinedButton.icon(
                  onPressed: () => _addItemTo(
                    _messageConditions,
                    title: '메시지 조건 추가',
                    hint: '예: 승인, 인증번호, 입금',
                  ),
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('키워드 추가'),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  IconData _destinationIcon(String raw) {
    final lower = raw.trim().toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      if (lower.contains('api.telegram.org')) {
        return Icons.send_rounded;
      }
      return Icons.link_rounded;
    }
    return Icons.phone_outlined;
  }

  Widget _buildDestinationStep(BuildContext context) {
    return _buildSectionCard(
      context,
      title: '어디로 전달할까요?',
      subtitle:
          '전화번호, 텔레그램 Bot API URL, Slack/Discord/일반 Webhook URL을 입력할 수 있습니다.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_destinations.isNotEmpty) ...[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _destinations
                  .map(
                    (item) => InputChip(
                      avatar: Icon(_destinationIcon(item), size: 16),
                      label: Text(
                        item,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onDeleted: () =>
                          setState(() => _destinations.remove(item)),
                    ),
                  )
                  .toList(),
            ),
            const SizedBox(height: 12),
          ],
          OutlinedButton.icon(
            onPressed: () => _addItemTo(
              _destinations,
              title: '포워딩 대상 추가',
              hint: '01012345678 또는 https://...',
              helperText:
                  '텔레그램: https://api.telegram.org/bot<토큰>/sendMessage?chat_id=<ID>',
              quickTemplates: const [
                (
                  label: '텔레그램 URL 템플릿',
                  value: 'https://api.telegram.org/bot<TOKEN>/sendMessage?chat_id=<CHAT_ID>',
                ),
              ],
            ),
            icon: const Icon(Icons.add_rounded),
            label: const Text('전달 대상 추가'),
          ),
        ],
      ),
    );
  }

  Widget _buildNameAndOptionStep(BuildContext context) {
    return Column(
      children: [
        _buildSectionCard(
          context,
          title: '필터 이름',
          subtitle: '목록과 알림에서 구분하기 쉬운 이름을 입력하세요.',
          child: TextField(
            controller: _nameController,
            decoration: const InputDecoration(
              hintText: '예: 우리카드 승인 알림',
            ),
          ),
        ),
        const SizedBox(height: 12),
        _buildSectionCard(
          context,
          title: '동작 옵션',
          child: Column(
            children: [
              SwitchListTile(
                value: _keepHistory,
                onChanged: (value) => setState(() => _keepHistory = value),
                title: const Text('전송 기록 남기기'),
                subtitle: const Text('전달 성공 및 실패 사유를 기록합니다.'),
                contentPadding: EdgeInsets.zero,
              ),
              const Divider(height: 8),
              SwitchListTile(
                value: _notifyResult,
                onChanged: (value) => setState(() => _notifyResult = value),
                title: const Text('전송 결과 알림'),
                subtitle: const Text('전달 완료 또는 실패 시 알림을 띄웁니다.'),
                contentPadding: EdgeInsets.zero,
              ),
              const Divider(height: 8),
              SwitchListTile(
                value: _enabled,
                onChanged: (value) => setState(() => _enabled = value),
                title: const Text('생성 후 바로 활성화'),
                contentPadding: EdgeInsets.zero,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildSummaryRow(BuildContext context, String label, String value) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 96,
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSummaryStep(BuildContext context) {
    final conditionText = _forwardAll
        ? '모두 전달하기'
        : '전화번호 ${_senderConditions.length}개 / 메시지 ${_messageConditions.length}개';

    return Column(
      children: [
        _buildSectionCard(
          context,
          title: '필터 요약',
          child: Column(
            children: [
              _buildSummaryRow(
                context,
                '필터 이름',
                _nameController.text.trim().isEmpty
                    ? '(미입력)'
                    : _nameController.text.trim(),
              ),
              const Divider(height: 12),
              _buildSummaryRow(context, '수신 유형', _messageTypeLabel()),
              _buildSummaryRow(context, '전달 조건', conditionText),
              _buildSummaryRow(
                context,
                '포워딩 대상',
                '${_destinations.length}개',
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _buildSectionCard(
          context,
          title: '옵션',
          child: Column(
            children: [
              _buildSummaryRow(
                context,
                '전송 기록',
                _keepHistory ? '켜짐' : '꺼짐',
              ),
              _buildSummaryRow(
                context,
                '결과 알림',
                _notifyResult ? '켜짐' : '꺼짐',
              ),
              _buildSummaryRow(
                context,
                '활성 상태',
                _enabled ? '켜짐' : '꺼짐',
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _currentStepView(BuildContext context) {
    return switch (_step) {
      0 => _buildConditionStep(context),
      1 => _buildDestinationStep(context),
      2 => _buildNameAndOptionStep(context),
      _ => _buildSummaryStep(context),
    };
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_stepTitle()),
        actions: [
          if (_isEditMode)
            IconButton(
              tooltip: '필터 삭제',
              onPressed: _deleteCurrentFilter,
              icon: Icon(
                Icons.delete_outline_rounded,
                color: Theme.of(context).colorScheme.error,
              ),
            ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Column(
            children: [
              _buildStepIndicator(context),
              const SizedBox(height: 14),
              Expanded(
                child: SingleChildScrollView(
                  child: _currentStepView(context),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () {
                        if (_step == 0) {
                          Navigator.of(context).pop();
                        } else {
                          setState(() {
                            _step -= 1;
                          });
                        }
                      },
                      child: Text(_step == 0 ? '닫기' : '이전'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: FilledButton(
                      onPressed: _nextOrSubmit,
                      child: Text(_step == 3 ? '저장 완료' : '다음'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
