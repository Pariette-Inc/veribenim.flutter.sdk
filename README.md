# veribenim (Flutter)

KVKK & GDPR rıza yönetimi — Flutter (iOS & Android) uygulamaları için.

> Web SDK'ları mobilde çalışmaz. Tarayıcı `Origin` başlığı gönderir, native
> uygulama göndermez ve web uçları o başlığı zorunlu tutar — istekler 403 döner.
> Bu paket native kanalı (imzalı istek) kullanır.

**Platform kanalı yok.** Saf Dart: `http` + `crypto` + `shared_preferences`.
Native köprü yazmak, Flutter'ın her sürümünde bakım yükü doğururdu.

## Kurulum

```yaml
dependencies:
  veribenim: ^1.0.0
```

## Konsol kurulumu

Ürününüzün (sitenizin) konsolunda **Uygulamalar** ekranından iOS ve/veya Android
sürümünü ekleyin (`mobile_consent` modülü gerekir; ürün başına bir kez satılır,
iki platformu da kapsar). SDK'daki `appIdentifier` konsolda girilen bundle id /
package name ile **birebir** aynı olmalı — el sıkışma kimlik + platform çiftiyle
eşleşir. Aynı kimlik iOS ve Android için ayrı iki kayıt olarak eklenir.

## Kullanım

```dart
final vb = Veribenim(
  VeribenimConfig(
    appIdentifier: 'com.sirket.uygulama',
    platform: Platform.isIOS ? 'ios' : 'android',
    appVersion: packageInfo.version, // isteğe bağlı
    // apiUrl: 'https://live.veribenim.com' (varsayılan; staging / proxy için değiştirin)
  ),
  // storage verilmezse SharedPreferencesStorage kullanılır.
);

await vb.init();

if (vb.needsConsent()) {
  // Rıza ekranınızı gösterin. Kategori metinleri sunucudan:
  final disclosure = await vb.fetchDisclosure();
}

await vb.acceptAll();

if (vb.isAllowed(ConsentCategory.analytics)) {
  await FirebaseAnalytics.instance.setAnalyticsCollectionEnabled(true);
}
```

### Google Consent Mode v2

```dart
vb.changes.listen((prefs) async {
  await FirebaseAnalytics.instance.setConsent(
    analyticsStorageConsentGranted: prefs.analytics,
    adStorageConsentGranted: prefs.marketing,
    adUserDataConsentGranted: prefs.marketing,
    adPersonalizationSignalsConsentGranted: prefs.marketing,
  );
});
```

### iOS — ATT sırası

Apple, ATT prompt'undan önce kendi izin ekranınızı göstermenize izin verir ama
ATT'yi **atlamanıza** izin vermez.

```dart
await vb.acceptAll();
if (vb.shouldRequestTracking) {
  await AppTrackingTransparency.requestTrackingAuthorization();
}
```

Ters sıra App Store reddi sebebidir. SDK ATT'yi kendisi çağırmaz.

### Hibrit — uygulama içi WebView

Native ekranda rıza alındıysa WebView'daki web bannerı aynı soruyu ikinci kez
sormamalı:

```dart
controller.addJavaScriptChannel(...);
await controller.runJavaScript(vb.webViewConsentScript());  // sayfa yüklenmeden ÖNCE
```

## Tasarım notları

- **Önce diske, sonra ağa.** Ağ hatasında ziyaretçinin kararı kaybolmaz.
- **Offline kuyruk.** Rıza ispatı (KVKK Md.3) veri sorumlusundadır.
- **İmzalı istekler.** HMAC-SHA256; imza gövdeyi ve zaman damgasını kapsar.
  Sunucu, iOS, Android ve React Native ile aynı algoritma — hepsinde aynı
  çapraz dil test vektörü sabitlenmiştir.
- **`strictlyNecessary` kapatılamaz.**

## Sunucu sözleşmesi

Dört mobil SDK (Swift, Kotlin, Flutter, React Native) aynı sözleşmeyi uygular;
kaynak `veribenim.api` (`AppSessionController`, `ConsentController::log`,
`EnvironmentOriginCheck`, `PreferenceCenterController::show`).

| Adım | İstek | Not |
|---|---|---|
| El sıkışma | `POST /api/app/session` `{app_identifier, platform, app_version?, os_version?}` | İmzasız. Yanıt `{token, device_token, secret, expires_at}`; 30 gün geçerli. 404 = bilinmeyen uygulama **veya** `mobile_consent` modülü kapalı (sunucu bilerek ayırmaz). |
| Rıza kaydı | `POST /api/v/{token}/c` `{action, consents, session_id, user_agent}` | `X-VB-App`, `X-VB-Timestamp` (saniye), `X-VB-Signature` = HMAC-SHA256(`secret`, `"{device_token}.{timestamp}.{ham gövde}"`). Sunucu ±300 sn kabul eder. `Origin`/`Referer` gönderilmez. |
| Tercih okuma | `GET /api/preferences/{token}?platform=mobile&session_id=…` | İmzasız. Kategoriler, mobil kapsamlı izleyiciler, `current_consents`. |

- `platform` rıza gövdesinde **gönderilmez**: sunucu damgayı imzalı cihaz oturumundan okur.
- `user_agent` **şarttır**: sunucu boş değeri bot sayar ve kayıt raporlardan düşer.
  Varsayılan `VeribenimSDK/<sürüm> (<platform> <os>; <dil>)`; yapılandırmadan değiştirilebilir.
- Hata işleme (çevrimdışı kuyruk):
  - 403 / 404 → cihaz oturumu atılır, **bir kez** yeniden el sıkışılır ve aynı kayıt
    yeniden denenir (oturum iptali, süre dolumu, ürün devri).
  - 400 / 422 → kalıcı ret; kayıt atılır, kuyruğu tıkamaz.
  - 402 (kota dolu), 429, 5xx, ağ hatası → kayıt kuyrukta kalır, **sıra korunur**
    (ilk kayıt gidemezse sonrakiler gönderilmez).
- Aynı anda tek kuyruk boşaltma çalışır; boşaltma sürerken verilen karar kaybolmaz.

## Test

```bash
flutter test
```
