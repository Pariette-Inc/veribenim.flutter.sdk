import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:veribenim/veribenim.dart';

const _handshake = {
  'status': true,
  'token': 'env-token',
  'device_token': 'dev-token',
  'secret': 's3cr3t',
  'expires_at': '2099-01-01T00:00:00.000Z',
};

/// Sahte HTTP — istekleri kaydeder, sıradaki yanıtı döner.
class Net {
  final List<http.Response Function()> responses = [];
  final List<http.Request> calls = [];

  http.Client get client => MockClient((req) async {
        calls.add(req);
        if (responses.isEmpty) throw Exception('ağ yok');
        return responses.removeAt(0)();
      });
}

http.Response ok(Object body) =>
    http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json'});
http.Response fail(int status) => http.Response('{}', status);

const config = VeribenimConfig(
  appIdentifier: 'com.ornek.uygulama',
  platform: 'android',
  apiUrl: 'https://api.test',
);

Veribenim make(Net net, {VeribenimStorage? storage}) => Veribenim(
      config,
      storage: storage ?? MemoryStorage(),
      client: VeribenimApiClient(config, httpClient: net.client),
    );

void main() {
  group('imzalama', () {
    test('sunucu, iOS, Android ve RN ile aynı imzayı üretir', () {
      // Beklenen değer PHP'den alındı — uydurulmuş sabit değil:
      //   php -r 'echo hash_hmac("sha256",
      //     "dev-token.1700000000." . json_encode(["action"=>"accept_all"]), "s3cr3t");'
      final sig = RequestSigner.signature(
        deviceToken: 'dev-token',
        secret: 's3cr3t',
        timestampSeconds: 1700000000,
        body: '{"action":"accept_all"}',
      );

      expect(sig, '78ae089b104fd31c6509393ffd15e1b9c4875b43877de1a69bcf55399bbe9ff7');
    });

    test('gövde değişince imza değişir', () {
      String sign(String body) => RequestSigner.signature(
            deviceToken: 'd', secret: 's', timestampSeconds: 1, body: body,
          );

      expect(sign('a'), isNot(sign('b')));
    });
  });

  group('rıza modeli', () {
    test('zorunlu kategori kapatılamaz', () {
      expect(ConsentPreferences.denied[ConsentCategory.strictlyNecessary], isTrue);
      expect(ConsentPreferences.denied.toPayload()['strictly_necessary'], isTrue);
    });

    test('payload gidip geri gelir', () {
      const prefs = ConsentPreferences(functional: true, marketing: true);
      expect(ConsentPreferences.fromPayload(prefs.toPayload()), prefs);
    });
  });

  group('rıza akışı', () {
    test('karar verilmeden önce rıza gerekir', () async {
      final vb = make(Net());
      await vb.init();
      expect(vb.needsConsent(), isTrue);
    });

    test('kabul kalıcı olur ve kategorileri açar', () async {
      final net = Net()..responses.addAll([() => ok(_handshake), () => ok({})]);
      final storage = MemoryStorage();
      final vb = make(net, storage: storage);
      await vb.init();

      await vb.acceptAll();

      expect(vb.needsConsent(), isFalse);
      expect(vb.isAllowed(ConsentCategory.analytics), isTrue);
      expect(await storage.read('veribenim.consent.queue'), '[]');
    });

    /// Ağ yokken karar KAYBOLMAMALI — rıza ispatı veri sorumlusundadır.
    test('ağ hatası kararı düşürmez, kuyruğa alır', () async {
      final storage = MemoryStorage();
      final vb = make(Net(), storage: storage);
      await vb.init();

      await vb.acceptAll();

      expect(vb.needsConsent(), isFalse);
      final queue = jsonDecode((await storage.read('veribenim.consent.queue'))!) as List;
      expect(queue, hasLength(1));
    });

    test('ağ dönünce kuyruk boşalır', () async {
      final net = Net();
      final storage = MemoryStorage();
      final vb = make(net, storage: storage);
      await vb.init();

      await vb.acceptAll();
      expect(jsonDecode((await storage.read('veribenim.consent.queue'))!), hasLength(1));

      net.responses.addAll([() => ok(_handshake), () => ok({})]);
      await vb.flush();

      expect(jsonDecode((await storage.read('veribenim.consent.queue'))!), isEmpty);
    });

    /// 403 = oturum düştü veya modül kapandı. Oturum atılır, kayıt korunur.
    test('403 oturumu atar ama rızayı silmez', () async {
      final net = Net()..responses.addAll([() => ok(_handshake), () => fail(403)]);
      final storage = MemoryStorage();
      final vb = make(net, storage: storage);
      await vb.init();

      await vb.acceptAll();

      expect(await storage.read('veribenim.consent.session'), isNull);
      expect(jsonDecode((await storage.read('veribenim.consent.queue'))!), hasLength(1));
      expect(vb.needsConsent(), isFalse);
    });

    test('rıza kaydı imzalı gider, el sıkışma imzasız', () async {
      final net = Net()..responses.addAll([() => ok(_handshake), () => ok({})]);
      final vb = make(net);
      await vb.init();

      await vb.acceptAll();

      final handshake = net.calls.first;
      expect(handshake.url.path, '/api/app/session');
      expect(handshake.headers[RequestSigner.signatureHeader], isNull);

      final consent = net.calls.last;
      expect(consent.url.path, '/api/v/env-token/c');
      expect(
        consent.headers[RequestSigner.signatureHeader],
        RequestSigner.signature(
          deviceToken: 'dev-token',
          secret: 's3cr3t',
          timestampSeconds: int.parse(consent.headers[RequestSigner.timestampHeader]!),
          body: consent.body,
        ),
      );
    });

    test('beyanı mobil kapsamla ister', () async {
      final net = Net()
        ..responses.addAll([
          () => ok(_handshake),
          () => ok({'status': true, 'categories': <dynamic>[], 'platform': 'mobile'}),
        ]);
      final vb = make(net);
      await vb.init();

      await vb.fetchDisclosure();

      expect(net.calls[1].url.queryParameters['platform'], 'mobile');
    });

    test('uygulama yeniden açılınca karar diskten okunur', () async {
      final net = Net()..responses.addAll([() => ok(_handshake), () => ok({})]);
      final storage = MemoryStorage();

      final first = make(net, storage: storage);
      await first.init();
      await first.acceptAll();

      // Aynı depo, yeni örnek — uygulamanın yeniden açılışı.
      final second = make(Net(), storage: storage);
      await second.init();

      expect(second.needsConsent(), isFalse);
      expect(second.isAllowed(ConsentCategory.marketing), isTrue);
    });

    test('bozuk kayıt uygulamayı kilitlemez', () async {
      final storage = MemoryStorage();
      await storage.write('veribenim.consent.record', '{bozuk json');

      final vb = make(Net(), storage: storage);
      await vb.init();

      expect(vb.needsConsent(), isTrue);
    });

    test('ATT yalnızca iOS ve pazarlama rızasıyla sorulur', () async {
      const iosConfig = VeribenimConfig(
        appIdentifier: 'com.ornek.uygulama', platform: 'ios', apiUrl: 'https://api.test',
      );
      final net = Net()..responses.addAll([() => ok(_handshake), () => ok({})]);

      final ios = Veribenim(iosConfig,
          storage: MemoryStorage(),
          client: VeribenimApiClient(iosConfig, httpClient: net.client));
      await ios.init();

      await ios.save(const ConsentPreferences(analytics: true));
      expect(ios.shouldRequestTracking, isFalse);

      net.responses.add(() => ok({}));
      await ios.acceptAll();
      expect(ios.shouldRequestTracking, isTrue);
    });

    test('WebView script\'i bundle\'ın beklediği globali yazar', () async {
      final net = Net()..responses.addAll([() => ok(_handshake), () => ok({})]);
      final vb = make(net);
      await vb.init();
      await vb.acceptAll();

      final script = vb.webViewConsentScript();

      expect(script, startsWith('window.__VERIBENIM_INITIAL_CONSENT__ = JSON.parse('));
      expect(script, endsWith('true;'));

      // Veri iki kez kodlanmış: JS dizgesi → JSON. İkisini de çözüp bak.
      final literal = script.substring(
        script.indexOf('JSON.parse(') + 'JSON.parse('.length,
        script.lastIndexOf('); true;'),
      );
      final data = jsonDecode(jsonDecode(literal) as String) as Map<String, dynamic>;
      expect(data['categories'], {'functional': true, 'analytics': true, 'marketing': true});
      expect(data['sessionId'], isA<String>());
      // Zorunlu kategori gönderilmez — bundle onu zaten açık sayar.
      expect(script, isNot(contains('strictly_necessary')));
    });
  });
}
