import 'package:flutter_test/flutter_test.dart';
import 'package:qsl_manager_mobile/utils/qsl_qr_parser.dart';

void main() {
  group('extractQslIdFromQrPayload', () {
    test('keeps a legacy plain-text QSL number unchanged', () {
      expect(extractQslIdFromQrPayload('  27000001TC0123456789ABCDEF  '), '27000001TC0123456789ABCDEF');
    });

    test('extracts the QSL number from the printed lookup URL', () {
      expect(
        extractQslIdFromQrPayload('https://qsl.example.com/?q=27000001TC0123456789ABCDEF'),
        '27000001TC0123456789ABCDEF',
      );
    });

    test('decodes percent-encoded identifiers and ignores other query values', () {
      expect(
        extractQslIdFromQrPayload('https://qsl.example.com/lookup?lang=zh&q=QSL%2B27000001TC'),
        'QSL+27000001TC',
      );
    });

    test('accepts the qsl_id parameter in custom lookup URLs', () {
      expect(extractQslIdFromQrPayload('https://qsl.example.com/?qsl_id=27000001RC0123456789ABCDEF'), '27000001RC0123456789ABCDEF');
    });

    test('rejects lookup URLs without a QSL number parameter', () {
      expect(extractQslIdFromQrPayload('https://qsl.example.com/card/123'), isNull);
      expect(extractQslIdFromQrPayload('https://qsl.example.com/?lang=zh'), isNull);
    });

    test('rejects empty payloads and accepts relative query links', () {
      expect(extractQslIdFromQrPayload('  '), isNull);
      expect(extractQslIdFromQrPayload('/?q=27000001RC0123456789ABCDEF'), '27000001RC0123456789ABCDEF');
    });
  });
}
