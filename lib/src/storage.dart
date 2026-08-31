import 'dart:convert';

import 'consent.dart';

/// Kalıcı depo arayüzü.
///
/// Arayüz olması test için değil DOĞRULUK için: uygulama `flutter_secure_storage`
/// gibi kendi güvenli deposunu getirebilsin. Varsayılan `shared_preferences`
/// rıza kaydı için yeterlidir — sır değil, kullanıcının kendi kararıdır.
abstract class VeribenimStorage {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// Bellekte tutan depo — testler ve önizleme için.
class MemoryStorage implements VeribenimStorage {
  final _map = <String, String>{};

  @override
  Future<String?> read(String key) async => _map[key];

  @override
  Future<void> write(String key, String value) async => _map[key] = value;

  @override
  Future<void> delete(String key) async => _map.remove(key);
}

/// JSON serileştirme + bozuk kayda karşı savunma.
class ConsentStore {
  ConsentStore(this._storage);

  final VeribenimStorage _storage;

  static const _recordKey = 'veribenim.consent.record';
  static const _sessionKey = 'veribenim.consent.session';
  static const _queueKey = 'veribenim.consent.queue';

  Future<Map<String, dynamic>?> _readJson(String key) async {
    try {
      final raw = await _storage.read(key);
      if (raw == null) return null;
      return jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      // Bozuk JSON kalıcı bir kilide dönüşmemeli: okunamayan kayıt yok
      // sayılır, ziyaretçiye yeniden sorulur. Sessizce çökmekten iyidir.
      return null;
    }
  }

  Future<ConsentRecord?> loadRecord() async {
    final json = await _readJson(_recordKey);
    if (json == null) return null;
    try {
      return ConsentRecord.fromJson(json);
    } catch (_) {
      return null;
    }
  }

  Future<void> saveRecord(ConsentRecord record) =>
      _storage.write(_recordKey, jsonEncode(record.toJson()));

  Future<DeviceSession?> loadSession() async {
    final json = await _readJson(_sessionKey);
    if (json == null) return null;
    try {
      return DeviceSession.fromJson(json);
    } catch (_) {
      return null;
    }
  }

  Future<void> saveSession(DeviceSession session) =>
      _storage.write(_sessionKey, jsonEncode(session.toJson()));

  Future<void> clearSession() => _storage.delete(_sessionKey);

  Future<List<QueuedConsent>> loadQueue() async {
    try {
      final raw = await _storage.read(_queueKey);
      if (raw == null) return [];
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .map((e) => QueuedConsent.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveQueue(List<QueuedConsent> queue) =>
      _storage.write(_queueKey, jsonEncode(queue.map((q) => q.toJson()).toList()));
}
