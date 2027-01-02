import Foundation
import UIKit

/// 手动校准值在 UserDefaults 里的键（与 Flutter 版 SharedPreferences 的键同名，
/// 老用户升级后已保存的校准值能继续用）。
let kCalibratedPxPerMmKey = "cal_px_per_mm"

/// 型号查不到、又没校准过时的默认值（iPhone 460ppi @3x 约 6.04，仅作兜底）。
let kDefaultPxPerMm: Double = 6.0

/// 银行卡长边标准尺寸（ISO/IEC 7810 ID-1：85.60mm）。
let kBankCardMm: Double = 85.6

enum RulerUnit: String, CaseIterable, Identifiable {
    case cm
    case inch

    // Retain the original key so existing screen-ruler preferences carry over.
    static let inchesKey = "screenRulerUsesInches"
    static func preferred(_ defaults: UserDefaults = .standard,
                          locale: Locale = .autoupdatingCurrent) -> RulerUnit {
        RulerUnitPreference.saved(defaults).unit(for: locale)
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cm: return "厘米"
        case .inch: return "英寸"
        }
    }
}

/// A user override wins over regional conventions; app language is independent.
enum RulerUnitPreference: String {
    case system, metric, imperial

    static let key = "rulerUnitPreference"

    static func saved(_ defaults: UserDefaults = .standard) -> Self {
        if let raw = defaults.string(forKey: key), let preference = Self(rawValue: raw) {
            return preference
        }
        // Preserve existing explicit selections on upgrade. New installs follow region.
        if let legacy = defaults.object(forKey: RulerUnit.inchesKey) as? Bool {
            return legacy ? .imperial : .metric
        }
        return .system
    }

    func unit(for locale: Locale) -> RulerUnit {
        switch self {
        case .metric: return .cm
        case .imperial: return .inch
        case .system:
            switch locale.region?.identifier {
            case "US": return .inch
            case "GB", "CA": return .cm
            default: return locale.measurementSystem == .us ? .inch : .cm
            }
        }
    }

    func heightUnit(for locale: Locale) -> RulerUnit {
        if self == .system, let region = locale.region?.identifier,
           ["GB", "CA"].contains(region) {
            return .inch
        }
        return unit(for: locale)
    }

    static func formatHeight(_ meters: Double, defaults: UserDefaults = .standard,
                             locale: Locale = .autoupdatingCurrent) -> String {
        if saved(defaults).heightUnit(for: locale) == .inch {
            let totalInches = Int((meters / 0.0254).rounded())
            return "\(totalInches / 12)′ \(totalInches % 12)″"
        }
        return String(format: "%.0f cm", meters * 100)
    }
}

enum RulerSource {
    case auto
    case manual
    case fallback

    var label: String {
        switch self {
        case .auto: return "自动识别（按型号查 PPI）"
        case .manual: return "手动校准（银行卡）"
        case .fallback: return "默认值（型号未识别，请校准）"
        }
    }
}

struct RulerCalibration {
    /// 每毫米对应的逻辑点数（UIKit point / 毫米）。
    let pxPerMm: Double
    let source: RulerSource
    let modelIdentifier: String?
    let modelName: String?
    let ppi: Double?
    let devicePixelRatio: Double?
}

/// iPhone 型号标识（`utsname.machine`，如 `iPhone17,2`）→ 机型名与 Apple 标称 PPI。
///
/// 从 Flutter 版 lib/ppi_table.dart 原样移植（28 条）。
/// 标识来源：libimobiledevice 设备库 / Lirum Labs 标识表（2025–2026 年机型已核对：
/// iPhone18,1 = 17 Pro、iPhone18,2 = 17 Pro Max、iPhone18,3 = 17、iPhone18,4 = Air、
/// iPhone18,5 = 17e；iPhone17,5 = 16e）。
/// PPI 来源：Apple 各机型技术规格页（标称值；与实测像素算出的值差 <0.5%，可忽略）。
struct IphoneModel {
    let name: String
    let ppi: Double
}

let iphonePpiTable: [String: IphoneModel] = [
    // iPhone SE（第 2 / 3 代）
    "iPhone12,8": IphoneModel(name: "iPhone SE (第 2 代)", ppi: 326),
    "iPhone14,6": IphoneModel(name: "iPhone SE (第 3 代)", ppi: 326),
    // iPhone 12
    "iPhone13,1": IphoneModel(name: "iPhone 12 mini", ppi: 476),
    "iPhone13,2": IphoneModel(name: "iPhone 12", ppi: 460),
    "iPhone13,3": IphoneModel(name: "iPhone 12 Pro", ppi: 460),
    "iPhone13,4": IphoneModel(name: "iPhone 12 Pro Max", ppi: 458),
    // iPhone 13
    "iPhone14,4": IphoneModel(name: "iPhone 13 mini", ppi: 476),
    "iPhone14,5": IphoneModel(name: "iPhone 13", ppi: 460),
    "iPhone14,2": IphoneModel(name: "iPhone 13 Pro", ppi: 460),
    "iPhone14,3": IphoneModel(name: "iPhone 13 Pro Max", ppi: 458),
    // iPhone 14
    "iPhone14,7": IphoneModel(name: "iPhone 14", ppi: 460),
    "iPhone14,8": IphoneModel(name: "iPhone 14 Plus", ppi: 458),
    "iPhone15,2": IphoneModel(name: "iPhone 14 Pro", ppi: 460),
    "iPhone15,3": IphoneModel(name: "iPhone 14 Pro Max", ppi: 460),
    // iPhone 15
    "iPhone15,4": IphoneModel(name: "iPhone 15", ppi: 460),
    "iPhone15,5": IphoneModel(name: "iPhone 15 Plus", ppi: 460),
    "iPhone16,1": IphoneModel(name: "iPhone 15 Pro", ppi: 460),
    "iPhone16,2": IphoneModel(name: "iPhone 15 Pro Max", ppi: 460),
    // iPhone 16
    "iPhone17,3": IphoneModel(name: "iPhone 16", ppi: 460),
    "iPhone17,4": IphoneModel(name: "iPhone 16 Plus", ppi: 460),
    "iPhone17,1": IphoneModel(name: "iPhone 16 Pro", ppi: 460),
    "iPhone17,2": IphoneModel(name: "iPhone 16 Pro Max", ppi: 460),
    "iPhone17,5": IphoneModel(name: "iPhone 16e", ppi: 460),
    // iPhone 17
    "iPhone18,3": IphoneModel(name: "iPhone 17", ppi: 460),
    "iPhone18,4": IphoneModel(name: "iPhone Air", ppi: 460),
    "iPhone18,1": IphoneModel(name: "iPhone 17 Pro", ppi: 460),
    "iPhone18,2": IphoneModel(name: "iPhone 17 Pro Max", ppi: 460),
    "iPhone18,5": IphoneModel(name: "iPhone 17e", ppi: 460),
]

/// 逻辑点数每毫米 = (PPI / scale) / 25.4。
///
/// 物理像素每毫米是 PPI / 25.4；UIKit 的逻辑点 = 物理像素 / scale。
/// Flutter 的 devicePixelRatio 在 iOS 上就是 UIScreen.scale，公式与 Flutter 版一致。
func pxPerMmFromPpi(_ ppi: Double, scale: Double) -> Double {
    guard ppi > 0, scale > 0 else { return kDefaultPxPerMm }
    return (ppi / scale) / 25.4
}

/// 两条测量线之间的距离（毫米）：屏幕点数差 / 每毫米点数（构建 40）。
func rulerLineDistanceMm(y1: CGFloat, y2: CGFloat, pxPerMm: Double) -> Double {
    guard pxPerMm > 0 else { return 0 }
    return Double(abs(y2 - y1)) / pxPerMm
}

/// 四分之一转的对齐规则：竖握可以使用任意一条边；平放仅接近零度。
/// ±180° 属于同一方向，越过角度表示的边界不会重复触发对齐。
func rulerLevelAligned(angle: Double, allowsQuarterTurns: Bool) -> Bool {
    guard angle.isFinite else { return false }
    let alignedAngle = allowsQuarterTurns ? (angle / 90).rounded() * 90 : 0
    return abs(angle - alignedAngle) < 0.5
}

/// 当前设备的型号标识（`utsname.machine`，如 `iPhone17,2`）。
func currentMachineIdentifier() -> String? {
    var systemInfo = utsname()
    guard uname(&systemInfo) == 0 else { return nil }
    let mirror = Mirror(reflecting: systemInfo.machine)
    let identifier = mirror.children.reduce("") { id, element in
        guard let value = element.value as? Int8, value != 0 else { return id }
        return id + String(UnicodeScalar(UInt8(value)))
    }
    return identifier.isEmpty ? nil : identifier
}

/// 手机尺的校准状态：优先级 手动校准值 > 型号查表 > 默认值（与 Flutter 版一致）。
final class RulerModel: ObservableObject {
    @Published private(set) var calibration: RulerCalibration

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.calibration = Self.load(defaults: defaults)
    }

    private static func load(defaults: UserDefaults) -> RulerCalibration {
        let scale = Double(UIScreen.main.scale)
        let machine = currentMachineIdentifier()
        let model = machine.flatMap { iphonePpiTable[$0] }

        let manual = defaults.object(forKey: kCalibratedPxPerMmKey) as? Double
        if let manual, manual > 0 {
            return RulerCalibration(
                pxPerMm: manual,
                source: .manual,
                modelIdentifier: machine,
                modelName: model?.name,
                ppi: model?.ppi,
                devicePixelRatio: scale
            )
        }
        if let model {
            return RulerCalibration(
                pxPerMm: pxPerMmFromPpi(model.ppi, scale: scale),
                source: .auto,
                modelIdentifier: machine,
                modelName: model.name,
                ppi: model.ppi,
                devicePixelRatio: scale
            )
        }
        return RulerCalibration(
            pxPerMm: kDefaultPxPerMm,
            source: .fallback,
            modelIdentifier: machine,
            modelName: nil,
            ppi: nil,
            devicePixelRatio: scale
        )
    }

    func reload() {
        calibration = Self.load(defaults: defaults)
    }

    func saveManual(_ pxPerMm: Double) {
        defaults.set(pxPerMm, forKey: kCalibratedPxPerMmKey)
        reload()
    }

    func clearManual() {
        defaults.removeObject(forKey: kCalibratedPxPerMmKey)
        reload()
    }
}


/// A local usage window, separate from the verified StoreKit entitlement.
enum RulerAccessPolicy {
    static let freeWindow: TimeInterval = 7 * 24 * 60 * 60

    static func requiresSubscription(firstSeen: Date?, now: Date, isMember: Bool) -> Bool {
        guard !isMember, let firstSeen else { return false }
        return now.timeIntervalSince(firstSeen) >= freeWindow
    }
}
