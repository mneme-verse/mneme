const _enDashLanguages = {'cs', 'de', 'hu', 'no', 'sl'};

const _doubleQuotePairs = <String, (String open, String close)>{
  'cs': ('„', '“'),
  'de': ('„', '“'),
  'en': ('“', '”'),
  'hu': ('„', '”'),
  'no': ('«', '»'),
  'pt': ('“', '”'),
  'ru': ('«', '»'),
  'sl': ('„', '“'),
};

const _namedHtmlEntities = <String, String>{
  'nbsp': ' ',
  'amp': '&',
  'lt': '<',
  'gt': '>',
  'quot': '"',
  'apos': "'",
  'mdash': '\u2014',
  'ndash': '\u2013',
  'hellip': '\u2026',
  'laquo': '\u00AB',
  'raquo': '\u00BB',
  'ldquo': '\u201C',
  'rdquo': '\u201D',
  'lsquo': '\u2018',
  'rsquo': '\u2019',
  'bdquo': '\u201E',
  'eacute': '\u00E9',
  'egrave': '\u00E8',
  'ecirc': '\u00EA',
  'euml': '\u00EB',
  'aacute': '\u00E1',
  'agrave': '\u00E0',
  'acirc': '\u00E2',
  'auml': '\u00E4',
  'oacute': '\u00F3',
  'ograve': '\u00F2',
  'ocirc': '\u00F4',
  'ouml': '\u00F6',
  'uacute': '\u00FA',
  'ugrave': '\u00F9',
  'ucirc': '\u00FB',
  'uuml': '\u00FC',
  'iacute': '\u00ED',
  'igrave': '\u00EC',
  'icirc': '\u00EE',
  'iuml': '\u00EF',
  'ccedil': '\u00E7',
  'ntilde': '\u00F1',
  'szlig': '\u00DF',
  'Eacute': '\u00C9',
  'Auml': '\u00C4',
  'Ouml': '\u00D6',
  'Uuml': '\u00DC',
  'copy': '\u00A9',
  'deg': '\u00B0',
  'times': '\u00D7',
  'minus': '\u2212',
  'sect': '\u00A7',
};

final _lineEndingPattern = RegExp(r'\r\n?');
final _invisibleCharsPattern = RegExp(r'[\u00AD\u200B\u200C\u200D\uFEFF]');
final _horizontalWhitespacePattern = RegExp(
  r'[\u00A0\u2000-\u200A\u202F\u205F\u3000\t]',
);
final _htmlEntityPattern = RegExp('&(#[xX][0-9a-fA-F]+|#[0-9]+|[a-zA-Z]+);');
final _trailingSpacesPattern = RegExp(r' +$', multiLine: true);
final _multiSpacePattern = RegExp(r'(?<=\S) {2,}');

final _exclSpaceTwoDotsPattern = RegExp(r'([!?]) \.\.(?!\.)');
final _dotSpaceTwoDotsPattern = RegExp(r'(?<!\.)\. \.\.(?!\.)');
final _spacedEllipsisPattern = RegExp(r'(?<!\. )\. \. \.(?! ?\.)');
final _ruExclThreeDotsPattern = RegExp(r'([!?])\.\.\.(?!\.)');
final _threeDotsPattern = RegExp(r'(?<!\.)\.\.\.(?!\.)');

final _multiHyphenPattern = RegExp('(?<!-)-{2,4}(?!-)');
final _spacedHyphenPattern = RegExp(r"(?<=[^'\u2019\d\s]) - (?=[^\d\s])");
final _bolHyphenPattern = RegExp(r'^- (?=[^\d\s])', multiLine: true);
final _eolHyphenPattern = RegExp(r"(?<=[^'\u2019\d\s]) -$", multiLine: true);

final _ruBolEnDashPattern = RegExp(r'^\u2013 ', multiLine: true);
final _ruEolEnDashPattern = RegExp(r' \u2013$', multiLine: true);

final _spaceCloseQuotePattern = RegExp(
  r'(?<=\S) "(?=$|[:;.,!?’—–])',
  multiLine: true,
);
final _bolOpenQuoteSpacePattern = RegExp(
  r'^" (?=\p{L})',
  multiLine: true,
  unicode: true,
);
final _openQuotePattern = RegExp(
  r'(^|[\s(\[/—–‘])"(?=[^\s,.!?;:\)\]\n])',
  multiLine: true,
);
final _closeQuotePattern = RegExp(
  r'(?<=[^\s(\[\n])"(?=$|[\s,.!?;:\)\]/—–’])',
  multiLine: true,
);

final _innerApostrophePattern = RegExp(r"(?<=\p{L})'(?=\p{L})", unicode: true);
final _trailingApostrophePattern = RegExp(
  r"(?<=\p{L})'(?=$|[\s,.;:!?)—–»”\]])",
  multiLine: true,
  unicode: true,
);
final _enLeadingElisionPattern = RegExp(
  r"(^|[\s(\[—–“«])'(?=(?:tis|twas|twere|twill|twould|neath|mid|midst|mong|mongst|gainst|round|bout|cause|em|til|cept|fore|t|d|ll|re|s|ve)\b)",
  caseSensitive: false,
  multiLine: true,
);

final _ruPunctEmDashPattern = RegExp(r'([,;:!?.…»”\)\]])—');
final _ruCloseLeftQuoteEmDashPattern = RegExp(r'(?<=\S)“—');
final _ruEmDashAfterSpacePattern = RegExp(
  r'(^|\s)—(?=[\p{L}«„(])',
  multiLine: true,
  unicode: true,
);
final _ruWordEmDashSpacePattern = RegExp(
  r'(?<=\p{L}{2})—(?=\s|$)',
  multiLine: true,
  unicode: true,
);
final _ruWordEmDashWordPattern = RegExp(
  r'(?<=\p{L}{2})—(?=\p{L}{2})',
  unicode: true,
);

final _openParenSpacePattern = RegExp(r'\( +(?=\S)');
final _closeParenSpacePattern = RegExp(r'(?<=\S) +\)');
final _openGuillemetSpacePattern = RegExp(r'« +(?=\S)');
final _closeGuillemetSpacePattern = RegExp(r'(?<=\S) +»');
final _spaceBeforePunctPattern = RegExp(r'(?<=[^\s—–]) +([,;:!?])');
final _spaceBeforeDotPattern = RegExp(
  r'(?<=[^\s.!?—–]) +\.(?=[\s,;:\)\]\?»”]|$)',
  multiLine: true,
);

String _decodeHtmlEntity(Match match) {
  final raw = match.group(0)!;
  final body = match.group(1)!;
  if (body.startsWith('#x') || body.startsWith('#X')) {
    final codePoint = int.tryParse(body.substring(2), radix: 16);
    if (codePoint != null &&
        codePoint >= 0x20 &&
        codePoint <= 0x10FFFF &&
        !(codePoint >= 0xD800 && codePoint <= 0xDFFF)) {
      return String.fromCharCode(codePoint);
    }
    return raw;
  }
  if (body.startsWith('#')) {
    final codePoint = int.tryParse(body.substring(1));
    if (codePoint != null &&
        codePoint >= 0x20 &&
        codePoint <= 0x10FFFF &&
        !(codePoint >= 0xD800 && codePoint <= 0xDFFF)) {
      return String.fromCharCode(codePoint);
    }
    return raw;
  }
  return _namedHtmlEntities[body] ?? raw;
}

/// Normalizes typographic defects in PoeTree poem text for [langCode].
///
/// The transformation is language-aware (dash style, quote pairs, Russian
/// `!..`/`?..` and em-dash spacing, English leading elisions), preserves
/// poetic/editorial conventions (4+ dot runs, masked surnames like `Г—ю`,
/// literal `<...>` brackets, Russian backtick stress marks, numeric ranges),
/// and is idempotent.
String normalizePoemTypography(String text, {required String langCode}) {
  if (text.isEmpty) return '';

  // 1. Line endings, invisible characters, horizontal whitespace, HTML entities
  var result = text
      .replaceAll(_lineEndingPattern, '\n')
      .replaceAll(_invisibleCharsPattern, '')
      .replaceAll(_horizontalWhitespacePattern, ' ');
  if (result.contains('&')) {
    result = result
        .replaceAllMapped(_htmlEntityPattern, _decodeHtmlEntity)
        .replaceAll(_horizontalWhitespacePattern, ' ');
  }
  result = result
      .replaceAll(_trailingSpacesPattern, '')
      .replaceAll(_multiSpacePattern, ' ');

  // 2. Ellipses
  if (result.contains('.')) {
    result = result
        .replaceAllMapped(_exclSpaceTwoDotsPattern, (m) => '${m[1]}..')
        .replaceAll(_dotSpaceTwoDotsPattern, '…')
        .replaceAll(_spacedEllipsisPattern, '…');
    if (langCode == 'ru') {
      result = result.replaceAllMapped(
        _ruExclThreeDotsPattern,
        (m) => '${m[1]}..',
      );
    }
    result = result.replaceAll(_threeDotsPattern, '…');
  }

  // 3. Dashes
  if (result.contains('\u2015')) {
    result = result.replaceAll('\u2015', '—');
  }
  if (result.contains('-')) {
    final dash = _enDashLanguages.contains(langCode) ? '–' : '—';
    result = result
        .replaceAll(_multiHyphenPattern, '—')
        .replaceAll(_spacedHyphenPattern, ' $dash ')
        .replaceAll(_bolHyphenPattern, '$dash ')
        .replaceAll(_eolHyphenPattern, ' $dash');
  }
  if (langCode == 'ru' && result.contains('\u2013')) {
    result = result
        .replaceAll(' \u2013 ', ' — ')
        .replaceAll(_ruBolEnDashPattern, '— ')
        .replaceAll(_ruEolEnDashPattern, ' —');
  }

  // 4. Quotes and apostrophes
  final (openQuote, closeQuote) = _doubleQuotePairs[langCode] ?? ('“', '”');
  if (result.contains('<<') || result.contains('>>')) {
    result = result.replaceAll('<<', '«').replaceAll('>>', '»');
  }
  if (result.contains('``') || result.contains("''")) {
    result = result.replaceAll('``', openQuote).replaceAll("''", closeQuote);
  }
  if (result.contains('"')) {
    result = result
        .replaceAll(_spaceCloseQuotePattern, closeQuote)
        .replaceAll(_bolOpenQuoteSpacePattern, openQuote)
        .replaceAllMapped(_openQuotePattern, (m) => '${m[1]}$openQuote')
        .replaceAll(_closeQuotePattern, closeQuote);
  }
  if (result.contains("'")) {
    result = result
        .replaceAll(_innerApostrophePattern, '’')
        .replaceAll(_trailingApostrophePattern, '’');
    if (langCode == 'en') {
      result = result.replaceAllMapped(
        _enLeadingElisionPattern,
        (m) => '${m[1]}’',
      );
    }
  }

  // 5. Russian em-dash spacing (after quotes so »— and “— are handled)
  if (langCode == 'ru' && result.contains('—')) {
    result = result
        .replaceAllMapped(_ruPunctEmDashPattern, (m) => '${m[1]} —')
        .replaceAll(_ruCloseLeftQuoteEmDashPattern, '“ —')
        .replaceAllMapped(_ruEmDashAfterSpacePattern, (m) => '${m[1]}— ')
        .replaceAll(_ruWordEmDashSpacePattern, ' —')
        .replaceAll(_ruWordEmDashWordPattern, ' — ');
  }

  // 6. Erroneous spaces inside brackets/guillemets and before punctuation
  if (result.contains('(')) {
    result = result.replaceAll(_openParenSpacePattern, '(');
  }
  if (result.contains(')')) {
    result = result.replaceAll(_closeParenSpacePattern, ')');
  }
  if (result.contains('«')) {
    result = result.replaceAll(_openGuillemetSpacePattern, '«');
  }
  if (result.contains('»')) {
    result = result.replaceAll(_closeGuillemetSpacePattern, '»');
  }
  result = result.replaceAllMapped(_spaceBeforePunctPattern, (m) => m[1]!);
  if (result.contains(' .')) {
    result = result.replaceAll(_spaceBeforeDotPattern, '.');
  }

  return result
      .replaceAll(_multiSpacePattern, ' ')
      .replaceAll(_trailingSpacesPattern, '');
}
