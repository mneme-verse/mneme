import 'dart:convert';
import 'dart:typed_data';

import 'package:mneme/features/import/user_poem_utils.dart';

/// Unicode code points for Windows-1251 bytes `0x80` through `0xFF`.
const List<int> _cp1251Table = <int>[
  0x0402, 0x0403, 0x201A, 0x0453, 0x201E, 0x2026, 0x2020, 0x2021, // 80-87
  0x20AC, 0x2030, 0x0409, 0x2039, 0x040A, 0x040C, 0x040B, 0x040F, // 88-8F
  0x0452, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, // 90-97
  0x0098, 0x2122, 0x0459, 0x203A, 0x045A, 0x045C, 0x045B, 0x045F, // 98-9F
  0x00A0, 0x040E, 0x045E, 0x0408, 0x00A4, 0x0490, 0x00A6, 0x00A7, // A0-A7
  0x0401, 0x00A9, 0x0404, 0x00AB, 0x00AC, 0x00AD, 0x00AE, 0x0407, // A8-AF
  0x00B0, 0x00B1, 0x0406, 0x0456, 0x0491, 0x00B5, 0x00B6, 0x00B7, // B0-B7
  0x0451, 0x2116, 0x0454, 0x00BB, 0x0458, 0x0405, 0x0455, 0x0457, // B8-BF
  0x0410, 0x0411, 0x0412, 0x0413, 0x0414, 0x0415, 0x0416, 0x0417, // C0-C7
  0x0418, 0x0419, 0x041A, 0x041B, 0x041C, 0x041D, 0x041E, 0x041F, // C8-CF
  0x0420, 0x0421, 0x0422, 0x0423, 0x0424, 0x0425, 0x0426, 0x0427, // D0-D7
  0x0428, 0x0429, 0x042A, 0x042B, 0x042C, 0x042D, 0x042E, 0x042F, // D8-DF
  0x0430, 0x0431, 0x0432, 0x0433, 0x0434, 0x0435, 0x0436, 0x0437, // E0-E7
  0x0438, 0x0439, 0x043A, 0x043B, 0x043C, 0x043D, 0x043E, 0x043F, // E8-EF
  0x0440, 0x0441, 0x0442, 0x0443, 0x0444, 0x0445, 0x0446, 0x0447, // F0-F7
  0x0448, 0x0449, 0x044A, 0x044B, 0x044C, 0x044D, 0x044E, 0x044F, // F8-FF
];

String _decodeCp1251(Uint8List bytes) {
  final codeUnits = List<int>.filled(bytes.length, 0);
  for (var i = 0; i < bytes.length; i++) {
    final b = bytes[i];
    codeUnits[i] = b < 0x80 ? b : _cp1251Table[b - 0x80];
  }
  return String.fromCharCodes(codeUnits);
}

/// Decodes raw text bytes using UTF-8 (stripping an optional BOM) with a
/// pure-Dart Windows-1251 fallback, normalizing line endings to `\n`.
String decodeTextBytes(Uint8List bytes, {String? charsetHint}) {
  final normalizedHint = charsetHint?.trim().toLowerCase() ?? '';
  String decoded;
  if (normalizedHint == 'windows-1251' ||
      normalizedHint == 'cp1251' ||
      normalizedHint == 'win-1251' ||
      normalizedHint == 'win1251') {
    decoded = _decodeCp1251(bytes);
  } else {
    var payload = bytes;
    if (payload.length >= 3 &&
        payload[0] == 0xEF &&
        payload[1] == 0xBB &&
        payload[2] == 0xBF) {
      payload = Uint8List.sublistView(payload, 3);
    }
    try {
      decoded = utf8.decode(payload);
    } on FormatException {
      decoded = _decodeCp1251(payload);
    }
  }
  return decoded.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
}

String _stripQuotes(String raw) {
  final trimmed = raw.trim();
  if (trimmed.length >= 2) {
    final first = trimmed[0];
    final last = trimmed[trimmed.length - 1];
    if ((first == '"' && last == '"') || (first == "'" && last == "'")) {
      return trimmed.substring(1, trimmed.length - 1).trim();
    }
  }
  return trimmed;
}

String _titleFromFileName(String fileName) {
  final base = fileName.replaceAll(r'\', '/').split('/').last;
  final dot = base.lastIndexOf('.');
  final stem = dot > 0 ? base.substring(0, dot) : base;
  return stem.replaceAll('_', ' ').trim();
}

final RegExp _markdownHeadingPattern = RegExp(r'^#\s+(.+)$');

/// Parses an imported `.txt` or `.md` file into a prefilled
/// [ImportedWorkDraft], extracting optional YAML frontmatter (`title`,
/// `author`, `year`, `lang`/`language`), a leading `# Heading`, or falling back
/// to [fileName] for the title.
ImportedWorkDraft parseImportedTextFile({
  required String fileName,
  required Uint8List bytes,
  String? charsetHint,
}) {
  var text = decodeTextBytes(bytes, charsetHint: charsetHint);
  var title = '';
  var author = '';
  var year = '';
  String? frontmatterLang;

  if (text.startsWith('---\n')) {
    final closingDash = text.indexOf('\n---', 4);
    final closingDots = text.indexOf('\n...', 4);
    var endIdx = -1;
    if (closingDash != -1 && closingDots != -1) {
      endIdx = closingDash < closingDots ? closingDash : closingDots;
    } else if (closingDash != -1) {
      endIdx = closingDash;
    } else if (closingDots != -1) {
      endIdx = closingDots;
    }
    if (endIdx != -1) {
      final header = text.substring(4, endIdx);
      final afterMarker = endIdx + 4;
      final restStart = afterMarker < text.length && text[afterMarker] == '\n'
          ? afterMarker + 1
          : afterMarker;
      final isValidBlock =
          afterMarker == text.length ||
          (afterMarker < text.length && text[afterMarker] == '\n');
      if (isValidBlock) {
        for (final line in header.split('\n')) {
          final colon = line.indexOf(':');
          if (colon <= 0) continue;
          final key = line.substring(0, colon).trim().toLowerCase();
          final value = _stripQuotes(line.substring(colon + 1));
          if (value.isEmpty) continue;
          switch (key) {
            case 'title':
              title = value;
            case 'author':
              author = value;
            case 'year':
            case 'date':
              year = value;
            case 'lang':
            case 'language':
              final code = value.toLowerCase();
              if (code == 'ru' || code.startsWith('ru-') || code == 'russian') {
                frontmatterLang = 'ru';
              } else if (code == 'en' ||
                  code.startsWith('en-') ||
                  code == 'english') {
                frontmatterLang = 'en';
              }
          }
        }
        text = text.substring(restStart);
      }
    }
  }

  var body = normalizeImportedBody(text);
  if (title.isEmpty && body.isNotEmpty) {
    final lines = body.split('\n');
    final match = _markdownHeadingPattern.firstMatch(lines.first.trim());
    if (match != null) {
      title = match.group(1)!.trim();
      body = normalizeImportedBody(lines.skip(1).join('\n'));
    }
  }

  if (title.isEmpty) {
    title = _titleFromFileName(fileName);
  }

  final cleaned = cleanImportedMetadata(
    ImportedWorkDraft(
      title: title,
      author: author,
      year: year,
      body: body,
    ),
  );
  final language =
      frontmatterLang ??
      detectPoemLanguage('${cleaned.title}\n${cleaned.body}');
  return cleaned.copyWith(language: language);
}
