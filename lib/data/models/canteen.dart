/// کینٹین ماڈل
/// Canteen models (Phase 15d, migration 078). Sales are recorded
/// rows; posting into finance income is deferred (no canteen fund
/// type in income.source_type — same posture as library fines).
///
/// Money is integer paisa (Wave D, CODE Low: no double money);
/// rupee getters exist for display formatting only. Parsing is
/// defensive (json_parse) — one malformed row never kills a list.
library;

import '../../core/utils/json_parse.dart';

/// چیز — a canteen item with stock.
class CanteenItem {
  final String id;
  final String tenantId;
  final String name;
  final int pricePaisa;
  final int stock;
  final bool isActive;

  /// Wave F: true only when the user explicitly changed the stock
  /// figure in the edit form. An edit that merely carries the
  /// loaded stock value must not write it back (sales may have
  /// decremented server stock since the form opened).
  final bool stockExplicitlySet;

  const CanteenItem({
    required this.id,
    required this.tenantId,
    required this.name,
    this.pricePaisa = 0,
    this.stock = 0,
    this.isActive = true,
    this.stockExplicitlySet = false,
  });

  double get price => pricePaisa / 100;
  bool get inStock => stock > 0;

  factory CanteenItem.fromJson(Map<String, dynamic> j) => CanteenItem(
        id: jsonString(j['id']),
        tenantId: jsonString(j['tenant_id']),
        name: jsonString(j['name']),
        pricePaisa: jsonPaisa(j['price']),
        stock: jsonInt(j['stock']),
        isActive: jsonBool(j['is_active'], true),
      );

  Map<String, dynamic> toInsertJson() => {
        if (id.isNotEmpty) 'id': id,
        'tenant_id': tenantId,
        'name': name,
        'price': pricePaisa / 100,
        'stock': stock,
        'is_active': isActive,
      };

  /// Update payload for an EXISTING item (Wave F stock
  /// resurrection): `stock` is omitted unless [includeStock] —
  /// the caller explicitly changed the stock figure. The old edit
  /// path sent the full row including the stock value loaded when
  /// the form opened, so editing a name/price after sales had
  /// decremented server stock silently resurrected the sold units
  /// (stale local value overwrote the server's). Sales own stock
  /// decrements (canteen_record_sale RPC); an item edit must not.
  Map<String, dynamic> toUpdateJson({bool includeStock = false}) => {
        'name': name,
        'price': pricePaisa / 100,
        if (includeStock) 'stock': stock,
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
  final int unitPricePaisa;
  final int amountPaisa;
  final DateTime soldOn;

  const CanteenSale({
    required this.id,
    required this.tenantId,
    required this.itemId,
    this.itemName,
    this.studentId,
    this.studentName,
    required this.qty,
    required this.unitPricePaisa,
    required this.amountPaisa,
    required this.soldOn,
  });

  double get unitPrice => unitPricePaisa / 100;
  double get amount => amountPaisa / 100;

  factory CanteenSale.fromJson(Map<String, dynamic> j) {
    final item = j['canteen_items'];
    final student = j['students'];
    return CanteenSale(
      id: jsonString(j['id']),
      tenantId: jsonString(j['tenant_id']),
      itemId: jsonString(j['item_id']),
      itemName: item is Map ? jsonStringOrNull(item['name']) : null,
      studentId: jsonStringOrNull(j['student_id']),
      studentName: student is Map ? jsonStringOrNull(student['name']) : null,
      qty: jsonInt(j['qty']),
      unitPricePaisa: jsonPaisa(j['unit_price']),
      amountPaisa: jsonPaisa(j['amount']),
      soldOn: jsonDate(j['sold_on']) ?? DateTime.now(),
    );
  }
}

/// Sales summary math (pure, unit-tested). Paisa-exact.
class CanteenDaySummary {
  final int saleCount;
  final int itemCount;
  final int totalPaisa;
  const CanteenDaySummary({
    required this.saleCount,
    required this.itemCount,
    required this.totalPaisa,
  });

  double get totalAmount => totalPaisa / 100;

  static CanteenDaySummary of(List<CanteenSale> sales) => CanteenDaySummary(
        saleCount: sales.length,
        itemCount: sales.fold(0, (s, x) => s + x.qty),
        totalPaisa: sales.fold(0, (s, x) => s + x.amountPaisa),
      );
}

/// Low-stock items at or below [threshold] (pure).
List<CanteenItem> lowStockItems(List<CanteenItem> items, {int threshold = 5}) =>
    items.where((i) => i.isActive && i.stock <= threshold).toList();
