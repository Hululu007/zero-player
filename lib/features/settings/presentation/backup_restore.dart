import 'package:flutter/material.dart';
import '../../../app/app_services.dart';
import '../../../app/widgets.dart';
import '../../supervision/presentation/adult_access_dialog.dart';
import '../../supervision/presentation/sensitive_action.dart';
import '../data/backup_service.dart';

Future<void> confirmBackupRestore(
  BuildContext context,
  AppServices services,
  BackupPreview preview,
) async {
  final selected = await _chooseRestore(context, preview);
  if (selected == null || !context.mounted) return;
  if (preview.disablesAdultFilter &&
      !await verifyAdultFilterAccess(
        context,
        services.installationAccess,
        restoringBackup: true,
      )) {
    return;
  }
  if (!context.mounted) return;
  if (!await runSensitive(
    context,
    services.supervision,
    SensitiveOperation.restore,
    () => services.restoreBackup(selected),
  )) {
    return;
  }
  if (context.mounted) {
    message(
      context,
      selected.includesModels ? '备份已恢复。请到「模型服务」重新绑定密钥并选择用途。' : '备份已恢复',
    );
  }
}

Future<BackupPreview?> _chooseRestore(
  BuildContext context,
  BackupPreview preview,
) async {
  final summary =
      '${preview.sourceCount} 个来源、${preview.historyCount} 条观看记录。'
      '确认替换当前设置、源和历史？损坏的数据会回滚。';
  if (!preview.includesModels) {
    return await confirm(context, '恢复备份', summary) ? preview : null;
  }
  return showDialog<BackupPreview>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: const Text('恢复备份'),
      scrollable: true,
      content: Text(
        '$summary\n\n备份中有模型设置，不含密钥。替换模型会清除本机模型密钥，'
        '需要重新绑定密钥并选择用途。保留本机模型仍会恢复其他数据。',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialog),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(dialog, preview),
          child: const Text('替换模型并恢复'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialog, preview.withoutModels()),
          child: const Text('保留本机模型并恢复'),
        ),
      ],
    ),
  );
}
