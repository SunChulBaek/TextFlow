import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../shared/widgets/simple_input_dialog.dart';
import '../../models/filter_models.dart';

class AppPickerDialog extends StatefulWidget {
  const AppPickerDialog({
    super.key,
    required this.initialSelectedPackages,
    this.preloadedApps,
    this.onAppsLoaded,
  });

  final List<String> initialSelectedPackages;
  final List<InstalledAppInfo>? preloadedApps;
  final ValueChanged<List<InstalledAppInfo>>? onAppsLoaded;

  @override
  State<AppPickerDialog> createState() => _AppPickerDialogState();
}

class _AppPickerDialogState extends State<AppPickerDialog> {
  static const MethodChannel _systemControl =
      MethodChannel('textflow/system_control');

  final TextEditingController _searchController = TextEditingController();
  late final Set<String> _selectedPackages;
  List<InstalledAppInfo> _installedApps = const [];
  bool _isLoading = true;
  String? _errorMessage;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _selectedPackages = Set<String>.from(widget.initialSelectedPackages);
    final preloaded = widget.preloadedApps;
    if (preloaded != null && preloaded.isNotEmpty) {
      _installedApps = preloaded;
      _isLoading = false;
    } else {
      unawaited(_loadInstalledApps());
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadInstalledApps() async {
    if (!Platform.isAndroid) {
      if (!mounted) {
        return;
      }
      setState(() {
        _installedApps = const [];
        _isLoading = false;
      });
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final rawList =
          await _systemControl.invokeListMethod<Object?>('getInstalledApps') ??
              const [];
      final parsed = <InstalledAppInfo>[];
      for (final raw in rawList) {
        if (raw is Map<Object?, Object?>) {
          final app = InstalledAppInfo.fromMap(raw);
          if (app.packageName.isNotEmpty) {
            parsed.add(app);
          }
        }
      }
      if (!mounted) {
        return;
      }
      widget.onAppsLoaded?.call(parsed);
      setState(() {
        _installedApps = parsed;
        _isLoading = false;
      });
    } on MissingPluginException {
      if (!mounted) {
        return;
      }
      setState(() {
        _installedApps = const [];
        _isLoading = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _errorMessage = '앱 목록을 불러오지 못했습니다: $error';
        _isLoading = false;
      });
    }
  }

  Future<void> _addManualPackage() async {
    final value = await showDialog<String>(
      context: context,
      builder: (_) => const SimpleInputDialog(
        title: '패키지명 직접 입력',
        hint: '예: com.kakao.talk',
        helperText: '앱 목록에 보이지 않는 앱의 Android 패키지명을 직접 입력할 수 있습니다.',
      ),
    );
    if (value == null || value.trim().isEmpty || !mounted) {
      return;
    }
    setState(() {
      _selectedPackages.add(value.trim());
    });
  }

  List<InstalledAppInfo> get _visibleApps {
    final knownPackages = _installedApps.map((a) => a.packageName).toSet();
    final manualExtras = _selectedPackages
        .where((pkg) => !knownPackages.contains(pkg))
        .map((pkg) => InstalledAppInfo(packageName: pkg, appName: pkg))
        .toList();

    final combined = [...manualExtras, ..._installedApps];
    final q = _query.trim().toLowerCase();
    final filtered = q.isEmpty
        ? combined
        : combined.where((app) {
            return app.appName.toLowerCase().contains(q) ||
                app.packageName.toLowerCase().contains(q);
          }).toList();

    // 이미 선택된 앱을 상단에 우선 배치해 확인/해제를 쉽게 합니다.
    filtered.sort((a, b) {
      final aSelected = _selectedPackages.contains(a.packageName);
      final bSelected = _selectedPackages.contains(b.packageName);
      if (aSelected != bSelected) {
        return aSelected ? -1 : 1;
      }
      return 0;
    });
    return filtered;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final visible = _visibleApps;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480, maxHeight: 640),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '알림 감지할 앱 선택',
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  if (_selectedPackages.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.primary.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '${_selectedPackages.length}개 선택',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.primary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _searchController,
                onChanged: (value) => setState(() => _query = value),
                decoration: InputDecoration(
                  hintText: '앱 이름 또는 패키지명 검색',
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: _query.isNotEmpty
                      ? IconButton(
                          tooltip: '지우기',
                          onPressed: () {
                            _searchController.clear();
                            setState(() => _query = '');
                          },
                          icon: const Icon(Icons.close_rounded),
                        )
                      : null,
                ),
              ),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: _addManualPackage,
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  label: const Text('패키지명 직접 입력'),
                ),
              ),
              if (_errorMessage != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    _errorMessage!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.error,
                    ),
                  ),
                ),
              const Divider(height: 1),
              Expanded(
                child: _isLoading
                    ? const Center(child: CircularProgressIndicator())
                    : visible.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Text(
                                _query.isEmpty
                                    ? '표시할 앱이 없습니다.\n상단의 "패키지명 직접 입력"으로 추가할 수 있습니다.'
                                    : '검색 결과가 없습니다.',
                                textAlign: TextAlign.center,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          )
                        : ListView.separated(
                            itemCount: visible.length,
                            separatorBuilder: (_, _) => const Divider(height: 1),
                            itemBuilder: (context, index) {
                              final app = visible[index];
                              final selected =
                                  _selectedPackages.contains(app.packageName);
                              return CheckboxListTile(
                                value: selected,
                                controlAffinity: ListTileControlAffinity.leading,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                  vertical: 2,
                                ),
                                title: Text(
                                  app.appName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                subtitle: Text(
                                  app.packageName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                                onChanged: (checked) {
                                  setState(() {
                                    if (checked == true) {
                                      _selectedPackages.add(app.packageName);
                                    } else {
                                      _selectedPackages.remove(app.packageName);
                                    }
                                  });
                                },
                              );
                            },
                          ),
              ),
              const Divider(height: 1),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('취소'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () => Navigator.of(context).pop(
                      _selectedPackages.toList(),
                    ),
                    child: const Text('선택 완료'),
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
