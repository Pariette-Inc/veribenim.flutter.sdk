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

Konsolda uygulamanızı **mobil site** olarak ekleyin ve bundle id / package
name'i girin. SDK'daki `appIdentifier` bununla birebir aynı olmalı — el
sıkışma bu eşleşmeye dayanır.

## Kullanım

```dart
final vb = Veribenim(
  const VeribenimConfig(appIdentifier: 'com.sirket.uygulama', platform: 'android'),
  storage: SharedPreferencesStorage(),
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

## Test

```bash
flutter test
```
