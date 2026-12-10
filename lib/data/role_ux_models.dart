part of 'role_ux_repository.dart';

// W5B split (REG-P2-045/046/047): moved verbatim from role_ux_repository.dart; behaviour unchanged.

// ─────────────────────────────────────────────────────────────

/// One tenant member, resolved for the active tenant.
class TenantUser {
  const TenantUser({
    required this.id,
    required this.name,
    required this.email,
    this.phone = '',
    required this.roleKey,
    required this.roleUrdu,
    required this.isActive,
    required this.banned,
    this.lastSignInAt,
    this.createdAt,
  });

  final String id;
  final String name;
  final String email;
  final String phone;
  final String roleKey;
  final String roleUrdu;

  /// Membership is_active && not auth-banned.
  final bool isActive;
  final bool banned;
  final DateTime? lastSignInAt;
  final DateTime? createdAt;

  String get initials {
    final parts =
        name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return '?';
    String runes(String s) => String.fromCharCodes(s.runes.take(2));
    if (parts.length == 1) {
      return runes(parts.first);
    }
    return String.fromCharCodes(parts.first.runes.take(1)) +
        String.fromCharCodes(parts.last.runes.take(1));
  }
}

/// One tenant role (from `tenant_roles`) with its live permission codes.
class TenantRoleInfo {
  const TenantRoleInfo({
    required this.id,
    required this.key,
    required this.displayUrdu,
    required this.displayName,
    this.description,
    this.isTemplateDefault = false,
    this.permissionCodes = const {},
  });

  final String id;
  final String key;
  final String displayUrdu;
  final String displayName;
  final String? description;
  final bool isTemplateDefault;
  final Set<String> permissionCodes;
}

/// One permission catalog row (from `permissions`, label_urdu seeded by 019).
class PermissionInfo {
  const PermissionInfo({
    required this.id,
    required this.code,
    required this.labelUrdu,
    required this.categoryUrdu,
    required this.sortOrder,
  });

  final String id;
  final String code;
  final String labelUrdu;
  final String categoryUrdu;
  final int sortOrder;
}

class ClassRef {
  const ClassRef({required this.id, required this.name});
  final String id;
  final String name;
}

class StudentRef {
  const StudentRef({required this.id, required this.name});
  final String id;
  final String name;
}

/// Assigned class of a user (from teacher_class_assignments).
class AssignedClassInfo {
  const AssignedClassInfo({required this.id, required this.name});
  final String id;
  final String name;
}

/// Plain-language data scope chosen in the wizard (step 4).
class ScopeSelection {
  const ScopeSelection({
    required this.type,
    this.classIds = const {},
    this.studentIds = const {},
  });

  /// 'all' | 'department' | 'classes' | 'students'
  final String type;
  final Set<String> classIds;
  final Set<String> studentIds;

  /// Codes the server actually enforces scopes for (020 scope_allows).
  static const scopedCodes = <String>{
    'attendance.mark',
    'attendance.edit',
    'attendance.delete',
    'results.enter',
    'results.edit',
  };
}

/// Principal-safety pre-check result (from the `safety_check` edge action).
class SafetyCheck {
  const SafetyCheck({
    required this.ownerCount,
    required this.isLastOwner,
    required this.assignHolderCount,
    required this.isLastAssignHolder,
    this.targetRole,
  });

  final int ownerCount;
  final bool isLastOwner;
  final int assignHolderCount;
  final bool isLastAssignHolder;
  final String? targetRole;
}

/// One audit_logs row for the activity view.
class AuditRow {
  const AuditRow({
    required this.action,
    this.entity,
    required this.createdAt,
    this.actorUserId,
  });

  final String action;
  final String? entity;
  final DateTime createdAt;

  /// auth.users id of the actor; null when unknown.
  final String? actorUserId;
}
