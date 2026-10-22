import 'package:flutter_test/flutter_test.dart';
import 'package:finanzen/updater.dart';

void main() {
  test('Versionsvergleich', () {
    expect(compareVersions('1.10.2', '1.9.9'), greaterThan(0));
    expect(compareVersions('v1.11.0', '1.10.2'), greaterThan(0));
    expect(compareVersions('1.10.2', '1.10.2'), 0);
    expect(compareVersions('1.10.2+18', '1.10.2'), 0);
    expect(compareVersions('1.2', '1.10.0'), lessThan(0));
  });
}
