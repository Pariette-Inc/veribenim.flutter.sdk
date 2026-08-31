import 'dart:convert';
import 'package:crypto/crypto.dart';

import 'consent.dart';

/// İstek imzalayıcı.
///
/// Sunucu karşılığı: `AppDeviceSession::verifySignature`
/// (veribenim.api/app/Models/AppDeviceSession.php).
/// Kardeşleri: `VeribenimKit.RequestSigner` (Swift), `RequestSigner` (Kotlin),
/// `signatureHeaders` (React Native).
///
/// İmzalanan dize: `"{deviceToken}.{timestamp}.{ham gövde}"`
///   • timestamp → replay penceresi (sunucu ±5 dk kabul eder)
///   • gövde     → imza başka bir gövdeye yapıştırılamasın diye
///
/// Bu beş uygulama ayrışırsa native isteklerin tamamı 403 döner; her birinde
/// aynı çapraz dil test vektörü sabitlenmiştir.
class RequestSigner {
  static const appHeader = 'X-VB-App';
  static const timestampHeader = 'X-VB-Timestamp';
  static const signatureHeader = 'X-VB-Signature';

  static String signature({
    required String deviceToken,
    required String secret,
    required int timestampSeconds,
    required String body,
  }) {
    final payload = '$deviceToken.$timestampSeconds.$body';
    final mac = Hmac(sha256, utf8.encode(secret));
    return mac.convert(utf8.encode(payload)).toString();
  }

  static Map<String, String> headers(
    DeviceSession session,
    String body, [
    DateTime? now,
  ]) {
    final ts = (now ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000;

    return {
      appHeader: session.deviceToken,
      timestampHeader: '$ts',
      signatureHeader: signature(
        deviceToken: session.deviceToken,
        secret: session.secret,
        timestampSeconds: ts,
        body: body,
      ),
    };
  }
}
