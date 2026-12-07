import 'package:shared_preferences/shared_preferences.dart';

/// Local personal login & password manager (separate from Firebase Auth).
class AuthService {
  static final AuthService instance = AuthService._init();
  AuthService._init();

  static const String _keyUsername = 'app_local_username';
  static const String _keyPassword = 'app_local_password';
  static const String defaultUsername = 'admin';
  static const String defaultPassword = '1234';

  Future<String> getUsername() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_keyUsername);
    return (saved != null && saved.trim().isNotEmpty) ? saved.trim() : defaultUsername;
  }

  Future<String> _getPassword() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_keyPassword);
    return (saved != null && saved.isNotEmpty) ? saved : defaultPassword;
  }

  Future<bool> verifyLogin(String username, String password) async {
    final expectedUser = await getUsername();
    final expectedPass = await _getPassword();
    return username.trim().toLowerCase() == expectedUser.toLowerCase() &&
        password == expectedPass;
  }

  Future<Map<String, dynamic>> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    final expectedPass = await _getPassword();
    if (currentPassword != expectedPass) {
      return {'success': false, 'message': 'Current password galat hai.'};
    }
    if (newPassword.trim().length < 4) {
      return {'success': false, 'message': 'New password kam se kam 4 characters ka hona chahiye.'};
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyPassword, newPassword.trim());
    return {'success': true, 'message': 'Password successfully change ho gaya!'};
  }
}

