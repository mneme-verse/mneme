// Benchmark CLI for native GigaAM v4 (`libtranscribe.so`) + Silero VAD.
//
// Runs real 16 kHz mono PCM16 WAV files through the repository's real
// `VoiceActivityDetector`, `extractVocabularyFromNormalized`, and
// `TranscribeBindings` to measure:
//   - clean-read word accuracy / WER / false alarms
//   - perturbed-reference anti-hallucination rate (mutated distractors and
//     inserted/deleted single-letter prepositions against unchanged audio)
//   - latency / real-time factor (RTF)
//
// Example:
//   dart run tool/gigaam_benchmark.dart \
//     --lib /tmp/mneme-bench/build-v2/transcribe/src/libtranscribe.so \
//     --model /tmp/mneme-bench/gigaam-v4-e2e-rnnt-Q8_0.gguf \
//     --vad /tmp/mneme-bench/silero-vad-v6.2-F32.gguf \
//     --wav /tmp/mneme-bench/audio/sample_16k.wav \
//     --ref /tmp/mneme-bench/refs/sample.txt \
//     --perturbed /tmp/mneme-bench/refs/sample_perturbed.txt \
//     --threads 4
// ignore_for_file: avoid_print
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';

import 'package:args/args.dart';
import 'package:mneme/recitation/engine/transcribe_bindings.dart';
import 'package:mneme/recitation/engine/voice_activity_detector.dart';
import 'package:mneme/recitation/matcher.dart';
import 'package:mneme/recitation/normalized_text.dart';

Float32List _readWavFloat32(String path) {
  final bytes = File(path).readAsBytesSync();
  final data = ByteData.sublistView(bytes);
  var offset = 12;
  while (offset + 8 <= bytes.length) {
    final id = String.fromCharCodes(bytes.sublist(offset, offset + 4));
    final size = data.getUint32(offset + 4, Endian.little);
    if (id == 'data') {
      final start = offset + 8;
      final end = (start + size).clamp(start, bytes.length);
      final count = (end - start) ~/ 2;
      final out = Float32List(count);
      for (var i = 0; i < count; i++) {
        out[i] = data.getInt16(start + i * 2, Endian.little) / 32768.0;
      }
      return out;
    }
    offset += 8 + size + (size.isOdd ? 1 : 0);
  }
  throw FormatException('No data chunk found in WAV: $path');
}

List<Float32List> _segmentWithVad(
  TranscribeBindings bindings,
  String vadPath,
  Float32List pcm,
) {
  final (status, vadModel, vadSession) = bindings.openVadSession(vadPath);
  if (status != TranscribeBindings.statusOk || vadSession == ffi.nullptr) {
    throw StateError('Failed to open Silero VAD ($status): $vadPath');
  }
  try {
    final vad = VoiceActivityDetector(
      scoreFrame: (frame) {
        final (fs, probs) = bindings.vadStreamFeed(vadSession, frame);
        if (fs != TranscribeBindings.statusOk || probs.isEmpty) return 0;
        return probs.last;
      },
      onReset: () => bindings.vadStreamReset(vadSession),
    );
    final segments = vad.accept(pcm).toList();
    final tail = vad.flush();
    if (tail != null && tail.isNotEmpty) {
      segments.add(tail);
    }
    return segments;
  } finally {
    bindings.freeVadSession(vadModel, vadSession);
  }
}

void main(List<String> args) {
  final parser = ArgParser()
    ..addOption('lib', mandatory: true, help: 'Path to libtranscribe.so')
    ..addOption('model', mandatory: true, help: 'Path to GigaAM GGUF model')
    ..addOption('vad', help: 'Optional path to Silero VAD GGUF model')
    ..addOption('wav', mandatory: true, help: 'Path to 16 kHz mono PCM16 WAV')
    ..addOption('ref', mandatory: true, help: 'Path to clean reference text')
    ..addOption('perturbed', help: 'Optional path to perturbed reference text')
    ..addOption('threads', defaultsTo: '4', help: 'CPU threads for session')
    ..addOption('language', defaultsTo: 'ru', help: 'Language code hint')
    ..addOption(
      'skip-segments',
      defaultsTo: '0',
      help: 'Skip leading VAD segments',
    )
    ..addOption(
      'max-segments',
      defaultsTo: '0',
      help: 'Limit VAD segments (0=all)',
    )
    ..addFlag(
      'bias',
      defaultsTo: true,
      help: 'Enable ContextGraph',
    )
    ..addFlag(
      'stream',
      help: 'Use native streaming API (streamBegin/Feed/Finalize)',
    )
    ..addOption(
      'chunk-ms',
      defaultsTo: '100',
      help: 'PCM feed chunk size in milliseconds for --stream mode',
    )
    ..addFlag('print-text', help: 'Print full decoded transcript');

  final opts = parser.parse(args);
  final libPath = opts['lib'] as String;
  final modelPath = opts['model'] as String;
  final vadPath = opts['vad'] as String?;
  final wavPath = opts['wav'] as String;
  final refText = File(opts['ref'] as String).readAsStringSync().trim();
  final perturbedPath = opts['perturbed'] as String?;
  final threads = int.parse(opts['threads'] as String);
  final language = opts['language'] as String;
  final skipSegments = int.parse(opts['skip-segments'] as String);
  final maxSegments = int.parse(opts['max-segments'] as String);
  final useBias = opts['bias'] as bool;
  final useStream = opts['stream'] as bool;
  final chunkMs = int.parse(opts['chunk-ms'] as String);
  final printText = opts['print-text'] as bool;

  final bindings = TranscribeBindings.fromLibrary(
    ffi.DynamicLibrary.open(libPath),
  );
  final pcm = _readWavFloat32(wavPath);
  final audioSec = pcm.length / 16000.0;

  var segments = (!useStream && vadPath != null && vadPath.isNotEmpty)
      ? _segmentWithVad(bindings, vadPath, pcm)
      : <Float32List>[pcm];
  if (skipSegments > 0 && skipSegments < segments.length) {
    segments = segments.sublist(skipSegments);
  }
  if (maxSegments > 0 && maxSegments < segments.length) {
    segments = segments.sublist(0, maxSegments);
  }
  final segSamples = segments.fold<int>(0, (acc, s) => acc + s.length);
  final segSec = segSamples / 16000.0;

  final (openStatus, session) = bindings.openSession(
    modelPath,
    nThreads: threads,
  );
  if (openStatus != TranscribeBindings.statusOk || session == ffi.nullptr) {
    stderr.writeln(
      'Failed to open model: ${bindings.statusString(openStatus)}',
    );
    exit(1);
  }

  (String, int, int, int?) runStream(Float32List input, List<String> vocab) {
    final chunkSamples = (16000 * chunkMs ~/ 1000).clamp(1, input.length);
    final sw = Stopwatch()..start();
    final beginSt = bindings.streamBegin(
      session,
      vocabulary: vocab,
      language: language,
    );
    if (beginSt != TranscribeBindings.statusOk) {
      throw StateError(
        'transcribe_stream_begin failed: ${bindings.statusString(beginSt)}',
      );
    }
    var lastText = '';
    var partialUpdates = 0;
    int? ttftMs;
    for (var offset = 0; offset < input.length; offset += chunkSamples) {
      final end = (offset + chunkSamples).clamp(0, input.length);
      final slice = Float32List.sublistView(input, offset, end);
      final feedSt = bindings.streamFeed(session, slice);
      if (feedSt != TranscribeBindings.statusOk) {
        throw StateError(
          'transcribe_stream_feed failed: ${bindings.statusString(feedSt)}',
        );
      }
      final current = bindings.streamText(session).trim();
      if (current.isNotEmpty && current != lastText) {
        lastText = current;
        partialUpdates++;
        ttftMs ??= sw.elapsedMilliseconds;
      }
    }
    final finSt = bindings.streamFinalize(session);
    if (finSt != TranscribeBindings.statusOk) {
      throw StateError(
        'transcribe_stream_finalize failed: ${bindings.statusString(finSt)}',
      );
    }
    final finalText = bindings.streamText(session).trim();
    sw.stop();
    return (finalText, sw.elapsedMilliseconds, partialUpdates, ttftMs);
  }

  try {
    final normalizedRef = normalizeRecitationText(refText);
    final refVocab = useBias
        ? extractVocabularyFromNormalized(normalizedRef)
        : const <String>[];
    String transcript;
    int elapsedMs;
    var streamInfo = '';
    if (useStream) {
      final (text, ms, updates, ttftMs) = runStream(pcm, refVocab);
      transcript = text;
      elapsedMs = ms;
      streamInfo =
          ' mode=stream chunk=${chunkMs}ms partials=$updates '
          'ttft=${ttftMs ?? -1}ms';
    } else {
      final sw = Stopwatch()..start();
      final parts = <String>[];
      for (final seg in segments) {
        final st = bindings.run(
          session,
          seg,
          vocabulary: refVocab,
          language: language,
        );
        if (st != TranscribeBindings.statusOk) {
          throw StateError(
            'transcribe_run failed: ${bindings.statusString(st)}',
          );
        }
        final t = bindings.fullText(session).trim();
        if (t.isNotEmpty) parts.add(t);
      }
      sw.stop();
      transcript = parts.join(' ');
      elapsedMs = sw.elapsedMilliseconds;
      streamInfo = ' mode=offline';
    }
    final hypKeys = normalizeRecitationText(
      transcript,
    ).tokens.map((t) => t.key).toList();
    final expKeys = normalizedRef.tokens.map((t) => t.key).toList();
    final alignment = alignRecitation(
      expectedKeys: expKeys,
      hypothesisKeys: hypKeys,
    );
    final wrong = alignment.words
        .where((w) => w.verdict == WordVerdict.wrong)
        .length;
    final rtf = segSec > 0 ? (elapsedMs / 1000.0) / segSec : 0.0;

    print(
      'segments=${segments.length} audio=${audioSec.toStringAsFixed(1)}s '
      'speech=${segSec.toStringAsFixed(1)}s time=${elapsedMs}ms '
      'RTF=${rtf.toStringAsFixed(3)}$streamInfo '
      'bias=$useBias vocab=${refVocab.length} '
      'matched=${alignment.matchedWords}/${expKeys.length} wrong=$wrong '
      'extra=${alignment.extraWords}',
    );
    if (printText) {
      print('TRANSCRIPT: $transcript');
      for (final w in alignment.words) {
        if (w.verdict == WordVerdict.wrong) {
          final expected = normalizedRef.tokens[w.tokenIndex].surface;
          print(
            '  WRONG[${w.tokenIndex}]: exp="$expected" '
            'heard="${w.heard ?? "<skip>"}"',
          );
        }
      }
    }

    if (perturbedPath != null && perturbedPath.isNotEmpty && useBias) {
      final pertText = File(perturbedPath).readAsStringSync().trim();
      final normPert = normalizeRecitationText(pertText);
      final pertVocab = extractVocabularyFromNormalized(normPert);
      String pertTranscript;
      if (useStream) {
        pertTranscript = runStream(pcm, pertVocab).$1;
      } else {
        final pertParts = <String>[];
        for (final seg in segments) {
          final st = bindings.run(
            session,
            seg,
            vocabulary: pertVocab,
            language: language,
          );
          if (st != TranscribeBindings.statusOk) {
            throw StateError(
              'transcribe_run failed: ${bindings.statusString(st)}',
            );
          }
          final t = bindings.fullText(session).trim();
          if (t.isNotEmpty) pertParts.add(t);
        }
        pertTranscript = pertParts.join(' ');
      }
      final pertHypKeys = normalizeRecitationText(
        pertTranscript,
      ).tokens.map((t) => t.key).toList();
      final pertAlign = alignRecitation(
        expectedKeys: expKeys,
        hypothesisKeys: pertHypKeys,
      );
      final pertWrong = pertAlign.words
          .where((w) => w.verdict == WordVerdict.wrong)
          .length;
      final pertVsMut = alignRecitation(
        expectedKeys: normPert.tokens.map((t) => t.key).toList(),
        hypothesisKeys: pertHypKeys,
      );
      print(
        'PERTURBED: matched_true=${pertAlign.matchedWords}/${expKeys.length} '
        'wrong_vs_true=$pertWrong '
        'matched_mutated=${pertVsMut.matchedWords}/${normPert.tokens.length}',
      );
      if (printText) {
        print('PERTURBED_TRANSCRIPT: $pertTranscript');
      }
    }
  } finally {
    bindings.freeSession(session);
  }
}
