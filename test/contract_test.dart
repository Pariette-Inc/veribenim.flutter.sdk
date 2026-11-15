// API sözleşmesini sabitleyen testler — Swift `ContractTests.swift`, Kotlin
// `ContractTest.kt` ve RN `contract.test.ts` ile aynı senaryolar.
//
// Kaynak: veribenim.api → `AppSessionController::issue`, `ConsentController::log`,
// `PreferenceCenterController::show`, `EnvironmentOriginCheck::handleNativeRequest`
// ve `tests/Feature/MobileConsentTest.php`.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:veribenim/veribenim.dart';

/// Sıralı yanıt veren, istekleri kaydeden sahte HTTP. Yanıt yoksa ağ hatası.
class Scripted {
  Scripted([List<(int, Object)> responses = const []]) : queue = [...responses];

  final List<(int, Object)> queue;
  final List<http.Request> calls = [];

  /// Doluysa ilk rıza isteği bu Future tamamlanana dek bekletilir.
  Completer<void>? gate;
  final arrived = Completer<void>();

  Iterable<http.Request> get consentCalls => calls.where((c) => c.url.path.endsWith('/c'));
  Iterable<http.Request> get handshakeCalls => calls.where((c) => c.url.path == '/api/app/session');

  http.Client get client => MockClient((req) async {
        calls.add(req);
        if (req.url.path.endsWith('/c') && gate != null) {
          final g = gate!;
          gate = null;
          arrived.complete();
          await g.future;
        }
        if (queue.isEmpty) throw http.ClientException('ağ yok');
        final (status, body) = queue.removeAt(0);
        return http.Response(body is String ? body : jsonEncode(body), status,
            headers: {'content-type': 'application/json'});
      });
}

(int, Object) handshake({String token = 'env-token', String device = 'dev-token', String secret = 's3cr3t'}) =>
    (200, {
      'status': true,
      'token': token,
      'device_token': device,
      'secret': secret,
      'expires_at': '2099-01-01T00:00:00+00:00',
    });

const ok = (200, {'status': true, 'message': 'Consent recorded', 'consent_renewal_required': false});

/// Sunucudaki `BotDetector::BOT_PATTERNS` içinden UA'ya karışabilecekler.
const botPatterns = [
  'bot/', 'crawler', 'spider', 'scraper', 'fetcher', 'wget/', 'curl/', 'python-requests',
  'go-http-client', 'ruby', 'java/', 'apache-httpclient', 'okhttp', 'axios/', 'node-fetch',
  'got/', 'headlesschrome', 'whatsapp',
];

VeribenimConfig cfg({String? appVersion = '1.4.2', String apiUrl = 'https://api.test'}) => VeribenimConfig(
      appIdentifier: 'com.ornek.uygulama',
      platform: 'android',
      apiUrl: apiUrl,
      appVersion: appVersion,
      osVersion: '14',
    );

Veribenim make(Scripted net, {VeribenimStorage? storage, VeribenimConfig? config}) {
  final c = config ?? cfg();
  return Veribenim(c,
      storage: storage ?? MemoryStorage(), client: VeribenimApiClient(c, httpClient: net.client));
}

Map<String, dynamic> body(http.Request r) => jsonDecode(r.body) as Map<String, dynamic>;

Future<List<dynamic>> queueOf(MemoryStorage s) async =>
    jsonDecode(await s.read('veribenim.consent.queue') ?? '[]') as List<dynamic>;

void main() {
  group('el sıkışma', () {
    test('istek biçimi', () async {
      final net = Scripted([handshake(), ok]);
      final vb = make(net);
      await vb.init();
      await vb.acceptAll();

      final r = net.handshakeCalls.single;
      expect(r.method, 'POST');
      expect(r.url.toString(), 'https://api.test/api/app/session');
      expect(r.headers['Content-Type'], startsWith('application/json'));
      expect(r.headers['Accept'], 'application/json');
      expect(r.headers[RequestSigner.appHeader], isNull);
      expect(body(r), {
        'app_identifier': 'com.ornek.uygulama',
        'platform': 'android',
        'app_version': '1.4.2',
        'os_version': '14',
      });
    });

    test('boş sürüm alanları gönderilmez', () async {
      final net = Scripted([handshake()]);
      const c = VeribenimConfig(appIdentifier: 'a', platform: 'ios', apiUrl: 'https://api.test');
      await VeribenimApiClient(c, httpClient: net.client).handshake();
      expect(body(net.calls.single).keys.toSet(), {'app_identifier', 'platform'});
    });

    // Sunucu `max:32` doğrular; uzun dize el sıkışmayı 422'ye düşürürdü.
    test('uzun sürüm 32 karaktere kırpılır', () async {
      final net = Scripted([handshake(), ok]);
      final vb = make(net, config: cfg(appVersion: '9' * 60));
      await vb.init();
      await vb.acceptAll();
      expect((body(net.handshakeCalls.single)['app_version'] as String).length, 32);
    });

    test('adresin sonundaki / çift bölü üretmez', () async {
      final net = Scripted([handshake(), ok]);
      final vb = make(net, config: cfg(apiUrl: 'https://api.test/'));
      await vb.init();
      await vb.acceptAll();
      expect(net.calls.map((c) => c.url.toString()),
          ['https://api.test/api/app/session', 'https://api.test/api/v/env-token/c']);
    });

    test('oturum saklanır ve yeniden kullanılır', () async {
      final storage = MemoryStorage();
      final net = Scripted([handshake(), ok, ok]);
      final vb = make(net, storage: storage);
      await vb.init();
      await vb.acceptAll();
      await vb.rejectAll();

      expect(net.handshakeCalls, hasLength(1));
      final saved = jsonDecode((await storage.read('veribenim.consent.session'))!) as Map<String, dynamic>;
      expect(saved['environment_token'], 'env-token');
      expect(saved['device_token'], 'dev-token');
      expect(saved['secret'], 's3cr3t');
      expect(DateTime.parse(saved['expires_at'] as String).toUtc().year, 2099);
    });

    test('oturum yeniden açılışta da kullanılır', () async {
      final storage = MemoryStorage();
      final net = Scripted([handshake(), ok, ok]);
      final a = make(net, storage: storage);
      await a.init();
      await a.acceptAll();
      final b = make(net, storage: storage);
      await b.init();
      await b.rejectAll();
      expect(net.handshakeCalls, hasLength(1));
    });

    test('süresi dolmak üzere olan oturum yenilenir', () async {
      final storage = MemoryStorage();
      await storage.write(
          'veribenim.consent.session',
          jsonEncode(DeviceSession(
            environmentToken: 'old-env',
            deviceToken: 'old-dev',
            secret: 'x',
            expiresAt: DateTime.now().add(const Duration(minutes: 10)),
          ).toJson()));
      final net = Scripted([handshake(), ok]);
      final vb = make(net, storage: storage);
      await vb.init();
      await vb.acceptAll();

      expect(net.handshakeCalls, hasLength(1));
      expect(net.consentCalls.single.url.path, '/api/v/env-token/c');
    });

    // 404 = bilinmeyen uygulama VEYA modül kapalı; sunucu bilerek ayırmaz.
    test('el sıkışma 404 → karar kuyrukta bekler', () async {
      final storage = MemoryStorage();
      final net = Scripted([(404, {'status': false})]);
      final vb = make(net, storage: storage);
      await vb.init();
      await vb.acceptAll();

      expect(net.calls, hasLength(1));
      expect(await storage.read('veribenim.consent.session'), isNull);
      expect(await queueOf(storage), hasLength(1));
      expect(vb.needsConsent(), isFalse);
    });
  });

  group('rıza kaydı', () {
    test('gövde sözleşmeyle birebir', () async {
      final net = Scripted([handshake(), ok]);
      final vb = make(net);
      await vb.init();
      await vb.save(const ConsentPreferences(functional: true, marketing: true));

      final r = net.consentCalls.single;
      expect(r.method, 'POST');
      expect(r.url.toString(), 'https://api.test/api/v/env-token/c');
      expect(r.headers['Origin'], isNull, reason: 'Origin varsa sunucu native dalı hiç denemez.');

      final b = body(r);
      expect(b.keys.toSet(), {'action', 'consents', 'session_id', 'user_agent'},
          reason: '`platform` gövdede olmamalı: sunucu damgayı imzalı oturumdan okur.');
      expect(b['action'], 'save_preferences');
      expect(b['consents'], {
        'strictly_necessary': true,
        'functional': true,
        'analytics': false,
        'marketing': true,
      });
      expect(b['session_id'], isNotEmpty);
    });

    test('aksiyonlar sunucu enum değerlerine eşlenir', () async {
      final net = Scripted([handshake(), ok, ok, ok, ok]);
      final vb = make(net);
      await vb.init();
      await vb.acceptAll();
      await vb.save(const ConsentPreferences(analytics: true));
      await vb.rejectAll();
      await vb.withdraw();

      final bodies = net.consentCalls.map(body).toList();
      expect(bodies.map((b) => b['action']), ['accept_all', 'save_preferences', 'reject_all', 'withdraw']);
      expect(bodies.map((b) => b['session_id']).toSet(), hasLength(1));
    });

    // Sunucu `user_agent` boşsa kaydı bot sayar (BotDetector: empty_ua).
    test('user_agent gönderilir ve bot kalıbı içermez', () async {
      final net = Scripted([handshake(), ok]);
      final vb = make(net);
      await vb.init();
      await vb.acceptAll();

      final ua = body(net.consentCalls.single)['user_agent'] as String;
      expect(ua, 'VeribenimSDK/$sdkVersion (android 14; flutter)');
      for (final p in botPatterns) {
        expect(ua.toLowerCase(), isNot(contains(p)));
      }
    });

    test('imza gönderilen baytları ve saniye cinsinden zamanı kapsar', () async {
      final net = Scripted([handshake(), ok]);
      final vb = make(net);
      await vb.init();
      await vb.acceptAll();

      final r = net.consentCalls.single;
      final ts = int.parse(r.headers[RequestSigner.timestampHeader]!);
      expect((ts - DateTime.now().millisecondsSinceEpoch ~/ 1000).abs(), lessThan(5));
      expect(r.headers[RequestSigner.appHeader], 'dev-token');
      expect(
        r.headers[RequestSigner.signatureHeader],
        RequestSigner.signature(deviceToken: 'dev-token', secret: 's3cr3t', timestampSeconds: ts, body: r.body),
      );
    });
  });

  group('hata durumları', () {
    test('403 → bir kez yeniden el sıkışır ve aynı kaydı yeni oturumla dener', () async {
      final storage = MemoryStorage();
      final net = Scripted([
        handshake(),
        (403, {'status': false, 'message': 'Unauthorized device'}),
        handshake(token: 'new-env', device: 'new-dev', secret: 'new'),
        ok,
      ]);
      final vb = make(net, storage: storage);
      await vb.init();
      await vb.acceptAll();

      expect(net.handshakeCalls, hasLength(2));
      expect(net.consentCalls, hasLength(2));
      expect(net.consentCalls.last.url.path, '/api/v/new-env/c');
      expect(net.consentCalls.last.headers[RequestSigner.appHeader], 'new-dev');
      expect(await queueOf(storage), isEmpty);
    });

    test('iki kez 403 → durur, oturum atılır, kayıt kalır', () async {
      final storage = MemoryStorage();
      final net = Scripted([handshake(), (403, {}), handshake(), (403, {}), ok]);
      final vb = make(net, storage: storage);
      await vb.init();
      await vb.acceptAll();

      expect(net.calls, hasLength(4), reason: 'Sonsuz el sıkışma döngüsü olmamalı.');
      expect(await storage.read('veribenim.consent.session'), isNull);
      expect(await queueOf(storage), hasLength(1));
    });

    test('402 kota → kuyruk ve sıra korunur', () async {
      final storage = MemoryStorage();
      final net = Scripted();
      final vb = make(net, storage: storage);
      await vb.init();
      await vb.acceptAll();
      await vb.withdraw();
      expect(await queueOf(storage), hasLength(2));

      net.queue.addAll([handshake(), (402, {'status': false, 'message': 'Impression quota exceeded'})]);
      await vb.flush();

      expect(net.consentCalls, hasLength(1), reason: 'İlk kayıt gidemediyse ikincisi öne geçmemeli.');
      expect((await queueOf(storage)).map((e) => e['action']), ['accept_all', 'withdraw']);
    });

    test('422 → yalnızca o kayıt atılır, sıradaki gider', () async {
      final storage = MemoryStorage();
      final net = Scripted();
      final vb = make(net, storage: storage);
      await vb.init();
      await vb.acceptAll();
      await vb.rejectAll();

      net.queue.addAll([handshake(), (422, {'message': 'invalid'}), ok]);
      await vb.flush();

      expect(net.consentCalls, hasLength(2));
      expect(await queueOf(storage), isEmpty);
    });

    for (final status in [429, 500, 503]) {
      test('$status geçicidir: kuyruk ve oturum korunur', () async {
        final storage = MemoryStorage();
        final vb = make(Scripted([handshake(), (status, {})]), storage: storage);
        await vb.init();
        await vb.acceptAll();
        expect(await queueOf(storage), hasLength(1));
        expect(await storage.read('veribenim.consent.session'), isNotNull);
      });
    }

    test('çevrimdışı kuyruk ağ dönünce sırayla gider', () async {
      final storage = MemoryStorage();
      final net = Scripted();
      final vb = make(net, storage: storage);
      await vb.init();
      await vb.acceptAll();
      await vb.withdraw();

      net.queue.addAll([handshake(), ok, ok]);
      await vb.flush();

      expect(net.consentCalls.map((c) => body(c)['action']), ['accept_all', 'withdraw']);
      expect(await queueOf(storage), isEmpty);
    });

    test('boşaltma sürerken verilen karar kaybolmaz, iki kez gitmez', () async {
      final storage = MemoryStorage();
      final net = Scripted([handshake(), ok, ok])..gate = Completer<void>();
      final gate = net.gate!;
      final vb = make(net, storage: storage);
      await vb.init();

      final first = vb.acceptAll();
      await net.arrived.future;
      final second = vb.rejectAll();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      gate.complete();
      await Future.wait([first, second]);

      expect(net.consentCalls.map((c) => body(c)['action']), ['accept_all', 'reject_all']);
      expect(await queueOf(storage), isEmpty);
    });
  });

  group('tercih okuma', () {
    test('istek biçimi', () async {
      final storage = MemoryStorage();
      final net = Scripted([handshake(), ok, (200, {'status': true, 'categories': [], 'platform': 'mobile'})]);
      final vb = make(net, storage: storage);
      await vb.init();
      await vb.acceptAll();
      await vb.fetchDisclosure();

      final r = net.calls.last;
      expect(r.method, 'GET');
      expect(r.url.path, '/api/preferences/env-token');
      expect(r.url.queryParameters['platform'], 'mobile');
      expect(r.url.queryParameters['session_id'], body(net.consentCalls.single)['session_id']);
      expect(r.headers[RequestSigner.signatureHeader], isNull);
    });

    test('hata yanıtı istisna olarak yükselir', () async {
      final vb = make(Scripted([handshake(), (404, {'status': false})]));
      await vb.init();
      await expectLater(
        vb.fetchDisclosure(),
        throwsA(isA<VeribenimException>().having((e) => e.status, 'status', 404)),
      );
    });

    test('sunucunun tam yanıtı çözülür', () {
      final r = DisclosureResponse.fromJson(jsonDecode('''
        {"status":true,"environment_name":"Penyu","environment_url":"https://penyu.test",
         "banner_settings":{"position":"bottom"},"active_regulations":["kvkk","gdpr"],
         "categories":[{"id":"strictly_necessary","label":"Zorunlu Çerezler","label_en":"Strictly Necessary","required":true,"cookies":[]},
                       {"id":"analytics","label":"Analitik Çerezler","label_en":"Analytics","required":false,
                        "cookies":[{"id":7,"name":"Firebase","description":"","mandatory":false,"is_enabled_by_default":false,"storage_type":"device_id"}]}],
         "current_consents":null,"platform":"mobile"}
      ''') as Map<String, dynamic>);

      expect(r.environmentName, 'Penyu');
      expect(r.platform, 'mobile');
      expect(r.categories.map((c) => c.id), ['strictly_necessary', 'analytics']);
      expect(r.categories.first.required_, isTrue);
      expect(r.categories[1].trackers.single.storageType, 'device_id');
    });
  });
}
