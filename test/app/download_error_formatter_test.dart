import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mneme/app/download_error_formatter.dart';
import 'package:mneme/l10n/gen/app_localizations.dart';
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
      formatDownloadError(en, Exception('Failed to fetch')),
      en.onboardingErrorOffline,
    );
    expect(
      formatDownloadError(en, StateError('boom')),
      en.onboardingErrorGeneric,
    );
  });
}
