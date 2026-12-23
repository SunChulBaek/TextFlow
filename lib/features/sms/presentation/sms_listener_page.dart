import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../filters/models/filter_models.dart';
import '../../filters/presentation/filter_create_wizard_page.dart';
import '../../history/presentation/forwarding_history_page.dart';
import '../models/sms_event.dart';

class SmsListenerPage extends StatefulWidget {
  const SmsListenerPage({super.key});

  @override
  State<SmsListenerPage> createState() => _SmsListenerPageState();
}

class _SmsListenerPageState extends State<SmsListenerPage>
    with WidgetsBindingObserver {
  static const EventChannel _smsEvents = EventChannel('textflow/sms_events');
  static const MethodChannel _smsStore = MethodChannel('textflow/sms_store');
  static const MethodChannel _filterConfig = MethodChannel('textflow/filter_config');
  static const MethodChannel _systemControl = MethodChannel('textflow/system_control');

  StreamSubscription<dynamic>? _smsSubscription;
  PermissionStatus? _permissionStatus;
  String _statusMessage = '초기화 중...';
  String? _errorMessage;
  bool _isListening = false;
  bool _reliabilityLoaded = false;
  bool _isBatteryOptimizationIgnored = true;
  bool _isMonitorServiceEnabled = false;
  bool _isMonitorServiceRunning = false;
  bool _isUpdatingService = false;
  int _nextFilterId = 1;
  final List<ForwardingFilter> _filters = [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadFiltersFromNative());
    unawaited(_initializeSmsHandling());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _smsSubscription?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_refreshLatestSmsFromStore());
      unawaited(_refreshReliabilityStatus());
    }
  }

  Future<void> _initializeSmsHandling() async {
    if (!Platform.isAndroid) {
      if (!mounted) {
        return;
      }

      setState(() {
        _statusMessage = 'SMS/MMS 수신 이벤트는 Android에서만 지원됩니다.';
        _isListening = false;
      });
      return;
    }

    await _refreshLatestSmsFromStore();
    await _requestPermissionAndStartListening();
    await _refreshReliabilityStatus();
  }

  Future<void> _requestPermissionAndStartListening() async {
    setState(() {
      _statusMessage = '메시지 권한을 확인하는 중입니다...';
      _errorMessage = null;
    });

    try {
      final currentStatus = await Permission.sms.status;
      final resolvedStatus = currentStatus.isGranted
          ? currentStatus
          : await Permission.sms.request();

      if (!mounted) {
        return;
      }

      setState(() {
        _permissionStatus = resolvedStatus;
      });

      if (!resolvedStatus.isGranted) {
        setState(() {
          _statusMessage = '메시지 수신 권한이 필요합니다.';
          _isListening = false;
        });
        return;
      }

      await _seedMmsWatermark();
      await _startListening();
      await _ensureMonitorServiceIfEnabled();
    } on MissingPluginException catch (error) {
      if (!mounted) {
        return;
      }

      setState(() {
        _statusMessage = '플랫폼 채널을 사용할 수 없습니다.';
        _errorMessage = error.message;
        _isListening = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }

      setState(() {
        _statusMessage = '메시지 권한 확인에 실패했습니다.';
        _errorMessage = error.toString();
        _isListening = false;
      });
    }
  }

  Future<void> _startListening() async {
    await _smsSubscription?.cancel();

    if (!mounted) {
      return;
    }

    setState(() {
      _statusMessage = '메시지 수신 대기 중';
      _errorMessage = null;
      _isListening = true;
    });

    _smsSubscription = _smsEvents.receiveBroadcastStream().listen(
      (dynamic event) {
        if (event is! Map<Object?, Object?>) {
          if (!mounted) {
            return;
          }

          setState(() {
            _statusMessage = '알 수 없는 메시지 이벤트 형식입니다.';
            _isListening = false;
          });
          return;
        }

        SmsEvent.fromMap(event);
        if (!mounted) {
          return;
        }

        setState(() {
          _statusMessage = '새 메시지를 수신했습니다.';
          _errorMessage = null;
          _isListening = true;
        });
      },
      onError: (Object error) {
        if (!mounted) {
          return;
        }

        setState(() {
          _statusMessage = '메시지 수신 대기 중 오류가 발생했습니다.';
          _errorMessage = error.toString();
          _isListening = false;
        });
      },
      cancelOnError: false,
    );
  }

  Future<void> _refreshLatestSmsFromStore() async {
    if (!Platform.isAndroid) {
      return;
    }

    try {
      final event = await _smsStore.invokeMapMethod<Object?, Object?>('getLatestMessage');
      if (event == null || !mounted) {
        return;
      }

      SmsEvent.fromMap(event);
      setState(() {
        _statusMessage = _isListening ? '메시지 수신 대기 중' : '최근 수신 메시지를 불러왔습니다.';
        _errorMessage = null;
      });
    } on MissingPluginException {
      // Android 네이티브 구현이 없는 플랫폼/테스트에서는 무시합니다.
    } catch (error) {
      if (!mounted) {
        return;
      }

      setState(() {
        _errorMessage = '최근 메시지 복원 실패: $error';
      });
    }
  }

  Future<void> _seedMmsWatermark() async {
    if (!Platform.isAndroid) {
      return;
    }
    try {
      await _systemControl.invokeMethod('seedMmsWatermark');
    } on MissingPluginException {
      // Android 네이티브 구현이 없는 테스트/플랫폼에서는 무시합니다.
    } catch (_) {
      // 워터마크 초기화 실패는 치명적이지 않으므로 수신 시 재시도합니다.
    }
  }

  Future<void> _refreshReliabilityStatus() async {
    if (!Platform.isAndroid) {
      return;
    }
    try {
      final status = await _systemControl.invokeMapMethod<Object?, Object?>(
        'getReliabilityStatus',
      );
      if (status == null || !mounted) {
        return;
      }
      setState(() {
        _reliabilityLoaded = true;
        _isBatteryOptimizationIgnored = _asBool(
          status['isBatteryOptimizationIgnored'],
          fallback: true,
        );
        _isMonitorServiceEnabled = _asBool(
          status['isMonitorServiceEnabled'],
          fallback: false,
        );
        _isMonitorServiceRunning = _asBool(
          status['isMonitorServiceRunning'],
          fallback: false,
        );
      });
    } on MissingPluginException {
      // 테스트/비안드로이드 환경 무시
    } catch (_) {
      // 상태 조회 실패는 UI에 치명적이지 않음
    }
  }

  Future<void> _ensureMonitorServiceIfEnabled() async {
    await _refreshReliabilityStatus();
    if (_isMonitorServiceEnabled && !_isMonitorServiceRunning) {
      await _setMonitorServiceEnabled(true, requestNotificationPermission: false);
    }
  }

  Future<void> _setMonitorServiceEnabled(
    bool enabled, {
    bool requestNotificationPermission = true,
  }) async {
    if (!Platform.isAndroid || _isUpdatingService) {
      return;
    }

    if (enabled && _permissionStatus?.isGranted != true) {
      await _requestPermissionAndStartListening();
      if (_permissionStatus?.isGranted != true || !mounted) {
        return;
      }
    }

    if (enabled && requestNotificationPermission) {
      try {
        final notifStatus = await Permission.notification.status;
        if (!notifStatus.isGranted) {
          await Permission.notification.request();
        }
      } catch (_) {
        // Android 12 이하 등에서는 무시
      }
    }

    if (!mounted) {
      return;
    }

    setState(() {
      _isUpdatingService = true;
      _errorMessage = null;
    });

    try {
      final status = await _systemControl.invokeMapMethod<Object?, Object?>(
        'setMonitorServiceEnabled',
        enabled,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _reliabilityLoaded = true;
        if (status != null) {
          _isBatteryOptimizationIgnored = _asBool(
            status['isBatteryOptimizationIgnored'],
            fallback: _isBatteryOptimizationIgnored,
          );
          _isMonitorServiceEnabled = _asBool(
            status['isMonitorServiceEnabled'],
            fallback: enabled,
          );
          _isMonitorServiceRunning = _asBool(
            status['isMonitorServiceRunning'],
            fallback: enabled,
          );
        } else {
          _isMonitorServiceEnabled = enabled;
          _isMonitorServiceRunning = enabled;
        }
      });
      // Foreground Service onCreate/onDestroy 비동기 완료 후 실제 실행 상태를 한 번 더 동기화합니다.
      unawaited(
        Future<void>.delayed(
          const Duration(milliseconds: 300),
          _refreshReliabilityStatus,
        ),
      );
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _errorMessage = '백그라운드 감지 서비스 변경 실패: $error';
      });
    } finally {
      if (mounted) {
        setState(() {
          _isUpdatingService = false;
        });
      }
    }
  }

  Future<void> _requestIgnoreBatteryOptimizations() async {
    if (!Platform.isAndroid) {
      return;
    }
    try {
      await _systemControl.invokeMethod('requestIgnoreBatteryOptimizations');
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _errorMessage = '배터리 최적화 설정 화면 열기 실패: $error';
      });
    }
  }

  Widget _buildReliabilityCard(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Container(
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: scheme.outlineVariant),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  _isMonitorServiceRunning
                      ? Icons.shield_outlined
                      : Icons.notifications_paused_outlined,
                  size: 20,
                  color: _isMonitorServiceRunning
                      ? scheme.primary
                      : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '백그라운드 감지 서비스',
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        _isMonitorServiceRunning
                            ? '실행 중 · 절전/지연 MMS 수신 보강'
                            : '꺼짐 · 절전 모드에서 수신 누락 방지 권장',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Switch(
                  value: _isMonitorServiceEnabled,
                  onChanged: _isUpdatingService
                      ? null
                      : (value) => unawaited(_setMonitorServiceEnabled(value)),
                ),
              ],
            ),
            if (!_isBatteryOptimizationIgnored) ...[
              const Divider(height: 14),
              Row(
                children: [
                  Icon(
                    Icons.battery_alert_outlined,
                    size: 18,
                    color: scheme.error,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '배터리 최적화가 켜져 있으면 백그라운드 전달이 누락될 수 있습니다.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.error,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.tonal(
                    onPressed: () => unawaited(_requestIgnoreBatteryOptimizations()),
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                    ),
                    child: const Text('제외 설정'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _addFilter() async {
    final result = await Navigator.of(context).push<FilterWizardResult>(
      MaterialPageRoute(
        builder: (_) => FilterCreateWizardPage(nextIndex: _nextFilterId),
      ),
    );
    final draft = result?.draft;
    if (draft == null || !mounted) {
      return;
    }

    final filter = ForwardingFilter(
      id: _nextFilterId++,
      title: draft.title,
      allowSms: draft.allowSms,
      allowMms: draft.allowMms,
      forwardAll: draft.forwardAll,
      ignoreCase: draft.ignoreCase,
      useWildcard: draft.useWildcard,
      senderConditions: draft.senderConditions,
      messageConditions: draft.messageConditions,
      destinations: draft.destinations,
      keepHistory: draft.keepHistory,
      notifyResult: draft.notifyResult,
      enabled: draft.enabled,
    );
    setState(() {
      _filters.add(filter);
    });
    await _syncFiltersToNative();
  }

  FilterDraft _toDraft(ForwardingFilter filter) {
    return FilterDraft(
      title: filter.title,
      enabled: filter.enabled,
      allowSms: filter.allowSms,
      allowMms: filter.allowMms,
      forwardAll: filter.forwardAll,
      ignoreCase: filter.ignoreCase,
      useWildcard: filter.useWildcard,
      senderConditions: List<String>.from(filter.senderConditions),
      messageConditions: List<String>.from(filter.messageConditions),
      destinations: List<String>.from(filter.destinations),
      keepHistory: filter.keepHistory,
      notifyResult: filter.notifyResult,
    );
  }

  Future<void> _editFilter(int index) async {
    final current = _filters[index];
    final result = await Navigator.of(context).push<FilterWizardResult>(
      MaterialPageRoute(
        builder: (_) => FilterCreateWizardPage(
          nextIndex: current.id,
          initialDraft: _toDraft(current),
        ),
      ),
    );
    if (!mounted || result == null) {
      return;
    }

    if (result.deleted) {
      setState(() {
        _filters.removeAt(index);
      });
      await _syncFiltersToNative();
      return;
    }

    final draft = result.draft;
    if (draft == null) {
      return;
    }

    setState(() {
      _filters[index] = ForwardingFilter(
        id: current.id,
        title: draft.title,
        allowSms: draft.allowSms,
        allowMms: draft.allowMms,
        forwardAll: draft.forwardAll,
        ignoreCase: draft.ignoreCase,
        useWildcard: draft.useWildcard,
        senderConditions: draft.senderConditions,
        messageConditions: draft.messageConditions,
        destinations: draft.destinations,
        keepHistory: draft.keepHistory,
        notifyResult: draft.notifyResult,
        enabled: draft.enabled,
      );
    });
    await _syncFiltersToNative();
  }

  String _messageTypeLabel(ForwardingFilter filter) {
    if (filter.allowSms && filter.allowMms) {
      return 'SMS/MMS';
    }
    if (filter.allowSms) {
      return 'SMS';
    }
    return 'MMS';
  }

  String _conditionLabel(ForwardingFilter filter) {
    if (filter.forwardAll) {
      return '모두 전달';
    }
    final total = filter.senderConditions.length + filter.messageConditions.length;
    return '조건 $total개';
  }

  void _toggleFilter(ForwardingFilter filter, bool value) {
    setState(() {
      filter.enabled = value;
    });
    unawaited(_syncFiltersToNative());
  }

  bool _asBool(Object? value, {required bool fallback}) {
    if (value is bool) {
      return value;
    }
    return fallback;
  }

  List<String> _asStringList(Object? value) {
    if (value is! List) {
      return const [];
    }

    return value
        .map((item) => item?.toString().trim() ?? '')
        .where((item) => item.isNotEmpty)
        .toList();
  }

  ForwardingFilter? _fromNativeFilterMap(Map<Object?, Object?> map, int id) {
    final title = (map['title'] as String?)?.trim() ?? '';
    if (title.isEmpty) {
      return null;
    }

    return ForwardingFilter(
      id: id,
      title: title,
      allowSms: _asBool(map['allowSms'], fallback: true),
      allowMms: _asBool(map['allowMms'], fallback: true),
      forwardAll: _asBool(map['forwardAll'], fallback: true),
      ignoreCase: _asBool(map['ignoreCase'], fallback: true),
      useWildcard: _asBool(map['useWildcard'], fallback: false),
      senderConditions: _asStringList(map['senderConditions']),
      messageConditions: _asStringList(map['messageConditions']),
      destinations: _asStringList(map['destinations']),
      keepHistory: _asBool(map['keepHistory'], fallback: true),
      notifyResult: _asBool(map['notifyResult'], fallback: true),
      enabled: _asBool(map['enabled'], fallback: true),
    );
  }

  Future<void> _loadFiltersFromNative() async {
    if (!Platform.isAndroid) {
      return;
    }

    try {
      final rawFilters = await _filterConfig.invokeListMethod<Object?>('getFilters') ?? const [];
      final restoredFilters = <ForwardingFilter>[];
      var nextId = 1;

      for (final raw in rawFilters) {
        if (raw is! Map<Object?, Object?>) {
          continue;
        }

        final restored = _fromNativeFilterMap(raw, nextId);
        if (restored == null) {
          continue;
        }

        restoredFilters.add(restored);
        nextId += 1;
      }

      if (!mounted) {
        return;
      }

      setState(() {
        _filters
          ..clear()
          ..addAll(restoredFilters);
        _nextFilterId = nextId;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }

      setState(() {
        _errorMessage = '필터 복원 실패: $error';
      });
    }
  }

  Map<String, Object?> _toNativeFilterMap(ForwardingFilter filter) {
    return {
      'title': filter.title,
      'enabled': filter.enabled,
      'allowSms': filter.allowSms,
      'allowMms': filter.allowMms,
      'forwardAll': filter.forwardAll,
      'ignoreCase': filter.ignoreCase,
      'useWildcard': filter.useWildcard,
      'senderConditions': List<String>.from(filter.senderConditions),
      'messageConditions': List<String>.from(filter.messageConditions),
      'destinations': List<String>.from(filter.destinations),
      'keepHistory': filter.keepHistory,
      'notifyResult': filter.notifyResult,
    };
  }

  Future<void> _syncFiltersToNative() async {
    if (!Platform.isAndroid) {
      return;
    }

    final serializedFilters = _filters.map(_toNativeFilterMap).toList();

    try {
      await _filterConfig.invokeMethod('setFilters', serializedFilters);
    } catch (error) {
      if (!mounted) {
        return;
      }

      setState(() {
        _errorMessage = '필터 동기화 실패: $error';
      });
    }
  }

  Widget _buildFilterIcon(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: 56,
      height: 56,
      decoration: BoxDecoration(
        color: scheme.primaryContainer,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Icon(Icons.message_outlined, color: scheme.onPrimaryContainer, size: 30),
    );
  }

  Widget _buildFilterItem(BuildContext context, ForwardingFilter filter, int index) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap: () => unawaited(_editFilter(index)),
        child: Container(
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: scheme.outlineVariant),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
          child: Row(
            children: [
              _buildFilterIcon(context),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      filter.title,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: scheme.primary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${_messageTypeLabel(filter)} · ${_conditionLabel(filter)} · 대상 ${filter.destinations.length}개',
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              Switch(
                value: filter.enabled,
                onChanged: (value) => _toggleFilter(filter, value),
              ),
              IconButton(
                icon: const Icon(Icons.more_vert),
                onPressed: () => unawaited(_editFilter(index)),
                splashRadius: 18,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              '아직 생성된 필터가 없습니다.',
              style: theme.textTheme.titleMedium?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '하단 + 버튼으로 필터 추가 단계를 시작하세요.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 18),
            OutlinedButton.icon(
              onPressed: _addFilter,
              icon: const Icon(Icons.add),
              label: const Text('필터 추가'),
            ),
          ],
        ),
      ),
    );
  }

  String _permissionLabel() {
    final status = _permissionStatus;
    if (status == null) {
      return '확인 전';
    }
    if (status.isGranted) {
      return '허용됨';
    }
    if (status.isPermanentlyDenied) {
      return '영구 거부됨';
    }
    if (status.isDenied) {
      return '거부됨';
    }
    if (status.isRestricted) {
      return '제한됨';
    }
    if (status.isLimited) {
      return '부분 허용';
    }
    if (status.isProvisional) {
      return '임시 허용';
    }
    return status.toString();
  }

  Future<void> _openHistoryPage() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => const ForwardingHistoryPage(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('TextFlow'),
        actions: [
          IconButton(
            tooltip: '전송 기록',
            onPressed: () => unawaited(_openHistoryPage()),
            icon: const Icon(Icons.history),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            const SizedBox(height: 8),
            if (_reliabilityLoaded) _buildReliabilityCard(context),
            Expanded(
              child: _filters.isEmpty
                  ? _buildEmptyState(context)
                  : ListView.separated(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                      itemCount: _filters.length,
                      itemBuilder: (context, index) => _buildFilterItem(
                        context,
                        _filters[index],
                        index,
                      ),
                      separatorBuilder: (_, index) => const SizedBox(height: 14),
                    ),
            ),
            if (_errorMessage != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(
                  _errorMessage!,
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                '상태: $_statusMessage · 권한: ${_permissionLabel()}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
      floatingActionButton: FloatingActionButton(
        onPressed: () => unawaited(_addFilter()),
        backgroundColor: theme.colorScheme.primary,
        foregroundColor: theme.colorScheme.onPrimary,
        shape: const CircleBorder(),
        child: const Icon(Icons.add, size: 36),
      ),
    );
  }
}

