import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'client.dart';
import 'consent.dart';
import 'prefs_storage.dart';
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
  /// [storage] verilmezse `shared_preferences` kullanılır — karar uygulama
  /// kapanınca da hatırlanır. (Eskiden bellek varsayılandı: kurulumda depo
  /// unutulursa ziyaretçiye her açılışta yeniden soruluyordu.)
  Veribenim(
    this.config, {
    VeribenimStorage? storage,
    VeribenimApiClient? client,
  })  : _store = ConsentStore(storage ?? SharedPreferencesStorage()),
        _api = client ?? VeribenimApiClient(config);

  final VeribenimConfig config;
  final ConsentStore _store;
  final VeribenimApiClient _api;

  final _controller = StreamController<ConsentPreferences>.broadcast();

  DeviceSession? _session;
  ConsentRecord? _record;
  String? _latestVersion;
  bool _ready = false;

  /// Uçuştaki kuyruk boşaltma. İki eşzamanlı tur aynı kaydı iki kez gönderir
  /// ve ilkinin sonunda yazdığı kuyruk aradaki yeni kararı SİLERDİ.
  Future<void>? _flushing;
  bool _flushAgain = false;

  /// Kuyruk oku-değiştir-yaz adımlarını sıraya koyar. Depo asenkron olduğu
  /// için iki adım iç içe geçerse biri ötekinin yazdığını ezerdi.
  Future<void> _queueTail = Future.value();

  Future<T> _withQueue<T>(Future<T> Function() op) {
    final result = _queueTail.then((_) => op());
    _queueTail = result.then((_) {}, onError: (_) {});
    return result;
  }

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

    await _withQueue(() async {
      final queue = await _store.loadQueue()
        ..add(QueuedConsent(
          action: action,
          preferences: prefs,
          sessionId: id,
          occurredAt: now,
        ));
      await _store.saveQueue(queue);
    });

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
  ///
  /// Aynı anda tek tur çalışır; arada gelen çağrı aynı Future'ı bekler ve
  /// yeni eklenen kayıt aynı boşaltmada gönderilir.
  Future<void> flush() {
    final running = _flushing;
    if (running != null) {
      _flushAgain = true;
      return running;
    }

    final future = _flushLoop();
    _flushing = future;
    return future;
  }

  Future<void> _flushLoop() async {
    try {
      do {
        _flushAgain = false;
        await _drainOnce();
      } while (_flushAgain);
    } finally {
      _flushing = null;
    }
  }

  /// Tek tur. Kurallar dört SDK'da aynı (README → "Sunucu sözleşmesi"):
  ///
  /// - Sıra korunur: geçici hatada DURULUR. Sunucu aynı `session_id` satırını
  ///   günceller; "geri çek" ile "kabul" yer değiştirirse son durum ters yazılırdı.
  /// - 403 / 404 → oturum atılır, BİR KEZ yeniden el sıkışılır, aynı kayıt yeniden denenir.
  /// - 400 / 422 → kalıcı ret; kayıt kuyruğu tıkamasın diye atılır.
  /// - 402 (kota), 429, 5xx, ağ hatası → kayıt kuyrukta kalır.
  Future<void> _drainOnce() async {
    final snapshot = await _store.loadQueue();
    if (snapshot.isEmpty) return;

    DeviceSession session;
    try {
      session = await _ensureSession();
    } catch (_) {
      return; // ağ yok / modül kapalı — kuyruk bekler
    }

    var handled = 0;
    var rehandshaken = false;

    entries:
    for (final entry in snapshot) {
      while (true) {
        int? status;
        try {
          await _api.logConsent(session, entry);
          handled++;
          continue entries;
        } on VeribenimException catch (e) {
          status = e.status;
        } catch (_) {
          status = null; // ağ hatası
        }

        if (status == 400 || status == 422) {
          handled++;
          continue entries;
        }

        if ((status == 403 || status == 404) && !rehandshaken) {
          rehandshaken = true;
          await _dropSession();
          try {
            session = await _ensureSession();
          } catch (_) {
            break entries;
          }
          continue; // aynı kaydı yeni oturumla yeniden dene
        }

        if (status == 403) await _dropSession();
        break entries;
      }
    }

    // Tur sürerken eklenen kayıtlar kuyruğun SONUNDA durur; yalnızca bu turda
    // işlenen baştaki kayıtlar çıkarılır.
    await _withQueue(() async {
      final current = await _store.loadQueue();
      await _store.saveQueue(current.skip(handled).toList());
    });
  }

  Future<void> _dropSession() async {
    _session = null;
    await _store.clearSession();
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
