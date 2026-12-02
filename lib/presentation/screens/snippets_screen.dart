import 'package:flutter/material.dart';
import 'package:netcatty_mobile/presentation/localization/localized_widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../application/session_controller.dart';
import '../../application/settings_controller.dart';
import '../../application/vault_controller.dart';
import '../../domain/models/host.dart';
import '../../domain/models/settings.dart';
import '../widgets/empty_state.dart';

class SnippetsScreen extends ConsumerWidget {
  const SnippetsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final vault = ref.watch(vaultControllerProvider).data;
    final snippets = vault?.snippets ?? const <CommandSnippet>[];
    final snippetsFontSize = ref.watch(
      settingsControllerProvider.select((s) => s.snippetsFontSize),
    );
    final snippetsCompactness = ref.watch(
      settingsControllerProvider.select((s) => s.snippetsCompactness),
    );
    final snippetsViewMode = ref.watch(
      settingsControllerProvider.select((s) => s.snippetsViewMode),
    );
    final scale = compactnessScale(snippetsCompactness);
    final density = switch (snippetsCompactness) {
      'compact' => const VisualDensity(horizontal: -2, vertical: -4),
      'comfortable' => const VisualDensity(horizontal: 1, vertical: 2),
      _ => VisualDensity.standard,
    };
    final listTileTheme = switch (snippetsCompactness) {
      'compact' => const ListTileThemeData(
          dense: true,
          minTileHeight: 34,
          minVerticalPadding: 1,
          visualDensity: VisualDensity(horizontal: -2, vertical: -4),
        ),
      'comfortable' => const ListTileThemeData(
          dense: false,
          minVerticalPadding: 12,
          visualDensity: VisualDensity(horizontal: 1, vertical: 2),
        ),
      _ => const ListTileThemeData(
          dense: false,
          minVerticalPadding: 6,
          visualDensity: VisualDensity.standard,
        ),
    };
    final media = MediaQuery.of(context);
    return MediaQuery(
      data: media.copyWith(
        textScaler: TextScaler.linear(snippetsFontSize / 14.0),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(
          visualDensity: density,
          listTileTheme: listTileTheme,
        ),
        child: SafeArea(
          child: Scaffold(
            appBar: AppBar(
              title: const LText('命令片段'),
              actions: [
                IconButton(
                  onPressed: () => _edit(context, ref),
                  icon: const Icon(Icons.add),
                ),
              ],
            ),
            body: snippets.isEmpty
                ? EmptyState(
                    icon: Icons.code,
                    title: '还没有命令片段',
                    subtitle: '保存常用命令，一次点击即可发送到当前终端。',
                    action: FilledButton.icon(
                      onPressed: () => _edit(context, ref),
                      icon: const Icon(Icons.add),
                      label: const LText('新建片段'),
                    ),
                  )
                : snippetsViewMode == 'compactGrid'
                    ? GridView.builder(
                        padding: EdgeInsets.all(8 * scale),
                        gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent:
                              (108 + (snippetsFontSize - 14) * 4)
                                  .clamp(84.0, 150.0),
                          mainAxisSpacing: 6 * scale,
                          crossAxisSpacing: 6 * scale,
                          childAspectRatio: switch (snippetsCompactness) {
                            'compact' => 2.4,
                            'comfortable' => 1.65,
                            _ => 2.05,
                          },
                        ),
                        itemCount: snippets.length,
                        itemBuilder: (_, index) {
                          final snippet = snippets[index];
                          return Card(
                            margin: EdgeInsets.zero,
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              onTap: () => _runSnippet(context, ref, snippet),
                              onLongPress: () =>
                                  _showSnippetActions(context, ref, snippet),
                              child: Padding(
                                padding: EdgeInsets.symmetric(
                                  horizontal: 8 * scale,
                                  vertical: 4 * scale,
                                ),
                                child: Center(
                                  child: LText(
                                    snippet.label,
                                    textAlign: TextAlign.center,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      )
                    : snippetsViewMode == 'list'
                        ? ListView.separated(
                            padding: EdgeInsets.symmetric(
                              vertical: 2 * scale,
                              horizontal: 6 * scale,
                            ),
                            itemCount: snippets.length,
                            separatorBuilder: (_, __) =>
                                const Divider(height: 1),
                            itemBuilder: (_, index) {
                              final snippet = snippets[index];
                              return ListTile(
                                dense: snippetsCompactness == 'compact',
                                minTileHeight: 0,
                                minVerticalPadding: switch (
                                    snippetsCompactness) {
                                  'compact' => 1.0,
                                  'comfortable' => 10.0,
                                  _ => 5.0,
                                },
                                visualDensity: density,
                                contentPadding: EdgeInsets.symmetric(
                                  horizontal: 8 * scale,
                                  vertical: 0,
                                ),
                                title: LText(
                                  snippet.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: LText(
                                  snippet.command,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontFamily: 'monospace',
                                    fontSize:
                                        (snippetsFontSize - 2).clamp(8.0, 20.0),
                                  ),
                                ),
                                onTap: () => _runSnippet(context, ref, snippet),
                                onLongPress: () =>
                                    _showSnippetActions(context, ref, snippet),
                                trailing: _snippetMenu(
                                  context,
                                  ref,
                                  snippet,
                                  iconSize: 18,
                                ),
                              );
                            },
                          )
                        : ListView.separated(
                            padding: EdgeInsets.all(10 * scale),
                            itemCount: snippets.length,
                            separatorBuilder: (_, __) =>
                                SizedBox(height: 6 * scale),
                            itemBuilder: (_, index) {
                              final snippet = snippets[index];
                              return Card(
                                margin: EdgeInsets.zero,
                                child: ListTile(
                                  minTileHeight: 0,
                                  minVerticalPadding: 6 * scale,
                                  leading: const Icon(Icons.code),
                                  title: LText(snippet.label),
                                  subtitle: LText(
                                    snippet.command,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontFamily: 'monospace',
                                      fontSize: snippetsFontSize,
                                    ),
                                  ),
                                  onTap: () =>
                                      _runSnippet(context, ref, snippet),
                                  trailing: _snippetMenu(context, ref, snippet),
                                ),
                              );
                            },
                          ),
          ),
        ),
      ),
    );
  }

  void _runSnippet(
    BuildContext context,
    WidgetRef ref,
    CommandSnippet snippet,
  ) {
    final active = ref.read(sessionControllerProvider).active;
    if (active == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: LText('请先建立终端会话')),
      );
      return;
    }
    ref
        .read(sessionControllerProvider.notifier)
        .send(snippet.command, enter: snippet.autoRun);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: LText('已发送到 ${active.host.label}')),
    );
  }

  Widget _snippetMenu(
    BuildContext context,
    WidgetRef ref,
    CommandSnippet snippet, {
    double? iconSize,
  }) =>
      PopupMenuButton<_SnippetAction>(
        key: ValueKey('snippet-actions-${snippet.id}'),
        tooltip: localized('片段操作'),
        padding: EdgeInsets.zero,
        icon: Icon(Icons.more_vert, size: iconSize),
        onSelected: (action) async {
          switch (action) {
            case _SnippetAction.edit:
              await _edit(context, ref, snippet);
              break;
            case _SnippetAction.delete:
              await _delete(context, ref, snippet);
              break;
          }
        },
        itemBuilder: (context) => [
          const PopupMenuItem(
            value: _SnippetAction.edit,
            child: Row(
              children: [
                Icon(Icons.edit_outlined),
                SizedBox(width: 12),
                LText('编辑'),
              ],
            ),
          ),
          PopupMenuItem(
            key: ValueKey('delete-snippet-${snippet.id}'),
            value: _SnippetAction.delete,
            child: Row(
              children: [
                Icon(
                  Icons.delete_outline,
                  color: Theme.of(context).colorScheme.error,
                ),
                const SizedBox(width: 12),
                LText(
                  '删除',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ),
          ),
        ],
      );

  Future<void> _showSnippetActions(
    BuildContext context,
    WidgetRef ref,
    CommandSnippet snippet,
  ) async {
    final action = await showModalBottomSheet<_SnippetAction>(
      context: context,
      useSafeArea: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: LText(
                snippet.label,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: LText(
                snippet.command,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              ),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const LText('编辑'),
              onTap: () => Navigator.pop(sheetContext, _SnippetAction.edit),
            ),
            ListTile(
              leading: Icon(
                Icons.delete_outline,
                color: Theme.of(sheetContext).colorScheme.error,
              ),
              title: LText(
                '删除',
                style: TextStyle(
                  color: Theme.of(sheetContext).colorScheme.error,
                ),
              ),
              onTap: () => Navigator.pop(sheetContext, _SnippetAction.delete),
            ),
          ],
        ),
      ),
    );
    if (!context.mounted || action == null) return;
    switch (action) {
      case _SnippetAction.edit:
        await _edit(context, ref, snippet);
        break;
      case _SnippetAction.delete:
        await _delete(context, ref, snippet);
        break;
    }
  }

  Future<void> _edit(
    BuildContext context,
    WidgetRef ref, [
    CommandSnippet? snippet,
  ]) async {
    final label = TextEditingController(text: snippet?.label);
    final command = TextEditingController(text: snippet?.command);
    var autoRun = snippet?.autoRun ?? true;
    final result = await showModalBottomSheet<CommandSnippet>(
      context: context,
      isScrollControlled: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => Padding(
          padding: EdgeInsets.fromLTRB(
            16,
            20,
            16,
            MediaQuery.viewInsetsOf(context).bottom + 20,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              LText(
                snippet == null ? '新建命令片段' : '编辑命令片段',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 16),
              TextField(
                controller: label,
                decoration: LInputDecoration(labelText: '名称'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: command,
                minLines: 4,
                maxLines: 10,
                style: const TextStyle(fontFamily: 'monospace'),
                decoration: LInputDecoration(labelText: '命令'),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const LText('发送后立即执行'),
                value: autoRun,
                onChanged: (value) => setState(() => autoRun = value),
              ),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () {
                    if (label.text.trim().isEmpty ||
                        command.text.trim().isEmpty) {
                      return;
                    }
                    Navigator.pop(
                      context,
                      CommandSnippet({
                        ...?snippet?.data,
                        'id': snippet?.id ?? const Uuid().v4(),
                        'label': label.text.trim(),
                        'command': command.text,
                        'noAutoRun': !autoRun,
                        'kind': 'snippet',
                      }),
                    );
                  },
                  child: const LText('保存'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (result == null) return;
    await ref.read(vaultControllerProvider.notifier).upsertSnippet(result);
  }

  Future<void> _delete(
    BuildContext context,
    WidgetRef ref,
    CommandSnippet snippet,
  ) async {
    final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            icon: Icon(
              Icons.delete_outline,
              color: Theme.of(context).colorScheme.error,
            ),
            title: const LText('删除命令片段？'),
            content: LText(
              '将删除“${snippet.label}”，此操作可通过云同步传播到其他设备。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const LText('取消'),
              ),
              FilledButton(
                key: const ValueKey('confirm-delete-snippet'),
                onPressed: () => Navigator.pop(context, true),
                style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.error,
                  foregroundColor: Theme.of(context).colorScheme.onError,
                ),
                child: const LText('删除'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed) return;
    final controller = ref.read(vaultControllerProvider.notifier);
    await controller.deleteSnippet(snippet.id);
  }
}

enum _SnippetAction { edit, delete }
