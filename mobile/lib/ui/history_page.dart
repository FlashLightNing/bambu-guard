import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../models/inspection_record.dart';
import '../services/app_controller.dart';
import 'theme.dart';

class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key, required this.controller});

  final AppController controller;

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  bool _onlyIssues = false;

  Future<void> _confirmClear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: const Text('清空巡检历史？'),
        content: const Text('将删除所有本地巡检记录和历史抓拍图片。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await widget.controller.clearHistory();
    }
  }

  void _openDetail(InspectionRecord item) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: AppColors.surface,
        insetPadding: const EdgeInsets.all(16),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: AppColors.border),
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      StatusPill(
                        label: item.statusLabel,
                        color: statusColor(item.status),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        item.timeStr,
                        style: const TextStyle(
                          color: AppColors.muted,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (item.imagePath.isNotEmpty && File(item.imagePath).existsSync())
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Image.file(
                    File(item.imagePath),
                    fit: BoxFit.contain,
                  ),
                )
              else if (item.imageUrl.isNotEmpty)
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Image.network(
                    item.imageUrl,
                    headers: widget.controller.remoteAuthHeaders,
                    fit: BoxFit.contain,
                  ),
                ),
              const SizedBox(height: 12),
              Text(
                item.reason,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '模型：${item.provider} / ${item.model}\n'
                '置信度：${(item.confidence * 100).round()}% · 耗时：${item.latencyMs}ms\n'
                '打印进度：${item.mcPercent}%（第 ${item.layerNum} 层）\n'
                '触发方式：${item.trigger == 'auto' ? '自动定时' : '手动检测'}'
                '${item.actionTaken.isNotEmpty ? '\n执行动作：${item.actionTaken}' : ''}',
                style: const TextStyle(
                  color: AppColors.muted,
                  fontSize: 13,
                  height: 1.5,
                ),
              ),
              if (item.imagePath.isNotEmpty &&
                  File(item.imagePath).existsSync()) ...[
                const SizedBox(height: 14),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.tonalIcon(
                    onPressed: () {
                      SharePlus.instance.share(
                        ShareParams(
                          files: [XFile(item.imagePath)],
                          text:
                              'BambuGuard ${item.statusLabel} (${item.timeStr}): ${item.reason}',
                        ),
                      );
                    },
                    icon: const Icon(Icons.ios_share, size: 16),
                    label: const Text('分享 / 保存图片'),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final all = widget.controller.history;
        final items = _onlyIssues
            ? all.where((e) => e.status != 'ok').toList()
            : all;

        return Scaffold(
          appBar: AppBar(
            title: Text(
              widget.controller.isUsingRemote ? 'AI 巡检历史（远程）' : 'AI 巡检历史',
            ),
            actions: [
              if (all.isNotEmpty && !widget.controller.isUsingRemote)
                IconButton(
                  tooltip: '清空记录',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: _confirmClear,
                ),
            ],
          ),
          body: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
                child: Row(
                  children: [
                    FilterChip(
                      label: Text('全部 (${all.length})'),
                      selected: !_onlyIssues,
                      onSelected: (_) => setState(() => _onlyIssues = false),
                    ),
                    const SizedBox(width: 8),
                    FilterChip(
                      label: Text(
                        '仅异常/预警 (${all.where((e) => e.status != 'ok').length})',
                      ),
                      selected: _onlyIssues,
                      onSelected: (_) => setState(() => _onlyIssues = true),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: items.isEmpty
                    ? const Center(
                        child: Text(
                          '暂无符合条件的巡检记录',
                          style: TextStyle(color: AppColors.muted),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
                        itemCount: items.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 10),
                        itemBuilder: (context, index) {
                          final item = items[index];
                          final hasImg = item.imagePath.isNotEmpty &&
                              File(item.imagePath).existsSync();
                          return InkWell(
                            onTap: () => _openDetail(item),
                            borderRadius: BorderRadius.circular(14),
                            child: Card(
                              child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(8),
                                      child: Container(
                                        width: 86,
                                        height: 54,
                                        color: AppColors.surface2,
                                        child: hasImg
                                            ? Image.file(
                                                File(item.imagePath),
                                                fit: BoxFit.cover,
                                              )
                                            : (item.imageUrl.isNotEmpty
                                                ? Image.network(
                                                    item.imageUrl,
                                                    headers: widget.controller
                                                        .remoteAuthHeaders,
                                                    fit: BoxFit.cover,
                                                    errorBuilder: (_, _, _) =>
                                                        const Icon(
                                                      Icons.broken_image_outlined,
                                                      color: AppColors.muted,
                                                      size: 20,
                                                    ),
                                                  )
                                                : const Icon(
                                                    Icons.image_not_supported,
                                                    color: AppColors.muted,
                                                    size: 20,
                                                  )),
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Row(
                                            children: [
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 7,
                                                  vertical: 2,
                                                ),
                                                decoration: BoxDecoration(
                                                  color:
                                                      statusColor(item.status)
                                                          .withValues(
                                                              alpha: 0.16),
                                                  borderRadius:
                                                      BorderRadius.circular(6),
                                                ),
                                                child: Text(
                                                  item.statusLabel,
                                                  style: TextStyle(
                                                    color: statusColor(
                                                        item.status),
                                                    fontSize: 11,
                                                    fontWeight: FontWeight.w700,
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 6),
                                              Text(
                                                '${item.timeStr} · ${item.trigger == 'auto' ? '自动' : '手动'}',
                                                style: const TextStyle(
                                                  fontSize: 11,
                                                  color: AppColors.muted,
                                                ),
                                              ),
                                              const Spacer(),
                                              Text(
                                                '${(item.confidence * 100).round()}%',
                                                style: const TextStyle(
                                                  fontSize: 11,
                                                  color: AppColors.muted,
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 5),
                                          Text(
                                            item.reason,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(fontSize: 13),
                                          ),
                                          if (item.actionTaken.isNotEmpty) ...[
                                            const SizedBox(height: 4),
                                            Text(
                                              item.actionTaken,
                                              style: const TextStyle(
                                                fontSize: 11,
                                                color: AppColors.warn,
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}
