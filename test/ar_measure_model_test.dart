import 'package:flutter_test/flutter_test.dart';
import 'package:universal_ruler/ar_measure_model.dart';
import 'package:universal_ruler/ruler_painter.dart';

void main() {
  group('ArPoint', () {
    test('两点距离：3-4-5 直角三角形', () {
      const a = ArPoint(0, 0, 0);
      const b = ArPoint(3, 4, 0);
      expect(a.distanceTo(b), closeTo(5.0, 1e-9));
    });

    test('中点', () {
      const a = ArPoint(0, 0, 0);
      const b = ArPoint(2, 4, 6);
      final mid = a.midpoint(b);
      expect((mid.x, mid.y, mid.z), (1.0, 2.0, 3.0));
    });
  });

  group('formatArDistance', () {
    test('厘米一位小数', () {
      expect(formatArDistance(0.1234, RulerUnit.cm), '12.3 厘米');
      expect(formatArDistance(1.5, RulerUnit.cm), '150.0 厘米');
    });

    test('英寸两位小数', () {
      // 0.254 米 = 10 英寸
      expect(formatArDistance(0.254, RulerUnit.inch), '10.00 英寸');
    });
  });

  group('selectBestHitIndex', () {
    test('平面优先于特征点', () {
      expect(
        selectBestHitIndex(['featurePoint', 'estimatedHorizontalPlane']),
        1,
      );
      expect(
        selectBestHitIndex(['featurePoint', 'existingPlaneUsingExtent']),
        1,
      );
    });

    test('没有可用结果返回 -1', () {
      expect(selectBestHitIndex(['unknown']), -1);
      expect(selectBestHitIndex([]), -1);
    });
  });

  group('snapCenterHit', () {
    const plane = HitCandidate(
      type: 'existingPlaneUsingExtent',
      position: ArPoint(0, 0, -1),
    );

    test('特征点在 5 厘米内：吸附到最近的特征点', () {
      final result = snapCenterHit([
        plane,
        const HitCandidate(
          type: 'featurePoint',
          position: ArPoint(0.03, 0, -1),
        ),
        const HitCandidate(
          type: 'featurePoint',
          position: ArPoint(0.01, 0, -1),
        ),
      ]);
      expect(result, isNotNull);
      expect(result!.snapped, isTrue);
      expect((result.position.x, result.position.y, result.position.z),
          (0.01, 0.0, -1.0));
    });

    test('特征点超出 5 厘米：不吸附，落点不变', () {
      final result = snapCenterHit([
        plane,
        const HitCandidate(
          type: 'featurePoint',
          position: ArPoint(0.2, 0, -1),
        ),
      ]);
      expect(result, isNotNull);
      expect(result!.snapped, isFalse);
      expect((result.position.x, result.position.y, result.position.z),
          (0.0, 0.0, -1.0));
    });

    test('没有特征点：不吸附', () {
      final result = snapCenterHit([plane]);
      expect(result, isNotNull);
      expect(result!.snapped, isFalse);
      expect(result.position, plane.position);
    });

    test('射线什么都没打到：返回 null', () {
      expect(snapCenterHit([]), isNull);
      expect(snapCenterHit([const HitCandidate(type: 'unknown', position: ArPoint(0, 0, 0))]), isNull);
    });

    test('没有平面命中：退而用射线最近的特征点，算已贴在角点上', () {
      final result = snapCenterHit([
        const HitCandidate(
          type: 'featurePoint',
          position: ArPoint(0.1, 0.2, -0.8),
        ),
      ]);
      expect(result, isNotNull);
      expect(result!.snapped, isTrue);
      expect((result.position.x, result.position.y, result.position.z),
          (0.1, 0.2, -0.8));
    });

    test('基准是平面命中点，吸附按与平面点的距离算', () {
      // 特征点离平面点 4 厘米、离另一个特征点更近也不影响基准。
      final result = snapCenterHit([
        const HitCandidate(
          type: 'featurePoint',
          position: ArPoint(1, 1, -1),
        ),
        plane,
        const HitCandidate(
          type: 'featurePoint',
          position: ArPoint(0.04, 0, -1),
        ),
      ]);
      expect(result, isNotNull);
      expect(result!.snapped, isTrue);
      expect(result.position.x, closeTo(0.04, 1e-9));
    });
  });

  group('ArMeasurement', () {
    test('加点、段、总长', () {
      final m = ArMeasurement();
      m.addPoint(const ArPoint(0, 0, 0));
      expect(m.segments, isEmpty);
      expect(m.totalMeters, 0.0);
      m.addPoint(const ArPoint(0.3, 0, 0));
      expect(m.segments.length, 1);
      expect(m.lastSegmentMeters, closeTo(0.3, 1e-9));
      m.addPoint(const ArPoint(0.3, 0.4, 0));
      expect(m.segments.length, 2);
      expect(m.totalMeters, closeTo(0.7, 1e-9));
    });

    test('撤销去掉最后一段', () {
      final m = ArMeasurement();
      m.addPoint(const ArPoint(0, 0, 0));
      m.addPoint(const ArPoint(0.3, 0, 0));
      m.addPoint(const ArPoint(0.3, 0.4, 0));
      m.undo();
      expect(m.points.length, 2);
      expect(m.segments.length, 1);
      expect(m.totalMeters, closeTo(0.3, 1e-9));
    });

    test('清除后为空', () {
      final m = ArMeasurement();
      m.addPoint(const ArPoint(0, 0, 0));
      m.addPoint(const ArPoint(1, 0, 0));
      m.clear();
      expect(m.points, isEmpty);
      expect(m.segments, isEmpty);
      expect(m.totalMeters, 0.0);
      expect(m.lastSegmentMeters, isNull);
    });

    test('空测量时撤销和清除不报错', () {
      final m = ArMeasurement();
      m.undo();
      m.clear();
      expect(m.points, isEmpty);
    });
  });
}
