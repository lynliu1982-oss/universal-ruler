import 'dart:math' as math;

import 'package:vector_math/vector_math_64.dart' as vector;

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

  ArPoint operator +(ArPoint other) =>
      ArPoint(x + other.x, y + other.y, z + other.z);

  ArPoint operator -(ArPoint other) =>
      ArPoint(x - other.x, y - other.y, z - other.z);

  double dot(ArPoint other) => x * other.x + y * other.y + z * other.z;

  ArPoint cross(ArPoint other) => ArPoint(
        y * other.z - z * other.y,
        z * other.x - x * other.z,
        x * other.y - y * other.x,
      );

  double get length => math.sqrt(x * x + y * y + z * z);

  /// 单位向量；零向量退回朝上的方向，避免除零。
  ArPoint get normalized {
    final l = length;
    if (l == 0) return const ArPoint(0, 1, 0);
    return ArPoint(x / l, y / l, z / l);
  }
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
  const HitCandidate({
    required this.type,
    required this.position,
    this.normal,
    this.planeId,
  });

  /// arkit_plugin 的 ARKitHitTestResultType.name，如 featurePoint、existingPlane。
  final String type;
  final ArPoint position;

  /// 命中平面的单位法线（平面类命中才有，从命中变换的 Y 轴取；特征点没有）。
  final ArPoint? normal;

  /// 已检测平面的锚点标识（只有 existingPlane 类命中才有；估算平面、特征点没有）。
  final String? planeId;
}

/// 吸附半径：只在 8 厘米内小幅挪点，超过就当没吸住，避免落点乱跳。
/// 迟滞：吸住之后要到 10 厘米才脱开，边界上来回跳不起来。
const double kSnapRadiusMeters = 0.08;
const double kSnapExitRadiusMeters = 0.10;

/// 中心命中 + 吸附的结果；null 表示射线什么都没打到。
class SnapResult {
  const SnapResult({
    required this.position,
    required this.snapped,
    required this.normal,
    this.planeId,
  });

  final ArPoint position;

  /// true 表示落点已贴在特征点（角点）上——被吸附过去的。
  /// UI 用它给准星变色反馈。
  final bool snapped;

  /// 落点所在平面的单位法线（没有平面命中时默认朝上 +Y）。
  final ArPoint normal;

  /// 落点所在已检测平面的锚点标识（估算平面没有）。
  final String? planeId;
}

/// 可落点的命中类型：只有平面类命中能当落点；单独的特征点在半空，
/// 落点不在任何平面上，量出来的距离是错的，所以不再当落点。
/// 特征点只用来做角点吸附的参考。
const Set<String> _kPlaceableHitTypes = {
  'existingPlaneUsingExtent',
  'existingPlaneUsingGeometry',
  'existingPlane',
  'estimatedHorizontalPlane',
  'estimatedVerticalPlane',
};

/// 从命中结果里挑最稳的平面类落点（半空的特征点不算落点，量出来
/// 的距离是错的）；没有平面命中返回 null。
HitCandidate? bestPlaneHit(List<HitCandidate> hits) {
  final placeable =
      hits.where((h) => _kPlaceableHitTypes.contains(h.type)).toList();
  final best = selectBestHitIndex(placeable.map((h) => h.type).toList());
  if (best < 0) return null;
  return placeable[best];
}

/// 把平面落点向附近的特征点吸附（角点吸附）：特征点聚在墙边、桌角、
/// 物体边缘，正好是人想量的角点。
/// 迟滞：没吸住时进 8 厘米才吸，吸住后要到 10 厘米才脱开。
SnapResult snapToFeaturePoint(
  ArPoint base,
  ArPoint normal,
  String? planeId,
  List<HitCandidate> hits, {
  bool wasCornerSnapped = false,
}) {
  final radius =
      wasCornerSnapped ? kSnapExitRadiusMeters : kSnapRadiusMeters;
  HitCandidate? nearest;
  var nearestDist = radius;
  for (var i = 0; i < hits.length; i++) {
    if (hits[i].type != 'featurePoint') continue;
    final d = hits[i].position.distanceTo(base);
    if (d < nearestDist) {
      nearestDist = d;
      nearest = hits[i];
    }
  }
  if (nearest != null) {
    return SnapResult(
      position: nearest.position,
      snapped: true,
      normal: normal,
      planeId: planeId,
    );
  }
  return SnapResult(
    position: base,
    snapped: false,
    normal: normal,
    planeId: planeId,
  );
}

/// 对屏幕中心命中测试的结果做吸附：
/// 先在可落点的平面类命中里挑最稳的落点（已检测平面优先于估算平面，
/// 范围内优先于无限延伸）；没有平面命中就返回 null——半空的特征点不算落点。
/// 再看特征点里有没有落在该点附近的，有就把落点挪到最近的那个
/// 特征点上——特征点聚在墙边、桌角、物体边缘，正好是人想量的角点。
SnapResult? snapCenterHit(
  List<HitCandidate> hits, {
  bool wasCornerSnapped = false,
}) {
  final best = bestPlaneHit(hits);
  if (best == null) return null;
  return snapToFeaturePoint(
    best.position,
    best.normal ?? const ArPoint(0, 1, 0),
    best.planeId,
    hits,
    wasCornerSnapped: wasCornerSnapped,
  );
}

/// 端点靠拢半径：新点离已有端点 5 厘米内就靠过去，共用端点。
/// 迟滞：靠上之后要到 7 厘米才脱开，边界上来回跳不起来。
const double kEndpointSnapRadiusMeters = 0.05;
const double kEndpointExitRadiusMeters = 0.07;

/// 新点非常趋近已有端点时返回那个端点（靠过去共用端点，方便量闭合
/// 形状、量相邻的边），否则返回 null。
/// 候选只取已完成线段的端点，不含正在量的第一个点——否则第二点靠回
/// 起点会量出一条长度为 0 的线段。
ArPoint? findEndpointSnapTarget(
  ArPoint point,
  List<ArPoint> existing, {
  bool wasEndpointSnapped = false,
}) {
  final radius = wasEndpointSnapped
      ? kEndpointExitRadiusMeters
      : kEndpointSnapRadiusMeters;
  ArPoint? nearest;
  var nearestDist = radius;
  for (final p in existing) {
    final d = p.distanceTo(point);
    if (d < nearestDist) {
      nearestDist = d;
      nearest = p;
    }
  }
  return nearest;
}

/// 准星落点平滑：指数滑动平均系数；原始落点一次跳动超过
/// [kReticleSmoothingJumpMeters] 算用户真的挪了手机，直接跟过去，
/// 不拖尾巴。
const double kReticleSmoothingAlpha = 0.4;
const double kReticleSmoothingJumpMeters = 0.02;

/// 准星落点平滑器：对每 300ms 轮询的命中点做指数滑动平均，杀掉
/// 屏幕上抖、跳点；手机真的挪动时（一次跳 2 厘米以上）直接跟过去，
/// 不拖尾巴。射线打空时调用 [reset]，避免用旧位置重现时跳一下。
class ReticleSmoother {
  ArPoint? _last;

  ArPoint smooth(ArPoint point) {
    final last = _last;
    if (last == null) {
      _last = point;
      return point;
    }
    if (point.distanceTo(last) > kReticleSmoothingJumpMeters) {
      _last = point;
      return point;
    }
    final smoothed = ArPoint(
      last.x + kReticleSmoothingAlpha * (point.x - last.x),
      last.y + kReticleSmoothingAlpha * (point.y - last.y),
      last.z + kReticleSmoothingAlpha * (point.z - last.z),
    );
    _last = smoothed;
    return smoothed;
  }

  void reset() => _last = null;
}

/// 橡皮擦选中半径：十字对准的点离某条线段 10 厘米内就选中它擦掉。
const double kErasePickRadiusMeters = 0.10;

/// ---------- 同平面约束：一条线段的两个点必须在同一个平面上 ----------

/// 同平面判定容差：法线夹角 ≤10°，第二点到第一个点所在平面的距离 ≤2cm。
const double kSamePlaneNormalAngleDegrees = 10.0;
const double kSamePlaneDistanceMeters = 0.02;

/// 一次放点的平面信息：落点 + 平面标识（已检测平面的锚点 id，
/// 估算平面没有）+ 平面法线（没打到平面时没有）。
class PlacedPoint {
  const PlacedPoint({required this.position, this.planeId, this.normal});

  final ArPoint position;
  final String? planeId;
  final ArPoint? normal;
}

/// 同平面判定结果：同一平面 / 不同平面 / 没打到平面。
enum PlaneCheck { samePlane, differentPlane, noPlane }

/// 判定两个放点是否在同一个平面上：
/// - 两个点都有平面 id 且相同：直接算同一平面；
/// - 否则走几何判定：法线夹角 ≤10°，且第二点到第一个点所在平面的
///   距离 ≤2cm 才算同一平面（平面锚点会分裂/合并，不能只认 id，
///   同一桌面两次命中可能拿到不同的锚点 id）；
/// - 任一点连法线都没有（没打到平面）：算没打到平面。
PlaneCheck checkSamePlane(PlacedPoint first, PlacedPoint second) {
  if (first.planeId != null &&
      second.planeId != null &&
      first.planeId == second.planeId) {
    return PlaneCheck.samePlane;
  }
  final n1 = first.normal;
  final n2 = second.normal;
  if (n1 == null || n2 == null) return PlaneCheck.noPlane;
  if (angleBetween(n1, n2) > kSamePlaneNormalAngleDegrees) {
    return PlaneCheck.differentPlane;
  }
  final dist =
      ((second.position - first.position).dot(n1.normalized)).abs();
  if (dist > kSamePlaneDistanceMeters) return PlaneCheck.differentPlane;
  return PlaneCheck.samePlane;
}

/// ---------- 水平盘：贴在被测平面上的圆盘准星 ----------

/// 水平盘姿态：圆盘中心位置 + 平面法线。
/// 圆环局部 Z 轴对齐法线，透视自然把它压成椭圆：
/// 平面与手机平行时是正圆，有夹角时是透视椭圆，接近 90° 时压成细线。
class DiscPose {
  const DiscPose({required this.position, required this.normal});

  final ArPoint position;
  final ArPoint normal;
}

/// 圆盘抬离平面一点点，避免和平面 z-fighting。
const double kDiscLiftMeters = 0.002;

/// 从一次吸附后的落点算水平盘姿态：位置沿法线抬高一点点，法线就是落点
/// 所在平面的法线。
DiscPose discPoseForSnap(SnapResult snap) {
  final n = snap.normal.normalized;
  return DiscPose(
    position: ArPoint(
      snap.position.x + n.x * kDiscLiftMeters,
      snap.position.y + n.y * kDiscLiftMeters,
      snap.position.z + n.z * kDiscLiftMeters,
    ),
    normal: n,
  );
}

/// 把水平盘姿态换成 ARKit 节点用的变换矩阵：圆环局部 Z 轴对齐平面法线。
/// 返回的矩阵可直接赋给 ARKitNode.transform。
///
/// 注意 arkit_plugin 的坑：Dart 传给原生的 Matrix4，插件在 iOS 侧用
/// SCNMatrix4(m11:, m12:, ...) 按行主序读 Dart 的列主序 storage，
/// 等于把旋转部分转置了一遍（平移正好落在 m41~m43，不受影响）。
/// 所以这里把旋转预转置，到了原生再被转置回来，才是想要的朝向。
/// 构建 7 没补这一层，圆环实际是立在被测平面上（环面含法线）：
/// 表面正对手机时圆盘被看成一条线、表面斜到 90° 时反而是正圆，
/// 和用户要的正好反了。法线本身没错——原生到 Dart 的方向
/// （serializeMatrix 按列发）是对的，错的只是传回去的旋转。
vector.Matrix4 discTransform(DiscPose pose) {
  final n = pose.normal.normalized;
  final up = const ArPoint(0, 1, 0);
  var x = up.cross(n);
  if (x.length < 1e-6) x = const ArPoint(1, 0, 0);
  final xn = x.normalized;
  final y = n.cross(xn);
  // 目标旋转：列是 [xn, y, n]（局部 Z 轴对到法线）。
  final intended = vector.Matrix3.columns(
    vector.Vector3(xn.x, xn.y, xn.z),
    vector.Vector3(y.x, y.y, y.z),
    vector.Vector3(n.x, n.y, n.z),
  );
  // 预转置，抵消插件在原生侧的转置。
  final rotation = intended.transposed();
  return vector.Matrix4.compose(
    vector.Vector3(pose.position.x, pose.position.y, pose.position.z),
    vector.Quaternion.fromRotation(rotation),
    vector.Vector3.all(1.0),
  );
}

/// 插件在原生侧实际生效的旋转 = 返回矩阵旋转部分的转置。
/// 单测用它断言：生效旋转把圆环局部 Z 轴对到平面法线。
vector.Matrix3 effectiveDiscRotation(vector.Matrix4 m) =>
    m.getRotation().transposed();

/// 圆盘在屏幕上的形状：画在被测表面上的正圆、透过手机摄像头看到的样子。
/// 短长轴比 = |法线 · 视线方向|，视线方向指从被测点指向相机（取绝对值，
/// 正负都行）。法线只取决于被测平面的 ARKit 平面法线，跟手机自身的
/// 陀螺仪倾角无关——圆代表的是被观测物体的表面状态，不是手机水平仪。
/// 法线与视线平行（表面正对手机）→ 1，正圆；
/// 夹角 45° → 约 0.71 的椭圆；
/// 法线与视线垂直（表面与视线平行）→ 0，细线。
double discScreenRatio(ArPoint normal, ArPoint viewDirection) {
  final n = normal.normalized;
  final v = viewDirection.normalized;
  return n.dot(v).abs();
}

/// 水平盘 transform 更新节流：位置变化 < 5mm 且法线夹角变化 < 2°，
/// 不向原生推 transform——每 300ms 轮询的微小抖动不再每轮都推一次，
/// 卡顿就是这么来的。
const double kDiscUpdateMinDistanceMeters = 0.005;
const double kDiscUpdateMinAngleDegrees = 2.0;

/// 水平盘姿态变化够不够大、值得向原生推一次 transform。
bool discPoseChangedEnough(DiscPose? last, DiscPose next) {
  if (last == null) return true;
  if (next.position.distanceTo(last.position) >=
      kDiscUpdateMinDistanceMeters) {
    return true;
  }
  return angleBetween(next.normal, last.normal) >=
      kDiscUpdateMinAngleDegrees;
}

/// ---------- 准星拖动 + 吸附震动 ----------

/// 准星拖动上限：手指最多把准星从屏幕中央挪开 160 逻辑像素。
const double kReticleMaxDragPixels = 160.0;

/// 归一化屏幕点（0~1），供 performHitTest 用。
class ScreenPoint {
  const ScreenPoint(this.x, this.y);

  final double x;
  final double y;
}

/// 准星在屏幕上的归一化位置：中央 + 手指拖动的偏移（圆形限幅，
/// 松手后回到中央）。返回的 x/y 钳在 [0, 1] 内。
ScreenPoint reticleScreenPoint({
  required double viewWidth,
  required double viewHeight,
  required double dragDx,
  required double dragDy,
}) {
  var dx = dragDx;
  var dy = dragDy;
  final len = math.sqrt(dx * dx + dy * dy);
  if (len > kReticleMaxDragPixels) {
    final scale = kReticleMaxDragPixels / len;
    dx *= scale;
    dy *= scale;
  }
  final x = ((viewWidth / 2 + dx) / viewWidth).clamp(0.0, 1.0);
  final y = ((viewHeight / 2 + dy) / viewHeight).clamp(0.0, 1.0);
  return ScreenPoint(x, y);
}

/// 吸附震动触发：只有从“没吸住”变“吸住”的瞬间震一次；
/// 一直吸住、一直没吸住、两种吸住之间切换，都不震。
bool shouldVibrateOnSnapChange({
  required bool wasSnapped,
  required bool isSnapped,
}) =>
    !wasSnapped && isSnapped;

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

/// ---------- 图形识别：矩形 / 平行四边形自动补齐 ----------

/// 识别容差（按真机实测手感定，别太松以免把普通几条线硬凑成图形）：
/// 最短边 5 厘米；直角容差 ±10°；平行容差 10°；邻边夹角 30°~150°；
/// 对边长度差不超过 2 厘米或 10%；四点共面容差 3 厘米；同一点判定 1 毫米。
const double kShapeMinEdgeMeters = 0.05;
const double kShapeRightAngleToleranceDegrees = 10.0;
const double kShapeParallelToleranceDegrees = 10.0;
const double kShapeMinAdjacentAngleDegrees = 30.0;
const double kShapeMaxAdjacentAngleDegrees = 150.0;
const double kShapeLengthToleranceMeters = 0.02;
const double kShapeLengthToleranceRatio = 0.10;
const double kShapeCoplanarToleranceMeters = 0.03;
const double kShapePointMatchMeters = 0.001;

/// 识别出的一个图形：矩形或平行四边形。
class ArShape {
  const ArShape({
    required this.kind,
    required this.corners,
    required this.areaSquareMeters,
    required this.sourceSegmentIds,
    required this.missingEdges,
  });

  /// 'rectangle' 或 'parallelogram'。
  final String kind;

  /// 按顺序的四个角点。
  final List<ArPoint> corners;

  /// 面积（平方米）。
  final double areaSquareMeters;

  /// 构成这个图形的用户线段 id。
  final List<int> sourceSegmentIds;

  /// 需要系统补的边（每条都是 from→to）；id 为 -1，表示不是用户量的。
  final List<ArSegment> missingEdges;
}

/// 两个向量之间的夹角（度，0~180）。
double angleBetween(ArPoint a, ArPoint b) {
  final denom = a.length * b.length;
  if (denom == 0) return 0;
  final cosValue = (a.dot(b) / denom).clamp(-1.0, 1.0);
  return math.acos(cosValue) * 180 / math.pi;
}

/// 面积格式化（苹果测距仪的写法）：厘米一位小数，英寸两位小数。
String formatArArea(double sqMeters, RulerUnit unit) {
  switch (unit) {
    case RulerUnit.cm:
      return '${(sqMeters * 10000).toStringAsFixed(1)} 平方厘米';
    case RulerUnit.inch:
      return '${(sqMeters * 1550.0031).toStringAsFixed(2)} 平方英寸';
  }
}

/// 图形种类的中文名。
String shapeKindLabel(String kind) =>
    kind == 'rectangle' ? '矩形' : '平行四边形';

bool _samePoint(ArPoint a, ArPoint b) =>
    a.distanceTo(b) <= kShapePointMatchMeters;

bool _hasSegment(List<ArSegment> segments, ArPoint a, ArPoint b) =>
    segments.any(
      (s) =>
          (_samePoint(s.from, a) && _samePoint(s.to, b)) ||
          (_samePoint(s.from, b) && _samePoint(s.to, a)),
    );

bool _lengthsClose(double a, double b) =>
    (a - b).abs() <=
    math.max(
      kShapeLengthToleranceMeters,
      kShapeLengthToleranceRatio * math.max(a, b),
    );

bool _isRightAngle(double degrees) =>
    (degrees - 90).abs() <= kShapeRightAngleToleranceDegrees;

bool _isPlausibleAdjacentAngle(double degrees) =>
    degrees >= kShapeMinAdjacentAngleDegrees &&
    degrees <= kShapeMaxAdjacentAngleDegrees;

bool _areParallel(ArPoint a, ArPoint b) {
  final angle = angleBetween(a, b);
  return angle <= kShapeParallelToleranceDegrees ||
      angle >= 180 - kShapeParallelToleranceDegrees;
}

/// 两条线段共有的端点（0 个、1 个或 2 个；2 个表示两条线段重合）。
List<ArPoint> _sharedEndpoints(ArSegment a, ArSegment b) {
  final shared = <ArPoint>[];
  for (final p in [a.from, a.to]) {
    if (_samePoint(p, b.from) || _samePoint(p, b.to)) shared.add(p);
  }
  return shared;
}

/// U 形链 P0-P1-P2-P3：对边平行等长、四点共面、闭合边还没量过，
/// 就认作平行四边形（四个角都是直角时认作矩形），补最后一条边。
ArShape? _tryUChain(
  List<int> ids,
  List<ArPoint> pts,
  List<ArSegment> segments,
) {
  final p0 = pts[0];
  final p1 = pts[1];
  final p2 = pts[2];
  final p3 = pts[3];
  final e1 = p1 - p0;
  final e2 = p2 - p1;
  final e3 = p3 - p2;
  if (e1.length < kShapeMinEdgeMeters ||
      e2.length < kShapeMinEdgeMeters ||
      e3.length < kShapeMinEdgeMeters) {
    return null;
  }
  final angle1 = angleBetween(e1, e2);
  final angle2 = angleBetween(e2, e3);
  if (!_isPlausibleAdjacentAngle(angle1) ||
      !_isPlausibleAdjacentAngle(angle2)) {
    return null;
  }
  if (!_areParallel(e1, e3)) return null;
  if (!_lengthsClose(e1.length, e3.length)) return null;
  // 共面：P3 到平面 P0P1P2 的距离。
  final normal = e1.cross(e2);
  if (normal.length < 1e-9) return null;
  final dist = ((p3 - p0).dot(normal) / normal.length).abs();
  if (dist > kShapeCoplanarToleranceMeters) return null;
  // 闭合边已经量过，说明图形量满了，没什么可补。
  if (_hasSegment(segments, p3, p0)) return null;
  final closing = p0 - p3;
  if (closing.length < kShapeMinEdgeMeters) return null;
  if (!_isPlausibleAdjacentAngle(angleBetween(e3, closing)) ||
      !_isPlausibleAdjacentAngle(angleBetween(closing, e1))) {
    return null;
  }
  final isRectangle = _isRightAngle(angle1) && _isRightAngle(angle2);
  return ArShape(
    kind: isRectangle ? 'rectangle' : 'parallelogram',
    corners: [p0, p1, p2, p3],
    areaSquareMeters: e1.cross(e2).length,
    sourceSegmentIds: ids,
    missingEdges: [ArSegment(from: p3, to: p0, id: -1)],
  );
}

/// 从已量的线段里识别矩形 / 平行四边形。
/// 只认两种够格的情况：两条共端点的邻边（L 形），或三条边连成的链（U 形）。
/// 两条互不相接的平行线不认——容易把不同物体的边硬凑成图形。
/// 已经量满四条边的闭合图形不认，没什么可补的。
List<ArShape> recognizeShapes(List<ArSegment> segments) {
  if (segments.length < 2) return [];
  final shapes = <ArShape>[];
  final usedInU = <int>{};

  // 先认 U 形：以每条线段为中间边，找两边各接一条的链。
  for (final s2 in segments) {
    for (final s1 in segments) {
      if (s1.id == s2.id) continue;
      final shared12 = _sharedEndpoints(s1, s2);
      if (shared12.length != 1) continue;
      final p1 = shared12.first;
      final p0 = _samePoint(s1.from, p1) ? s1.to : s1.from;
      final p2 = _samePoint(s2.from, p1) ? s2.to : s2.from;
      for (final s3 in segments) {
        if (s3.id == s2.id || s3.id == s1.id) continue;
        final shared23 = _sharedEndpoints(s2, s3);
        if (shared23.length != 1) continue;
        if (!_samePoint(shared23.first, p2)) continue;
        final p3 = _samePoint(s3.from, p2) ? s3.to : s3.from;
        final shape = _tryUChain(
          [s1.id, s2.id, s3.id],
          [p0, p1, p2, p3],
          segments,
        );
        if (shape != null) {
          shapes.add(shape);
          usedInU.addAll([s1.id, s2.id, s3.id]);
        }
      }
    }
  }

  // 再认 L 形：两条共端点的邻边，补出平行四边形的另外两条边。
  for (var i = 0; i < segments.length; i++) {
    for (var j = i + 1; j < segments.length; j++) {
      final s1 = segments[i];
      final s2 = segments[j];
      if (usedInU.contains(s1.id) || usedInU.contains(s2.id)) continue;
      final shared = _sharedEndpoints(s1, s2);
      if (shared.length != 1) continue;
      final a = shared.first;
      final b = _samePoint(s1.from, a) ? s1.to : s1.from;
      final c = _samePoint(s2.from, a) ? s2.to : s2.from;
      final ab = b - a;
      final ac = c - a;
      if (ab.length < kShapeMinEdgeMeters ||
          ac.length < kShapeMinEdgeMeters) {
        continue;
      }
      final angle = angleBetween(ab, ac);
      if (!_isPlausibleAdjacentAngle(angle)) continue;
      final d = b + c - a;
      final missing = <ArSegment>[];
      if (!_hasSegment(segments, b, d)) {
        missing.add(ArSegment(from: b, to: d, id: -1));
      }
      if (!_hasSegment(segments, c, d)) {
        missing.add(ArSegment(from: c, to: d, id: -1));
      }
      if (missing.isEmpty) continue;
      shapes.add(
        ArShape(
          kind: _isRightAngle(angle) ? 'rectangle' : 'parallelogram',
          corners: [a, b, d, c],
          areaSquareMeters: ab.cross(ac).length,
          sourceSegmentIds: [s1.id, s2.id],
          missingEdges: missing,
        ),
      );
    }
  }

  // 去重：同一组角点只留一个图形（U 形正反两个方向会各认一次）。
  final seen = <String>{};
  final unique = <ArShape>[];
  for (final shape in shapes) {
    final keyParts = shape.corners
        .map(
          (p) =>
              '${p.x.toStringAsFixed(3)},${p.y.toStringAsFixed(3)},${p.z.toStringAsFixed(3)}',
        )
        .toList()
      ..sort();
    if (seen.add(keyParts.join('|'))) unique.add(shape);
  }
  return unique;
}
