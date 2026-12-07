import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:path_provider/path_provider.dart';

class AppUpdateInfo {
  final String latestVersion;
  final String currentVersion;
  final String releaseNotes;
  final String releaseUrl;
  final String? downloadUrl;
  final String? assetName;
  final int assetSizeBytes;
  final bool hasUpdate;

  AppUpdateInfo({
    required this.latestVersion,
    required this.currentVersion,
    required this.releaseNotes,
    required this.releaseUrl,
    required this.downloadUrl,
    required this.assetName,
    required this.assetSizeBytes,
    required this.hasUpdate,
  });
}

class UpdateService {
  static final UpdateService instance = UpdateService._init();
  UpdateService._init();

  static const String currentVersion = '6.3.0';
  static const String githubRepo = 'anirudhsharma0/RadhaSwamiMedicose';
  static const MethodChannel _androidChannel = MethodChannel('com.medical.store/updater');

  /// Compare semantic versions (e.g. "6.2.0" > "6.1.0"). Returns >0 if a > b.
  static int compareVersions(String a, String b) {
    final cleanA = a.replaceAll(RegExp(r'[^0-9.]'), '');
    final cleanB = b.replaceAll(RegExp(r'[^0-9.]'), '');
    final partsA = cleanA.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final partsB = cleanB.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final maxLen = partsA.length > partsB.length ? partsA.length : partsB.length;
    for (int i = 0; i < maxLen; i++) {
      final va = i < partsA.length ? partsA[i] : 0;
      final vb = i < partsB.length ? partsB[i] : 0;
      if (va != vb) return va.compareTo(vb);
    }
    return 0;
  }

  static bool _isTrustedGithubHost(String host) {
    final lower = host.toLowerCase();
    return lower == 'github.com' ||
        lower.endsWith('.github.com') ||
        lower.endsWith('.githubusercontent.com');
  }

  static bool _isSslCertError(Object error) {
    if (error is TlsException) return true;
    final msg = error.toString();
    return msg.contains('HandshakeException') ||
        msg.contains('CERTIFICATE_VERIFY_FAILED');
  }

  http.Client _createClient({bool allowGithubSslFallback = false}) {
    if (!allowGithubSslFallback || kIsWeb) {
      return http.Client();
    }
    final ioHttpClient = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..badCertificateCallback = (X509Certificate cert, String host, int port) {
        return _isTrustedGithubHost(host);
      };
    return IOClient(ioHttpClient);
  }

  Future<http.Response> _getWithSslFallback(
    Uri url,
    Map<String, String> headers,
  ) async {
    final strictClient = _createClient();
    try {
      return await strictClient
          .get(url, headers: headers)
          .timeout(const Duration(seconds: 12));
    } catch (e) {
      if (!_isSslCertError(e)) rethrow;
      // Fallback for Windows machines with outdated root CAs or AV HTTPS scanning
      final fallbackClient = _createClient(allowGithubSslFallback: true);
      try {
        return await fallbackClient
            .get(url, headers: headers)
            .timeout(const Duration(seconds: 12));
      } finally {
        fallbackClient.close();
      }
    } finally {
      strictClient.close();
    }
  }

  /// Fetch latest GitHub Release for RadhaSwamiMedicose.
  Future<AppUpdateInfo> checkForUpdate() async {
    final url = Uri.parse('https://api.github.com/repos/$githubRepo/releases/latest');
    final res = await _getWithSslFallback(
      url,
      {
        'Accept': 'application/vnd.github+json',
        'User-Agent': 'WisdomPharma-Updater',
      },
    );

    if (res.statusCode == 404) {
      return AppUpdateInfo(
        latestVersion: currentVersion,
        currentVersion: currentVersion,
        releaseNotes: 'Abhi tak GitHub par koi release publish nahi hui hai.',
        releaseUrl: 'https://github.com/$githubRepo/releases',
        downloadUrl: null,
        assetName: null,
        assetSizeBytes: 0,
        hasUpdate: false,
      );
    }

    if (res.statusCode != 200) {
      throw Exception('GitHub API error (${res.statusCode})');
    }

    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final rawTag = (data['tag_name'] ?? currentVersion).toString().trim();
    final latestVersion = rawTag.startsWith('v') || rawTag.startsWith('V')
        ? rawTag.substring(1)
        : rawTag;
    final notes = (data['body'] ?? '').toString().trim();
    final htmlUrl = (data['html_url'] ?? 'https://github.com/$githubRepo/releases').toString();
    final assets = (data['assets'] as List?) ?? [];

    String? downloadUrl;
    String? assetName;
    int assetSize = 0;

    final targetExt = !kIsWeb && Platform.isWindows
        ? '.exe'
        : (!kIsWeb && Platform.isAndroid ? '.apk' : '');

    if (targetExt.isNotEmpty) {
      for (final rawAsset in assets) {
        final asset = rawAsset as Map<String, dynamic>;
        final name = (asset['name'] ?? '').toString();
        if (name.toLowerCase().endsWith(targetExt)) {
          downloadUrl = asset['browser_download_url']?.toString();
          assetName = name;
          assetSize = (asset['size'] as num?)?.toInt() ?? 0;
          break;
        }
      }
    }

    final hasUpdate = compareVersions(latestVersion, currentVersion) > 0;

    return AppUpdateInfo(
      latestVersion: latestVersion,
      currentVersion: currentVersion,
      releaseNotes: notes.isEmpty ? 'Bug fixes and performance improvements.' : notes,
      releaseUrl: htmlUrl,
      downloadUrl: downloadUrl,
      assetName: assetName,
      assetSizeBytes: assetSize,
      hasUpdate: hasUpdate,
    );
  }

  /// Download the platform installer (.exe or .apk) and launch it.
  Future<void> downloadAndInstall(
    AppUpdateInfo info, {
    required void Function(double progress) onProgress,
  }) async {
    final downloadUrl = info.downloadUrl;
    if (downloadUrl == null || downloadUrl.isEmpty) {
      throw Exception('Is release me ${Platform.isWindows ? ".exe" : ".apk"} file attach nahi hai.');
    }

    final dir = await getTemporaryDirectory();
    final fileName = info.assetName ?? (Platform.isWindows ? 'RadhaSwamiMedicose_Update.exe' : 'RadhaSwamiMedicose_Update.apk');
    final filePath = '${dir.path}${Platform.pathSeparator}$fileName';
    final outFile = File(filePath);
    if (await outFile.exists()) {
      await outFile.delete();
    }

    await _downloadFileWithSslFallback(
      downloadUrl,
      outFile,
      info.assetSizeBytes,
      onProgress,
    );

    if (Platform.isWindows) {
      await Process.start(filePath, ['/SILENT'], mode: ProcessStartMode.detached);
      exit(0);
    } else if (Platform.isAndroid) {
      await _androidChannel.invokeMethod('installApk', {'filePath': filePath});
    } else {
      throw UnsupportedError('Auto-install is supported on Windows and Android.');
    }
  }

  Future<void> _downloadFileWithSslFallback(
    String downloadUrl,
    File outFile,
    int fallbackTotalBytes,
    void Function(double progress) onProgress,
  ) async {
    Future<void> runDownload(bool allowFallback) async {
      final client = _createClient(allowGithubSslFallback: allowFallback);
      try {
        final request = http.Request('GET', Uri.parse(downloadUrl));
        final response = await client.send(request);
        if (response.statusCode != 200) {
          throw Exception('Download failed (HTTP ${response.statusCode})');
        }

        final totalBytes = response.contentLength ?? fallbackTotalBytes;
        int received = 0;
        final sink = outFile.openWrite();
        try {
          await for (final chunk in response.stream) {
            sink.add(chunk);
            received += chunk.length;
            if (totalBytes > 0) {
              onProgress((received / totalBytes).clamp(0.0, 1.0));
            }
          }
          await sink.flush();
        } finally {
          await sink.close();
        }
        onProgress(1.0);
      } finally {
        client.close();
      }
    }

    try {
      await runDownload(false);
    } catch (e) {
      if (!_isSslCertError(e)) rethrow;
      if (await outFile.exists()) {
        await outFile.delete();
      }
      await runDownload(true);
    }
  }
}

