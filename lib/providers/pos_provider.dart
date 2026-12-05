import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../data/models/bill_model.dart';
import '../data/models/medicine_master_model.dart';
import '../data/services/sqlite_service.dart';
import '../data/services/firebase_service.dart';

class HeldBill {
  final String id;
  final String customerName;
  final String customerPhone;
  final List<BillItem> items;
  final double discount;
  final double gstPercentage;
  final String paymentMode;
  final DateTime? billDate;
  final DateTime heldAt;
  final String note;

  HeldBill({
    required this.id,
    required this.customerName,
    required this.customerPhone,
    required this.items,
    required this.discount,
    required this.gstPercentage,
    required this.paymentMode,
    this.billDate,
    required this.heldAt,
    this.note = '',
  });

  double get totalAmount => items.fold(0.0, (sum, item) => sum + item.grossAmount);
  double get taxableAmount => (totalAmount - discount).clamp(0.0, 9999999.0);
  double get netAmount => (taxableAmount + (taxableAmount * gstPercentage / 100.0)).clamp(0.0, 9999999.0);
  int get totalQty => items.fold(0, (sum, item) => sum + item.quantity);

  Map<String, dynamic> toMap() => {
        'id': id,
        'customerName': customerName,
        'customerPhone': customerPhone,
        'items': items.map((e) => e.toMap()).toList(),
        'discount': discount,
        'gstPercentage': gstPercentage,
        'paymentMode': paymentMode,
        'billDate': billDate?.toIso8601String(),
        'heldAt': heldAt.toIso8601String(),
        'note': note,
      };

  factory HeldBill.fromMap(Map<String, dynamic> map) {
    final rawItems = map['items'] as List? ?? [];
    return HeldBill(
      id: map['id']?.toString() ?? 'held_${DateTime.now().millisecondsSinceEpoch}',
      customerName: map['customerName']?.toString() ?? '',
      customerPhone: map['customerPhone']?.toString() ?? '',
      items: rawItems.map((e) => BillItem.fromMap(Map<String, dynamic>.from(e as Map))).toList(),
      discount: (map['discount'] as num?)?.toDouble() ?? 0.0,
      gstPercentage: (map['gstPercentage'] as num?)?.toDouble() ?? 0.0,
      paymentMode: map['paymentMode']?.toString() ?? 'Credit',
      billDate: map['billDate'] != null ? DateTime.tryParse(map['billDate'].toString()) : null,
      heldAt: map['heldAt'] != null ? (DateTime.tryParse(map['heldAt'].toString()) ?? DateTime.now()) : DateTime.now(),
      note: map['note']?.toString() ?? '',
    );
  }
}

class PosProvider extends ChangeNotifier {
  // POS Billing Cart State
  List<BillItem> _cartItems = [];
  String _customerName = '';
  String _customerPhone = '';
  double _discount = 0.0;
  double _gstPercentage = 0.0; // GST % (e.g., 0, 5, 12, 18)
  String _paymentMode = 'Credit';

  // Search autocomplete state
  List<MedicineMasterModel> _searchResults = [];
  bool _isSearching = false;

  // Local storage fallback if Firebase is not initialized
  final List<BillModel> _localFallbackBills = [];
  static const _offlineBillsKey = 'pos_offline_bill_queue_v1';

  // Held bills (Open Tabs)
  final List<HeldBill> _heldBills = [];
  static const _heldBillsKey = 'pos_held_bills_v1';

  DateTime? _billDate;
  Timer? _autoSyncTimer;
  bool _isSyncing = false;

  PosProvider() {
    _loadHeldBills();
    _initializeOfflineQueue();
    _startAutoSyncTimer();
  }

  @override
  void dispose() {
    _autoSyncTimer?.cancel();
    super.dispose();
  }

  void _startAutoSyncTimer() {
    _autoSyncTimer?.cancel();
    // Check every 15 seconds: if offline queue has items and internet is restored, sync silently
    _autoSyncTimer = Timer.periodic(const Duration(seconds: 15), (_) async {
      if (_localFallbackBills.isEmpty || _isSyncing) return;
      final online = await _isOnline();
      if (online) {
        debugPrint('Internet connection detected. Auto-syncing ${_localFallbackBills.length} offline bills in background...');
        await syncOfflineBills();
      }
    });
  }

  /// Ultra-fast check to determine if the device has active internet access.
  /// On Windows/Mobile with Wi-Fi disabled, this throws instantly in <50ms.
  Future<bool> _isOnline() async {
    try {
      final res = await InternetAddress.lookup('google.com')
          .timeout(const Duration(milliseconds: 1200));
      return res.isNotEmpty && res[0].rawAddress.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  Future<void> _initializeOfflineQueue() async {
    await _loadOfflineBills();
    final online = await _isOnline();
    if (online) {
      await syncOfflineBills();
    }
  }

  Future<void> _loadOfflineBills() async {
    // 1. Load from local SQLite database (Desktop)
    try {
      final sqliteBills = await SqliteService.instance.getOfflineBills();
      for (final bill in sqliteBills) {
        if (!_localFallbackBills.any((b) => b.id == bill.id || b.billNumber == bill.billNumber)) {
          _localFallbackBills.add(bill);
        }
      }
    } catch (e) {
      debugPrint('Error loading offline bills from SQLite: $e');
    }

    // 2. Load from SharedPreferences (Mobile or fallback)
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList(_offlineBillsKey) ?? const [];
      for (final raw in saved) {
        final map = Map<String, dynamic>.from(jsonDecode(raw) as Map);
        final bill = BillModel.fromMap(map, map['id']?.toString() ?? 'local_restored');
        if (!_localFallbackBills.any((b) => b.id == bill.id || b.billNumber == bill.billNumber)) {
          _localFallbackBills.add(bill);
        }
      }
    } catch (e) {
      debugPrint('Error loading offline bills from SharedPreferences: $e');
    }

    if (_localFallbackBills.isNotEmpty) notifyListeners();
  }

  Future<void> _persistOfflineBills() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final serialized = _localFallbackBills.map((bill) {
        final map = bill.toMap();
        map['id'] = bill.id;
        map['createdAt'] = bill.createdAt.toIso8601String();
        return jsonEncode(map);
      }).toList();
      await prefs.setStringList(_offlineBillsKey, serialized);
    } catch (e) {
      debugPrint('Error persisting offline bills to SharedPreferences: $e');
    }
  }

  /// Retries bills that were saved locally while the device was offline.
  /// A bill stays in the queue until Firestore accepts it successfully.
  Future<void> syncOfflineBills() async {
    if (_localFallbackBills.isEmpty || _isSyncing) return;
    _isSyncing = true;
    final synced = <BillModel>[];

    try {
      for (final bill in List<BillModel>.from(_localFallbackBills)) {
        try {
          final result = await FirebaseService.instance.createBill(bill)
              .timeout(const Duration(milliseconds: 5000));
          if (result['success'] == true) {
            synced.add(bill);
            if (bill.id != null) {
              await SqliteService.instance.deleteOfflineBill(bill.id!);
            }
          }
        } catch (e) {
          debugPrint('Silent sync paused for bill ${bill.billNumber}: $e');
          // Keep remaining bills on-device for the next background retry.
          break;
        }
      }

      if (synced.isNotEmpty) {
        _localFallbackBills.removeWhere((b) => synced.contains(b));
        await _persistOfflineBills();
        notifyListeners();
        debugPrint('Successfully synced ${synced.length} offline bills to Cloud Firestore.');
      }
    } finally {
      _isSyncing = false;
    }
  }

  // Getters
  List<BillItem> get cartItems => _cartItems;
  List<HeldBill> get heldBills => List.unmodifiable(_heldBills);
  String get customerName => _customerName;
  String get customerPhone => _customerPhone;
  double get discount => _discount;
  double get gstPercentage => _gstPercentage;
  String get paymentMode => _paymentMode;
  DateTime get billDate => _billDate ?? DateTime.now();

  bool get isCustomBillDate {
    if (_billDate == null) return false;
    final now = DateTime.now();
    return !(_billDate!.year == now.year && _billDate!.month == now.month && _billDate!.day == now.day);
  }
  List<MedicineMasterModel> get searchResults => _searchResults;
  bool get isSearching => _isSearching;

  double get totalAmount {
    return _cartItems.fold(0.0, (sum, item) => sum + item.grossAmount);
  }


  double get taxableAmount {
    return (totalAmount - _discount).clamp(0.0, 9999999.0);
  }

  double get gstAmount {
    return (taxableAmount * _gstPercentage / 100.0);
  }

  double get netAmount {
    return (taxableAmount + gstAmount).clamp(0.0, 9999999.0);
  }

  // Setters & Cart Actions
  void setCustomerName(String name) {
    _customerName = name;
    notifyListeners();
  }

  void setCustomerPhone(String phone) {
    _customerPhone = phone;
    notifyListeners();
  }

  void setDiscount(double amount) {
    _discount = amount;
    notifyListeners();
  }

  void setGstPercentage(double rate) {
    _gstPercentage = rate;
    notifyListeners();
  }

  void setPaymentMode(String mode) {
    _paymentMode = mode;
    notifyListeners();
  }

  void setBillDate(DateTime? date) {
    _billDate = date;
    notifyListeners();
  }

  // Clear POS billing sheet
  void resetCart({bool preserveBillDate = true}) {
    _cartItems = [];
    _customerName = '';
    _customerPhone = '';
    _discount = 0.0;
    _gstPercentage = 0.0;
    _paymentMode = 'Credit';
    if (!preserveBillDate) {
      _billDate = null;
    }
    _searchResults = [];
    notifyListeners();
  }

  // Auto-complete medicine search from SQLite (Desktop-only)
  Future<void> searchMedicines(String query) async {
    final clean = query.trim();
    if (clean.isEmpty) {
      if (_searchResults.isNotEmpty || _isSearching) {
        _searchResults = [];
        _isSearching = false;
        notifyListeners();
      }
      return;
    }

    try {
      _searchResults = await SqliteService.instance.searchMedicines(clean);
    } catch (e) {
      debugPrint('SQLite Search Error: $e');
      _searchResults = [];
    }

    _isSearching = false;
    notifyListeners();
  }

  Future<void> _loadHeldBills() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList(_heldBillsKey) ?? const [];
      _heldBills.clear();
      for (final raw in saved) {
        final map = Map<String, dynamic>.from(jsonDecode(raw) as Map);
        _heldBills.add(HeldBill.fromMap(map));
      }
      if (_heldBills.isNotEmpty) notifyListeners();
    } catch (e) {
      debugPrint('Error loading held bills: $e');
    }
  }

  Future<void> _persistHeldBills() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(
        _heldBillsKey,
        _heldBills.map((b) => jsonEncode(b.toMap())).toList(),
      );
    } catch (e) {
      debugPrint('Error saving held bills: $e');
    }
  }

  /// Hold the current active bill and clear the cart for the next customer.
  Future<HeldBill?> holdCurrentBill({String note = ''}) async {
    if (_cartItems.isEmpty) return null;
    final held = HeldBill(
      id: 'hold_${DateTime.now().millisecondsSinceEpoch}',
      customerName: _customerName.trim().isEmpty ? 'Walk-in Customer' : _customerName.trim(),
      customerPhone: _customerPhone.trim(),
      items: List<BillItem>.from(_cartItems),
      discount: _discount,
      gstPercentage: _gstPercentage,
      paymentMode: _paymentMode,
      billDate: _billDate,
      heldAt: DateTime.now(),
      note: note.trim(),
    );
    _heldBills.insert(0, held);
    await _persistHeldBills();
    resetCart(preserveBillDate: false);
    return held;
  }

  /// Resume a held bill into the active POS cart.
  Future<HeldBill?> resumeHeldBill(String id) async {
    final idx = _heldBills.indexWhere((b) => b.id == id);
    if (idx == -1) return null;
    final held = _heldBills.removeAt(idx);
    await _persistHeldBills();
    _cartItems = List<BillItem>.from(held.items);
    _customerName = held.customerName == 'Walk-in Customer' ? '' : held.customerName;
    _customerPhone = held.customerPhone;
    _discount = held.discount;
    _gstPercentage = held.gstPercentage;
    _paymentMode = held.paymentMode;
    _billDate = held.billDate;
    notifyListeners();
    return held;
  }

  Future<void> deleteHeldBill(String id) async {
    _heldBills.removeWhere((b) => b.id == id);
    await _persistHeldBills();
    notifyListeners();
  }

  /// Parse expiry strings like YYYY-MM, YYYY-MM-DD, MM/YY, MM/YYYY, DD-MM-YYYY.
  static DateTime? parseExpiryDate(String expiry) {
    final clean = expiry.trim();
    if (clean.isEmpty || clean.toUpperCase() == 'N/A' || clean.toUpperCase() == 'NA') return null;

    final sep = clean.contains('-') ? '-' : (clean.contains('/') ? '/' : null);
    if (sep == null) return null;
    final parts = clean.split(sep).map((p) => int.tryParse(p.trim())).toList();
    if (parts.any((p) => p == null)) return null;

    if (parts.length == 2) {
      final p0 = parts[0]!;
      final p1 = parts[1]!;
      if (p0 > 1900 && p1 >= 1 && p1 <= 12) {
        return DateTime(p0, p1 + 1, 0, 23, 59, 59); // YYYY-MM -> last day of month
      }
      if (p0 >= 1 && p0 <= 12) {
        final year = p1 < 100 ? 2000 + p1 : p1; // MM/YY or MM/YYYY
        return DateTime(year, p0 + 1, 0, 23, 59, 59);
      }
    } else if (parts.length == 3) {
      final p0 = parts[0]!;
      final p1 = parts[1]!;
      final p2 = parts[2]!;
      if (p0 > 1900 && p1 >= 1 && p1 <= 12 && p2 >= 1 && p2 <= 31) {
        return DateTime(p0, p1, p2, 23, 59, 59);
      }
      if (p2 > 1900 && p1 >= 1 && p1 <= 12 && p0 >= 1 && p0 <= 31) {
        return DateTime(p2, p1, p0, 23, 59, 59);
      }
    }
    return null;
  }

  static bool isExpired(String expiry) {
    final dt = parseExpiryDate(expiry);
    if (dt == null) return false;
    return dt.isBefore(DateTime.now());
  }

  static bool isNearExpiry(String expiry, {int days = 90}) {
    final dt = parseExpiryDate(expiry);
    if (dt == null) return false;
    final now = DateTime.now();
    return !dt.isBefore(now) && dt.isBefore(now.add(Duration(days: days)));
  }

  // Add item to active cart with stock limit validation
  Map<String, dynamic> addItemToCart({
    required String name,
    required String batch,
    required String expiry,
    required int quantity,
    required double mrp,
    required double salePrice,
    double purchasePrice = 0.0,
    int? availableStock,
    String? substitutes,
    String? category,
  }) {
    if (quantity <= 0) {
      return {'success': false, 'message': 'Quantity must be greater than 0.'};
    }

    // Check if item already exists in cart, if so update quantity
    final existingIndex = _cartItems.indexWhere(
        (item) => item.medicineName.toLowerCase() == name.toLowerCase() && item.batchNumber == batch);

    final currentInCart = existingIndex != -1 ? _cartItems[existingIndex].quantity : 0;
    final totalRequestedQty = currentInCart + quantity;

    if (availableStock != null && totalRequestedQty > availableStock) {
      return {
        'success': false,
        'message': 'Cannot add quantity ($totalRequestedQty). Only $availableStock units available in batch "$batch".',
      };
    }

    if (existingIndex != -1) {
      final existingItem = _cartItems[existingIndex];
      _cartItems[existingIndex] = BillItem(
        medicineName: existingItem.medicineName,
        batchNumber: existingItem.batchNumber,
        expiryDate: existingItem.expiryDate,
        quantity: totalRequestedQty,
        mrp: existingItem.mrp,
        salePrice: existingItem.salePrice,
        purchasePrice: existingItem.purchasePrice > 0 ? existingItem.purchasePrice : purchasePrice,
        totalPrice: totalRequestedQty * existingItem.salePrice,
        substitutes: existingItem.substitutes ?? substitutes,
        category: existingItem.category ?? category,
      );
    } else {
      _cartItems.add(BillItem(
        medicineName: name,
        batchNumber: batch,
        expiryDate: expiry,
        quantity: quantity,
        mrp: mrp,
        salePrice: salePrice,
        purchasePrice: purchasePrice,
        totalPrice: quantity * salePrice,
        substitutes: substitutes,
        category: category,
      ));
    }
    notifyListeners();
    return {'success': true};
  }

  void updateItemQuantity(int index, int newQty) {
    if (index >= 0 && index < _cartItems.length && newQty > 0) {
      final item = _cartItems[index];
      _cartItems[index] = BillItem(
        medicineName: item.medicineName,
        batchNumber: item.batchNumber,
        expiryDate: item.expiryDate,
        quantity: newQty,
        mrp: item.mrp,
        salePrice: item.salePrice,
        purchasePrice: item.purchasePrice,
        totalPrice: newQty * item.salePrice,
        substitutes: item.substitutes,
        category: item.category,
      );
      notifyListeners();
    }
  }

  void removeItem(int index) {
    if (index >= 0 && index < _cartItems.length) {
      _cartItems.removeAt(index);
      notifyListeners();
    }
  }

  // Complete billing & push to Firestore
  Future<Map<String, dynamic>> checkout({List<dynamic>? currentInventory}) async {
    if (_cartItems.isEmpty) {
      return {'success': false, 'message': 'Cart is empty'};
    }

    final billNumber = 'TXN-${DateTime.now().millisecondsSinceEpoch.toString().substring(5)}';

    final bill = BillModel(
      billNumber: billNumber,
      customerName: _customerName.isEmpty ? 'Walk-in Customer' : _customerName,
      customerPhone: _customerPhone,
      items: List.from(_cartItems),
      totalAmount: totalAmount,
      discount: _discount,
      gstPercentage: _gstPercentage,
      gstAmount: gstAmount,
      netAmount: netAmount,
      createdAt: _billDate ?? DateTime.now(),
      paymentMode: _paymentMode,
    );

    // 1. FAST CHECK: If device is offline (Wi-Fi disconnected), save locally in SQLite in under 1 second!
    final online = await _isOnline();
    if (!online) {
      debugPrint('Device is offline (no internet). Saving bill #$billNumber to local SQLite instantly.');
      return await _saveBillOfflineLocally(bill, billNumber);
    }

    // 2. If online, attempt Firebase with a strict 3.5-second timeout
    try {
      final res = await FirebaseService.instance.createBill(bill)
          .timeout(const Duration(milliseconds: 3500));
      if (res['success'] == false) {
        return {'success': false, 'message': res['message'] ?? 'Bill could not be saved.'};
      }
      final billId = res['id'] as String;
      final warnings = res['warnings'] as List<String>? ?? [];

      resetCart();
      String msg = 'Bill #$billNumber generated successfully.';
      if (warnings.isNotEmpty) {
        msg += '\nNote: ${warnings.join(" ")}';
      }

      return {
        'success': true,
        'message': msg,
        'billId': billId,
        'bill': bill,
        'warnings': warnings,
        'isOffline': false,
      };
    } catch (e) {
      debugPrint('Firebase checkout error or timeout ($e), saving offline locally in SQLite.');
      return await _saveBillOfflineLocally(bill, billNumber);
    }
  }

  // Internal helper to instantly persist bill in SQLite + SharedPreferences
  Future<Map<String, dynamic>> _saveBillOfflineLocally(BillModel bill, String billNumber) async {
    final offlineBill = bill.copyWith(id: 'local_${DateTime.now().millisecondsSinceEpoch}');
    _localFallbackBills.add(offlineBill);

    // Save to local SQLite database instantly (Desktop)
    await SqliteService.instance.saveOfflineBill(offlineBill);

    // Save to SharedPreferences as cross-platform backup
    await _persistOfflineBills();

    resetCart();
    notifyListeners();

    return {
      'success': true,
      'message': 'Bill #$billNumber generated offline (Saved to local SQLite storage).',
      'billId': offlineBill.id,
      'bill': offlineBill,
      'isOffline': true,
    };
  }

  // Get local fallback bills
  List<BillModel> get localFallbackBills => _localFallbackBills;
}
