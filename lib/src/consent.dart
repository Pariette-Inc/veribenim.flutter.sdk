/// Platformun otoritatif rıza kategorileri.
///
/// Web SDK'sı (`@veribenim/core`), iOS (`VeribenimKit`), Android (Kotlin),
/// React Native ve sunucu (`CookieProvider::SIGNAL_CATEGORIES`) ile birebir
/// aynı dört anahtar. Mobilde kategori isimleri değişmez — değişen, altındaki
/// teknolojidir: çerez yerine cihaz tanımlayıcısı.
enum ConsentCategory {
  strictlyNecessary('strictly_necessary'),
  functional('functional'),
  analytics('analytics'),
  marketing('marketing');

  const ConsentCategory(this.key);
  final String key;

  bool get isRequired => this == ConsentCategory.strictlyNecessary;
}

/// Kategori bazlı rıza durumu.
///
/// `strictlyNecessary` bilinçli olarak yapıcı parametresi DEĞİL: reddedilemeyen
/// bir kategoriyi ayarlanabilir göstermek, çağıranı kapatabileceği yanılgısına
/// düşürür.
class ConsentPreferences {
  const ConsentPreferences({
    this.functional = false,
    this.analytics = false,
    this.marketing = false,
  });

  final bool functional;
  final bool analytics;
  final bool marketing;

  bool get strictlyNecessary => true;

  static const denied = ConsentPreferences();
  static const granted = ConsentPreferences(
    functional: true,
    analytics: true,
    marketing: true,
  );

  bool operator [](ConsentCategory category) => switch (category) {
        ConsentCategory.strictlyNecessary => true,
        ConsentCategory.functional => functional,
        ConsentCategory.analytics => analytics,
        ConsentCategory.marketing => marketing,
      };

  /// Sunucunun beklediği `consents` sözlüğü.
  Map<String, bool> toPayload() => {
        ConsentCategory.strictlyNecessary.key: true,
        ConsentCategory.functional.key: functional,
        ConsentCategory.analytics.key: analytics,
        ConsentCategory.marketing.key: marketing,
      };

  factory ConsentPreferences.fromPayload(Map<String, dynamic> payload) =>
      ConsentPreferences(
        functional: payload[ConsentCategory.functional.key] == true,
        analytics: payload[ConsentCategory.analytics.key] == true,
        marketing: payload[ConsentCategory.marketing.key] == true,
      );

  @override
  bool operator ==(Object other) =>
      other is ConsentPreferences &&
      other.functional == functional &&
      other.analytics == analytics &&
      other.marketing == marketing;

  @override
  int get hashCode => Object.hash(functional, analytics, marketing);
}

enum ConsentAction {
  acceptAll('accept_all'),
  rejectAll('reject_all'),
  savePreferences('save_preferences'),
  withdraw('withdraw');

  const ConsentAction(this.key);
  final String key;

  static ConsentAction fromKey(String key) =>
      ConsentAction.values.firstWhere((a) => a.key == key);
}

/// Kaydedilmiş rıza — karar + ne zaman ve hangi beyan sürümüne verildiği.
class ConsentRecord {
  const ConsentRecord({
    required this.preferences,
    required this.action,
    required this.decidedAt,
    required this.sessionId,
    this.consentVersion,
  });

  final ConsentPreferences preferences;
  final ConsentAction action;
  final DateTime decidedAt;
  final String sessionId;

  /// Sunucudaki beyan sürümü; değişirse rıza yeniden sorulur.
  final String? consentVersion;

  Map<String, dynamic> toJson() => {
        'preferences': preferences.toPayload(),
        'action': action.key,
        'decided_at': decidedAt.toIso8601String(),
        'consent_version': consentVersion,
        'session_id': sessionId,
      };

  factory ConsentRecord.fromJson(Map<String, dynamic> json) => ConsentRecord(
        preferences: ConsentPreferences.fromPayload(
          Map<String, dynamic>.from(json['preferences'] as Map),
        ),
        action: ConsentAction.fromKey(json['action'] as String),
        decidedAt: DateTime.parse(json['decided_at'] as String),
        consentVersion: json['consent_version'] as String?,
        sessionId: json['session_id'] as String,
      );
}

/// Ağ yokken diske yazılan rıza kaydı — rıza ispatı kaybolmamalı.
class QueuedConsent {
  const QueuedConsent({
    required this.action,
    required this.preferences,
    required this.sessionId,
    required this.occurredAt,
  });

  final ConsentAction action;
  final ConsentPreferences preferences;
  final String sessionId;
  final DateTime occurredAt;

  Map<String, dynamic> toJson() => {
        'action': action.key,
        'preferences': preferences.toPayload(),
        'session_id': sessionId,
        'occurred_at': occurredAt.toIso8601String(),
      };

  factory QueuedConsent.fromJson(Map<String, dynamic> json) => QueuedConsent(
        action: ConsentAction.fromKey(json['action'] as String),
        preferences: ConsentPreferences.fromPayload(
          Map<String, dynamic>.from(json['preferences'] as Map),
        ),
        sessionId: json['session_id'] as String,
        occurredAt: DateTime.parse(json['occurred_at'] as String),
      );
}

/// Cihaz oturumu — sunucudaki `app_device_sessions` satırının istemci tarafı.
class DeviceSession {
  const DeviceSession({
    required this.environmentToken,
    required this.deviceToken,
    required this.secret,
    required this.expiresAt,
  });

  final String environmentToken;
  final String deviceToken;

  /// Paylaşılan sır. Cihazda saklanır, asla loglanmaz.
  final String secret;
  final DateTime expiresAt;

  /// Sınırda yenilemek uçuştaki isteği süresi dolmuş hâle getirir; 1 saat pay.
  bool isUsable([DateTime? now]) =>
      expiresAt.difference(now ?? DateTime.now()) > const Duration(hours: 1);

  Map<String, dynamic> toJson() => {
        'environment_token': environmentToken,
        'device_token': deviceToken,
        'secret': secret,
        'expires_at': expiresAt.toIso8601String(),
      };

  factory DeviceSession.fromJson(Map<String, dynamic> json) => DeviceSession(
        environmentToken: json['environment_token'] as String,
        deviceToken: json['device_token'] as String,
        secret: json['secret'] as String,
        expiresAt: DateTime.parse(json['expires_at'] as String),
      );
}
