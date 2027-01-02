import 'package:flutter_test/flutter_test.dart';
import 'package:qsl_manager_mobile/utils/utc_time.dart';

void main() {
  test('four-digit UTC time is HHmm with zero seconds', () {
    expect(normalizeUtcTime('1234'), '123400');
    expect(normalizeUtcTime('0000'), '000000');
    expect(isValidUtcTime('2359'), isTrue);
  });

  test('six-digit UTC time is preserved and validated', () {
    expect(normalizeUtcTime('123456'), '123456');
    expect(isValidUtcTime('123456'), isTrue);
    expect(isValidUtcTime('246000'), isFalse);
    expect(isValidUtcTime('126060'), isFalse);
  });
}
