/// Veribenim — KVKK & GDPR rıza yönetimi (Flutter).
///
/// Web SDK'ları mobilde çalışmaz: tarayıcı `fetch`'i `Origin` başlığı gönderir,
/// native uygulama göndermez ve web uçları o başlığı zorunlu tutar. Bu paket
/// native kanalı (imzalı istek) kullanır.
library veribenim;

export 'src/client.dart'
    show
        VeribenimConfig,
        VeribenimApiClient,
        VeribenimException,
        DisclosureResponse,
        ConsentCategoryInfo,
        TrackerInfo,
        defaultApiUrl,
        defaultUserAgent,
        sdkVersion;
export 'src/consent.dart';
export 'src/prefs_storage.dart' show SharedPreferencesStorage;
export 'src/signing.dart' show RequestSigner;
export 'src/storage.dart' show VeribenimStorage, MemoryStorage, ConsentStore;
export 'src/veribenim.dart' show Veribenim;
