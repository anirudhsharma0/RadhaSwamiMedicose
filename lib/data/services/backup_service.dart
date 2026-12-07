import 'dart:convert';
import 'dart:io';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:excel/excel.dart';
import 'package:file_picker/file_picker.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import '../../providers/dashboard_provider.dart';
import 'update_service.dart';

class BackupService {
  static final BackupService instance = BackupService._init();
  BackupService._init();

  /// Recursively converts Firestore Timestamp / DateTime values into JSON-safe ISO strings.
  dynamic _toJsonSafe(dynamic value) {
    if (value is Timestamp) {
      return value.toDate().toIso8601String();
    }
    if (value is DateTime) {
      return value.toIso8601String();
    }
    if (value is Map) {
      return value.map((k, v) => MapEntry(k.toString(), _toJsonSafe(v)));
    }
    if (value is List) {
      return value.map(_toJsonSafe).toList();
    }
    return value;
  }

  Future<String?> _pickSavePath({
    required String dialogTitle,
    required String defaultFileName,
    required String extension,
  }) async {
    try {
      final path = await FilePicker.platform.saveFile(
        dialogTitle: dialogTitle,
        fileName: defaultFileName,
        type: FileType.custom,
        allowedExtensions: [extension],
      );
      if (path != null && path.trim().isNotEmpty) {
        return path.toLowerCase().endsWith('.$extension') ? path : '$path.$extension';
      }
      return null; // User cancelled
    } catch (_) {
      final dir = await getApplicationDocumentsDirectory();
      return '${dir.path}${Platform.pathSeparator}$defaultFileName';
    }
  }

  /// Export complete store data (bills, inventory, customers, suppliers, purchases, vouchers) to JSON.
  Future<String?> exportFullJsonBackup(DashboardProvider provider) async {
    final stamp = DateFormat('yyyyMMdd_HHmm').format(DateTime.now());
    final savePath = await _pickSavePath(
      dialogTitle: 'Save Full Store Backup (.json)',
      defaultFileName: 'RadhaSwamiMedicose_Backup_$stamp.json',
      extension: 'json',
    );
    if (savePath == null) return null;

    final payload = {
      'meta': {
        'app': 'WisdomPharma',
        'version': UpdateService.currentVersion,
        'pharmacyName': provider.pharmacyName,
        'storeAddress': provider.storeAddress,
        'gstin': provider.gstin,
        'exportedAt': DateTime.now().toIso8601String(),
      },
      'counts': {
        'bills': provider.bills.length,
        'inventory': provider.inventory.length,
        'customers': provider.customers.length,
        'suppliers': provider.suppliers.length,
        'purchaseBills': provider.purchaseBills.length,
        'vouchers': provider.vouchers.length,
        'customerPayments': provider.customerPayments.length,
      },
      'bills': provider.bills.map((b) => _toJsonSafe({'id': b.id, ...b.toMap()})).toList(),
      'inventory': provider.inventory.map((i) => _toJsonSafe({'id': i.id, ...i.toMap()})).toList(),
      'customers': provider.customers.map((c) => _toJsonSafe({'id': c.id, ...c.toMap()})).toList(),
      'suppliers': provider.suppliers.map((s) => _toJsonSafe({'id': s.id, ...s.toMap()})).toList(),
      'purchaseBills': provider.purchaseBills.map((p) => _toJsonSafe({'id': p.id, ...p.toMap()})).toList(),
      'vouchers': provider.vouchers.map((v) => _toJsonSafe({'id': v.id, ...v.toMap()})).toList(),
      'customerPayments': provider.customerPayments.map((p) => _toJsonSafe({'id': p.id, ...p.toMap()})).toList(),
    };

    final jsonStr = const JsonEncoder.withIndent('  ').convert(payload);
    final file = File(savePath);
    await file.writeAsString(jsonStr);
    return savePath;
  }

  /// Export multi-sheet Excel workbook (.xlsx) with Stock, Sales, Purchases, Customers & Suppliers.
  Future<String?> exportStoreExcelReport(DashboardProvider provider) async {
    final stamp = DateFormat('yyyyMMdd_HHmm').format(DateTime.now());
    final savePath = await _pickSavePath(
      dialogTitle: 'Export Store Excel Report (.xlsx)',
      defaultFileName: 'RadhaSwamiMedicose_Report_$stamp.xlsx',
      extension: 'xlsx',
    );
    if (savePath == null) return null;

    final excel = Excel.createExcel();
    final dateFmt = DateFormat('dd-MM-yyyy hh:mm a');
    final shortDateFmt = DateFormat('dd-MM-yyyy');

    // 1. Stock Inventory Sheet (use default Sheet1 renamed)
    final defaultSheet = excel.getDefaultSheet() ?? 'Sheet1';
    excel.rename(defaultSheet, 'Stock Inventory');
    final invSheet = excel['Stock Inventory'];
    invSheet.appendRow([
      TextCellValue('Medicine Name'),
      TextCellValue('Batch'),
      TextCellValue('Supplier'),
      TextCellValue('Expiry'),
      TextCellValue('Quantity'),
      TextCellValue('Min Alert'),
      TextCellValue('Purchase Rate'),
      TextCellValue('Sale Rate'),
      TextCellValue('MRP'),
    ]);
    for (final item in provider.inventory) {
      invSheet.appendRow([
        TextCellValue(item.medicineName),
        TextCellValue(item.batchNumber),
        TextCellValue(item.supplierName),
        TextCellValue(item.expiryDate),
        IntCellValue(item.quantity),
        IntCellValue(item.minStockLevel),
        DoubleCellValue(item.purchasePrice),
        DoubleCellValue(item.salePrice),
        DoubleCellValue(item.mrp),
      ]);
    }

    // 2. Sales Bills Sheet
    final salesSheet = excel['Sales Bills'];
    salesSheet.appendRow([
      TextCellValue('Bill Number'),
      TextCellValue('Date'),
      TextCellValue('Customer'),
      TextCellValue('Phone'),
      TextCellValue('Payment Mode'),
      TextCellValue('Total'),
      TextCellValue('Discount'),
      TextCellValue('GST'),
      TextCellValue('Net Amount'),
      TextCellValue('Status'),
    ]);
    for (final bill in provider.bills) {
      salesSheet.appendRow([
        TextCellValue(bill.billNumber),
        TextCellValue(dateFmt.format(bill.createdAt)),
        TextCellValue(bill.customerName),
        TextCellValue(bill.customerPhone),
        TextCellValue(bill.paymentMode),
        DoubleCellValue(bill.totalAmount),
        DoubleCellValue(bill.discount),
        DoubleCellValue(bill.gstAmount),
        DoubleCellValue(bill.netAmount),
        TextCellValue(bill.status),
      ]);
    }

    // 3. Purchase Bills Sheet
    final purSheet = excel['Purchase Bills'];
    purSheet.appendRow([
      TextCellValue('Bill Number'),
      TextCellValue('Bill Date'),
      TextCellValue('Supplier'),
      TextCellValue('Items Count'),
      TextCellValue('Total Amount'),
      TextCellValue('Paid Amount'),
      TextCellValue('Due Amount'),
      TextCellValue('Payment Mode'),
    ]);
    for (final pb in provider.purchaseBills) {
      purSheet.appendRow([
        TextCellValue(pb.billNumber),
        TextCellValue(shortDateFmt.format(pb.billDate)),
        TextCellValue(pb.supplierName),
        IntCellValue(pb.itemsCount),
        DoubleCellValue(pb.totalAmount),
        DoubleCellValue(pb.paidAmount),
        DoubleCellValue(pb.dueAmount),
        TextCellValue(pb.paymentMode),
      ]);
    }

    // 4. Customer Khata Sheet
    final custSheet = excel['Customer Khata'];
    custSheet.appendRow([
      TextCellValue('Customer Name'),
      TextCellValue('Phone'),
      TextCellValue('Pending Balance'),
    ]);
    for (final c in provider.customers) {
      custSheet.appendRow([
        TextCellValue(c.name),
        TextCellValue(c.phone),
        DoubleCellValue(c.pendingBalance),
      ]);
    }

    // 5. Supplier Khata Sheet
    final supSheet = excel['Supplier Khata'];
    supSheet.appendRow([
      TextCellValue('Supplier Name'),
      TextCellValue('Contact'),
      TextCellValue('Pending Due'),
      TextCellValue('GSTIN'),
      TextCellValue('Address'),
    ]);
    for (final s in provider.suppliers) {
      supSheet.appendRow([
        TextCellValue(s.name),
        TextCellValue(s.contact),
        DoubleCellValue(s.due),
        TextCellValue(s.gstin ?? ''),
        TextCellValue(s.address ?? ''),
      ]);
    }

    final bytes = excel.encode();
    if (bytes == null) {
      throw Exception('Excel file encode failed.');
    }
    final file = File(savePath);
    await file.writeAsBytes(bytes, flush: true);
    return savePath;
  }
}

