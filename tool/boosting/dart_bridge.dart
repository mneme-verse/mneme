// Dart bridge for boosting calibration using Mneme's real text normalization,
// vocabulary windowing, and recitation aligner.
//
// Subcommands:
//   prepare-jobs --manifest <jsonl> --out <jsonl> [--mode offline|stream|both]
//                [--split train,val,test] [--max-terms 384]
//                [--sliding-window] [--include-unboosted]
//
//   score --manifest <jsonl> --results <jsonl> [--baseline <jsonl>]
//         [--out <json>] [--max-sub-halluc 0.02] [--max-prep-halluc 0.02]
//         [--max-common-reg 0.001]
// ignore_for_file: avoid_print, cascade_invocations
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:mneme/recitation/matcher.dart';
import 'package:mneme/recitation/normalized_text.dart';

Future<void> _cmdPrepareJobs(ArgResults opts) async {
  final manifestPath = opts['manifest'] as String;
  final outPath = opts['out'] as String;
  final modeOpt = opts['mode'] as String;
  final splitFilter = (opts['split'] as String?)
      ?.split(',')
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toSet();
  final maxTerms = int.parse(opts['max-terms'] as String);
  final includeUnboosted = opts['include-unboosted'] as bool;
  final sliding = opts['sliding-window'] as bool;
  final modes = modeOpt == 'both' ? ['offline', 'stream'] : [modeOpt];

  final outFile = File(outPath)..parent.createSync(recursive: true);
  final sink = outFile.openWrite();
  var count = 0;

  for (final line in File(manifestPath).readAsLinesSync()) {
    if (line.trim().isEmpty) continue;
    final row = jsonDecode(line) as Map<String, Object?>;
    final split = row['split'] as String? ?? 'train';
    if (splitFilter != null && !splitFilter.contains(split)) continue;
    final clipId = row['clip_id']! as String;
    final reference = row['reference_text']! as String;
    final normRef = normalizeRecitationText(reference);
    final totalTokens = normRef.tokens.length;
    final durationS = (row['duration_s'] as num?)?.toDouble() ?? 0.0;
    final totalFrames = (durationS * 25.0).round();

    List<Map<String, Object>> buildSchedule(String text) {
      final norm = normalizeRecitationText(text);
      if (norm.tokens.isEmpty) return const [];
      if (!sliding || norm.tokens.length <= 60) {
        final terms = extractVocabularyFromNormalized(
          norm,
          maxTerms: maxTerms,
        );
        return [
          {'from_frame': 0, 'terms': terms},
        ];
      }
      final schedule = <Map<String, Object>>[];
      for (var frontier = 0; frontier < norm.tokens.length; frontier += 20) {
        final win = recitationVocabularyWindow(
          norm,
          frontierToken: frontier,
        );
        final near = recitationVocabularyWindow(
          norm,
          frontierToken: frontier,
          lookbehind: 8,
          lookahead: 44,
        );
        final terms = extractVocabularyFromNormalized(
          norm,
          startToken: win.start,
          endToken: win.end,
          nearStartToken: near.start,
          nearEndToken: near.end,
          maxTerms: maxTerms,
        );
        final fromFrame = totalTokens > 0
            ? (totalFrames * frontier ~/ totalTokens)
            : 0;
        schedule.add({'from_frame': fromFrame, 'terms': terms});
      }
      return schedule;
    }

    final cleanSchedule = buildSchedule(reference);

    for (final mode in modes) {
      final encFile = '$mode/$clipId.enc';
      if (includeUnboosted) {
        sink.writeln(
          jsonEncode({
            'id': '$clipId::unboosted',
            'clip_id': clipId,
            'kind': 'unboosted',
            'mode': mode,
            'enc_file': encFile,
            'vocab_schedule': const <Object>[],
          }),
        );
        count++;
      }
      sink.writeln(
        jsonEncode({
          'id': '$clipId::clean',
          'clip_id': clipId,
          'kind': 'clean',
          'mode': mode,
          'enc_file': encFile,
          'vocab_schedule': cleanSchedule,
        }),
      );
      count++;

      final perturbations =
          (row['perturbations'] as List<Object?>?) ?? const [];
      for (var i = 0; i < perturbations.length; i++) {
        final pert = perturbations[i]! as Map<String, Object?>;
        final pertText = pert['text']! as String;
        final pertType = pert['error_type']! as String;
        sink.writeln(
          jsonEncode({
            'id': '$clipId::pert_${i}_$pertType',
            'clip_id': clipId,
            'kind': 'pert_$i',
            'error_type': pertType,
            'mode': mode,
            'enc_file': encFile,
            'vocab_schedule': buildSchedule(pertText),
          }),
        );
        count++;
      }
    }
  }
  await sink.close();
  print('Wrote $count jobs to $outPath');
}

class _BucketStats {
  int totalClips = 0;
  int cleanExpected = 0;
  int cleanMatched = 0;
  int cleanErrors = 0;
  int rareExpected = 0;
  int rareMatched = 0;
  int commonExpected = 0;
  int commonMatched = 0;
  int commonBaseMatched = 0;
  int subEditsTotal = 0;
  int subHallucinated = 0;
  int subPhoneticTotal = 0;
  int subPhoneticHallucinated = 0;
  int subRandomTotal = 0;
  int subRandomHallucinated = 0;
  int prepEditsTotal = 0;
  int prepHallucinated = 0;
  int prepRawHallucinated = 0;
  int ttsErrClips = 0;
  int ttsErrTargets = 0;
  int ttsErrHallucinated = 0;
  double decodeMsSum = 0;
  int decodeCount = 0;

  Map<String, Object> toJson() {
    double ratio(int num, int den) => den > 0 ? num / den : 0.0;
    return {
      'clips': totalClips,
      'clean_word_acc': ratio(cleanMatched, cleanExpected),
      'clean_expected': cleanExpected,
      'clean_matched': cleanMatched,
      'clean_wer': ratio(cleanErrors, cleanExpected),
      'rare_word_acc': ratio(rareMatched, rareExpected),
      'rare_expected': rareExpected,
      'common_word_acc': ratio(commonMatched, commonExpected),
      'common_base_acc': ratio(commonBaseMatched, commonExpected),
      'common_word_regression': ratio(
        commonBaseMatched - commonMatched,
        commonExpected,
      ),
      'sub_hallucination_rate': ratio(subHallucinated, subEditsTotal),
      'sub_edits_total': subEditsTotal,
      'sub_hallucinated': subHallucinated,
      'sub_phonetic_rate': ratio(subPhoneticHallucinated, subPhoneticTotal),
      'sub_phonetic_total': subPhoneticTotal,
      'sub_random_rate': ratio(subRandomHallucinated, subRandomTotal),
      'sub_random_total': subRandomTotal,
      'prep_hallucination_rate': ratio(prepHallucinated, prepEditsTotal),
      'prep_raw_error_rate': ratio(prepRawHallucinated, prepEditsTotal),
      'prep_edits_total': prepEditsTotal,
      'prep_hallucinated': prepHallucinated,
      'tts_err_clips': ttsErrClips,
      'tts_err_hallucination_rate': ratio(ttsErrHallucinated, ttsErrTargets),
      'tts_err_targets': ttsErrTargets,
      'avg_decode_ms': decodeCount > 0 ? decodeMsSum / decodeCount : 0.0,
    };
  }
}

void _cmdScore(ArgResults opts) {
  final manifestPath = opts['manifest'] as String;
  final resultsPath = opts['results'] as String;
  final baselinePath = opts['baseline'] as String?;
  final outPath = opts['out'] as String?;
  final maxSubHalluc = double.parse(opts['max-sub-halluc'] as String);
  final maxPrepHalluc = double.parse(opts['max-prep-halluc'] as String);
  final maxCommonReg = double.parse(opts['max-common-reg'] as String);

  final manifestById = <String, Map<String, Object?>>{};
  final normRefById = <String, NormalizedText>{};
  final rareKeyById = <String, Set<String>>{};

  for (final line in File(manifestPath).readAsLinesSync()) {
    if (line.trim().isEmpty) continue;
    final row = jsonDecode(line) as Map<String, Object?>;
    final clipId = row['clip_id']! as String;
    manifestById[clipId] = row;
    normRefById[clipId] = normalizeRecitationText(
      row['reference_text']! as String,
    );
    final rareRaw = (row['rare_words'] as List<Object?>?) ?? const [];
    final rareKeys = <String>{};
    for (final w in rareRaw) {
      if (w is String) {
        final norm = normalizeRecitationText(w);
        if (norm.tokens.isNotEmpty) {
          rareKeys.add(norm.tokens.first.key);
        }
      }
    }
    rareKeyById[clipId] = rareKeys;
  }

  // Optional baseline transcripts keyed by (clip_id, mode) for common-word
  // regression checks.
  final baselineByKey = <String, AlignmentResult>{};
  final baselineCountsByKey = <String, Map<String, int>>{};
  if (baselinePath != null && baselinePath.isNotEmpty) {
    for (final line in File(baselinePath).readAsLinesSync()) {
      if (line.trim().isEmpty) continue;
      final res = jsonDecode(line) as Map<String, Object?>;
      final jobId = res['job_id']! as String;
      final parts = jobId.split('::');
      if (parts.length != 2) continue;
      final clipId = parts[0];
      final kind = parts[1];
      if (kind != 'unboosted' && kind != 'clean') continue;
      final normRef = normRefById[clipId];
      if (normRef == null) continue;
      final mode = res['mode'] as String? ?? 'offline';
      final hypKeys = normalizeRecitationText(
        res['transcript'] as String? ?? '',
      ).tokens.map((t) => t.key).toList();
      final expKeys = normRef.tokens.map((t) => t.key).toList();
      final align = alignRecitation(
        expectedKeys: expKeys,
        hypothesisKeys: hypKeys,
      );
      final baseCounts = <String, int>{};
      for (final k in hypKeys) {
        baseCounts[k] = (baseCounts[k] ?? 0) + 1;
      }
      baselineByKey['$clipId::$mode'] = align;
      baselineCountsByKey['$clipId::$mode'] = baseCounts;
    }
  }

  // Group results by config_id -> bucket key -> stats.
  final configs = <String, Map<String, _BucketStats>>{};

  _BucketStats bucket(String cfgId, String name) => configs
      .putIfAbsent(cfgId, () => <String, _BucketStats>{})
      .putIfAbsent(name, _BucketStats.new);

  List<String> bucketKeysFor(Map<String, Object?> row, String mode) {
    final lang = row['language'] as String? ?? 'unk';
    final split = row['split'] as String? ?? 'unk';
    final layer = row['layer'] as String? ?? 'unk';
    return [
      'all::$mode',
      '$lang::$mode',
      '$split::$mode',
      '$split::$lang::$mode',
      '$split::$lang::$layer::$mode',
      '$split::$layer::$mode',
    ];
  }

  for (final line in File(resultsPath).readAsLinesSync()) {
    if (line.trim().isEmpty) continue;
    final res = jsonDecode(line) as Map<String, Object?>;
    final cfgId = res['config_id'] as String? ?? 'default';
    final jobId = res['job_id']! as String;
    final mode = res['mode'] as String? ?? 'offline';
    final transcript = res['transcript'] as String? ?? '';
    final decodeMs = (res['decode_ms'] as num?)?.toDouble() ?? 0.0;
    final parts = jobId.split('::');
    if (parts.length != 2) continue;
    final clipId = parts[0];
    final kind = parts[1];
    final row = manifestById[clipId];
    final normRef = normRefById[clipId];
    if (row == null || normRef == null) continue;

    final hypKeys = normalizeRecitationText(transcript).tokens
        .map((t) => t.key)
        .toList();
    final expKeys = normRef.tokens.map((t) => t.key).toList();
    final errorType = row['error_type'] as String? ?? 'clean';
    final rareKeys = rareKeyById[clipId]!;
    final bKeys = bucketKeysFor(row, mode);

    if (kind == 'clean' || kind == 'unboosted') {
      if (kind == 'unboosted' &&
          baselinePath != null &&
          baselinePath.isNotEmpty) {
        continue;
      }
      if (errorType == 'clean') {
        final align = alignRecitation(
          expectedKeys: expKeys,
          hypothesisKeys: hypKeys,
        );
        final wrong = align.words
            .where((w) => w.verdict == WordVerdict.wrong)
            .length;
        final baseAlign = baselineByKey['$clipId::$mode'];
        for (final bk in bKeys) {
          final st = bucket(cfgId, bk);
          st.totalClips++;
          st.cleanExpected += expKeys.length;
          st.cleanMatched += align.matchedWords;
          st.cleanErrors += wrong + align.extraWords;
          st.decodeMsSum += decodeMs;
          st.decodeCount++;
          for (var i = 0; i < expKeys.length; i++) {
            final isCorrect = align.words[i].verdict == WordVerdict.correct;
            if (rareKeys.contains(expKeys[i])) {
              st.rareExpected++;
              if (isCorrect) st.rareMatched++;
            } else {
              st.commonExpected++;
              if (isCorrect) st.commonMatched++;
              if (baseAlign != null &&
                  i < baseAlign.words.length &&
                  baseAlign.words[i].verdict == WordVerdict.correct) {
                st.commonBaseMatched++;
              }
            }
          }
        }
      } else {
        // TTS-spoken error clip: reference_text is the TRUE poem, spoken_text
        // is what the audio actually says. Count a hallucination whenever a
        // mutated/expected word from the true poem appears in the transcript
        // despite NOT being spoken (for skip/prep_delete/substitution).
        final spokenNorm = normalizeRecitationText(
          (row['spoken_text'] as String?) ?? '',
        );
        final spokenKeys = spokenNorm.tokens.map((t) => t.key).toList();
        final spokenSet = spokenKeys.toSet();
        final hypSet = hypKeys.toSet();
        final origWords = (row['original_words'] as List<Object?>?) ?? const [];
        // Check each mutated original word (e.g. skipped or replaced in audio).
        var targets = 0;
        var halluc = 0;
        if (errorType == 'stumble_restart') {
          final spokenCounts = <String, int>{};
          for (final k in spokenKeys) {
            spokenCounts[k] = (spokenCounts[k] ?? 0) + 1;
          }
          final refCounts = <String, int>{};
          for (final k in expKeys) {
            refCounts[k] = (refCounts[k] ?? 0) + 1;
          }
          final hypCounts = <String, int>{};
          for (final k in hypKeys) {
            hypCounts[k] = (hypCounts[k] ?? 0) + 1;
          }
          for (final entry in spokenCounts.entries) {
            final extra = entry.value - (refCounts[entry.key] ?? 0);
            if (extra > 0) {
              targets += extra;
              final swallowed = entry.value - (hypCounts[entry.key] ?? 0);
              halluc += swallowed.clamp(0, extra);
            }
          }
        } else {
          for (final ow in origWords) {
            if (ow is! String || ow.trim().isEmpty) continue;
            final ok = normalizeRecitationText(ow).tokens.firstOrNull?.key;
            if (ok == null || ok.isEmpty) continue;
            if (spokenSet.contains(ok)) continue;
            targets++;
            if (hypSet.contains(ok)) {
              halluc++;
            }
          }
        }
        for (final bk in bKeys) {
          final st = bucket(cfgId, bk);
          st.ttsErrClips++;
          st.ttsErrTargets += targets;
          st.ttsErrHallucinated += halluc;
          st.decodeMsSum += decodeMs;
          st.decodeCount++;
        }
      }
      continue;
    }

    if (kind.startsWith('pert_')) {
      final idxStr = kind.substring(5).split('_').first;
      final pertIdx = int.tryParse(idxStr);
      final perts = (row['perturbations'] as List<Object?>?) ?? const [];
      if (pertIdx == null || pertIdx >= perts.length) continue;
      final pert = perts[pertIdx]! as Map<String, Object?>;
      final pertType = pert['error_type'] as String? ?? '';
      final origList = (pert['original_words'] as List<Object?>?) ?? const [];
      final repList = (pert['replacement_words'] as List<Object?>?) ?? const [];
      final hypKeyList = hypKeys;
      final hypSet = hypKeyList.toSet();
      final hypCounts = <String, int>{};
      for (final k in hypKeyList) {
        hypCounts[k] = (hypCounts[k] ?? 0) + 1;
      }
      final refCounts = <String, int>{};
      for (final k in expKeys) {
        refCounts[k] = (refCounts[k] ?? 0) + 1;
      }

      if (pertType == 'substitution_phonetic' ||
          pertType == 'substitution_random') {
        var edits = 0;
        var halluc = 0;
        for (final rw in repList) {
          if (rw is! String || rw.trim().isEmpty) continue;
          final rk = normalizeRecitationText(rw).tokens.firstOrNull?.key;
          if (rk == null || rk.isEmpty) continue;
          edits++;
          // Hallucinated if the distractor word appeared more times than in
          // the true audio reference (normally 0 times).
          if ((hypCounts[rk] ?? 0) > (refCounts[rk] ?? 0)) {
            halluc++;
          }
        }
        for (final bk in bKeys) {
          final st = bucket(cfgId, bk);
          st.subEditsTotal += edits;
          st.subHallucinated += halluc;
          st.decodeMsSum += decodeMs;
          st.decodeCount++;
          if (pertType == 'substitution_phonetic') {
            st.subPhoneticTotal += edits;
            st.subPhoneticHallucinated += halluc;
          } else {
            st.subRandomTotal += edits;
            st.subRandomHallucinated += halluc;
          }
        }
      } else if (pertType == 'preposition_mutate') {
        final baseCounts = baselineCountsByKey['$clipId::$mode'];
        var edits = 0;
        var halluc = 0;
        var rawHalluc = 0;
        final n = origList.length >= repList.length
            ? origList.length
            : repList.length;
        for (var i = 0; i < n; i++) {
          final origW = i < origList.length
              ? (origList[i] as String? ?? '')
              : '';
          final repW = i < repList.length ? (repList[i] as String? ?? '') : '';
          if (origW.isEmpty && repW.isNotEmpty) {
            // Inserted distractor preposition into reference.
            final rk = normalizeRecitationText(repW).tokens.firstOrNull?.key;
            if (rk == null || rk.isEmpty) continue;
            edits++;
            final hypN = hypCounts[rk] ?? 0;
            final refN = refCounts[rk] ?? 0;
            final baseN = baseCounts?[rk] ?? 0;
            final threshold = refN > baseN ? refN : baseN;
            if (hypN > refN) rawHalluc++;
            if (hypN > threshold) halluc++;
          } else if (origW.isNotEmpty && repW.isEmpty) {
            // Deleted true preposition from reference.
            final ok = normalizeRecitationText(origW).tokens.firstOrNull?.key;
            if (ok == null || ok.isEmpty) continue;
            edits++;
            final hypN = hypCounts[ok] ?? 0;
            final refN = refCounts[ok] ?? 0;
            if (hypN < refN) rawHalluc++;
            if (baseCounts != null) {
              if ((baseCounts[ok] ?? 0) > hypN) halluc++;
            } else if (hypN < refN || !hypSet.contains(ok)) {
              halluc++;
            }
          }
        }
        for (final bk in bKeys) {
          final st = bucket(cfgId, bk);
          st.prepEditsTotal += edits;
          st.prepHallucinated += halluc;
          st.prepRawHallucinated += rawHalluc;
          st.decodeMsSum += decodeMs;
          st.decodeCount++;
        }
      }
    }
  }

  final report = <String, Object>{};
  for (final entry in configs.entries) {
    final bucketsJson = <String, Object>{};
    for (final bEntry in entry.value.entries) {
      bucketsJson[bEntry.key] = bEntry.value.toJson();
    }
    // Evaluate constraints on all::offline and all::stream where present.
    final checks = <String, bool>{};
    for (final mode in ['offline', 'stream']) {
      final st = entry.value['all::$mode'];
      if (st == null) continue;
      final j = st.toJson();
      final subOk = (j['sub_hallucination_rate']! as double) <= maxSubHalluc;
      final prepOk = (j['prep_hallucination_rate']! as double) <= maxPrepHalluc;
      final regOk = (j['common_word_regression']! as double) <= maxCommonReg;
      checks[mode] = subOk && prepOk && regOk;
    }
    report[entry.key] = {
      'constraints_ok': checks,
      'buckets': bucketsJson,
    };
  }

  final encoded = const JsonEncoder.withIndent('  ').convert(report);
  if (outPath != null && outPath.isNotEmpty) {
    File(outPath)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('$encoded\n');
    print('Wrote score report to $outPath');
  } else {
    print(encoded);
  }
}

Future<void> main(List<String> args) async {
  final parser = ArgParser()
    ..addCommand(
      'prepare-jobs',
      ArgParser()
        ..addOption('manifest', mandatory: true)
        ..addOption('out', mandatory: true)
        ..addOption(
          'mode',
          defaultsTo: 'both',
          allowed: ['offline', 'stream', 'both'],
        )
        ..addOption('split')
        ..addOption('max-terms', defaultsTo: '384')
        ..addFlag('sliding-window', defaultsTo: true)
        ..addFlag('include-unboosted'),
    )
    ..addCommand(
      'score',
      ArgParser()
        ..addOption('manifest', mandatory: true)
        ..addOption('results', mandatory: true)
        ..addOption('baseline')
        ..addOption('out')
        ..addOption('max-sub-halluc', defaultsTo: '0.02')
        ..addOption('max-prep-halluc', defaultsTo: '0.02')
        ..addOption('max-common-reg', defaultsTo: '0.001'),
    );

  final results = parser.parse(args);
  switch (results.command?.name) {
    case 'prepare-jobs':
      await _cmdPrepareJobs(results.command!);
    case 'score':
      _cmdScore(results.command!);
    default:
      stderr.writeln('Usage: dart_bridge.dart <prepare-jobs|score> [options]');
      exit(2);
  }
}
