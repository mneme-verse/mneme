// CLI tool uses print for output.
// ignore_for_file: avoid_print
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as path;

import 'author_names.dart';

/// Refreshes versioned `tool/author_names/<lang>.json` snapshots from Wikidata
/// and reports QA findings (wrong script, duplicate Q-IDs, VIAF mismatches,
/// fallbacks, and remaining commas).
Future<void> main(List<String> args) async {
  final parser = _buildArgParser();

  try {
    final results = parser.parse(args);
    if (results['help'] as bool) {
      _printHelp(parser);
      return;
    }

    final selectedLanguages = results['languages'] as List<String>;
    final sourceMode = results['source'] as String;
    final outputDir = results['output-dir'] as String;
    final overridesPath = results['overrides'] as String;
    final draftOverridesPath = results['draft-overrides'] as String?;

    final allOverrides = loadAllAuthorOverrides(overridesPath: overridesPath);
    final client = WikidataAuthorClient();
    try {
      final service = AuthorResolutionService(client);
      final outDir = Directory(outputDir);
      if (!outDir.existsSync()) {
        outDir.createSync(recursive: true);
      }

      final draftSuggestions = <String, List<Map<String, dynamic>>>{};

      for (final lang in selectedLanguages) {
        print('\n🌐 Resolving authors for "$lang"...');
        final authors = await _loadAuthorsForLanguage(
          lang: lang,
          sourceMode: sourceMode,
          client: client,
        );
        print('  • Loaded ${authors.length} unique authors');

        final langOverrides = allOverrides[lang] ?? const {};
        final resolved = await service.resolveCorpus(
          langCode: lang,
          authors: authors,
          overrides: langOverrides,
        );

        const encoder = JsonEncoder.withIndent('  ');
        final snapshotJson = {
          for (final entry in resolved.snapshot.entries)
            entry.key: entry.value.toJson(),
        };
        final outFile = File(path.join(outDir.path, '$lang.json'))
          ..writeAsStringSync('${encoder.convert(snapshotJson)}\n');

        final counts = <String, int>{};
        for (final entry in resolved.snapshot.values) {
          counts[entry.source] = (counts[entry.source] ?? 0) + 1;
        }
        final summary = counts.entries
            .map((e) => '${e.key}=${e.value}')
            .join(', ');
        print(
          '  • Wrote ${outFile.path} '
          '($summary, overridden=${resolved.overriddenCount})',
        );

        _printQaReport(lang, resolved.qa);

        if (draftOverridesPath != null && draftOverridesPath.isNotEmpty) {
          final byRaw = {for (final a in authors) a.rawName: a};
          final candidates = await _buildDraftSuggestions(
            lang: lang,
            qa: resolved.qa,
            byRaw: byRaw,
            client: client,
            overrides: langOverrides,
          );
          if (candidates.isNotEmpty) {
            draftSuggestions[lang] = candidates;
          }
        }
      }

      if (draftOverridesPath != null && draftOverridesPath.isNotEmpty) {
        final draftFile = File(draftOverridesPath);
        draftFile.parent.createSync(recursive: true);
        const encoder = JsonEncoder.withIndent('  ');
        draftFile.writeAsStringSync('${encoder.convert(draftSuggestions)}\n');
        print('\n📝 Wrote draft override suggestions to ${draftFile.path}');
      }
    } finally {
      client.close();
    }
  } on ArgParserException catch (e) {
    stderr.writeln('Error: ${e.message}\n');
    _printHelp(parser);
    exit(1);
  }
}

ArgParser _buildArgParser() {
  return ArgParser()
    ..addFlag(
      'help',
      abbr: 'h',
      negatable: false,
      help: 'Show this help message',
    )
    ..addMultiOption(
      'languages',
      abbr: 'l',
      allowed: supportedCorpora,
      defaultsTo: supportedCorpora,
      help: 'Corpora to resolve',
    )
    ..addOption(
      'source',
      allowed: ['auto', 'api', 'local'],
      defaultsTo: 'auto',
      help: 'Read authors from local .poetree/ JSONs or PoeTree REST API',
    )
    ..addOption(
      'output-dir',
      defaultsTo: defaultAuthorNamesDir,
      help: 'Directory to write <lang>.json snapshot files',
    )
    ..addOption(
      'overrides',
      defaultsTo: defaultAuthorOverridesPath,
      help: 'Path to manual author overrides JSON file',
    )
    ..addOption(
      'draft-overrides',
      help: 'Optional JSON path to write VIAF/Wikidata draft suggestions',
    );
}

void _printHelp(ArgParser parser) {
  print('''
Resolve PoeTree author names into corpus-language snapshots.

USAGE:
    dart run tool/resolve_authors.dart [OPTIONS]

OPTIONS:
${parser.usage}
''');
}

Future<List<PoeTreeAuthorRecord>> _loadAuthorsForLanguage({
  required String lang,
  required String sourceMode,
  required WikidataAuthorClient client,
}) async {
  final localDir = Directory(path.join('.poetree', lang));
  final hasLocal =
      localDir.existsSync() &&
      localDir
          .listSync(recursive: true)
          .whereType<File>()
          .any((f) => f.path.endsWith('.json'));

  if (sourceMode == 'local') {
    if (!hasLocal) {
      throw Exception('Local PoeTree directory not found: ${localDir.path}');
    }
    return loadLocalPoeTreeAuthors(localDir);
  }

  if (sourceMode == 'auto' && hasLocal) {
    print('  • Reading local files from ${localDir.path}');
    return loadLocalPoeTreeAuthors(localDir);
  }

  print('  • Fetching author metadata from poetree.org API');
  return client.fetchPoeTreeAuthors(lang);
}

void _printQaReport(String lang, AuthorQaReport qa) {
  print('  • QA [$lang]:');
  print('    - wrongScript: ${qa.wrongScript.length}');
  for (final item in qa.wrongScript) {
    print('      ! $item');
  }
  print('    - duplicateWikiIds: ${qa.duplicateWikiIds.length}');
  for (final entry in qa.duplicateWikiIds.entries) {
    print('      ! ${entry.key}: ${entry.value.join(' | ')}');
  }
  print('    - viafYearMismatches: ${qa.viafYearMismatches.length}');
  for (final m in qa.viafYearMismatches) {
    print(
      '      ! ${m.rawName} (viaf=${m.viaf}, '
      'poetree=${m.poetreeBorn}-${m.poetreeDied}) != '
      '${m.qid} "${m.candidateLabel}" '
      '(wikidata=${m.wikidataBorn}-${m.wikidataDied})',
    );
  }
  print('    - unmatchedFallbacks: ${qa.unmatchedFallbacks.length}');
  for (final name in qa.unmatchedFallbacks.take(20)) {
    print('      · $name');
  }
  if (qa.unmatchedFallbacks.length > 20) {
    print('      · ... and ${qa.unmatchedFallbacks.length - 20} more');
  }
  print('    - remainingCommas: ${qa.remainingCommas.length}');
  for (final item in qa.remainingCommas.take(20)) {
    print('      · $item');
  }
  if (qa.remainingCommas.length > 20) {
    print('      · ... and ${qa.remainingCommas.length - 20} more');
  }
}

Future<List<Map<String, dynamic>>> _buildDraftSuggestions({
  required String lang,
  required AuthorQaReport qa,
  required Map<String, PoeTreeAuthorRecord> byRaw,
  required WikidataAuthorClient client,
  required Map<String, String> overrides,
}) async {
  final targetNames = <String>{
    for (final line in qa.wrongScript) line.split(' -> ').first,
    ...qa.unmatchedFallbacks,
  }..removeWhere(overrides.containsKey);

  final suggestions = <Map<String, dynamic>>[];
  final sorted = targetNames.toList()..sort();
  for (final rawName in sorted) {
    final record = byRaw[rawName];
    if (record == null) continue;

    String? viafHeading;
    if (record.viaf != null && record.viaf!.isNotEmpty) {
      viafHeading = await client.lookupViafHeading(record.viaf!, lang);
    }

    final candidates = await client.searchWikidata(
      normalizeAuthorName(rawName, lang),
      lang,
    );
    suggestions.add({
      'rawName': rawName,
      'born': record.born,
      'died': record.died,
      'poemCount': record.poemCount,
      'wiki': record.wiki,
      'viaf': record.viaf,
      'viafUrl': record.viaf != null
          ? 'https://viaf.org/viaf/${record.viaf}'
          : null,
      'viafHeading': viafHeading,
      'wikidataCandidates': [
        for (final c in candidates)
          {
            'qid': c.qid,
            'label': c.label,
            'description': c.description,
            'born': c.born,
            'died': c.died,
            'url': 'https://www.wikidata.org/wiki/${c.qid}',
          },
      ],
    });
  }
  return suggestions;
}
