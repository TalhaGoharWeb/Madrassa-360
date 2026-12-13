/// کینٹین ماڈل
/// Canteen models (Phase 15d, migration 078). Sales are recorded
/// rows; posting into finance income is deferred (no canteen fund
/// type in income.source_type — same posture as library fines).
library;

/// چیز — a canteen item with stock.
class CanteenItem {
  final String id;
  final String tenantId;
  final String name;
  final double price;
  final int stock;
  final bool isActive;

  const CanteenItem({
    required this.id,
    required this.tenantId,
    required this.name,
    this.price = 0,
    this.stock = 0,
    this.isActive = true,
  });

  bool get inStock => stock > 0;

  factory CanteenItem.fromJson(Map<String, dynamic> j) => CanteenItem(
        id: j['id'] as String,
        tenantId: j['tenant_id'] as String? ?? '',
        name: j['name'] as String? ?? '',
        price: (j['price'] as num?)?.toDouble() ?? 0,
        stock: (j['stock'] as num?)?.toInt() ?? 0,
        isActive: j['is_active'] as bool? ?? true,
      );

  Map<String, dynamic> toInsertJson() => {
        if (id.isNotEmpty) 'id': id,
        'tenant_id': tenantId,
        'name': name,
        'price': price,
        'stock': stock,
        'is_active': isActive,
      };
}

/// فروخت — one recorded sale (price snapshot at sale time).
class CanteenSale {
  final String id;
  final String tenantId;
  final String itemId;
  final String? itemName;
  final String? studentId;
  final String? studentName;
  final int qty;
  final double unitPrice;
  final double amount;
  final DateTime soldOn;

  const CanteenSale({
    required this.id,
    required this.tenantId,
    required this.itemId,
    this.itemName,
    this.studentId,
    this.studentName,
    required this.qty,
    required this.unitPrice,
    required this.amount,
    required this.soldOn,
  });

  factory CanteenSale.fromJson(Map<String, dynamic> j) {
    final item = j['canteen_items'];
    final student = j['students'];
    return CanteenSale(
      id: j['id'] as String,
      tenantId: j['tenant_id'] as String? ?? '',
      itemId: j['item_id'] as String? ?? '',
      itemName: item is Map ? item['name'] as String? : null,
      studentId: j['student_id'] as String?,
      studentName: student is Map ? student['name'] as String? : null,
      qty: (j['qty'] as num?)?.toInt() ?? 0,
      unitPrice: (j['unit_price'] as num?)?.toDouble() ?? 0,
      amount: (j['amount'] as num?)?.toDouble() ?? 0,
      soldOn:
          DateTime.tryParse(j['sold_on'] as String? ?? '') ?? DateTime.now(),
    );
  }
}

/// Sales summary math (pure, unit-tested).
class CanteenDaySummary {
  final int saleCount;
  final int itemCount;
  final double totalAmount;
  const CanteenDaySummary({
    required this.saleCount,
    required this.itemCount,
    required this.totalAmount,
  });

  static CanteenDaySummary of(List<CanteenSale> sales) => CanteenDaySummary(
        saleCount: sales.length,
        itemCount: sales.fold(0, (s, x) => s + x.qty),
        totalAmount: sales.fold(0.0, (s, x) => s + x.amount),
      );
}

/// Low-stock items at or below [threshold] (pure).
List<CanteenItem> lowStockItems(List<CanteenItem> items, {int threshold = 5}) =>
    items.where((i) => i.isActive && i.stock <= threshold).toList();
