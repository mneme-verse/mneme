import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as path;

/// Corpora supported by the PoeTree ETL pipeline.
const supportedCorpora = ['cs', 'de', 'en', 'hu', 'no', 'pt', 'ru', 'sl'];

/// Default directory for versioned per-language author name snapshots.
const defaultAuthorNamesDir = 'tool/author_names';

/// Default JSON file for manual per-language author name overrides.
const defaultAuthorOverridesPath = 'tool/author_overrides.json';

/// Polite User-Agent header sent to Wikimedia, PoeTree, and VIAF APIs.
const defaultApiUserAgent =
    'mneme-corpus-builder/1.0 (https://github.com/mneme-verse/mneme)';

const _anonymousTokens = {'[anonymous]', 'anonymous', 'neznámý'};

const _localizedAnonymous = {
  'cs': 'Neznámý',
  'de': 'Unbekannt',
  'en': 'Anonymous',
  'hu': 'Ismeretlen szerző',
  'no': 'Ukjent',
  'pt': 'Anônimo',
  'ru': 'Неизвестный автор',
  'sl': 'Neznani avtor',
};

const _preservedCommaSuffixes = {
  'jr.',
  'jr',
  'sr.',
  'sr',
  'ii',
  'iii',
  'iv',
  'v',
  'st.',
  'ml.',
  'd. ä.',
  'd. j.',
  'd.ä.',
  'd.j.',
  'the elder',
  'the younger',
  'elder',
  'younger',
  'старший',
  'младший',
  'отец',
};

final _trailingParenPattern = RegExp(r'\s+\([^)]*\)$');
final _multiSpacePattern = RegExp(r'\s+');
final _cyrillicPattern = RegExp(r'[\u0400-\u04FF]');
final _asciiLatinPattern = RegExp('[A-Za-z]');
final _latinLetterPattern = RegExp(
  r'[A-Za-z\u00C0-\u024F\u1E00-\u1EFF]',
);
final _wikidataYearPattern = RegExp(r'^([+-]?\d+)-');

/// One author record extracted from PoeTree API or local corpus JSON files.
class PoeTreeAuthorRecord {
  const PoeTreeAuthorRecord({
    required this.rawName,
    this.wiki,
    this.viaf,
    this.born,
    this.died,
    this.poemCount = 0,
  });

  final String rawName;
  final String? wiki;
  final String? viaf;
  final int? born;
  final int? died;
  final int poemCount;
}

/// One resolved entry stored in `tool/author_names/<lang>.json`.
///
/// Valid [source] values: `'wikidata'`, `'wikidata_sitelink'`,
/// `'viaf_wikidata'`, `'anonymous'`, `'fallback'`.
class ResolvedAuthorEntry {
  const ResolvedAuthorEntry({
    required this.name,
    required this.source,
    this.wiki,
    this.viaf,
  });

  factory ResolvedAuthorEntry.fromJson(Map<String, dynamic> json) {
    return ResolvedAuthorEntry(
      name: json['name'] as String,
      source: json['source'] as String,
      wiki: json['wiki'] as String?,
      viaf: json['viaf'] as String?,
    );
  }

  final String name;
  final String source;
  final String? wiki;
  final String? viaf;

  Map<String, dynamic> toJson() {
    return {
      'name': name,
      'source': source,
      'wiki': ?wiki,
      'viaf': ?viaf,
    };
  }
}

/// Offline, deterministic resolver used by `tool/builder.dart`.
class AuthorNameResolver {
  const AuthorNameResolver({
    required this.langCode,
    this.snapshot = const {},
    this.overrides = const {},
  });

  /// Loads snapshot and overrides from disk. Missing files yield empty maps.
  factory AuthorNameResolver.load({
    required String langCode,
    String snapshotDir = defaultAuthorNamesDir,
    String overridesPath = defaultAuthorOverridesPath,
  }) {
    final snapshot = <String, String>{};
    final snapshotFile = File(path.join(snapshotDir, '$langCode.json'));
    if (snapshotFile.existsSync()) {
      final decoded = json.decode(snapshotFile.readAsStringSync());
      if (decoded is Map<String, dynamic>) {
        for (final entry in decoded.entries) {
          final value = entry.value;
          if (value is Map<String, dynamic>) {
            final name = value['name'];
            if (name is String && name.isNotEmpty) {
              snapshot[entry.key] = name;
            }
          } else if (value is String && value.isNotEmpty) {
            snapshot[entry.key] = value;
          }
        }
      }
    }

    final overrides = loadAuthorOverridesForLanguage(
      langCode,
      overridesPath: overridesPath,
    );

    return AuthorNameResolver(
      langCode: langCode,
      snapshot: snapshot,
      overrides: overrides,
    );
  }

  final String langCode;
  final Map<String, String> snapshot;
  final Map<String, String> overrides;

  /// Resolves [rawName] using priority:
  /// overrides > snapshot > anonymous > normalized fallback.
  String resolve(String rawName) {
    final overridden = overrides[rawName];
    if (overridden != null && overridden.isNotEmpty) return overridden;

    final snapped = snapshot[rawName];
    if (snapped != null && snapped.isNotEmpty) return snapped;

    final anon = localizeAnonymous(rawName, langCode);
    if (anon != null) return anon;

    return normalizeAuthorName(rawName, langCode);
  }
}

/// Loads all language override maps from [overridesPath].
Map<String, Map<String, String>> loadAllAuthorOverrides({
  String overridesPath = defaultAuthorOverridesPath,
}) {
  final file = File(overridesPath);
  if (!file.existsSync()) return {};

  final decoded = json.decode(file.readAsStringSync());
  if (decoded is! Map<String, dynamic>) return {};

  final result = <String, Map<String, String>>{};
  for (final langEntry in decoded.entries) {
    final value = langEntry.value;
    if (value is! Map<String, dynamic>) continue;
    final map = <String, String>{};
    for (final entry in value.entries) {
      if (entry.value is String && (entry.value as String).isNotEmpty) {
        map[entry.key] = entry.value as String;
      }
    }
    result[langEntry.key] = map;
  }
  return result;
}

/// Loads overrides for a single [langCode] from [overridesPath].
Map<String, String> loadAuthorOverridesForLanguage(
  String langCode, {
  String overridesPath = defaultAuthorOverridesPath,
}) {
  final all = loadAllAuthorOverrides(overridesPath: overridesPath);
  return all[langCode] ?? const {};
}

/// Localizes explicit anonymous author markers for [langCode].
///
/// Only matches known anonymous tokens (`[anonymous]`, `anonymous`,
/// `neznámý`). Returns null for other names, including non-anonymous
/// bracketed entities like `[gymnasialsamfundet "Fram"]`.
String? localizeAnonymous(String rawName, String langCode) {
  final key = rawName.trim().toLowerCase();
  if (!_anonymousTokens.contains(key)) return null;
  return _localizedAnonymous[langCode] ?? 'Anonymous';
}

/// Normalizes whitespace, trailing parenthetical disambiguators, and single
/// catalog comma inversions.
String normalizeAuthorName(String name, String langCode) {
  var cleaned = name.trim().replaceAll(_multiSpacePattern, ' ');
  cleaned = cleaned.replaceFirst(_trailingParenPattern, '').trim();
  if (cleaned.isEmpty) return '';

  final parts = cleaned.split(',');
  if (parts.length != 2) return cleaned;

  final left = parts[0].trim();
  final right = parts[1].trim();
  if (left.isEmpty || right.isEmpty) return cleaned;

  if (_preservedCommaSuffixes.contains(right.toLowerCase())) {
    return '$left, $right';
  }

  if (langCode == 'hu') {
    return '$left $right';
  }

  return '$right $left';
}

/// Returns whether [name] matches the expected writing script for [langCode].
bool hasExpectedScript(String name, String langCode) {
  if (langCode == 'ru') {
    return _cyrillicPattern.hasMatch(name) &&
        !_asciiLatinPattern.hasMatch(name);
  }
  return _latinLetterPattern.hasMatch(name) && !_cyrillicPattern.hasMatch(name);
}

/// Returns the ordered Wikidata label language codes for [langCode].
///
/// Russian deliberately omits `'mul'` so Latin names never leak into `ru`.
List<String> wikidataLanguagesFor(String langCode) {
  if (langCode == 'no') return const ['nb', 'nn', 'no', 'mul'];
  if (langCode == 'ru') return const ['ru'];
  return [langCode, 'mul'];
}

/// Returns the ordered Wikipedia sitelink keys for [langCode].
List<String> wikidataSitelinksFor(String langCode) {
  if (langCode == 'no') return const ['nowiki', 'nnwiki'];
  return ['${langCode}wiki'];
}

/// Parsed subset of a Wikidata entity.
class WikidataEntity {
  const WikidataEntity({
    required this.qid,
    this.labels = const {},
    this.sitelinks = const {},
    this.born,
    this.died,
  });

  final String qid;
  final Map<String, String> labels;
  final Map<String, String> sitelinks;
  final int? born;
  final int? died;
}

/// Candidate item returned by Wikidata search during draft generation.
class WikidataSearchCandidate {
  const WikidataSearchCandidate({
    required this.qid,
    required this.label,
    this.description,
    this.born,
    this.died,
  });

  final String qid;
  final String label;
  final String? description;
  final int? born;
  final int? died;
}

/// HTTP client for PoeTree, Wikidata, and VIAF author metadata lookups.
class WikidataAuthorClient {
  WikidataAuthorClient({
    http.Client? client,
    Future<void> Function(Duration)? wait,
    this.userAgent = defaultApiUserAgent,
    this.requestDelay = const Duration(milliseconds: 300),
    this.maxRetries = 5,
  }) : _client = client ?? http.Client(),
       _wait = wait ?? Future<void>.delayed;

  final http.Client _client;
  final Future<void> Function(Duration) _wait;
  final String userAgent;
  final Duration requestDelay;
  final int maxRetries;
  bool _hasSentRequest = false;

  /// Fetches PoeTree authors for [langCode] from the REST API.
  Future<List<PoeTreeAuthorRecord>> fetchPoeTreeAuthors(String langCode) async {
    final uri = Uri.https('poetree.org', '/api/authors', {'corpus': langCode});
    final response = await _getWithRetry(uri);
    if (response.statusCode != 200) {
      throw HttpException(
        'PoeTree API returned HTTP ${response.statusCode} for $langCode',
        uri: uri,
      );
    }

    final decoded = json.decode(utf8.decode(response.bodyBytes));
    if (decoded is! List<dynamic>) {
      throw FormatException('Unexpected PoeTree authors payload for $langCode');
    }

    return [
      for (final item in decoded)
        if (item is Map<String, dynamic> && item['name'] is String)
          PoeTreeAuthorRecord(
            rawName: item['name'] as String,
            wiki: _nonEmptyString(item['wiki']),
            viaf: _nonEmptyString(item['viaf']),
            born: item['born'] is int ? item['born'] as int : null,
            died: item['died'] is int ? item['died'] as int : null,
            poemCount: item['n_poems'] is int ? item['n_poems'] as int : 0,
          ),
    ];
  }

  /// Fetches Wikidata entities in batches of 50.
  Future<Map<String, WikidataEntity>> fetchEntities(
    List<String> qids,
    String langCode,
  ) async {
    final unique = qids.where((id) => id.isNotEmpty).toSet().toList()..sort();
    if (unique.isEmpty) return {};

    final langs = wikidataLanguagesFor(langCode).join('|');
    final result = <String, WikidataEntity>{};

    for (var i = 0; i < unique.length; i += 50) {
      final batch = unique.sublist(
        i,
        i + 50 < unique.length ? i + 50 : unique.length,
      );
      final uri = Uri.https('www.wikidata.org', '/w/api.php', {
        'action': 'wbgetentities',
        'ids': batch.join('|'),
        'props': 'labels|sitelinks|claims',
        'languages': langs,
        'format': 'json',
      });
      final response = await _getWithRetry(uri);
      if (response.statusCode != 200) {
        throw HttpException(
          'Wikidata wbgetentities returned HTTP ${response.statusCode}',
          uri: uri,
        );
      }

      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is! Map<String, dynamic>) continue;
      final entities = decoded['entities'];
      if (entities is! Map<String, dynamic>) continue;

      for (final entry in entities.entries) {
        final raw = entry.value;
        if (raw is! Map<String, dynamic>) continue;
        if (raw.containsKey('missing')) continue;
        final entityId = (raw['id'] as String?) ?? entry.key;

        final labels = <String, String>{};
        final rawLabels = raw['labels'];
        if (rawLabels is Map<String, dynamic>) {
          for (final l in rawLabels.entries) {
            final lv = l.value;
            if (lv is Map<String, dynamic> && lv['value'] is String) {
              labels[l.key] = lv['value'] as String;
            }
          }
        }

        final sitelinks = <String, String>{};
        final rawSitelinks = raw['sitelinks'];
        if (rawSitelinks is Map<String, dynamic>) {
          for (final s in rawSitelinks.entries) {
            final sv = s.value;
            if (sv is Map<String, dynamic> && sv['title'] is String) {
              sitelinks[s.key] = sv['title'] as String;
            }
          }
        }

        final claims = raw['claims'];
        final born = claims is Map<String, dynamic>
            ? _extractClaimYear(claims['P569'])
            : null;
        final died = claims is Map<String, dynamic>
            ? _extractClaimYear(claims['P570'])
            : null;

        final entity = WikidataEntity(
          qid: entityId,
          labels: labels,
          sitelinks: sitelinks,
          born: born,
          died: died,
        );
        result[entry.key] = entity;
        result[entityId] = entity;
      }
    }

    return result;
  }

  /// Resolves VIAF IDs to Wikidata Q-IDs via SPARQL `wdt:P214`.
  ///
  /// Returns a map from VIAF ID to all matching Q-IDs so callers can check
  /// birth/death years when disambiguating.
  Future<Map<String, List<String>>> resolveViafToQid(
    List<String> viafIds,
  ) async {
    final unique = viafIds.where((id) => id.isNotEmpty).toSet().toList()
      ..sort();
    if (unique.isEmpty) return {};

    final result = <String, List<String>>{};
    for (var i = 0; i < unique.length; i += 50) {
      final batch = unique.sublist(
        i,
        i + 50 < unique.length ? i + 50 : unique.length,
      );
      final values = batch.map((id) => '"${_escapeSparql(id)}"').join(' ');
      final query =
          'SELECT ?viaf ?item WHERE { '
          'VALUES ?viaf { $values } '
          '?item wdt:P214 ?viaf . '
          '}';
      final uri = Uri.https('query.wikidata.org', '/sparql', {
        'format': 'json',
        'query': query,
      });
      final response = await _getWithRetry(
        uri,
        headers: {'Accept': 'application/sparql-results+json'},
      );
      if (response.statusCode != 200) {
        throw HttpException(
          'Wikidata SPARQL returned HTTP ${response.statusCode}',
          uri: uri,
        );
      }

      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is! Map<String, dynamic>) continue;
      final bindings =
          (decoded['results'] as Map<String, dynamic>?)?['bindings'];
      if (bindings is! List<dynamic>) continue;

      for (final row in bindings) {
        if (row is! Map<String, dynamic>) continue;
        final viaf =
            (row['viaf'] as Map<String, dynamic>?)?['value'] as String?;
        final item =
            (row['item'] as Map<String, dynamic>?)?['value'] as String?;
        if (viaf == null || item == null) continue;
        final qid = item.split('/').last;
        final list = result.putIfAbsent(viaf, () => []);
        if (!list.contains(qid)) list.add(qid);
      }
    }

    return result;
  }

  /// Looks up a preferred heading from VIAF JSON for draft generation.
  Future<String?> lookupViafHeading(String viafId, String langCode) async {
    final uri = Uri.https('viaf.org', '/viaf/$viafId/viaf.json');
    try {
      final response = await _getWithRetry(
        uri,
        headers: {'Accept': 'application/json'},
      );
      if (response.statusCode != 200) return null;
      final decoded = json.decode(utf8.decode(response.bodyBytes));
      if (decoded is! Map<String, dynamic>) return null;
      final mainHeadings = decoded['mainHeadings'];
      if (mainHeadings is! Map<String, dynamic>) return null;
      final data = mainHeadings['data'];
      final items = data is List<dynamic>
          ? data
          : data is Map<String, dynamic>
          ? [data]
          : const <dynamic>[];

      String? firstHeading;
      String? preferredSourceHeading;
      String? scriptHeading;

      for (final item in items) {
        if (item is! Map<String, dynamic>) continue;
        final text = _nonEmptyString(item['text']);
        if (text == null) continue;
        firstHeading ??= text;
        final sourcesObj = item['sources'];
        final sRaw = sourcesObj is Map<String, dynamic>
            ? sourcesObj['s']
            : null;
        final sources = sRaw is List<dynamic>
            ? sRaw.whereType<String>().toSet()
            : sRaw is String
            ? {sRaw}
            : const <String>{};

        if (langCode == 'ru' &&
            (sources.contains('RSL') ||
                sources.contains('NLP') ||
                sources.contains('WKP')) &&
            _cyrillicPattern.hasMatch(text)) {
          preferredSourceHeading ??= text;
        }
        if (hasExpectedScript(text, langCode)) {
          scriptHeading ??= text;
        }
      }

      return preferredSourceHeading ?? scriptHeading ?? firstHeading;
    } on Object {
      return null;
    }
  }

  /// Searches Wikidata entities and enriches candidates with birth/death years.
  Future<List<WikidataSearchCandidate>> searchWikidata(
    String query,
    String langCode,
  ) async {
    final searchLang = langCode == 'no' ? 'nb' : langCode;
    final uri = Uri.https('www.wikidata.org', '/w/api.php', {
      'action': 'wbsearchentities',
      'search': query,
      'language': searchLang,
      'uselang': searchLang,
      'type': 'item',
      'limit': '5',
      'format': 'json',
    });
    final response = await _getWithRetry(uri);
    if (response.statusCode != 200) return const [];
    final decoded = json.decode(utf8.decode(response.bodyBytes));
    if (decoded is! Map<String, dynamic>) return const [];
    final search = decoded['search'];
    if (search is! List<dynamic> || search.isEmpty) return const [];

    final hits = search.whereType<Map<String, dynamic>>().toList();
    final qids = hits.map((h) => h['id']).whereType<String>().toList();
    final entities = await fetchEntities(qids, langCode);

    return [
      for (final hit in hits)
        if (hit['id'] is String)
          WikidataSearchCandidate(
            qid: hit['id'] as String,
            label:
                _pickPreferredLabel(entities[hit['id']], langCode) ??
                (hit['label'] as String? ?? hit['id'] as String),
            description: hit['description'] as String?,
            born: entities[hit['id']]?.born,
            died: entities[hit['id']]?.died,
          ),
    ];
  }

  Future<http.Response> _getWithRetry(
    Uri uri, {
    Map<String, String> headers = const {},
  }) async {
    final requestHeaders = {
      'User-Agent': userAgent,
      ...headers,
    };

    for (var attempt = 0; ; attempt++) {
      if (_hasSentRequest && requestDelay > Duration.zero) {
        await _wait(requestDelay);
      }
      _hasSentRequest = true;

      try {
        final response = await _client.get(uri, headers: requestHeaders);
        final status = response.statusCode;
        final isRetryable = status == 429 || (status >= 500 && status < 600);
        if (!isRetryable || attempt >= maxRetries) {
          return response;
        }
        final delay = _retryDelayFor(response, attempt);
        await _wait(delay);
      } on http.ClientException {
        if (attempt >= maxRetries) rethrow;
        await _wait(Duration(seconds: 1 << attempt.clamp(0, 4)));
      }
    }
  }

  Duration _retryDelayFor(http.Response response, int attempt) {
    final retryAfter = response.headers['retry-after'];
    if (retryAfter != null) {
      final seconds = int.tryParse(retryAfter.trim());
      if (seconds != null && seconds >= 0) {
        return Duration(seconds: seconds);
      }
    }
    return Duration(seconds: 1 << attempt.clamp(0, 5));
  }

  /// Closes the underlying HTTP client.
  void close() => _client.close();
}

/// Warning about a rejected VIAF-to-Wikidata match whose life dates disagree.
class ViafYearMismatch {
  const ViafYearMismatch({
    required this.rawName,
    required this.viaf,
    required this.qid,
    required this.candidateLabel,
    this.poetreeBorn,
    this.poetreeDied,
    this.wikidataBorn,
    this.wikidataDied,
  });

  final String rawName;
  final String viaf;
  final String qid;
  final String candidateLabel;
  final int? poetreeBorn;
  final int? poetreeDied;
  final int? wikidataBorn;
  final int? wikidataDied;
}

/// QA findings for one corpus after applying snapshot and overrides.
class AuthorQaReport {
  const AuthorQaReport({
    this.wrongScript = const [],
    this.duplicateWikiIds = const {},
    this.viafYearMismatches = const [],
    this.unmatchedFallbacks = const [],
    this.remainingCommas = const [],
  });

  final List<String> wrongScript;
  final Map<String, List<String>> duplicateWikiIds;
  final List<ViafYearMismatch> viafYearMismatches;
  final List<String> unmatchedFallbacks;
  final List<String> remainingCommas;
}

/// Output of resolving one corpus.
class CorpusResolutionResult {
  const CorpusResolutionResult({
    required this.langCode,
    required this.snapshot,
    required this.qa,
    required this.overriddenCount,
  });

  final String langCode;
  final Map<String, ResolvedAuthorEntry> snapshot;
  final AuthorQaReport qa;
  final int overriddenCount;
}

/// Resolves a list of PoeTree author records using the full cascade.
class AuthorResolutionService {
  const AuthorResolutionService(this._client);

  final WikidataAuthorClient _client;

  Future<CorpusResolutionResult> resolveCorpus({
    required String langCode,
    required List<PoeTreeAuthorRecord> authors,
    Map<String, String> overrides = const {},
  }) async {
    final sortedAuthors = List<PoeTreeAuthorRecord>.from(authors)
      ..sort((a, b) => a.rawName.compareTo(b.rawName));

    // Group distinct raw names sharing the same Wikidata Q-ID.
    final byWiki = <String, List<String>>{};
    for (final author in sortedAuthors) {
      final wiki = author.wiki;
      if (wiki == null || wiki.isEmpty) continue;
      final list = byWiki.putIfAbsent(wiki, () => []);
      if (!list.contains(author.rawName)) list.add(author.rawName);
    }

    // Step 1: Resolve anonymous authors and fetch all direct Wikidata Q-IDs.
    final wikiQids = byWiki.keys.toList();
    final wikiEntities = await _client.fetchEntities(wikiQids, langCode);

    final snapshot = <String, ResolvedAuthorEntry>{};
    final needViaf = <PoeTreeAuthorRecord>[];

    for (final author in sortedAuthors) {
      final anon = localizeAnonymous(author.rawName, langCode);
      if (anon != null) {
        snapshot[author.rawName] = ResolvedAuthorEntry(
          name: anon,
          source: 'anonymous',
        );
        continue;
      }

      if (author.wiki != null && author.wiki!.isNotEmpty) {
        final entity = wikiEntities[author.wiki!];
        final picked = _pickFromEntity(entity, langCode);
        if (picked != null) {
          snapshot[author.rawName] = ResolvedAuthorEntry(
            name: picked.name,
            source: picked.source,
            wiki: author.wiki,
            viaf: author.viaf,
          );
          continue;
        }
      }

      if (author.viaf != null && author.viaf!.isNotEmpty) {
        needViaf.add(author);
      } else {
        snapshot[author.rawName] = ResolvedAuthorEntry(
          name: normalizeAuthorName(author.rawName, langCode),
          source: 'fallback',
          wiki: author.wiki,
          viaf: author.viaf,
        );
      }
    }

    // Step 2: Resolve VIAF-only (or missing-label wiki) authors via P214.
    final viafYearMismatches = <ViafYearMismatch>[];
    if (needViaf.isNotEmpty) {
      final viafIds = needViaf.map((a) => a.viaf!).toSet().toList();
      final viafToQids = await _client.resolveViafToQid(viafIds);
      final candidateQids = viafToQids.values
          .expand((list) => list)
          .where((qid) => !wikiEntities.containsKey(qid))
          .toSet()
          .toList();
      final extraEntities = await _client.fetchEntities(
        candidateQids,
        langCode,
      );
      final allEntities = {...wikiEntities, ...extraEntities};

      for (final author in needViaf) {
        final qids = viafToQids[author.viaf!] ?? const [];
        ResolvedAuthorEntry? resolved;
        for (final qid in qids) {
          final entity = allEntities[qid];
          final picked = _pickFromEntity(entity, langCode);
          if (picked == null || entity == null) continue;

          if (_hasYearMismatch(author, entity)) {
            viafYearMismatches.add(
              ViafYearMismatch(
                rawName: author.rawName,
                viaf: author.viaf!,
                qid: qid,
                candidateLabel: picked.name,
                poetreeBorn: author.born,
                poetreeDied: author.died,
                wikidataBorn: entity.born,
                wikidataDied: entity.died,
              ),
            );
            continue;
          }

          resolved = ResolvedAuthorEntry(
            name: picked.name,
            source: 'viaf_wikidata',
            wiki: qid,
            viaf: author.viaf,
          );
          break;
        }

        snapshot[author.rawName] =
            resolved ??
            ResolvedAuthorEntry(
              name: normalizeAuthorName(author.rawName, langCode),
              source: 'fallback',
              wiki: author.wiki,
              viaf: author.viaf,
            );
      }
    }

    // Step 3: Build QA report using effective names (after applying overrides).
    final wrongScript = <String>[];
    final unmatchedFallbacks = <String>[];
    final remainingCommas = <String>[];
    var overriddenCount = 0;

    for (final author in sortedAuthors) {
      final entry = snapshot[author.rawName]!;
      final override = overrides[author.rawName];
      final effective = (override != null && override.isNotEmpty)
          ? override
          : entry.name;
      if (override != null && override.isNotEmpty) {
        overriddenCount++;
      }

      if (entry.source != 'anonymous' &&
          !hasExpectedScript(effective, langCode)) {
        wrongScript.add('${author.rawName} -> $effective (${entry.source})');
      }
      if (entry.source == 'fallback' &&
          (override == null || override.isEmpty)) {
        unmatchedFallbacks.add(author.rawName);
      }
      if (effective.contains(',')) {
        remainingCommas.add('${author.rawName} -> $effective');
      }
    }

    final duplicateWikiIds = <String, List<String>>{};
    for (final entry in byWiki.entries) {
      final unoverridden = entry.value
          .where((n) => !overrides.containsKey(n))
          .toList();
      if (unoverridden.length <= 1) continue;
      // Ignore duplicates that collapse to the exact same raw spelling once
      // whitespace is removed (e.g. spacing variants of the same author).
      final normalizedRaw = unoverridden
          .map((n) => n.replaceAll(_multiSpacePattern, ''))
          .toSet();
      if (normalizedRaw.length > 1) {
        duplicateWikiIds[entry.key] = unoverridden;
      }
    }

    final sortedSnapshot = <String, ResolvedAuthorEntry>{};
    final keys = snapshot.keys.toList()..sort();
    for (final k in keys) {
      sortedSnapshot[k] = snapshot[k]!;
    }

    return CorpusResolutionResult(
      langCode: langCode,
      snapshot: sortedSnapshot,
      qa: AuthorQaReport(
        wrongScript: wrongScript,
        duplicateWikiIds: duplicateWikiIds,
        viafYearMismatches: viafYearMismatches,
        unmatchedFallbacks: unmatchedFallbacks,
        remainingCommas: remainingCommas,
      ),
      overriddenCount: overriddenCount,
    );
  }
}

/// Reads unique authors from locally extracted PoeTree JSON files under
/// [langDir].
List<PoeTreeAuthorRecord> loadLocalPoeTreeAuthors(Directory langDir) {
  final byName = <String, PoeTreeAuthorRecord>{};
  final files = langDir
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.json'));

  for (final file in files) {
    try {
      final decoded = json.decode(file.readAsStringSync());
      if (decoded is! Map<String, dynamic>) continue;
      final authorData = decoded['author'];
      final objects = authorData is List<dynamic>
          ? authorData.whereType<Map<String, dynamic>>()
          : authorData is Map<String, dynamic>
          ? [authorData]
          : const <Map<String, dynamic>>[];

      for (final a in objects) {
        final rawName = _nonEmptyString(a['name']);
        if (rawName == null) continue;
        final existing = byName[rawName];
        final wiki = _nonEmptyString(a['wiki']) ?? existing?.wiki;
        final viaf = _nonEmptyString(a['viaf']) ?? existing?.viaf;
        final born =
            (a['born'] is int ? a['born'] as int : null) ?? existing?.born;
        final died =
            (a['died'] is int ? a['died'] as int : null) ?? existing?.died;
        byName[rawName] = PoeTreeAuthorRecord(
          rawName: rawName,
          wiki: wiki,
          viaf: viaf,
          born: born,
          died: died,
          poemCount: (existing?.poemCount ?? 0) + 1,
        );
      }
    } on Object {
      continue;
    }
  }

  return byName.values.toList()..sort((a, b) => a.rawName.compareTo(b.rawName));
}

bool _hasYearMismatch(PoeTreeAuthorRecord author, WikidataEntity entity) {
  if (author.born != null &&
      entity.born != null &&
      (author.born! - entity.born!).abs() > 2) {
    return true;
  }
  if (author.died != null &&
      entity.died != null &&
      (author.died! - entity.died!).abs() > 2) {
    return true;
  }
  return false;
}

({String name, String source})? _pickFromEntity(
  WikidataEntity? entity,
  String langCode,
) {
  if (entity == null) return null;
  final label = _pickPreferredLabel(entity, langCode);
  if (label != null) {
    return (
      name: normalizeAuthorName(label, langCode),
      source: 'wikidata',
    );
  }
  for (final key in wikidataSitelinksFor(langCode)) {
    final title = entity.sitelinks[key];
    if (title != null && title.isNotEmpty) {
      return (
        name: normalizeAuthorName(title, langCode),
        source: 'wikidata_sitelink',
      );
    }
  }
  return null;
}

String? _pickPreferredLabel(WikidataEntity? entity, String langCode) {
  if (entity == null) return null;
  for (final code in wikidataLanguagesFor(langCode)) {
    final label = entity.labels[code];
    if (label != null && label.isNotEmpty) return label;
  }
  return null;
}

int? _extractClaimYear(Object? claimList) {
  if (claimList is! List<dynamic>) return null;
  for (final claim in claimList) {
    if (claim is! Map<String, dynamic>) continue;
    final mainsnak = claim['mainsnak'];
    if (mainsnak is! Map<String, dynamic>) continue;
    final datavalue = mainsnak['datavalue'];
    if (datavalue is! Map<String, dynamic>) continue;
    final value = datavalue['value'];
    if (value is! Map<String, dynamic>) continue;
    final time = value['time'];
    if (time is! String) continue;
    final match = _wikidataYearPattern.firstMatch(time);
    if (match != null) return int.tryParse(match.group(1)!);
  }
  return null;
}

String _escapeSparql(String value) {
  return value.replaceAll(r'\', r'\\').replaceAll('"', r'\"');
}

String? _nonEmptyString(Object? value) {
  if (value is String) {
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
  return null;
}
