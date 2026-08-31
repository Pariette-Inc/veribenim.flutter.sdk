import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'client.dart';
import 'consent.dart';
import 'storage.dart';

/// Veribenim mobil rıza yöneticisi (Flutter).
///
/// iOS (`VeribenimKit`), Android (Kotlin) ve React Native SDK'larıyla aynı
/// sözleşme. Saf Dart olmasının sebebi React Native paketiyle aynı: platform
/// kanalı yazmak, Flutter'ın her sürümünde bakım yükü doğurur; oysa `http`,
/// `shared_preferences` ve `crypto` gereken her şeyi zaten veriyor.
///
/// ```dart
/// final vb = Veribenim(const VeribenimConfig(
///   appIdentifier: 'com.ornek.uygulama', platform: 'android',
/// ));
/// await vb.init();
/// if (vb.needsConsent) { /* rıza ekranını göster */ }
/// await vb.acceptAll();
/// if (vb.isAllowed(ConsentCategory.analytics)) { /* ölçüm başlat */ }
/// ```
class Veribenim {
  Veribenim(
    this.config, {
    VeribenimStorage? storage,
    VeribenimApiClient? client,
  })  : _store = ConsentStore(storage ?? MemoryStorage()),
        _api = client ?? VeribenimApiClient(config);

  final VeribenimConfig config;
  final ConsentStore _store;
  final VeribenimApiClient _api;

  final _controller = StreamController<ConsentPreferences>.broadcast();

  DeviceSession? _session;
  ConsentRecord? _record;
  String? _latestVersion;
  bool _ready = false;

  /// Rıza her değiştiğinde yayın yapar — Firebase/AppsFlyer köprüsü buraya bağlanır.
  Stream<ConsentPreferences> get changes => _controller.stream;

  ConsentPreferences get preferences => _record?.preferences ?? ConsentPreferences.denied;

  bool get isReady => _ready;

  /// Diskteki kararı yükler ve bekleyen kuyruğu boşaltmayı dener.
  ///
  /// Uygulama açılışında BİR KEZ çağrılmalı ve beklenmelidir: öncesinde
  /// [needsConsent] her zaman true döner, çünkü henüz kayıt okunmamıştır.
  Future<void> init() async {
    _record = await _store.loadRecord();
    _session = await _store.loadSession();
    _ready = true;

    _controller.add(preferences);
    unawaited(flush());
  }

  /// Rıza gerekiyor mu? Üç sebepten biri: hiç karar yok, karar eskidi,
  /// veya sunucudaki beyan sürümü değişti.
  bool needsConsent([DateTime? now]) {
    final record = _record;
    if (record == null) return true;

    final age = (now ?? DateTime.now()).difference(record.decidedAt);
    if (age.inDays > config.reconsentDays) return true;

    final latest = _latestVersion;
    if (latest != null && record.consentVersion != null && latest != record.consentVersion) {
      return true;
    }

    return false;
  }

  /// Ölçüm/reklam kütüphaneleri bu kapıdan geçmeli.
  bool isAllowed(ConsentCategory category) => preferences[category];

  /// iOS: ATT prompt'u şimdi gösterilmeli mi?
  ///
  /// Apple, ATT'den ÖNCE kendi izin ekranınızı göstermenize izin verir ama
  /// ATT'yi atlamanıza izin vermez. Doğru sıra: önce Veribenim rızası, sonra
  /// pazarlama kabul edildiyse ATT. SDK ATT'yi kendisi çağırmaz — hangi
  /// paketle çağıracağınız uygulamanın kararı.
  bool get shouldRequestTracking => config.platform == 'ios' && preferences.marketing;

  // ── Karar yazma ────────────────────────────────────────────────────────────

  Future<void> acceptAll() => _decide(ConsentPreferences.granted, ConsentAction.acceptAll);
  Future<void> rejectAll() => _decide(ConsentPreferences.denied, ConsentAction.rejectAll);
  Future<void> withdraw() => _decide(ConsentPreferences.denied, ConsentAction.withdraw);

  /// Kategori bazlı kaydetme — tercih merkezi ekranı bunu çağırır.
  Future<void> save(ConsentPreferences preferences) =>
      _decide(preferences, ConsentAction.savePreferences);

  Future<void> _decide(ConsentPreferences prefs, ConsentAction action) async {
    final id = _record?.sessionId ?? _newSessionId();
    final now = DateTime.now();

    final record = ConsentRecord(
      preferences: prefs,
      action: action,
      decidedAt: now,
      consentVersion: _latestVersion,
      sessionId: id,
    );

    // Önce DİSKE, sonra ağa. Ters sırada, ağ hatasında ziyaretçinin kararı hiç
    // var olmamış gibi olur ve banner bir sonraki açılışta yeniden çıkardı.
    _record = record;
    await _store.saveRecord(record);
    _controller.add(prefs);

    final queue = await _store.loadQueue()
      ..add(QueuedConsent(
        action: action,
        preferences: prefs,
        sessionId: id,
        occurredAt: now,
      ));
    await _store.saveQueue(queue);

    await flush();
  }

  // ── Sunucu iletişimi ───────────────────────────────────────────────────────

  Future<DeviceSession> _ensureSession() async {
    final current = _session;
    if (current != null && current.isUsable()) return current;

    final fresh = await _api.handshake();
    _session = fresh;
    await _store.saveSession(fresh);
    return fresh;
  }

  /// Sunucudaki beyanı çeker: kategoriler ve metinler konsoldan yönetilir,
  /// uygulamaya gömülmez.
  Future<DisclosureResponse> fetchDisclosure() async {
    final session = await _ensureSession();
    return _api.disclosure(session.environmentToken, sessionId: _record?.sessionId);
  }

  /// Kuyruğu boşaltmayı dener. Ağ yoksa kayıtlar diskte kalır ve bir sonraki
  /// açılışta yeniden denenir — rıza ispatı (KVKK Md.3) kaybolmaz.
  Future<void> flush() async {
    final queue = await _store.loadQueue();
    if (queue.isEmpty) return;

    final DeviceSession session;
    try {
      session = await _ensureSession();
    } catch (_) {
      return; // ağ yok / modül kapalı — kuyruk bekler
    }

    final remaining = <QueuedConsent>[];

    for (final entry in queue) {
      try {
        await _api.logConsent(session, entry);
      } on VeribenimException catch (e) {
        // 403 → oturum düşmüş veya modül kapanmış. Yeniden el sıkışılsın diye
        // oturum atılır; kayıt kuyrukta kalır, hiçbir koşulda silinmez.
        if (e.status == 403) {
          _session = null;
          await _store.clearSession();
        }
        remaining.add(entry);
      } catch (_) {
        remaining.add(entry);
      }
    }

    await _store.saveQueue(remaining);
  }

  /// Uygulama içi WebView'a enjekte edilecek script.
  ///
  /// Hibrit uygulamada ziyaretçi rızayı native ekranda verir, sonra bir WebView
  /// açılır ve oradaki web bannerı aynı soruyu İKİNCİ KEZ sorar. Bu script
  /// native kararı bundle'a tohumlar. `webview_flutter` ile kullanırken sayfa
  /// yüklenmeden ÖNCE çalıştırılmalıdır.
  ///
  /// Bundle tarafındaki karşılığı: `applyInjectedConsent()`.
  String webViewConsentScript() {
    final prefs = preferences;

    // İki kez kodlanır: bir kez veri için, bir kez de o dizeyi JS kaynağına
    // güvenle gömmek için (tırnak ve ters bölü kaçışları).
    final data = jsonEncode({
      'categories': {
        'functional': prefs.functional,
        'analytics': prefs.analytics,
        'marketing': prefs.marketing,
      },
      if (_record != null) 'sessionId': _record!.sessionId,
    });

    // U+2028 ve U+2029 JSON'da geçerli ama JavaScript kaynağında satır sonu
    // sayılır; kaçırılmazsa script ortadan bölünür.
    final literal = jsonEncode(data)
        .replaceAll('\u2028', r'\u2028')
        .replaceAll('\u2029', r'\u2029');

    // Sondaki `true;` webview_flutter'ın isteğidir: enjekte edilen script'in
    // son ifadesi iOS tarafında değerlendiriliyor, nesne dönmek uyarı üretir.
    return 'window.__VERIBENIM_INITIAL_CONSENT__ = JSON.parse($literal); true;';
  }

  void dispose() => _controller.close();

  String _newSessionId() {
    final rnd = Random();
    final suffix = List.generate(16, (_) => rnd.nextInt(16).toRadixString(16)).join();
    return '${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}-$suffix';
  }
}
