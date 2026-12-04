import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onexray/service/advanced/xray/geodata/progress.dart';

void main() {
  Duration ms(int value) => Duration(milliseconds: value);

  test('throttled download reports keep first and final samples', () {
    final meter = GeoDataTransferMeter();
    expect(meter.add(ms(0), 0, total: 400), isTrue);
    expect(meter.add(ms(100), 100, total: 400), isFalse);
    expect(meter.add(ms(250), 200, total: 400), isTrue);
    expect(meter.add(ms(300), 300, total: 400), isFalse);
    expect(meter.add(ms(320), 400, total: 400), isTrue);
    expect(meter.flush(), isFalse);

    final unknown = GeoDataTransferMeter();
    expect(unknown.add(ms(0), 10), isTrue);
    expect(unknown.add(ms(10), 20), isFalse);
    expect(unknown.flush(), isTrue);
    expect(unknown.flush(), isFalse);
  });

  test('a newly known download size is reported immediately', () {
    final meter = GeoDataTransferMeter();
    expect(meter.add(ms(0), 0), isTrue);
    expect(meter.add(ms(5), 0, total: 400), isTrue);
    expect(meter.add(ms(10), 10, total: 400), isFalse);
    expect(meter.add(ms(20), 20, total: 800), isTrue);
    expect(meter.add(ms(30), 30, total: 800), isFalse);
  });

  test('speed follows the recent window instead of the whole download', () {
    final meter = GeoDataTransferMeter();
    meter.add(ms(0), 0);
    expect(meter.bytesPerSecond, isNull);
    for (var step = 1; step <= 6; step++) {
      meter.add(ms(step * 500), step * 100);
    }
    expect(meter.bytesPerSecond, closeTo(200, 0.001));
    for (var step = 1; step <= 4; step++) {
      meter.add(ms(3000 + step * 500), 600 + step * 5000);
    }
    expect(meter.bytesPerSecond, closeTo(10000, 0.001));
  });

  test('speed expires after an idle period and returns with new bytes', () {
    fakeAsync((async) {
      var idleReports = 0;
      final meter = GeoDataTransferMeter(onIdle: () => idleReports++);
      for (var step = 0; step <= 2; step++) {
        meter.add(ms(step * 500), step * 100);
      }
      expect(meter.bytesPerSecond, closeTo(200, 0.001));
      async.elapse(ms(2999));
      expect(meter.bytesPerSecond, closeTo(200, 0.001));
      expect(idleReports, 0);
      async.elapse(ms(1));
      expect(meter.bytesPerSecond, isNull);
      expect(idleReports, 1);

      expect(meter.add(ms(4000), 500), isTrue);
      expect(meter.bytesPerSecond, closeTo(100, 0.001));
      expect(meter.add(ms(4100), 600), isFalse);
      async.elapse(ms(3000));
      expect(meter.bytesPerSecond, isNull);
      expect(idleReports, 2);
      expect(meter.flush(), isFalse);

      meter.add(ms(7500), 700);
      meter.close();
      async.elapse(ms(3000));
      expect(meter.bytesPerSecond, isNotNull);
      expect(idleReports, 2);
    });
  });
}
