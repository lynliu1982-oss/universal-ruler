import 'dart:math' as math;

import 'ruler_painter.dart';

/// AR 测距的纯 Dart 逻辑（不依赖 ARKit，方便单元测试）。
/// 内部距离统一用米。

/// 三维空间里的一个点（单位：米，ARKit 世界坐标）。
class ArPoint {
  const ArPoint(this.x, this.y, this.z);

  final double x;
  final double y;
  final double z;

  double distanceTo(ArPoint other) {
    final dx = x - other.x;
    final dy = y - other.y;
    final dz = z - other.z;
    return math.sqrt(dx * dx + dy * dy + dz * dz);
  }

  ArPoint midpoint(ArPoint other) => ArPoint(
        (x + other.x) / 2,
        (y + other.y) / 2,
        (z + other.z) / 2,
      );
}

/// 两个点之间的一段距离。
class ArSegment {
  const ArSegment({required this.from, required this.to, this.id = 0});

  final ArPoint from;
  final ArPoint to;

  /// 线段编号（量完一条加一），UI 用它给 AR 节点起名、橡皮擦按它删。
  final int id;

  double get meters => from.distanceTo(to);
}

/// 按当前单位格式化距离（苹果测距仪的写法：厘米一位小数，英寸两位小数）。
String formatArDistance(double meters, RulerUnit unit) {
  switch (unit) {
    case RulerUnit.cm:
      return '${(meters * 100).toStringAsFixed(1)} 厘米';
    case RulerUnit.inch:
      return '${(meters * 100 / 2.54).toStringAsFixed(2)} 英寸';
  }
}

/// 点选结果的类型名（arkit_plugin 的 ARKitHitTestResultType.name）。
/// 平面优先于特征点：平面结果更稳，特征点容易飘。
const List<String> _kHitTypePriority = [
  'existingPlaneUsingExtent',
  'existingPlaneUsingGeometry',
  'existingPlane',
  'estimatedHorizontalPlane',
  'estimatedVerticalPlane',
  'featurePoint',
];

/// 从一次点选的多个命中结果里挑最稳的那个，返回下标；没有可用结果返回 -1。
int selectBestHitIndex(List<String> types) {
  var bestIndex = -1;
  var bestPriority = _kHitTypePriority.length;
  for (var i = 0; i < types.length; i++) {
    final p = _kHitTypePriority.indexOf(types[i]);
    if (p >= 0 && p < bestPriority) {
      bestPriority = p;
      bestIndex = i;
    }
  }
  return bestIndex;
}

/// 一次中心命中测试里的一个候选落点（纯数据，不依赖 ARKit 类型）。
class HitCandidate {
  const HitCandidate({required this.type, required this.position});

  /// arkit_plugin 的 ARKitHitTestResultType.name，如 featurePoint、existingPlane。
  final String type;
  final ArPoint position;
}

/// 吸附半径：只在 5 厘米内小幅挪点，超过就当没吸住，避免落点乱跳。
const double kSnapRadiusMeters = 0.05;

/// 中心命中 + 吸附的结果；null 表示射线什么都没打到。
class SnapResult {
  const SnapResult({required this.position, required this.snapped});

  final ArPoint position;

  /// true 表示落点已贴在特征点（角点）上——要么命中本身就是特征点，
  /// 要么是被吸附过去的。UI 用它给准星变色反馈。
  final bool snapped;
}

/// 对屏幕中心命中测试的结果做吸附：
/// 先按 selectBestHitIndex 挑最稳的落点（平面优先）；
/// 再看特征点里有没有落在该点 5 厘米内的，有就把落点挪到最近的那个
/// 特征点上——特征点聚在墙边、桌角、物体边缘，正好是人想量的角点。
SnapResult? snapCenterHit(List<HitCandidate> hits) {
  final best = selectBestHitIndex(hits.map((h) => h.type).toList());
  if (best < 0) return null;
  final base = hits[best].position;
  final baseIsFeaturePoint = hits[best].type == 'featurePoint';
  HitCandidate? nearest;
  var nearestDist = kSnapRadiusMeters;
  for (var i = 0; i < hits.length; i++) {
    if (hits[i].type != 'featurePoint' || i == best) continue;
    final d = hits[i].position.distanceTo(base);
    if (d < nearestDist) {
      nearestDist = d;
      nearest = hits[i];
    }
  }
  if (nearest != null) {
    return SnapResult(position: nearest.position, snapped: true);
  }
  return SnapResult(position: base, snapped: baseIsFeaturePoint);
}

/// 端点靠拢半径：新点离已有端点 3 厘米内就靠过去，共用端点。
const double kEndpointSnapRadiusMeters = 0.03;

/// 橡皮擦选中半径：十字对准的点离某条线段 10 厘米内就选中它擦掉。
const double kErasePickRadiusMeters = 0.10;

/// 新点非常趋近已有端点时返回那个端点（靠过去共用端点，方便量闭合
/// 形状、量相邻的边），否则返回 null。
/// 候选只取已完成线段的端点，不含正在量的第一个点——否则第二点靠回
/// 起点会量出一条长度为 0 的线段。
ArPoint? findEndpointSnapTarget(ArPoint point, List<ArPoint> existing) {
  ArPoint? nearest;
  var nearestDist = kEndpointSnapRadiusMeters;
  for (final p in existing) {
    final d = p.distanceTo(point);
    if (d < nearestDist) {
      nearestDist = d;
      nearest = p;
    }
  }
  return nearest;
}

double _pointToSegmentDistance(ArPoint p, ArSegment s) {
  final vx = s.to.x - s.from.x;
  final vy = s.to.y - s.from.y;
  final vz = s.to.z - s.from.z;
  final lenSq = vx * vx + vy * vy + vz * vz;
  if (lenSq == 0) return p.distanceTo(s.from);
  var t = ((p.x - s.from.x) * vx +
          (p.y - s.from.y) * vy +
          (p.z - s.from.z) * vz) /
      lenSq;
  t = t.clamp(0.0, 1.0);
  final closest = ArPoint(
    s.from.x + t * vx,
    s.from.y + t * vy,
    s.from.z + t * vz,
  );
  return p.distanceTo(closest);
}

/// 两点算一条线段：按两下圆钮完成一条；第三个点重新定位，开始量下一条。
/// 量好的线段都留在画面上，各自显示距离。
class ArMeasurement {
  final List<ArSegment> _completed = [];
  final List<ArPoint> _current = [];
  int _nextSegmentId = 1;

  /// 已完成的线段（每条都有自己的距离）。
  List<ArSegment> get completedSegments => List.unmodifiable(_completed);

  /// 正在量的线段的第一个点：0 个或 1 个。
  List<ArPoint> get currentPoints => List.unmodifiable(_current);

  /// 已完成线段的全部端点，供端点靠拢用。
  List<ArPoint> get completedEndpoints =>
      [for (final s in _completed) ...[s.from, s.to]];

  bool get hasPendingPoint => _current.isNotEmpty;

  bool get isEmpty => _completed.isEmpty && _current.isEmpty;

  double get totalMeters =>
      _completed.fold(0.0, (sum, segment) => sum + segment.meters);

  double? get lastSegmentMeters =>
      _completed.isEmpty ? null : _completed.last.meters;

  /// 放一个点：没有待定点时记为新线段的起点；已有待定点时与它成段。
  /// 成段时返回那条线段，否则返回 null。
  ArSegment? addPoint(ArPoint point) {
    if (_current.isEmpty) {
      _current.add(point);
      return null;
    }
    final segment = ArSegment(
      from: _current.first,
      to: point,
      id: _nextSegmentId++,
    );
    _completed.add(segment);
    _current.clear();
    return segment;
  }

  /// 撤销上一个还没成段的点；没有待定点时什么都不做。
  void undo() {
    if (_current.isNotEmpty) _current.removeLast();
  }

  /// 橡皮擦：删掉一条已完成的整条线段，其他线段不动。
  void removeSegment(int id) {
    _completed.removeWhere((s) => s.id == id);
  }

  /// 找到离 [point] 最近的线段，在 [maxDistance] 内返回它，否则返回 null。
  ArSegment? findSegmentNear(
    ArPoint point, {
    double maxDistance = kErasePickRadiusMeters,
  }) {
    ArSegment? nearest;
    var nearestDist = maxDistance;
    for (final s in _completed) {
      final d = _pointToSegmentDistance(point, s);
      if (d < nearestDist) {
        nearestDist = d;
        nearest = s;
      }
    }
    return nearest;
  }

  void clear() {
    _completed.clear();
    _current.clear();
  }
}
