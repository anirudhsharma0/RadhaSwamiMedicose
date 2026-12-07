import 'package:flutter/material.dart';
import '../../../core/constants/colors.dart';
import '../../../data/services/update_service.dart';

bool _startupUpdateChecked = false;

/// Silently checks GitHub Releases on app launch and opens the update popup
/// only if a newer version is available.
Future<void> checkAndShowStartupUpdatePopup(BuildContext context) async {
  if (_startupUpdateChecked) return;
  _startupUpdateChecked = true;
  try {
    final info = await UpdateService.instance.checkForUpdate();
    if (info.hasUpdate && context.mounted) {
      await showAppUpdateDialog(context, initialInfo: info);
    }
  } catch (_) {
    // Silent ignore when offline or GitHub unreachable on startup
  }
}

/// Opens a cross-platform (Windows & Android) App Update check & download dialog.
Future<void> showAppUpdateDialog(BuildContext context, {AppUpdateInfo? initialInfo}) async {
  showDialog(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => _AppUpdateDialog(initialInfo: initialInfo),
  );
}

class _AppUpdateDialog extends StatefulWidget {
  final AppUpdateInfo? initialInfo;
  const _AppUpdateDialog({this.initialInfo});

  @override
  State<_AppUpdateDialog> createState() => _AppUpdateDialogState();
}

class _AppUpdateDialogState extends State<_AppUpdateDialog> {
  late bool _checking;
  bool _downloading = false;
  double _progress = 0.0;
  String? _error;
  AppUpdateInfo? _info;

  @override
  void initState() {
    super.initState();
    if (widget.initialInfo != null) {
      _info = widget.initialInfo;
      _checking = false;
    } else {
      _checking = true;
      _check();
    }
  }

  Future<void> _check() async {
    setState(() {
      _checking = true;
      _error = null;
    });
    try {
      final info = await UpdateService.instance.checkForUpdate();
      if (!mounted) return;
      setState(() {
        _info = info;
        _checking = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _checking = false;
      });
    }
  }

  Future<void> _startDownload() async {
    if (_info == null) return;
    setState(() {
      _downloading = true;
      _progress = 0.0;
      _error = null;
    });
    try {
      await UpdateService.instance.downloadAndInstall(
        _info!,
        onProgress: (p) {
          if (mounted) setState(() => _progress = p);
        },
      );
      if (mounted) {
        setState(() => _downloading = false);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _error = 'Update failed: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(Icons.system_update_rounded, color: AppColors.primary),
          ),
          const SizedBox(width: 12),
          const Expanded(
            child: Text(
              'Software Update',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
            ),
          ),
          if (!_downloading)
            IconButton(
              icon: const Icon(Icons.close),
              onPressed: () => Navigator.pop(context),
            ),
        ],
      ),
      content: SizedBox(
        width: 420,
        child: _checking
            ? const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(),
                    SizedBox(height: 16),
                    Text('Checking for latest version on GitHub...'),
                  ],
                ),
              )
            : _error != null
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Update check nahi ho paya:',
                        style: TextStyle(fontWeight: FontWeight.bold, color: AppColors.error),
                      ),
                      const SizedBox(height: 6),
                      Text(_error!, style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
                    ],
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text('Current: v${_info!.currentVersion}', style: const TextStyle(fontSize: 13, color: AppColors.textSecondary)),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: (_info!.hasUpdate ? AppColors.success : AppColors.primary).withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(
                              _info!.hasUpdate ? 'New: v${_info!.latestVersion}' : 'Up to Date (v${_info!.latestVersion})',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color: _info!.hasUpdate ? AppColors.success : AppColors.primary,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      if (_info!.hasUpdate) ...[
                        const Text("What's New:", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                        const SizedBox(height: 6),
                        Container(
                          width: double.infinity,
                          constraints: const BoxConstraints(maxHeight: 160),
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: AppColors.background,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: AppColors.border),
                          ),
                          child: SingleChildScrollView(
                            child: Text(_info!.releaseNotes, style: const TextStyle(fontSize: 12)),
                          ),
                        ),
                      ] else
                        const Text(
                          'Aapka software bilkul latest version par hai. Koi naya update abhi available nahi hai.',
                          style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
                        ),
                      if (_downloading) ...[
                        const SizedBox(height: 16),
                        LinearProgressIndicator(value: _progress > 0 ? _progress : null),
                        const SizedBox(height: 6),
                        Text(
                          'Downloading update... ${(_progress * 100).toStringAsFixed(0)}%',
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                        ),
                      ],
                    ],
                  ),
      ),
      actions: [
        if (!_checking && !_downloading)
          TextButton(
            onPressed: _check,
            child: const Text('Recheck'),
          ),
        if (!_checking && !_downloading && _info != null && _info!.hasUpdate && _info!.downloadUrl != null)
          ElevatedButton.icon(
            onPressed: _startDownload,
            icon: const Icon(Icons.download_rounded, size: 18),
            label: const Text('Download & Update Now'),
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.success),
          ),
        if (!_downloading)
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
      ],
    );
  }
}

