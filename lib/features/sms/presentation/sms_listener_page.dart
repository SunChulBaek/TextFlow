import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../filters/models/filter_models.dart';
import '../../filters/presentation/filter_create_wizard_page.dart';
import '../../filters/presentation/widgets/filter_border_progress_card.dart';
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
  static const EventChannel _forwardingProgress =
      EventChannel('textflow/forwarding_progress');
  static const MethodChannel _smsStore = MethodChannel('textflow/sms_store');
  static const MethodChannel _filterConfig =
      MethodChannel('textflow/filter_config');
  static const MethodChannel _systemControl =
      MethodChannel('textflow/system_control');

  StreamSubscription<dynamic>? _smsSubscription;
  StreamSubscription<dynamic>? _progressSubscription;
  PermissionStatus? _permissionStatus;
  String _statusMessage = '초기화 중...';
  String? _errorMessage;
  bool _isListening = false;
  bool _reliabilityLoaded = false;
  bool _isBatteryOptimizationIgnored = true;
  bool _isMonitorServiceEnabled = false;
  bool _isMonitorServiceRunning = false;
  bool _isNotificationAccessGranted = false;
  bool _isNotificationListenerConnected = false;
  bool _isUpdatingService = false;
  int _nextFilterId = 1;
  int _activityTokenSeq = 0;

  final List<ForwardingFilter> _filters = [];
  List<InstalledAppInfo> _installedApps = const [];
  final Map<String, String> _appNameByPackage = {};
  final Map<int, FilterActivityState> _filterActivities = {};
  final Map<int, Timer> _activityTimers = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadFiltersFromNative());
    unawaited(_loadInstalledApps());
    unawaited(_initializeSmsHandling());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _smsSubscription?.cancel();
    _progressSubscription?.cancel();
    for (final timer in _activityTimers.values) {
      timer.cancel();
    }
    _activityTimers.clear();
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
        _statusMessage = 'Android 전용 수신 대기';
        _isListening = false;
      });
      return;
    }

    await _refreshLatestSmsFromStore();
    _attachProgressStream();
    await _requestPermissionAndStartListening();
    await _refreshReliabilityStatus();
  }

  Future<void> _requestPermissionAndStartListening() async {
    setState(() {
      _statusMessage = '메시지 권한 확인 중...';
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
          _statusMessage = '메시지 권한 필요';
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
        _statusMessage = '플랫폼 채널 미지원';
        _errorMessage = error.message;
        _isListening = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }

      setState(() {
        _statusMessage = '권한 확인 실패';
        _errorMessage = error.toString();
        _isListening = false;
      });
    }
  }

  void _attachProgressStream() {
    _progressSubscription?.cancel();
    _progressSubscription = _forwardingProgress.receiveBroadcastStream().listen(
      (dynamic event) {
        if (event is Map<Object?, Object?>) {
          _handleForwardingProgressEvent(event);
        }
      },
      onError: (_) {
        // 진행 이벤트 스트림 오류는 수신 기능을 중단하지 않습니다.
      },
      cancelOnError: false,
    );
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
            _statusMessage = '알 수 없는 메시지 형식';
            _isListening = false;
          });
          return;
        }

        final parsed = SmsEvent.fromMap(event);
        if (!mounted) {
          return;
        }

        setState(() {
          _statusMessage = parsed.messageType == 'notification'
              ? '새 앱 알림을 수신했습니다'
              : '새 메시지를 수신했습니다';
          _errorMessage = null;
          _isListening = true;
        });
      },
      onError: (Object error) {
        if (!mounted) {
          return;
        }

        setState(() {
          _statusMessage = '수신 대기 오류';
          _errorMessage = error.toString();
          _isListening = false;
        });
      },
      cancelOnError: false,
    );

    _attachProgressStream();
  }

  void _handleForwardingProgressEvent(Map<Object?, Object?> event) {
    if (!mounted) {
      return;
    }

    final rawFilterId = event['filterId'];
    final parsedId = switch (rawFilterId) {
      int value => value,
      num value => value.toInt(),
      _ => -1,
    };
    final filterTitle = (event['filterTitle'] as String?)?.trim() ?? '';
    final phaseRaw = (event['phase'] as String?)?.toLowerCase() ?? '';
    final completedTargets = switch (event['completedTargets']) {
      int value => value,
      num value => value.toInt(),
      _ => 0,
    };
    final totalTargets = switch (event['totalTargets']) {
      int value => value,
      num value => value.toInt(),
      _ => 1,
    };

    final targetFilter = _findFilterForEvent(parsedId, filterTitle);
    if (targetFilter == null) {
      return;
    }

    final filterId = targetFilter.id;
    _activityTimers.remove(filterId)?.cancel();

    final current = _filterActivities[filterId];
    switch (phaseRaw) {
      case 'started':
        final token = ++_activityTokenSeq;
        setState(() {
          _filterActivities[filterId] = FilterActivityState(
            phase: FilterActivityPhase.running,
            completedTargets: completedTargets,
            totalTargets: totalTargets,
            eventToken: token,
          );
        });
        // 비동기 콜백이 지연/유실되어도 테두리 프로그레스가 영구 유지되지 않도록 안전 타임아웃을 둡니다.
        _activityTimers[filterId] = Timer(const Duration(seconds: 12), () {
          _finishFilterActivity(filterId, FilterActivityPhase.completed, totalTargets);
        });
      case 'progress':
        setState(() {
          _filterActivities[filterId] = FilterActivityState(
            phase: FilterActivityPhase.running,
            completedTargets: completedTargets,
            totalTargets: totalTargets,
            eventToken: current?.eventToken ?? ++_activityTokenSeq,
          );
        });
        _activityTimers[filterId] = Timer(const Duration(seconds: 12), () {
          _finishFilterActivity(filterId, FilterActivityPhase.completed, totalTargets);
        });
      case 'completed':
        _finishFilterActivity(filterId, FilterActivityPhase.completed, totalTargets);
      case 'failed':
        _finishFilterActivity(filterId, FilterActivityPhase.failed, totalTargets);
    }
  }

  void _finishFilterActivity(
    int filterId,
    FilterActivityPhase finalPhase,
    int totalTargets,
  ) {
    if (!mounted) {
      return;
    }
    _activityTimers.remove(filterId)?.cancel();
    final existingToken = _filterActivities[filterId]?.eventToken ?? ++_activityTokenSeq;

    setState(() {
      _filterActivities[filterId] = FilterActivityState(
        phase: finalPhase,
        completedTargets: totalTargets,
        totalTargets: totalTargets,
        eventToken: existingToken,
      );
    });

    final holdDuration = finalPhase == FilterActivityPhase.failed
        ? const Duration(milliseconds: 2100)
        : const Duration(milliseconds: 1700);
    _activityTimers[filterId] = Timer(holdDuration, () {
      if (!mounted) {
        return;
      }
      setState(() {
        _filterActivities[filterId] = const FilterActivityState.idle();
      });
    });
  }

  ForwardingFilter? _findFilterForEvent(int filterId, String filterTitle) {
    for (final filter in _filters) {
      if (filterId > 0 && filter.id == filterId) {
        return filter;
      }
    }
    if (filterTitle.isNotEmpty) {
      for (final filter in _filters) {
        if (filter.title == filterTitle) {
          return filter;
        }
      }
    }
    return null;
  }

  Future<void> _refreshLatestSmsFromStore() async {
    if (!Platform.isAndroid) {
      return;
    }

    try {
      final event =
          await _smsStore.invokeMapMethod<Object?, Object?>('getLatestMessage');
      if (event == null || !mounted) {
        return;
      }

      SmsEvent.fromMap(event);
      setState(() {
        _statusMessage = _isListening ? '메시지 수신 대기 중' : '최근 메시지 복원됨';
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
      // 테스트/비안드로이드 환경 무시
    } catch (_) {
      // 수신 시 재시도하므로 무시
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
      final isNotificationGranted = _asBool(
        status['isNotificationAccessGranted'],
        fallback: false,
      );
      final isNotificationConnected = _asBool(
        status['isNotificationListenerConnected'],
        fallback: false,
      );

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
        _isNotificationAccessGranted = isNotificationGranted;
        _isNotificationListenerConnected = isNotificationConnected;
      });

      if (isNotificationGranted && !isNotificationConnected) {
        unawaited(_requestNotificationListenerRebind());
      }
    } on MissingPluginException {
      // 테스트/비안드로이드 환경 무시
    } catch (_) {
      // 상태 조회 실패 무시
    }
  }

  Future<void> _requestNotificationListenerRebind() async {
    if (!Platform.isAndroid) {
      return;
    }
    try {
      await _systemControl.invokeMethod('requestNotificationListenerRebind');
    } catch (_) {
      // 재바인딩 요청 실패 무시
    }
  }

  Future<void> _openNotificationListenerSettings() async {
    if (!Platform.isAndroid) {
      return;
    }
    try {
      await _systemControl.invokeMethod('openNotificationListenerSettings');
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _errorMessage = '알림 접근 설정 화면 열기 실패: $error';
      });
    }
  }

  Future<void> _loadInstalledApps() async {
    if (!Platform.isAndroid) {
      return;
    }
    try {
      final rawList =
          await _systemControl.invokeListMethod<Object?>('getInstalledApps') ??
              const [];
      final parsed = <InstalledAppInfo>[];
      final nameMap = <String, String>{};
      for (final raw in rawList) {
        if (raw is Map<Object?, Object?>) {
          final app = InstalledAppInfo.fromMap(raw);
          if (app.packageName.isNotEmpty) {
            parsed.add(app);
            nameMap[app.packageName] = app.appName;
          }
        }
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _installedApps = parsed;
        _appNameByPackage
          ..clear()
          ..addAll(nameMap);
      });
    } catch (_) {
      // 앱 목록 사전 로딩 실패 시 피커에서 재시도합니다.
    }
  }

  Future<void> _promptNotificationAccessIfNeeded(FilterDraft draft) async {
    if (!Platform.isAndroid ||
        !draft.allowNotification ||
        !draft.enabled ||
        _isNotificationAccessGranted ||
        !mounted) {
      return;
    }

    final shouldOpen = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('알림 접근 권한 필요'),
        content: const Text(
          '선택한 앱의 알림 내용을 포워딩하려면 Android 알림 접근 권한에서 TextFlow를 허용해야 합니다. 지금 설정 화면으로 이동할까요?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('나중에'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('설정 열기'),
          ),
        ],
      ),
    );
    if (shouldOpen == true && mounted) {
      await _openNotificationListenerSettings();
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
        // Android 12 이하 등 무시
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

  Future<void> _addFilter() async {
    final result = await Navigator.of(context).push<FilterWizardResult>(
      MaterialPageRoute(
        builder: (_) => FilterCreateWizardPage(
          nextIndex: _nextFilterId,
          installedApps: _installedApps,
        ),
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
      allowNotification: draft.allowNotification,
      appPackages: draft.appPackages,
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
    await _promptNotificationAccessIfNeeded(draft);
  }

  FilterDraft _toDraft(ForwardingFilter filter) {
    return FilterDraft(
      title: filter.title,
      enabled: filter.enabled,
      allowSms: filter.allowSms,
      allowMms: filter.allowMms,
      allowNotification: filter.allowNotification,
      appPackages: List<String>.from(filter.appPackages),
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
          installedApps: _installedApps,
        ),
      ),
    );
    if (!mounted || result == null) {
      return;
    }

    if (result.deleted) {
      _activityTimers.remove(current.id)?.cancel();
      setState(() {
        _filterActivities.remove(current.id);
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
        allowNotification: draft.allowNotification,
        appPackages: draft.appPackages,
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
    await _promptNotificationAccessIfNeeded(draft);
  }

  String _messageTypeLabel(ForwardingFilter filter) {
    final parts = <String>[];
    if (filter.allowSms && filter.allowMms) {
      parts.add('SMS/MMS');
    } else if (filter.allowSms) {
      parts.add('SMS');
    } else if (filter.allowMms) {
      parts.add('MMS');
    }
    if (filter.allowNotification) {
      parts.add('앱 알림');
    }
    return parts.isEmpty ? '유형 없음' : parts.join(' · ');
  }

  String? _appTargetLabel(ForwardingFilter filter) {
    if (!filter.allowNotification || filter.appPackages.isEmpty) {
      return null;
    }
    final firstPkg = filter.appPackages.first;
    final firstName = _appNameByPackage[firstPkg] ?? firstPkg;
    if (filter.appPackages.length == 1) {
      return firstName;
    }
    return '$firstName 외 ${filter.appPackages.length - 1}';
  }

  String _conditionLabel(ForwardingFilter filter) {
    if (filter.forwardAll) {
      return '모두 전달';
    }
    final total =
        filter.senderConditions.length + filter.messageConditions.length;
    return '조건 $total개';
  }

  String _destinationSummary(ForwardingFilter filter) {
    var telegramCount = 0;
    var webhookCount = 0;
    var phoneCount = 0;

    for (final raw in filter.destinations) {
      final lower = raw.trim().toLowerCase();
      if (lower.startsWith('http://') || lower.startsWith('https://')) {
        if (lower.contains('api.telegram.org')) {
          telegramCount += 1;
        } else {
          webhookCount += 1;
        }
      } else {
        phoneCount += 1;
      }
    }

    final parts = <String>[];
    if (phoneCount > 0) {
      parts.add('번호 $phoneCount');
    }
    if (telegramCount > 0) {
      parts.add('텔레그램 $telegramCount');
    }
    if (webhookCount > 0) {
      parts.add('URL $webhookCount');
    }
    return parts.isEmpty ? '대상 0개' : parts.join(' · ');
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

  ForwardingFilter? _fromNativeFilterMap(Map<Object?, Object?> map, int fallbackId) {
    final title = (map['title'] as String?)?.trim() ?? '';
    if (title.isEmpty) {
      return null;
    }

    final rawId = map['id'];
    final resolvedId = switch (rawId) {
      int value when value > 0 => value,
      num value when value.toInt() > 0 => value.toInt(),
      _ => fallbackId,
    };

    return ForwardingFilter(
      id: resolvedId,
      title: title,
      allowSms: _asBool(map['allowSms'], fallback: true),
      allowMms: _asBool(map['allowMms'], fallback: true),
      allowNotification: _asBool(map['allowNotification'], fallback: false),
      appPackages: _asStringList(map['appPackages']),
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
      final rawFilters =
          await _filterConfig.invokeListMethod<Object?>('getFilters') ??
              const [];
      final restoredFilters = <ForwardingFilter>[];
      var maxId = 0;

      for (var i = 0; i < rawFilters.length; i++) {
        final raw = rawFilters[i];
        if (raw is! Map<Object?, Object?>) {
          continue;
        }

        final restored = _fromNativeFilterMap(raw, i + 1);
        if (restored == null) {
          continue;
        }

        restoredFilters.add(restored);
        if (restored.id > maxId) {
          maxId = restored.id;
        }
      }

      if (!mounted) {
        return;
      }

      setState(() {
        _filters
          ..clear()
          ..addAll(restoredFilters);
        _nextFilterId = maxId + 1;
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
      'id': filter.id,
      'title': filter.title,
      'enabled': filter.enabled,
      'allowSms': filter.allowSms,
      'allowMms': filter.allowMms,
      'allowNotification': filter.allowNotification,
      'appPackages': List<String>.from(filter.appPackages),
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

  Future<void> _openHistoryPage() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => const ForwardingHistoryPage(),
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
      return '영구 거부';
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

  Widget _buildOverviewCard(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final activeCount = _filters.where((f) => f.enabled).length;
    final hasActiveNotificationFilter =
        _filters.any((f) => f.enabled && f.allowNotification);
    final hasPermission = _permissionStatus?.isGranted == true;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
      child: Container(
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: scheme.outlineVariant),
        ),
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: _isListening
                        ? const Color(0xFF10B981)
                        : scheme.onSurfaceVariant.withValues(alpha: 0.4),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _statusMessage,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                _buildPillBadge(
                  context,
                  label: '활성 $activeCount/${_filters.length}',
                  color: scheme.primary,
                  background: scheme.primary.withValues(alpha: 0.12),
                ),
                if (Platform.isAndroid && !hasPermission) ...[
                  const SizedBox(width: 6),
                  InkWell(
                    onTap: () => unawaited(_requestPermissionAndStartListening()),
                    borderRadius: BorderRadius.circular(999),
                    child: _buildPillBadge(
                      context,
                      label: '권한: ${_permissionLabel()}',
                      color: scheme.error,
                      background: scheme.errorContainer,
                    ),
                  ),
                ],
              ],
            ),
            if (_reliabilityLoaded) ...[
              const Divider(height: 20),
              Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: _isMonitorServiceRunning
                          ? scheme.primary.withValues(alpha: 0.12)
                          : scheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      _isMonitorServiceRunning
                          ? Icons.shield_outlined
                          : Icons.notifications_paused_outlined,
                      size: 18,
                      color: _isMonitorServiceRunning
                          ? scheme.primary
                          : scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '백그라운드 감지 서비스',
                          style: theme.textTheme.labelLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          _isMonitorServiceRunning
                              ? '실행 중 · 절전 및 지연 MMS 수신 보강'
                              : '꺼짐 · 백그라운드 누락 방지를 위해 권장',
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
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: scheme.errorContainer.withValues(alpha: 0.65),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.battery_alert_rounded,
                        size: 18,
                        color: scheme.onErrorContainer,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '배터리 최적화가 켜져 있어 백그라운드 전달이 누락될 수 있습니다.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onErrorContainer,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.tonal(
                        onPressed: () =>
                            unawaited(_requestIgnoreBatteryOptimizations()),
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(0, 34),
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          textStyle: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        child: const Text('제외 설정'),
                      ),
                    ],
                  ),
                ),
              ],
              if (hasActiveNotificationFilter && !_isNotificationAccessGranted) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: scheme.errorContainer.withValues(alpha: 0.65),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.notifications_off_outlined,
                        size: 18,
                        color: scheme.onErrorContainer,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '앱 알림 포워딩을 위해 알림 접근 권한이 필요합니다.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onErrorContainer,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.tonal(
                        onPressed: () =>
                            unawaited(_openNotificationListenerSettings()),
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(0, 34),
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          textStyle: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        child: const Text('권한 설정'),
                      ),
                    ],
                  ),
                ),
              ] else if (hasActiveNotificationFilter &&
                  _isNotificationAccessGranted) ...[
                const SizedBox(height: 10),
                Row(
                  children: [
                    Icon(
                      _isNotificationListenerConnected
                          ? Icons.notifications_active_outlined
                          : Icons.notifications_outlined,
                      size: 16,
                      color: _isNotificationListenerConnected
                          ? const Color(0xFF059669)
                          : scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _isNotificationListenerConnected
                            ? '앱 알림 감지 활성 · 선택한 앱 알림 대기 중'
                            : '알림 접근 허용됨 · 리스너 연결 대기 중',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildPillBadge(
    BuildContext context, {
    required String label,
    required Color color,
    required Color background,
    IconData? icon,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: color,
                  fontWeight: FontWeight.w700,
                ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilterIcon(
    BuildContext context,
    ForwardingFilter filter,
    FilterActivityState activity,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final hasTelegram = filter.destinations
        .any((d) => d.trim().toLowerCase().contains('api.telegram.org'));
    final hasUrl = filter.destinations.any((d) {
      final lower = d.trim().toLowerCase();
      return lower.startsWith('http://') || lower.startsWith('https://');
    });

    final IconData iconData = switch (activity.phase) {
      FilterActivityPhase.completed => Icons.check_rounded,
      FilterActivityPhase.failed => Icons.priority_high_rounded,
      _ => hasTelegram
          ? Icons.send_rounded
          : hasUrl
              ? Icons.webhook_rounded
              : filter.allowNotification && !filter.allowSms && !filter.allowMms
                  ? Icons.notifications_active_outlined
                  : Icons.mark_chat_unread_outlined,
    };

    final List<Color> gradientColors = switch (activity.phase) {
      FilterActivityPhase.completed => [
          const Color(0xFF10B981),
          scheme.secondary,
        ],
      FilterActivityPhase.failed => [
          scheme.error,
          const Color(0xFFF97316),
        ],
      _ when filter.enabled => [
          scheme.primary,
          scheme.secondary,
        ],
      _ => [
          scheme.surfaceContainerHighest,
          scheme.surfaceContainerHighest,
        ],
    };

    final iconColor = filter.enabled || activity.isActive
        ? Colors.white
        : scheme.onSurfaceVariant;

    return Container(
      width: 50,
      height: 50,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: gradientColors,
        ),
        borderRadius: BorderRadius.circular(15),
      ),
      child: Icon(iconData, color: iconColor, size: 24),
    );
  }

  Widget? _buildActivityStatusPill(
    BuildContext context,
    FilterActivityState activity,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return switch (activity.phase) {
      FilterActivityPhase.idle => null,
      FilterActivityPhase.running => _buildPillBadge(
          context,
          label: activity.totalTargets > 1
              ? '전달 중 ${activity.completedTargets}/${activity.totalTargets}'
              : '전달 중...',
          color: scheme.primary,
          background: scheme.primary.withValues(alpha: 0.14),
          icon: Icons.bolt_rounded,
        ),
      FilterActivityPhase.completed => _buildPillBadge(
          context,
          label: '전달 완료',
          color: const Color(0xFF059669),
          background: const Color(0xFF10B981).withValues(alpha: 0.15),
          icon: Icons.check_circle_outline,
        ),
      FilterActivityPhase.failed => _buildPillBadge(
          context,
          label: '전달 실패',
          color: scheme.error,
          background: scheme.errorContainer,
          icon: Icons.error_outline,
        ),
    };
  }

  Widget _buildFilterItem(
    BuildContext context,
    ForwardingFilter filter,
    int index,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final activity =
        _filterActivities[filter.id] ?? const FilterActivityState.idle();
    final activityPill = _buildActivityStatusPill(context, activity);

    return FilterBorderProgressCard(
      activity: activity,
      onTap: () => unawaited(_editFilter(index)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
        child: Row(
          children: [
            _buildFilterIcon(context, filter, activity),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          filter.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.2,
                            color: filter.enabled
                                ? scheme.onSurface
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      if (activityPill != null) ...[
                        const SizedBox(width: 8),
                        activityPill,
                      ],
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      _buildMetaChip(context, _messageTypeLabel(filter)),
                      if (_appTargetLabel(filter) case final appLabel?)
                        _buildMetaChip(context, appLabel),
                      _buildMetaChip(context, _conditionLabel(filter)),
                      _buildMetaChip(context, _destinationSummary(filter)),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Switch(
              value: filter.enabled,
              onChanged: (value) => _toggleFilter(filter, value),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMetaChip(BuildContext context, String text) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Text(
        text,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 84,
              height: 84,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    scheme.primary.withValues(alpha: 0.16),
                    scheme.secondary.withValues(alpha: 0.16),
                  ],
                ),
              ),
              child: Icon(
                Icons.forward_to_inbox_rounded,
                size: 40,
                color: scheme.primary,
              ),
            ),
            const SizedBox(height: 20),
            Text(
              '아직 생성된 필터가 없습니다.',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '수신된 SMS/MMS나 앱 알림을 원하는 전화번호·텔레그램으로\n자동 전달하는 필터를 만들어 보세요.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
                height: 1.45,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 22),
            FilledButton.icon(
              onPressed: () => unawaited(_addFilter()),
              icon: const Icon(Icons.add_rounded),
              label: const Text('필터 추가'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: Row(
          children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [scheme.primary, scheme.secondary],
                ),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(
                Icons.bolt_rounded,
                color: Colors.white,
                size: 20,
              ),
            ),
            const SizedBox(width: 10),
            const Text('TextFlow'),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: IconButton.filledTonal(
              tooltip: '전송 기록',
              onPressed: () => unawaited(_openHistoryPage()),
              icon: const Icon(Icons.history),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            _buildOverviewCard(context),
            if (_errorMessage != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: scheme.errorContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    _errorMessage!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onErrorContainer,
                    ),
                  ),
                ),
              ),
            Expanded(
              child: _filters.isEmpty
                  ? _buildEmptyState(context)
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
                      itemCount: _filters.length,
                      itemBuilder: (context, index) => _buildFilterItem(
                        context,
                        _filters[index],
                        index,
                      ),
                      separatorBuilder: (_, _) => const SizedBox(height: 12),
                    ),
            ),
          ],
        ),
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => unawaited(_addFilter()),
        backgroundColor: scheme.primary,
        foregroundColor: Colors.white,
        elevation: 3,
        icon: const Icon(Icons.add_rounded),
        label: const Text(
          '새 필터',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
      ),
    );
  }
}
