import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'dart:async';
import 'package:flutter/foundation.dart';
import '../models/bill_model.dart';
import '../models/inventory_model.dart';
import '../models/customer_model.dart';
import '../models/supplier_model.dart';
import '../models/voucher_model.dart';
import '../models/purchase_bill_model.dart';

class FirebaseService {
  static final FirebaseService instance = FirebaseService._init();
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final FirebaseAuth _auth = FirebaseAuth.instance;

  // Store ID for Syed Farhan Medicos client
  String storeId = 'syed_farhan_medicos';

  FirebaseService._init() {
    // Enable offline persistence for Firestore if available on platform
    try {
      _firestore.settings = const Settings(
        persistenceEnabled: true,
        cacheSizeBytes: Settings.CACHE_SIZE_UNLIMITED,
      );
    } catch (e) {
      debugPrint('Firestore persistence settings error: $e');
    }
  }

  /// Ensures user is signed in to Firebase Auth before reading/writing Firestore
  Future<User?> ensureAuthenticated() async {
    try {
      if (_auth.currentUser == null) {
        final credential = await _auth.signInAnonymously();
        debugPrint('Firebase Auth: Authenticated anonymously as ${credential.user?.uid}');
        return credential.user;
      }
      return _auth.currentUser;
    } catch (e) {
      debugPrint('Firebase Auth error during anonymous sign in: $e');
      return null;
    }
  }

  // Helper collection references
  CollectionReference get _storeRef => _firestore.collection('stores');
  CollectionReference get _billsRef => _storeRef.doc(storeId).collection('bills');
  CollectionReference get _inventoryRef => _storeRef.doc(storeId).collection('inventory');
  CollectionReference get _customersRef => _storeRef.doc(storeId).collection('customers');
  CollectionReference get _suppliersRef => _storeRef.doc(storeId).collection('suppliers');

  // ================= BILLS API =================

  // Stream bills in real-time ordered by creation date descending with limit
  Stream<List<BillModel>> streamBills({int limit = 1000}) {
    return _billsRef
        .orderBy('createdAt', descending: true)
        .limit(limit)
        .snapshots()
        .map((snapshot) {
      return snapshot.docs.map((doc) {
        return BillModel.fromMap(doc.data() as Map<String, dynamic>, doc.id);
      }).toList();
    });
  }

  // Create a new bill and push it to Firestore
  Future<Map<String, dynamic>> createBill(BillModel bill) async {
    // Validate every exact batch before creating the bill. Never substitute a
    // different batch merely because the medicine name matches.
    for (final item in bill.items) {
      final stockCheck = await _validateExactStock(item.medicineName, item.batchNumber, item.quantity);
      if (!stockCheck) {
        return {
          'success': false,
          'message': 'Insufficient or unavailable stock for ${item.medicineName} (Batch: ${item.batchNumber}).',
        };
      }
    }

    final docRef = _billsRef.doc();
    final newBill = bill.copyWith(id: docRef.id);
    await docRef.set(newBill.toMap());

    List<String> warnings = [];

    // Update customer credit balance & create customer record if name is provided
    if (bill.customerName.isNotEmpty && bill.customerName.trim().toLowerCase() != 'walk-in customer') {
      final custSuccess = await _updateCustomerCreditBalance(bill.customerName, bill.customerPhone, bill.netAmount, bill.paymentMode);
      if (!custSuccess) {
        warnings.add('Customer balance update could not be processed.');
      }
    }

    // Deduct stock for items in the bill using batch matching & transactions
    for (var item in bill.items) {
      final cleanB = item.batchNumber.trim().toUpperCase();
      if (cleanB.isEmpty || cleanB == 'MANUAL' || cleanB == 'N/A' || cleanB == 'NA' || cleanB == 'NONE') continue;
      final stockSuccess = await _deductInventoryStock(item.medicineName, item.batchNumber, item.quantity);
      if (!stockSuccess) {
        warnings.add('Stock deduction for "${item.medicineName}" (Batch: ${item.batchNumber}) could not be completed.');
      }
    }

    return {
      'success': true,
      'id': docRef.id,
      'warnings': warnings,
    };
  }

  Future<bool> _validateExactStock(String name, String batchNumber, int quantity) async {
    final cleanB = batchNumber.trim().toUpperCase();
    if (cleanB.isEmpty || cleanB == 'MANUAL' || cleanB == 'N/A' || cleanB == 'NA' || cleanB == 'NONE') return true;
    final snap = await _inventoryRef
        .where('medicineName', isEqualTo: name.trim())
        .where('batchNumber', isEqualTo: batchNumber.trim())
        .limit(1)
        .get();
    if (snap.docs.isEmpty) return false;
    final available = ((snap.docs.first.data() as Map<String, dynamic>)['quantity'] as num?)?.toInt() ?? 0;
    return available >= quantity;
  }

  // Internal helper to deduct stock from inventory with batch matching & atomic transactions
  Future<bool> _deductInventoryStock(String name, String batchNumber, int qtyToDeduct) async {
    try {
      final cleanName = name.trim();
      final cleanBatch = batchNumber.trim();

      Query query = _inventoryRef.where('medicineName', isEqualTo: cleanName);
      if (cleanBatch.isNotEmpty) {
        query = query.where('batchNumber', isEqualTo: cleanBatch);
      }

      final snap = await query.limit(1).get();
      if (snap.docs.isEmpty) return false;
      return await _runDeductTransaction(snap.docs.first.reference, qtyToDeduct);
    } catch (e) {
      debugPrint('Error updating inventory stock for $name (Batch: $batchNumber): $e');
      return false;
    }
  }

  Future<bool> _runDeductTransaction(DocumentReference docRef, int qtyToDeduct) async {
    try {
      await _firestore.runTransaction((transaction) async {
        final snapshot = await transaction.get(docRef);
        if (!snapshot.exists) return;
        final data = snapshot.data() as Map<String, dynamic>;
        final currentQty = (data['quantity'] as num?)?.toInt() ?? 0;
        if (currentQty < qtyToDeduct) {
          throw StateError('Insufficient stock for this batch.');
        }
        final newQty = currentQty - qtyToDeduct;
        transaction.update(docRef, {'quantity': newQty});
      });
      return true;
    } catch (e) {
      debugPrint('Transaction deduct stock failed: $e');
      return false;
    }
  }

  // Internal helper to update customer credit balance & auto-register customer with normalized name matching & transactions
  Future<bool> _updateCustomerCreditBalance(String name, String phone, double amount, String paymentMode) async {
    try {
      final cleanName = name.trim();
      final cleanPhone = phone.trim();
      final normalizedName = cleanName.replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
      final isCredit = paymentMode == 'Credit';

      QuerySnapshot query;
      if (cleanPhone.isNotEmpty) {
        query = await _customersRef.where('phone', isEqualTo: cleanPhone).limit(1).get();
      } else {
        query = await _customersRef.where('searchName', isEqualTo: normalizedName).limit(1).get();
      }

      if (query.docs.isEmpty && cleanPhone.isNotEmpty) {
        query = await _customersRef.where('searchName', isEqualTo: normalizedName).limit(1).get();
      }

      if (query.docs.isEmpty) {
        // Legacy fallback query by raw name
        query = await _customersRef.where('name', isEqualTo: cleanName).limit(1).get();
      }

      if (query.docs.isNotEmpty) {
        final docRef = query.docs.first.reference;
        await _firestore.runTransaction((transaction) async {
          final snapshot = await transaction.get(docRef);
          if (!snapshot.exists) return;
          final data = snapshot.data() as Map<String, dynamic>;
          final currentBalance = (data['pendingBalance'] as num?)?.toDouble() ?? 0.0;
          final updateData = <String, dynamic>{
            'searchName': normalizedName,
            if (cleanPhone.isNotEmpty) 'phone': cleanPhone,
          };
          if (isCredit) {
            updateData['pendingBalance'] = (currentBalance + amount).toDouble();
          }
          transaction.update(docRef, updateData);
        });
        return true;
      } else {
        // Customer doesn't exist yet, automatically create customer with searchName
        final docRef = _customersRef.doc();
        final newCust = CustomerModel(
          id: docRef.id,
          name: cleanName,
          phone: cleanPhone,
          pendingBalance: isCredit ? amount : 0.0,
        );
        final mapData = newCust.toMap();
        mapData['searchName'] = normalizedName;
        await docRef.set(mapData);
        return true;
      }
    } catch (e) {
      debugPrint('Error updating customer credit balance: $e');
      return false;
    }
  }

  // ================= INVENTORY API =================

  // Stream entire inventory list
  Stream<List<InventoryModel>> streamInventory() {
    return _inventoryRef.snapshots().map((snapshot) {
      return snapshot.docs.map((doc) {
        return InventoryModel.fromMap(doc.data() as Map<String, dynamic>, doc.id);
      }).toList();
    });
  }

  // Add a new inventory item or update if it exists
  Future<String> addInventoryItem(InventoryModel item) async {
    // A batch bought from another supplier is a separate rate/stock record.
    final query = await _inventoryRef
        .where('medicineName', isEqualTo: item.medicineName)
        .where('batchNumber', isEqualTo: item.batchNumber)
        .get();

    final matchingDoc = query.docs.cast<QueryDocumentSnapshot>().where((doc) {
      final data = doc.data() as Map<String, dynamic>;
      return (data['supplierName'] ?? '').toString().trim().toLowerCase() ==
          item.supplierName.trim().toLowerCase();
    }).firstOrNull;

    if (matchingDoc != null) {
      final doc = matchingDoc;
      final existingQty = (doc.data() as Map<String, dynamic>)['quantity'] ?? 0;
      final updatedItem = item.copyWith(
        id: doc.id,
        quantity: existingQty + item.quantity,
      );
      await doc.reference.update(updatedItem.toMap());
      return doc.id;
    } else {
      final docRef = _inventoryRef.doc();
      final newItem = item.copyWith(id: docRef.id);
      await docRef.set(newItem.toMap());
      return docRef.id;
    }
  }

  // Update quantity of an inventory item directly
  Future<void> updateInventoryQuantity(String docId, int newQuantity) async {
    await _inventoryRef.doc(docId).update({'quantity': newQuantity});
  }

  // Delete inventory item
  Future<void> deleteInventoryItem(String docId) async {
    await _inventoryRef.doc(docId).delete();
  }

  // ================= CUSTOMERS API =================

  // Stream customer database
  Stream<List<CustomerModel>> streamCustomers() {
    return _customersRef.snapshots().map((snapshot) {
      return snapshot.docs.map((doc) {
        return CustomerModel.fromMap(doc.data() as Map<String, dynamic>, doc.id);
      }).toList();
    });
  }

  // Create a new customer
  Future<String> createCustomer(CustomerModel customer) async {
    final docRef = _customersRef.doc();
    final newCustomer = customer.copyWith(id: docRef.id);
    final mapData = newCustomer.toMap();
    mapData['searchName'] = customer.name.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
    await docRef.set(mapData);
    return docRef.id;
  }

  // Batch insert multiple customers to Firestore safely
  Future<void> batchCreateCustomers(List<CustomerModel> customers) async {
    if (customers.isEmpty) return;
    final chunks = <List<CustomerModel>>[];
    for (var i = 0; i < customers.length; i += 400) {
      chunks.add(customers.sublist(i, i + 400 > customers.length ? customers.length : i + 400));
    }

    for (var chunk in chunks) {
      final batch = _firestore.batch();
      for (var c in chunk) {
        final docRef = c.id != null && c.id!.isNotEmpty && !c.id!.startsWith('mock_')
            ? _customersRef.doc(c.id)
            : _customersRef.doc();
        final mapData = c.copyWith(id: docRef.id).toMap();
        mapData['searchName'] = c.name.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
        batch.set(docRef, mapData, SetOptions(merge: true));
      }
      await batch.commit();
    }
  }

  // Delete a customer profile and associated history
  Future<void> deleteCustomer(String customerId) async {
    try {
      final docRef = _customersRef.doc(customerId);
      final docSnap = await docRef.get();
      String custName = '';
      String custPhone = '';

      if (docSnap.exists) {
        final data = docSnap.data() as Map<String, dynamic>;
        custName = (data['name'] ?? '').toString().trim();
        custPhone = (data['phone'] ?? '').toString().trim();
      }

      await docRef.delete();

      if (custName.isNotEmpty || custPhone.isNotEmpty) {
        final paymentsSnap = await _paymentsRef.get();
        for (var pDoc in paymentsSnap.docs) {
          final pData = pDoc.data() as Map<String, dynamic>;
          final pName = (pData['customerName'] ?? '').toString().trim().toLowerCase();
          final pPhone = (pData['customerPhone'] ?? '').toString().trim();
          final pCustId = (pData['customerId'] ?? '').toString().trim();
          if (pCustId == customerId ||
              (custName.isNotEmpty && pName == custName.toLowerCase()) ||
              (custPhone.isNotEmpty && pPhone == custPhone)) {
            await pDoc.reference.delete();
          }
        }

        final vouchersSnap = await _vouchersRef.get();
        for (var vDoc in vouchersSnap.docs) {
          final vData = vDoc.data() as Map<String, dynamic>;
          final vName = (vData['partyName'] ?? '').toString().trim().toLowerCase();
          final vPhone = (vData['partyPhone'] ?? '').toString().trim();
          if ((custName.isNotEmpty && vName == custName.toLowerCase()) ||
              (custPhone.isNotEmpty && vPhone == custPhone)) {
            await vDoc.reference.delete();
          }
        }

        final billsSnap = await _billsRef.get();
        for (var bDoc in billsSnap.docs) {
          final bData = bDoc.data() as Map<String, dynamic>;
          final bName = (bData['customerName'] ?? '').toString().trim().toLowerCase();
          final bPhone = (bData['customerPhone'] ?? '').toString().trim();
          if ((custName.isNotEmpty && bName == custName.toLowerCase()) ||
              (custPhone.isNotEmpty && bPhone == custPhone)) {
            await bDoc.reference.delete();
          }
        }
      }
    } catch (e) {
      debugPrint('Error in deleteCustomer: $e');
    }
  }

  // Update customer pending balance
  Future<void> updateCustomerPendingBalance(String customerId, double newBalance) async {
    try {
      await _customersRef.doc(customerId).update({
        'pendingBalance': newBalance,
      });
    } catch (e) {
      debugPrint('Error updating customer pending balance in Firebase: $e');
    }
  }

  // ================= SUPPLIERS API =================

  Stream<List<SupplierModel>> streamSuppliers() {
    return _suppliersRef.snapshots().map((snapshot) {
      return snapshot.docs.map((doc) {
        return SupplierModel.fromMap(doc.data() as Map<String, dynamic>, doc.id);
      }).toList();
    });
  }

  Future<String> createSupplier(SupplierModel supplier) async {
    final docRef = _suppliersRef.doc();
    final newSupplier = supplier.copyWith(id: docRef.id);
    await docRef.set(newSupplier.toMap());
    return docRef.id;
  }

  Future<void> batchCreateSuppliers(List<SupplierModel> suppliers) async {
    final chunks = <List<SupplierModel>>[];
    for (var i = 0; i < suppliers.length; i += 400) {
      chunks.add(suppliers.sublist(i, i + 400 > suppliers.length ? suppliers.length : i + 400));
    }

    for (var chunk in chunks) {
      final batch = _firestore.batch();
      for (var s in chunk) {
        final docRef = _suppliersRef.doc();
        batch.set(docRef, s.copyWith(id: docRef.id).toMap());
      }
      await batch.commit();
    }
  }

  Future<void> deleteSupplier(String supplierId) async {
    try {
      final docRef = _suppliersRef.doc(supplierId);
      final docSnap = await docRef.get();
      String supName = '';
      String supPhone = '';

      if (docSnap.exists) {
        final data = docSnap.data() as Map<String, dynamic>;
        supName = (data['name'] ?? '').toString().trim();
        supPhone = (data['contact'] ?? '').toString().trim();
      }

      await docRef.delete();

      if (supName.isNotEmpty || supPhone.isNotEmpty) {
        final vouchersSnap = await _vouchersRef.get();
        for (var vDoc in vouchersSnap.docs) {
          final vData = vDoc.data() as Map<String, dynamic>;
          final vName = (vData['partyName'] ?? '').toString().trim().toLowerCase();
          final vPhone = (vData['partyPhone'] ?? '').toString().trim();
          if ((supName.isNotEmpty && vName == supName.toLowerCase()) ||
              (supPhone.isNotEmpty && vPhone == supPhone)) {
            await vDoc.reference.delete();
          }
        }

        final pbSnap = await _purchaseBillsRef.get();
        for (var pbDoc in pbSnap.docs) {
          final pbData = pbDoc.data() as Map<String, dynamic>;
          final pbName = (pbData['supplierName'] ?? '').toString().trim().toLowerCase();
          final pbPhone = (pbData['supplierPhone'] ?? '').toString().trim();
          if ((supName.isNotEmpty && pbName == supName.toLowerCase()) ||
              (supPhone.isNotEmpty && pbPhone == supPhone)) {
            await pbDoc.reference.delete();
          }
        }
      }
    } catch (e) {
      debugPrint('Error in deleteSupplier: $e');
    }
  }

  CollectionReference get _paymentsRef => _storeRef.doc(storeId).collection('customer_payments');

  Future<DocumentReference?> _findCustomerDocRef(String identifier) async {
    final clean = identifier.trim();
    if (clean.isEmpty) return null;
    final cleanWithoutPrefix = clean.startsWith('cust_') ? clean.substring(5).trim() : clean;

    try {
      final directRef = _customersRef.doc(clean);
      final directSnap = await directRef.get();
      if (directSnap.exists) return directRef;
    } catch (_) {}

    if (cleanWithoutPrefix.isNotEmpty && cleanWithoutPrefix != clean) {
      try {
        final directRef2 = _customersRef.doc(cleanWithoutPrefix);
        final directSnap2 = await directRef2.get();
        if (directSnap2.exists) return directRef2;
      } catch (_) {}
    }

    try {
      final normalized = clean.replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
      final normalizedWithoutPrefix = cleanWithoutPrefix.replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

      final q1 = await _customersRef.where('searchName', isEqualTo: normalized).limit(1).get();
      if (q1.docs.isNotEmpty) return q1.docs.first.reference;

      if (normalizedWithoutPrefix.isNotEmpty && normalizedWithoutPrefix != normalized) {
        final q1b = await _customersRef.where('searchName', isEqualTo: normalizedWithoutPrefix).limit(1).get();
        if (q1b.docs.isNotEmpty) return q1b.docs.first.reference;
      }

      final q2 = await _customersRef.where('name', isEqualTo: clean).limit(1).get();
      if (q2.docs.isNotEmpty) return q2.docs.first.reference;

      if (cleanWithoutPrefix.isNotEmpty && cleanWithoutPrefix != clean) {
        final q2b = await _customersRef.where('name', isEqualTo: cleanWithoutPrefix).limit(1).get();
        if (q2b.docs.isNotEmpty) return q2b.docs.first.reference;
      }

      final q3 = await _customersRef.where('phone', isEqualTo: clean).limit(1).get();
      if (q3.docs.isNotEmpty) return q3.docs.first.reference;

      if (cleanWithoutPrefix.isNotEmpty && cleanWithoutPrefix != clean) {
        final q3b = await _customersRef.where('phone', isEqualTo: cleanWithoutPrefix).limit(1).get();
        if (q3b.docs.isNotEmpty) return q3b.docs.first.reference;
      }

      final querySnap = await _customersRef.get();
      for (var doc in querySnap.docs) {
        final data = doc.data() as Map<String, dynamic>;
        final dName = (data['name'] ?? '').toString().trim().toLowerCase();
        final dPhone = (data['phone'] ?? '').toString().trim();
        if (dName == normalized || dName == normalizedWithoutPrefix ||
            dName == clean.toLowerCase() || dName == cleanWithoutPrefix.toLowerCase() ||
            (dPhone.isNotEmpty && (dPhone == clean || dPhone == cleanWithoutPrefix))) {
          return doc.reference;
        }
      }
    } catch (e) {
      debugPrint('Error finding customer doc ref for $identifier: $e');
    }

    return null;
  }

  Future<DocumentReference?> _findSupplierDocRef(String identifier) async {
    final clean = identifier.trim();
    if (clean.isEmpty) return null;
    final cleanWithoutPrefix = clean.startsWith('sup_') ? clean.substring(4).trim() : clean;

    try {
      final directRef = _suppliersRef.doc(clean);
      final directSnap = await directRef.get();
      if (directSnap.exists) return directRef;
    } catch (_) {}

    if (cleanWithoutPrefix.isNotEmpty && cleanWithoutPrefix != clean) {
      try {
        final directRef2 = _suppliersRef.doc(cleanWithoutPrefix);
        final directSnap2 = await directRef2.get();
        if (directSnap2.exists) return directRef2;
      } catch (_) {}
    }

    try {
      final q1 = await _suppliersRef.where('name', isEqualTo: clean).limit(1).get();
      if (q1.docs.isNotEmpty) return q1.docs.first.reference;

      if (cleanWithoutPrefix.isNotEmpty && cleanWithoutPrefix != clean) {
        final q1b = await _suppliersRef.where('name', isEqualTo: cleanWithoutPrefix).limit(1).get();
        if (q1b.docs.isNotEmpty) return q1b.docs.first.reference;
      }

      final querySnap = await _suppliersRef.get();
      for (var doc in querySnap.docs) {
        final name = (doc.data() as Map<String, dynamic>)['name']?.toString() ?? '';
        final sContact = (doc.data() as Map<String, dynamic>)['contact']?.toString() ?? '';
        final cleanDocName = name.trim().toLowerCase();
        if (cleanDocName == clean.toLowerCase() || cleanDocName == cleanWithoutPrefix.toLowerCase() ||
            (sContact.isNotEmpty && (sContact == clean || sContact == cleanWithoutPrefix))) {
          return doc.reference;
        }
      }
    } catch (e) {
      debugPrint('Error finding supplier doc ref for $identifier: $e');
    }

    return null;
  }

  // Clear customer balance (payment received) using atomic transaction
  Future<bool> clearCustomerBalance(
    String customerId,
    double paymentAmount, {
    String paymentMode = 'Cash',
    String referenceNumber = '',
    String remarks = '',
    String customerName = '',
    String customerPhone = '',
    DateTime? paymentDate,
  }) async {
    try {
      DocumentReference? docRef = await _findCustomerDocRef(customerId);
      if (docRef == null && customerName.isNotEmpty) {
        docRef = await _findCustomerDocRef(customerName);
      }
      if (docRef == null && customerPhone.isNotEmpty) {
        docRef = await _findCustomerDocRef(customerPhone);
      }

      String custName = customerName;
      String custPhone = customerPhone;

      if (docRef != null) {
        await _firestore.runTransaction((transaction) async {
          final snapshot = await transaction.get(docRef!);
          if (!snapshot.exists) throw Exception('Customer not found');
          final data = snapshot.data() as Map<String, dynamic>;
          if (custName.isEmpty) custName = data['name'] ?? '';
          if (custPhone.isEmpty) custPhone = data['phone'] ?? '';
          final currentBalance = (data['pendingBalance'] as num?)?.toDouble() ?? 0.0;
          final newBalance = (currentBalance - paymentAmount).clamp(0.0, 9999999.0);
          transaction.update(docRef, {'pendingBalance': newBalance});
        });
      } else {
        docRef = _customersRef.doc();
        final nameToUse = custName.isNotEmpty ? custName : customerId;
        final normalizedName = nameToUse.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
        custName = nameToUse;
        final mapData = {
          'name': nameToUse,
          'phone': custPhone,
          'pendingBalance': 0.0,
          'searchName': normalizedName,
        };
        await docRef.set(mapData);
      }

      final now = paymentDate ?? DateTime.now();

      // Record this payment in history!
      await recordCustomerPayment(CustomerPaymentModel(
        customerId: docRef.id,
        customerName: custName,
        customerPhone: custPhone,
        amountPaid: paymentAmount,
        createdAt: now,
      ));

      // Record RECEIPT voucher
      final vNum = 'RCP-${DateTime.now().millisecondsSinceEpoch.toString().substring(7)}';
      final voucherDocRef = _vouchersRef.doc();
      await voucherDocRef.set(VoucherModel(
        id: voucherDocRef.id,
        voucherNumber: vNum,
        type: 'RECEIPT',
        partyName: custName,
        partyPhone: custPhone,
        amount: paymentAmount,
        paymentMode: paymentMode,
        category: 'Customer Khata',
        referenceNumber: referenceNumber,
        remarks: remarks.isNotEmpty ? remarks : 'Received from $custName',
        createdAt: now,
      ).toMap());

      return true;
    } catch (e) {
      debugPrint('Error clearing customer balance transaction: $e');
      return false;
    }
  }

  // Add customer credit (manual Udhar added) using atomic transaction
  Future<bool> addCustomerCredit(String customerId, double creditAmount) async {
    try {
      final docRef = await _findCustomerDocRef(customerId);
      if (docRef == null) throw Exception('Customer doc not found for: $customerId');
      await _firestore.runTransaction((transaction) async {
        final snapshot = await transaction.get(docRef);
        if (!snapshot.exists) throw Exception('Customer not found');
        final data = snapshot.data() as Map<String, dynamic>;
        final currentBalance = (data['pendingBalance'] as num?)?.toDouble() ?? 0.0;
        transaction.update(docRef, {'pendingBalance': currentBalance + creditAmount});
      });
      return true;
    } catch (e) {
      debugPrint('Error adding customer credit transaction: $e');
      return false;
    }
  }

  // Record a payment transaction
  Future<String> recordCustomerPayment(CustomerPaymentModel payment) async {
    final docRef = _paymentsRef.doc();
    final newPayment = payment.copyWith(id: docRef.id);
    await docRef.set(newPayment.toMap());
    return docRef.id;
  }

  // Stream payments with limit
  Stream<List<CustomerPaymentModel>> streamCustomerPayments({int limit = 1000}) {
    return _paymentsRef
        .orderBy('createdAt', descending: true)
        .limit(limit)
        .snapshots()
        .map((snapshot) {
      return snapshot.docs.map((doc) {
        return CustomerPaymentModel.fromMap(doc.data() as Map<String, dynamic>, doc.id);
      }).toList();
    });
  }

  // ================= PURCHASE BILLS API =================

  CollectionReference get _purchaseBillsRef => _storeRef.doc(storeId).collection('purchase_bills');

  Stream<List<PurchaseBillModel>> streamPurchaseBills({int limit = 1000}) {
    return _purchaseBillsRef
        .orderBy('createdAt', descending: true)
        .limit(limit)
        .snapshots()
        .map((snapshot) {
      return snapshot.docs.map((doc) {
        return PurchaseBillModel.fromMap(doc.data() as Map<String, dynamic>, doc.id);
      }).toList();
    });
  }

  Future<String> createPurchaseBill(PurchaseBillModel bill) async {
    final docRef = _purchaseBillsRef.doc();
    final newBill = PurchaseBillModel(
      id: docRef.id,
      billNumber: bill.billNumber,
      supplierName: bill.supplierName,
      supplierPhone: bill.supplierPhone,
      billDate: bill.billDate,
      itemsCount: bill.itemsCount,
      totalAmount: bill.totalAmount,
      paidAmount: bill.paidAmount,
      dueAmount: bill.dueAmount,
      paymentMode: bill.paymentMode,
      receiptNo: bill.receiptNo,
      items: bill.items,
      createdAt: bill.createdAt,
      itemsSubtotal: bill.itemsSubtotal,
      billDiscountAmount: bill.billDiscountAmount,
      netTaxableAmount: bill.netTaxableAmount,
      totalCGST: bill.totalCGST,
      totalSGST: bill.totalSGST,
      roundOff: bill.roundOff,
    );
    await docRef.set(newBill.toMap());
    return docRef.id;
  }

  Future<void> updatePurchaseBill(PurchaseBillModel bill) async {
    try {
      if (bill.id != null && bill.id!.isNotEmpty) {
        await _purchaseBillsRef.doc(bill.id).update(bill.toMap());
      } else {
        final snap = await _purchaseBillsRef.where('billNumber', isEqualTo: bill.billNumber.trim()).limit(1).get();
        if (snap.docs.isNotEmpty) {
          await snap.docs.first.reference.update(bill.toMap());
        }
      }
    } catch (e) {
      debugPrint('Error updating purchase bill in Firestore: $e');
    }
  }

  Future<void> deletePurchaseBill(String billId, {String? billNumber}) async {
    try {
      if (billId.isNotEmpty) {
        await _purchaseBillsRef.doc(billId).delete();
      }
    } catch (e) {
      debugPrint('Error deleting purchase bill doc $billId: $e');
    }

    if (billNumber != null && billNumber.trim().isNotEmpty) {
      try {
        final duplicates = await _purchaseBillsRef
            .where('billNumber', isEqualTo: billNumber.trim())
            .get()
            .timeout(const Duration(seconds: 4));
        for (final doc in duplicates.docs) {
          if (doc.id != billId) {
            await doc.reference.delete().timeout(const Duration(seconds: 4));
          }
        }
      } catch (e) {
        debugPrint('Error cleaning duplicate purchase bills: $e');
      }
    }
  }

  // ================= VOUCHERS API =================

  CollectionReference get _vouchersRef => _storeRef.doc(storeId).collection('vouchers');

  Stream<List<VoucherModel>> streamVouchers({int limit = 1000}) {
    return _vouchersRef
        .orderBy('createdAt', descending: true)
        .limit(limit)
        .snapshots()
        .map((snapshot) {
      return snapshot.docs.map((doc) {
        return VoucherModel.fromMap(doc.data() as Map<String, dynamic>, doc.id);
      }).toList();
    });
  }

  Future<String> createVoucher(VoucherModel voucher) async {
    // 1. Check if a voucher with this exact voucherNumber already exists in Firestore to prevent duplicates
    final vNum = voucher.voucherNumber.trim();
    if (vNum.isNotEmpty) {
      try {
        final existingQuery = await _vouchersRef
            .where('voucherNumber', isEqualTo: vNum)
            .limit(1)
            .get()
            .timeout(const Duration(seconds: 4));
        if (existingQuery.docs.isNotEmpty) {
          final existingDoc = existingQuery.docs.first;
          debugPrint('Voucher "$vNum" already exists in Firestore (${existingDoc.id}). Updating in place to avoid duplicate.');
          await existingDoc.reference.update(voucher.toMap()).timeout(const Duration(seconds: 4));
          return existingDoc.id;
        }
      } catch (e) {
        debugPrint('Error checking existing voucher in Firestore: $e');
      }
    }

    final docRef = _vouchersRef.doc();
    final newVoucher = voucher.copyWith(id: docRef.id);
    await docRef.set(newVoucher.toMap());

    // If it's a RECEIPT voucher for a customer, update customer balance with transaction
    if (voucher.type == 'RECEIPT' && voucher.partyName.isNotEmpty) {
      try {
        final custDocRef = await _findCustomerDocRef(voucher.partyName);
        if (custDocRef != null) {
          await _firestore.runTransaction((transaction) async {
            final snap = await transaction.get(custDocRef);
            if (!snap.exists) return;
            final data = snap.data() as Map<String, dynamic>;
            final currentBal = (data['pendingBalance'] as num?)?.toDouble() ?? 0.0;
            final newBal = (currentBal - voucher.amount).clamp(0.0, 9999999.0);
            transaction.update(custDocRef, {'pendingBalance': newBal});
          });

          await recordCustomerPayment(CustomerPaymentModel(
            customerId: custDocRef.id,
            customerName: voucher.partyName,
            customerPhone: voucher.partyPhone,
            amountPaid: voucher.amount,
            createdAt: voucher.createdAt,
          ));
        }
      } catch (e) {
        debugPrint('Error auto updating customer balance from voucher: $e');
      }
    }

    // If PAYMENT to supplier -> reduce supplier due
    if (voucher.type == 'PAYMENT' && voucher.partyName.isNotEmpty) {
      try {
        final supDocRef = await _findSupplierDocRef(voucher.partyName);
        if (supDocRef != null) {
          await _firestore.runTransaction((transaction) async {
            final sSnap = await transaction.get(supDocRef);
            if (!sSnap.exists) return;
            final data = sSnap.data() as Map<String, dynamic>;
            final currentDue = (data['due'] as num?)?.toDouble() ?? 0.0;
            final newDue = (currentDue - voucher.amount).clamp(0.0, 9999999.0);
            transaction.update(supDocRef, {'due': newDue});
          });
        }
      } catch (e) {
        debugPrint('Error auto updating supplier due for PAYMENT voucher: $e');
      }
    }

    // If PURCHASE from supplier -> increase supplier due
    if (voucher.type == 'PURCHASE' && voucher.partyName.isNotEmpty) {
      try {
        final supDocRef = await _findSupplierDocRef(voucher.partyName);
        if (supDocRef != null) {
          await _firestore.runTransaction((transaction) async {
            final sSnap = await transaction.get(supDocRef);
            if (!sSnap.exists) return;
            final data = sSnap.data() as Map<String, dynamic>;
            final currentDue = (data['due'] as num?)?.toDouble() ?? 0.0;
            final newDue = (currentDue + voucher.amount).toDouble();
            transaction.update(supDocRef, {'due': newDue});
          });
        }
      } catch (e) {
        debugPrint('Error auto updating supplier due for PURCHASE voucher: $e');
      }
    }
    return docRef.id;
  }

  Future<void> deleteVoucher(String voucherId, {String? voucherNumber}) async {
    try {
      if (voucherId.isNotEmpty) {
        await _vouchersRef.doc(voucherId).delete();
      }
    } catch (e) {
      debugPrint('Error deleting voucher doc $voucherId: $e');
    }

    // Also clean up any other duplicate documents sharing the same voucherNumber
    if (voucherNumber != null && voucherNumber.trim().isNotEmpty) {
      try {
        final duplicates = await _vouchersRef
            .where('voucherNumber', isEqualTo: voucherNumber.trim())
            .get()
            .timeout(const Duration(seconds: 4));
        for (final doc in duplicates.docs) {
          if (doc.id != voucherId) {
            await doc.reference.delete().timeout(const Duration(seconds: 4));
            debugPrint('Cleaned up duplicate voucher doc: ${doc.id}');
          }
        }
      } catch (e) {
        debugPrint('Error cleaning duplicate vouchers by voucherNumber: $e');
      }
    }
  }

  Future<void> updateSupplierDue(String supplierIdentifier, double newDue) async {
    try {
      final docRef = await _findSupplierDocRef(supplierIdentifier);
      if (docRef != null) {
        await docRef.update({'due': newDue});
      }
    } catch (e) {
      debugPrint('Error updating supplier due in Firebase: $e');
    }
  }

  Future<void> updateCustomerBalance(String customerIdentifier, double newBalance) async {
    try {
      final docRef = await _findCustomerDocRef(customerIdentifier);
      if (docRef != null) {
        await docRef.update({'pendingBalance': newBalance});
      }
    } catch (e) {
      debugPrint('Error updating customer balance in Firebase: $e');
    }
  }

  Future<void> deleteBill(String billId) async {
    try {
      await _billsRef.doc(billId).delete();
    } catch (e) {
      debugPrint('Error deleting bill from Firebase: $e');
    }
  }

  Future<void> deleteCustomerPayment(String paymentId) async {
    try {
      await _paymentsRef.doc(paymentId).delete();
    } catch (e) {
      debugPrint('Error deleting customer payment from Firebase: $e');
    }
  }

  // ================= BILL CANCEL / MODIFY API =================

  Future<bool> cancelBill(BillModel bill) async {
    try {
      if (bill.id != null && bill.id!.isNotEmpty) {
        await _billsRef.doc(bill.id).update({'status': 'CANCELLED'});

        // Restock items using batch matching & atomic transactions
        for (var item in bill.items) {
          await _restockInventory(item.medicineName, item.batchNumber, item.quantity);
        }

        // Revert customer pending credit if bill was on Credit
        if (bill.paymentMode == 'Credit' && bill.customerName.isNotEmpty && bill.customerName.trim().toLowerCase() != 'walk-in customer') {
          try {
            final normalized = bill.customerName.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
            final query = await _customersRef.where('searchName', isEqualTo: normalized).limit(1).get();
            final docs = query.docs.isNotEmpty ? query.docs : (await _customersRef.where('name', isEqualTo: bill.customerName.trim()).limit(1).get()).docs;
            if (docs.isNotEmpty) {
              final docRef = docs.first.reference;
              await _firestore.runTransaction((transaction) async {
                final snap = await transaction.get(docRef);
                if (!snap.exists) return;
                final data = snap.data() as Map<String, dynamic>;
                final currentBal = (data['pendingBalance'] as num?)?.toDouble() ?? 0.0;
                transaction.update(docRef, {'pendingBalance': (currentBal - bill.netAmount).clamp(0.0, 9999999.0)});
              });
            }
          } catch (e) {
            debugPrint('Error reverting customer balance for bill cancellation: $e');
          }
        }
      }
      return true;
    } catch (e) {
      debugPrint('Error cancelling bill: $e');
      return false;
    }
  }

  Future<bool> _restockInventory(String name, String batchNumber, int qtyToRestock) async {
    try {
      final cleanName = name.trim();
      final cleanBatch = batchNumber.trim();

      Query query = _inventoryRef.where('medicineName', isEqualTo: cleanName);
      if (cleanBatch.isNotEmpty) {
        query = query.where('batchNumber', isEqualTo: cleanBatch);
      }

      final snap = await query.limit(1).get();
      if (snap.docs.isEmpty) {
        final fallbackSnap = await _inventoryRef.where('medicineName', isEqualTo: cleanName).limit(1).get();
        if (fallbackSnap.docs.isEmpty) return false;
        final docRef = fallbackSnap.docs.first.reference;
        return await _runRestockTransaction(docRef, qtyToRestock);
      } else {
        final docRef = snap.docs.first.reference;
        return await _runRestockTransaction(docRef, qtyToRestock);
      }
    } catch (e) {
      debugPrint('Error restocking inventory for $name (Batch: $batchNumber): $e');
      return false;
    }
  }

  Future<bool> _runRestockTransaction(DocumentReference docRef, int qtyToRestock) async {
    try {
      await _firestore.runTransaction((transaction) async {
        final snapshot = await transaction.get(docRef);
        if (!snapshot.exists) return;
        final data = snapshot.data() as Map<String, dynamic>;
        final currentQty = (data['quantity'] as num?)?.toInt() ?? 0;
        transaction.update(docRef, {'quantity': currentQty + qtyToRestock});
      });
      return true;
    } catch (e) {
      debugPrint('Transaction restock failed: $e');
      return false;
    }
  }

  // ================= DATA RESET / WIPE ALL DATA API =================

  Future<void> clearAllData() async {
    try {
      final collections = [_billsRef, _inventoryRef, _customersRef, _suppliersRef, _paymentsRef, _vouchersRef];
      for (var col in collections) {
        final snapshot = await col.get();
        if (snapshot.docs.isNotEmpty) {
          for (var i = 0; i < snapshot.docs.length; i += 400) {
            final chunk = snapshot.docs.sublist(i, i + 400 > snapshot.docs.length ? snapshot.docs.length : i + 400);
            final batch = _firestore.batch();
            for (var doc in chunk) {
              batch.delete(doc.reference);
            }
            await batch.commit();
          }
        }
      }
    } catch (e) {
      debugPrint('Error clearing Firestore store data: $e');
    }
  }

  // ================= DATA MIGRATION API =================
  // One-time migration: copies all data from old demo store to rajesh_medicose store

  Future<Map<String, int>> migrateFromDemoStore() async {
    const oldStoreId = 'health_plus_pharmacy_demo';
    final oldStoreRef = _firestore.collection('stores').doc(oldStoreId);
    final newStoreRef = _firestore.collection('stores').doc(storeId);

    final collections = [
      'bills',
      'inventory',
      'customers',
      'suppliers',
      'vouchers',
      'customer_payments',
    ];

    final counts = <String, int>{};

    for (final colName in collections) {
      try {
        final oldCol = oldStoreRef.collection(colName);
        final newCol = newStoreRef.collection(colName);

        final snapshot = await oldCol.get();
        if (snapshot.docs.isEmpty) {
          counts[colName] = 0;
          debugPrint('Migration: $colName — 0 documents (skipped)');
          continue;
        }

        int migrated = 0;
        // Process in batches of 400
        for (var i = 0; i < snapshot.docs.length; i += 400) {
          final chunk = snapshot.docs.sublist(
            i,
            (i + 400) > snapshot.docs.length ? snapshot.docs.length : i + 400,
          );
          final batch = _firestore.batch();
          for (var doc in chunk) {
            batch.set(newCol.doc(doc.id), doc.data(), SetOptions(merge: true));
            migrated++;
          }
          await batch.commit();
        }

        counts[colName] = migrated;
        debugPrint('Migration: $colName — $migrated documents copied ✓');
      } catch (e) {
        debugPrint('Migration error for $colName: $e');
        counts[colName] = -1;
      }
    }

    debugPrint('Migration complete: $counts');
    return counts;
  }
}
