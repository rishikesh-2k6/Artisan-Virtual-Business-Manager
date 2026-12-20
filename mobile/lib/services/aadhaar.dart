/// Offline Aadhaar format check: 12 digits, does not start with 0 or 1, valid Verhoeff
/// check digit (the checksum UIDAI uses). This catches typos only; real identity proof
/// needs UIDAI e-KYC / DigiLocker through a licensed provider.
const _d = [
  [0, 1, 2, 3, 4, 5, 6, 7, 8, 9],
  [1, 2, 3, 4, 0, 6, 7, 8, 9, 5],
  [2, 3, 4, 0, 1, 7, 8, 9, 5, 6],
  [3, 4, 0, 1, 2, 8, 9, 5, 6, 7],
  [4, 0, 1, 2, 3, 9, 5, 6, 7, 8],
  [5, 9, 8, 7, 6, 0, 4, 3, 2, 1],
  [6, 5, 9, 8, 7, 1, 0, 4, 3, 2],
  [7, 6, 5, 9, 8, 2, 1, 0, 4, 3],
  [8, 7, 6, 5, 9, 3, 2, 1, 0, 4],
  [9, 8, 7, 6, 5, 4, 3, 2, 1, 0],
];
const _p = [
  [0, 1, 2, 3, 4, 5, 6, 7, 8, 9],
  [1, 5, 7, 6, 2, 8, 3, 0, 9, 4],
  [5, 8, 0, 3, 7, 9, 6, 1, 4, 2],
  [8, 9, 1, 6, 0, 4, 3, 5, 2, 7],
  [9, 4, 5, 3, 1, 2, 6, 8, 7, 0],
  [4, 2, 8, 6, 5, 7, 3, 9, 0, 1],
  [2, 7, 9, 3, 8, 0, 6, 4, 1, 5],
  [7, 0, 4, 6, 9, 1, 3, 2, 5, 8],
];

String digitsOnly(String s) => s.replaceAll(RegExp(r'\D'), '');

bool isValidAadhaar(String input) {
  final n = digitsOnly(input);
  if (!RegExp(r'^[2-9]\d{11}$').hasMatch(n)) return false;
  var c = 0;
  final digits = n.split('').reversed.map(int.parse).toList();
  for (var i = 0; i < digits.length; i++) {
    c = _d[c][_p[i % 8][digits[i]]];
  }
  return c == 0;
}

String maskAadhaar(String input) {
  final n = digitsOnly(input);
  return n.length < 4 ? '' : 'XXXX XXXX ${n.substring(n.length - 4)}';
}

bool isValidIndianMobile(String input) => RegExp(r'^[6-9]\d{9}$').hasMatch(digitsOnly(input).replaceFirst(RegExp(r'^91(?=\d{10}$)'), ''));
