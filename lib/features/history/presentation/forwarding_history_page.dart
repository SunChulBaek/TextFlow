import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/forwarding_history_entry.dart';

enum _HistoryFilter {
  all,
  success,
  failed,
}

class ForwardingHistoryPage extends StatefulWidget {
  const ForwardingHistoryPage({super.key});

  @override
  State<ForwardingHistoryPage> createState() => _ForwardingHistoryPageState();
}

class _ForwardingHistoryPageState extends State<ForwardingHistoryPage> {
  static const MethodChannel _historyChannel =
      MethodChannel('textflow/forwarding_history');

  List<ForwardingHistoryEntry> _entries = const [];
  _HistoryFilter _filter = _HistoryFilter.all;
  bool _isLoading = true;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    unawaited(_loadHistory());
  }

  Future<void> _loadHistory() async {
    if (!Platform.isAndroid) {
      if (!mounted) {
        return;
      }
      setState(() {
        _entries = const [];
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
          await _historyChannel.invokeListMethod<Object?>('getHistory') ??
              const [];
      final parsed = <ForwardingHistoryEntry>[];
      for (final raw in rawList) {
        if (raw is Map<Object?, Object?>) {
          parsed.add(ForwardingHistoryEntry.fromMap(raw));
        }
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _entries = parsed;
        _isLoading = false;
      });
    } on MissingPluginException {
      if (!mounted) {
        return;
      }
      setState(() {
        _entries = const [];
        _isLoading = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _errorMessage = '전송 기록을 불러오지 못했습니다: $error';
        _isLoading = false;
      });
    }
  }

  Future<void> _clearHistory() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('전송 기록 비우기'),
        content: const Text('저장된 모든 전송 기록을 삭제할까요?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('취소'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('삭제'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) {
      return;
    }

    try {
      if (Platform.isAndroid) {
        await _historyChannel.invokeMethod('clearHistory');
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _entries = const [];
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('기록 삭제 실패: $error')),
      );
    }
  }

  List<ForwardingHistoryEntry> get _filteredEntries {
    return switch (_filter) {
      _HistoryFilter.all => _entries,
      _HistoryFilter.success => _entries.where((e) => e.isSuccess).toList(),
      _HistoryFilter.failed => _entries.where((e) => e.isFailure).toList(),
    };
  }

  String _formatTimestamp(DateTime dt) {
    final month = dt.month.toString().padLeft(2, '0');
    final day = dt.day.toString().padLeft(2, '0');
    final hour = dt.hour.toString().padLeft(2, '0');
    final minute = dt.minute.toString().padLeft(2, '0');
    final second = dt.second.toString().padLeft(2, '0');
    return '$month/$day $hour:$minute:$second';
  }

  Widget _buildStatusBadge(BuildContext context, ForwardingHistoryEntry entry) {
    final scheme = Theme.of(context).colorScheme;
    final (Color bg, Color fg, IconData icon) = switch (entry.status) {
      ForwardingStatus.sent => (
          const Color(0xFF10B981).withValues(alpha: 0.14),
          const Color(0xFF059669),
          Icons.check_circle_outline,
        ),
      ForwardingStatus.fallbackSent => (
          scheme.tertiaryContainer,
          scheme.onTertiaryContainer,
          Icons.swap_horiz,
        ),
      ForwardingStatus.failed => (
          scheme.errorContainer,
          scheme.onErrorContainer,
          Icons.error_outline,
        ),
      ForwardingStatus.pending => (
          scheme.surfaceContainerHighest,
          scheme.onSurfaceVariant,
          Icons.schedule,
        ),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: fg),
          const SizedBox(width: 4),
          Text(
            entry.statusLabel,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: fg,
                  fontWeight: FontWeight.w700,
                ),
          ),
        ],
      ),
    );
  }

  Widget _buildEntryCard(BuildContext context, ForwardingHistoryEntry entry) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: entry.isFailure
              ? scheme.error.withValues(alpha: 0.7)
              : scheme.outlineVariant,
        ),
      ),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _buildStatusBadge(context, entry),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  entry.filterTitle,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text(
                _formatTimestamp(entry.timestamp),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '${entry.sender} → ${entry.destination} · 수신 ${entry.messageType.toUpperCase()} / 발송 ${entry.transportLabel}',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
              fontWeight: FontWeight.w500,
            ),
          ),
          if (entry.bodyPreview.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                entry.bodyPreview,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(height: 1.4),
              ),
            ),
          ],
          if (entry.errorDetail != null) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: entry.isFailure
                    ? scheme.errorContainer
                    : scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                entry.isFailure
                    ? '실패 원인: ${entry.errorDetail}'
                    : '참고: ${entry.errorDetail}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: entry.isFailure
                      ? scheme.onErrorContainer
                      : scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: scheme.surfaceContainerHighest,
              ),
              child: Icon(
                Icons.receipt_long_outlined,
                size: 34,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              _entries.isEmpty
                  ? '아직 저장된 전송 기록이 없습니다.'
                  : '선택한 조건에 해당하는 기록이 없습니다.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final visible = _filteredEntries;

    return Scaffold(
      appBar: AppBar(
        title: const Text('전송 기록'),
        actions: [
          IconButton(
            tooltip: '새로고침',
            onPressed: () => unawaited(_loadHistory()),
            icon: const Icon(Icons.refresh_rounded),
          ),
          if (_entries.isNotEmpty)
            IconButton(
              tooltip: '기록 비우기',
              onPressed: () => unawaited(_clearHistory()),
              icon: const Icon(Icons.delete_outline_rounded),
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
              child: SizedBox(
                width: double.infinity,
                child: SegmentedButton<_HistoryFilter>(
                  segments: [
                    ButtonSegment<_HistoryFilter>(
                      value: _HistoryFilter.all,
                      label: Text('전체 (${_entries.length})'),
                    ),
                    ButtonSegment<_HistoryFilter>(
                      value: _HistoryFilter.success,
                      label: Text(
                        '성공 (${_entries.where((e) => e.isSuccess).length})',
                      ),
                    ),
                    ButtonSegment<_HistoryFilter>(
                      value: _HistoryFilter.failed,
                      label: Text(
                        '실패 (${_entries.where((e) => e.isFailure).length})',
                      ),
                    ),
                  ],
                  selected: {_filter},
                  onSelectionChanged: (selected) {
                    setState(() {
                      _filter = selected.first;
                    });
                  },
                ),
              ),
            ),
            if (_errorMessage != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(
                  _errorMessage!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ),
            Expanded(
              child: _isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : visible.isEmpty
                      ? _buildEmptyState(context)
                      : RefreshIndicator(
                          onRefresh: _loadHistory,
                          child: ListView.separated(
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                            itemCount: visible.length,
                            itemBuilder: (context, index) =>
                                _buildEntryCard(context, visible[index]),
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: 10),
                          ),
                        ),
            ),
          ],
        ),
      ),
    );
  }
}
