# QR lookup URL parsing update

The mobile app now parses lookup URLs embedded in QR labels and submits only the QSL number. The canonical web-generated format is `/?q=<QSL-ID>`. Legacy plain-text QSL QR payloads remain supported. URLs without a recognized `q`, `qsl_id`, or `qslid` parameter are rejected with a clear message rather than being submitted as a card ID.

The shared parser is covered by `test/qsl_qr_parser_test.dart`.

Run `flutter analyze` and `flutter test` in a Flutter-equipped environment after applying this update.
