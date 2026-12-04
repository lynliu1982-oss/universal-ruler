import 'package:flutter_test/flutter_test.dart';
import 'package:universal_ruler/ar_measure_model.dart';
import 'package:universal_ruler/ruler_painter.dart';
import 'package:vector_math/vector_math_64.dart' as vector;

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

    test('特征点在 8 厘米内：吸附到最近的特征点', () {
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

    test('特征点在 7 厘米：还在吸附半径内，吸过去', () {
      final result = snapCenterHit([
        plane,
        const HitCandidate(
          type: 'featurePoint',
          position: ArPoint(0.07, 0, -1),
        ),
      ]);
      expect(result, isNotNull);
      expect(result!.snapped, isTrue);
      expect(result.position.x, closeTo(0.07, 1e-9));
    });

    test('特征点在 9 厘米：超出 8 厘米，不吸附', () {
      final result = snapCenterHit([
        plane,
        const HitCandidate(
          type: 'featurePoint',
          position: ArPoint(0.09, 0, -1),
        ),
      ]);
      expect(result, isNotNull);
      expect(result!.snapped, isFalse);
      expect(result.position.x, closeTo(0.0, 1e-9));
    });

    test('特征点超出 8 厘米：不吸附，落点不变', () {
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

    test('只有特征点、没有平面命中：不算落点，返回 null', () {
      expect(
        snapCenterHit([
          const HitCandidate(
            type: 'featurePoint',
            position: ArPoint(0.1, 0.2, -0.8),
          ),
        ]),
        isNull,
      );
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

  group('snapCenterHit 迟滞：进 8 厘米、出 10 厘米', () {
    const plane = HitCandidate(
      type: 'existingPlaneUsingExtent',
      position: ArPoint(0, 0, -1),
    );

    test('特征点在 9 厘米：没吸住时不吸', () {
      final result = snapCenterHit([
        plane,
        const HitCandidate(
          type: 'featurePoint',
          position: ArPoint(0.09, 0, -1),
        ),
      ]);
      expect(result!.snapped, isFalse);
    });

    test('特征点在 9 厘米：已经吸住时不脱开', () {
      final result = snapCenterHit(
        [
          plane,
          const HitCandidate(
            type: 'featurePoint',
            position: ArPoint(0.09, 0, -1),
          ),
        ],
        wasCornerSnapped: true,
      );
      expect(result!.snapped, isTrue);
    });

    test('特征点在 11 厘米：已经吸住也脱开', () {
      final result = snapCenterHit(
        [
          plane,
          const HitCandidate(
            type: 'featurePoint',
            position: ArPoint(0.11, 0, -1),
          ),
        ],
        wasCornerSnapped: true,
      );
      expect(result!.snapped, isFalse);
    });
  });

  group('ReticleSmoother：准星落点平滑', () {
    test('第一个点原样通过', () {
      final s = ReticleSmoother();
      final p = s.smooth(const ArPoint(0, 0, -1));
      expect((p.x, p.y, p.z), (0.0, 0.0, -1.0));
    });

    test('小幅抖动被平滑：5 毫米抖动只走 40%', () {
      final s = ReticleSmoother();
      s.smooth(const ArPoint(0, 0, -1));
      final p = s.smooth(const ArPoint(0.005, 0, -1));
      expect(p.x, closeTo(0.002, 1e-9));
    });

    test('大跳直接跟过去：一次跳 10 厘米不拖尾巴', () {
      final s = ReticleSmoother();
      s.smooth(const ArPoint(0, 0, -1));
      final p = s.smooth(const ArPoint(0.1, 0, -1));
      expect(p.x, closeTo(0.1, 1e-9));
    });

    test('reset 后第一个点原样通过', () {
      final s = ReticleSmoother();
      s.smooth(const ArPoint(0, 0, -1));
      s.reset();
      final p = s.smooth(const ArPoint(0.5, 0, -1));
      expect(p.x, closeTo(0.5, 1e-9));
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

    test('5 厘米内靠到最近的端点', () {
      final target =
          findEndpointSnapTarget(const ArPoint(0.02, 0, 0), existing);
      expect(target, isNotNull);
      expect((target!.x, target.y, target.z), (0.0, 0.0, 0.0));
    });

    test('4 厘米：还在 5 厘米半径内，靠过去', () {
      expect(findEndpointSnapTarget(const ArPoint(0.04, 0, 0), existing),
          isNotNull);
    });

    test('超出 5 厘米不靠', () {
      expect(findEndpointSnapTarget(const ArPoint(0.06, 0, 0), existing),
          isNull);
    });

    test('6 厘米：没靠上时不靠，靠上后不脱开（迟滞进 5 出 7）', () {
      expect(findEndpointSnapTarget(const ArPoint(0.06, 0, 0), existing),
          isNull);
      expect(
        findEndpointSnapTarget(
          const ArPoint(0.06, 0, 0),
          existing,
          wasEndpointSnapped: true,
        ),
        isNotNull,
      );
    });

    test('8 厘米：靠上后也脱开', () {
      expect(
        findEndpointSnapTarget(
          const ArPoint(0.08, 0, 0),
          existing,
          wasEndpointSnapped: true,
        ),
        isNull,
      );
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

  group('checkSamePlane：同平面约束', () {
    const up = ArPoint(0, 1, 0);
    const tablePlane = PlacedPoint(
      position: ArPoint(0, 0, 0),
      planeId: 'plane-A',
      normal: up,
    );

    test('同平面成段：同一个平面锚点 id', () {
      expect(
        checkSamePlane(
          tablePlane,
          const PlacedPoint(
            position: ArPoint(0.5, 0, 0),
            planeId: 'plane-A',
            normal: up,
          ),
        ),
        PlaneCheck.samePlane,
      );
    });

    test('同平面成段：锚点 id 不同，但是同一几何平面', () {
      // 平面锚点会分裂/合并，同一桌面两次命中可能拿到不同的 id，
      // 几何判定（法线平行 + 点到平面距离小）兜底。
      expect(
        checkSamePlane(
          tablePlane,
          const PlacedPoint(
            position: ArPoint(0.5, 0.005, 0),
            planeId: 'plane-B',
            normal: up,
          ),
        ),
        PlaneCheck.samePlane,
      );
    });

    test('不同平面不成段：平行但不同高度的平面', () {
      expect(
        checkSamePlane(
          tablePlane,
          const PlacedPoint(
            position: ArPoint(0.5, 0.5, 0),
            planeId: 'plane-B',
            normal: up,
          ),
        ),
        PlaneCheck.differentPlane,
      );
    });

    test('不同平面不成段：法线夹角大的垂直平面', () {
      expect(
        checkSamePlane(
          tablePlane,
          const PlacedPoint(
            position: ArPoint(0, 0, 0.5),
            planeId: 'plane-B',
            normal: ArPoint(1, 0, 0),
          ),
        ),
        PlaneCheck.differentPlane,
      );
    });

    test('不同平面不成段：锚点 id 不同且离平面 5 厘米', () {
      expect(
        checkSamePlane(
          tablePlane,
          const PlacedPoint(
            position: ArPoint(0.5, 0.05, 0.5),
            planeId: 'plane-B',
            normal: up,
          ),
        ),
        PlaneCheck.differentPlane,
      );
    });

    test('没打到平面不成段：第二个点没有法线', () {
      expect(
        checkSamePlane(
          tablePlane,
          const PlacedPoint(position: ArPoint(0.5, 0, 0)),
        ),
        PlaneCheck.noPlane,
      );
    });
  });

  group('discTransform：水平盘', () {
    // 原生侧实际生效的旋转 = 返回矩阵旋转部分的转置（arkit_plugin
    // 在 iOS 侧把 Dart 的列主序 storage 按行主序读进 SCNMatrix4，
    // 旋转被转置了一遍）。圆环局部 Z 轴在生效旋转下应该等于平面法线。
    // 构建 7 只断言了 Dart 矩阵本身，漏了插件这一层，所以方向反了
    // 也没被单测拦住。
    ArPoint effectiveRotatedZ(vector.Matrix4 m) {
      final r = effectiveDiscRotation(m);
      final v = r * vector.Vector3(0, 0, 1);
      return ArPoint(v.x, v.y, v.z);
    }

    test('桌面法线朝上：圆环水平，位置不变', () {
      const pose = DiscPose(
        position: ArPoint(0.2, 0.0, -0.5),
        normal: ArPoint(0, 1, 0),
      );
      final m = discTransform(pose);
      final z = effectiveRotatedZ(m);
      expect(z.x, closeTo(0.0, 1e-9));
      expect(z.y, closeTo(1.0, 1e-9));
      expect(z.z, closeTo(0.0, 1e-9));
      final t = m.getTranslation();
      expect((t.x, t.y, t.z), (0.2, 0.0, -0.5));
    });

    test('墙面法线朝侧面：圆环立起来贴墙', () {
      const pose = DiscPose(
        position: ArPoint(0, 1.0, -0.5),
        normal: ArPoint(1, 0, 0),
      );
      final z = effectiveRotatedZ(discTransform(pose));
      expect(z.x, closeTo(1.0, 1e-9));
      expect(z.y, closeTo(0.0, 1e-9));
      expect(z.z, closeTo(0.0, 1e-9));
    });

    test('斜面法线：圆环跟着斜', () {
      final n = const ArPoint(0, 1, 1).normalized;
      final pose = DiscPose(position: const ArPoint(0, 0, -1), normal: n);
      final z = effectiveRotatedZ(discTransform(pose));
      expect(z.x, closeTo(n.x, 1e-9));
      expect(z.y, closeTo(n.y, 1e-9));
      expect(z.z, closeTo(n.z, 1e-9));
    });

    test('生效旋转的 X/Y 轴都垂直于法线（环面贴在平面上）', () {
      final n = const ArPoint(0.3, 0.8, 0.5).normalized;
      final pose = DiscPose(position: const ArPoint(0, 0, -1), normal: n);
      final r = effectiveDiscRotation(discTransform(pose));
      final x = r * vector.Vector3(1, 0, 0);
      final y = r * vector.Vector3(0, 1, 0);
      expect(
        ArPoint(x.x, x.y, x.z).dot(n),
        closeTo(0.0, 1e-9),
      );
      expect(
        ArPoint(y.x, y.y, y.z).dot(n),
        closeTo(0.0, 1e-9),
      );
    });

    test('discPoseForSnap：落点沿法线抬高 2 毫米', () {
      const snap = SnapResult(
        position: ArPoint(0, 0, -1),
        snapped: false,
        normal: ArPoint(0, 1, 0),
      );
      final pose = discPoseForSnap(snap);
      expect(pose.position.x, closeTo(0.0, 1e-9));
      expect(pose.position.y, closeTo(0.002, 1e-9));
      expect(pose.position.z, closeTo(-1.0, 1e-9));
    });
  });

  group('discScreenRatio：圆盘在屏幕上的形状', () {
    test('表面正对手机（法线与视线平行）：正圆，比值 1', () {
      expect(
        discScreenRatio(const ArPoint(0, 0, 1), const ArPoint(0, 0, 1)),
        closeTo(1.0, 1e-9),
      );
    });

    test('手机屏幕与桌面平行（俯视桌面）：正圆，比值 1', () {
      expect(
        discScreenRatio(const ArPoint(0, 1, 0), const ArPoint(0, 1, 0)),
        closeTo(1.0, 1e-9),
      );
    });

    test('45° 斜着看：椭圆，比值约 0.71', () {
      expect(
        discScreenRatio(
          const ArPoint(0, 1, 0),
          const ArPoint(0, 0.7071, 0.7071),
        ),
        closeTo(0.7071, 1e-3),
      );
    });

    test('表面与视线平行（法线与视线垂直）：细线，比值 0', () {
      expect(
        discScreenRatio(const ArPoint(1, 0, 0), const ArPoint(0, 0, 1)),
        closeTo(0.0, 1e-9),
      );
    });

    test('视线方向正负不影响比值', () {
      expect(
        discScreenRatio(const ArPoint(0, 0, 1), const ArPoint(0, 0, -1)),
        closeTo(1.0, 1e-9),
      );
    });
  });

  group('discPoseChangedEnough：水平盘 transform 节流', () {
    const last = DiscPose(
      position: ArPoint(0, 0, -1),
      normal: ArPoint(0, 1, 0),
    );

    test('没有上一次姿态：推', () {
      expect(discPoseChangedEnough(null, last), isTrue);
    });

    test('只动 3 毫米、法线不动：不推', () {
      const next = DiscPose(
        position: ArPoint(0.003, 0, -1),
        normal: ArPoint(0, 1, 0),
      );
      expect(discPoseChangedEnough(last, next), isFalse);
    });

    test('动 6 毫米：推', () {
      const next = DiscPose(
        position: ArPoint(0.006, 0, -1),
        normal: ArPoint(0, 1, 0),
      );
      expect(discPoseChangedEnough(last, next), isTrue);
    });

    test('法线转 3°：推', () {
      final n = const ArPoint(0.0523, 0.9986, 0).normalized;
      final next = DiscPose(position: const ArPoint(0, 0, -1), normal: n);
      expect(discPoseChangedEnough(last, next), isTrue);
    });
  });

  group('reticleScreenPoint：准星拖动', () {
    test('不拖：屏幕中央', () {
      final p = reticleScreenPoint(
        viewWidth: 400,
        viewHeight: 800,
        dragDx: 0,
        dragDy: 0,
      );
      expect((p.x, p.y), (0.5, 0.5));
    });

    test('拖 40/-20 像素：跟着手指走', () {
      final p = reticleScreenPoint(
        viewWidth: 400,
        viewHeight: 800,
        dragDx: 40,
        dragDy: -20,
      );
      expect(p.x, closeTo(0.6, 1e-9));
      expect(p.y, closeTo(0.475, 1e-9));
    });

    test('拖超 160 像素：限幅在 160', () {
      final p = reticleScreenPoint(
        viewWidth: 400,
        viewHeight: 800,
        dragDx: 500,
        dragDy: 0,
      );
      expect(p.x, closeTo(0.9, 1e-9));
      expect(p.y, closeTo(0.5, 1e-9));
    });

    test('斜着拖超限：按圆形限幅', () {
      final p = reticleScreenPoint(
        viewWidth: 400,
        viewHeight: 800,
        dragDx: 300,
        dragDy: 400,
      );
      // 300/400 方向、长度 500，限幅到 160：偏移 (96, 128)。
      expect(p.x, closeTo(0.74, 1e-9));
      expect(p.y, closeTo(0.66, 1e-9));
    });
  });

  group('shouldVibrateOnSnapChange：吸附震动', () {
    test('没吸住变吸住：震一次', () {
      expect(
        shouldVibrateOnSnapChange(wasSnapped: false, isSnapped: true),
        isTrue,
      );
    });

    test('一直吸住：不震', () {
      expect(
        shouldVibrateOnSnapChange(wasSnapped: true, isSnapped: true),
        isFalse,
      );
    });

    test('吸住变没吸住：不震', () {
      expect(
        shouldVibrateOnSnapChange(wasSnapped: true, isSnapped: false),
        isFalse,
      );
    });

    test('一直没吸住：不震', () {
      expect(
        shouldVibrateOnSnapChange(wasSnapped: false, isSnapped: false),
        isFalse,
      );
    });
  });
}
