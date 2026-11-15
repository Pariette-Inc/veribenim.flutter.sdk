import 'dart:convert';

import 'package:http/http.dart' as http;

import 'consent.dart';
import 'signing.dart';

/// Bugünkü üretim adresi; `VeribenimConfig.apiUrl` ile değiştirilebilir.
const defaultApiUrl = 'https://live.veribenim.com';

/// Paket sürümü — `user_agent` alanına girer. pubspec.yaml ile aynı tutun.
const sdkVersion = '1.0.0';

/// Sunucu `app_version` / `os_version` için `max:32` doğrular.
const _versionMaxLength = 32;

String? _clip(String? v) =>
    v == null || v.length <= _versionMaxLength ? v : v.substring(0, _versionMaxLength);

/// Dört mobil SDK'da aynı biçim: `VeribenimSDK/<sürüm> (<platform>[ <os>]; <dil>)`.
/// Sunucudaki `BotDetector` kalıplarından (`okhttp`, `java/`, `bot/` …)
/// hiçbirini içermemeli — aksi hâlde her mobil rıza bot sayılır.
String defaultUserAgent(String platform, [String? osVersion]) =>
    'VeribenimSDK/$sdkVersion (${osVersion == null ? platform : '$platform $osVersion'}; flutter)';

class VeribenimException implements Exception {
  const VeribenimException(this.message, [this.status]);
  final String message;
  final int? status;

  @override
  String toString() => 'VeribenimException($status): $message';
}

class VeribenimConfig {
  const VeribenimConfig({
    required this.appIdentifier,
    required this.platform,
    this.apiUrl = defaultApiUrl,
    this.reconsentDays = 365,
    this.appVersion,
    this.osVersion,
    this.userAgent,
    this.debug = false,
  });

  /// Bundle id (iOS) / package name (Android) — konsolda kayıtlı değerle aynı.
  final String appIdentifier;

  /// 'ios' | 'android'
  final String platform;
  final String apiUrl;
  final int reconsentDays;
  final String? appVersion;
  final String? osVersion;

  /// Rıza kaydının `user_agent` alanı; null ise [defaultUserAgent].
  /// Sunucu boş değeri bot sayar ve kaydı raporlardan düşürür.
  final String? userAgent;
  final bool debug;

  String get resolvedUserAgent => userAgent ?? defaultUserAgent(platform, osVersion);
}

/// Sunucudan gelen kategori beyanı — rıza ekranının metinlerini bu besler.
class ConsentCategoryInfo {
  const ConsentCategoryInfo({
    required this.id,
    required this.label,
    required this.required_,
    required this.trackers,
  });

  final String id;
  final String label;
  final bool required_;
  final List<TrackerInfo> trackers;

  factory ConsentCategoryInfo.fromJson(Map<String, dynamic> json) =>
      ConsentCategoryInfo(
        id: json['id'] as String,
        label: json['label'] as String? ?? json['id'] as String,
        required_: json['required'] == true,
        trackers: ((json['cookies'] as List<dynamic>?) ?? [])
            .map((e) => TrackerInfo.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
      );
}

class TrackerInfo {
  const TrackerInfo({required this.id, required this.name, this.description, this.storageType});

  final int id;
  final String name;
  final String? description;

  /// Mobilde 'device_id' / 'app_storage' — 'cookie' DEĞİL (KVKK Rehberi No:69).
  final String? storageType;

  factory TrackerInfo.fromJson(Map<String, dynamic> json) => TrackerInfo(
        id: json['id'] as int,
        name: json['name'] as String,
        description: json['description'] as String?,
        storageType: json['storage_type'] as String?,
      );
}

class DisclosureResponse {
  const DisclosureResponse({required this.categories, this.environmentName, this.platform});

  final List<ConsentCategoryInfo> categories;
  final String? environmentName;
  final String? platform;

  factory DisclosureResponse.fromJson(Map<String, dynamic> json) => DisclosureResponse(
        environmentName: json['environment_name'] as String?,
        platform: json['platform'] as String?,
        categories: ((json['categories'] as List<dynamic>?) ?? [])
            .map((e) => ConsentCategoryInfo.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
      );
}

/// Veribenim API istemcisi.
///
/// Uçlar `veribenim.api/routes/api.php` ile birebir:
///   POST /api/app/session          → el sıkışma (imzasız; imzalayacak sır henüz yok)
///   GET  /api/preferences/{token}  → kategori beyanı (?platform=mobile)
///   POST /api/v/{token}/c          → rıza kaydı (imzalı)
class VeribenimApiClient {
  VeribenimApiClient(this.config, {http.Client? httpClient})
      : _http = httpClient ?? http.Client();

  final VeribenimConfig config;
  final http.Client _http;

  String get _base => config.apiUrl.replaceAll(RegExp(r'/$'), '');

  Future<DeviceSession> handshake() async {
    final body = jsonEncode({
      'app_identifier': config.appIdentifier,
      'platform': config.platform,
      if (config.appVersion != null) 'app_version': _clip(config.appVersion),
      if (config.osVersion != null) 'os_version': _clip(config.osVersion),
    });

    final res = await _http.post(
      Uri.parse('$_base/api/app/session'),
      headers: const {'Content-Type': 'application/json', 'Accept': 'application/json'},
      body: body,
    );

    // 404 = uygulama bulunamadı VEYA mobil rıza modülü kapalı. Sunucu bu ikisini
    // bilerek ayırmıyor (numaralandırma kanalı); SDK da ayırt etmeye çalışmaz.
    if (res.statusCode != 200) {
      throw VeribenimException('El sıkışma başarısız', res.statusCode);
    }

    final json = jsonDecode(res.body) as Map<String, dynamic>;

    return DeviceSession(
      environmentToken: json['token'] as String,
      deviceToken: json['device_token'] as String,
      secret: json['secret'] as String,
      expiresAt: DateTime.tryParse(json['expires_at'] as String? ?? '') ??
          DateTime.now().add(const Duration(days: 30)),
    );
  }

  Future<DisclosureResponse> disclosure(String token, {String? sessionId}) async {
    final uri = Uri.parse('$_base/api/preferences/$token').replace(queryParameters: {
      'platform': 'mobile',
      if (sessionId != null) 'session_id': sessionId,
    });

    final res = await _http.get(uri, headers: const {'Accept': 'application/json'});

    if (res.statusCode != 200) {
      throw VeribenimException('Beyan alınamadı', res.statusCode);
    }

    return DisclosureResponse.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  Future<void> logConsent(DeviceSession session, QueuedConsent entry) async {
    // Gövde BİR KEZ üretilir ve hem imzalanır hem gönderilir. İkinci bir
    // jsonEncode çağrısı anahtar sırasını değiştirebilir ve imza tutmaz.
    //
    // Alanlar `ConsentController::log` doğrulamasıyla birebir. `platform`
    // GÖNDERİLMEZ: sunucu damgayı imzalı cihaz oturumundan okur.
    // `user_agent` şart: sunucu boş değeri bot sayar (BotDetector: empty_ua).
    final body = jsonEncode({
      'action': entry.action.key,
      'consents': entry.preferences.toPayload(),
      'session_id': entry.sessionId,
      'user_agent': config.resolvedUserAgent,
    });

    final res = await _http.post(
      Uri.parse('$_base/api/v/${session.environmentToken}/c'),
      headers: {
        'Content-Type': 'application/json',
        'Accept': 'application/json',
        ...RequestSigner.headers(session, body),
      },
      body: body,
    );

    // Sınıflandırma çağıranda (`Veribenim.flush`): 403/404 yeniden el
    // sıkışma, 400/422 kalıcı ret, geri kalanı yeniden denenir.
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw VeribenimException('Rıza kaydedilemedi', res.statusCode);
    }
  }
}
