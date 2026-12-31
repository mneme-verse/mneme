// coverage:ignore-file
import 'dart:async';
import 'dart:convert';
import 'dart:developer';

import 'package:bloc/bloc.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:mneme/app/view/app.dart';
import 'package:mneme/db/connection/flutter_connection_web.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/features/onboarding/cubit/onboarding_cubit.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/resources/shared_preferences_manifest_cache.dart';
import 'package:mneme/resources/web_config.dart';

class AppBlocObserver extends BlocObserver {
  const AppBlocObserver();

  @override
  void onChange(BlocBase<dynamic> bloc, Change<dynamic> change) {
    super.onChange(bloc, change);
    log('onChange(${bloc.runtimeType}, $change)');
  }

  @override
  void onError(BlocBase<dynamic> bloc, Object error, StackTrace stackTrace) {
    super.onError(bloc, error, stackTrace);
    log('onError(${bloc.runtimeType}, $error, $stackTrace)');
  }
}

/// Wires web runtime dependencies and boots the [App].
///
/// When `MNEME_CORPUS_BASE_URL` (Cloudflare R2) is configured at build time,
/// onboarding downloads verified corpus packs into browser Cache Storage.
/// Otherwise the app starts in demo mode backed by the bundled seed corpus.
Future<void> bootstrap() async {
  WidgetsFlutterBinding.ensureInitialized();

  FlutterError.onError = (details) {
    log(details.exceptionAsString(), stackTrace: details.stack);
  };

  Bloc.observer = const AppBlocObserver();

  final manifestUrl = resolveCorpusManifestUrl(isWeb: true);
  final demoMode = manifestUrl == null;
  final resources = ResourceRepository.web(demoMode: demoMode);
  final manifestClient = demoMode
      ? CorpusManifestClient(
          client: _DemoManifestClient(),
          manifestUrl: Uri.parse('https://demo.mneme.local/manifest.json'),
        )
      : CorpusManifestClient(
          manifestUrl: manifestUrl,
          latestUrl: resolveCorpusLatestUrl(),
          manifestCache: const SharedPreferencesManifestCache(),
        );

  runApp(
    App(
      databaseOpener: (language) => AppDatabase(
        openCorpusConnection(
          name: language,
          demoMode: demoMode,
          corpusVersion: manifestClient.activeVersion,
        ),
      ),
      corpusPreparer: (language) async {
        final pendingPackId = await findPendingCorpusPackId(
          name: language,
          demoMode: demoMode,
          corpusVersion: manifestClient.activeVersion,
        );
        if (pendingPackId == null) return;
        await resources.runExtraction(
          pendingPackId,
          (cancelToken, onProgress) => prepareCorpusDatabase(
            name: language,
            demoMode: demoMode,
            corpusVersion: manifestClient.activeVersion,
            cancelToken: cancelToken,
            onProgress: onProgress,
          ),
        );
      },
      ftsDatabaseOpener: (language) async {
        final pendingPackId = await findPendingFtsPackId(
          name: language,
          demoMode: demoMode,
          corpusVersion: manifestClient.activeVersion,
        );
        if (pendingPackId == null) {
          return openFtsConnection(
            name: language,
            demoMode: demoMode,
            corpusVersion: manifestClient.activeVersion,
          );
        }
        return resources.runExtraction(
          pendingPackId,
          (cancelToken, onProgress) => openFtsConnection(
            name: language,
            demoMode: demoMode,
            corpusVersion: manifestClient.activeVersion,
            cancelToken: cancelToken,
            onProgress: onProgress,
          ),
        );
      },
      resources: resources,
      manifestClient: manifestClient,
      speechModel: webSpeechModelResource,
    ),
  );
}

/// In-memory HTTP client serving a synthetic schema-2 manifest when no
/// Cloudflare R2 corpus base URL is configured.
class _DemoManifestClient extends http.BaseClient {
  static const _demoSha =
      '0000000000000000000000000000000000000000000000000000000000000000';

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final manifest = <String, Object>{
      for (final lang in onboardingLanguages)
        lang: {
          'file': '$lang.db.gz',
          'sha256': _demoSha,
          'size': 1,
          'version': corpusDataVersion,
          'schema_version': corpusSchemaVersion,
        },
    };
    final bytes = utf8.encode(jsonEncode(manifest));
    return http.StreamedResponse(
      Stream<List<int>>.value(bytes),
      200,
      contentLength: bytes.length,
    );
  }
}
