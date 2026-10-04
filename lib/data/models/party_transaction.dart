class PartyTransaction {
  final String id;
  final String type; // 'Purchase', 'Payment-Out', 'Sale', 'Payment-In', 'Opening Balance'
  final String refNumber;
  final DateTime date;
  final double totalAmount;
  final double balance;
  final String status;
  final String? remarks;
  final dynamic rawObject;

  PartyTransaction({
    required this.id,
    required this.type,
    required this.refNumber,
    required this.date,
    required this.totalAmount,
    required this.balance,
    required this.status,
    this.remarks,
    this.rawObject,
  });
}
