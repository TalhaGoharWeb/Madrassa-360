/// نقل ماڈل
/// Transport models (Phase 15d, migration 078).
library;

/// راستہ — a transport route with its vehicle + driver.
class TransportRoute {
  final String id;
  final String tenantId;
  final String name;
  final String? vehicleNo;
  final String? driverName;
  final String? driverPhone;
  final int capacity;

  /// Monthly transport fee per rider (rupees); 0 = free/no charge.
  final double monthlyFee;
  final String? notes;

  const TransportRoute({
    required this.id,
    required this.tenantId,
    required this.name,
    this.vehicleNo,
    this.driverName,
    this.driverPhone,
    this.capacity = 0,
    this.monthlyFee = 0,
    this.notes,
  });

  factory TransportRoute.fromJson(Map<String, dynamic> j) => TransportRoute(
        id: j['id'] as String,
        tenantId: j['tenant_id'] as String? ?? '',
        name: j['name'] as String? ?? '',
        vehicleNo: j['vehicle_no'] as String?,
        driverName: j['driver_name'] as String?,
        driverPhone: j['driver_phone'] as String?,
        capacity: (j['capacity'] as num?)?.toInt() ?? 0,
        monthlyFee: (j['monthly_fee'] as num?)?.toDouble() ?? 0,
        notes: j['notes'] as String?,
      );

  Map<String, dynamic> toInsertJson() => {
        if (id.isNotEmpty) 'id': id,
        'tenant_id': tenantId,
        'name': name,
        'vehicle_no': _blank(vehicleNo),
        'driver_name': _blank(driverName),
        'driver_phone': _blank(driverPhone),
        'capacity': capacity,
        'monthly_fee': monthlyFee,
        'notes': _blank(notes),
      };
}

String? _blank(String? v) => (v == null || v.trim().isEmpty) ? null : v.trim();

/// سوار — a student riding a route.
class TransportStudent {
  final String id;
  final String tenantId;
  final String routeId;
  final String studentId;
  final String? studentName;
  final String? stopName;
  final bool isActive;

  const TransportStudent({
    required this.id,
    required this.tenantId,
    required this.routeId,
    required this.studentId,
    this.studentName,
    this.stopName,
    this.isActive = true,
  });

  factory TransportStudent.fromJson(Map<String, dynamic> j) {
    final student = j['students'];
    return TransportStudent(
      id: j['id'] as String,
      tenantId: j['tenant_id'] as String? ?? '',
      routeId: j['route_id'] as String? ?? '',
      studentId: j['student_id'] as String? ?? '',
      studentName: student is Map
          ? student['name'] as String?
          : j['student_name'] as String?,
      stopName: j['stop_name'] as String?,
      isActive: j['is_active'] as bool? ?? true,
    );
  }

  Map<String, dynamic> toInsertJson() => {
        'tenant_id': tenantId,
        'route_id': routeId,
        'student_id': studentId,
        'stop_name': _blank(stopName),
        'is_active': isActive,
      };
}

/// Occupancy math for one route (pure, unit-tested).
class RouteOccupancy {
  final TransportRoute route;
  final List<TransportStudent> riders;
  const RouteOccupancy({required this.route, required this.riders});

  int get occupied => riders.length;

  /// Capacity 0 = unset (no limit enforced server-side either).
  bool get isFull => route.capacity > 0 && occupied >= route.capacity;
  int get free =>
      route.capacity <= 0 ? 0 : (route.capacity - occupied).clamp(0, 1 << 30);

  /// Expected monthly transport income from this route (rupees).
  double get monthlyIncome => route.monthlyFee * occupied;
}

/// Group active riders by route (pure).
Map<String, List<TransportStudent>> ridersByRoute(
    List<TransportStudent> riders) {
  final out = <String, List<TransportStudent>>{};
  for (final r in riders.where((r) => r.isActive)) {
    out.putIfAbsent(r.routeId, () => []).add(r);
  }
  return out;
}

/// Result of the monthly-fee charge RPC.
class TransportChargeResult {
  final int charged;
  final int skipped;
  final double total;
  const TransportChargeResult({
    required this.charged,
    required this.skipped,
    required this.total,
  });

  factory TransportChargeResult.fromJson(Map<String, dynamic> j) =>
      TransportChargeResult(
        charged: (j['charged'] as num?)?.toInt() ?? 0,
        skipped: (j['skipped'] as num?)?.toInt() ?? 0,
        total: (j['total'] as num?)?.toDouble() ?? 0,
      );
}
