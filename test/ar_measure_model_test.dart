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

  group('ArMeasurement：两点成一段', () {
    test('放一个点是待定点，不成段', () {
      final m = ArMeasurement();
      expect(m.addPoint(const ArPoint(0, 0, 0)), isNull);
      expect(m.completedSegments, isEmpty);
      expect(m.hasPendingPoint, isTrue);
      expect(m.totalMeters, 0.0);
      expect(m.lastSegmentMeters, isNull);
    });

    test('放两个点成一段，第三个点开新段，上一条还在', () {
      final m = ArMeasurement();
      m.addPoint(const ArPoint(0, 0, 0));
      final seg1 = m.addPoint(const ArPoint(0.3, 0, 0));
      expect(seg1, isNotNull);
      expect(seg1!.meters, closeTo(0.3, 1e-9));
      expect(m.completedSegments.length, 1);
      expect(m.hasPendingPoint, isFalse);
      m.addPoint(const ArPoint(0.3, 0.4, 0));
      expect(m.completedSegments.length, 1);
      expect(m.hasPendingPoint, isTrue);
      expect(m.totalMeters, closeTo(0.3, 1e-9));
      final seg2 = m.addPoint(const ArPoint(0.7, 0.4, 0));
      expect(seg2, isNotNull);
      expect(m.completedSegments.length, 2);
      expect(m.totalMeters, closeTo(0.7, 1e-9));
      expect(m.lastSegmentMeters, closeTo(0.4, 1e-9));
    });

    test('线段编号递增', () {
      final m = ArMeasurement();
      m.addPoint(const ArPoint(0, 0, 0));
      final seg1 = m.addPoint(const ArPoint(0.3, 0, 0))!;
      m.addPoint(const ArPoint(0.3, 0.4, 0));
      final seg2 = m.addPoint(const ArPoint(0.7, 0.4, 0))!;
      expect(seg2.id, greaterThan(seg1.id));
    });

    test('撤销只撤还没成段的点，已完成的段不动', () {
      final m = ArMeasurement();
      m.addPoint(const ArPoint(0, 0, 0));
      m.addPoint(const ArPoint(0.3, 0, 0));
      m.addPoint(const ArPoint(0.3, 0.4, 0));
      m.undo();
      expect(m.hasPendingPoint, isFalse);
      expect(m.completedSegments.length, 1);
      expect(m.totalMeters, closeTo(0.3, 1e-9));
      m.undo(); // 没有待定点，什么都不做
      expect(m.completedSegments.length, 1);
      expect(m.totalMeters, closeTo(0.3, 1e-9));
    });

    test('橡皮擦删整条线段，其他不动', () {
      final m = ArMeasurement();
      m.addPoint(const ArPoint(0, 0, 0));
      final seg1 = m.addPoint(const ArPoint(0.3, 0, 0))!;
      m.addPoint(const ArPoint(0.3, 0.4, 0));
      m.addPoint(const ArPoint(0.7, 0.4, 0));
      expect(m.completedSegments.length, 2);
      m.removeSegment(seg1.id);
      expect(m.completedSegments.length, 1);
      expect(m.totalMeters, closeTo(0.4, 1e-9));
      m.removeSegment(999); // 不存在的编号不报错
      expect(m.completedSegments.length, 1);
    });

    test('清除后全空', () {
      final m = ArMeasurement();
      m.addPoint(const ArPoint(0, 0, 0));
      m.addPoint(const ArPoint(1, 0, 0));
      m.addPoint(const ArPoint(1, 1, 0));
      m.clear();
      expect(m.isEmpty, isTrue);
      expect(m.completedSegments, isEmpty);
      expect(m.hasPendingPoint, isFalse);
      expect(m.totalMeters, 0.0);
      expect(m.lastSegmentMeters, isNull);
    });

    test('空测量时撤销和清除不报错', () {
      final m = ArMeasurement();
      m.undo();
      m.clear();
      expect(m.isEmpty, isTrue);
    });
  });

  group('findEndpointSnapTarget：端点靠拢', () {
    const existing = [
      ArPoint(0, 0, 0),
      ArPoint(1, 0, 0),
    ];

    test('3 厘米内靠到最近的端点', () {
      final target =
          findEndpointSnapTarget(const ArPoint(0.02, 0, 0), existing);
      expect(target, isNotNull);
      expect((target!.x, target.y, target.z), (0.0, 0.0, 0.0));
    });

    test('超出 3 厘米不靠', () {
      expect(findEndpointSnapTarget(const ArPoint(0.05, 0, 0), existing),
          isNull);
    });

    test('多个端点取最近的', () {
      final target =
          findEndpointSnapTarget(const ArPoint(0.98, 0, 0), existing);
      expect(target, isNotNull);
      expect(target!.x, closeTo(1.0, 1e-9));
    });

    test('没有候选端点返回 null', () {
      expect(findEndpointSnapTarget(const ArPoint(0, 0, 0), []), isNull);
    });
  });

  group('recognizeShapes：矩形 / 平行四边形自动补齐', () {
    ArSegment seg(double x1, double y1, double x2, double y2, int id) =>
        ArSegment(
          from: ArPoint(x1, y1, 0),
          to: ArPoint(x2, y2, 0),
          id: id,
        );

    test('L 形直角：补成矩形，补两条边', () {
      final shapes = recognizeShapes([
        seg(0, 0, 2, 0, 1),
        seg(0, 0, 0, 1, 2),
      ]);
      expect(shapes.length, 1);
      final shape = shapes.first;
      expect(shape.kind, 'rectangle');
      expect(shape.areaSquareMeters, closeTo(2.0, 1e-9));
      expect(shape.missingEdges.length, 2);
      expect(shape.sourceSegmentIds, [1, 2]);
      // 第四个角点 (2, 1) 在角点里。
      expect(
        shape.corners.any((p) =>
            (p.x - 2).abs() < 1e-9 && (p.y - 1).abs() < 1e-9),
        isTrue,
      );
    });

    test('L 形斜角：补成平行四边形', () {
      final shapes = recognizeShapes([
        seg(0, 0, 2, 0, 1),
        seg(0, 0, 1, 1, 2),
      ]);
      expect(shapes.length, 1);
      final shape = shapes.first;
      expect(shape.kind, 'parallelogram');
      expect(shape.areaSquareMeters, closeTo(2.0, 1e-9));
      expect(
        shape.corners.any((p) =>
            (p.x - 3).abs() < 1e-9 && (p.y - 1).abs() < 1e-9),
        isTrue,
      );
    });

    test('U 形三条边：只补最后一条边', () {
      final shapes = recognizeShapes([
        seg(0, 0, 2, 0, 1),
        seg(2, 0, 2, 1, 2),
        seg(2, 1, 0, 1, 3),
      ]);
      expect(shapes.length, 1);
      final shape = shapes.first;
      expect(shape.kind, 'rectangle');
      expect(shape.areaSquareMeters, closeTo(2.0, 1e-9));
      expect(shape.missingEdges.length, 1);
      final edge = shape.missingEdges.first;
      expect(
        (edge.from.x - 0).abs() < 1e-9 && (edge.from.y - 1).abs() < 1e-9,
        isTrue,
      );
      expect(
        (edge.to.x - 0).abs() < 1e-9 && (edge.to.y - 0).abs() < 1e-9,
        isTrue,
      );
    });

    test('散线不认：两条互不相接的平行线', () {
      expect(
        recognizeShapes([
          seg(0, 0, 2, 0, 1),
          seg(0, 2, 2, 2, 2),
        ]),
        isEmpty,
      );
    });

    test('夹角太小不认', () {
      expect(
        recognizeShapes([
          seg(0, 0, 2, 0, 1),
          seg(0, 0, 2, 0.5, 2),
        ]),
        isEmpty,
      );
    });

    test('一条线不认', () {
      expect(recognizeShapes([seg(0, 0, 2, 0, 1)]), isEmpty);
    });

    test('四条边量满了不认，没什么可补', () {
      expect(
        recognizeShapes([
          seg(0, 0, 2, 0, 1),
          seg(2, 0, 2, 1, 2),
          seg(2, 1, 0, 1, 3),
          seg(0, 1, 0, 0, 4),
        ]),
        isEmpty,
      );
    });

    test('接近共线的折线不认', () {
      expect(
        recognizeShapes([
          seg(0, 0, 2, 0, 1),
          seg(2, 0, 2.2, 0.05, 2),
          seg(2.2, 0.05, 2.4, 0.08, 3),
        ]),
        isEmpty,
      );
    });

    test('边太短不认', () {
      expect(
        recognizeShapes([
          seg(0, 0, 0.03, 0, 1),
          seg(0, 0, 0, 1, 2),
        ]),
        isEmpty,
      );
    });
  });

  group('formatArArea', () {
    test('1 平方米 = 10000.0 平方厘米', () {
      expect(formatArArea(1.0, RulerUnit.cm), '10000.0 平方厘米');
    });

    test('0.5 平方米 = 775.00 平方英寸', () {
      expect(formatArArea(0.5, RulerUnit.inch), '775.00 平方英寸');
    });
  });

  group('findSegmentNear：橡皮擦选段', () {
    ArMeasurement twoSegments() {
      final m = ArMeasurement();
      m.addPoint(const ArPoint(0, 0, 0));
      m.addPoint(const ArPoint(1, 0, 0));
      m.addPoint(const ArPoint(1, 0, 0));
      m.addPoint(const ArPoint(1, 1, 0));
      return m;
    }

    test('点在线段中点附近 10 厘米内：选中它', () {
      final m = twoSegments();
      final found = m.findSegmentNear(const ArPoint(0.5, 0.05, 0));
      expect(found, isNotNull);
      expect(found!.meters, closeTo(1.0, 1e-9));
    });

    test('点离线段超过 10 厘米：不选中', () {
      final m = twoSegments();
      expect(m.findSegmentNear(const ArPoint(0.5, 0.5, 0)), isNull);
    });

    test('点在线段延长线外、但离端点近：选中（按端点算）', () {
      final m = twoSegments();
      final found = m.findSegmentNear(const ArPoint(-0.05, 0, 0));
      expect(found, isNotNull);
    });

    test('两条线段取最近的一条', () {
      final m = twoSegments();
      final found = m.findSegmentNear(const ArPoint(1.0, 0.5, 0.05));
      expect(found, isNotNull);
      expect((found!.from.x, found.from.y), (1.0, 0.0));
    });

    test('没有线段返回 null', () {
      final m = ArMeasurement();
      expect(m.findSegmentNear(const ArPoint(0, 0, 0)), isNull);
    });
  });
}
