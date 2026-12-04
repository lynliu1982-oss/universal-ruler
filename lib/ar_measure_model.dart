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
  const ArSegment({required this.from, required this.to});

  final ArPoint from;
  final ArPoint to;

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

/// 一次测量的全部点和段：点一点加一个点，相邻两点连成一段。
class ArMeasurement {
  final List<ArPoint> _points = [];

  List<ArPoint> get points => List.unmodifiable(_points);

  List<ArSegment> get segments => [
        for (var i = 1; i < _points.length; i++)
          ArSegment(from: _points[i - 1], to: _points[i]),
      ];

  double get totalMeters =>
      segments.fold(0.0, (sum, segment) => sum + segment.meters);

  double? get lastSegmentMeters =>
      segments.isEmpty ? null : segments.last.meters;

  void addPoint(ArPoint point) => _points.add(point);

  void undo() {
    if (_points.isNotEmpty) _points.removeLast();
  }

  void clear() => _points.clear();
}
