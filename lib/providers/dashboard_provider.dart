import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../data/models/bill_model.dart';
import '../data/models/inventory_model.dart';
import '../data/models/customer_model.dart';
import '../data/models/supplier_model.dart';
import '../data/models/voucher_model.dart';
import '../data/models/purchase_bill_model.dart';
import '../data/models/party_transaction.dart';
import '../data/services/firebase_service.dart';

final List<CustomerModel> _initialUserCustomers = [];

class DashboardProvider extends ChangeNotifier {
  // Streams data
  List<BillModel> _bills = [];
  List<InventoryModel> _inventory = [];
  List<CustomerModel> _customers = [];
  List<CustomerPaymentModel> _customerPayments = [];
  List<VoucherModel> _vouchers = [];
  List<SupplierModel> _suppliers = [];
  List<PurchaseBillModel> _purchaseBills = [];

  // Settings State
  String _pharmacyName = 'Rajesh Medicose';
  String _storeAddress = 'VPO Chaharwala (Sirsa) 125110';
  String _gstin = '23AAAAA1111A1Z1';

  // Stream Subscriptions
  StreamSubscription? _billsSubscription;
  StreamSubscription? _inventorySubscription;
  StreamSubscription? _customersSubscription;
  StreamSubscription? _suppliersSubscription;
  StreamSubscription? _paymentsSubscription;
  StreamSubscription? _vouchersSubscription;
  StreamSubscription? _purchaseBillsSubscription;

  bool _isLoading = true;
  bool _firebaseActive = false;
  Timer? _saveOfflineTimer;
  Timer? _syncRetryTimer;

  // Getters
  List<BillModel> get bills => _bills;
  List<InventoryModel> get inventory => _inventory;
  List<CustomerModel> get customers => _customers;
  List<CustomerPaymentModel> get customerPayments => _customerPayments;
  List<VoucherModel> get vouchers => _vouchers;
  List<SupplierModel> get suppliers => _suppliers;
  List<PurchaseBillModel> get purchaseBills => _purchaseBills;
  bool get isLoading => _isLoading;
  bool get firebaseActive => _firebaseActive;

  String get pharmacyName => _pharmacyName;
  String get storeAddress => _storeAddress;
  String get gstin => _gstin;

  DashboardProvider() {
    _init();
  }

  Future<void> _init() async {
    await _loadOfflineCustomers();
    try {
      await FirebaseService.instance.ensureAuthenticated();
      _firebaseActive = true;
      debugPrint('DashboardProvider: Firebase authenticated, _firebaseActive = true');
    } catch (e) {
      debugPrint('Pre-sync auth check error: $e');
      _firebaseActive = false;
    }
    initRealtimeSync();
    _loadSettings();
    // Schedule periodic retry to sync local data to Firebase
    _syncRetryTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      _syncLocalDataToFirebase();
    });
  }

  Future<void> _loadSettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _pharmacyName = prefs.getString('pharmacyName') ?? 'Rajesh Medicose';
      _storeAddress = prefs.getString('storeAddress') ?? 'VPO Chaharwala (Sirsa) 125110';
      _gstin = prefs.getString('gstin') ?? '23AAAAA1111A1Z1';
      notifyListeners();
    } catch (e) {
      debugPrint('Error loading settings: $e');
    }
  }

  Future<void> updateSettings({
    required String name,
    required String address,
    required String gstin,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('pharmacyName', name);
      await prefs.setString('storeAddress', address);
      await prefs.setString('gstin', gstin);
      
      _pharmacyName = name;
      _storeAddress = address;
      _gstin = gstin;
      notifyListeners();
    } catch (e) {
      debugPrint('Error saving settings: $e');
    }
  }

  /// Sync any locally-created customers/suppliers/payments/vouchers to Firebase
  /// when the connection becomes available.
  Future<void> _syncLocalDataToFirebase() async {
    if (!_firebaseActive) return;

    // 1. Sync local customers (mock IDs) to Firebase
    final localCustomers = _customers.where((c) =>
        c.id != null && c.id!.startsWith('cust_')).toList();
    for (final cust in localCustomers) {
      try {
        final docId = await FirebaseService.instance.createCustomer(cust);
        final idx = _customers.indexWhere((c) => c.id == cust.id);
        if (idx != -1) {
          _customers[idx] = _customers[idx].copyWith(id: docId);
        }
        debugPrint('Synced local customer "${cust.name}" to Firebase: $docId');
      } catch (e) {
        debugPrint('Failed to sync local customer "${cust.name}": $e');
      }
    }

    // 2. Sync local suppliers (mock IDs) to Firebase
    final localSuppliers = _suppliers.where((s) =>
        s.id != null && s.id!.startsWith('sup_')).toList();
    for (final sup in localSuppliers) {
      try {
        final docId = await FirebaseService.instance.createSupplier(sup);
        final idx = _suppliers.indexWhere((s) => s.id == sup.id);
        if (idx != -1) {
          _suppliers[idx] = _suppliers[idx].copyWith(id: docId);
        }
        debugPrint('Synced local supplier "${sup.name}" to Firebase: $docId');
      } catch (e) {
        debugPrint('Failed to sync local supplier "${sup.name}": $e');
      }
    }

    // 3. Sync local payments (mock IDs) to Firebase
    final localPayments = _customerPayments.where((p) =>
        p.id != null && (p.id!.startsWith('local_pay_') || p.id!.startsWith('pending_pay_'))).toList();
    for (final pay in localPayments) {
      try {
        await FirebaseService.instance.recordCustomerPayment(pay);
        final idx = _customerPayments.indexWhere((p) => p.id == pay.id);
        if (idx != -1) {
          _customerPayments.removeAt(idx);
        }
        debugPrint('Synced local payment for "${pay.customerName}" to Firebase');
      } catch (e) {
        debugPrint('Failed to sync local payment: $e');
      }
    }

    // 4. Sync local vouchers (mock IDs) to Firebase
    final localVouchers = _vouchers.where((v) =>
        v.id != null && v.id!.startsWith('mock_vouch_')).toList();
    for (final v in localVouchers) {
      try {
        final docId = await FirebaseService.instance.createVoucher(v);
        final idx = _vouchers.indexWhere((v2) => v2.id == v.id);
        if (idx != -1) {
          _vouchers[idx] = _vouchers[idx].copyWith(id: docId);
        }
        debugPrint('Synced local voucher "${v.voucherNumber}" to Firebase: $docId');
      } catch (e) {
        debugPrint('Failed to sync local voucher: $e');
      }
    }

    if (localCustomers.isNotEmpty || localSuppliers.isNotEmpty || localPayments.isNotEmpty || localVouchers.isNotEmpty) {
      _saveOfflineCustomers();
      notifyListeners();
    }
  }

  void initRealtimeSync() {
    _isLoading = true;
    notifyListeners();

    try {
      // 1. Bills Sync
      _billsSubscription = FirebaseService.instance.streamBills().listen(
        (data) {
          _bills = data;
          _firebaseActive = true;
          _isLoading = false;
          notifyListeners();
        },
        onError: (e) {
          debugPrint('Firebase Bills Stream Error: $e');
          _isLoading = false;
          notifyListeners();
        },
      );

      // 2. Inventory Sync
      _inventorySubscription = FirebaseService.instance.streamInventory().listen(
        (data) {
          _inventory = data;
          _firebaseActive = true;
          _isLoading = false;
          notifyListeners();
        },
        onError: (e) {
          debugPrint('Firebase Inventory Stream Error: $e');
          _isLoading = false;
          notifyListeners();
        },
      );

      // 3. Customers Sync
      _customersSubscription = FirebaseService.instance.streamCustomers().listen(
        (data) {
          _firebaseActive = true;
          _customers = data;
          _isLoading = false;
          _saveOfflineCustomers();
          notifyListeners();
        },
        onError: (e) {
          debugPrint('Firebase Customers Stream Error: $e');
          _isLoading = false;
          _loadOfflineCustomers();
        },
      );

      // 4. Payments Sync
      _paymentsSubscription = FirebaseService.instance.streamCustomerPayments().listen(
        (data) {
          _customerPayments = data;
          _isLoading = false;
          notifyListeners();
        },
        onError: (e) {
          debugPrint('Firebase Payments Stream Error: $e');
          _isLoading = false;
        },
      );

      // 5. Vouchers Sync
      _vouchersSubscription = FirebaseService.instance.streamVouchers().listen(
        (data) {
          final seenIds = <String>{};
          final seenVNums = <String>{};
          final uniqueVouchers = <VoucherModel>[];

          for (final v in data) {
            final hasId = v.id != null && v.id!.isNotEmpty;
            final vNum = v.voucherNumber.trim();
            final hasVNum = vNum.isNotEmpty;

            if (hasId && seenIds.contains(v.id)) continue;
            if (hasVNum && seenVNums.contains(vNum)) continue;

            if (hasId) seenIds.add(v.id!);
            if (hasVNum) seenVNums.add(vNum);
            uniqueVouchers.add(v);
          }

          _vouchers = uniqueVouchers;
          _isLoading = false;
          notifyListeners();
        },
        onError: (e) {
          debugPrint('Firebase Vouchers Stream Error: $e');
          _isLoading = false;
        },
      );

      // 6. Suppliers Sync
      _suppliersSubscription = FirebaseService.instance.streamSuppliers().listen(
        (data) {
          _suppliers = data;
          _isLoading = false;
          notifyListeners();
        },
        onError: (e) {
          debugPrint('Firebase Suppliers Stream Error: $e');
          _isLoading = false;
        },
      );

      // 7. Purchase Bills Sync
      _purchaseBillsSubscription = FirebaseService.instance.streamPurchaseBills().listen(
        (data) {
          _purchaseBills = data;
          _isLoading = false;
          notifyListeners();
        },
        onError: (e) {
          debugPrint('Firebase Purchase Bills Stream Error: $e');
          _isLoading = false;
        },
      );
    } catch (e) {
      debugPrint('Firebase setup exception: $e. Using local simulation.');
      _setupMockData();
    }
  }

  // Fallback to high-quality mockup dataset for local testing
  void _setupMockData() {
    _firebaseActive = false;
    _isLoading = false;
    _loadOfflineCustomers();
  }

  Future<void> _loadOfflineCustomers() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final customersJson = prefs.getString('offline_customers_json');
      if (customersJson != null && customersJson.isNotEmpty) {
        final List dynamicList = jsonDecode(customersJson);
        if (dynamicList.isNotEmpty) {
          _customers = dynamicList.map((item) => CustomerModel.fromMap(Map<String, dynamic>.from(item), item['id'] ?? '')).toList();
        } else if (_initialUserCustomers.isNotEmpty) {
          _customers = List.from(_initialUserCustomers);
          _saveOfflineCustomers();
        }
      } else if (_initialUserCustomers.isNotEmpty) {
        _customers = List.from(_initialUserCustomers);
        _saveOfflineCustomers();
      }

      final paymentsJson = prefs.getString('offline_payments_json');
      if (paymentsJson != null && paymentsJson.isNotEmpty) {
        final List dynamicList = jsonDecode(paymentsJson);
        _customerPayments = dynamicList.map((item) => CustomerPaymentModel.fromMap(Map<String, dynamic>.from(item), item['id'] ?? '')).toList();
      } else {
        _customerPayments = [];
      }
      notifyListeners();
    } catch (e) {
      debugPrint('Error loading offline customers: $e');
      notifyListeners();
    }
  }

  Future<void> _saveOfflineCustomers() async {
    _saveOfflineTimer?.cancel();
    _saveOfflineTimer = Timer(const Duration(milliseconds: 500), () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final customersListMap = _customers.map((c) => {...c.toMap(), 'id': c.id}).toList();
        final paymentsListMap = _customerPayments.map((p) => {...p.toMap(), 'id': p.id, 'createdAt': p.createdAt.toIso8601String()}).toList();
        
        await prefs.setString('offline_customers_json', jsonEncode(customersListMap));
        await prefs.setString('offline_payments_json', jsonEncode(paymentsListMap));
      } catch (e) {
        debugPrint('Error saving offline customers: $e');
      }
    });
  }

  // ================= METRICS CALCULATIONS =================
  // (existing metrics code continues...)

  // ================= BILL CANCEL & VOUCHERS API =================

  Future<void> cancelBill(BillModel bill) async {
    if (_firebaseActive) {
      await FirebaseService.instance.cancelBill(bill);
    } else {
      final idx = _bills.indexWhere((b) => b.billNumber == bill.billNumber);
      if (idx != -1) {
        _bills[idx] = _bills[idx].copyWith(status: 'CANCELLED');

        for (var item in bill.items) {
          final invIdx = _inventory.indexWhere((i) => i.medicineName == item.medicineName);
          if (invIdx != -1) {
            _inventory[invIdx] = _inventory[invIdx].copyWith(quantity: _inventory[invIdx].quantity + item.quantity);
          }
        }

        if (bill.paymentMode == 'Credit') {
          final custIdx = _customers.indexWhere((c) => c.name.toLowerCase() == bill.customerName.toLowerCase() || (bill.customerPhone.isNotEmpty && c.phone == bill.customerPhone));
          if (custIdx != -1) {
            final currentBal = _customers[custIdx].pendingBalance;
            _customers[custIdx] = _customers[custIdx].copyWith(pendingBalance: (currentBal - bill.netAmount).clamp(0.0, 999999.0));
          }
        }
        notifyListeners();
      }
    }
  }

  Future<void> addPurchaseBill(PurchaseBillModel bill) async {
    if (_firebaseActive) {
      await FirebaseService.instance.createPurchaseBill(bill);
    } else {
      _purchaseBills.insert(0, bill);
      notifyListeners();
    }
  }

  Future<void> updatePurchaseBill(PurchaseBillModel bill) async {
    final idx = _purchaseBills.indexWhere((b) =>
      (b.id != null && bill.id != null && b.id == bill.id) ||
      b.billNumber.trim().toLowerCase() == bill.billNumber.trim().toLowerCase()
    );
    if (idx != -1) {
      _purchaseBills[idx] = bill;
      notifyListeners();
    }
    if (_firebaseActive) {
      await FirebaseService.instance.updatePurchaseBill(bill);
    }
  }

  Future<void> addVoucher(VoucherModel voucher) async {
    // Always try Firebase sync first
    if (_firebaseActive) {
      try {
        await FirebaseService.instance.createVoucher(voucher);
        return;
      } catch (e) {
        debugPrint('Error syncing voucher to Firebase: $e');
      }
    }
    // Local fallback
    final newV = voucher.copyWith(id: 'mock_vouch_${DateTime.now().millisecondsSinceEpoch}');
    _vouchers.insert(0, newV);

    if (voucher.type == 'RECEIPT' && voucher.partyName.isNotEmpty) {
      final custIdx = _customers.indexWhere((c) => c.name.toLowerCase() == voucher.partyName.toLowerCase());
      if (custIdx != -1) {
        final currentBal = _customers[custIdx].pendingBalance;
        _customers[custIdx] = _customers[custIdx].copyWith(pendingBalance: (currentBal - voucher.amount).clamp(0.0, 999999.0));

        _customerPayments.insert(0, CustomerPaymentModel(
          id: 'mock_pay_${DateTime.now().millisecondsSinceEpoch}',
          customerId: _customers[custIdx].id ?? '',
          customerName: voucher.partyName,
          customerPhone: voucher.partyPhone,
          amountPaid: voucher.amount,
          createdAt: voucher.createdAt,
        ));
      }
    }
    notifyListeners();
  }

  Future<void> deleteVoucher(dynamic voucherOrId) async {
    VoucherModel? voucher;
    String id = '';

    if (voucherOrId is VoucherModel) {
      voucher = voucherOrId;
      id = voucher.id ?? voucher.voucherNumber;
    } else if (voucherOrId is String) {
      id = voucherOrId;
      final idx = _vouchers.indexWhere((v) => v.id == id || v.voucherNumber == id);
      if (idx != -1) {
        voucher = _vouchers[idx];
      }
    }

    if (voucher != null) {
      final cleanPartyName = voucher.partyName.trim().toLowerCase();
      final targetId = voucher.id;
      final targetVNum = voucher.voucherNumber.trim();
      final targetDate = voucher.createdAt;

      // 1. If it's a purchase voucher, also clean up any twin PurchaseBillModel from _purchaseBills and Firestore
      if (voucher.type == 'PURCHASE') {
        final ref = voucher.referenceNumber.trim().isNotEmpty
            ? voucher.referenceNumber.trim().toLowerCase()
            : targetVNum.toLowerCase();
        final matchedBills = _purchaseBills.where((pb) {
          final bNum = pb.billNumber.trim().toLowerCase();
          final mName = pb.supplierName.trim().toLowerCase() == cleanPartyName;
          return (ref.isNotEmpty && bNum == ref) ||
                 (mName && (pb.totalAmount == voucher!.amount));
        }).toList();

        for (var pb in matchedBills) {
          _purchaseBills.removeWhere((b) => b.id == pb.id || b.billNumber.trim().toLowerCase() == pb.billNumber.trim().toLowerCase());
          if (_firebaseActive && pb.id != null && pb.id!.isNotEmpty) {
            FirebaseService.instance.deletePurchaseBill(pb.id!, billNumber: pb.billNumber);
          }
        }
      }

      // If it's a receipt voucher, also clean up any twin CustomerPaymentModel from _customerPayments and Firestore
      if (voucher.type == 'RECEIPT') {
        final cleanPhone = voucher.partyPhone.trim();
        final matchedPayments = _customerPayments.where((p) {
          final pName = p.customerName.trim().toLowerCase();
          final nameMatches = pName == cleanPartyName || pName == 'cust_$cleanPartyName' || (cleanPartyName.startsWith('cust_') && pName == cleanPartyName.substring(5));
          final phoneMatches = cleanPhone.isNotEmpty && p.customerPhone.trim() == cleanPhone;
          final amtMatches = (p.amountPaid - voucher!.amount).abs() < 0.01;
          final timeMatches = p.createdAt.difference(targetDate).inMinutes.abs() < 180;
          return (nameMatches || phoneMatches) && amtMatches && timeMatches;
        }).toList();

        for (var p in matchedPayments) {
          _customerPayments.removeWhere((x) => x.id == p.id || (x.customerId == p.customerId && x.createdAt == p.createdAt));
          if (_firebaseActive && p.id != null && p.id!.isNotEmpty) {
            FirebaseService.instance.deleteCustomerPayment(p.id!);
          }
        }
      }

      // If it's a sale voucher, clean up any twin BillModel from _bills and Firestore
      if (voucher.type == 'SALE') {
        final ref = voucher.referenceNumber.trim().isNotEmpty
            ? voucher.referenceNumber.trim().toLowerCase()
            : targetVNum.toLowerCase();
        final matchedBills = _bills.where((b) {
          final bNum = b.billNumber.trim().toLowerCase();
          final mName = b.customerName.trim().toLowerCase() == cleanPartyName;
          return (ref.isNotEmpty && bNum == ref) ||
                 (mName && (b.netAmount == voucher!.amount));
        }).toList();

        for (var b in matchedBills) {
          _bills.removeWhere((x) => x.id == b.id || x.billNumber.trim().toLowerCase() == b.billNumber.trim().toLowerCase());
          if (_firebaseActive && b.id != null && b.id!.isNotEmpty) {
            FirebaseService.instance.deleteBill(b.id!);
          }
        }
      }

      // 2. Remove voucher from memory
      _vouchers.removeWhere((v) =>
        (targetId != null && v.id == targetId) ||
        (targetVNum.isNotEmpty && v.voucherNumber.trim() == targetVNum) ||
        (v.voucherNumber.trim() == targetVNum && v.createdAt == targetDate)
      );

      // 3. Remove voucher from Firebase
      if (_firebaseActive) {
        await FirebaseService.instance.deleteVoucher(
          targetId ?? id,
          voucherNumber: targetVNum,
        );
      }

      // 4. Auto-recalculate party balance accurately from remaining transactions
      if (voucher.type == 'PURCHASE' || voucher.type == 'PAYMENT') {
        await recalculateSupplierBalance(voucher.partyName);
      } else if (voucher.type == 'SALE' || voucher.type == 'RECEIPT') {
        await recalculateCustomerBalance(voucher.partyName);
      }
    } else if (id.isNotEmpty) {
      _vouchers.removeWhere((v) => v.id == id || v.voucherNumber == id);
      if (_firebaseActive) {
        await FirebaseService.instance.deleteVoucher(id);
      }
    }

    notifyListeners();
  }

  @override
  void dispose() {
    _billsSubscription?.cancel();
    _inventorySubscription?.cancel();
    _customersSubscription?.cancel();
    _suppliersSubscription?.cancel();
    _paymentsSubscription?.cancel();
    _vouchersSubscription?.cancel();
    _purchaseBillsSubscription?.cancel();
    _syncRetryTimer?.cancel();
    super.dispose();
  }

  // ================= METRICS CALCULATIONS =================

  double get todaySales {
    final now = DateTime.now();
    return _bills
        .where((bill) => bill.createdAt.year == now.year && bill.createdAt.month == now.month && bill.createdAt.day == now.day)
        .fold(0.0, (sum, bill) => sum + bill.netAmount);
  }

  double get weeklySales {
    final now = DateTime.now();
    final sevenDaysAgo = now.subtract(const Duration(days: 7));
    return _bills
        .where((bill) => bill.createdAt.isAfter(sevenDaysAgo))
        .fold(0.0, (sum, bill) => sum + bill.netAmount);
  }

  double get monthlySales {
    final now = DateTime.now();
    return _bills
        .where((bill) => bill.createdAt.year == now.year && bill.createdAt.month == now.month)
        .fold(0.0, (sum, bill) => sum + bill.netAmount);
  }

  List<InventoryModel> get lowStockMedicines {
    // Alert if quantity < 15
    return _inventory.where((item) => item.quantity < 15).toList();
  }

  List<InventoryModel> get nearExpiryMedicines {
    final now = DateTime.now();
    final threeMonthsFromNow = DateTime(now.year, now.month + 3, now.day);
    return _inventory.where((item) {
      try {
        final expParts = item.expiryDate.split('-');
        if (expParts.isEmpty) return false;
        final year = int.parse(expParts[0]);
        final month = expParts.length > 1 ? int.parse(expParts[1]) : 1;
        final expiry = DateTime(year, month);
        return expiry.isBefore(threeMonthsFromNow);
      } catch (_) {
        return false;
      }
    }).toList();
  }

  double getCustomerPendingBalance(CustomerModel cust) {
    return cust.pendingBalance.clamp(0.0, 9999999.0);
  }

  double getSupplierPendingDue(SupplierModel sup) {
    final sName = sup.name.trim().toLowerCase();
    final sContact = sup.contact.trim();

    final hasVouchers = _vouchers.any((v) =>
      v.category != 'Customer Khata' && v.type != 'SALE' &&
      (v.type == 'PURCHASE' || v.type == 'PAYMENT') &&
      (v.partyName.trim().toLowerCase() == sName || (sContact.isNotEmpty && v.partyPhone.trim() == sContact))
    );
    final hasBills = _purchaseBills.any((b) =>
      b.supplierName.trim().toLowerCase() == sName || (sContact.isNotEmpty && b.supplierPhone.trim() == sContact)
    );

    if (hasVouchers || hasBills) {
      double totalPurchases = 0.0;
      double totalPayments = 0.0;
      final seenPurchases = <String>{};

      for (var v in _vouchers) {
        if (v.category == 'Customer Khata' || v.type == 'SALE') continue;
        final matchesName = v.partyName.trim().toLowerCase() == sName;
        final matchesPhone = sContact.isNotEmpty && v.partyPhone.trim() == sContact;
        if (matchesName || matchesPhone) {
          if (v.type == 'PAYMENT') {
            totalPayments += v.amount;
          } else if (v.type == 'PURCHASE') {
            final ref = v.referenceNumber.trim().isNotEmpty
                ? v.referenceNumber.trim().toLowerCase()
                : (v.voucherNumber.trim().isNotEmpty ? v.voucherNumber.trim().toLowerCase() : '${v.createdAt.millisecondsSinceEpoch}_${v.amount}');
            if (seenPurchases.add('pur_$ref')) {
              totalPurchases += v.amount;
            }
          }
        }
      }

      for (var b in _purchaseBills) {
        final matchesName = b.supplierName.trim().toLowerCase() == sName;
        final matchesPhone = sContact.isNotEmpty && b.supplierPhone.trim() == sContact;
        if (matchesName || matchesPhone) {
          final ref = b.billNumber.trim().toLowerCase();
          final key = ref.isNotEmpty ? 'pur_$ref' : 'pur_${b.createdAt.millisecondsSinceEpoch}_${b.totalAmount}';
          if (seenPurchases.add(key)) {
            totalPurchases += b.totalAmount;
          }
        }
      }

      return (totalPurchases - totalPayments).clamp(0.0, 9999999.0);
    }

    return sup.due.clamp(0.0, 9999999.0);
  }

  List<PartyTransaction> getSupplierTransactions(SupplierModel supplier) {
    final List<PartyTransaction> list = [];
    final sName = supplier.name.trim().toLowerCase();
    final sContact = supplier.contact.trim();
    final sId = supplier.id?.trim().toLowerCase() ?? '';
    final sIdClean = sId.startsWith('sup_') ? sId.substring(4).trim() : sId;
    final sNameClean = sName.startsWith('sup_') ? sName.substring(4).trim() : sName;
    final seenTxKeys = <String>{};

    bool matchesSupplier(String name, String phone, [String? id]) {
      final cName = name.trim().toLowerCase();
      final cPhone = phone.trim();
      final cId = id?.trim().toLowerCase() ?? '';
      final nameMatches = cName.isNotEmpty && (
        cName == sName ||
        cName == sNameClean ||
        cName == 'sup_$sName' ||
        (sId.isNotEmpty && (cName == sId || cName == sIdClean || cName == 'sup_$sId'))
      );
      final idMatches = (sId.isNotEmpty && cId.isNotEmpty && (cId == sId || cId == sIdClean || cId == 'sup_$sId'));
      final phoneMatches = sContact.isNotEmpty && cPhone.isNotEmpty && cPhone == sContact;
      return nameMatches || idMatches || phoneMatches;
    }

    // 1. Purchase Bills from purchase_bills collection FIRST (contains full medicine items and accurate billDate)
    for (var pb in _purchaseBills) {
      if (matchesSupplier(pb.supplierName, pb.supplierPhone)) {
        final ref = pb.billNumber.trim();
        final dedupKey = ref.isNotEmpty
            ? 'pur_$ref'
            : (pb.id?.isNotEmpty == true ? 'pur_${pb.id}' : 'pur_${pb.createdAt.millisecondsSinceEpoch}_${pb.totalAmount}');
        if (seenTxKeys.add(dedupKey)) {
          list.add(PartyTransaction(
            id: pb.id ?? 'pb_${pb.billNumber}',
            type: 'Purchase',
            refNumber: ref.isNotEmpty ? ref : 'PB-${pb.createdAt.millisecondsSinceEpoch}',
            date: pb.billDate,
            totalAmount: pb.totalAmount,
            balance: pb.dueAmount,
            status: pb.dueAmount <= 0 ? 'Paid' : (pb.paidAmount > 0 ? 'Partially Paid' : 'Unpaid'),
            remarks: 'Purchase Bill #${pb.billNumber} (${pb.itemsCount} items)',
            rawObject: pb,
          ));
        }
      }
    }

    // 2. Vouchers: Payment-Out, Purchases (fallback if no PurchaseBill exists), Refunds
    for (var v in _vouchers) {
      if (v.category == 'Customer Khata' || v.type == 'SALE') continue;
      if (v.type == 'RECEIPT' && v.category != 'Supplier Payment' && v.category != 'Supplier Refund' && v.category != 'Stock Return') {
        continue;
      }
      if (matchesSupplier(v.partyName, v.partyPhone)) {
        if (v.type == 'PAYMENT') {
          final ref = v.referenceNumber.isNotEmpty ? v.referenceNumber.trim() : v.voucherNumber.trim();
          final dedupKey = ref.isNotEmpty
              ? 'pay_$ref'
              : (v.id?.isNotEmpty == true ? 'pay_${v.id}' : 'pay_${v.createdAt.millisecondsSinceEpoch}_${v.amount}');

          DateTime effectiveDate = v.createdAt;
          if (ref.isNotEmpty) {
            try {
              final matchedPb = _purchaseBills.firstWhere(
                (p) => (p.billNumber.trim().toLowerCase() == ref.toLowerCase() ||
                        (p.receiptNo.isNotEmpty && p.receiptNo.trim().toLowerCase() == ref.toLowerCase())) &&
                       matchesSupplier(p.supplierName, p.supplierPhone),
              );
              if (v.remarks.contains('Paid against Bill') || v.remarks.contains('Payment against Purchase Bill')) {
                effectiveDate = matchedPb.billDate;
              }
            } catch (_) {}
          }

          if (seenTxKeys.add(dedupKey)) {
            list.add(PartyTransaction(
              id: v.id ?? 'vouch_${v.voucherNumber}',
              type: 'Payment-Out',
              refNumber: ref.isNotEmpty ? ref : v.voucherNumber,
              date: effectiveDate,
              totalAmount: v.amount,
              balance: v.amount,
              status: 'Cleared',
              remarks: v.remarks.isNotEmpty ? v.remarks : 'Paid to ${supplier.name}',
              rawObject: v,
            ));
          }
        } else if (v.type == 'PURCHASE') {
          final ref = v.referenceNumber.isNotEmpty ? v.referenceNumber.trim() : v.voucherNumber.trim();
          final dedupKey = ref.isNotEmpty
              ? 'pur_$ref'
              : (v.id?.isNotEmpty == true ? 'pur_${v.id}' : 'pur_${v.createdAt.millisecondsSinceEpoch}_${v.amount}');
          if (seenTxKeys.add(dedupKey)) {
            list.add(PartyTransaction(
              id: v.id ?? 'vouch_p_${v.voucherNumber}',
              type: 'Purchase',
              refNumber: ref.isNotEmpty ? ref : v.voucherNumber,
              date: v.createdAt,
              totalAmount: v.amount,
              balance: v.amount,
              status: 'Unpaid',
              remarks: v.remarks.isNotEmpty ? v.remarks : 'Stock Bill Added',
              rawObject: v,
            ));
          }
        } else if (v.type == 'RECEIPT') {
          final ref = v.referenceNumber.isNotEmpty ? v.referenceNumber.trim() : v.voucherNumber.trim();
          final dedupKey = 'rec_${v.voucherNumber.trim()}';
          if (seenTxKeys.add(dedupKey)) {
            list.add(PartyTransaction(
              id: v.id ?? 'vouch_r_${v.voucherNumber}',
              type: 'Payment-In',
              refNumber: ref.isNotEmpty ? ref : v.voucherNumber,
              date: v.createdAt,
              totalAmount: v.amount,
              balance: 0.0,
              status: 'Received',
              remarks: v.remarks.isNotEmpty ? v.remarks : 'Refund received from ${supplier.name}',
              rawObject: v,
            ));
          }
        }
      }
    }

    list.sort((a, b) => b.date.compareTo(a.date));
    return list;
  }

  List<PartyTransaction> getCustomerTransactions(CustomerModel customer) {
    final List<PartyTransaction> list = [];
    final cName = customer.name.trim().toLowerCase();
    final cPhone = customer.phone.trim();
    final cId = customer.id?.trim().toLowerCase() ?? '';
    final cIdClean = cId.startsWith('cust_') ? cId.substring(5).trim() : cId;
    final cNameClean = cName.startsWith('cust_') ? cName.substring(5).trim() : cName;
    final seenTxKeys = <String>{};

    bool matchesCustomer(String name, String phone, [String? id]) {
      final n = name.trim().toLowerCase();
      final p = phone.trim();
      final i = id?.trim().toLowerCase() ?? '';
      final idMatches = cId.isNotEmpty && i.isNotEmpty && (i == cId || i == cIdClean || i == 'cust_$cId');
      final nameMatches = n.isNotEmpty && (
        n == cName ||
        n == cNameClean ||
        n == 'cust_$cName' ||
        (cNameClean.isNotEmpty && n == cNameClean)
      );
      final phoneMatches = cPhone.isNotEmpty && p.isNotEmpty && p == cPhone;
      return idMatches || nameMatches || phoneMatches;
    }

    // 1. Retail Sales Bills from _bills
    for (var b in _bills) {
      if (matchesCustomer(b.customerName, b.customerPhone)) {
        final dedupKey = 'bill_${b.billNumber.trim()}';
        if (seenTxKeys.add(dedupKey)) {
          list.add(PartyTransaction(
            id: b.id ?? 'bill_${b.billNumber}',
            type: 'Sale',
            refNumber: b.billNumber,
            date: b.createdAt,
            totalAmount: b.netAmount,
            balance: b.paymentMode == 'Credit' ? b.netAmount : 0.0,
            status: b.paymentMode == 'Credit' ? 'Unpaid' : 'Paid',
            remarks: b.items.map((i) => i.medicineName).join(', '),
            rawObject: b,
          ));
        }
      }
    }

    // 2. Payments In from _customerPayments
    for (var p in _customerPayments) {
      if (matchesCustomer(p.customerName, p.customerPhone, p.customerId)) {
        final dedupKey = p.id?.isNotEmpty == true
            ? 'pay_${p.id}'
            : 'pay_${p.createdAt.millisecondsSinceEpoch}_${p.amountPaid}';
        if (seenTxKeys.add(dedupKey)) {
          list.add(PartyTransaction(
            id: p.id ?? 'pay_${p.createdAt.millisecondsSinceEpoch}',
            type: 'Payment-In',
            refNumber: 'REC-${p.createdAt.millisecondsSinceEpoch.toString().substring(7)}',
            date: p.createdAt,
            totalAmount: p.amountPaid,
            balance: 0.0,
            status: 'Received',
            remarks: 'Received against outstanding balance',
            rawObject: p,
          ));
        }
      }
    }

    // 3. Vouchers: Customer Sales or Receipts
    for (var v in _vouchers) {
      if (v.category == 'Stock Purchase' || v.category == 'Supplier Payment') continue;
      if (matchesCustomer(v.partyName, v.partyPhone)) {
        if (v.type == 'SALE') {
          final dedupKey = 'vouch_s_${v.voucherNumber.trim()}';
          if (seenTxKeys.add(dedupKey)) {
            list.add(PartyTransaction(
              id: v.id ?? 'vouch_s_${v.voucherNumber}',
              type: 'Sale',
              refNumber: v.voucherNumber,
              date: v.createdAt,
              totalAmount: v.amount,
              balance: v.amount,
              status: v.paymentMode == 'Credit' ? 'Unpaid' : 'Paid',
              remarks: v.remarks,
              rawObject: v,
            ));
          }
        } else if (v.type == 'RECEIPT') {
          final vNum = v.voucherNumber.trim();
          final vRef = v.referenceNumber.trim();
          final dedupKey = 'pay_${vNum.isNotEmpty ? vNum : (v.id ?? v.createdAt.millisecondsSinceEpoch.toString())}';
          final isDuplicate = list.any((tx) =>
            tx.type == 'Payment-In' &&
            (tx.totalAmount - v.amount).abs() < 0.01 &&
            tx.date.difference(v.createdAt).inMinutes.abs() <= 5
          );
          if (!isDuplicate && seenTxKeys.add(dedupKey)) {
            list.add(PartyTransaction(
              id: v.id ?? 'vouch_r_${v.voucherNumber}',
              type: 'Payment-In',
              refNumber: vNum.isNotEmpty ? vNum : (vRef.isNotEmpty ? vRef : 'REC-${v.createdAt.millisecondsSinceEpoch.toString().substring(7)}'),
              date: v.createdAt,
              totalAmount: v.amount,
              balance: 0.0,
              status: 'Received',
              remarks: v.remarks.isNotEmpty ? v.remarks : 'Payment received',
              rawObject: v,
            ));
          }
        }
      }
    }

    list.sort((a, b) => b.date.compareTo(a.date));
    return list;
  }

  double get totalOutstandingBalance {
    return _customers.fold(0.0, (sum, cust) => sum + getCustomerPendingBalance(cust));
  }

  // Top selling products summary
  Map<String, int> get topSellingMedicines {
    Map<String, int> salesCount = {};
    for (var bill in _bills) {
      for (var item in bill.items) {
        salesCount[item.medicineName] = (salesCount[item.medicineName] ?? 0) + item.quantity;
      }
    }
    return salesCount;
  }

  // Add bill locally if Firebase is offline
  void addLocalBill(BillModel bill) {
    _bills.insert(0, bill);
    // Deduct stock locally
    for (var item in bill.items) {
      final index = _inventory.indexWhere((inv) => inv.medicineName == item.medicineName);
      if (index != -1) {
        final currentInv = _inventory[index];
        _inventory[index] = currentInv.copyWith(
          quantity: (currentInv.quantity - item.quantity).clamp(0, 999999),
        );
      }
    }
    // Update Customer Balance
    if (bill.customerName.isNotEmpty && bill.customerName.trim().toLowerCase() != 'walk-in customer') {
      final name = bill.customerName.trim();
      final phone = bill.customerPhone.trim();
      final index = _customers.indexWhere((cust) => 
        (phone.isNotEmpty && cust.phone == phone) ||
        (cust.name.toLowerCase() == name.toLowerCase())
      );

      if (bill.paymentMode == 'Credit') {
        if (index != -1) {
          _customers[index] = _customers[index].copyWith(
            pendingBalance: _customers[index].pendingBalance + bill.netAmount,
            phone: phone.isNotEmpty ? phone : _customers[index].phone,
          );
        } else {
          _customers.add(CustomerModel(
            id: 'mock_cust_${DateTime.now().millisecondsSinceEpoch}',
            name: name,
            phone: phone,
            pendingBalance: bill.netAmount,
          ));
        }
      } else {
        if (index == -1) {
          _customers.add(CustomerModel(
            id: 'mock_cust_${DateTime.now().millisecondsSinceEpoch}',
            name: name,
            phone: phone,
            pendingBalance: 0.0,
          ));
        } else if (phone.isNotEmpty && _customers[index].phone.isEmpty) {
          _customers[index] = _customers[index].copyWith(phone: phone);
        }
      }
    }
    notifyListeners();
  }

  Future<void> importCustomerList(List<CustomerModel> newCustomers) async {
    _customers.addAll(newCustomers);
    _saveOfflineCustomers();
    if (_firebaseActive) {
      await FirebaseService.instance.batchCreateCustomers(newCustomers);
    }
    notifyListeners();
  }

  // ================= CRUD API =================

  Future<void> addInventory(InventoryModel item) async {
    if (_firebaseActive) {
      await FirebaseService.instance.addInventoryItem(item);
    } else {
      // Mock update
        final idx = _inventory.indexWhere((inv) =>
          inv.medicineName == item.medicineName &&
          inv.batchNumber == item.batchNumber &&
          inv.supplierName.trim().toLowerCase() == item.supplierName.trim().toLowerCase());
      if (idx != -1) {
        _inventory[idx] = _inventory[idx].copyWith(quantity: _inventory[idx].quantity + item.quantity);
      } else {
        _inventory.add(item.copyWith(id: 'mock_inv_${DateTime.now().millisecondsSinceEpoch}'));
      }
      notifyListeners();
    }
  }

  Future<void> updateStock(String id, int qty) async {
    if (_firebaseActive) {
      await FirebaseService.instance.updateInventoryQuantity(id, qty);
    } else {
      final idx = _inventory.indexWhere((inv) => inv.id == id);
      if (idx != -1) {
        _inventory[idx] = _inventory[idx].copyWith(quantity: qty);
        notifyListeners();
      }
    }
  }

  Future<void> deleteStock(String id) async {
    if (_firebaseActive) {
      await FirebaseService.instance.deleteInventoryItem(id);
    } else {
      _inventory.removeWhere((inv) => inv.id == id);
      notifyListeners();
    }
  }

  Future<bool> addCustomer(CustomerModel customer) async {
    final cleanName = customer.name.trim().toLowerCase();
    final cleanPhone = customer.phone.trim();

    // Check if customer with BOTH same name AND same phone number already exists
    final exists = _customers.any((c) {
      final sameName = cleanName.isNotEmpty && c.name.trim().toLowerCase() == cleanName;
      final samePhone = cleanPhone.isNotEmpty && c.phone.trim() == cleanPhone;
      return sameName && samePhone;
    });

    if (exists) {
      return false; // Customer already registered
    }

    final localId = customer.id ?? 'cust_${DateTime.now().millisecondsSinceEpoch}';
    final newCust = customer.copyWith(id: localId);
    _customers.add(newCust);
    _saveOfflineCustomers();
    notifyListeners();

    if (_firebaseActive) {
      FirebaseService.instance.createCustomer(customer).then((docId) {
        final idx = _customers.indexWhere((c) => c.id == localId);
        if (idx != -1) {
          _customers[idx] = _customers[idx].copyWith(id: docId);
          _saveOfflineCustomers();
          notifyListeners();
        }
      }).catchError((e) {
        debugPrint('Firebase createCustomer error: $e');
      });
    }

    return true; // Added successfully
  }

  Future<void> batchAddCustomers(List<CustomerModel> customerList) async {
    _customers.addAll(customerList);
    await _saveOfflineCustomers();
    notifyListeners();

    if (_firebaseActive) {
      FirebaseService.instance.batchCreateCustomers(customerList).catchError((e) {
        debugPrint('Error batch creating customers in Firebase: $e');
      });
    }
  }

  Future<void> deleteCustomer(String customerId) async {
    final custIdx = _customers.indexWhere((c) => c.id == customerId);
    if (custIdx != -1) {
      final custName = _customers[custIdx].name.trim().toLowerCase();
      final custPhone = _customers[custIdx].phone.trim();

      _customers.removeAt(custIdx);

      // Clean up linked payments, vouchers & bills for this customer
      _customerPayments.removeWhere((p) =>
        p.customerId == customerId ||
        (custName.isNotEmpty && p.customerName.trim().toLowerCase() == custName) ||
        (custPhone.isNotEmpty && p.customerPhone.trim() == custPhone)
      );
      _vouchers.removeWhere((v) =>
        (custName.isNotEmpty && v.partyName.trim().toLowerCase() == custName) ||
        (custPhone.isNotEmpty && v.partyPhone.trim() == custPhone)
      );
      _bills.removeWhere((b) =>
        (custName.isNotEmpty && b.customerName.trim().toLowerCase() == custName) ||
        (custPhone.isNotEmpty && b.customerPhone.trim() == custPhone)
      );
    } else {
      _customers.removeWhere((c) => c.id == customerId);
    }

    await _saveOfflineCustomers();
    notifyListeners();

    if (_firebaseActive) {
      FirebaseService.instance.deleteCustomer(customerId).catchError((e) {
        debugPrint('Error deleting customer from Firebase: $e');
      });
    }
  }

  Future<bool> collectCustomerPayment(
    String customerId,
    double amount, {
    String paymentMode = 'Cash',
    String referenceNumber = '',
    String remarks = '',
    DateTime? paymentDate,
  }) async {
    final cleanId = customerId.trim().toLowerCase();
    final cleanWithoutPrefix = cleanId.startsWith('cust_') ? cleanId.substring(5).trim() : cleanId;
    final idx = _customers.indexWhere((cust) {
      final cName = cust.name.trim().toLowerCase();
      final cId = cust.id?.trim().toLowerCase() ?? '';
      final cPhone = cust.phone.trim();
      return cName == cleanId ||
             cName == cleanWithoutPrefix ||
             cleanId == 'cust_$cName' ||
             (cId.isNotEmpty && (cId == cleanId || cId == cleanWithoutPrefix || cleanId == 'cust_$cId')) ||
             (cPhone.isNotEmpty && (cPhone == cleanId || cPhone == cleanWithoutPrefix));
    });

    final cust = idx != -1 ? _customers[idx] : null;
    final targetId = cust?.id ?? (cleanWithoutPrefix.isNotEmpty ? cleanWithoutPrefix : customerId);
    final targetName = cust?.name ?? (cleanWithoutPrefix.isNotEmpty ? cleanWithoutPrefix : customerId);
    final targetPhone = cust?.phone ?? '';

    // Immediately update local balance state so UI re-renders instantly
    if (idx != -1) {
      final currentBal = _customers[idx].pendingBalance;
      final updatedBal = (currentBal - amount).clamp(0.0, 9999999.0);
      _customers[idx] = _customers[idx].copyWith(pendingBalance: updatedBal);
      _saveOfflineCustomers();
    }

    final now = paymentDate ?? DateTime.now();

    // Always try Firebase sync first
    if (_firebaseActive) {
      try {
        final success = await FirebaseService.instance.clearCustomerBalance(
          targetId,
          amount,
          paymentMode: paymentMode,
          referenceNumber: referenceNumber,
          remarks: remarks,
          customerName: targetName,
          customerPhone: targetPhone,
          paymentDate: paymentDate,
        );
        if (success) {
          final existsInPayments = _customerPayments.any((p) =>
            p.amountPaid == amount &&
            (p.customerName.toLowerCase() == targetName.toLowerCase() || p.customerId == targetId) &&
            DateTime.now().difference(p.createdAt).inSeconds < 10
          );
          if (!existsInPayments) {
            _customerPayments.insert(0, CustomerPaymentModel(
              id: 'pending_pay_${DateTime.now().microsecondsSinceEpoch}',
              customerId: targetId,
              customerName: targetName,
              customerPhone: targetPhone,
              amountPaid: amount,
              createdAt: now,
            ));
          }
          notifyListeners();
          return true;
        }
        debugPrint('Firebase clearCustomerBalance returned false, using local payment fallback');
      } catch (e) {
        debugPrint('Error in collectCustomerPayment Firebase sync: $e');
      }
    }

    // Local-only fallback (when offline or firebase failed)
    _customerPayments.insert(
      0,
      CustomerPaymentModel(
        id: 'local_pay_${DateTime.now().millisecondsSinceEpoch}',
        customerId: targetId,
        customerName: targetName,
        customerPhone: targetPhone,
        amountPaid: amount,
        createdAt: now,
      ),
    );
    final vNum = 'RCP-${now.millisecondsSinceEpoch.toString().substring(7)}';
    _vouchers.insert(
      0,
      VoucherModel(
        id: 'local_vch_${now.millisecondsSinceEpoch}',
        voucherNumber: vNum,
        type: 'RECEIPT',
        partyName: targetName,
        partyPhone: targetPhone,
        amount: amount,
        paymentMode: paymentMode,
        category: 'Customer Khata',
        referenceNumber: referenceNumber,
        remarks: remarks.isNotEmpty ? remarks : 'Received from $targetName',
        createdAt: now,
      ),
    );
    notifyListeners();
    return true;
  }

  Future<void> addCustomerSale(
    String customerId,
    double totalAmount, {
    double amountPaidNow = 0.0,
    String referenceNumber = '',
    String remarks = '',
  }) async {
    final cleanId = customerId.trim().toLowerCase();
    final cleanWithoutPrefix = cleanId.startsWith('cust_') ? cleanId.substring(5).trim() : cleanId;
    final idx = _customers.indexWhere((cust) {
      final cName = cust.name.trim().toLowerCase();
      final cId = cust.id?.trim().toLowerCase() ?? '';
      final cPhone = cust.phone.trim();
      return cName == cleanId ||
             cName == cleanWithoutPrefix ||
             cleanId == 'cust_$cName' ||
             (cId.isNotEmpty && (cId == cleanId || cId == cleanWithoutPrefix || cleanId == 'cust_$cId')) ||
             (cPhone.isNotEmpty && (cPhone == cleanId || cPhone == cleanWithoutPrefix));
    });

    if (idx != -1) {
      final cust = _customers[idx];
      final currentBal = cust.pendingBalance;
      final netDue = (totalAmount - amountPaidNow).clamp(0.0, 9999999.0);
      final newBal = currentBal + netDue;
      _customers[idx] = cust.copyWith(pendingBalance: newBal);

      final now = DateTime.now();
      final refNo = referenceNumber.trim().isNotEmpty
          ? referenceNumber.trim()
          : 'SAL-${now.millisecondsSinceEpoch.toString().substring(7)}';

      final bill = BillModel(
        billNumber: refNo,
        customerName: cust.name,
        customerPhone: cust.phone,
        items: [
          BillItem(
            medicineName: remarks.isNotEmpty ? remarks : 'Manual Sale / Udhar Entry',
            batchNumber: 'MANUAL',
            expiryDate: 'N/A',
            quantity: 1,
            mrp: totalAmount,
            salePrice: totalAmount,
            totalPrice: totalAmount,
          ),
        ],
        totalAmount: totalAmount,
        discount: 0.0,
        gstAmount: 0.0,
        netAmount: totalAmount,
        paymentMode: 'Credit',
        createdAt: now,
      );

      _customers[idx] = cust.copyWith(pendingBalance: newBal);
      _bills.insert(0, bill);
      _saveOfflineCustomers();
      notifyListeners();

      if (_firebaseActive) {
        FirebaseService.instance.createBill(bill).catchError((e) {
          debugPrint('Error syncing customer sale to Firebase: $e');
          return <String, dynamic>{};
        });
      }

      if (amountPaidNow > 0) {
        await collectCustomerPayment(
          cust.id ?? customerId,
          amountPaidNow,
          paymentMode: 'Cash',
          referenceNumber: refNo,
          remarks: 'Paid against Sale #$refNo',
        );
      }
    }
  }

  Future<void> addCustomerCredit(CustomerModel customer, double amount, {String? note}) async {
    final billNumber = 'UDHAR-${DateTime.now().millisecondsSinceEpoch.toString().substring(7)}';
    final bill = BillModel(
      billNumber: billNumber,
      customerName: customer.name,
      customerPhone: customer.phone,
      items: [
        BillItem(
          medicineName: note != null && note.trim().isNotEmpty ? note.trim() : 'Manual Udhar / Credit Entry',
          batchNumber: 'MANUAL',
          expiryDate: 'N/A',
          quantity: 1,
          mrp: amount,
          salePrice: amount,
          totalPrice: amount,
        )
      ],
      totalAmount: amount,
      discount: 0.0,
      netAmount: amount,
      createdAt: DateTime.now(),
      paymentMode: 'Credit',
    );

    final idx = _customers.indexWhere((c) =>
        (customer.id != null && c.id == customer.id) ||
        (customer.phone.trim().isNotEmpty && c.phone.trim() == customer.phone.trim()) ||
        c.name.trim().toLowerCase() == customer.name.trim().toLowerCase());
    if (idx != -1) {
      _customers[idx] = _customers[idx].copyWith(
        pendingBalance: _customers[idx].pendingBalance + amount,
      );
      _saveOfflineCustomers();
    }

    _bills.insert(0, bill);
    notifyListeners();

    if (_firebaseActive) {
      FirebaseService.instance.createBill(bill).catchError((e) {
        debugPrint('Error syncing credit bill to Firebase: $e');
        return <String, dynamic>{};
      });
    }
  }

  Future<bool> addSupplier(SupplierModel supplier) async {
    final cleanName = supplier.name.trim().toLowerCase();
    final cleanContact = supplier.contact.trim();

    final exists = _suppliers.any((s) =>
        s.name.trim().toLowerCase() == cleanName && (cleanContact.isEmpty || s.contact.trim() == cleanContact));

    if (exists) {
      return false;
    }

    final localId = supplier.id ?? 'sup_${DateTime.now().millisecondsSinceEpoch}';
    final newSup = supplier.copyWith(id: localId);
    _suppliers.add(newSup);
    notifyListeners();

    if (_firebaseActive) {
      FirebaseService.instance.createSupplier(supplier).then((docId) {
        final idx = _suppliers.indexWhere((s) => s.id == localId);
        if (idx != -1) {
          _suppliers[idx] = _suppliers[idx].copyWith(id: docId);
          notifyListeners();
        }
      }).catchError((e) {
        debugPrint('Firebase createSupplier error: $e');
      });
    }

    return true;
  }

  Future<void> importSupplierList(List<SupplierModel> newSuppliers) async {
    for (var sup in newSuppliers) {
      final cleanName = sup.name.trim().toLowerCase();
      final exists = _suppliers.any((s) => s.name.trim().toLowerCase() == cleanName);
      if (!exists) {
        _suppliers.add(sup.copyWith(id: sup.id ?? 'sup_${DateTime.now().millisecondsSinceEpoch}_${_suppliers.length}'));
      }
    }
    notifyListeners();
    if (_firebaseActive) {
      FirebaseService.instance.batchCreateSuppliers(newSuppliers).catchError((e) {
        debugPrint('Error batch creating suppliers in Firestore: $e');
      });
    }
  }

  Future<void> deleteSupplier(String supplierId) async {
    final supIdx = _suppliers.indexWhere((s) => s.id == supplierId);
    if (supIdx != -1) {
      final supName = _suppliers[supIdx].name.trim().toLowerCase();
      final supPhone = _suppliers[supIdx].contact.trim();

      _suppliers.removeAt(supIdx);

      // Clean up linked vouchers & purchase bills for this supplier
      _vouchers.removeWhere((v) =>
        (supName.isNotEmpty && v.partyName.trim().toLowerCase() == supName) ||
        (supPhone.isNotEmpty && v.partyPhone.trim() == supPhone)
      );
      _purchaseBills.removeWhere((pb) =>
        (supName.isNotEmpty && pb.supplierName.trim().toLowerCase() == supName) ||
        (supPhone.isNotEmpty && pb.supplierPhone.trim() == supPhone)
      );
    } else {
      _suppliers.removeWhere((s) => s.id == supplierId);
    }

    notifyListeners();

    if (_firebaseActive) {
      FirebaseService.instance.deleteSupplier(supplierId).catchError((e) {
        debugPrint('Error deleting supplier from Firebase: $e');
      });
    }
  }

  Future<VoucherModel?> paySupplier(
    String supplierId,
    double amount, {
    String paymentMode = 'Cash',
    String referenceNumber = '',
    String remarks = '',
    DateTime? paymentDate,
  }) async {
    final cleanId = supplierId.trim().toLowerCase();
    final idx = _suppliers.indexWhere((sup) =>
        (sup.id != null && sup.id!.toLowerCase() == cleanId) ||
        sup.name.trim().toLowerCase() == cleanId);
    if (idx != -1) {
      final sup = _suppliers[idx];
      final vNumber = referenceNumber.trim().isNotEmpty
          ? referenceNumber.trim()
          : 'VCH-PAY-${DateTime.now().millisecondsSinceEpoch.toString().substring(7)}';

      // Deduplication Guard: prevent double save within 5 seconds for same supplier & amount/number
      final isDuplicate = _vouchers.any((v) =>
        v.type == 'PAYMENT' &&
        v.partyName.trim().toLowerCase() == sup.name.trim().toLowerCase() &&
        (v.voucherNumber.trim() == vNumber.trim() ||
         (referenceNumber.trim().isNotEmpty && v.referenceNumber.trim() == referenceNumber.trim()) ||
         (v.amount == amount && DateTime.now().difference(v.createdAt).inSeconds < 5))
      );
      if (isDuplicate) {
        debugPrint('Duplicate supplier payment blocked for $vNumber (amount: $amount)');
        return _vouchers.firstWhere((v) =>
          v.type == 'PAYMENT' &&
          v.partyName.trim().toLowerCase() == sup.name.trim().toLowerCase() &&
          (v.voucherNumber.trim() == vNumber.trim() || v.amount == amount)
        );
      }

      final newDue = (sup.due - amount).clamp(0.0, 9999999.0);
      _suppliers[idx] = sup.copyWith(due: newDue);
      if (_firebaseActive) {
        FirebaseService.instance.updateSupplierDue(sup.id ?? sup.name, newDue);
      }

      final effectiveDate = paymentDate ?? DateTime.now();

      final voucher = VoucherModel(
        voucherNumber: vNumber,
        type: 'PAYMENT',
        partyName: sup.name,
        partyPhone: sup.contact,
        amount: amount,
        paymentMode: paymentMode,
        referenceNumber: referenceNumber,
        category: 'Supplier Payment',
        remarks: remarks,
        createdAt: effectiveDate,
      );

      // Always try Firebase sync first
      if (_firebaseActive) {
        try {
          final voucherId = await FirebaseService.instance.createVoucher(voucher);
          final syncedVoucher = voucher.copyWith(id: voucherId);
          final alreadyPresent = _vouchers.any((v) =>
            v.id == voucherId ||
            (v.voucherNumber.trim().isNotEmpty && v.voucherNumber.trim() == syncedVoucher.voucherNumber.trim())
          );
          if (!alreadyPresent) {
            _vouchers.insert(0, syncedVoucher);
          } else {
            final existingIdx = _vouchers.indexWhere((v) =>
              (v.voucherNumber.trim().isNotEmpty && v.voucherNumber.trim() == syncedVoucher.voucherNumber.trim()) ||
              v.id == voucherId
            );
            if (existingIdx != -1) {
              _vouchers[existingIdx] = syncedVoucher;
            }
          }
          notifyListeners();
          return syncedVoucher;
        } catch (e) {
          debugPrint('Error syncing payment voucher to Firebase: $e');
          // Fall through to local
        }
      }

      // Local fallback
      final alreadyPresent = _vouchers.any((v) =>
        v.voucherNumber.trim().isNotEmpty && v.voucherNumber.trim() == voucher.voucherNumber.trim()
      );
      if (!alreadyPresent) {
        _vouchers.insert(0, voucher);
        notifyListeners();
      }
      return voucher;
    }
    return null;
  }

  Future<VoucherModel?> addSupplierPurchase(
    String supplierId,
    double amount, {
    String billNumber = '',
    String remarks = '',
    String paymentMode = 'Credit',
    String partyPhone = '',
    DateTime? billDate,
  }) async {
    final cleanId = supplierId.trim().toLowerCase();
    final cleanWithoutPrefix = cleanId.startsWith('sup_') ? cleanId.substring(4).trim() : cleanId;
    final idx = _suppliers.indexWhere((sup) {
      final sName = sup.name.trim().toLowerCase();
      final sId = sup.id?.trim().toLowerCase() ?? '';
      final sContact = sup.contact.trim();
      return (sId.isNotEmpty && (sId == cleanId || sId == cleanWithoutPrefix)) ||
          sName == cleanId ||
          sName == cleanWithoutPrefix ||
          cleanId == 'sup_$sName' ||
          (sContact.isNotEmpty && sContact == cleanId);
    });
    if (idx != -1) {
      final sup = _suppliers[idx];

      final vNumber = billNumber.trim().isNotEmpty
          ? billNumber.trim()
          : 'PUR-${DateTime.now().millisecondsSinceEpoch.toString().substring(7)}';

      // Deduplication Guard: prevent double purchase bill save within 5 seconds for same bill/amount
      final isDuplicate = _vouchers.any((v) =>
        v.type == 'PURCHASE' &&
        v.partyName.trim().toLowerCase() == sup.name.trim().toLowerCase() &&
        (v.voucherNumber.trim() == vNumber.trim() ||
         (billNumber.trim().isNotEmpty && v.referenceNumber.trim() == billNumber.trim()) ||
         (v.amount == amount && DateTime.now().difference(v.createdAt).inSeconds < 5))
      );
      if (isDuplicate) {
        debugPrint('Duplicate purchase bill creation blocked for $vNumber');
        await recalculateSupplierBalance(sup.name);
        return _vouchers.firstWhere((v) =>
          v.type == 'PURCHASE' &&
          v.partyName.trim().toLowerCase() == sup.name.trim().toLowerCase() &&
          (v.voucherNumber.trim() == vNumber.trim() || v.amount == amount)
        );
      }

      final voucher = VoucherModel(
        voucherNumber: vNumber,
        type: 'PURCHASE',
        partyName: sup.name,
        partyPhone: partyPhone.isNotEmpty ? partyPhone : sup.contact,
        amount: amount,
        paymentMode: paymentMode,
        referenceNumber: billNumber,
        category: 'Stock Purchase',
        remarks: remarks.isNotEmpty ? remarks : 'Stock Bill Added',
        createdAt: billDate ?? DateTime.now(),
      );

      VoucherModel? resultVoucher = voucher;

      if (_firebaseActive) {
        try {
          final docId = await FirebaseService.instance.createVoucher(voucher);
          final syncedVoucher = voucher.copyWith(id: docId);
          resultVoucher = syncedVoucher;
          final alreadyPresent = _vouchers.any((v) =>
            v.id == docId ||
            (v.voucherNumber.trim().isNotEmpty && v.voucherNumber.trim() == vNumber.trim())
          );
          if (!alreadyPresent) {
            _vouchers.insert(0, syncedVoucher);
          } else {
            final existingIdx = _vouchers.indexWhere((v) => v.voucherNumber.trim() == vNumber.trim());
            if (existingIdx != -1) {
              _vouchers[existingIdx] = syncedVoucher;
            }
          }
        } catch (e) {
          debugPrint('Error syncing purchase voucher to Firebase: $e');
        }
      }

      final alreadyPresent = _vouchers.any((v) =>
        v.voucherNumber.trim().isNotEmpty && v.voucherNumber.trim() == vNumber.trim()
      );
      if (!alreadyPresent) {
        _vouchers.insert(0, voucher);
      }

      // Auto-recalculate supplier balance from single source of truth (transactions)
      await recalculateSupplierBalance(sup.name);
      notifyListeners();
      return resultVoucher;
    }
    return null;
  }

  Future<void> addSupplierDue(String supplierId, double amount) async {
    await addSupplierPurchase(supplierId, amount);
  }

  Future<void> updateSupplierDue(String supplierIdOrName, double newDue) async {
    final clean = supplierIdOrName.trim().toLowerCase();
    final idx = _suppliers.indexWhere((s) {
      final sName = s.name.trim().toLowerCase();
      final sId = s.id?.trim().toLowerCase() ?? '';
      final sContact = s.contact.trim();
      return (sId.isNotEmpty && sId == clean) ||
             sName == clean ||
             clean == 'sup_$sName' ||
             (clean.startsWith('sup_') && sId.isNotEmpty && clean == 'sup_$sId') ||
             (sContact.isNotEmpty && sContact == clean);
    });
    final clampedDue = newDue.clamp(0.0, 9999999.0);
    if (idx != -1) {
      final sup = _suppliers[idx];
      _suppliers[idx] = sup.copyWith(due: clampedDue);
      if (_firebaseActive) {
        await FirebaseService.instance.updateSupplierDue(sup.id ?? sup.name, clampedDue);
      }
      notifyListeners();
    }
  }

  Future<void> updateCustomerBalance(String customerIdOrName, double newBalance) async {
    final clean = customerIdOrName.trim().toLowerCase();
    final idx = _customers.indexWhere((c) {
      final cName = c.name.trim().toLowerCase();
      final cId = c.id?.trim().toLowerCase() ?? '';
      final cPhone = c.phone.trim();
      return (cId.isNotEmpty && cId == clean) ||
             cName == clean ||
             clean == 'cust_$cName' ||
             (clean.startsWith('cust_') && cId.isNotEmpty && clean == 'cust_$cId') ||
             (cPhone.isNotEmpty && cPhone == clean);
    });
    final clampedBal = newBalance.clamp(0.0, 9999999.0);
    if (idx != -1) {
      final cust = _customers[idx];
      _customers[idx] = cust.copyWith(pendingBalance: clampedBal);
      if (_firebaseActive) {
        await FirebaseService.instance.updateCustomerBalance(cust.id ?? cust.name, clampedBal);
      }
      _saveOfflineCustomers();
      notifyListeners();
    }
  }

  Future<double> recalculateSupplierBalance(String supplierIdOrName) async {
    final clean = supplierIdOrName.trim().toLowerCase();
    final cleanWithoutPrefix = clean.startsWith('sup_') ? clean.substring(4).trim() : clean;
    final idx = _suppliers.indexWhere((s) {
      final sName = s.name.trim().toLowerCase();
      final sId = s.id?.trim().toLowerCase() ?? '';
      final sContact = s.contact.trim();
      return (sId.isNotEmpty && (sId == clean || sId == cleanWithoutPrefix)) ||
             sName == clean ||
             sName == cleanWithoutPrefix ||
             clean == 'sup_$sName' ||
             (clean.startsWith('sup_') && sId.isNotEmpty && clean == 'sup_$sId') ||
             (sContact.isNotEmpty && sContact == clean);
    });
    if (idx == -1) return 0.0;

    final sup = _suppliers[idx];
    final sName = sup.name.trim().toLowerCase();
    final sContact = sup.contact.trim();

    double totalPurchases = 0.0;
    double totalPayments = 0.0;
    final seenPurchases = <String>{};

    // 1. Process vouchers
    for (var v in _vouchers) {
      if (v.category == 'Customer Khata' || v.type == 'SALE') continue;
      final matchesName = v.partyName.trim().toLowerCase() == sName;
      final matchesPhone = sContact.isNotEmpty && v.partyPhone.trim() == sContact;
      if (matchesName || matchesPhone) {
        if (v.type == 'PAYMENT') {
          totalPayments += v.amount;
        } else if (v.type == 'PURCHASE') {
          final ref = v.referenceNumber.trim().isNotEmpty
              ? v.referenceNumber.trim().toLowerCase()
              : (v.voucherNumber.trim().isNotEmpty ? v.voucherNumber.trim().toLowerCase() : '${v.createdAt.millisecondsSinceEpoch}_${v.amount}');
          if (seenPurchases.add('pur_$ref')) {
            totalPurchases += v.amount;
          }
        }
      }
    }

    // 2. Process purchase bills (deduplicate against vouchers)
    for (var b in _purchaseBills) {
      final matchesName = b.supplierName.trim().toLowerCase() == sName;
      final matchesPhone = sContact.isNotEmpty && b.supplierPhone.trim() == sContact;
      if (matchesName || matchesPhone) {
        final ref = b.billNumber.trim().toLowerCase();
        final key = ref.isNotEmpty ? 'pur_$ref' : 'pur_${b.createdAt.millisecondsSinceEpoch}_${b.totalAmount}';
        if (seenPurchases.add(key)) {
          totalPurchases += b.totalAmount;
        }
      }
    }

    final hasTransactions = seenPurchases.isNotEmpty || totalPayments > 0;
    final newDue = hasTransactions
        ? (totalPurchases - totalPayments).clamp(0.0, 9999999.0)
        : sup.due.clamp(0.0, 9999999.0);

    _suppliers[idx] = sup.copyWith(due: newDue);
    if (_firebaseActive) {
      await FirebaseService.instance.updateSupplierDue(sup.id ?? sup.name, newDue);
    }
    notifyListeners();
    return newDue;
  }

  Future<double> recalculateCustomerBalance(String customerIdOrName) async {
    final clean = customerIdOrName.trim().toLowerCase();
    final cleanWithoutPrefix = clean.startsWith('cust_') ? clean.substring(5).trim() : clean;

    final idx = _customers.indexWhere((c) {
      final cName = c.name.trim().toLowerCase();
      final cId = c.id?.trim().toLowerCase() ?? '';
      final cPhone = c.phone.trim();
      return cName == clean ||
             cName == cleanWithoutPrefix ||
             clean == 'cust_$cName' ||
             (cId.isNotEmpty && (cId == clean || cId == cleanWithoutPrefix || clean == 'cust_$cId')) ||
             (cPhone.isNotEmpty && (cPhone == clean || cPhone == cleanWithoutPrefix));
    });
    if (idx == -1) return 0.0;

    final cust = _customers[idx];
    final cName = cust.name.trim().toLowerCase();
    final cPhone = cust.phone.trim();
    final cId = cust.id?.trim().toLowerCase() ?? '';

    double totalSales = 0.0;
    double totalReceived = 0.0;
    final seenSales = <String>{};

    // 1. Process Bills
    for (var b in _bills) {
      final bName = b.customerName.trim().toLowerCase();
      final matchesName = bName.isNotEmpty && (bName == cName || bName == 'cust_$cName' || (cName.startsWith('cust_') && bName == cName.substring(5)));
      final matchesPhone = cPhone.isNotEmpty && b.customerPhone.trim() == cPhone;
      if (matchesName || matchesPhone) {
        if (b.paymentMode == 'Credit' || b.netAmount > 0) {
          final ref = b.billNumber.trim().toLowerCase();
          final key = ref.isNotEmpty ? 'sale_$ref' : 'sale_${b.createdAt.millisecondsSinceEpoch}_${b.netAmount}';
          if (seenSales.add(key)) {
            totalSales += b.netAmount;
          }
        }
      }
    }

    // 2. Process Sale Vouchers (deduplicated against Bills)
    for (var v in _vouchers) {
      if (v.category == 'Stock Purchase' || v.category == 'Supplier Payment' || v.type == 'PURCHASE') continue;
      final vName = v.partyName.trim().toLowerCase();
      final matchesName = vName.isNotEmpty && (vName == cName || vName == 'cust_$cName' || (cName.startsWith('cust_') && vName == cName.substring(5)));
      final matchesPhone = cPhone.isNotEmpty && v.partyPhone.trim() == cPhone;
      if (matchesName || matchesPhone) {
        if (v.type == 'SALE') {
          final ref = v.referenceNumber.trim().isNotEmpty
              ? v.referenceNumber.trim().toLowerCase()
              : v.voucherNumber.trim().toLowerCase();
          final key = ref.isNotEmpty ? 'sale_$ref' : 'sale_${v.createdAt.millisecondsSinceEpoch}_${v.amount}';
          if (seenSales.add(key)) {
            totalSales += v.amount;
          }
        }
      }
    }

    // 3. Process Customer Payments
    final processedPaymentBuckets = <String>[];

    for (var p in _customerPayments) {
      final pName = p.customerName.trim().toLowerCase();
      final matchesName = pName.isNotEmpty && (pName == cName || pName == 'cust_$cName' || (cName.startsWith('cust_') && pName == cName.substring(5)));
      final matchesPhone = cPhone.isNotEmpty && p.customerPhone.trim() == cPhone;
      final matchesId = cId.isNotEmpty && (p.customerId.trim().toLowerCase() == cId || p.customerId.trim().toLowerCase() == 'cust_$cId');
      if (matchesName || matchesPhone || matchesId) {
        totalReceived += p.amountPaid;
        final minuteBucket = (p.createdAt.millisecondsSinceEpoch / 60000).round();
        processedPaymentBuckets.add('${p.amountPaid.toStringAsFixed(2)}_$minuteBucket');
      }
    }

    // 4. Process Receipt Vouchers (deduplicate against Customer Payments!)
    for (var v in _vouchers) {
      final vName = v.partyName.trim().toLowerCase();
      final matchesName = vName.isNotEmpty && (vName == cName || vName == 'cust_$cName' || (cName.startsWith('cust_') && vName == cName.substring(5)));
      final matchesPhone = cPhone.isNotEmpty && v.partyPhone.trim() == cPhone;
      if (matchesName || matchesPhone) {
        if (v.type == 'RECEIPT') {
          final vMinuteBucket = (v.createdAt.millisecondsSinceEpoch / 60000).round();
          final isDuplicate = processedPaymentBuckets.any((bucket) {
            final parts = bucket.split('_');
            final amt = double.tryParse(parts[0]) ?? 0.0;
            final minBucket = int.tryParse(parts[1]) ?? 0;
            return (amt - v.amount).abs() < 0.01 && (minBucket - vMinuteBucket).abs() <= 5;
          });

          if (!isDuplicate) {
            totalReceived += v.amount;
            processedPaymentBuckets.add('${v.amount.toStringAsFixed(2)}_$vMinuteBucket');
          }
        }
      }
    }

    final newBal = (totalSales - totalReceived).clamp(0.0, 9999999.0);
    _customers[idx] = cust.copyWith(pendingBalance: newBal);
    if (_firebaseActive) {
      await FirebaseService.instance.updateCustomerBalance(cust.id ?? cust.name, newBal);
    }
    _saveOfflineCustomers();
    notifyListeners();
    return newBal;
  }

  // ================= TRANSACTION DELETION METHODS =================

  Future<void> deleteBill(BillModel bill) async {
    _bills.removeWhere((b) =>
      b.id == bill.id ||
      (b.billNumber == bill.billNumber && b.createdAt == bill.createdAt)
    );
    if (_firebaseActive && bill.id != null && bill.id!.isNotEmpty) {
      await FirebaseService.instance.deleteBill(bill.id!);
    }

    // Also remove any twin SALE voucher associated with this bill
    final cleanCustName = bill.customerName.trim().toLowerCase();
    final billNum = bill.billNumber.trim().toLowerCase();
    final matchedVouchers = _vouchers.where((v) =>
      v.type == 'SALE' &&
      (v.voucherNumber.trim().toLowerCase() == billNum ||
       v.referenceNumber.trim().toLowerCase() == billNum ||
       ((v.partyName.trim().toLowerCase() == cleanCustName || v.partyName.trim().toLowerCase() == 'cust_$cleanCustName') && (v.amount - bill.netAmount).abs() < 0.01))
    ).toList();

    for (var v in matchedVouchers) {
      final vId = v.id;
      final vNum = v.voucherNumber.trim();
      _vouchers.removeWhere((item) =>
        (vId != null && item.id == vId) ||
        (vNum.isNotEmpty && item.voucherNumber.trim() == vNum)
      );
      if (_firebaseActive) {
        await FirebaseService.instance.deleteVoucher(vId ?? vNum, voucherNumber: vNum);
      }
    }

    await recalculateCustomerBalance(bill.customerName);
    notifyListeners();
  }

  Future<void> deleteCustomerPayment(CustomerPaymentModel payment) async {
    _customerPayments.removeWhere((p) =>
      p.id == payment.id ||
      (p.customerId == payment.customerId && p.createdAt == payment.createdAt)
    );
    if (_firebaseActive && payment.id != null && payment.id!.isNotEmpty) {
      await FirebaseService.instance.deleteCustomerPayment(payment.id!);
    }

    // Also remove any twin RECEIPT voucher associated with this payment
    final cleanCustName = payment.customerName.trim().toLowerCase();
    final cleanCustPhone = payment.customerPhone.trim();
    final matchedVouchers = _vouchers.where((v) {
      final vParty = v.partyName.trim().toLowerCase();
      final matchesCust = vParty == cleanCustName ||
                          vParty == 'cust_$cleanCustName' ||
                          (cleanCustName.startsWith('cust_') && vParty == cleanCustName.substring(5));
      final matchesPhone = cleanCustPhone.isNotEmpty && v.partyPhone.trim() == cleanCustPhone;
      final matchesType = v.type == 'RECEIPT';
      final amtMatches = (v.amount - payment.amountPaid).abs() < 0.01;
      final timeMatches = v.createdAt.difference(payment.createdAt).inMinutes.abs() < 180;
      return matchesType && (matchesCust || matchesPhone) && amtMatches && timeMatches;
    }).toList();

    for (var v in matchedVouchers) {
      final vId = v.id;
      final vNum = v.voucherNumber.trim();
      _vouchers.removeWhere((item) =>
        (vId != null && item.id == vId) ||
        (vNum.isNotEmpty && item.voucherNumber.trim() == vNum)
      );
      if (_firebaseActive) {
        await FirebaseService.instance.deleteVoucher(vId ?? vNum, voucherNumber: vNum);
      }
    }

    _saveOfflineCustomers();
    await recalculateCustomerBalance(payment.customerName);
    notifyListeners();
  }

  Future<void> deletePurchaseBill(PurchaseBillModel bill) async {
    final cleanSupName = bill.supplierName.trim().toLowerCase();
    final billNum = bill.billNumber.trim().toLowerCase();

    // 1. Remove from local purchase bills
    _purchaseBills.removeWhere((b) =>
      b.id == bill.id ||
      (b.billNumber.trim().toLowerCase() == billNum)
    );

    // 2. Remove from Firebase purchase bills
    if (_firebaseActive && bill.id != null && bill.id!.isNotEmpty) {
      await FirebaseService.instance.deletePurchaseBill(bill.id!, billNumber: bill.billNumber);
    }

    // 3. Also remove any twin voucher associated with this purchase bill
    final matchedVouchers = _vouchers.where((v) =>
      v.type == 'PURCHASE' &&
      (v.voucherNumber.trim().toLowerCase() == billNum ||
       v.referenceNumber.trim().toLowerCase() == billNum ||
       (v.partyName.trim().toLowerCase() == cleanSupName && v.amount == bill.totalAmount))
    ).toList();

    for (var v in matchedVouchers) {
      final vId = v.id;
      final vNum = v.voucherNumber.trim();
      _vouchers.removeWhere((item) =>
        (vId != null && item.id == vId) ||
        (vNum.isNotEmpty && item.voucherNumber.trim() == vNum)
      );
      if (_firebaseActive && vId != null && vId.isNotEmpty) {
        await FirebaseService.instance.deleteVoucher(vId, voucherNumber: vNum);
      }
    }

    // 4. Auto-recalculate supplier balance from remaining transactions
    await recalculateSupplierBalance(bill.supplierName);
    notifyListeners();
  }

  // ================= DATA RESET / WIPE ALL DATA API =================
  Future<void> clearAllData() async {
    try {
      await FirebaseService.instance.clearAllData();
    } catch (e) {
      debugPrint('Firebase wipe error: $e');
    }
    _bills.clear();
    _inventory.clear();
    _customers.clear();
    _customerPayments.clear();
    _vouchers.clear();
    _suppliers.clear();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('offline_customers_json');
      await prefs.remove('offline_payments_json');
    } catch (_) {}
    notifyListeners();
  }
}