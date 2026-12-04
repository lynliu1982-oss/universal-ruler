import 'package:device_info_plus/device_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ppi_table.dart';

/// 手动校准值在 SharedPreferences 里的键。
const String kCalibratedPxPerMmKey = 'cal_px_per_mm';

/// 型号查不到、又没校准过时的默认值（iPhone 460ppi @3x 约 6.04，仅作兜底）。
const double kDefaultPxPerMm = 6.0;

/// 银行卡长边标准尺寸（ISO/IEC 7810 ID-1：85.60mm）。
const double kBankCardMm = 85.6;

enum RulerSource { auto, manual, fallback }

extension RulerSourceLabel on RulerSource {
  String get label {
    switch (this) {
      case RulerSource.auto:
        return '自动识别（按型号查 PPI）';
      case RulerSource.manual:
        return '手动校准（银行卡）';
      case RulerSource.fallback:
        return '默认值（型号未识别，请校准）';
    }
  }
}

class RulerCalibration {
  const RulerCalibration({
    required this.pxPerMm,
    required this.source,
    this.modelIdentifier,
    this.modelName,
    this.ppi,
    this.devicePixelRatio,
  });

  /// 每毫米对应的逻辑像素（Flutter 布局单位）。
  final double pxPerMm;
  final RulerSource source;
  final String? modelIdentifier;
  final String? modelName;
  final double? ppi;
  final double? devicePixelRatio;
}

/// 逻辑像素每毫米 = (PPI / devicePixelRatio) / 25.4。
///
/// 物理像素每毫米是 PPI / 25.4；Flutter 的逻辑像素 = 物理像素 / devicePixelRatio。
double pxPerMmFromPpi(double ppi, double devicePixelRatio) {
  if (ppi <= 0 || devicePixelRatio <= 0) return kDefaultPxPerMm;
  return (ppi / devicePixelRatio) / 25.4;
}

class RulerService {
  /// 优先级：手动校准值 > 型号查表 > 默认值。
  Future<RulerCalibration> load(double devicePixelRatio) async {
    final prefs = await SharedPreferences.getInstance();
    final manual = prefs.getDouble(kCalibratedPxPerMmKey);

    String? machine;
    try {
      final iosInfo = await DeviceInfoPlugin().iosInfo;
      machine = iosInfo.utsname.machine;
    } catch (_) {
      machine = null;
    }
    final model = machine == null ? null : iphonePpiTable[machine];

    if (manual != null && manual > 0) {
      return RulerCalibration(
        pxPerMm: manual,
        source: RulerSource.manual,
        modelIdentifier: machine,
        modelName: model?.name,
        ppi: model?.ppi,
        devicePixelRatio: devicePixelRatio,
      );
    }
    if (model != null) {
      return RulerCalibration(
        pxPerMm: pxPerMmFromPpi(model.ppi, devicePixelRatio),
        source: RulerSource.auto,
        modelIdentifier: machine,
        modelName: model.name,
        ppi: model.ppi,
        devicePixelRatio: devicePixelRatio,
      );
    }
    return RulerCalibration(
      pxPerMm: kDefaultPxPerMm,
      source: RulerSource.fallback,
      modelIdentifier: machine,
      modelName: model?.name,
      ppi: model?.ppi,
      devicePixelRatio: devicePixelRatio,
    );
  }

  Future<void> saveManual(double pxPerMm) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(kCalibratedPxPerMmKey, pxPerMm);
  }

  Future<void> clearManual() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(kCalibratedPxPerMmKey);
  }
}
