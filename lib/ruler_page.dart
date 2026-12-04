import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'ruler_painter.dart';
import 'ruler_service.dart';

/// 屏幕尺 v1：横向直尺 + 型号自动识别 + 银行卡校准兜底。简单版，不做美化。
/// 进页面时自动转横屏，标尺铺满手机长边；退出时回到竖屏。
class RulerPage extends StatefulWidget {
  const RulerPage({super.key});

  @override
  State<RulerPage> createState() => _RulerPageState();
}

class _RulerPageState extends State<RulerPage> {
  final RulerService _service = RulerService();
  RulerCalibration? _cal;
  RulerUnit _unit = RulerUnit.cm;
  double? _previewPxPerMm;
  bool _loading = true;
  bool _didLoad = false;

  double get _pxPerMm => _previewPxPerMm ?? _cal?.pxPerMm ?? kDefaultPxPerMm;

  @override
  void initState() {
    super.initState();
    // 只放开横屏两个方向：进页面就自动转横屏；AR 页和首页不受影响，
    // 它们只在竖屏方向下打开（退出本页时下面 dispose 会恢复竖屏）。
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
  }

  @override
  void dispose() {
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_didLoad) {
      _didLoad = true;
      _load();
    }
  }

  Future<void> _load() async {
    final dpr = MediaQuery.of(context).devicePixelRatio;
    final cal = await _service.load(dpr);
    if (!mounted) return;
    setState(() {
      _cal = cal;
      _previewPxPerMm = null;
      _loading = false;
    });
  }

  Future<void> _saveCalibration() async {
    await _service.saveManual(_pxPerMm);
    await _load();
  }

  Future<void> _resetCalibration() async {
    await _service.clearManual();
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('屏幕尺')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // 直尺
                  Container(
                    decoration: const BoxDecoration(
                      border: Border(
                        bottom: BorderSide(color: Colors.black, width: 1),
                      ),
                    ),
                    child: CustomPaint(
                      size: const Size(double.infinity, 110),
                      painter: RulerPainter(
                        pxPerMm: _pxPerMm,
                        unit: _unit,
                      ),
                    ),
                  ),
                  const Padding(
                    padding: EdgeInsets.all(12),
                    child: Text(
                      '把实物贴到屏幕上沿，对着刻度读数。',
                      style: TextStyle(fontSize: 14),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: _unit == RulerUnit.cm
                                ? null
                                : () => setState(() => _unit = RulerUnit.cm),
                            child: const Text('厘米'),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: OutlinedButton(
                            onPressed: _unit == RulerUnit.inch
                                ? null
                                : () =>
                                    setState(() => _unit = RulerUnit.inch),
                            child: const Text('英寸'),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  // 当前参数
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('型号标识：${_cal?.modelIdentifier ?? '未知'}'),
                        Text('机型：${_cal?.modelName ?? '未知（不在 PPI 表里）'}'),
                        Text(
                          'PPI：${_cal?.ppi == null ? '未知' : _cal!.ppi!.toStringAsFixed(0)}',
                        ),
                        Text(
                          'devicePixelRatio：${_cal?.devicePixelRatio?.toStringAsFixed(2) ?? '未知'}',
                        ),
                        Text('每毫米逻辑像素：${_pxPerMm.toStringAsFixed(2)}'),
                        Text('来源：${_cal?.source.label ?? ''}'),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  // 银行卡校准
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          '校准：银行卡长边 85.6mm',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                        const Text(
                          '拖滑块，让下面蓝线的长度等于一张银行卡的长边。校准后点保存，下次直接用。',
                        ),
                        const SizedBox(height: 8),
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Container(
                            height: 10,
                            width: _pxPerMm * kBankCardMm,
                            color: Colors.blue,
                          ),
                        ),
                        Slider(
                          value: _pxPerMm.clamp(4.0, 8.0).toDouble(),
                          min: 4.0,
                          max: 8.0,
                          divisions: 400,
                          label: _pxPerMm.toStringAsFixed(2),
                          onChanged: (v) =>
                              setState(() => _previewPxPerMm = v),
                        ),
                        Row(
                          children: [
                            Expanded(
                              child: ElevatedButton(
                                onPressed: _saveCalibration,
                                child: const Text('保存校准'),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: OutlinedButton(
                                onPressed: _resetCalibration,
                                child: const Text('恢复自动识别'),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                ],
              ),
            ),
    );
  }
}
