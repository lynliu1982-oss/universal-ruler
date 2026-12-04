import 'dart:async';

import 'package:arkit_plugin/arkit_plugin.dart';
import 'package:flutter/material.dart';
import 'package:vector_math/vector_math_64.dart' as vector;

import 'ar_measure_model.dart';
import 'ruler_painter.dart';

/// AR 尺：照着苹果官方“测距仪”抄。
/// 屏幕中央一个十字准星，底部圆钮按一下就在准星位置放一个点；
/// 准星对着角点（墙边、桌角、物体边缘）时会自动小幅吸附过去并变色。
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

  /// 准星当前状态：射线有没有打到东西、落点有没有吸住角点。
  bool _hasHit = false;
  bool _snapped = false;
  bool _placing = false;
  bool _previewInFlight = false;
  Timer? _previewTimer;

  @override
  void dispose() {
    _previewTimer?.cancel();
    _controller?.dispose();
    super.dispose();
  }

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
            _hint = _measurement.points.isEmpty
                ? '把十字对准要量的点，按下面圆钮'
                : '再对准下一个点，按圆钮';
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
      setState(() => _hint = '把十字对准要量的点，按下面圆钮');
    };
    setState(() => _ready = true);
    // 准星状态轮询：每 300ms 对屏幕中心做一次命中测试，
    // 有没有打到东西、落点吸没吸住角点，都反映在准星颜色上。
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
      final hasHit = snap != null;
      final snapped = snap?.snapped ?? false;
      if (!mounted) return;
      if (hasHit != _hasHit || snapped != _snapped) {
        setState(() {
          _hasHit = hasHit;
          _snapped = snapped;
        });
      }
    } catch (_) {
      // 偶发失败不管，下一次轮询再试。
    } finally {
      _previewInFlight = false;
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

  /// 底部圆钮：在准星位置放一个点（带吸附）。
  Future<void> _onCapturePressed() async {
    final controller = _controller;
    if (controller == null || !_ready || _placing) return;
    setState(() => _placing = true);
    try {
      final hits = await controller.performHitTest(x: 0.5, y: 0.5);
      final snap = snapCenterHit(_toCandidates(hits));
      if (snap == null) return;
      await _addPoint(snap.position);
    } finally {
      if (mounted) setState(() => _placing = false);
    }
  }

  Future<void> _addPoint(ArPoint position) async {
    final controller = _controller;
    final index = _measurement.points.length;
    _measurement.addPoint(position);

    // 点：白色小球
    if (controller != null) {
      await controller.add(
        ARKitNode(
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
          name: 'point_$index',
        ),
      );
      // 线 + 距离标签：连上一个点
      if (index > 0) {
        final prev = _measurement.points[index - 1];
        await controller.add(
          ARKitNode(
            geometry: ARKitLine(
              fromVector: vector.Vector3(prev.x, prev.y, prev.z),
              toVector: vector.Vector3(position.x, position.y, position.z),
              materials: [
                ARKitMaterial(
                  lightingModelName: ARKitLightingModel.constant,
                  diffuse: ARKitMaterialProperty.color(Colors.white),
                ),
              ],
            ),
            name: 'line_$index',
          ),
        );
        await _addLabel(index);
      }
    }
    if (!mounted) return;
    setState(() {
      _hint = '再对准下一个点，按圆钮';
    });
  }

  Future<void> _addLabel(int segmentIndex) async {
    final controller = _controller;
    if (controller == null) return;
    final segment = _measurement.segments[segmentIndex - 1];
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
        name: 'label_$segmentIndex',
      ),
    );
  }

  Future<void> _refreshLabels() async {
    final controller = _controller;
    if (controller == null) return;
    for (var i = 1; i < _measurement.points.length; i++) {
      await controller.remove('label_$i');
      await _addLabel(i);
    }
  }

  void _toggleUnit() {
    setState(() {
      _unit = _unit == RulerUnit.cm ? RulerUnit.inch : RulerUnit.cm;
    });
    _refreshLabels();
  }

  Future<void> _undo() async {
    final controller = _controller;
    if (_measurement.points.isEmpty) return;
    final index = _measurement.points.length - 1;
    _measurement.undo();
    if (controller != null) {
      await controller.remove('point_$index');
      if (index > 0) {
        await controller.remove('line_$index');
        await controller.remove('label_$index');
      }
    }
    if (!mounted) return;
    setState(() {
      _hint = _measurement.points.isEmpty
          ? '把十字对准要量的点，按下面圆钮'
          : '再对准下一个点，按圆钮';
    });
  }

  Future<void> _clear() async {
    final controller = _controller;
    final count = _measurement.points.length;
    _measurement.clear();
    if (controller != null) {
      for (var i = 0; i < count; i++) {
        await controller.remove('point_$i');
        if (i > 0) {
          await controller.remove('line_$i');
          await controller.remove('label_$i');
        }
      }
    }
    if (!mounted) return;
    setState(() => _hint = '把十字对准要量的点，按下面圆钮');
  }

  @override
  Widget build(BuildContext context) {
    final last = _measurement.lastSegmentMeters;
    final total = _measurement.totalMeters;
    final canCapture = _ready && _hasHit && !_placing;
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
                // 吸住角点变黄色放大，告诉用户这一按会落在角点上。
                Center(
                  child: IgnorePointer(
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 150),
                      child: Icon(
                        Icons.add,
                        color: _snapped
                            ? Colors.amber
                            : (_hasHit ? Colors.white : Colors.white54),
                        size: _snapped ? 32 : 26,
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
                        const SizedBox(height: 12),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            IconButton(
                              onPressed: _measurement.points.isEmpty
                                  ? null
                                  : _undo,
                              icon: const Icon(Icons.undo),
                              color: Colors.white,
                              tooltip: '撤销',
                            ),
                            const SizedBox(width: 28),
                            // 选点圆钮：照苹果测距仪的大圆钮，白圈白芯。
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
                                      color: Colors.white,
                                      width: 3,
                                    ),
                                  ),
                                  child: Center(
                                    child: Container(
                                      width: 56,
                                      height: 56,
                                      decoration: const BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 28),
                            IconButton(
                              onPressed: _measurement.points.isEmpty
                                  ? null
                                  : _clear,
                              icon: const Icon(Icons.delete_outline),
                              color: Colors.white,
                              tooltip: '清除',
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
