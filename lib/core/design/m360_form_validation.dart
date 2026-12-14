import 'package:flutter/material.dart';

/// مدرسہ 360 — فارم تصدیق مددگار
/// Shared form-validation pattern (deep audit 2026-12-14, Area 4
/// Medium: validation was submit-only with no scroll-to-error, so
/// on long forms — admission, student/staff dialogs, certificates —
/// tapping save appeared to do nothing because the Urdu error sat
/// off-screen above the fold).
///
/// The pattern for long forms:
/// * `Form(autovalidateMode: AutovalidateMode.onUserInteraction)` —
///   a field validates after the user interacts with it (never
///   before, so a fresh form shows no red), and a fixed field
///   clears its error immediately instead of waiting for resubmit.
/// * On submit call [m360ValidateForm] instead of
///   `formKey.currentState!.validate()`: same result, but on
///   failure it scrolls the FIRST errored field into view and
///   moves focus to it, so the save button never looks dead.

/// Validates [formKey]; on failure scrolls to and focuses the
/// first field carrying an error. Returns true when valid (or when
/// the form is not mounted — callers treat that as "do not save"
/// via their existing `?? false`, so pass the key, not the state).
bool m360ValidateForm(GlobalKey<FormState> formKey) {
  final state = formKey.currentState;
  if (state == null) return false;
  if (state.validate()) return true;
  final context = formKey.currentContext;
  if (context != null) {
    // Let the error text lay out first, then reveal the field.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (context.mounted) _scrollToFirstError(context);
    });
  }
  return false;
}

/// Scrolls [target] (a section/field anchor key) into view — for
/// non-Form validation (certificates: student/class/exam pickers
/// validated by hand) so the missing choice is shown, not just
/// named in a notice at the bottom of a long list.
void m360ScrollToKey(GlobalKey target) {
  final context = target.currentContext;
  if (context == null) return;
  Scrollable.ensureVisible(
    context,
    alignment: 0.15,
    duration: const Duration(milliseconds: 300),
    curve: Curves.easeInOut,
  );
}

void _scrollToFirstError(BuildContext formContext) {
  FormFieldState<Object?>? firstError;
  void visit(Element element) {
    if (firstError != null) return;
    if (element is StatefulElement && element.state is FormFieldState) {
      final field = element.state as FormFieldState<Object?>;
      if (field.hasError) {
        firstError = field;
        return;
      }
    }
    element.visitChildren(visit);
  }

  formContext.visitChildElements(visit);
  final field = firstError;
  if (field == null || !field.context.mounted) return;
  Scrollable.ensureVisible(
    field.context,
    alignment: 0.2,
    duration: const Duration(milliseconds: 300),
    curve: Curves.easeInOut,
  );
  // Focus the field so the keyboard lands where the fix is needed
  // and TalkBack announces the error. Fields without a focus node
  // in scope (dropdowns) simply keep the scroll.
  final focusNode = Focus.maybeOf(field.context);
  if (focusNode != null && !focusNode.hasFocus) {
    focusNode.requestFocus();
  }
}
