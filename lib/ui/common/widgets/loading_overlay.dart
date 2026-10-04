import 'dart:async';
import 'package:flutter/material.dart';
import '../../../core/constants/colors.dart';

class AppLoadingOverlay {
  static BuildContext? _dialogContext;
  static bool _isShowing = false;
  static Timer? _autoDismissTimer;

  /// Show non-dismissible loading overlay HUD dialog
  static void show(BuildContext context, {String message = 'Processing, please wait...'}) {
    if (_isShowing) return;
    _isShowing = true;

    // Safety timeout: auto-hide after 5 seconds so it can NEVER get stuck
    _autoDismissTimer?.cancel();
    _autoDismissTimer = Timer(const Duration(seconds: 5), () {
      if (_isShowing) {
        debugPrint('AppLoadingOverlay safety timeout reached. Auto-closing overlay.');
        hide();
      }
    });

    showDialog(
      context: context,
      barrierDismissible: true,
      useRootNavigator: true,
      barrierColor: Colors.black.withValues(alpha: 0.45),
      builder: (ctx) {
        _dialogContext = ctx;
        return PopScope(
          canPop: true,
          onPopInvokedWithResult: (didPop, result) {
            if (didPop) {
              _isShowing = false;
              _dialogContext = null;
              _autoDismissTimer?.cancel();
            }
          },
          child: Dialog(
            backgroundColor: Colors.transparent,
            elevation: 0,
            child: Center(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 22),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(18),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.15),
                      blurRadius: 24,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Stack(
                      alignment: Alignment.center,
                      children: [
                        SizedBox(
                          width: 48,
                          height: 48,
                          child: CircularProgressIndicator(
                            strokeWidth: 3.5,
                            valueColor: AlwaysStoppedAnimation<Color>(AppColors.primary),
                            backgroundColor: Colors.teal.shade50,
                          ),
                        ),
                        const Icon(
                          Icons.sync_rounded,
                          size: 22,
                          color: AppColors.primary,
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    Text(
                      message,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: AppColors.slate800,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'Please wait a moment...',
                      style: TextStyle(
                        fontSize: 11,
                        color: Colors.grey,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    ).then((_) {
      _isShowing = false;
      _dialogContext = null;
      _autoDismissTimer?.cancel();
    });
  }

  /// Hide the loading overlay HUD
  static void hide([BuildContext? context]) {
    _autoDismissTimer?.cancel();
    if (_isShowing) {
      _isShowing = false;
      if (_dialogContext != null && _dialogContext!.mounted) {
        try {
          Navigator.of(_dialogContext!).pop();
        } catch (_) {}
        _dialogContext = null;
        return;
      }
      if (context != null && context.mounted) {
        try {
          final rootNav = Navigator.of(context, rootNavigator: true);
          if (rootNav.canPop()) {
            rootNav.pop();
          }
        } catch (_) {}
      }
    }
  }

  /// Wrap any async function call automatically with the sleek loading overlay
  static Future<T?> runWithLoading<T>(
    BuildContext context, {
    String message = 'Processing, please wait...',
    required Future<T> Function() task,
  }) async {
    show(context, message: message);
    try {
      final result = await task();
      return result;
    } catch (e) {
      rethrow;
    } finally {
      if (context.mounted) {
        hide(context);
      }
    }
  }
}
