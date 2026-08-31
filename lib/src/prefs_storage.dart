import 'package:shared_preferences/shared_preferences.dart';

import 'storage.dart';

/// `shared_preferences` tabanlı varsayılan depo.
///
/// Rıza kaydı bir sır değil, kullanıcının kendi kararıdır — bu yüzden güvenli
/// depo şart değil. Cihaz sırrı için daha sıkı bir yer isterseniz
/// `flutter_secure_storage` ile kendi [VeribenimStorage] uygulamanızı geçin.
class SharedPreferencesStorage implements VeribenimStorage {
  @override
  Future<String?> read(String key) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(key);
  }

  @override
  Future<void> write(String key, String value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, value);
  }

  @override
  Future<void> delete(String key) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(key);
  }
}
