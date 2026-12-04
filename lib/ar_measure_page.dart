import 'dart:async';

import 'package:arkit_plugin/arkit_plugin.dart';
import 'package:flutter/material.dart';
import 'package:vector_math/vector_math_64.dart' as vector;

import 'ar_measure_model.dart';
import 'ruler_painter.dart';

/// 准星状态：没打到东西 / 打到了 / 吸住角点 / 靠上已有端点。
enum _ReticleState { noHit, hit, cornerSnapped, endpointSnapped }

/// AR 尺：照着苹果官方“测距仪”抄。
/// 屏幕中央一个十字准星，底部圆钮按一下就在准星位置放一个点；
/// 两点完成一条线段，第三个点开始量下一条，量好的线段都留在画面上；
/// 准星对着角点（墙边、桌角、物体边缘）时会自动小幅吸附过去并变色，
/// 新点非常趋近已有端点时会自动靠过去共用端点；
/// 橡皮擦模式下把十字对准一条线段、按圆钮就能擦掉它。
/// 只在真机上能跑（ARKit 需要真机摄像头和传感器，模拟器测不了）。
class ArMeasurePage extends StatefulWidget {
  const ArMeasurePage({super.key});

  @override
  State<ArMeasurePage> createState() => _ArMeasurePageState();
}

class _ArMeasurePageState extends State<ArMeasurePage> {
  ARKitController? _controller;
  final ArMeasurement _measurement = ArMeasurement();
  RulerUnit _unit = RulerUnit.cm;

  String _hint = '正在初始化…';
  String? _error;
  bool _ready = false;

  /// 准星当前状态，由每 300ms 的中心命中测试 + 吸附算出来。
  _ReticleState _reticle = _ReticleState.noHit;

  /// 橡皮擦模式：开着时圆钮不再放点，而是擦掉十字对准的线段。
  bool _eraseMode = false;

  /// 当前显示的补齐图形（由准星对准的线段触发识别，纯派生状态；
  /// 擦掉用户线段后图形不成立，补边自动消失）。
  List<ArShape> _displayedShapes = [];
  String _displayedShapeKey = '';
  List<String> _shapeNodeNames = [];
  bool _shapeSyncInFlight = false;
  bool _placing = false;
  bool _previewInFlight = false;
  Timer? _previewTimer;

  @override
  void dispose() {
    _previewTimer?.cancel();
    _controller?.dispose();
    super.dispose();
  }

  String _idleHint() => _eraseMode
      ? '橡皮擦：把十字对准一条线段，按圆钮擦掉'
      : (_measurement.isEmpty
          ? '把十字对准要量的点，按下面圆钮'
          : '再对准下一个点，按圆钮');

  void _onARKitViewCreated(ARKitController controller) {
    _controller = controller;
    controller.onCameraDidChangeTrackingState = (state, reason) {
      if (!mounted) return;
      setState(() {
        switch (state) {
          case ARTrackingState.notAvailable:
            _hint = '此设备不支持 AR 测距';
          case ARTrackingState.limited:
            _hint = '移动手机，寻找有纹理的平面';
          case ARTrackingState.normal:
            _hint = _idleHint();
        }
      });
    };
    controller.onError = (message) {
      if (!mounted) return;
      setState(() => _error = message ?? 'AR 会话出错，请返回重进');
    };
    controller.onSessionWasInterrupted = () {
      if (!mounted) return;
      setState(() => _hint = 'AR 会话被打断，正在恢复…');
    };
    controller.onSessionInterruptionEnded = () {
      if (!mounted) return;
      setState(() => _hint = _idleHint());
    };
    setState(() => _ready = true);
    // 准星状态轮询：每 300ms 对屏幕中心做一次命中测试，
    // 有没有打到东西、落点吸没吸住角点、靠没靠上端点，都反映在准星颜色上。
    _previewTimer =
        Timer.periodic(const Duration(milliseconds: 300), (_) {
      _updateReticle();
    });
    _updateReticle();
  }

  /// 屏幕中心命中测试 + 吸附，更新准星状态；特征点只在后台算，不显示。
  Future<void> _updateReticle() async {
    final controller = _controller;
    if (controller == null || !_ready || _previewInFlight) return;
    _previewInFlight = true;
    try {
      final hits = await controller.performHitTest(x: 0.5, y: 0.5);
      final snap = snapCenterHit(_toCandidates(hits));
      final state = snap == null
          ? _ReticleState.noHit
          : findEndpointSnapTarget(
                      snap.position, _measurement.completedEndpoints) !=
                  null
              ? _ReticleState.endpointSnapped
              : snap.snapped
                  ? _ReticleState.cornerSnapped
                  : _ReticleState.hit;
      if (!mounted) return;
      if (state != _reticle) {
        setState(() => _reticle = state);
      }
      // 准星停在线段上时识别图形：以准星命中的点为锚，找最近的用户线段，
      // 只补齐包含这条线的图形；准星挪开，补边就消失。
      final aimed = snap == null
          ? null
          : _measurement.findSegmentNear(snap.position);
      final shapes = aimed == null
          ? <ArShape>[]
          : recognizeShapes(_measurement.completedSegments)
              .where((s) => s.sourceSegmentIds.contains(aimed.id))
              .toList();
      _syncShapeNodes(shapes);
    } catch (_) {
      // 偶发失败不管，下一次轮询再试。
    } finally {
      _previewInFlight = false;
    }
  }

  /// 同步补齐图形的显示：补边画成琥珀色线（和用户量的白线区分），
  /// 面积标签放在图形中心；图形集合没变就不动，避免每 300ms 重画闪烁。
  /// 补边是派生状态，不进 ArMeasurement：用户线段被擦掉后图形不成立，
  /// 补边跟着消失；橡皮擦只删用户线段，从不直接删补边。
  Future<void> _syncShapeNodes(
    List<ArShape> shapes, {
    bool force = false,
  }) async {
    final key = shapes
        .map(
          (s) =>
              '${s.kind}:${s.corners.map((c) => '${c.x.toStringAsFixed(3)},${c.y.toStringAsFixed(3)},${c.z.toStringAsFixed(3)}').join('|')}',
        )
        .join(';');
    if (!force && key == _displayedShapeKey) return;
    if (_shapeSyncInFlight) return;
    _shapeSyncInFlight = true;
    try {
      final controller = _controller;
      if (controller != null) {
        for (final name in _shapeNodeNames) {
          await controller.remove(name);
        }
      }
      _shapeNodeNames = [];
      _displayedShapes = shapes;
      _displayedShapeKey = key;
      if (controller != null) {
        for (var i = 0; i < shapes.length; i++) {
          final shape = shapes[i];
          for (var j = 0; j < shape.missingEdges.length; j++) {
            final edge = shape.missingEdges[j];
            final name = 'shape_${i}_edge_$j';
            await controller.add(
              ARKitNode(
                geometry: ARKitLine(
                  fromVector: vector.Vector3(
                    edge.from.x,
                    edge.from.y,
                    edge.from.z,
                  ),
                  toVector: vector.Vector3(
                    edge.to.x,
                    edge.to.y,
                    edge.to.z,
                  ),
                  materials: [
                    ARKitMaterial(
                      lightingModelName: ARKitLightingModel.constant,
                      diffuse: ARKitMaterialProperty.color(Colors.amber),
                    ),
                  ],
                ),
                name: name,
              ),
            );
            _shapeNodeNames.add(name);
          }
          final cx =
              shape.corners.fold(0.0, (sum, p) => sum + p.x) / 4;
          final cy =
              shape.corners.fold(0.0, (sum, p) => sum + p.y) / 4;
          final cz =
              shape.corners.fold(0.0, (sum, p) => sum + p.z) / 4;
          final areaName = 'shape_${i}_area';
          await controller.add(
            ARKitNode(
              geometry: ARKitText(
                text:
                    '${shapeKindLabel(shape.kind)} ${formatArArea(shape.areaSquareMeters, _unit)}',
                extrusionDepth: 1,
                materials: [
                  ARKitMaterial(
                    lightingModelName: ARKitLightingModel.constant,
                    diffuse: ARKitMaterialProperty.color(Colors.amber),
                  ),
                ],
              ),
              position: vector.Vector3(cx, cy + 0.01, cz),
              scale: vector.Vector3.all(0.0015),
              name: areaName,
            ),
          );
          _shapeNodeNames.add(areaName);
        }
      }
      if (mounted) setState(() {});
    } finally {
      _shapeSyncInFlight = false;
    }
  }

  List<HitCandidate> _toCandidates(List<ARKitTestResult> hits) {
    return hits.map((h) {
      final column = h.worldTransform.getColumn(3);
      return HitCandidate(
        type: h.type.name,
        position: ArPoint(column.x, column.y, column.z),
      );
    }).toList();
  }

  /// 底部圆钮：量测模式放点，橡皮擦模式擦线段。
  Future<void> _onCapturePressed() async {
    if (_eraseMode) {
      await _onErasePressed();
      return;
    }
    final controller = _controller;
    if (controller == null || !_ready || _placing) return;
    setState(() => _placing = true);
    try {
      final hits = await controller.performHitTest(x: 0.5, y: 0.5);
      final snap = snapCenterHit(_toCandidates(hits));
      if (snap == null) return;
      // 先棱角吸附，再端点靠拢：离已有端点非常近就靠过去共用端点。
      final endpoint = findEndpointSnapTarget(
        snap.position,
        _measurement.completedEndpoints,
      );
      await _addPoint(endpoint ?? snap.position);
    } finally {
      if (mounted) setState(() => _placing = false);
    }
  }

  /// 橡皮擦：擦掉十字对准的那条线段，其他线段不动。
  Future<void> _onErasePressed() async {
    final controller = _controller;
    if (controller == null || !_ready || _placing) return;
    setState(() => _placing = true);
    try {
      final hits = await controller.performHitTest(x: 0.5, y: 0.5);
      final best = selectBestHitIndex(hits.map((h) => h.type.name).toList());
      if (best < 0) return;
      final column = hits[best].worldTransform.getColumn(3);
      final target = _measurement.findSegmentNear(
        ArPoint(column.x, column.y, column.z),
      );
      if (target == null) {
        if (mounted) setState(() => _hint = '没对准线段，挪一下十字再试');
        return;
      }
      _measurement.removeSegment(target.id);
      await _removeSegmentNodes(target.id);
      if (mounted) {
        setState(() {
          _hint = _measurement.completedSegments.isEmpty
              ? '已擦掉，画面上没有线段了'
              : '已擦掉一条线段';
        });
      }
    } finally {
      if (mounted) setState(() => _placing = false);
    }
  }

  Future<void> _removeSegmentNodes(int segmentId) async {
    final controller = _controller;
    if (controller == null) return;
    await controller.remove('seg_${segmentId}_a');
    await controller.remove('seg_${segmentId}_b');
    await controller.remove('seg_${segmentId}_line');
    await controller.remove('seg_${segmentId}_label');
  }

  /// 测量点的小白球（每次新建几何对象，两个节点不共用）。
  ARKitNode _ballNode(ArPoint position, String name) {
    return ARKitNode(
      geometry: ARKitSphere(
        radius: 0.008,
        materials: [
          ARKitMaterial(
            lightingModelName: ARKitLightingModel.constant,
            diffuse: ARKitMaterialProperty.color(Colors.white),
          ),
        ],
      ),
      position: vector.Vector3(position.x, position.y, position.z),
      name: name,
    );
  }

  /// 放一个点：第一个点是待定点（只画白球）；第二个点与它成段，
  /// 画出整条线段 + 距离标签，第三个点重新开始量下一条。
  Future<void> _addPoint(ArPoint position) async {
    final controller = _controller;
    final segment = _measurement.addPoint(position);
    if (controller != null) {
      if (segment == null) {
        await controller.add(_ballNode(position, 'pending_point'));
      } else {
        await controller.remove('pending_point');
        await controller.add(_ballNode(segment.from, 'seg_${segment.id}_a'));
        await controller.add(_ballNode(segment.to, 'seg_${segment.id}_b'));
        await controller.add(
          ARKitNode(
            geometry: ARKitLine(
              fromVector: vector.Vector3(
                segment.from.x,
                segment.from.y,
                segment.from.z,
              ),
              toVector: vector.Vector3(
                segment.to.x,
                segment.to.y,
                segment.to.z,
              ),
              materials: [
                ARKitMaterial(
                  lightingModelName: ARKitLightingModel.constant,
                  diffuse: ARKitMaterialProperty.color(Colors.white),
                ),
              ],
            ),
            name: 'seg_${segment.id}_line',
          ),
        );
        await _addLabel(segment);
      }
    }
    if (!mounted) return;
    setState(() {
      _hint = _idleHint();
    });
  }

  Future<void> _addLabel(ArSegment segment) async {
    final controller = _controller;
    if (controller == null) return;
    final mid = segment.from.midpoint(segment.to);
    await controller.add(
      ARKitNode(
        geometry: ARKitText(
          text: formatArDistance(segment.meters, _unit),
          extrusionDepth: 1,
          materials: [
            ARKitMaterial(
              lightingModelName: ARKitLightingModel.constant,
              diffuse: ARKitMaterialProperty.color(Colors.white),
            ),
          ],
        ),
        position: vector.Vector3(mid.x, mid.y + 0.01, mid.z),
        scale: vector.Vector3.all(0.0015),
        name: 'seg_${segment.id}_label',
      ),
    );
  }

  Future<void> _refreshLabels() async {
    final controller = _controller;
    if (controller == null) return;
    for (final segment in _measurement.completedSegments) {
      await controller.remove('seg_${segment.id}_label');
      await _addLabel(segment);
    }
  }

  void _toggleUnit() {
    setState(() {
      _unit = _unit == RulerUnit.cm ? RulerUnit.inch : RulerUnit.cm;
    });
    _refreshLabels();
    _syncShapeNodes(_displayedShapes, force: true);
  }

  void _toggleEraseMode() {
    setState(() {
      _eraseMode = !_eraseMode;
      _hint = _idleHint();
    });
  }

  /// 撤销上一个还没成段的点；已完成的线段只能用橡皮擦删。
  Future<void> _undo() async {
    if (!_measurement.hasPendingPoint) return;
    _measurement.undo();
    await _controller?.remove('pending_point');
    if (!mounted) return;
    setState(() => _hint = _idleHint());
  }

  Future<void> _clear() async {
    final controller = _controller;
    final segments = _measurement.completedSegments;
    final hadPending = _measurement.hasPendingPoint;
    _measurement.clear();
    if (controller != null) {
      if (hadPending) await controller.remove('pending_point');
      for (final segment in segments) {
        await _removeSegmentNodes(segment.id);
      }
    }
    if (!mounted) return;
    setState(() {
      _eraseMode = false;
      _hint = _idleHint();
    });
  }

  @override
  Widget build(BuildContext context) {
    final last = _measurement.lastSegmentMeters;
    final total = _measurement.totalMeters;
    final canCapture =
        _ready && _reticle != _ReticleState.noHit && !_placing;
    final reticleColor = switch (_reticle) {
      _ReticleState.noHit => Colors.white54,
      _ReticleState.hit => Colors.white,
      _ReticleState.cornerSnapped => Colors.amber,
      _ReticleState.endpointSnapped => Colors.greenAccent,
    };
    final reticleSize =
        (_reticle == _ReticleState.cornerSnapped ||
                _reticle == _ReticleState.endpointSnapped)
            ? 32.0
            : 26.0;
    return Scaffold(
      appBar: AppBar(
        title: const Text('AR 尺'),
        actions: [
          TextButton(
            onPressed: _ready ? _toggleUnit : null,
            child: Text(
              _unit == RulerUnit.cm ? '厘米' : '英寸',
              style: const TextStyle(color: Colors.white),
            ),
          ),
        ],
      ),
      body: _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  'AR 打不开：$_error\n\nAR 测距只能在真机上用，请确认已允许相机权限。',
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : Stack(
              children: [
                ARKitSceneView(
                  enableTapRecognizer: false,
                  planeDetection: ARPlaneDetection.horizontalAndVertical,
                  showFeaturePoints: false,
                  onARKitViewCreated: _onARKitViewCreated,
                ),
                // 中央十字准星：没打到东西是灰的，打到了是白的，
                // 吸住角点变黄色，靠上已有端点变绿色。
                Center(
                  child: IgnorePointer(
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 150),
                      child: Icon(
                        Icons.add,
                        color: reticleColor,
                        size: reticleSize,
                      ),
                    ),
                  ),
                ),
                // 底部信息条 + 圆钮
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: Container(
                    color: Colors.black54,
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _hint,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          last == null
                              ? '还没有测量结果'
                              : '本段 ${formatArDistance(last, _unit)}'
                                  '　共 ${formatArDistance(total, _unit)}',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        if (_displayedShapes.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              _displayedShapes
                                  .map(
                                    (s) =>
                                        '${shapeKindLabel(s.kind)}面积 ${formatArArea(s.areaSquareMeters, _unit)}',
                                  )
                                  .join('　'),
                              style: const TextStyle(
                                color: Colors.amber,
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        const SizedBox(height: 12),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            IconButton(
                              onPressed: _measurement.hasPendingPoint
                                  ? _undo
                                  : null,
                              icon: const Icon(Icons.undo),
                              color: Colors.white,
                              tooltip: '撤销',
                            ),
                            const SizedBox(width: 20),
                            // 选点圆钮：照苹果测距仪的大圆钮，白圈白芯；
                            // 橡皮擦模式变红色，表示这一按是擦掉。
                            GestureDetector(
                              onTap: canCapture ? _onCapturePressed : null,
                              child: Opacity(
                                opacity: canCapture ? 1.0 : 0.4,
                                child: Container(
                                  width: 72,
                                  height: 72,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: _eraseMode
                                          ? Colors.red
                                          : Colors.white,
                                      width: 3,
                                    ),
                                  ),
                                  child: Center(
                                    child: Container(
                                      width: 56,
                                      height: 56,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: _eraseMode
                                            ? Colors.red
                                            : Colors.white,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 20),
                            IconButton(
                              onPressed: _measurement.isEmpty ? null : _clear,
                              icon: const Icon(Icons.delete_outline),
                              color: Colors.white,
                              tooltip: '清除',
                            ),
                            const SizedBox(width: 20),
                            IconButton(
                              onPressed:
                                  _measurement.completedSegments.isEmpty
                                      ? null
                                      : _toggleEraseMode,
                              icon: const Icon(Icons.cleaning_services),
                              color: _eraseMode ? Colors.red : Colors.white,
                              tooltip: '橡皮擦',
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}
