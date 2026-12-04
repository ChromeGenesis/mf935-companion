library;

/// USSD reply formatting + menu parsing (SSOT).
///
/// Carriers do not all send the same USSD text. Some send `\n`, some
/// `\r\n`, some literal `\n`, some HTML `<br>`, some URL-encoded `%0A`,
/// and some lose the breaks entirely (`N100:4 10GB`). [formatUssdReply]
/// normalises those shapes; [parseUssdReply] turns the result into
/// readable text blocks and, when the session is still open, tappable
/// numbered options.
///
/// USSD itself is a plain-text GSM channel: a menu is a text string with
/// carrier-return breaks and numeric options. Nothing here invents
/// content; it only repairs how the text reached us.
import 'zte_utils.dart';

/// One piece of a parsed reply, in reading order.
sealed class UssdReplyBlock {
  const UssdReplyBlock();
}

/// A paragraph or line block shown as selectable text.
class UssdTextBlock extends UssdReplyBlock {
  final String text;
  const UssdTextBlock(this.text);
}

/// A numbered (or `*` / `#`) menu option. [key] is what gets typed into
/// the reply field when the block is tapped.
class UssdOptionBlock extends UssdReplyBlock {
  final String key;
  final String label;
  const UssdOptionBlock({required this.key, required this.label});
}

/// Parsed reply: text blocks and menu options in their original order.
class UssdReplyView {
  final List<UssdReplyBlock> blocks;
  const UssdReplyView(this.blocks);

  bool get hasOptions => blocks.any((b) => b is UssdOptionBlock);
}

/// Normalise a raw USSD reply for display.
///
/// Handles HTML break tags/entities, URL-encoded breaks, non-breaking
/// spaces, zero-width characters, literal `\n`, the firmware's lost
/// breaks, and runs of whitespace. Then hands the rest to
/// [sanitizeUssdText] so the existing live-captured repairs keep working.
String formatUssdReply(String raw) {
  if (raw.isEmpty) return '';
  var s = raw.trim();

  // Gateway envelope: USSD gateways often prefix the body with CON
  // (continue) or END (terminal). The modem UI never shows that token,
  // and it is not part of what the carrier wrote.
  s = s.replaceFirst(RegExp(r'^(CON|END)\s+'), '');

  // URL-encoded line breaks and spaces (some gateways encode the body).
  s = s
      .replaceAll(RegExp(r'%0[dD]%0[aA]'), '\n')
      .replaceAll(RegExp(r'%0[aA]'), '\n')
      .replaceAll(RegExp(r'%0[dD]'), '\n')
      .replaceAll('%20', ' ');

  // HTML breaks first, then list bullets, then any remaining tag.
  s = s
      .replaceAll(RegExp(r'<\s*br\s*/?\s*>', caseSensitive: false), '\n')
      .replaceAll(
        RegExp(r'</\s*(p|div|li|tr|h[1-6])\s*>', caseSensitive: false),
        '\n',
      )
      .replaceAll(RegExp(r'<\s*li[^>]*>', caseSensitive: false), '• ')
      .replaceAll(RegExp(r'</?\s*[a-zA-Z][^>]*>'), '');

  // Entities: numeric first, then the common named ones. `&amp;` is
  // applied by the named pass so `&amp;nbsp;` doesn't become a space
  // twice.
  s = s.replaceAllMapped(RegExp(r'&#(x?[0-9a-fA-F]+);'), (m) {
    final rawCode = m[1]!;
    final code = rawCode.startsWith('x') || rawCode.startsWith('X')
        ? int.tryParse(rawCode.substring(1), radix: 16)
        : int.tryParse(rawCode);
    return code == null ? m[0]! : String.fromCharCode(code);
  });
  s = s.replaceAllMapped(RegExp(r'&([a-zA-Z]+);'), (m) {
    return switch (m[1]!.toLowerCase()) {
      'nbsp' => ' ',
      'amp' => '&',
      'lt' => '<',
      'gt' => '>',
      'quot' => '"',
      'apos' => "'",
      'ndash' => '–',
      'mdash' => '—',
      'hellip' => '…',
      _ => m[0]!,
    };
  });

  // Existing repairs: real/literal breaks, stray controls, glued menus.
  s = sanitizeUssdText(s);

  // Space characters a carrier may use instead of a normal space.
  s = s
      .replaceAll('\u00A0', ' ')
      .replaceAll('\u2009', ' ')
      .replaceAll('\u202F', ' ')
      .replaceAll(RegExp(r'[\u200B-\u200D\uFEFF]'), '');

  // Lost breaks before punctuation menu markers. Only when the marker
  // is followed by a label (not a digit), so "1.5GB"/"N1.5" survive.
  // The space after the dot is optional: some carriers glue
  // "1.Data Plans" as tightly as "1. Data Plans".
  s = s.replaceAllMapped(
    RegExp(r'(?<![0-9\n])(\d{1,2})[.)]\s*(?=[A-Za-z*#₦$£€])'),
    (m) => '\n${m[1]}. ',
  );

  // Tidy spacing; the UI soft-wraps long lines.
  s = s
      .replaceAll(RegExp(r'[ \t]{2,}'), ' ')
      .replaceAll(RegExp(r'[ \t]+\n'), '\n')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n');
  return s.trim();
}

final _punctuatedOption = RegExp(r'^\s*(\d{1,2})\s*[.)\]:\-]\s*(.+)$');
final _spacedOption = RegExp(r'^\s*(\d{1,2})\s+(.+)$');
final _navigationOption = RegExp(
  r'^\s*([*#])\s*(?:[.)\-:]\s*)?'
  r'(back|next|main menu|home|cancel|exit|previous|continue)\s*$',
  caseSensitive: false,
);
final _unitStart = RegExp(
  r'^(gb|mb|kb|tb|days?|hrs?|hours?|mins?|minutes?|secs?|seconds?|left|remaining)\b',
);
final _currencyStart = RegExp(r'^[A-Za-z*#₦$£€]');

/// True when a label reads like a menu label, not a bare number/plan size.
bool _looksLikeLabel(String label) {
  final t = label.trim();
  if (t.length < 2) return false;
  return _currencyStart.hasMatch(t);
}

/// Plans are often labelled by size ("4 10GB @N300") — accept those as
/// options too, but only inside a live menu.
final _planLabel = RegExp(
  r'^\d+(?:\.\d+)?\s*(?:GB|MB|KB|TB)\b',
  caseSensitive: false,
);

bool _optionLabelOk(String label) {
  if (_looksLikeLabel(label)) return true;
  return _planLabel.hasMatch(label.trim());
}

bool _spacedLabelOk(String label) {
  if (!_optionLabelOk(label)) return false;
  return !_looksLikeUnit(label);
}

bool _looksLikeUnit(String label) =>
    _unitStart.hasMatch(label.trim().toLowerCase());

/// Parse a formatted reply into reading-order blocks.
///
/// [menu] must be true for options to be tappable — an END reply that
/// happens to contain "1. 1GB" is a balance, not a live menu.
UssdReplyView parseUssdReply(String text, {bool menu = false}) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return const UssdReplyView([]);
  if (!menu) {
    return UssdReplyView([UssdTextBlock(trimmed)]);
  }

  final lines = text.split('\n');
  final options = <int, UssdOptionBlock>{};
  var numeric = false;

  // Punctuated forms ("1. Data", "2) Airtime", "0: Back") and the
  // navigation keys ("* Next", "# Back").
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final p = _punctuatedOption.firstMatch(line);
    if (p != null) {
      final label = p[2]!.trim();
      if (_optionLabelOk(label)) {
        options[i] = UssdOptionBlock(key: p[1]!, label: label);
        numeric = true;
        continue;
      }
    }
    final n = _navigationOption.firstMatch(line);
    if (n != null) {
      options[i] = UssdOptionBlock(key: n[1]!, label: n[2]!.trim());
    }
  }

  // Space-separated menus ("1 Buy data", "2 Check balance") are only
  // accepted with at least two options, so a lone "1 GB left" stays text.
  // A navigation line alone must not block them.
  if (!numeric) {
    final spaced = <int, UssdOptionBlock>{};
    for (var i = 0; i < lines.length; i++) {
      final s = _spacedOption.firstMatch(lines[i]);
      if (s == null) continue;
      final label = s[2]!.trim();
      if (!_spacedLabelOk(label)) continue;
      spaced[i] = UssdOptionBlock(key: s[1]!, label: label);
    }
    // At least two options make a spaced menu; a single plan line
    // ("9 8GB @N250") is unambiguous enough to be an option on its own.
    final onePlan =
        spaced.length == 1 && _planLabel.hasMatch(spaced.values.first.label);
    if (spaced.length >= 2 || onePlan) options.addAll(spaced);
  }

  if (options.isEmpty) {
    return UssdReplyView([UssdTextBlock(trimmed)]);
  }

  final blocks = <UssdReplyBlock>[];
  final textBuf = StringBuffer();
  void flush() {
    final t = textBuf.toString().trimRight();
    if (t.isNotEmpty) blocks.add(UssdTextBlock(t));
    textBuf.clear();
  }

  for (var i = 0; i < lines.length; i++) {
    final option = options[i];
    if (option != null) {
      flush();
      blocks.add(option);
    } else {
      textBuf.writeln(lines[i]);
    }
  }
  flush();
  return UssdReplyView(blocks);
}
