import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/capability.dart';
import '../core/theme.dart';
import '../core/ussd_reply.dart';
import '../core/ussd_steps.dart';
import 'ussd_saved.dart';
import '../core/widgets.dart';
import '../core/zte_client.dart';

/// USSD tab: one console — a stock-phone display and keypad, live menu
/// replies with tappable options, and saved shortcuts with full CRUD.
///
/// Everything here survives restarts: the half-typed code (draft) and
/// the saved shortcuts. A reply is live session state, not a log; once
/// the session closes its result stays on screen until a new code is
/// typed. Sending is always an explicit action.
///
/// Layout contract:
///  - one display surface: the number while dialing, the menu + reply
///    while a session is open, the last result once it closes;
///  - the display scrolls inside a bounded panel, so a long menu never
///    pushes the keypad out of view;
///  - quick-code chips live in one fixed-height strip at the bottom of
///    the card (horizontal scroll, never wraps, never reflows the card);
///  - the keypad is borderless and airy like the stock phone app; the
///    send circle has breathing room above the card's bottom edge.
/// Display form of a reply for the keypad echo: PIN answers render as
/// bullets — prefilled or typed — so the digits never sit on screen (or in
/// a screenshot) in the clear. The controller keeps the real text for send.
/// Length-preserving so the user can still see *how much* is entered.
String replyEcho(String text, bool pinExpected) =>
    pinExpected ? '•' * text.length : text;

class UssdTab extends StatefulWidget {
  final ZteClient client;
  final bool connected;
  final void Function(String) log;
  final void Function(String goformId, String reason)? onUnsupported;

  const UssdTab({
    super.key,
    required this.client,
    required this.connected,
    required this.log,
    this.onUnsupported,
  });

  @override
  State<UssdTab> createState() => _UssdTabState();
}

class _UssdTabState extends State<UssdTab> {
  /// Starts empty — no default code. Any half-typed draft is restored
  /// (and saved) via [ussd_draft_v1], so a restart never throws away
  /// what you were typing.
  final _codeCtrl = TextEditingController();
  final _replyCtrl = TextEditingController();
  final _codeFocus = FocusNode();
  List<UssdSaved> _saved = [];
  UssdResult? _last;
  bool _busy = false;

  /// True while the carrier is waiting on a PIN: typed PIN answers are
  /// dotted out in the reply bar and the saved PIN (if any) pre-fills
  /// the reply field.
  bool _pinExpected = false;

  /// True only when this app actually put the saved PIN into the reply
  /// field — the "PIN filled from saved" line keys off this, never off
  /// "the field happens to hold the saved digits" (the user typing the
  /// same PIN by hand used to be misreported as an autofill).
  bool _pinAutoFilled = false;

  /// Saved PINs keyed by the USSD code they belong to, plus the
  /// pre-upgrade global PIN kept as fallback. Never in logs.
  Map<String, String> _pins = {};
  String? _legacyPin;

  /// The code that opened the current session — the key a newly saved
  /// or prefilled PIN maps to.
  String? _sessionCode;

  /// The PIN to prefill for the open session: its own code's PIN, then
  /// the legacy global one, then nothing.
  String? get _pinForSession => _sessionCode == null
      ? null
      : pinForCodeWithFallback(_pins, _sessionCode!, _legacyPin);

  /// When a menu awaits a reply the existing dialer keypad drives the
  /// answer (stock-phone parity). The phone keyboard is opt-in via the
  /// toggle that replaces the bookmark button while a menu is open —
  /// and every new menu resets to keypad.
  bool _replyViaKeyboard = false;

  /// Show the modem's unsanitized reply instead of the rendered one.
  /// The sanitizer is a heuristic — when the text still looks wrong,
  /// the honest fallback is the bytes the device actually sent. Off
  /// again for every new reply (never sticks across sessions).
  bool _showRaw = false;

  bool get _replyMode => _last?.needsReply == true;

  @override
  void initState() {
    super.initState();
    _loadSaved();
    _purgeStoredHistory();
    _loadPins();
    _restoreDraft();
    // Persist the draft as it changes (also fires for keypad setState),
    // debounced: a prefs write per keystroke is pure overhead.
    _codeCtrl.addListener(_persistDraftSoon);
    // The glass tile lights up while the field holds focus.
    _codeFocus.addListener(_onFocusChanged);
  }

  @override
  void dispose() {
    _draftTimer?.cancel();
    _codeCtrl.removeListener(_persistDraftSoon);
    _codeFocus.removeListener(_onFocusChanged);
    _codeFocus.dispose();
    _codeCtrl.dispose();
    _replyCtrl.dispose();
    super.dispose();
  }

  void _onFocusChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _restoreDraft() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      final draft = prefs.getString('ussd_draft_v1') ?? '';
      // Only when the user hasn't typed during the async gap.
      if (_codeCtrl.text.isEmpty && draft.isNotEmpty) {
        _codeCtrl.text = draft;
      }
    } catch (_) {
      // Prefs unavailable — empty field is the correct default anyway.
    }
  }

  Future<void> _persistDraft() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('ussd_draft_v1', _codeCtrl.text);
    } catch (_) {}
  }

  Timer? _draftTimer;

  /// Debounced draft write: the listener fires per keystroke, the disk
  /// write lands half a second after typing stops.
  void _persistDraftSoon() {
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 500), () {
      unawaited(_persistDraft());
    });
  }

  Future<void> _loadSaved() async {
    final list = await loadUssdSaved();
    if (!mounted) return;
    setState(() => _saved = list);
  }

  /// The old USSD history was a log nobody acted on. Drop the stored
  /// copy once, then forget it — the console is a live tool now.
  Future<void> _purgeStoredHistory() async {
    try {
      await purgeUssdHistory();
    } catch (_) {}
  }

  Future<void> _loadPins() async {
    final pins = await loadSavedPins();
    final legacy = await loadSavedPin();
    if (!mounted) return;
    setState(() {
      _pins = pins;
      _legacyPin = legacy;
    });
  }

  /// Arm the PIN prompt and prefill the saved PIN when one lands. This
  /// is the only thing the old history push did that still matters.
  void _trackReply(String reply) {
    final armed = UssdShortcut.isPinPrompt(reply);
    if (!mounted) return;
    setState(() {
      _pinExpected = armed;
      if (armed) {
        final pin = _pinForSession;
        if (pin != null && _replyCtrl.text.isEmpty) {
          _replyCtrl.text = pin;
          _pinAutoFilled = true;
        }
      } else {
        _pinAutoFilled = false;
      }
    });
  }

  /// Offer to keep a freshly typed PIN once it proves accepted (the
  /// follow-up reply came back ok). Stored against the code that opened
  /// this session, only on this device, never in the log — and asked
  /// once, not nagged.
  Future<void> _offerSavePin(String pin) async {
    if (!mounted) return;
    final code = _sessionCode;
    if (code == null) return; // no owner code: never store a stray PIN
    if (pinForCodeWithFallback(_pins, code, _legacyPin) == pin) return;
    final update = _pins[code] != null || _legacyPin != null;
    final ok = await confirmAction(
      context,
      icon: Icons.key_outlined,
      title: update ? 'Update PIN for $code?' : 'Save this PIN for $code?',
      message: update
          ? 'It differs from the PIN saved for this code. Replace it so '
                'future $code prompts prefill correctly?'
          : 'When $code asks for a PIN again, it will be filled in for '
                'you — you just press send. Stored only on this device.',
      confirmLabel: update ? 'Update' : 'Save',
      danger: false,
    );
    if (!mounted) return;
    if (ok) {
      await savePinForCode(code, pin);
      if (!mounted) return;
      setState(() => _pins[code] = pin);
      widget.log('PIN saved for $code');
    }
  }

  /// Drop the session code's saved PIN (or the legacy global one when
  /// that is what was filling). The dialog says which code it applies to.
  Future<void> _forgetPin() async {
    final code = _sessionCode;
    await clearPinForCode(code ?? '');
    if (_pins[code] == null) await clearSavedPin();
    if (!mounted) return;
    setState(() {
      if (code != null) _pins.remove(code);
      _legacyPin = null;
      _pinAutoFilled = false;
    });
    widget.log('saved PIN forgotten${code == null ? '' : ' for $code'}');
  }

  /// Auto-remember a sent code (deduped against manual entries so an
  /// edit survives the next send).
  void _remember(String code) {
    final next = rememberUssdCode(_saved, code);
    setState(() => _saved = next);
    saveUssdSaved(next);
  }

  Future<void> _editSaved({UssdSaved? existing}) async {
    // "+ Save" saves whatever is dialed right now (or empty); the
    // long-press edit path passes the chip's own entry.
    final drafted = ZteClient.normalizeUssd(_codeCtrl.text);
    final result = await showUssdSavedDialog(
      context,
      existing:
          existing ??
          (ZteClient.isValidUssd(drafted) ? UssdSaved(code: drafted) : null),
    );
    if (result == null || !mounted) return;
    final next = upsertUssdCode(_saved, result);
    setState(() => _saved = next);
    await saveUssdSaved(next);
  }

  Future<void> _removeSaved(String code) async {
    final ok = await confirmAction(
      context,
      icon: Icons.delete_outline,
      title: 'Remove $code?',
      message:
          'The shortcut goes away. It comes back if you dial it '
          'again, so this is always safe to undo by re-dialing.',
      confirmLabel: 'Remove',
      danger: true,
    );
    if (!ok || !mounted) return;
    final next = _saved.where((s) => s.code != code).toList();
    setState(() => _saved = next);
    await saveUssdSaved(next);
    widget.log('saved USSD removed: $code');
  }

  /// Keypad taps drive the entry through setState so validation,
  /// error text and the Send button react to every tap — not just to
  /// typed keystrokes.
  void _key(String k) => setState(() {
    _dropTerminalReply();
    _insertAtCursor(_codeCtrl, k);
  });

  void _backspace() => setState(() {
    _dropTerminalReply();
    _deleteBeforeCursor(_codeCtrl);
  });

  /// Starting a new number means the previous result is no longer the
  /// thing on screen. Only a terminal reply is dropped; a live menu
  /// keeps ownership of the session.
  void _dropTerminalReply() {
    if (!_replyMode && _last != null) _last = null;
  }

  /// Same idea as [_key]/[_backspace], but writing the menu reply.
  /// Multi-level sessions need the navigation symbols too, so `*` and
  /// `#` are first-class answer keys (never inert).
  void _replyKey(String k) => setState(() => _insertAtCursor(_replyCtrl, k));

  void _replyBackspace() => setState(() => _deleteBeforeCursor(_replyCtrl));

  void _replyClearAll() {
    setState(() => _replyCtrl.clear());
  }

  void _clearAll() {
    setState(() {
      _dropTerminalReply();
      _codeCtrl.clear();
    });
  }

  /// Cursor-aware insert/delete shared by the dialer field and the menu
  /// reply field: keys land where the caret is, never just appended.
  static void _insertAtCursor(TextEditingController ctrl, String k) {
    final v = ctrl.value;
    final pos = v.selection.isValid
        ? v.selection.extentOffset
        : ctrl.text.length;
    final t = ctrl.text;
    ctrl.value = TextEditingValue(
      text: t.substring(0, pos) + k + t.substring(pos),
      selection: TextSelection.collapsed(offset: pos + k.length),
    );
  }

  static void _deleteBeforeCursor(TextEditingController ctrl) {
    final v = ctrl.value;
    final pos = v.selection.isValid
        ? v.selection.extentOffset
        : ctrl.text.length;
    if (pos <= 0) return;
    final t = ctrl.text;
    ctrl.value = TextEditingValue(
      text: t.substring(0, pos - 1) + t.substring(pos),
      selection: TextSelection.collapsed(offset: pos - 1),
    );
  }

  Future<void> _send() async {
    final code = ZteClient.normalizeUssd(_codeCtrl.text);
    if (!ZteClient.isValidUssd(code)) {
      widget.log('USSD rejected locally: "$code" is not *digits#.');
      return;
    }
    if (_busy || !widget.connected) return;
    _codeCtrl.text = code;
    _remember(code);
    setState(() {
      _busy = true;
      _last = null;
      _sessionCode = code;
      _pinExpected = false; // a fresh code opens a fresh session
      _pinAutoFilled = false;
    });
    widget.log('USSD $code → sending…');
    try {
      // Best-effort clear of any stale session first (stock pattern).
      try {
        await widget.client.cancelUssd();
      } catch (_) {}
      final r = await widget.client.runUssd(code);
      if (!mounted) return;
      setState(() {
        _last = r;
        _replyViaKeyboard = false; // every new menu starts on the keypad
        _showRaw = false; // raw view never leaks across replies
      });
      _trackReply(r.success ? r.text : r.error);
      widget.log(
        r.success
            ? 'USSD reply (${r.text.length} chars${r.needsReply ? ', menu awaits reply' : ''})'
            : 'USSD failed: ${r.error}',
      );
      if (!r.success && (r.flag == '41' || r.flag == '99')) {
        widget.onUnsupported?.call(
          'USSD_PROCESS',
          'flag=${r.flag}: ${r.error}',
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _last = UssdResult(false, '', '', '', '$e'));
      _trackReply('$e');
      widget.log('USSD error: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reply() async {
    final text = _replyCtrl.text.trim();
    if (text.isEmpty || _busy) return;
    setState(() => _busy = true);
    // PIN-shaped answers never hit the log in the clear.
    widget.log(
      UssdShortcut.looksLikePin(text)
          ? 'USSD PIN-shaped reply → sending…'
          : 'USSD reply "$text" → sending…',
    );
    try {
      final sent = await widget.client.replyUssd(text);
      if (!sent) {
        final msg = formatCommandFailure(
          command: 'USSD_PROCESS',
          result: 'not-accepted',
          next:
              'Reply was not accepted. The menu may have expired — send the code again.',
        );
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(msg)));
        }
        widget.log(
          'USSD reply not accepted (USSD_PROCESS result=not-accepted)',
        );
        return;
      }
      final wasPrompt = _pinExpected;
      final r = await widget.client.waitUssdReply();
      if (!mounted) return;
      setState(() {
        _last = r;
        _replyCtrl.clear();
        _replyViaKeyboard = false; // next menu level: keypad again
        _showRaw = false;
      });
      _trackReply(r.success ? r.text : r.error);
      // A PIN that drew an ok reply is worth keeping — offered once,
      // stored only on this device.
      if (wasPrompt && UssdShortcut.looksLikePin(text) && r.success) {
        await _offerSavePin(text);
      }
      widget.log(r.success ? 'USSD reply ok' : 'USSD reply failed: ${r.error}');
    } catch (e) {
      widget.log('USSD reply error: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Run a scripted shortcut as one confirmed action. Confirmation
  /// matters: a stored sequence can go stale (the carrier renumbers its
  /// menu) and the last step of some flows spends money, so the sheet
  /// spells out exactly what will be typed.
  Future<void> _runShortcut(UssdSaved saved) async {
    if (_busy || !widget.connected) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final c = ctx.zc;
        return Dialog(
          backgroundColor: Colors.transparent,
          elevation: 0,
          insetPadding: const EdgeInsets.symmetric(horizontal: 24),
          child: GlassModal(
            icon: Icons.playlist_play,
            title: 'Run shortcut',
            subtitle: 'Each step is answered only if the menu still asks.',
            body: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: c.chip,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: c.borderSubtle),
                  ),
                  child: SelectableText(
                    saved.shortcut.safeFlowLabel,
                    style: TextStyle(
                      color: c.textPrimary,
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.of(ctx).pop(false),
                      child: const Text('Cancel'),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton.icon(
                      key: const Key('ussd-shortcut-run'),
                      onPressed: () => Navigator.of(ctx).pop(true),
                      icon: const Icon(Icons.play_arrow, size: 16),
                      label: const Text('Run'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
    if (confirmed != true || !mounted) return;

    _remember(saved.code);
    setState(() {
      _busy = true;
      _last = null;
      _showRaw = false;
      _sessionCode = saved.code;
      _pinExpected = false; // a fresh code opens a fresh session
      _pinAutoFilled = false;
    });
    widget.log('USSD shortcut ${saved.shortcut.flowLabel} → running…');
    try {
      final run = await runUssdShortcut(
        widget.client,
        saved.shortcut,
        onStep: (step) {
          // Render every intermediate menu as it lands: a scripted run
          // that guessed wrong must be visibly wrong.
          if (!mounted) return;
          setState(() => _last = step.reply);
          _trackReply(step.reply.success ? step.reply.text : step.reply.error);
        },
      );
      if (!mounted) return;
      setState(() {
        _last = run.finalReply;
        _replyViaKeyboard = false;
      });
      _trackReply(
        run.finalReply.success ? run.finalReply.text : run.finalReply.error,
      );
      widget.log(describeUssdRun(saved.shortcut, run));
      if (run.needsManualReply) {
        widget.log('shortcut left a menu open — answer the rest by hand');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _cancel() async {
    try {
      await widget.client.cancelUssd();
      widget.log('USSD session cancelled');
    } catch (e) {
      widget.log('USSD cancel failed: $e');
    }
    if (mounted) {
      setState(() {
        _last = null;
        _pinExpected = false;
        _pinAutoFilled = false;
      });
    }
  }

  // ── Display (one surface: dialer, menu, or terminal reply) ────────

  /// One display contract: the number while dialing, the live menu while
  /// a session is open, and the last reply once it closes. The idle
  /// screen has no empty reply box — a dialer shows a number, not a
  /// placeholder.
  Widget _display(ZteColors c, bool invalidCode) {
    if (_replyMode) return _menuDisplay(c);
    final r = _last;
    if (r == null) return _dialerDisplay(c, invalidCode);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _dialerDisplay(c, invalidCode),
        const SizedBox(height: 10),
        _terminalReply(c, r),
      ],
    );
  }

  /// The dialer display: large, centered, borderless like the stock
  /// phone app. The caret is the only input chrome.
  Widget _dialerDisplay(ZteColors c, bool invalidCode) {
    final focused = _codeFocus.hasFocus;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: 78,
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  key: const Key('ussd-code-field'),
                  controller: _codeCtrl,
                  focusNode: _codeFocus,
                  keyboardType: TextInputType.phone,
                  textAlign: TextAlign.center,
                  cursorColor: c.accent,
                  cursorWidth: 2.5,
                  style: TextStyle(
                    color: invalidCode ? c.danger : c.textPrimary,
                    fontSize: 34,
                    fontWeight: FontWeight.w500,
                    letterSpacing: 1.2,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                  decoration: InputDecoration(
                    filled: false,
                    isDense: true,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    contentPadding: const EdgeInsets.symmetric(vertical: 10),
                    hintText: 'Enter USSD code',
                    hintStyle: TextStyle(
                      color: c.textMuted.withAlpha(150),
                      fontSize: 16,
                      fontWeight: FontWeight.w400,
                      letterSpacing: 0.2,
                    ),
                  ),
                  onChanged: (_) => setState(() {
                    if (_last != null && !_replyMode) _last = null;
                  }),
                  onSubmitted: (_) => _send(),
                ),
              ),
              SizedBox(
                width: 36,
                child: _codeCtrl.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear code',
                        splashRadius: 18,
                        padding: EdgeInsets.zero,
                        onPressed: _busy ? null : _clearAll,
                        icon: Icon(
                          Icons.cancel_outlined,
                          size: 18,
                          color: c.textMuted,
                        ),
                      ),
              ),
            ],
          ),
        ),
        // A short accent line under the number: the only focus cue, and
        // it never changes the row height.
        AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          height: 1.5,
          width: focused ? 64 : 0,
          decoration: BoxDecoration(
            color: c.accent.withAlpha(180),
            borderRadius: BorderRadius.circular(2),
          ),
        ),
      ],
    );
  }

  /// The live menu, with its session header merged into the same surface
  /// as the reply text — not a banner stacked above a second box.
  Widget _menuDisplay(ZteColors c, {bool fill = false}) {
    final r = _last!;
    final rawAvailable = !r.rawWasClean;
    final showingRaw = rawAvailable && _showRaw;
    final formatted = r.success ? formatUssdReply(r.text) : r.error;
    final view = r.success && !showingRaw
        ? parseUssdReply(formatted, menu: true)
        : null;
    return Container(
      key: const Key('ussd-response-box'),
      width: double.infinity,
      constraints: fill
          ? const BoxConstraints(minHeight: 120)
          : const BoxConstraints(minHeight: 120, maxHeight: 330),
      decoration: BoxDecoration(
        color: c.chip,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.accent.withAlpha(70)),
      ),
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.4,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _sessionHeader(c),
            Divider(color: c.accent.withAlpha(40), height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
              child: _responseToolbar(
                c,
                rawAvailable: rawAvailable,
                menuMode: true,
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                physics: const BouncingScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(12, 2, 12, 10),
                child: showingRaw
                    ? SelectableText(
                        r.raw,
                        style: TextStyle(
                          fontFamily: 'monospace',
                          color: c.textSecondary,
                          fontSize: 12.5,
                          height: 1.5,
                        ),
                      )
                    : !r.success
                    ? SelectableText(
                        r.error,
                        style: TextStyle(
                          color: c.danger,
                          fontSize: 13,
                          height: 1.5,
                        ),
                      )
                    : _replyBody(c, view!),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sessionHeader(ZteColors c) {
    final code = _sessionCode ?? ZteClient.normalizeUssd(_codeCtrl.text);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
      child: Row(
        children: [
          Icon(Icons.phone_in_talk_outlined, size: 16, color: c.accentText),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'MENU AWAITS REPLY',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: c.accentText,
                    fontSize: 9.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.2,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  code.isEmpty ? 'USSD session' : code,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: c.textPrimary,
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: _busy ? null : _cancel,
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              minimumSize: const Size(0, 36),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('End', style: TextStyle(fontSize: 12)),
          ),
        ],
      ),
    );
  }

  /// A reply that ended the session (balance, purchase result, error).
  /// It sits under the number and clears as soon as a new code is typed.
  Widget _terminalReply(ZteColors c, UssdResult r) {
    final rawAvailable = !r.rawWasClean;
    final showingRaw = rawAvailable && _showRaw;
    final formatted = r.success ? formatUssdReply(r.text) : r.error;
    final view = r.success && !showingRaw ? parseUssdReply(formatted) : null;
    return Container(
      key: const Key('ussd-response-box'),
      width: double.infinity,
      constraints: const BoxConstraints(minHeight: 54, maxHeight: 210),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      decoration: BoxDecoration(
        color: c.chip,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: r.success ? c.borderSubtle : c.danger.withAlpha(110),
        ),
      ),
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.4,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _responseToolbar(c, rawAvailable: rawAvailable),
            Flexible(
              child: SingleChildScrollView(
                physics: const BouncingScrollPhysics(),
                child: showingRaw
                    ? SelectableText(
                        r.raw,
                        style: TextStyle(
                          fontFamily: 'monospace',
                          color: c.textSecondary,
                          fontSize: 12.5,
                          height: 1.5,
                        ),
                      )
                    : !r.success
                    ? SelectableText(
                        r.error,
                        style: TextStyle(
                          color: c.danger,
                          fontSize: 13,
                          height: 1.5,
                        ),
                      )
                    : _replyBody(c, view!),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── Reply content ──────────────────────────────────────────────────

  /// Reading-order reply: prose lines get hierarchy, menu options get
  /// their own tappable rows with the key that answers them.
  Widget _replyBody(ZteColors c, UssdReplyView view) {
    final children = <Widget>[];
    var option = 0;
    for (final block in view.blocks) {
      switch (block) {
        case UssdTextBlock(:final text):
          children.add(_replyText(c, text));
        case UssdOptionBlock():
          children.add(_replyOption(c, block, option++));
      }
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }

  /// Plain reply text, with two small pieces of structure that carriers
  /// actually use: a trailing-colon heading and a `Label: value` line.
  Widget _replyText(ZteColors c, String text) {
    return SelectableText.rich(_replySpan(c, text));
  }

  static final _headingLine = RegExp(r'^[A-Za-z][^:]{0,58}:\s*$');
  static final _keyValueLine = RegExp(
    r"^([A-Za-z][A-Za-z0-9 &/()'._-]{1,38}):\s+(\S.*)$",
  );

  /// Split a line into (label, value) only when it reads like a labelled
  /// field. Clock fragments ("till 15:09:18") and bare numbers stay one
  /// run of text.
  static (String, String)? _keyValue(String line) {
    final m = _keyValueLine.firstMatch(line);
    if (m == null) return null;
    final label = m[1]!;
    if (RegExp(r'\d').hasMatch(label)) return null;
    if (label.replaceAll(RegExp(r'[^A-Za-z]'), '').length < 2) return null;
    return (label, m[2]!);
  }

  TextSpan _replySpan(ZteColors c, String text) {
    final spans = <TextSpan>[];
    final lines = text.split('\n');
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (i > 0) spans.add(const TextSpan(text: '\n'));
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      if (_headingLine.hasMatch(trimmed)) {
        spans.add(
          TextSpan(
            text: trimmed,
            style: TextStyle(
              color: c.accentText,
              fontWeight: FontWeight.w800,
              fontSize: 11,
              letterSpacing: 0.5,
            ),
          ),
        );
        continue;
      }
      final kv = _keyValue(trimmed);
      if (kv != null) {
        spans.add(
          TextSpan(
            text: kv.$1,
            style: TextStyle(color: c.textMuted, fontWeight: FontWeight.w600),
          ),
        );
        spans.add(
          TextSpan(
            text: ': ',
            style: TextStyle(color: c.textMuted),
          ),
        );
        spans.add(
          TextSpan(
            text: kv.$2,
            style: TextStyle(color: c.textPrimary, fontWeight: FontWeight.w600),
          ),
        );
        continue;
      }
      spans.add(TextSpan(text: line));
    }
    return TextSpan(
      style: TextStyle(color: c.textPrimary, fontSize: 13, height: 1.5),
      children: spans,
    );
  }

  /// One tappable menu option. Tapping fills the answer field; it never
  /// sends on its own — the same deliberate step as typing the digit.
  Widget _replyOption(ZteColors c, UssdOptionBlock o, int index) {
    final selected = _replyCtrl.text.trim() == o.key;
    final nav = o.key == '*' || o.key == '#';
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Material(
        color: selected ? c.accent.withAlpha(34) : c.chip,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          key: Key('ussd-option-$index'),
          borderRadius: BorderRadius.circular(10),
          onTap: _busy ? null : () => _pickOption(o.key),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: selected ? c.accent.withAlpha(150) : c.borderSubtle,
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 26,
                  height: 26,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: selected ? c.accent : c.surface.withAlpha(90),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: selected ? c.accent : c.chipBorder,
                    ),
                  ),
                  child: nav
                      ? Icon(
                          o.key == '*'
                              ? Icons.arrow_forward_rounded
                              : Icons.arrow_back_rounded,
                          size: 14,
                          color: selected ? c.onAccent : c.textSecondary,
                        )
                      : Text(
                          o.key,
                          style: TextStyle(
                            color: selected ? c.onAccent : c.textPrimary,
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    o.label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: selected ? c.accentText : c.textPrimary,
                      fontSize: 12.5,
                      height: 1.25,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ),
                if (selected)
                  Icon(
                    Icons.check_circle_rounded,
                    size: 15,
                    color: c.accentText,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _pickOption(String key) {
    setState(() {
      _replyCtrl.value = TextEditingValue(
        text: key,
        selection: TextSelection.collapsed(offset: key.length),
      );
      _pinAutoFilled = false;
    });
  }

  /// Two small controls above the reply text: copy it anywhere, and flip
  /// between the rendered and the modem's raw text when they differ.
  /// A live menu already names itself in the header, so the toolbar is
  /// just the controls there.
  Widget _responseToolbar(
    ZteColors c, {
    required bool rawAvailable,
    bool menuMode = false,
  }) {
    final r = _last!;
    final shown = _showRaw
        ? r.raw
        : (r.success ? formatUssdReply(r.text) : r.error);
    return Padding(
      padding: EdgeInsets.only(bottom: menuMode ? 0 : 6),
      child: Row(
        children: [
          if (!menuMode) ...[
            Icon(
              _showRaw ? Icons.data_object : Icons.chat_bubble_outline,
              size: 12,
              color: c.textMuted,
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                _showRaw ? 'RAW CAPTURE' : 'LAST REPLY',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: c.textMuted,
                  fontSize: 9.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.1,
                ),
              ),
            ),
          ],
          const Spacer(),
          if (rawAvailable)
            _toolChip(
              c,
              key: const Key('ussd-raw-toggle'),
              icon: Icons.raw_on,
              label: _showRaw ? 'RAW' : 'raw',
              active: _showRaw,
              tooltip: _showRaw
                  ? 'Show the repaired reply'
                  : "Show the modem's untouched text",
              onTap: () => setState(() => _showRaw = !_showRaw),
            ),
          if (rawAvailable) const SizedBox(width: 8),
          _toolChip(
            c,
            key: const Key('ussd-copy-reply'),
            icon: Icons.copy_all_outlined,
            label: 'copy',
            tooltip: 'Copy this reply to the clipboard',
            onTap: () => _copyToClipboard(shown, 'Reply copied'),
          ),
          if (r.flag.isNotEmpty) ...[
            const SizedBox(width: 8),
            Text(
              'flag ${r.flag}',
              style: TextStyle(color: c.textMuted, fontSize: 10),
            ),
          ],
        ],
      ),
    );
  }

  /// Small bordered text+icon control used by the response toolbar.
  Widget _toolChip(
    ZteColors c, {
    required Key key,
    required IconData icon,
    required String label,
    required String tooltip,
    required VoidCallback onTap,
    bool active = false,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        key: key,
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: active ? c.accent.withAlpha(45) : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: active ? c.accent.withAlpha(140) : c.borderSubtle,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 12, color: active ? c.accentText : c.textMuted),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  color: active ? c.accentText : c.textMuted,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.6,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Clipboard with a visible confirmation (a copied USSD reply is the
  /// fastest way to hand evidence to a carrier chatbot).
  Future<void> _copyToClipboard(String text, String what) async {
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    widget.log('$what (${text.length} chars)');
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(what)));
  }

  /// Compact send control used inside the answer bar: submits the reply
  /// without scrolling down to the dial pad circle.
  Widget _inlineSend(ZteColors c, {required bool enabled}) {
    return Material(
      color: enabled ? c.accent : c.chip,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        key: const Key('ussd-reply-send'),
        borderRadius: BorderRadius.circular(10),
        onTap: enabled ? _reply : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.send_rounded,
                size: 15,
                color: enabled ? c.onAccent : c.textMuted,
              ),
              const SizedBox(width: 6),
              Text(
                'Send',
                style: TextStyle(
                  color: enabled ? c.onAccent : c.textMuted,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Answer bar: mirrors what the keypad has typed (or hosts the phone
  /// keyboard when that path is toggled) and always carries an inline
  /// Send — adjacent to the response, above the keypad.
  Widget _replyBar(ZteColors c) {
    final ready = _replyCtrl.text.trim().isNotEmpty && !_busy;
    // A parsed live menu can be answered by tapping an option row; the
    // hint follows whichever path is actually available.
    final hasOptions =
        !_showRaw &&
        _last != null &&
        _last!.success &&
        parseUssdReply(
          formatUssdReply(_last!.text),
          menu: _last!.needsReply,
        ).hasOptions;
    if (_replyViaKeyboard) {
      return Row(
        children: [
          Expanded(
            child: TextField(
              key: const Key('ussd-reply-field'),
              controller: _replyCtrl,
              autofocus: true,
              keyboardType: TextInputType.phone,
              // A PIN prompt masks what lands in the field — prefilled or
              // typed — so the digits never sit on screen in the clear.
              obscureText: _pinExpected,
              style: TextStyle(color: c.textPrimary, fontSize: 14),
              decoration: const InputDecoration(
                filled: false,
                isDense: true,
                labelText: 'Menu answer',
                contentPadding: EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 12,
                ),
              ),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _reply(),
            ),
          ),
          const SizedBox(width: 8),
          _inlineSend(c, enabled: ready),
        ],
      );
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 4, 4, 4),
      decoration: BoxDecoration(
        color: c.accent.withAlpha(20),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.accent.withAlpha(70)),
      ),
      child: Row(
        children: [
          Icon(Icons.dialpad, size: 15, color: c.accentText),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _replyCtrl.text.isEmpty
                  ? hasOptions
                        ? 'Tap an option, or use the keypad'
                        : 'Type the answer with the keypad'
                  : 'Reply: ${replyEcho(_replyCtrl.text, _pinExpected)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: _replyCtrl.text.isEmpty ? c.textMuted : c.textPrimary,
                fontSize: 12.5,
                fontWeight: _replyCtrl.text.isEmpty
                    ? FontWeight.w500
                    : FontWeight.w700,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          if (_replyCtrl.text.isNotEmpty)
            IconButton(
              tooltip: 'Clear reply',
              splashRadius: 16,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
              onPressed: _busy ? null : _replyClearAll,
              icon: Icon(Icons.close, size: 15, color: c.textMuted),
            ),
          const SizedBox(width: 4),
          _inlineSend(c, enabled: ready),
        ],
      ),
    );
  }

  // ── Keypad (one build path for both placements) ────────────────────

  /// Stock-dialer keypad (SSOT): borderless keys with a big digit + ITU
  /// letter sublabel, then a three-slot action row — save shortcut (or
  /// keyboard toggle while a menu awaits), a large call-style send
  /// circle, backspace (long-press clears all). No tiles: the phone app
  /// this is modelled on is air and type, not a calculator grid.
  static const _dialSubs = <String, String>{
    '1': '',
    '2': 'ABC',
    '3': 'DEF',
    '4': 'GHI',
    '5': 'JKL',
    '6': 'MNO',
    '7': 'PQRS',
    '8': 'TUV',
    '9': 'WXYZ',
    '*': '',
    '0': '+',
    '#': '',
  };

  Widget _dialKey(
    ZteColors c,
    String k, {
    VoidCallback? onTap,
    double scale = 1,
  }) {
    final sub = _dialSubs[k]!;
    return InkResponse(
      radius: 48 * scale,
      splashColor: c.accent.withAlpha(38),
      highlightColor: c.accent.withAlpha(18),
      onTap: onTap ?? () => _key(k),
      // The 0 key advertises '+' in its sublabel (stock dialer parity),
      // so it has to deliver it: tap = 0, long-press = '+'. Only in
      // dialer mode — a menu reply must stay exactly what was typed.
      onLongPress: (k == '0' && onTap == null) ? () => _key('+') : null,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              k,
              maxLines: 1,
              style: TextStyle(
                color: c.textPrimary,
                fontSize: 34,
                fontWeight: FontWeight.w300,
                height: 1.0,
              ),
            ),
            // Fixed slot keeps every row even whether or not the key
            // carries a sublabel (scaled with the system text size).
            SizedBox(
              height: 15 * scale,
              child: sub.isEmpty
                  ? null
                  : Text(
                      sub,
                      maxLines: 1,
                      style: TextStyle(
                        color: c.textMuted,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 2.4,
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  /// Keypad rows follow the system text size, clamped at 1.5×: past that
  /// an oversized keypad stops fitting the phone it is meant for while
  /// every other label in the console still scales fully.
  Widget _keypad() {
    final c = context.zc;
    const keys = ['1', '2', '3', '4', '5', '6', '7', '8', '9', '*', '0', '#'];
    final reply = _replyMode;
    final replyEmpty = _replyCtrl.text.trim().isEmpty;
    final scale = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.5);
    final sendsReply = reply && !_replyViaKeyboard;
    final sendEnabled = !_busy && (!sendsReply || !replyEmpty);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          type: MaterialType.transparency,
          child: MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.5,
            child: GridView.builder(
              key: const Key('ussd-keypad'),
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              padding: EdgeInsets.zero,
              itemCount: keys.length,
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                // Airy stock-dialer rows: no tiles, no boxes. The digit
                // and its letters sit in the middle of a generous cell.
                mainAxisExtent: 64 * scale,
                mainAxisSpacing: 0,
                crossAxisSpacing: 0,
              ),
              itemBuilder: (_, i) {
                final k = keys[i];
                // In reply mode every key — including the navigation
                // symbols — writes the answer.
                return reply
                    ? _dialKey(c, k, onTap: () => _replyKey(k), scale: scale)
                    : _dialKey(c, k, scale: scale);
              },
            ),
          ),
        ),
        const SizedBox(height: 8),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
          child: Row(
            key: const Key('ussd-action-row'),
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _actionSquare(
                c,
                icon: reply
                    ? (_replyViaKeyboard
                          ? Icons.dialpad_outlined
                          : Icons.keyboard_alt_outlined)
                    : Icons.bookmark_add_outlined,
                tooltip: reply
                    ? (_replyViaKeyboard
                          ? 'Answer with the keypad'
                          : 'Answer with the phone keyboard')
                    : 'Save as shortcut',
                onTap: _busy
                    ? null
                    : (reply
                          ? () => setState(
                              () => _replyViaKeyboard = !_replyViaKeyboard,
                            )
                          : () => _editSaved()),
              ),
              // The large circle is mode-honest: it dials a code
              // normally and sends the reply when a menu awaits. The
              // padding around it keeps it off the card's bottom edge.
              Material(
                color: sendEnabled ? c.accent : c.chip,
                shape: const CircleBorder(),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: sendEnabled ? (sendsReply ? _reply : _send) : null,
                  child: SizedBox(
                    width: 70,
                    height: 70,
                    child: Center(
                      child: _busy
                          ? SizedBox(
                              width: 28,
                              height: 28,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.5,
                                valueColor: AlwaysStoppedAnimation<Color>(
                                  c.onAccent,
                                ),
                              ),
                            )
                          : Icon(
                              sendsReply ? Icons.send_rounded : Icons.call,
                              size: 32,
                              color: sendEnabled ? c.onAccent : c.textMuted,
                            ),
                    ),
                  ),
                ),
              ),
              SizedBox(
                width: 48,
                height: 48,
                child: IconButton(
                  tooltip: reply
                      ? 'Delete reply (long-press clears it)'
                      : 'Delete (long-press clears all)',
                  splashRadius: 24,
                  onPressed: _busy
                      ? null
                      : (reply
                            ? (replyEmpty ? null : _replyBackspace)
                            : (_codeCtrl.text.isEmpty ? null : _backspace)),
                  onLongPress: _busy
                      ? null
                      : (reply
                            ? (replyEmpty ? null : _replyClearAll)
                            : (_codeCtrl.text.isEmpty ? null : _clearAll)),
                  icon: Icon(
                    Icons.backspace_outlined,
                    size: 26,
                    color: c.textPrimary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// Small squircle for the secondary keypad action (save/keyboard).
  Widget _actionSquare(
    ZteColors c, {
    required IconData icon,
    required String tooltip,
    required VoidCallback? onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: SizedBox(
        width: 48,
        height: 48,
        child: Material(
          color: c.chip,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: c.chipBorder),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Icon(icon, size: 23, color: c.accentText),
          ),
        ),
      ),
    );
  }

  Widget _sendCard(ZteColors c, {bool fill = false}) {
    // Inline signal, zero layout shift: an undialable code tints itself
    // red — no error line ever appears or disappears under the layout.
    final code = _codeCtrl.text;
    final invalidCode =
        code.trim().isNotEmpty &&
        !ZteClient.isValidUssd(ZteClient.normalizeUssd(code));
    final reply = _replyMode;
    return GlassCard(
      key: const Key('ussd-console-card'),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: fill ? MainAxisSize.max : MainAxisSize.min,
        children: [
          const SectionLabel('USSD'),
          // One display: the number while dialing, the live menu while a
          // session is open, the last reply once it closes. There is no
          // empty reply placeholder.
          if (reply) ...[
            if (fill)
              // Fill mode gives the menu the whole middle band; it
              // scrolls inside, so a long carrier list still fits.
              Expanded(child: _menuDisplay(c, fill: true))
            else
              _menuDisplay(c),
            const SizedBox(height: 10),
            _replyBar(c),
          ] else ...[
            _display(c, invalidCode),
            // Idle/terminal fill: the extra height goes above the pad,
            // like a stock dialer.
            if (fill) const Spacer(),
          ],
          // Saved PIN in play: one quiet line. When the app actually
          // filled the field it says so and offers the exit; when a
          // saved PIN exists but did NOT fill (cleared, or pre-typed
          // text blocked the prefill) it offers a one-tap fill instead.
          // The digits themselves live only in the reply field.
          if (reply && _pinExpected && _pinAutoFilled) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                Icon(Icons.key_outlined, size: 12, color: c.textMuted),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _sessionCode == null
                        ? 'PIN filled from saved'
                        : 'PIN for $_sessionCode filled from saved',
                    style: TextStyle(color: c.textMuted, fontSize: 11),
                  ),
                ),
                InkWell(
                  onTap: _busy ? null : _forgetPin,
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    child: Text(
                      'forget',
                      style: TextStyle(color: c.textMuted, fontSize: 11),
                    ),
                  ),
                ),
              ],
            ),
          ] else if (reply &&
              _pinExpected &&
              !_pinAutoFilled &&
              _pinForSession != null &&
              _replyCtrl.text != _pinForSession) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                Icon(Icons.key_outlined, size: 12, color: c.textMuted),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Saved PIN for $_sessionCode available',
                    style: TextStyle(color: c.textMuted, fontSize: 11),
                  ),
                ),
                InkWell(
                  onTap: _busy
                      ? null
                      : () => setState(() {
                          _replyCtrl.text = _pinForSession!;
                          _pinAutoFilled = true;
                        }),
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    child: Text(
                      'fill',
                      style: TextStyle(
                        color: c.accentText,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 6),
          _keypad(),
          // Quick codes live at the bottom of the card in a single-line,
          // horizontally scrollable strip: it can never wrap to two rows
          // and push the dialer around, and it's hidden while a menu is
          // open (picking a code mid-session is out of context).
          if (!reply) ...[
            const SizedBox(height: 8),
            Divider(color: c.borderSubtle, height: 1),
            const SizedBox(height: 8),
            SavedUssdSection(
              saved: _saved,
              busy: _busy,
              // A scripted shortcut is one confirmed tap; a plain code
              // only ever recalls into the field.
              onPickSaved: (saved) {
                if (saved.isMultiStep) {
                  unawaited(_runShortcut(saved));
                } else {
                  setState(() {
                    _dropTerminalReply();
                    _codeCtrl.text = saved.code;
                  });
                }
              },
              onAdd: () => _editSaved(),
              onEdit: (s) => _editSaved(existing: s),
              onRemoveConfirm: _removeSaved,
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.connected) {
      return const EmptyState(
        icon: Icons.dialpad_outlined,
        title: 'Log in to use USSD',
        subtitle: 'Balance checks and carrier menus live here.',
      );
    }
    final c = context.zc;
    // No side column, no history: the console owns the tab. When the
    // content is shorter than the window the card fills it and the
    // keypad drops lower like a stock dialer; when it is taller, the
    // page scrolls instead of clipping.
    final scale = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.5);
    final keypadHeight = 64 * scale * 4 + 82;
    final fillSlack = _replyMode ? 250.0 : (_last != null ? 280.0 : 220.0);
    return LayoutBuilder(
      builder: (ctx, constraints) {
        final viewport = constraints.maxHeight.isFinite
            ? (constraints.maxHeight - 16).clamp(0.0, double.infinity)
            : 0.0;
        final cardWidth = constraints.maxWidth > 560
            ? 560.0
            : constraints.maxWidth;
        final canFill = viewport > 0 && viewport >= keypadHeight + fillSlack;
        if (canFill) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Align(
              alignment: Alignment.topCenter,
              child: SizedBox(
                width: cardWidth,
                height: viewport,
                child: _sendCard(c, fill: true),
              ),
            ),
          );
        }
        return SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.only(bottom: 16),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: _sendCard(c),
            ),
          ),
        );
      },
    );
  }
}
