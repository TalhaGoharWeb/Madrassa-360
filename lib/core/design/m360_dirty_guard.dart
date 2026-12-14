import 'package:flutter/material.dart';

import 'm360_dialog.dart';

/// مدرسہ 360 — غیر محفوظ تبدیلیوں کا محافظ
/// Unsaved-changes guard (deep audit 2026-12-13, UI-H4).
///
/// Before this, only four PopScopes existed in the app: marking
/// attendance / namaz / homework, filling a wizard, or typing into an
/// edit dialog and then pressing back (or tapping outside the dialog)
/// silently threw the work away.
///
/// Two cooperating pieces:
///
/// * [M360DirtyGuard] wraps a screen/dialog body. While dirty it
///   intercepts route pops (system back, barrier tap, `maybePop`)
///   and asks «تبدیلیاں محفوظ نہیں ہوئیں» — keep editing or discard.
///   Programmatic `Navigator.pop()` (the save-success path) is NOT
///   intercepted, by design: a successful save must close freely.
///   Cancel buttons on guarded surfaces must therefore call
///   `maybePop()`, not `pop()`.
/// * [M360DirtyRegistry] covers shell-destination switching, which is
///   not a route pop at all (AppShell swaps the destination widget
///   and the old screen is disposed). A guard created with a
///   [M360DirtyGuard.registryId] registers its dirty state here;
///   the shell must call [M360DirtyRegistry.confirmLeave] before
///   switching destination / following in-shell back history and
///   only proceed when it returns true. Until that one-line shell
///   hook lands, in-screen switches (class/date/timing pickers) call
///   [M360DirtyRegistry.confirmLeave] themselves.

/// Shows the shared discard-confirmation dialog. Returns true when
/// the user chose to discard the unsaved changes.
Future<bool> showM360DiscardDialog(BuildContext context) {
  return showM360ConfirmDialog(
    context,
    title: 'تبدیلیاں محفوظ نہیں ہوئیں',
    message: 'آپ کی تبدیلیاں ابھی محفوظ نہیں ہوئیں۔ '
        'اگر آپ ابھی واپس گئے تو یہ تبدیلیاں ضائع ہو جائیں گی۔',
    confirmLabel: 'تبدیلیاں چھوڑ دیں',
    cancelLabel: 'ترمیم جاری رکھیں',
    danger: true,
  );
}

/// One registered dirty surface.
class _DirtyEntry {
  _DirtyEntry({required this.isDirty, required this.onDiscard});

  final bool Function() isDirty;
  final VoidCallback? onDiscard;
}

/// Registry of currently-mounted dirty surfaces, for navigation that
/// is not a route pop (shell destination switch / in-shell back).
class M360DirtyRegistry {
  M360DirtyRegistry._();

  static final Map<String, _DirtyEntry> _entries = {};

  /// Registers (or replaces) the dirty state for [id].
  static void register(
    String id, {
    required bool Function() isDirty,
    VoidCallback? onDiscard,
  }) {
    _entries[id] = _DirtyEntry(isDirty: isDirty, onDiscard: onDiscard);
  }

  /// Removes [id]; called by the guard on dispose.
  static void unregister(String id) => _entries.remove(id);

  /// Whether any registered surface currently holds unsaved edits.
  /// [exceptId] skips one entry (a screen asking about its own
  /// in-screen switch still wants its own entry counted, so the
  /// default counts everything).
  static bool hasDirty({String? exceptId}) =>
      _entries.entries.any((e) => e.key != exceptId && e.value.isDirty());

  /// Asks before leaving dirty surfaces. Returns true when it is
  /// safe to leave: either nothing is dirty, or the user confirmed
  /// discarding (registered `onDiscard` callbacks run first so the
  /// surfaces clear their edits).
  static Future<bool> confirmLeave(BuildContext context) async {
    final dirty = _entries.values.where((e) => e.isDirty()).toList();
    if (dirty.isEmpty) return true;
    final discard = await showM360DiscardDialog(context);
    if (!discard) return false;
    for (final entry in dirty) {
      entry.onDiscard?.call();
    }
    return true;
  }

  /// Test hook: drops every registration.
  @visibleForTesting
  static void clearForTest() => _entries.clear();
}

/// Wraps [child] and guards unsaved edits against route pops.
///
/// [isDirty] is evaluated on every build (and, when
/// [dirtyListenable] is given, whenever it notifies — pass
/// `Listenable.merge(controllers)` for text-field forms so typing
/// re-evaluates without the parent rebuilding).
///
/// [onDiscard] runs when the user confirms discarding, before the
/// pop proceeds — clear the edits there. For shell destinations set
/// [popOnDiscard] false: the surface lives inside the shell route,
/// so popping would close the whole shell; discarding only clears
/// the edits and the user navigates again (the registry hook in the
/// shell covers destination switches).
class M360DirtyGuard extends StatefulWidget {
  /// Creates a dirty guard.
  const M360DirtyGuard({
    super.key,
    required this.isDirty,
    required this.child,
    this.dirtyListenable,
    this.onDiscard,
    this.popOnDiscard = true,
    this.registryId,
  });

  /// Whether unsaved edits currently exist.
  final bool Function() isDirty;

  /// The guarded surface.
  final Widget child;

  /// Optional listenable (e.g. merged text controllers) that
  /// re-evaluates [isDirty] on change.
  final Listenable? dirtyListenable;

  /// Clears the edits after the user confirms discarding.
  final VoidCallback? onDiscard;

  /// Whether confirming discard pops this route. False for shell
  /// destinations (see class doc).
  final bool popOnDiscard;

  /// When set, registers with [M360DirtyRegistry] under this id so
  /// shell destination switches can be guarded too.
  final String? registryId;

  @override
  State<M360DirtyGuard> createState() => _M360DirtyGuardState();
}

class _M360DirtyGuardState extends State<M360DirtyGuard> {
  bool _discarding = false;
  bool _asking = false;

  @override
  void initState() {
    super.initState();
    widget.dirtyListenable?.addListener(_reevaluate);
    _register();
  }

  @override
  void didUpdateWidget(M360DirtyGuard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.dirtyListenable != widget.dirtyListenable) {
      oldWidget.dirtyListenable?.removeListener(_reevaluate);
      widget.dirtyListenable?.addListener(_reevaluate);
    }
    if (oldWidget.registryId != widget.registryId) {
      if (oldWidget.registryId != null) {
        M360DirtyRegistry.unregister(oldWidget.registryId!);
      }
      _register();
    } else {
      // Refresh the closures so the registry always reads live state.
      _register();
    }
  }

  @override
  void dispose() {
    widget.dirtyListenable?.removeListener(_reevaluate);
    if (widget.registryId != null) {
      M360DirtyRegistry.unregister(widget.registryId!);
    }
    super.dispose();
  }

  void _register() {
    final id = widget.registryId;
    if (id == null) return;
    M360DirtyRegistry.register(
      id,
      isDirty: widget.isDirty,
      onDiscard: widget.onDiscard,
    );
  }

  void _reevaluate() {
    if (mounted) setState(() {});
  }

  Future<void> _onPopInvoked(bool didPop, Object? result) async {
    if (didPop || _asking) return;
    _asking = true;
    try {
      final discard = await showM360DiscardDialog(context);
      if (!discard || !mounted) return;
      widget.onDiscard?.call();
      if (!widget.popOnDiscard) return;
      setState(() => _discarding = true);
      Navigator.of(context).pop(result);
    } finally {
      _asking = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final dirty = !_discarding && widget.isDirty();
    return PopScope<Object?>(
      canPop: !dirty,
      onPopInvokedWithResult: _onPopInvoked,
      child: widget.child,
    );
  }
}

/// Dirty tracking for dialog forms (UI-H4, major edit dialogs).
///
/// Mix into a form's [State], list its text controllers in
/// [dirtyControllers] (plus any selection state in
/// [dirtySnapshotExtra]), and wrap the form body in [guardForm].
/// The baseline snapshot is captured on first build — after
/// initState seeding, before the user can type — so edit forms
/// seeded with existing values start clean and any change (typed
/// or selected) makes the form dirty. Barrier tap, system back
/// and a `maybePop()` cancel then ask before discarding; the
/// save-success `Navigator.pop(result)` stays unguarded.
mixin M360DirtyFormMixin<T extends StatefulWidget> on State<T> {
  String? _dirtyBaseline;

  /// Text controllers whose contents define dirtiness.
  List<TextEditingController> get dirtyControllers;

  /// Non-controller selection state (dropdowns, dates, chips)
  /// folded into the snapshot; override when the form has any.
  String get dirtySnapshotExtra => '';

  String get _dirtySnapshot => [
        for (final c in dirtyControllers) c.text,
        dirtySnapshotExtra,
      ].join('|');

  /// Whether the form differs from its seeded baseline.
  bool get isFormDirty =>
      _dirtyBaseline != null && _dirtySnapshot != _dirtyBaseline;

  /// Wraps [child] in the dirty guard, capturing the baseline on
  /// first build. Pass [registryId] for shell-destination forms
  /// (results/certificates class) so destination switches ask
  /// before discarding, exactly like attendance/namaz/calendar;
  /// [popOnDiscard] false there (the shell route must not pop).
  Widget guardForm(
    Widget child, {
    String? registryId,
    bool popOnDiscard = true,
    VoidCallback? onDiscard,
  }) {
    _dirtyBaseline ??= _dirtySnapshot;
    return M360DirtyGuard(
      isDirty: () => isFormDirty,
      dirtyListenable: Listenable.merge(dirtyControllers),
      registryId: registryId,
      popOnDiscard: popOnDiscard,
      onDiscard: onDiscard,
      child: child,
    );
  }
}

/// Dirty guard for dialog forms whose controllers are created by the
/// caller (the module-clone pattern: controllers in an async function,
/// `showDialog` with a plain builder — no [State] to mix
/// [M360DirtyFormMixin] into). Wrap the dialog widget:
///
/// ```dart
/// builder: (ctx) => M360GuardedForm(
///   controllers: [name, capacity],
///   child: M360Dialog(...),
/// )
/// ```
///
/// The baseline is the controllers' text at first build (seeded edit
/// values start clean). Barrier tap / system back / a `maybePop()`
/// cancel ask before discarding; the save-success `Navigator.pop`
/// stays unguarded, exactly like [M360DirtyGuard]. [extraSnapshot]
/// folds non-controller selection state (dropdowns, chips) in — pass
/// a closure reading the builder's local variables; it is re-read on
/// every controller change and every rebuild of this widget's parent
/// (StatefulBuilder dialogs rebuild the whole dialog, guard included).
class M360GuardedForm extends StatefulWidget {
  /// Creates a guarded dialog form wrapper.
  const M360GuardedForm({
    super.key,
    required this.controllers,
    required this.child,
    this.extraSnapshot,
  });

  /// Text controllers whose contents define dirtiness.
  final List<TextEditingController> controllers;

  /// The dialog widget.
  final Widget child;

  /// Optional non-controller selection state, snapshotted as text.
  final String Function()? extraSnapshot;

  @override
  State<M360GuardedForm> createState() => _M360GuardedFormState();
}

class _M360GuardedFormState extends State<M360GuardedForm> {
  String? _baseline;

  String get _snapshot => [
        for (final c in widget.controllers) c.text,
        widget.extraSnapshot?.call() ?? '',
      ].join('|');

  @override
  Widget build(BuildContext context) {
    _baseline ??= _snapshot;
    return M360DirtyGuard(
      isDirty: () => _snapshot != _baseline,
      dirtyListenable: Listenable.merge(widget.controllers),
      child: widget.child,
    );
  }
}
