import 'dart:async';
import 'dart:developer';
import 'dart:io';

import 'package:bloc/bloc.dart';
import 'package:flutter/widgets.dart';
import 'package:mneme/app/view/app.dart';
import 'package:mneme/db/connection/flutter_connection.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/resources/shared_preferences_manifest_cache.dart';
import 'package:mneme/resources/web_config.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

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

/// Wires the concrete runtime dependencies and boots the [App].
///
/// The app opens the corpus database for the language stored in
/// preferences; onboarding installs resources before any language is
/// opened.
Future<void> bootstrap() async {
  WidgetsFlutterBinding.ensureInitialized();

  FlutterError.onError = (details) {
    log(details.exceptionAsString(), stackTrace: details.stack);
  };

  Bloc.observer = const AppBlocObserver();

  final supportDir = await getApplicationSupportDirectory();
  final databaseOpener = _corpusDatabaseOpener(supportDir);
  final resources = ResourceRepository(
    modelDir: Directory(p.join(supportDir.path, 'models')),
    corpusDir: Directory(p.join(supportDir.path, 'corpora')),
  );
  final primaryManifest = resolveCorpusManifestUrl(isWeb: false);
  final ghManifest = corpusReleaseBase(
    corpusReleaseTag,
  ).resolve('manifest.json');
  final useGhFallback = primaryManifest?.host != ghManifest.host;
  final manifestClient = CorpusManifestClient(
    manifestUrl: primaryManifest,
    latestUrl: resolveCorpusLatestUrl(),
    fallbackManifestUrl: useGhFallback ? ghManifest : null,
    fallbackManifestUrlForTag: useGhFallback
        ? (tag) => corpusReleaseBase(tag).resolve('manifest.json')
        : null,
    manifestCache: const SharedPreferencesManifestCache(),
  );

  runApp(
    App(
      databaseOpener: databaseOpener,
      corpusPreparer: (language) async {
        final pendingPackId = await findPendingCorpusPackId(
          name: language,
          supportDir: supportDir,
        );
        if (pendingPackId == null) {
          await prepareCorpusDatabase(name: language, supportDir: supportDir);
          return;
        }
        await resources.runExtraction(
          pendingPackId,
          (cancelToken, onProgress) => prepareCorpusDatabase(
            name: language,
            supportDir: supportDir,
            cancelToken: cancelToken,
            onProgress: onProgress,
          ),
        );
      },
      ftsDatabaseOpener: (language) async {
        final pendingPackId = await findPendingFtsPackId(
          name: language,
          supportDir: supportDir,
        );
        if (pendingPackId == null) {
          return openFtsConnection(name: language, supportDir: supportDir);
        }
        return resources.runExtraction(
          pendingPackId,
          (cancelToken, onProgress) => openFtsConnection(
            name: language,
            supportDir: supportDir,
            cancelToken: cancelToken,
            onProgress: onProgress,
          ),
        );
      },
      resources: resources,
      manifestClient: manifestClient,
    ),
  );
}

AppDatabaseOpener _corpusDatabaseOpener(Directory supportDir) {
  return (String language) {
    return AppDatabase(
      openCorpusConnection(
        name: language,
        supportDir: supportDir,
      ),
    );
  };
}
