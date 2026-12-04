import 'package:arkit_plugin/arkit_plugin.dart';
import 'package:flutter/material.dart';
import 'package:vector_math/vector_math_64.dart' as vector;

import 'ar_measure_model.dart';
import 'ruler_painter.dart';

/// AR 尺：照着苹果官方“测距仪”抄。
/// 点一下放一个点，相邻两点之间拉线并显示距离；可连续加点、撤销、清除。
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

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  void _onARKitViewCreated(ARKitController controller) {
    _controller = controller;
    controller.onARTap = _onARTap;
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
                ? '点一下屏幕，放第一个点'
                : '再点一下，放下一个点';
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
      setState(() => _hint = '点一下屏幕，放一个点');
    };
    setState(() => _ready = true);
  }

  Future<void> _onARTap(List<ARKitTestResult> hits) async {
    final controller = _controller;
    if (controller == null || hits.isEmpty) return;
    final best = selectBestHitIndex(
      hits.map((h) => h.type.name).toList(),
    );
    if (best < 0) return;
    final column = hits[best].worldTransform.getColumn(3);
    final position = ArPoint(column.x, column.y, column.z);
    final index = _measurement.points.length;
    _measurement.addPoint(position);

    // 点：白色小球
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
    if (!mounted) return;
    setState(() {
      _hint = '再点一下，继续量';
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
          ? '点一下屏幕，放第一个点'
          : '再点一下，继续量';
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
    setState(() => _hint = '点一下屏幕，放第一个点');
  }

  @override
  Widget build(BuildContext context) {
    final last = _measurement.lastSegmentMeters;
    final total = _measurement.totalMeters;
    return Scaffold(
      appBar: AppBar(title: const Text('AR 尺')),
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
                  enableTapRecognizer: true,
                  planeDetection: ARPlaneDetection.horizontalAndVertical,
                  showFeaturePoints: true,
                  onARKitViewCreated: _onARKitViewCreated,
                ),
                // 中心准星
                const Center(
                  child: IgnorePointer(
                    child: Icon(
                      Icons.add,
                      color: Colors.white,
                      size: 24,
                    ),
                  ),
                ),
                // 底部信息条
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: Container(
                    color: Colors.black54,
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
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
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: Colors.white,
                                  side: const BorderSide(color: Colors.white),
                                ),
                                onPressed: _measurement.points.isEmpty
                                    ? null
                                    : _undo,
                                child: const Text('撤销'),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: Colors.white,
                                  side: const BorderSide(color: Colors.white),
                                ),
                                onPressed: _measurement.points.isEmpty
                                    ? null
                                    : _clear,
                                child: const Text('清除'),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: Colors.white,
                                  side: const BorderSide(color: Colors.white),
                                ),
                                onPressed: !_ready
                                    ? null
                                    : () {
                                        setState(() {
                                          _unit = _unit == RulerUnit.cm
                                              ? RulerUnit.inch
                                              : RulerUnit.cm;
                                        });
                                        _refreshLabels();
                                      },
                                child: Text(
                                  _unit == RulerUnit.cm ? '厘米' : '英寸',
                                ),
                              ),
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
