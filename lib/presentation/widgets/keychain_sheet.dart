import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:netcatty_mobile/presentation/localization/localized_widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../application/vault_controller.dart';
import '../../domain/models/host.dart';
import '../../infrastructure/ssh/ssh_identity.dart';

class KeychainSheet extends ConsumerWidget {
  const KeychainSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final vault = ref.watch(vaultControllerProvider).data;
    final keys = vault?.keys ?? const <SshKeyProfile>[];
    return SafeArea(
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close),
          ),
          title: const LText('SSH 密钥'),
          actions: [
            IconButton(
              onPressed: () => _import(context, ref),
              icon: const Icon(Icons.add),
            ),
          ],
        ),
        body: keys.isEmpty
            ? Center(
                child: FilledButton.icon(
                  onPressed: () => _import(context, ref),
                  icon: const Icon(Icons.key),
                  label: const LText('导入私钥'),
                ),
              )
            : ListView.separated(
                padding: const EdgeInsets.all(12),
                itemCount: keys.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (_, index) {
                  final key = keys[index];
                  return ListTile(
                    leading: const CircleAvatar(child: Icon(Icons.key)),
                    title: LText(key.label),
                    subtitle: LText(
                      key.data['type']?.toString() ?? 'OpenSSH / PEM',
                    ),
                    trailing: IconButton(
                      onPressed: () async {
                        final confirm = await showDialog<bool>(
                              context: context,
                              builder: (dialogContext) => AlertDialog(
                                title: const LText('删除 SSH 私钥？'),
                                content: LText(
                                  '确定删除私钥「${key.label}」吗？删除后无法恢复。',
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () =>
                                        Navigator.pop(dialogContext, false),
                                    child: const LText('取消'),
                                  ),
                                  FilledButton(
                                    onPressed: () =>
                                        Navigator.pop(dialogContext, true),
                                    child: const LText('删除'),
                                  ),
                                ],
                              ),
                            ) ??
                            false;
                        if (!confirm) return;
                        final controller =
                            ref.read(vaultControllerProvider.notifier);
                        final current = await controller.ready();
                        await controller.replace(
                          current.copyWith(
                            keys: current.keys
                                .where((value) => value.id != key.id)
                                .toList(),
                          ),
                        );
                      },
                      icon: const Icon(Icons.delete_outline),
                    ),
                  );
                },
              ),
      ),
    );
  }

  Future<void> _import(BuildContext context, WidgetRef ref) async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.any,
      withData: true,
    );
    if (result == null) return;
    final file = result.files.single;
    if (file.bytes == null && file.path == null) return;
    if (file.size > 2 * 1024 * 1024) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: LText('所选私钥文件过大（超过 2 MB），已拒绝读取')));
      }
      return;
    }
    final String privateKey;
    try {
      final bytes = file.bytes ?? await File(file.path!).readAsBytes();
      privateKey = utf8.decode(bytes);
    } on Object {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: LText('无法读取所选私钥文件，请确认其为 UTF-8 文本')));
      }
      return;
    }
    if (!privateKey.contains('PRIVATE KEY')) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: LText('所选文件不是受支持的私钥')));
      }
      return;
    }
    final label = TextEditingController(text: file.name);
    final passphrase = TextEditingController();
    if (!context.mounted) return;
    final key = await showDialog<SshKeyProfile>(
      context: context,
      builder: (context) => AlertDialog(
        title: const LText('导入 SSH 私钥'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: label,
              decoration: LInputDecoration(labelText: '名称'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: passphrase,
              obscureText: true,
              decoration: LInputDecoration(labelText: '口令（可选）'),
            ),
          ],
        ),
        actions: [
          FilledButton(
            onPressed: () {
              final passphraseText = passphrase.text;
              Navigator.pop(
                context,
                SshKeyProfile({
                  'id': const Uuid().v4(),
                  'label': label.text.trim(),
                  'type': detectPrivateKeyType(privateKey) ?? 'OpenSSH / PEM',
                  'privateKey': privateKey,
                  // An empty optional field must not be persisted as '': the
                  // SSH client rejects any passphrase argument for a key that
                  // turns out to be unencrypted.
                  if (passphraseText.isNotEmpty) 'passphrase': passphraseText,
                  if (passphraseText.isNotEmpty) 'savePassphrase': true,
                  'source': 'imported',
                  'category': 'key',
                  'created': DateTime.now().millisecondsSinceEpoch,
                }),
              );
            },
            child: const LText('导入'),
          ),
        ],
      ),
    );
    if (key != null) {
      final controller = ref.read(vaultControllerProvider.notifier);
      final vault = await controller.ready();
      await controller.replace(vault.copyWith(keys: [...vault.keys, key]));
    }
  }
}
