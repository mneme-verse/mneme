import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/download_error_formatter.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/resource_types.dart';

void main() {
  test('isNetworkDownloadError detects connectivity and DNS errors', () {
    expect(
      isNetworkDownloadError(
        http.ClientException(
          "SocketException: Failed host lookup: 'huggingface.co' "
          '(OS Error: No address associated with hostname, errno = 7)',
          Uri.parse('https://huggingface.co/model.gguf'),
        ),
      ),
      isTrue,
    );
    expect(
      isNetworkDownloadError(const SocketException('Connection reset')),
      isTrue,
    );
    expect(isNetworkDownloadError(const TlsException('handshake')), isTrue);
    expect(
      isNetworkDownloadError(const HandshakeException('cert')),
      isTrue,
    );
    expect(isNetworkDownloadError('DNS failure'), isTrue);
    expect(isNetworkDownloadError('broken pipe'), isTrue);
    expect(isNetworkDownloadError('TypeError: Failed to fetch'), isTrue);
    expect(isNetworkDownloadError('Load failed'), isTrue);
    expect(isNetworkDownloadError('download failed'), isFalse);
    expect(isNetworkDownloadError('offline'), isTrue);
    expect(isNetworkDownloadError('network unreachable'), isTrue);
    expect(isNetworkDownloadError(StateError('boom')), isFalse);
    expect(isNetworkDownloadError(null), isFalse);
  });

  test(
    'classifyDownloadError handles typed IO, server, and storage errors',
    () {
      expect(
        classifyDownloadError(http.ClientException('Request timed out')),
        DownloadErrorKind.timeout,
      );
      expect(
        classifyDownloadError(const HttpException('Unexpected status 503')),
        DownloadErrorKind.server,
      );
      expect(
        classifyDownloadError(const HashMismatchException('id', 'deadbeef')),
        DownloadErrorKind.integrity,
      );
      expect(
        classifyDownloadError(const CorpusManifestException('invalid json')),
        DownloadErrorKind.server,
      );
      expect(
        classifyDownloadError(
          const CorpusManifestException('Connection timed out'),
        ),
        DownloadErrorKind.timeout,
      );
      expect(
        classifyDownloadError(
          const FileSystemException(
            'write failed',
            '/tmp/model',
            OSError('No space left on device', 28),
          ),
        ),
        DownloadErrorKind.storage,
      );
      expect(
        classifyDownloadError(
          const FileSystemException(
            'write failed',
            '/tmp/model',
            OSError('not enough space', 112),
          ),
        ),
        DownloadErrorKind.storage,
      );
      expect(
        classifyDownloadError(const FileSystemException('ENOSPC on disk')),
        DownloadErrorKind.storage,
      );
      expect(
        classifyDownloadError(
          const FileSystemException(
            'Permission denied',
            '/tmp/model',
            OSError('Permission denied', 13),
          ),
        ),
        DownloadErrorKind.unknown,
      );
      // HTTP status must take precedence over "Failed to fetch".
      expect(
        classifyDownloadError(
          'Failed to fetch https://example.com/model.bin (HTTP 502)',
        ),
        DownloadErrorKind.server,
      );
      expect(
        classifyDownloadError('Unexpected status 404 for https://example.com'),
        DownloadErrorKind.server,
      );
      expect(
        classifyDownloadError('Server refused range resume'),
        DownloadErrorKind.server,
      );
      expect(
        classifyDownloadError('QuotaExceededError: storage full'),
        DownloadErrorKind.storage,
      );
      expect(
        classifyDownloadError('MNEME_HASH_MISMATCH:abcd'),
        DownloadErrorKind.integrity,
      );
    },
  );

  test('formatDownloadError returns friendly localized strings', () async {
    final en = await AppLocalizations.delegate.load(const Locale('en'));
    final ru = await AppLocalizations.delegate.load(const Locale('ru'));

    final dnsError = http.ClientException(
      "SocketException: Failed host lookup: 'huggingface.co' "
      '(OS Error: No address associated with hostname, errno = 7)',
      Uri.parse(
        'https://huggingface.co/handy-computer/gigaam-v4-e2e-rnnt-gguf/'
        'resolve/442d9ac7b0e71f6db48ad8021600a51bf48509c8/'
        'gigaam-v4-e2e-rnnt-Q8_0.gguf',
      ),
    );

    expect(formatDownloadError(en, dnsError), en.onboardingErrorOffline);
    expect(formatDownloadError(ru, dnsError), ru.onboardingErrorOffline);
    expect(formatDownloadError(ru, dnsError), isNot(contains('huggingface')));
    expect(
      formatDownloadError(ru, dnsError),
      isNot(contains('SocketException')),
    );

    expect(
      formatDownloadError(en, const InstallCanceledException('x')),
      en.onboardingErrorCanceled,
    );
    expect(
      formatDownloadError(en, Exception('request canceled')),
      en.onboardingErrorCanceled,
    );
    expect(
      formatDownloadError(en, TimeoutException('timed out')),
      en.onboardingErrorTimeout,
    );
    expect(
      formatDownloadError(en, Exception('timed out waiting for server')),
      en.onboardingErrorTimeout,
    );
    expect(
      formatDownloadError(en, Exception('SHA-256 mismatch')),
      en.onboardingErrorChecksum,
    );
    expect(
      formatDownloadError(en, const HttpException('502')),
      en.downloadErrorServer,
    );
    expect(
      formatDownloadError(ru, const HttpException('502')),
      ru.downloadErrorServer,
    );
    expect(
      formatDownloadError(en, const FileSystemException('disk full')),
      en.downloadErrorStorage,
    );
    expect(
      formatDownloadError(ru, const FileSystemException('disk full')),
      ru.downloadErrorStorage,
    );
    expect(
      formatDownloadError(en, Exception('Failed to fetch')),
      en.onboardingErrorOffline,
    );
    expect(
      formatDownloadError(en, StateError('boom')),
      en.onboardingErrorGeneric,
    );

    expect(formatKnownDownloadError(en, StateError('boom')), isNull);
    expect(
      formatKnownDownloadError(en, const SocketException('down')),
      en.onboardingErrorOffline,
    );
  });

  test('downloadErrorIcon returns contextual icons for every kind', () {
    expect(
      downloadErrorIcon(const SocketException('down')),
      Icons.wifi_off_outlined,
    );
    expect(
      downloadErrorIcon(TimeoutException('slow')),
      Icons.timer_off_outlined,
    );
    expect(
      downloadErrorIcon(const HttpException('500')),
      Icons.cloud_off_outlined,
    );
    expect(
      downloadErrorIcon(const FileSystemException('disk full')),
      Icons.sd_storage_outlined,
    );
    expect(
      downloadErrorIcon(const InstallCanceledException('x')),
      Icons.error_outline,
    );
    expect(
      downloadErrorIcon(const HashMismatchException('m', '00')),
      Icons.error_outline,
    );
    expect(downloadErrorIcon(StateError('boom')), Icons.error_outline);
  });
}
