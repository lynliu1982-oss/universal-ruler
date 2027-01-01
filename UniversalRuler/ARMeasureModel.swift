import ARKit
import Combine
import CoreGraphics
import CoreVideo
import Foundation
import simd

/// 仅用于激光读数显示，不改变 AR 落点或实际测量值。
struct LaserReadoutSmoother {
    private(set) var value: Double?
    private var lastUpdate: TimeInterval = 0

    mutating func update(_ measurement: Double, at time: TimeInterval) -> Double? {
        guard measurement.isFinite, measurement > 0 else {
            reset()
            return nil
        }
        guard let previous = value else {
            value = measurement
            lastUpdate = time
            return measurement
        }
        let elapsed = time - lastUpdate
        guard elapsed >= 0.12 else { return previous }
        lastUpdate = time
        let difference = measurement - previous
        if abs(difference) > 0.20 {
            value = measurement
        } else if abs(difference) > 0.003 {
            value = previous + difference * (1 - exp(-elapsed / 0.32))
        }
        return value
    }

    mutating func reset() {
        value = nil
        lastUpdate = 0
    }
}

// MARK: - AR 尺纯逻辑层
//
// 本文件放全部可脱离 ARKit 会话单独推理的逻辑（点/向量运算、吸附、
// 图形识别、落点平滑与稳定、深度图采样与反投影）。
// ARMeasureView.swift 只负责：ARView 会话、每帧 raycast / 深度采样、
// RealityKit 实体同步、SwiftUI 覆盖层与手势。
//
// 内部距离统一用米；角度用度。

// MARK: 点与向量（SIMD3<Float> 即 ArPoint）

/// 世界坐标点（米）。直接用 SIMD3<Float>，与 ARKit / RealityKit 同构，
/// 不再另包一层结构体，避免两套坐标来回换算出错。
typealias ArPoint = SIMD3<Float>

extension SIMD3 where Scalar == Float {
    /// 到另一点的欧氏距离（米）。
    func distance(to other: SIMD3<Float>) -> Float {
        simd_distance(self, other)
    }

    /// 与另一点的中点。
    func midpoint(_ other: SIMD3<Float>) -> SIMD3<Float> {
        (self + other) * 0.5
    }

    /// 单位向量；零向量退回朝上，避免除零。
    var normalized: SIMD3<Float> {
        let l = simd_length(self)
        guard l > 1e-9 else { return SIMD3<Float>(0, 1, 0) }
        return self / l
    }
}

/// 两个向量之间的夹角（度，0~180）。
func angleBetween(_ a: ArPoint, _ b: ArPoint) -> Double {
    let denom = simd_length(a) * simd_length(b)
    guard denom > 1e-9 else { return 0 }
    let cosValue = min(1, max(-1, simd_dot(a, b) / denom))
    return Double(acos(cosValue)) * 180 / Double.pi
}

// MARK: 单位与格式化

/// 按当前单位格式化距离（苹果测距仪的写法：厘米一位小数，英寸两位小数）。
func formatArDistance(_ meters: Double, unit: RulerUnit) -> String {
    switch unit {
    case .cm:
        return String(format: "%.1f cm", meters * 100)
    case .inch:
        return String(format: "%.2f in", meters * 100 / 2.54)
    }
}

/// 面积格式化（苹果测距仪的写法）：厘米一位小数，英寸两位小数。
func formatArArea(_ sqMeters: Double, unit: RulerUnit) -> String {
    switch unit {
    case .cm:
        return String(format: "%.1f cm²", sqMeters * 10_000)
    case .inch:
        return String(format: "%.2f in²", sqMeters * 1550.0031)
    }
}

// MARK: 线段与测量状态

/// 两个点之间的一段距离。
struct ArSegment: Identifiable {
    /// 已完成线段的编号。
    let id: Int
    // 已确认长度与显示姿态分开。其他模式仍按原始端点计算。
    var from: ArPoint
    var to: ArPoint

    var confirmedMeters: Double? = nil
    var meters: Double { confirmedMeters ?? Double(from.distance(to: to)) }
    var midpoint: ArPoint { from.midpoint(to) }
}

func pointToSegmentDistance(_ p: ArPoint, _ s: ArSegment) -> Float {
    let v = s.to - s.from
    let lenSq = simd_dot(v, v)
    guard lenSq > 1e-12 else { return p.distance(to: s.from) }
    var t = simd_dot(p - s.from, v) / lenSq
    t = min(1, max(0, t))
    return p.distance(to: s.from + t * v)
}

// MARK: 夹角（构建 28）

/// 两段共用一个端点时自动出的夹角：顶点是共用端点，两条边
/// 分别指向两段的另一端；角度 0~180°。
struct ArAngle: Identifiable, Equatable {
    /// "angle-<小段号>-<大段号>"；实时预览固定为 "live"。
    let id: String
    let vertex: ArPoint
    let firstEnd: ArPoint
    let secondEnd: ArPoint
    let degrees: Double
    let firstSegmentId: Int
    let secondSegmentId: Int

    /// 第一条边的方向（顶点 → 另一端），单位向量。
    var firstDirection: ArPoint { (firstEnd - vertex).normalized }
    /// 第二条边的方向，单位向量。
    var secondDirection: ArPoint { (secondEnd - vertex).normalized }
}

/// 共用端点的判定距离（米）：端点吸附把新点精确放到已有端点上，
/// 共用端点本来就是同一个坐标；1cm 容差只防浮点/投影抖动。
let kSharedEndpointToleranceMeters: Float = 0.01
/// 构成角度的边最短长度（米）：短于它不算角，放点抖动会造出假角。
let kMinAngleRayMeters: Float = 0.01

/// 从已完成线段里算出全部共用端点夹角（0~180°）。
/// 每对共用端点的线段出一个角；连着量一圈，每个拐点都出角。
func anglesFromSegments(_ segments: [ArSegment]) -> [ArAngle] {
    var out: [ArAngle] = []
    for i in segments.indices {
        for j in (i + 1)..<segments.count {
            let a = segments[i], b = segments[j]
            // 四种端点组合里找共用端点（一段抵两段的重复边只算一次）。
            let combos: [(ArPoint, ArPoint, ArPoint, ArPoint)] = [
                (a.from, a.to, b.from, b.to),
                (a.from, a.to, b.to, b.from),
                (a.to, a.from, b.from, b.to),
                (a.to, a.from, b.to, b.from),
            ]
            for (sharedA, otherA, sharedB, otherB) in combos {
                guard sharedA.distance(to: sharedB) <= kSharedEndpointToleranceMeters else { continue }
                let vertex = sharedA.midpoint(sharedB)
                let rayA = otherA - vertex, rayB = otherB - vertex
                guard simd_length(rayA) >= kMinAngleRayMeters,
                      simd_length(rayB) >= kMinAngleRayMeters else { break }
                let degrees = angleBetween(rayA, rayB)
                let first = a.id < b.id ? (end: otherA, id: a.id) : (end: otherB, id: b.id)
                let second = a.id < b.id ? (end: otherB, id: b.id) : (end: otherA, id: a.id)
                out.append(ArAngle(
                    id: "angle-\(min(a.id, b.id))-\(max(a.id, b.id))",
                    vertex: vertex, firstEnd: first.end, secondEnd: second.end,
                    degrees: degrees, firstSegmentId: first.id, secondSegmentId: second.id
                ))
                break
            }
        }
    }
    return out
}

/// 角度格式化：一位小数 + 度（和长度一位小数同一口径）。
func formatArAngle(_ degrees: Double) -> String {
    String(format: "%.1f°", degrees)
}

/// 两点成一段；旧线段全保留；撤销只撤未成段的待定点。
final class ArMeasurement {
    private(set) var completed: [ArSegment] = []
    private(set) var current: [ArPoint] = []
    private var nextSegmentId = 1

    /// 已完成线段的全部端点，供端点靠拢用（不含正在量的第一个点，
    /// 否则第二点靠回起点会量出一条长度为 0 的线段）。
    var completedEndpoints: [ArPoint] {
        completed.flatMap { [$0.from, $0.to] }
    }

    var hasPendingPoint: Bool { !current.isEmpty }
    var isEmpty: Bool { completed.isEmpty && current.isEmpty }

    var totalMeters: Double { completed.reduce(0) { $0 + $1.meters } }
    var lastSegmentMeters: Double? { completed.last?.meters }

    /// 放一个点：没有待定点时记为新线段的起点；已有待定点时与它成段。
    /// 成段时返回那条线段，否则返回 nil。
    @discardableResult
    func addPoint(_ point: ArPoint, lockDistance: Bool = false) -> ArSegment? {
        guard let first = current.first else {
            current.append(point)
            return nil
        }
        current.removeAll()
        return addSegment(from: first, to: point, lockDistance: lockDistance)
    }

    @discardableResult
    func addSegment(from: ArPoint, to: ArPoint, lockDistance: Bool = false) -> ArSegment {
        let segment = ArSegment(id: nextSegmentId, from: from, to: to,
                                confirmedMeters: lockDistance ? Double(from.distance(to: to)) : nil)
        nextSegmentId += 1
        completed.append(segment)
        return segment
    }

    /// 撤销上一个还没成段的点；没有待定点时什么都不做。
    func undo() {
        if !current.isEmpty { current.removeLast() }
    }

    /// 撤销测量时移除指定线段。
    func removeSegment(id: Int) {
        completed.removeAll { $0.id == id }
    }

    func clear() {
        completed.removeAll()
        current.removeAll()
    }

    // 将刚性局部坐标一次性投影到当前世界坐标，不改已确认长度。
    func syncLength(_ pins: RulerPins) -> Bool {
        var changed = false
        if let id = pins.pending, let point = pins.world(id), current.first != point {
            applyPendingPosition(point)
            changed = true
        }
        for index in completed.indices {
            guard let pair = pins.ends[completed[index].id],
                  let a = pins.world(pair.from), let b = pins.world(pair.to) else { continue }
            if completed[index].from != a || completed[index].to != b {
                completed[index].from = a
                completed[index].to = b
                changed = true
            }
        }
        return changed
    }

    /// ARAnchor 修正待定点位置（构建 36）。
    func applyPendingPosition(_ position: ArPoint) {
        guard !current.isEmpty else { return }
        current[0] = position
    }

    /// ARAnchor 修正已完成线段端点位置（构建 36）。
    func applySegmentEndpointPosition(segmentId: Int, isFrom: Bool, position: ArPoint) {
        guard let index = completed.firstIndex(where: { $0.id == segmentId }) else { return }
        if isFrom {
            completed[index].from = position
        } else {
            completed[index].to = position
        }
    }
}

// MARK: 命中候选与落点选择

/// raycast 命中的类型。只认已检测平面的实际几何/实际范围；
/// 估算平面只做后备；特征点本身不当落点，只做吸附参考。
enum HitType {
    case existingPlaneGeometry
    case existingPlaneInfinite
    case estimatedPlane
    case featurePoint
}

/// 一次 raycast 命中的一个候选落点（纯数据）。
struct HitCandidate {
    let type: HitType
    let position: ArPoint
    /// 命中平面的单位法线（平面类命中才有，取自命中变换的 Y 轴）。
    let normal: ArPoint?
    /// 已检测平面的锚点标识（只有 existingPlane 类命中才有）。
    let planeId: UUID?
    /// 相机到命中点的距离（米）。
    let distance: Float
    /// 已检测平面锚点的中心 / 范围 / 变换（范围校验用；平面在局部 XZ 面上）。
    let planeCenter: ArPoint?
    let planeExtent: ArPoint?
    let planeTransform: simd_float4x4?
}

/// 命中类型优先级：已检测平面（范围内/几何）> 已检测平面（无限延伸）
/// > 估算平面 > 特征点。
private let kHitTypePriority: [HitType] = [
    .existingPlaneGeometry,
    .existingPlaneInfinite,
    .estimatedPlane,
    .featurePoint,
]

func selectBestHitIndex(_ types: [HitType]) -> Int {
    var bestIndex = -1
    var bestPriority = kHitTypePriority.count
    for (i, t) in types.enumerated() {
        if let p = kHitTypePriority.firstIndex(of: t), p < bestPriority {
            bestPriority = p
            bestIndex = i
        }
    }
    return bestIndex
}

/// 平面范围校验容差：命中点落在实测矩形外 5 厘米内还算在范围内。
let kPlaneExtentToleranceMeters: Float = 0.05

/// 命中点是否落在已检测平面的实测矩形内：把命中点换到锚点局部坐标，
/// 看 x/z 是否在 center ± extent/2（+ 容差）里。平面在局部 XZ 面上，y 不管。
func isHitWithinPlaneExtent(
    hit: ArPoint,
    planeCenter: ArPoint,
    planeExtent: ArPoint,
    planeTransform: simd_float4x4,
    tolerance: Float = kPlaneExtentToleranceMeters
) -> Bool {
    let local4 = planeTransform.inverse * SIMD4<Float>(hit.x, hit.y, hit.z, 1)
    let dx = abs(local4.x - planeCenter.x)
    let dz = abs(local4.z - planeCenter.z)
    return dx <= planeExtent.x / 2 + tolerance
        && dz <= planeExtent.z / 2 + tolerance
}

/// 这个命中不靠深度验证、直接就能当落点吗：
/// - existingPlaneGeometry：ARKit 已保证命中在实测几何内，有锚点数据时
///   再过一道矩形校验；
/// - existingPlaneInfinite（无限延伸）：必须有锚点数据且命中在实测矩形内，
///   超出范围的不算落点；没锚点数据就没法校验，也不认；
/// - 估算平面：无限延伸、没有实测范围，预览里不认，只做放点时的后备。
func isPlaceableWithoutDepth(_ h: HitCandidate) -> Bool {
    switch h.type {
    case .existingPlaneGeometry:
        if let c = h.planeCenter, let e = h.planeExtent, let t = h.planeTransform {
            return isHitWithinPlaneExtent(hit: h.position, planeCenter: c, planeExtent: e, planeTransform: t)
        }
        return true
    case .existingPlaneInfinite:
        guard let c = h.planeCenter, let e = h.planeExtent, let t = h.planeTransform else {
            return false
        }
        return isHitWithinPlaneExtent(hit: h.position, planeCenter: c, planeExtent: e, planeTransform: t)
    default:
        return false
    }
}

/// 从命中结果里挑真正能落点的那个（只认实测范围内的平面命中）；没有返回 nil。

func selectPlaceableHit(_ hits: [HitCandidate]) -> HitCandidate? {
    let placeable = hits.filter(isPlaceableWithoutDepth)
    let best = selectBestHitIndex(placeable.map(\.type))
    guard best >= 0 else { return nil }
    return placeable[best]
}

/// 估算平面里的最稳命中（放点时的后备）；没有返回 nil。
func bestEstimatedHit(_ hits: [HitCandidate]) -> HitCandidate? {
    let estimated = hits.filter { $0.type == .estimatedPlane }
    let best = selectBestHitIndex(estimated.map(\.type))
    guard best >= 0 else { return nil }
    return estimated[best]
}

// MARK: 激光雷达深度（sceneDepth）
//

// Never move the ray. At a depth discontinuity use native camera luma only
// to validate the center sample, never to invent a missing foreground depth.
func acceptsReticleEdge(nearbyCloser: Int, closestRadius: Int,
                         sameContrast: Int?, otherContrast: Int?) -> Bool {
    guard nearbyCloser >= 2 else { return true }
    if closestRadius <= 2 { return false }
    guard let sameContrast, let otherContrast else { return false }
    return sameContrast <= 18 && otherContrast >= sameContrast + 20
}


/// A foreground measurement has its own visible target. Never transplant its
/// depth to the center ray, which may pass through a gap behind a counter.
struct RulerEdgePixel {
    let x: Int
    let y: Int
    let depth: Float
    let screen: CGPoint
    var confirmedWithoutBackground = false
}

let kRulerEdgeRadius: CGFloat = 12

/// Reproject the previous measured corner into each new camera frame.
/// A hint only ranks real samples. It never supplies depth to the new ray.
struct RulerEdgeHint {
    let screen: CGPoint
    let depth: Float

    func matches(_ pixel: RulerEdgePixel) -> Bool {
        abs(pixel.depth - depth) <= 0.025 && screen.distance(to: pixel.screen) <= 6
    }
}

extension RulerEdgePixel {
    func preferred(over centerDepth: Float?, aim: CGPoint, hint: RulerEdgeHint?) -> Bool {
        guard let centerDepth else { return true }
        // A supported foreground step wins against the background, even if
        // the center itself is valid. Seed a lock for a matching center on the step.
        if centerDepth - depth > max(0.055, depth * 0.045) { return true }
        return abs(centerDepth - depth) <= 0.025 &&
            (hint?.matches(self) == true || screen.distance(to: aim) <= 3)
    }
}

/// Acquisition requires a real depth step. When tracking an acquired corner,
/// the same measured foreground can remain visible while background confidence
/// drops. In both cases the candidate and five connected neighbours must be real.
func foregroundEdgePixel(aim: CGPoint, viewport: CGSize, display: CGAffineTransform,
                         width: Int, height: Int, hint: RulerEdgeHint? = nil,
                         read: (Int, Int) -> (depth: Float, trusted: Bool)) -> RulerEdgePixel? {
    guard let pixel = reticleDepthPixel(screenPoint: aim, viewportSize: viewport,
                                       displayTransform: display, depthSize: CGSize(width: width, height: height))
    else { return nil }
    let cx = Int(pixel.x.rounded()), cy = Int(pixel.y.rounded())
    var nearest = Float.infinity
    var trusted = [Float](repeating: 0, count: 13 * 13)
    for dy in -6...6 where (0..<height).contains(cy + dy) {
        for dx in -6...6 where (0..<width).contains(cx + dx) {
            let sample = read(cx + dx, cy + dy)
            guard sample.depth.isFinite, sample.depth > 0 else { continue }
            // Even low confidence foreground vetoes a more distant candidate.
            nearest = min(nearest, sample.depth)
            if sample.trusted { trusted[(dy + 6) * 13 + dx + 6] = sample.depth }
        }
    }

    func z(_ dx: Int, _ dy: Int) -> Float { trusted[(dy + 6) * 13 + dx + 6] }
    func hasStep(_ x: Int, _ y: Int, _ depth: Float) -> Bool {
        let jump = max(Float(0.055), depth * 0.045)
        var behind = 0
        for j in -2...2 {
            for i in -2...2 where z(x+i, y+j) > depth + jump { behind += 1 }
        }
        return behind >= 3
    }
    func supported(_ x: Int, _ y: Int, _ depth: Float) -> Bool {
        // Allow a diagonal corner (rows 3+2+1) as well as a rectangle.
        // Both require an intact 2x2 core and two attached trusted samples.
        for i in [-1, 1] {
            for j in [-1, 1] {
                func same(_ a: Int, _ b: Int) -> Bool { abs(z(x + a*i, y + b*j) - depth) <= 0.025 }
                guard same(1,0), same(0,1), same(1,1) else { continue }
                let across = same(2,0), down = same(0,2)
                if (across && down) || (across && same(2,1)) || (down && same(1,2)) { return true }
            }
        }
        return false
    }

    var best: RulerEdgePixel?
    var bestScore = CGFloat.infinity
    for dy in -4...4 {
        for dx in -4...4 {
            let depth = z(dx, dy)
            guard (0.05...5).contains(depth), depth - nearest <= 0.035 else { continue }
            let x = cx + dx, y = cy + dy
            let uv = CGPoint(x: CGFloat(x) / CGFloat(width), y: CGFloat(y) / CGFloat(height)).applying(display)
            let screen = CGPoint(x: uv.x * viewport.width, y: uv.y * viewport.height)
            let distance = aim.distance(to: screen)
            guard distance <= kRulerEdgeRadius, supported(dx, dy, depth) else { continue }
            var sample = RulerEdgePixel(x: x, y: y, depth: depth, screen: screen)
            if !hasStep(dx, dy, depth) {
                // Never seed from a hole in a flat floor. Reconfirmation is
                // stricter than ranking, within the existing position deadband.
                guard let hint, abs(depth - hint.depth) <= 0.015,
                      hint.screen.distance(to: screen) <= 3 else { continue }
                sample.confirmedWithoutBackground = true
            }
            // Rank the same physical corner first, then proximity to the aim.
            // Do not switch sides just because another pixel is one point closer.
            let score: CGFloat
            if let hint, hint.matches(sample) {
                score = hint.screen.distance(to: screen) - kRulerEdgeRadius
            } else {
                score = distance
            }
            if score < bestScore {
                bestScore = score
                best = sample
            }
        }
    }
    return best
}

/// View coordinates account for the rotation and crop of the camera preview.
func reticleDepthPixel(
    screenPoint: CGPoint,
    viewportSize: CGSize,
    displayTransform: CGAffineTransform,
    depthSize: CGSize
) -> CGPoint? {
    guard viewportSize.width > 0, viewportSize.height > 0,
          depthSize.width > 0, depthSize.height > 0 else { return nil }
    let imagePoint = CGPoint(
        x: screenPoint.x / viewportSize.width,
        y: screenPoint.y / viewportSize.height
    ).applying(displayTransform.inverted())
    let x = imagePoint.x * depthSize.width
    let y = imagePoint.y * depthSize.height
    guard x >= 0, x.rounded() < depthSize.width,
          y >= 0, y.rounded() < depthSize.height else { return nil }
    return CGPoint(x: x, y: y)
}

/// Median of neighboring samples on the center pixel's surface.
func depthSample(x: Int, y: Int, depthData: ARDepthData) -> Float? {
    let depth = depthData.depthMap
    guard let center = depthValue(atPixelX: x, y: y, depthMap: depth),
          let confidence = depthData.confidenceMap,
          CVPixelBufferLockBaseAddress(confidence, .readOnly) == kCVReturnSuccess else { return nil }
    defer { CVPixelBufferUnlockBaseAddress(confidence, .readOnly) }

    guard let confidenceBase = CVPixelBufferGetBaseAddress(confidence) else { return nil }
    let width = CVPixelBufferGetWidth(confidence)
    let height = CVPixelBufferGetHeight(confidence)
    let stride = CVPixelBufferGetBytesPerRow(confidence)
    let minimum = UInt8(ARConfidenceLevel.medium.rawValue)

    func isReliable(_ x: Int, _ y: Int) -> Bool {
        guard x >= 0, x < width, y >= 0, y < height else { return false }
        return confidenceBase.load(fromByteOffset: y * stride + x, as: UInt8.self) >= minimum
    }

    guard isReliable(x, y) else { return nil }
    var samples = [center]
    for row in (y - 1)...(y + 1) {
        for column in (x - 1)...(x + 1) where row != y || column != x {
            if isReliable(column, row),
               let sample = depthValue(atPixelX: column, y: row, depthMap: depth),
               abs(sample - center) <= 0.025 {
                samples.append(sample)
            }
        }
    }
    return samples.sorted()[samples.count / 2]
}

let kDepthAgreementToleranceMeters: Float = 0.08

/// 深度图某像素的深度（米）：拿不到 / 无效（≤0 / 非有限）返回 nil。
func depthValue(atPixelX x: Int, y: Int, depthMap: CVPixelBuffer) -> Float? {
    let width = CVPixelBufferGetWidth(depthMap)
    let height = CVPixelBufferGetHeight(depthMap)
    guard width > 0, height > 0, x >= 0, x < width, y >= 0, y < height else {
        return nil
    }
    guard CVPixelBufferLockBaseAddress(depthMap, .readOnly) == kCVReturnSuccess else {
        return nil
    }
    defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(depthMap) else { return nil }
    let bytesPerRow = CVPixelBufferGetBytesPerRow(depthMap)
    let offset = y * bytesPerRow + x * MemoryLayout<Float>.size
    let value = base.load(fromByteOffset: offset, as: Float.self)
    guard value.isFinite, value > 0 else { return nil }
    return value
}

/// 把相机内参缩放到深度图分辨率：K_depth = diag(sx, sy, 1) * K，
/// 其中 sx = 深度图宽 / 图像宽，sy = 深度图高 / 图像高。
/// 深度图与相机图像同一视场、同一朝向，只是分辨率低（256x192），
/// 所以内参按比例缩放即可；主点也要跟着缩（cx*sx, cy*sy）。
/// （构建 11 审计结论：缩放这一步数学是对的，200 个随机点往返误差 5e-16 米；
/// 但反投影下一步旧版缺了 Y、Z 轴翻转（见 unprojectDepthPoint），那才是
/// 偏差的主因；吸附与法线估计是次因（构建 31 起吸附只认用户标过的点），
/// 见 depthSurfaceNormal 的注释。）
func scaledDepthIntrinsics(
    cameraIntrinsics: simd_float3x3,
    imageSize: CGSize,
    depthSize: CGSize
) -> simd_float3x3 {
    guard imageSize.width > 0, imageSize.height > 0,
          depthSize.width > 0, depthSize.height > 0 else {
        return cameraIntrinsics
    }
    let sx = Float(depthSize.width / imageSize.width)
    let sy = Float(depthSize.height / imageSize.height)
    var scaled = cameraIntrinsics
    scaled.columns.0 *= SIMD3<Float>(sx, sx, sx)
    scaled.columns.1 *= SIMD3<Float>(sy, sy, sy)
    scaled.columns.2 = SIMD3<Float>(scaled.columns.2.x * sx, scaled.columns.2.y * sy, 1)
    return scaled
}

/// 点在相机坐标系下沿光轴的深度（正值）：深度图的值就是这个 Z，
/// 不是到相机的欧氏距离。准星拖离光轴时，欧氏距离会比 Z 大，
/// 拿欧氏距离跟深度值比会误判对不上。
func forwardDepth(_ point: ArPoint, cameraTransform: simd_float4x4) -> Float {
    let local = cameraTransform.inverse * SIMD4<Float>(point, 1)
    return -local.z
}

/// 激光雷达深度和平面命中距离对得上吗：depth 为 nil（没拿到深度）算没法确认，返回 false。
func depthAgreesWithHit(hitDistance: Float, depth: Float?, tolerance: Float = kDepthAgreementToleranceMeters) -> Bool {
    guard let depth else { return false }
    return abs(hitDistance - depth) <= tolerance
}

/// 屏幕点取三维点（自动识别共用）：激光雷达深度优先（中心像素
/// 深度采样 + 反投影，真表面点），拿不到退到已检测平面反投影
/// （须在平面实测范围内）；都拿不到返回 nil。
/// 没激光雷达的设备只有平面这一路，来源记在返回值里。
/// depthData / camera / plane 全是调用方当帧的快照，纯函数，可测试
/// （除 ARKit 类型外不依赖会话状态）。
func resolveSurfacePoint(
    screenPoint: CGPoint, viewSize: CGSize, displayTransform: CGAffineTransform,
    depthData: ARDepthData?, camera: ARCamera, plane: HitCandidate?,
    orientation: UIInterfaceOrientation
) -> (point: ArPoint, source: ReticleSource)? {
    if let depthData {
        let depthMap = depthData.depthMap
        let depthSize = CGSize(width: CVPixelBufferGetWidth(depthMap), height: CVPixelBufferGetHeight(depthMap))
        if let pixel = reticleDepthPixel(screenPoint: screenPoint, viewportSize: viewSize, displayTransform: displayTransform, depthSize: depthSize) {
            let x = Int(pixel.x.rounded()), y = Int(pixel.y.rounded())
            if let depth = depthSample(x: x, y: y, depthData: depthData), depth >= 0.05, depth <= 5.0 {
                let intrinsics = scaledDepthIntrinsics(cameraIntrinsics: camera.intrinsics, imageSize: camera.imageResolution, depthSize: depthSize)
                let point = unprojectDepthPoint(pixelX: Float(pixel.x), pixelY: Float(pixel.y), depth: depth, intrinsics: intrinsics, cameraTransform: camera.transform)
                if forwardDepth(point, cameraTransform: camera.transform) > 0 {
                    return (point, .depth)
                }
            }
        }
    }
    if let plane, let transform = plane.planeTransform,
       let center = plane.planeCenter, let extent = plane.planeExtent,
       let world = camera.unprojectPoint(screenPoint, ontoPlane: transform, orientation: orientation, viewportSize: viewSize),
       forwardDepth(world, cameraTransform: camera.transform) > 0,
       isHitWithinPlaneExtent(hit: world, planeCenter: center, planeExtent: extent, planeTransform: transform) {
        return (world, .plane)
    }
    return nil
}

/// 把深度图像素 (x, y, depth) 反投影成世界坐标点。
/// depth 是沿光轴的 Z 距离；intrinsics 须是与深度图同分辨率的那组内参。
/// 关键一步（构建 11 审计主因）：内参反投影给出的是 OpenCV 相机坐标
/// （x 右、y 下、z 朝前），而 ARKit 相机变换是 OpenGL 约定（x 右、y 上、
/// z 朝后，相机看向局部 −Z，前方点局部 z 为负），两者差一个 Y、Z 轴翻转
/// （绕相机 X 轴转 180°）。旧版直接把反投影点乘相机变换，等于把深度点
/// 以相机 X 轴为轴镜像 180°，落到手机背后、上下颠倒；单段不动手机量时
/// 长度碰巧守恒（旋转保距），一挪手机两点镜像轴不同，偏差可达几十厘米。
/// 依据：ARKit 相机看向 −Z（forward = −columns.2）；NeRF 惯例
/// C2W_colmap = C2W_arkit @ diag(1,−1,−1)；ARKit 激光雷达点云教程
/// "flip Y and Z axes to align with ARKit's camera coordinate system"。
func unprojectDepthPoint(
    pixelX: Int,
    pixelY: Int,
    depth: Float,
    intrinsics: simd_float3x3,
    cameraTransform: simd_float4x4
) -> ArPoint {
    unprojectDepthPoint(
        pixelX: Float(pixelX), pixelY: Float(pixelY), depth: depth,
        intrinsics: intrinsics, cameraTransform: cameraTransform
    )
}

func unprojectDepthPoint(
    pixelX: Float,
    pixelY: Float,
    depth: Float,
    intrinsics: simd_float3x3,
    cameraTransform: simd_float4x4
) -> ArPoint {
    let pixel = SIMD3<Float>(pixelX, pixelY, 1)
    let cameraPointCV = intrinsics.inverse * pixel * depth
    // OpenCV（x 右、y 下、z 朝前）→ ARKit OpenGL（x 右、y 上、z 朝后）。
    let cameraPoint = SIMD3<Float>(cameraPointCV.x, -cameraPointCV.y, -cameraPointCV.z)
    let world4 = cameraTransform * SIMD4<Float>(cameraPoint, 1)
    return SIMD3<Float>(world4.x, world4.y, world4.z)
}

/// 从深度图局部梯度估计表面法线：中心 ±6px 四角反投影，
/// 两条对角线向量叉积。步长 6px（1 米处基线约 4.7cm）。
/// 旧版 ±2px 三点法在激光雷达 ±1cm 噪声下法线误差中位数 53°（实测），
/// 同平面判定和圆盘全跟着错；对角线法中位数约 10°。
/// 法线朝向相机。退化时返回 nil。
func depthSurfaceNormal(
    depthMap: CVPixelBuffer,
    intrinsics: simd_float3x3,
    cameraTransform: simd_float4x4,
    cameraPosition: ArPoint,
    sampleX: Int? = nil,
    sampleY: Int? = nil
) -> ArPoint? {
    let width = CVPixelBufferGetWidth(depthMap)
    let height = CVPixelBufferGetHeight(depthMap)
    let cx = sampleX ?? width / 2
    let cy = sampleY ?? height / 2
    let step = 6
    guard
        let d1 = depthValue(atPixelX: cx - step, y: cy - step, depthMap: depthMap),
        let d2 = depthValue(atPixelX: cx + step, y: cy + step, depthMap: depthMap),
        let d3 = depthValue(atPixelX: cx + step, y: cy - step, depthMap: depthMap),
        let d4 = depthValue(atPixelX: cx - step, y: cy + step, depthMap: depthMap)
    else {
        return nil
    }
    let p1 = unprojectDepthPoint(pixelX: cx - step, pixelY: cy - step, depth: d1, intrinsics: intrinsics, cameraTransform: cameraTransform)
    let p2 = unprojectDepthPoint(pixelX: cx + step, pixelY: cy + step, depth: d2, intrinsics: intrinsics, cameraTransform: cameraTransform)
    let p3 = unprojectDepthPoint(pixelX: cx + step, pixelY: cy - step, depth: d3, intrinsics: intrinsics, cameraTransform: cameraTransform)
    let p4 = unprojectDepthPoint(pixelX: cx - step, pixelY: cy + step, depth: d4, intrinsics: intrinsics, cameraTransform: cameraTransform)
    let diag1 = p2 - p1
    let diag2 = p4 - p3
    let n = simd_cross(diag1, diag2)
    guard simd_length(n) > 1e-9 else { return nil }
    var normal = n.normalized
    // 法线朝向相机。
    let toCamera = (cameraPosition - p1).normalized
    if simd_dot(normal, toCamera) < 0 {
        normal = -normal
    }
    return normal
}

// MARK: 吸附（构建 31）
//
// 吸附目标只剩用户自己标过的点（已完成线段的端点）：瓷砖顶点识别
// （视觉直线/交点检测、特征点、画面角点）已删掉，系统不再自动找点。
// 白圈规则（构建 32 改弱，用户：吸附太强，圈内离圆心半径 1/3 才能
// 吸住）：白圈直径 72pt、半径 36pt，已标记端点投影进圆心 1/3 半径
// （12pt）内才吸上并锁定；锁住后小幅手抖不掉，往外拖出 18pt
// （半个半径，留一点余量防边界抖动）才松开；松开后挪回 12pt 内
// 重新吸上。拖动准星时每帧重新判定。

/// 端点吸附吸入半径（屏幕点数）= 白圈半径 36pt 的 1/3。
let kEndpointSnapRadiusPoints: CGFloat = 12
/// 端点吸附解锁半径（屏幕点数）= 白圈半径的一半，留余量防抖。
let kEndpointSnapExitRadiusPoints: CGFloat = 18

/// 吸附种类（准星颜色用：端点绿、无吸附白）。
enum SnapKind: Equatable {
    case none
    case endpoint
}

// MARK: - 屏幕点距离 + 平面变换（保留）
//
// 构建 31 删掉了整条视觉直线/交点检测管线（Sobel/RANSAC/交点吸附/
// 砖缝中心线/视觉调试），吸附目标只剩用户自己标过的点。
// 这两段通用工具保留：CGPoint 距离供端点吸附的白圈判定用；
// planeTransform 是通用的平面变换构造（测试覆盖）。

extension CGPoint {
    /// 到另一点的屏幕距离（pt）。
    func distance(to other: CGPoint) -> CGFloat {
        hypot(x - other.x, y - other.y)
    }
}

/// 2D 线段裁剪到矩形内（Liang-Barsky，构建 32）：端点出屏幕时贴边
/// 裁剪，屏幕内那一段照常画（用户：点跑屏幕外也要有线）；整段在
/// 矩形外返回 nil。纯函数，可测试。
func clipSegmentToRect(_ p0: CGPoint, _ p1: CGPoint, rect: CGRect) -> (CGPoint, CGPoint)? {
    var t0: CGFloat = 0
    var t1: CGFloat = 1
    let dx = p1.x - p0.x
    let dy = p1.y - p0.y
    // 四条边写成 p * t <= q 的形式：左、右、下、上。
    let edges: [(CGFloat, CGFloat)] = [
        (-dx, p0.x - rect.minX),
        (dx, rect.maxX - p0.x),
        (-dy, p0.y - rect.minY),
        (dy, rect.maxY - p0.y),
    ]
    for (p, q) in edges {
        if p == 0 {
            // 与该边平行且在外侧：整段不可见。
            if q < 0 { return nil }
        } else {
            let r = q / p
            if p < 0 {
                // 进入边：t 须 >= r。
                if r > t1 { return nil }
                if r > t0 { t0 = r }
            } else {
                // 离开边：t 须 <= r。
                if r < t0 { return nil }
                if r < t1 { t1 = r }
            }
        }
    }
    if t0 > t1 { return nil }
    return (
        CGPoint(x: p0.x + dx * t0, y: p0.y + dy * t0),
        CGPoint(x: p0.x + dx * t1, y: p0.y + dy * t1)
    )
}

/// 由放置面上的点 + 法线拼一个平面变换（供 camera.unprojectPoint 用）：
// 旋转列为 (t, b, n)，t、b 是面内一对正交切向量，平移为 position。
// 右手系：t × b = n。纯函数，可测试。
func planeTransform(position: ArPoint, normal: ArPoint) -> simd_float4x4 {
    let n = normal.normalized
    let up: ArPoint = abs(n.y) < 0.9 ? SIMD3<Float>(0, 1, 0) : SIMD3<Float>(1, 0, 0)
    let t = simd_cross(n, up).normalized
    let b = simd_cross(n, t)
    var m = simd_float4x4()
    m.columns.0 = SIMD4<Float>(t, 0)
    m.columns.1 = SIMD4<Float>(b, 0)
    m.columns.2 = SIMD4<Float>(n, 0)
    m.columns.3 = SIMD4<Float>(position, 1)
    return m
}

// MARK: 落点平滑与放点稳定

/// 准星落点平滑：指数滑动平均系数；原始落点一次跳动超过
/// kReticleSmoothingJumpMeters 算用户真的挪了手机，直接跟过去，不拖尾巴。
/// 确认放点使用屏幕上当前显示的平滑落点。
/// 构建 41（用户：准星总在颤抖、不丝滑）：alpha 0.6→0.35、跳变
/// 门槛 1cm→6cm。深度噪声常超 1cm，旧门槛下抖动全程未平滑；
/// 新参数小抖动被平均掉，真挪手机（单帧 >6cm）仍直接跟上。
let kReticleSmoothingAlpha: Float = 0.35
let kReticleSmoothingJumpMeters: Float = 0.06
/// 圆盘法线平滑系数（构建 41）：深度梯度法线逐帧噪声大，
/// 圆盘椭圆跟着颤；法线做指数滑动平均，圆盘才稳。
let kReticleNormalSmoothingAlpha: Float = 0.25

/// 准星落点平滑器：对每帧的命中点做指数滑动平均，杀掉屏幕抖、跳点；
/// 手机真的挪动时（一次跳 2 厘米以上）直接跟过去，不拖尾巴。
/// 射线打空时调用 reset，避免用旧位置重现时跳一下。
final class ReticleSmoother {
    private var last: ArPoint?

    func smooth(_ point: ArPoint) -> ArPoint {
        guard let last else {
            self.last = point
            return point
        }
        if point.distance(to: last) > kReticleSmoothingJumpMeters {
            self.last = point
            return point
        }
        let smoothed = last + kReticleSmoothingAlpha * (point - last)
        self.last = smoothed
        return smoothed
    }

    func reset() { last = nil }
}

/// 放点多帧稳定门：同一个落点连续几帧位置稳定了才确认，
/// 别一帧的跳变就放点。配合 ReticleSmoother 用。
/// 构建 19：空白墙上落点会飘，4 个样本两两互比 1cm 的门永远过不去；
/// 改成取中位数、离中位数 2cm 内算稳，单个跳变样本不再一票否决。
/// 构建 21：2cm 还是太容易拦，提示“落点还在漂移”跳得太勤；
/// 再放宽到离中位数 3cm 内算稳（别一下放太宽，真漂移仍要拦）。
let kPlacementStabilitySamples = 4
let kPlacementStabilitySpreadMeters: Float = 0.03

/// 若干点的分量中位数（中位数点比均值抗跳变）。
func medianPoint(_ points: [ArPoint]) -> ArPoint {
    func median(_ values: [Float]) -> Float {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
    return ArPoint(
        median(points.map(\.x)),
        median(points.map(\.y)),
        median(points.map(\.z))
    )
}

final class PlacementStability {
    private var recent: [ArPoint] = []

    func add(_ point: ArPoint) {
        recent.append(point)
        if recent.count > kPlacementStabilitySamples {
            recent.removeFirst()
        }
    }

    /// 最近 4 次落点都有、且离中位数都在 3 厘米内，才算稳住了。
    var isStable: Bool {
        guard recent.count >= kPlacementStabilitySamples else { return false }
        let median = medianPoint(recent)
        return recent.allSatisfy { $0.distance(to: median) <= kPlacementStabilitySpreadMeters }
    }

    func reset() { recent.removeAll() }
}

// MARK: 矩形四角共面容差与射线求交
let kSamePlaneDistanceMeters: Float = 0.02
/// 射线与平面求交：射线 origin + t·direction 与过 planePoint、法线
/// planeNormal 的平面相交；射线平行平面、或交点在相机身后时返回 nil。
/// 纯函数，可测试（ChatGPT 方案 §3.6 的 intersectPlane）。
func intersectPlane(
    origin: ArPoint, direction: ArPoint,
    planePoint: ArPoint, planeNormal: ArPoint
) -> ArPoint? {
    let n = planeNormal.normalized
    let denom = simd_dot(direction, n)
    guard abs(denom) > 1e-6 else { return nil }
    let t = simd_dot(planePoint - origin, n) / denom
    guard t > 0 else { return nil }
    return origin + direction * t
}

// MARK: 圆盘准星（2D 屏幕椭圆）
//
// 选 2D 覆盖层椭圆，不用 RealityKit 3D 圆环实体，原因见构建 9 根因分析：
// Flutter 版 3D 圆环方向连反两次——第一次以为插件把矩阵转置了而预转置，
// 实证矩阵原样到达（平移一直是对的，转置会把平移挪走）；真正的错在法线
// 来源：中心射线对着光面显示器时 ARKit 检不出垂直平面，命中的是无限延伸
// 的估算水平面（法线恒 +Y）或特征点，圆环于是恒水平躺着。3D 朝向依赖
// 未经验证的矩阵约定与不可靠的法线来源，2D 椭圆只依赖一个可验证的标量。
// 圆代表的是被观测物体的表面状态，不是手机水平仪：形状只取
// |法线 · 视线方向|，法线只取 ARKit 平面法线 / 激光雷达深度法线，
// 绝不用手机陀螺仪。
// 短长轴比 = |法线 · 视线方向|，视线方向指从被测点指向相机。
// 法线与视线平行（表面正对手机）→ 1，正圆；夹角 45° → 约 0.71 的椭圆；
// 法线与视线垂直（表面与视线平行）→ 0，细线。
// 已知局限：长轴固定画成水平的；侧向掠过墙面时真实长轴该是竖直的，
// 这里先按水平处理（构建 9 已验证过的形态）。

/// 圆盘在屏幕上的形状：短长轴比。
func discScreenRatio(normal: ArPoint, viewDirection: ArPoint) -> Double {
    Double(abs(simd_dot(normal.normalized, viewDirection.normalized)))
}

// MARK: 准星拖动 + 吸附震动

/// 准星拖动上限：手指最多把准星从屏幕中央挪开 160 逻辑像素。
let kReticleMaxDragPixels: Double = 160.0

/// 准星在屏幕上的位置：中央 + 手指拖动的偏移（圆形限幅，松手后回到中央）。
/// 返回的点钳在视图内。
func reticleScreenPoint(viewSize: CGSize, dragOffset: CGSize) -> CGPoint {
    var dx = dragOffset.width
    var dy = dragOffset.height
    let len = hypot(dx, dy)
    if len > kReticleMaxDragPixels {
        let scale = kReticleMaxDragPixels / len
        dx *= scale
        dy *= scale
    }
    let x = min(max(viewSize.width / 2 + dx, 0), viewSize.width)
    let y = min(max(viewSize.height / 2 + dy, 0), viewSize.height)
    return CGPoint(x: x, y: y)
}

/// 吸附震动触发：只有从“没吸住”变“吸住”的瞬间震一次；
/// 一直吸住、一直没吸住、两种吸住之间切换，都不震。
func shouldVibrateOnSnapChange(wasSnapped: Bool, isSnapped: Bool) -> Bool {
    !wasSnapped && isSnapped
}

/// 用于识别准星附近线段的距离阈值。
let kSegmentProximityMeters: Float = 0.10

// MARK: 图形识别：矩形 / 平行四边形自动补齐

/// 识别容差（按真机实测手感定，别太松以免把普通几条线硬凑成图形）：
/// 最短边 5 厘米；直角容差 ±10°；平行容差 10°；邻边夹角 30°~150°；
/// 对边长度差不超过 2 厘米或 10%；四点共面容差 3 厘米；同一点判定 1 毫米。
let kShapeMinEdgeMeters: Float = 0.05
let kShapeRightAngleToleranceDegrees = 10.0
let kShapeParallelToleranceDegrees = 10.0
let kShapeMinAdjacentAngleDegrees = 30.0
let kShapeMaxAdjacentAngleDegrees = 150.0
let kShapeLengthToleranceMeters: Float = 0.02
let kShapeLengthToleranceRatio: Float = 0.10
let kShapeCoplanarToleranceMeters: Float = 0.03
let kShapePointMatchMeters: Float = 0.001

enum ShapeKind {
    case rectangle
    case parallelogram

    var label: String {
        switch self {
        case .rectangle: return "矩形"
        case .parallelogram: return "平行四边形"
        }
    }
}

/// 识别出的一个图形：矩形或平行四边形。
struct ArShape: Identifiable {
    var id: String {
        corners.map { String(format: "%.3f,%.3f,%.3f", $0.x, $0.y, $0.z) }
            .sorted().joined(separator: "|")
    }

    let kind: ShapeKind
    /// 按顺序的四个角点。
    let corners: [ArPoint]
    /// 面积（平方米）= 相邻边向量叉积的模。
    let areaSquareMeters: Double
    /// 构成这个图形的用户线段 id。
    let sourceSegmentIds: [Int]
    /// 需要系统补的边（每条都是 from→to）；id 为 -1，表示不是用户量的。
    let missingEdges: [ArSegment]

    var center: ArPoint {
        corners.reduce(SIMD3<Float>(0, 0, 0), +) / Float(corners.count)
    }
}

private func samePoint(_ a: ArPoint, _ b: ArPoint) -> Bool {
    a.distance(to: b) <= kShapePointMatchMeters
}

private func hasSegment(_ segments: [ArSegment], _ a: ArPoint, _ b: ArPoint) -> Bool {
    segments.contains {
        (samePoint($0.from, a) && samePoint($0.to, b))
            || (samePoint($0.from, b) && samePoint($0.to, a))
    }
}

private func lengthsClose(_ a: Float, _ b: Float) -> Bool {
    abs(a - b) <= max(kShapeLengthToleranceMeters, kShapeLengthToleranceRatio * max(a, b))
}

private func isRightAngle(_ degrees: Double) -> Bool {
    abs(degrees - 90) <= kShapeRightAngleToleranceDegrees
}

private func isPlausibleAdjacentAngle(_ degrees: Double) -> Bool {
    degrees >= kShapeMinAdjacentAngleDegrees && degrees <= kShapeMaxAdjacentAngleDegrees
}

private func areParallel(_ a: ArPoint, _ b: ArPoint) -> Bool {
    let angle = angleBetween(a, b)
    return angle <= kShapeParallelToleranceDegrees || angle >= 180 - kShapeParallelToleranceDegrees
}

/// 两条线段共有的端点（0 个、1 个或 2 个；2 个表示两条线段重合）。
private func sharedEndpoints(_ a: ArSegment, _ b: ArSegment) -> [ArPoint] {
    var shared: [ArPoint] = []
    for p in [a.from, a.to] {
        if samePoint(p, b.from) || samePoint(p, b.to) {
            shared.append(p)
        }
    }
    return shared
}

/// U 形链 P0-P1-P2-P3：对边平行等长、四点共面、闭合边还没量过，
/// 就认作平行四边形（四个角都是直角时认作矩形），补最后一条边。
private func tryUChain(ids: [Int], pts: [ArPoint], segments: [ArSegment]) -> ArShape? {
    let p0 = pts[0], p1 = pts[1], p2 = pts[2], p3 = pts[3]
    let e1 = p1 - p0, e2 = p2 - p1, e3 = p3 - p2
    guard simd_length(e1) >= kShapeMinEdgeMeters,
          simd_length(e2) >= kShapeMinEdgeMeters,
          simd_length(e3) >= kShapeMinEdgeMeters else {
        return nil
    }
    let angle1 = angleBetween(e1, e2)
    let angle2 = angleBetween(e2, e3)
    guard isPlausibleAdjacentAngle(angle1), isPlausibleAdjacentAngle(angle2) else {
        return nil
    }
    guard areParallel(e1, e3), lengthsClose(simd_length(e1), simd_length(e3)) else {
        return nil
    }
    // 共面：P3 到平面 P0P1P2 的距离。
    let normal = simd_cross(e1, e2)
    guard simd_length(normal) > 1e-9 else { return nil }
    let dist = abs(simd_dot(p3 - p0, normal) / simd_length(normal))
    guard dist <= kShapeCoplanarToleranceMeters else { return nil }
    // 闭合边已经量过，说明图形量满了，没什么可补。
    guard !hasSegment(segments, p3, p0) else { return nil }
    let closing = p0 - p3
    guard simd_length(closing) >= kShapeMinEdgeMeters else { return nil }
    guard isPlausibleAdjacentAngle(angleBetween(e3, closing)),
          isPlausibleAdjacentAngle(angleBetween(closing, e1)) else {
        return nil
    }
    let isRectangle = isRightAngle(angle1) && isRightAngle(angle2)
    return ArShape(
        kind: isRectangle ? .rectangle : .parallelogram,
        corners: [p0, p1, p2, p3],
        areaSquareMeters: Double(simd_length(simd_cross(e1, e2))),
        sourceSegmentIds: ids,
        missingEdges: [ArSegment(id: -1, from: p3, to: p0)]
    )
}

/// 从已量的线段里识别矩形 / 平行四边形。
/// 只认一种够格的情况：三条边连成的链（U 形）。
/// L 形补全（构建 21 删掉）：两条共端点的邻边不再自动补边拼矩形、
/// 不再显示面积——用户说删掉。
/// 两条互不相接的平行线不认——容易把不同物体的边硬凑成图形。
/// 已经量满四条边的闭合图形不认，没什么可补的。
/// 单线、夹角过小（<30° 或 >150°）、边 <5cm 的都不认。
func recognizeShapes(_ segments: [ArSegment]) -> [ArShape] {
    guard segments.count >= 2 else { return [] }
    var shapes: [ArShape] = []

    // 先认 U 形：以每条线段为中间边，找两边各接一条的链。
    for s2 in segments {
        for s1 in segments where s1.id != s2.id {
            let shared12 = sharedEndpoints(s1, s2)
            guard shared12.count == 1 else { continue }
            let p1 = shared12[0]
            let p0 = samePoint(s1.from, p1) ? s1.to : s1.from
            let p2 = samePoint(s2.from, p1) ? s2.to : s2.from
            for s3 in segments where s3.id != s2.id && s3.id != s1.id {
                let shared23 = sharedEndpoints(s2, s3)
                guard shared23.count == 1, samePoint(shared23[0], p2) else { continue }
                let p3 = samePoint(s3.from, p2) ? s3.to : s3.from
                if let shape = tryUChain(ids: [s1.id, s2.id, s3.id], pts: [p0, p1, p2, p3], segments: segments) {
                    shapes.append(shape)
                }
            }
        }
    }

    // 去重：同一组角点只留一个图形（U 形正反两个方向会各认一次）。
    var seen = Set<String>()
    return shapes.filter { seen.insert($0.id).inserted }
}

// MARK: 自动识别：矩形
//
let kAutoDetectMinSizeMeters: Float = 0.05
/// 自动识别的停留时间：准星在同一图形上稳定 0.5 秒才显示。
let kAutoDetectDwellSeconds: TimeInterval = 0.5
/// 候选新鲜度：Vision 结果超过 0.5 秒没更新就当没了。
let kAutoDetectCandidateFreshSeconds: TimeInterval = 0.5
/// 候选匹配容差：新候选的角点与上一个相差在这个范围内才算同一个图形。
let kAutoDetectMatchMeters: Float = 0.03
/// 矩形直角容差：四个内角须在 90°±15° 内（比补边的 ±10° 松一档，
/// 因为深度噪声会让角点抖）。
let kAutoRectRightAngleToleranceDegrees = 15.0

/// coordinator 送来的矩形候选：Vision 角点经深度/平面反投影的三维点。
struct AutoRectangleCandidate {
    /// 循环顺序的四个角点。
    let corners: [ArPoint]
    let source: ReticleSource
}

/// 自动识别出的矩形（已校验）。
struct DetectedRectangle {
    let corners: [ArPoint]
    let longSideMeters: Float
    let shortSideMeters: Float
    let areaSquareMeters: Double
    let normal: ArPoint
    let source: ReticleSource

    var center: ArPoint {
        corners.reduce(SIMD3<Float>(0, 0, 0), +) / Float(max(corners.count, 1))
    }

    /// 停留键仅从本次停留的首帧生成。
    var dwellKey: String {
        corners.map { String(format: "%.2f,%.2f,%.2f", $0.x, $0.y, $0.z) }.joined(separator: "|")
    }

    /// 同一个矩形吗：角点逐一对上、差 ≤ 容差。
    func isSameAs(_ other: DetectedRectangle, tolerance: Float = kAutoDetectMatchMeters) -> Bool {
        guard corners.count == other.corners.count else { return false }
        return zip(corners, other.corners).allSatisfy { $0.distance(to: $1) <= tolerance }
    }
}

/// 四个角点量矩形：返回长边、短边、面积、法线；不合格返回 nil。
/// 要求：4 个点；四条边 ≥5cm；对边长度对得上（2cm 或 10% 内）；
/// 四个内角 90°±15°；第四点到前三点所在平面的距离 ≤2cm
/// （沿用同平面容差）。
func measureRectangleCorners(_ corners: [ArPoint]) -> (longSide: Float, shortSide: Float, area: Double, normal: ArPoint)? {
    guard corners.count == 4 else { return nil }
    let a = corners[0], b = corners[1], c = corners[2], d = corners[3]
    let ab = b - a, bc = c - b, cd = d - c, da = a - d
    let lens = [simd_length(ab), simd_length(bc), simd_length(cd), simd_length(da)]
    guard lens.allSatisfy({ $0 >= kAutoDetectMinSizeMeters }) else { return nil }
    guard lengthsClose(lens[0], lens[2]), lengthsClose(lens[1], lens[3]) else { return nil }
    // 四个内角：A 用 AB 与 AD，B 用 BA 与 BC，C 用 CB 与 CD，D 用 DC 与 DA。
    let angles = [
        angleBetween(ab, d - a),
        angleBetween(a - b, bc),
        angleBetween(b - c, cd),
        angleBetween(c - d, da),
    ]
    guard angles.allSatisfy({ abs($0 - 90) <= kAutoRectRightAngleToleranceDegrees }) else { return nil }
    // 共面：第四点到前三点所在平面的距离 ≤2cm。
    let n = simd_cross(ab, bc)
    guard simd_length(n) > 1e-9 else { return nil }
    let normal = n.normalized
    guard abs(simd_dot(d - a, normal)) <= kSamePlaneDistanceMeters else { return nil }
    let area = Double(simd_length(simd_cross(ab, d - a)))
    let side1 = simd_length(ab), side2 = simd_length(d - a)
    return (max(side1, side2), min(side1, side2), area, normal)
}

/// 屏幕点在多边形内吗（射线法；落在边界上也算在内）。纯函数，可测试。
func pointInPolygon(_ point: CGPoint, _ polygon: [CGPoint]) -> Bool {
    guard polygon.count >= 3 else { return false }
    var inside = false
    var j = polygon.count - 1
    for i in polygon.indices {
        let pi = polygon[i], pj = polygon[j]
        if (pi.y > point.y) != (pj.y > point.y),
           point.x < (pj.x - pi.x) * (point.y - pi.y) / (pj.y - pi.y) + pi.x {
            inside.toggle()
        }
        j = i
    }
    return inside
}

/// 多边形面积（鞋带公式，屏幕点数，取绝对值）。纯函数，可测试。
func polygonArea(_ polygon: [CGPoint]) -> CGFloat {
    guard polygon.count >= 3 else { return 0 }
    var sum: CGFloat = 0
    for i in polygon.indices {
        let p = polygon[i], q = polygon[(i + 1) % polygon.count]
        sum += p.x * q.y - q.x * p.y
    }
    return abs(sum) / 2
}

/// 自动识别停留计时：同一图形连续在准星下出现满 0.5 秒才显示；
/// 图形换了、没了就重计。纯逻辑，可测试。
struct AutoDetectDwell {
    private(set) var currentKey: String?
    private var since: TimeInterval = 0

    mutating func update(key: String?, now: TimeInterval, required: TimeInterval = kAutoDetectDwellSeconds) -> Bool {
        guard let key else {
            currentKey = nil
            return false
        }
        if key != currentKey {
            currentKey = key
            since = now
            return false
        }
        return now - since >= required
    }

    mutating func reset() {
        currentKey = nil
    }
}

// MARK: - ARMeasureModel：会话状态机（ObservableObject）
//
/// 准星落点的数据来源（顶部小字如实显示，供核验）。
enum ReticleSource: Equatable {
    case foregroundEdge
    /// 激光雷达深度点（平面法线对得上 / 仅深度法线两种子情况不区分显示）。
    case depth
    /// 已检测平面实际几何内的命中。
    case plane
    /// 估算平面（也包括场景网格）。
    case estimatedPlane

    var label: String {
        switch self {
        case .foregroundEdge: return "Foreground edge"
        case .depth: return "LiDAR depth"
        case .plane: return "Plane"
        case .estimatedPlane: return "Estimated plane"
        }
    }
}

/// Drawing only. No world coordinate, anchor, snap or depth can be recovered from this value.
struct RulerDisc: Equatable {
    let diameter: CGFloat
    let ratio: Double
    let rotation: Double

    func blended(from old: Self, elapsed: TimeInterval) -> Self {
        // Only smooth the outline. Never lag the aim or move a measured point.
        let weight = 1 - exp(-elapsed / 0.045)
        // The axes of an ellipse repeat every half-turn.
        let turn = (rotation - old.rotation).remainder(dividingBy: .pi)
        return Self(diameter: old.diameter + CGFloat(weight) * (diameter - old.diameter),
                    ratio: old.ratio + weight * (ratio - old.ratio),
                    rotation: old.rotation + weight * turn)
    }
}

/// Only called for a hit that passed this frame's complete neighborhood checks.
struct RulerSurfaceTrack {
    private var previous: (id: UUID?, point: ArPoint, time: TimeInterval)?
    private(set) var count = 0

    mutating func observe(_ hit: HitCandidate, time: TimeInterval) -> RulerEvidence {
        if let old = previous, old.id == hit.planeId, time > old.time,
           time - old.time < 0.10, simd_distance(old.point, hit.position) < 0.04 {
            count = min(3, count + 1)
        } else {
            count = 1
        }
        previous = (hit.planeId, hit.position, time)
        return count == 3 ? .edge : .previewSurface
    }
}

/// 准星当前状态（每帧由 coordinator 的 resolveReticle 更新）。
struct ReticleState: Equatable {
    let position: ArPoint
    let normal: ArPoint
    /// 法线是不是实测的：false 表示 normal 是“正对相机”的显示兜底，
    /// 不能用来判定同平面（构建 12）。
    let normalReliable: Bool
    let planeId: UUID?
    let snapKind: SnapKind
    var screenPoint: CGPoint
    /// 圆盘短长轴比 = |法线 · 视线方向|：1 正圆，0 细线。
    let discRatio: Double
    let source: ReticleSource
    var diameter: CGFloat = 72
    var rotation: Double = 0

    static func == (lhs: ReticleState, rhs: ReticleState) -> Bool {
        lhs.position == rhs.position
            && lhs.normal == rhs.normal
            && lhs.normalReliable == rhs.normalReliable
            && lhs.planeId == rhs.planeId
            && lhs.snapKind == rhs.snapKind
            && lhs.screenPoint == rhs.screenPoint
            && lhs.discRatio == rhs.discRatio
            && lhs.source == rhs.source
            && lhs.diameter == rhs.diameter && lhs.rotation == rhs.rotation
    }
}

/// 标签颜色：白（用户线段）、琥珀（补边/图形）、青（自动识别的矩形）。
enum LabelTint {
    case white
    case amber
    case cyan
}

/// 3D 场景覆盖层的标识（线段 / 补边 / 待定点 / 自动识别的图形）。
struct LabelOverlay: Identifiable, Equatable {
    let id: String
    let text: String
    let point: CGPoint
    let tint: LabelTint
}

/// 屏幕上线段的虚线：每段两个投影端点（+ 待定段），coordinator 每帧填入，
/// View 按它画黄色细虚线。
struct SegmentLineOverlay: Identifiable, Equatable {
    let id: String
    let from: CGPoint
    let to: CGPoint
    var startScale: CGFloat = 1
    var endScale: CGFloat = 1
    // 只保存本帧被挡的虚线序号，不让 SwiftUI 持有相机帧或深度图。
    private(set) var hiddenDashes: IndexSet = []

    // Inverse camera depth interpolates linearly along a projected segment.
    static func scale(_ inverseDepth: CGFloat) -> CGFloat {
        min(1.85, max(0.68, 0.55 + inverseDepth * 0.65))
    }

    // 留出接触面的深度噪声余量，避免框线贴着物体时忽明忽暗。
    static func isOccluded(depth: Float, by surface: Float?) -> Bool {
        guard let surface, surface.isFinite, surface > 0, depth.isFinite else { return false }
        return depth > surface + max(0.025, surface * 0.015)
    }

    mutating func maskDashes(startInverseZ: CGFloat, endInverseZ: CGFloat,
                             surfaceAt: (CGPoint) -> Float?) {
        var hidden = IndexSet()
        enumerateDashes { index, a, b, _, t in
            let inverseZ = (1 - t) * startInverseZ + t * endInverseZ
            let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            if inverseZ > 0, Self.isOccluded(depth: Float(1 / inverseZ), by: surfaceAt(mid)) {
                hidden.insert(index)
            }
        }
        hiddenDashes = hidden
    }

    func forEachDash(_ draw: (CGPoint, CGPoint, CGFloat) -> Void) {
        enumerateDashes { index, a, b, width, _ in
            if !hiddenDashes.contains(index) { draw(a, b, width) }
        }
    }

    private func enumerateDashes(_ visit: (Int, CGPoint, CGPoint, CGFloat, CGFloat) -> Void) {
        let dx = to.x - from.x, dy = to.y - from.y
        let length = hypot(dx, dy)
        guard length.isFinite, length > 0 else { return }
        func point(_ s: CGFloat) -> CGPoint {
            CGPoint(x: from.x + dx * (s / length), y: from.y + dy * (s / length))
        }
        var offset: CGFloat = 0
        var index = 0
        while offset < length {
            let scale = max(0.5, startScale + (endScale - startScale) * offset / length)
            let end = min(length, offset + 7 * scale)
            visit(index, point(offset), point(end), 2 * scale, (offset + end) / (2 * length))
            index += 1
            offset += 12 * scale
        }
    }
}

/// 端点圆点（构建 37）：和虚线同一层 2D 覆盖层、同一份投影坐标，
/// 每帧由 coordinator 填入。此前端点是 3D 小球、虚线是 2D 覆盖层，
/// 两路渲染帧时序差一帧，手机一动黄点就和线端分开一小截。
struct EndpointDotOverlay: Identifiable, Equatable {
    let id: String
    let point: CGPoint
    /// 待定点画琥珀大点，已完成线段端点画白点。
    let isPending: Bool
    var scale: CGFloat = 1
    var diameter: CGFloat { (isPending ? 14 : 10) * sqrt(scale) }
}

// MARK: 量角器圆盘（构建 28）

/// 量角器圆盘的平面基：两条边张成的平面法线 = 两边叉乘；
/// u 沿第一条边（零刻度方向），v = n × u，第二条边落在 +v 一侧
/// （θ2 ∈ [0, 180]）。两边近乎平行（夹角 < 1° 或 > 179°）时法线
/// 不可靠，返回 nil——只显示度数，不画盘。
func protractorBasis(vertex: ArPoint, firstEnd: ArPoint, secondEnd: ArPoint)
-> (normal: ArPoint, u: ArPoint, v: ArPoint, degrees: Double)? {
    let d1 = firstEnd - vertex, d2 = secondEnd - vertex
    let len1 = simd_length(d1), len2 = simd_length(d2)
    guard len1 >= kMinAngleRayMeters, len2 >= kMinAngleRayMeters else { return nil }
    let u = d1 / len1
    let d2n = d2 / len2
    let degrees = angleBetween(d1, d2)
    guard degrees >= 1, degrees <= 179 else { return nil }
    var n = simd_cross(u, d2n)
    let nLen = simd_length(n)
    guard nLen > 1e-6 else { return nil }
    n /= nLen
    // v = n × u：与 d2 同侧，保证第二条边落在 +v 方向。
    var v = simd_cross(n, u)
    if simd_dot(v, d2n) < 0 { v = -v; n = -n }
    return (normal: n, u: u, v: v.normalized, degrees: degrees)
}

/// 圆盘上角度 θ（度，0 = 第一条边方向）处的三维点：
/// vertex + r·(cosθ·u + sinθ·v)。
func protractorCirclePoint(vertex: ArPoint, radius: Float, angleDegrees: Double, u: ArPoint, v: ArPoint) -> ArPoint {
    let t = Float(angleDegrees) * Float.pi / 180
    return vertex + radius * (cos(t) * u + sin(t) * v)
}

/// 量角器圆盘上的一根刻度：外端在盘缘，内端向盘心缩进；
/// 每 30° 的刻度带数字，数字画在 labelPoint 处。
struct ProtractorTick: Equatable {
    let outer: CGPoint
    let inner: CGPoint
    let label: String?
    let labelPoint: CGPoint
}

/// 每帧由 coordinator 投影后填入的量角器圆盘（SwiftUI 叠加层画）。
/// 盘是半圆（0~180°，和实体量角器一样）：rim 是半圆弧点列，
/// diameter 是 0°/180° 两端的盘缘点；basis 为 nil（两边近乎平行）
/// 时 rim/ticks/arc 为空，只显示度数。
struct ProtractorDiscOverlay: Identifiable, Equatable {
    let id: String
    let center: CGPoint
    let rim: [CGPoint]
    let diameterStart: CGPoint?
    let diameterEnd: CGPoint?
    let ticks: [ProtractorTick]
    let arc: [CGPoint]
    let degreesText: String
    let degreesPoint: CGPoint
}

// 中心射线与可见前沿标记分别核验。两条射线不能互相借用深度。
enum RulerEvidence: Equatable {
    case plain, edge, ambiguous, previewSurface, conflict
    case foregroundEdge(screen: CGPoint)
    case missingCenter(near: Float?, far: Float?)

    func needsEdgeSearch(rayDepth: Float?) -> Bool {
        switch self {
        case .conflict, .ambiguous: return true
        case .missingCenter: return !permits(rayDepth ?? 0)
        case .plain, .previewSurface, .edge, .foregroundEdge: return false
        }
    }

    func permits(_ depth: Float) -> Bool {
        switch self {
        case .plain, .edge: return true
        case .ambiguous, .previewSurface, .conflict, .foregroundEdge: return false
        case let .missingCenter(near, far):
            guard let near, let far, depth.isFinite, depth > 0 else { return false }
            let tolerance = max(0.035, depth * 0.025)
            return near >= depth - tolerance && far - near <= 2 * tolerance
                && abs(depth - (near + far) * 0.5) <= tolerance
        }
    }
}

/// AR 视图的模式（构建 31，首页入口传入）：长度模式只量长度，
/// 不出角度、不出圆盘；量角模式自动出角度和圆盘、选点连续。
enum ARMeasureMode {
    case length
    case angle
    /// 激光测距（构建 43）：与 AR 尺共用同一套准星/落点逻辑，
    /// 只显示手机到准星落点的距离，不放点、不成段。
    case laser
}

// Camera coordinates use positive y upward. Quantize to avoid a jittering arrow.
func startBearing(x: Float, y: Float) -> Double {
    guard x.isFinite, y.isFinite, abs(x) + abs(y) > 0.0001 else { return .pi }
    let step = Double.pi / 36
    return (atan2(-Double(y), Double(x)) / step).rounded() * step
}

// 手动长度测量：相连的点共用一套刚性局部坐标。只让根锚点修正整组姿态。
// 不根据新的射线或平面找回旧点，独立的线段也不互相牵动。
struct RulerPose {
    private(set) var accepted: simd_float4x4
    private var candidate: simd_float4x4?
    private var since: TimeInterval = 0
    private var lastTime: TimeInterval?
    private var count = 0
    private var recovering = false

    init(at point: ArPoint) {
        accepted = matrix_identity_float4x4
        accepted.columns.3 = SIMD4<Float>(point, 1)
    }

    mutating func suspend() {
        candidate = nil
        recovering = true
        count = 0
    }

    private func close(_ a: simd_float4x4, _ b: simd_float4x4,
                       meters: Float, basis: Float) -> Bool {
        simd_distance(a.columns.3, b.columns.3) <= meters &&
        simd_distance(a.columns.0, b.columns.0) <= basis &&
        simd_distance(a.columns.1, b.columns.1) <= basis &&
        simd_distance(a.columns.2, b.columns.2) <= basis
    }

    // Only an absent observation or recovery at the accepted location may
    // bridge the display. Large jumps must hide even during the grace period.
    func nearAcceptedPose(_ pose: simd_float4x4) -> Bool {
        close(accepted, pose, meters: 0.015, basis: 0.025)
    }

    // 拒绝缩放、反射、非有限值。跳变或中断后需要多个不同时间戳的稳定观测。
    mutating func observe(_ pose: simd_float4x4, time: TimeInterval) -> Bool {
        guard time.isFinite, time > (lastTime ?? -1) else { return false }
        let gap = time - (lastTime ?? time)
        lastTime = time
        let x = pose.columns.0, y = pose.columns.1, z = pose.columns.2, p = pose.columns.3
        guard simd_length_squared(p).isFinite, abs(p.w - 1) < 0.0001,
              abs(x.w) + abs(y.w) + abs(z.w) < 0.0001,
              abs(simd_length_squared(x) - 1) < 0.0001,
              abs(simd_length_squared(y) - 1) < 0.0001,
              abs(simd_length_squared(z) - 1) < 0.0001,
              abs(simd_dot(x, y)) + abs(simd_dot(x, z)) + abs(simd_dot(y, z)) < 0.0001,
              simd_determinant(pose) > 0.999 else { suspend(); return false }
        if gap > 0.25 { suspend() }
        if recovering || !nearAcceptedPose(pose) {
            if let previous = candidate, close(previous, pose, meters: 0.003, basis: 0.006) {
                count += 1
            } else {
                candidate = pose
                since = time
                count = 1
            }
            guard count >= 5, time - since >= 0.10 else { return false }
        }
        recovering = false
        candidate = nil
        count = 0
        if !close(accepted, pose, meters: 0.00025, basis: 0.0002) {
            // Normalize the rotation so accumulated floating point error never scales a ruler.
            var rigid = simd_float4x4(simd_normalize(simd_quatf(pose)))
            rigid.columns.3 = SIMD4<Float>(p.x, p.y, p.z, 1)
            accepted = rigid
        }
        return true
    }
}

struct RulerPins {
    struct Pin {
        let root: UUID
        let local: ArPoint
    }
    private(set) var roots: [UUID: RulerPose] = [:]
    private(set) var pins: [UUID: Pin] = [:]
    private(set) var ends: [Int: (from: UUID, to: UUID)] = [:]
    private(set) var pending: UUID?

    private func xyz(_ point: SIMD4<Float>) -> ArPoint { ArPoint(point.x, point.y, point.z) }

    func world(_ id: UUID) -> ArPoint? {
        guard let pin = pins[id], let pose = roots[pin.root] else { return nil }
        return xyz(pose.accepted * SIMD4<Float>(pin.local, 1))
    }

    func endpoint(at point: ArPoint) -> UUID? {
        for pair in ends.values {
            if world(pair.from) == point { return pair.from }
            if world(pair.to) == point { return pair.to }
        }
        return nil
    }

    mutating func begin(_ point: ArPoint, snapping: Bool) {
        if snapping, let id = endpoint(at: point) {
            pending = id
        } else {
            let id = UUID()
            roots[id] = RulerPose(at: point)
            pins[id] = Pin(root: id, local: .zero)
            pending = id
        }
    }

    mutating func finish(_ segment: ArSegment, snapping: Bool) {
        guard let start = pending, let root = pins[start]?.root,
              let frame = roots[root]?.accepted else { return }
        let end: UUID
        if snapping, let target = endpoint(at: segment.to), let other = pins[target]?.root {
            end = target
            if other != root {
                // A deliberate join preserves the current world positions of both groups.
                let inverse = frame.inverse
                for (id, pin) in pins where pin.root == other {
                    if let point = world(id) {
                        pins[id] = Pin(root: root, local: xyz(inverse * SIMD4<Float>(point, 1)))
                    }
                }
                roots.removeValue(forKey: other)
            }
        } else {
            end = UUID()
            pins[end] = Pin(root: root, local: xyz(frame.inverse * SIMD4<Float>(segment.to, 1)))
        }
        ends[segment.id] = (start, end)
        pending = nil
    }

    mutating func discard(segment: Int? = nil) {
        pending = nil
        if let segment { ends.removeValue(forKey: segment) }
        let used = Set(ends.values.flatMap { [$0.from, $0.to] })
        pins = pins.filter { used.contains($0.key) }
        let remaining = Set(pins.values.map { $0.root })
        roots = roots.filter { remaining.contains($0.key) }
    }

    mutating func suspend() {
        for id in Array(roots.keys) { roots[id]?.suspend() }
    }

    mutating func update(_ transforms: [UUID: simd_float4x4], time: TimeInterval) -> Bool {
        var valid = true
        for id in Array(roots.keys) {
            guard let transform = transforms[id] else {
                roots[id]?.suspend()
                valid = false
                continue
            }
            if roots[id]?.observe(transform, time: time) != true { valid = false }
        }
        return valid
    }
}

struct RulerOverlay: Equatable {
    var lines: [SegmentLineOverlay] = []
    var dots: [EndpointDotOverlay] = []
    var labels: [LabelOverlay] = []
}

final class ARMeasureModel: ObservableObject {
    static var lastDiagnosticReport = "—"
    @Published var diagnosticReport = ""
    var placementStatus: String {
        if !trackingValid { return "Tracking" }
        if let edgeChallenger { return "Edge switch \(edgeChallenger.count)/3" }
        if reticle == nil && lengthDisc != nil {
            return lastProjectionError > 3 ? "Preview · projection" : "Preview only"
        }
        if lastProjectionError > 3 && reticle == nil { return "Projection > 3 pt" }
        if reticle == nil { return "No hit" }
        return lengthNeedsStability && !stability.isStable ? "Stabilizing" : "Ready"
    }
    @Published var startDirection: Double?
    var aimScreenPoint: CGPoint { reticle?.screenPoint ?? currentReticleScreenPoint() }
    /// 本次打开的模式（入口定死，运行中不变）。
    let mode: ARMeasureMode

    // MARK: 发布给 View 的状态

    let unit: RulerUnit
    var rangeWarning: String { unit == .inch ? "Stay within 16.4 ft" : "Stay within 5 m" }
    @Published private(set) var reticle: ReticleState?
    @Published private(set) var lengthDisc: RulerDisc?
    private var lastDiscTime: TimeInterval?
    var previewOnly: Bool {
        mode == .length && lengthDisc != nil &&
            (reticle == nil || edgeChallenger != nil || (lengthNeedsStability && !stability.isStable))
    }

    private func showDisc(_ disc: RulerDisc, at time: TimeInterval) {
        let next: RulerDisc
        if let old = lengthDisc, let lastDiscTime, time > lastDiscTime, time - lastDiscTime < 0.10 {
            next = disc.blended(from: old, elapsed: time - lastDiscTime)
        } else {
            next = disc
        }
        if next != lengthDisc { lengthDisc = next }
        lastDiscTime = time
    }

    // A rejected frame never refreshes this deadline or keeps any placeable data.
    private func transientMiss(at time: TimeInterval?) {
        guard trackingValid, let time, let lastDiscTime, time > lastDiscTime,
              time - lastDiscTime < 0.10 else { clearReticle(); return }
        invalidateMeasurement()
    }

    @Published private(set) var overlay = RulerOverlay()
    var segmentLines: [SegmentLineOverlay] { overlay.lines }
    var endpointDots: [EndpointDotOverlay] { overlay.dots }
    @Published private(set) var segments: [ArSegment] = []
    @Published private(set) var pendingPoint: ArPoint?
    /// 量角模式当前这个角已完成的段数（构建 33）：满 2 段（一个角）
    /// 就自动停、不再续链；撤销 / 断开 / 清空时归零重数。
    private var angleChainSegmentCount = 0
    /// 正在量的本段实时长度（有待定点时 = 待定点到准星的距离；否则为最后一段）。
    @Published private(set) var liveCurrentMeters: Double?
    @Published private(set) var activeShapes: [ArShape] = []
    var labelOverlays: [LabelOverlay] { overlay.labels }
    /// 共用端点夹角（构建 28）：两段共用一个端点时自动出现，
    /// 撤销 / 清空时相关的角一起消失。
    @Published private(set) var angles: [ArAngle] = []
    /// 实时预览角（构建 28）：放第二段时准星移动，角度实时变；
    /// 放下第二点就锁定、变成正式角，预览清掉。
    @Published private(set) var liveAngle: ArAngle?
    /// 量角器圆盘（构建 28）：coordinator 每帧投影后填入。
    @Published private(set) var protractorDiscs: [ProtractorDiscOverlay] = []
    /// 自动识别出的矩形（准星停留 0.5 秒后才出现；准星挪开即消失）。
    @Published private(set) var detectedRectangle: DetectedRectangle?
    @Published private(set) var message: String?
    /// 准星落点超出激光雷达可靠测距范围（构建 39，用户定）：
    /// 超过 5 米提示「超出测距范围，建议 5 米以内」。
    @Published private(set) var isOutOfRange = false
    /// 激光测距读数（构建 43）：相机到准星落点的距离（米），
    /// 与 AR 尺同一个落点、同一套平滑/校验；无落点时 nil。
    @Published private(set) var laserDistanceMeters: Double?
    private var laserReadoutSmoother = LaserReadoutSmoother()

    /// 设置开关（构建 19）：默认开，存 UserDefaults，重启 App 后还在。
    /// 自动吸附端点：已标记端点进白圈就吸上；关掉后落点就是准星当前位置。
    @Published var autoSnapEndpoints: Bool = true {
        didSet {
            defaults.set(autoSnapEndpoints, forKey: Self.autoSnapEndpointsKey)
            if !autoSnapEndpoints {
                clearEndpointLock()
            }
        }
    }
    /// 自动识别线段（构建 31）：检出线段的管线已删，开关改管自动识别的
    /// 矩形轮廓显示；关掉后不显示。默认开。
    @Published var autoDetectSegments: Bool = true {
        didSet {
            defaults.set(autoDetectSegments, forKey: Self.autoDetectSegmentsKey)
        }
    }
    /// 快门拍照回调（coordinator 在建会话时注册）：View 的快门钮调它。
    var capturePhotoHandler: (() -> Void)?
    private static let autoSnapEndpointsKey = "ar.autoSnapEndpoints"
    private static let autoDetectSegmentsKey = "ar.autoDetectSegments"
    private let defaults: UserDefaults
    @Published var dragOffset: CGSize = .zero
    @Published var viewSize: CGSize = .zero
    /// 场景实体版本号：线段 / 补边 / 待定点变化时 +1，coordinator 据此重建实体。
    @Published private(set) var sceneVersion = 0
    /// 本设备是否支持逐像素深度（静态能力查询结果，非本帧状态）。
    @Published private(set) var depthSupported = false

    /// 全部已量长度（米）。
    var totalMeters: Double { segments.reduce(0) { $0 + $1.meters } }

    // MARK: 内部状态

    private let measurement = ArMeasurement()
    private(set) var lengthPins = RulerPins()
    private var lengthNeedsStability = false
    private var lastCapture: TimeInterval?
    private var lastEdgeObservation: CGPoint?
    // A challenger is not a measurement until the switch is accepted.
    private var edgeChallenger: (point: ArPoint, time: TimeInterval, count: Int)?
    private var lastProjectionError: CGFloat = 0
    private var trackingValid = true
    private var lastValidPinFrame: TimeInterval?
    private(set) var previewingPins = false
    var pinsChanged: (() -> Void)?

    func suspendLengthTracking() {
        guard mode == .length else { return }
        trackingValid = false
        previewingPins = false
        lastValidPinFrame = nil
        lengthPins.suspend()
        clearReticle()
        publishOverlay(RulerOverlay())
        if startDirection != nil { startDirection = nil }
    }

    // Called before the new reticle is resolved, once for each ARFrame.
    @discardableResult
    func syncLengthPoses(_ poses: [UUID: simd_float4x4], time: TimeInterval) -> Bool {
        guard mode == .length else { return true }
        let lockedID = lockedEndpoint.flatMap { lengthPins.endpoint(at: $0) }
        trackingValid = lengthPins.update(poses, time: time)
        previewingPins = false
        guard trackingValid else {
            clearReticle()
            // One absent ARAnchor used to blank every line for the entire
            // recovery window. Reproject the last accepted geometry only.
            // Neither a miss nor a recovery sample extends the deadline.
            if let lastValidPinFrame, time > lastValidPinFrame, time - lastValidPinFrame < 0.18,
               lengthPins.roots.allSatisfy({ entry in
                   guard let pose = poses[entry.key] else { return true }
                   return entry.value.nearAcceptedPose(pose)
               }) {
                previewingPins = true
            } else {
                lastValidPinFrame = nil
                publishOverlay(RulerOverlay())
            }
            if startDirection != nil { startDirection = nil }
            return false
        }
        lastValidPinFrame = time
        if measurement.syncLength(lengthPins) {
            if let id = lockedID { lockedEndpoint = lengthPins.world(id) }
            segments = measurement.completed
            pendingPoint = measurement.current.first
            segmentsVersion += 1
            if !activeShapes.isEmpty { recomputeActiveShapes(force: true) }
        }
        return true
    }

    private let smoother = ReticleSmoother()
    /// 圆盘法线平滑状态（构建 41）。
    private var smoothedNormal: ArPoint?
    private let stability = PlacementStability()
    private var lastResolvedTime: TimeInterval = 0
    private var lastTarget: CGPoint?
    private var lastNearSegmentId: Int?
    private var lastShapeSegmentVersion = -1
    private var segmentsVersion = 0
    private var messageToken = 0
    /// 自动识别的停留计时（矩形）。
    private var rectangleDwell = AutoDetectDwell()
    private var dwellAnchor: DetectedRectangle?
    /// 已锁定的端点吸附（三维坐标锁定，手机挪动时只重投影，不重新算）
    /// + 它当前的屏幕位置（每帧由 resolveReticle 重投影）。
    private var lockedEndpoint: ArPoint?
    private var lockedEndpointScreenPoint: CGPoint?

    init(mode: ARMeasureMode = .length, defaults: UserDefaults = .standard) {
        self.mode = mode
        self.defaults = defaults
        unit = RulerUnit.preferred(defaults)
        autoSnapEndpoints = defaults.object(forKey: Self.autoSnapEndpointsKey) as? Bool ?? true
        autoDetectSegments = defaults.object(forKey: Self.autoDetectSegmentsKey) as? Bool ?? true
    }

    // MARK: 会话配置

    func setDepthSupported(_ supported: Bool) {
        depthSupported = supported
    }

    /// 清掉端点吸附锁定（放点完成 / 撤销 / 全清 / 准星丢失 / 关吸附时调）。
    private func clearEndpointLock() {
        lockedEndpoint = nil
        lockedEndpointScreenPoint = nil
    }

    // MARK: 准星解析（每帧由 coordinator 调用）

    /// 准星在屏幕上的位置：中央 + 手指拖动偏移（圆形限幅 160pt）。
    func currentReticleScreenPoint() -> CGPoint {
        reticleScreenPoint(viewSize: viewSize, dragOffset: dragOffset)
    }

    func foregroundHint(at time: TimeInterval, cameraTransform: simd_float4x4,
                        project: (ArPoint) -> CGPoint?) -> RulerEdgeHint? {
        guard mode == .length, trackingValid, let previous = reticle,
              previous.source == .foregroundEdge, previous.snapKind == .none,
              let lastCapture, time > lastCapture, time - lastCapture < 0.10,
              let lastTarget, lastTarget.distance(to: currentReticleScreenPoint()) <= 2,
              let screen = project(previous.position),
              screen.distance(to: currentReticleScreenPoint()) <= kRulerEdgeRadius else { return nil }
        let z = forwardDepth(previous.position, cameraTransform: cameraTransform)
        guard z.isFinite, z > 0 else { return nil }
        return RulerEdgeHint(screen: screen, depth: z)
    }

    func resolveReticle(
        depthPoint: ArPoint?,
        depthZ: Float?,
        depthNormal: ArPoint?,
        geometryHits: [HitCandidate],
        estimatedHits: [HitCandidate],
        cameraPosition: ArPoint,
        cameraTransform: simd_float4x4,
        frameTime: TimeInterval? = nil,
        evidence: RulerEvidence = .plain,
        project: (ArPoint) -> CGPoint?
    ) {
        let target = currentReticleScreenPoint()
        var measurementTarget = target
        let plane = selectPlaceableHit(geometryHits)
        let hint = frameTime.flatMap { foregroundHint(at: $0, cameraTransform: cameraTransform, project: project) }
        var evidence = evidence
        let pendingSwitch = edgeChallenger
        edgeChallenger = nil
        if let hint, var previous = reticle, evidence != .conflict {
            let rayDepth = (geometryHits + estimatedHits)
                .map { forwardDepth($0.position, cameraTransform: cameraTransform) }
                .filter { $0.isFinite && $0 > 0 }.min()
            let centerZ = depthPoint.map { forwardDepth($0, cameraTransform: cameraTransform) } ?? depthZ
            var nearSample: Float?
            if case let .missingCenter(near, _) = evidence { nearSample = near }
            let nearest = [centerZ, rayDepth, nearSample].compactMap { $0 }.min()
            let closer = nearest.map { $0 < hint.depth - 0.035 } ?? false
            let behind = (centerZ ?? rayDepth).map { $0 > hint.depth + max(0.055, hint.depth * 0.045) } ?? false
            // Bridge one brief dropout or a background flash. Keep the original
            // timestamp, projection gate and sample count. Never validate a miss.
            let missing = depthPoint == nil &&
                (nearest == nil || (nearSample != nil && !evidence.permits(rayDepth ?? 0)))
            if !closer, let lastEdgeObservation, hint.screen.distance(to: lastEdgeObservation) <= 3,
               (behind || evidence == .ambiguous || missing) {
                previous.screenPoint = hint.screen
                reticle = previous
                return
            }
            // The center sometimes measures the same edge between two assisted
            // samples. Keep the identity when the current measurement agrees.
            if !closer, (evidence == .plain || evidence == .edge),
               let depthPoint, previous.position.distance(to: depthPoint) <= 0.025,
               hint.screen.distance(to: target) <= 6 {
                // The usual midpoint path below still checks the 3 pt projection limit.
                evidence = .foregroundEdge(screen: target)
            }
        }
        var position: ArPoint
        var surfaceNormal: ArPoint?
        var planeID: UUID?
        var source: ReticleSource
        if mode == .length, case let .foregroundEdge(screen) = evidence {
            // Only a current measured foreground pixel can enter this path.
            // The center ray can veto it but never replace it with a floor hit.
            guard trackingValid, frameTime != nil, let point = depthPoint,
                  screen.distance(to: target) <= kRulerEdgeRadius,
                  let projected = project(point), projected.distance(to: screen) <= 3,
                  projected.distance(to: target) <= kRulerEdgeRadius,
                  (0.05...5).contains(point.distance(to: cameraPosition)),
                  forwardDepth(point, cameraTransform: cameraTransform) > 0,
                  !(geometryHits + estimatedHits).contains(where: {
                      $0.distance > 0 && $0.distance + 0.035 < point.distance(to: cameraPosition)
                  }) else { clearReticle(); return }
            position = point
            surfaceNormal = depthNormal
            planeID = nil
            source = .foregroundEdge
            measurementTarget = screen
            lengthNeedsStability = true
        } else if mode == .length {
            lastProjectionError = 0
            guard trackingValid, evidence != .conflict else { clearReticle(); return }
            if evidence == .ambiguous {
                transientMiss(at: frameTime)
                return
            }
            guard let resolved = resolveLengthSurfaceHit(
                target: target,
                depthPoint: depthPoint,
                depthNormal: depthNormal,
                geometryHits: geometryHits,
                estimatedHits: estimatedHits,
                cameraPosition: cameraPosition,
                project: project
            ) else {
                transientMiss(at: frameTime)
                isOutOfRange = (depthZ ?? 0) > 5
                return
            }
            let ray = (estimatedHits + geometryHits).filter { $0.distance.isFinite && $0.distance > 0 }
                .min { $0.distance < $1.distance }
            let disagreement = depthPoint.flatMap { depth in ray.map { $0.position.distance(to: depth) } } ?? 0
            let candidateDepth = forwardDepth(resolved.position, cameraTransform: cameraTransform)
            if evidence == .previewSurface {
                guard let frameTime, let normal = resolved.normal,
                      candidateDepth > 0, let pixel = project(resolved.position),
                      pixel.distance(to: target) <= 3 else { transientMiss(at: frameTime); return }
                let disc = projectedDisc(at: resolved.position, normal: normal, camera: cameraPosition,
                                         cameraTransform: cameraTransform, project: project)
                let ratio = discScreenRatio(normal: normal, viewDirection: cameraPosition - resolved.position)
                invalidateMeasurement()
                showDisc(RulerDisc(diameter: disc.diameter, ratio: ratio, rotation: disc.rotation), at: frameTime)
                return
            }
            guard evidence.permits(candidateDepth),
                  !(evidence == .edge && disagreement > 0.05 && resolved.source != .depth) else {
                clearReticle()
                return
            }
            lengthNeedsStability = evidence != .plain || disagreement > 0.05
            position = resolved.position
            surfaceNormal = resolved.normal
            planeID = resolved.planeId
            source = resolved.source
        } else if let depthPoint {
            // A nearer geometry hit contradicts a distant depth reading.
            // Reject both instead of snapping to either surface.
            if depthSupported, let plane,
               plane.position.distance(to: cameraPosition) + 0.08 < depthPoint.distance(to: cameraPosition) {
                clearReticle()
                return
            }
            position = depthPoint
            let matchingPlane = plane.flatMap { hit -> HitCandidate? in
                guard hit.position.distance(to: depthPoint) <= 0.025 else { return nil }
                if let depthNormal, let planeNormal = hit.normal, abs(simd_dot(planeNormal, depthNormal)) < 0.90 { return nil }
                return hit
            }
            let usablePlane = depthSupported ? matchingPlane : plane
            surfaceNormal = usablePlane?.normal ?? depthNormal
            planeID = usablePlane?.planeId
            source = .depth
        } else if !depthSupported, let plane {
            position = plane.position
            surfaceNormal = plane.normal
            planeID = plane.planeId
            source = .plane
        } else if !depthSupported, let estimated = bestEstimatedHit(estimatedHits) {
            position = estimated.position
            surfaceNormal = estimated.normal
            planeID = nil
            source = .estimatedPlane
        } else {
            clearReticle()
            // 没落点但深度读数已超 5 米：同样提示超出测距范围。
            isOutOfRange = (depthZ ?? 0) > 5
            return
        }

        // A rejected LiDAR observation cannot be replaced by background geometry.
        if mode != .length && depthSupported {
            guard let projected = project(position), projected.distance(to: target) <= 3 else {
                clearReticle()
                return
            }
        }
        if mode != .length, !depthSupported, source == .depth, let projectedDepth = project(position),
           projectedDepth.distance(to: target) > 15 {
            if let plane {
                position = plane.position
                surfaceNormal = plane.normal
                planeID = plane.planeId
                source = .plane
            } else {
                clearReticle()
                isOutOfRange = (depthZ ?? 0) > 5
                return
            }
        }

        let normal = surfaceNormal ?? (cameraPosition - position).normalized
        // 法线是否实测：surfaceNormal 为 nil 时 normal 是“正对相机”
        // 的显示兜底，不可靠——不能拿它去判定同平面（构建 12）。
        let normalReliable = surfaceNormal != nil
        // 端点吸附（构建 31）：吸附目标只剩用户自己标过的点。
        // 白圈规则——已标记端点投影进圆心 12pt 就吸上并锁定；锁住后
        // 小幅手抖不掉，只有往外拖出解锁半径 18pt 才松开；松开后
        // 挪回圈内重新吸上。拖动准星时每帧重新判定。
        // 设置开关：关掉自动吸附端点后，落点就是准星当前位置，不吸端点。
        var point = position
        var snapKind: SnapKind = .none
        var endpoint: ArPoint?
        if autoSnapEndpoints {
            // 锁定点每帧重投影（锁的是三维坐标，屏幕位置跟着相机走）。
            if let locked = lockedEndpoint {
                lockedEndpointScreenPoint = project(locked)
                if lockedEndpointScreenPoint == nil {
                    lockedEndpoint = nil
                    lockedEndpointScreenPoint = nil
                }
            }
            // 锁住时先看还出没出解锁半径：18pt 内保住锁，手抖不掉；
            // 拖出去了才松开，再看圈内有没有别的端点。
            if let locked = lockedEndpoint, let lockedScreen = lockedEndpointScreenPoint,
               (!depthSupported || locked.distance(to: position) <= 0.04),
               lockedScreen.distance(to: target) <= kEndpointSnapExitRadiusPoints {
                endpoint = locked
                snapKind = .endpoint
            } else {
                lockedEndpoint = nil
                lockedEndpointScreenPoint = nil
                // 最近的已标记端点（投影进圆心 12pt 才算进圈）。
                var nearest: ArPoint?
                var nearestScreen: CGPoint?
                var nearestDist = kEndpointSnapRadiusPoints
                for candidate in measurement.completedEndpoints {
                    guard let screen = project(candidate) else { continue }
                    let d = screen.distance(to: target)
                    if d < nearestDist && (!depthSupported || candidate.distance(to: position) <= 0.04) {
                        nearestDist = d
                        nearest = candidate
                        nearestScreen = screen
                    }
                }
                if let nearest, let nearestScreen {
                    lockedEndpoint = nearest
                    lockedEndpointScreenPoint = nearestScreen
                    endpoint = nearest
                    snapKind = .endpoint
                }
            }
            if let endpoint {
                point = endpoint
            }
        } else {
            lockedEndpoint = nil
            lockedEndpointScreenPoint = nil
        }
        // A single competing pixel on the opposite side must not replace
        // the visible corner. Compare in this frame's camera coordinates.
        // The old capture expires normally, even under continuous competition.
        if let hint, let frameTime, endpoint == nil, var previous = reticle,
           let lastEdgeObservation, hint.screen.distance(to: lastEdgeObservation) <= 3,
           let pixel = project(point), pixel.distance(to: measurementTarget) <= 3,
           hint.screen.distance(to: pixel) > 6,
           forwardDepth(point, cameraTransform: cameraTransform) >= hint.depth - 0.025 {
            var count = 1
            if let pendingSwitch, frameTime > pendingSwitch.time,
               pendingSwitch.point.distance(to: point) <= 0.015,
               let prior = project(pendingSwitch.point), prior.distance(to: pixel) <= 3 {
                count = pendingSwitch.count + 1
            }
            if count < 3 {
                edgeChallenger = (point, frameTime, count)
                lengthNeedsStability = true
                previous.screenPoint = hint.screen
                reticle = previous
                return
            }
        }
        if let frameTime, let lastCapture, mode == .length,
           frameTime <= lastCapture || frameTime - lastCapture > 0.12 {
            stability.reset()
        }
        // Use raw observations for stability. Once an edge is acquired, suppress
        // sub-pixel noise in world space, never by freezing a screen coordinate.
        var edgePosition: ArPoint?
        if source == .foregroundEdge, endpoint == nil, let previous = reticle, let hint,
           previous.position.distance(to: point) <= 0.025,
           hint.screen.distance(to: measurementTarget) <= 6 {
            if hint.screen.distance(to: measurementTarget) <= 3,
               previous.position.distance(to: point) <= 0.015 {
                edgePosition = previous.position
            } else {
                let midpoint = (previous.position + point) * 0.5
                if let pixel = project(midpoint), pixel.distance(to: measurementTarget) <= 3,
                   pixel.distance(to: target) <= kRulerEdgeRadius {
                    edgePosition = midpoint
                }
            }
        }
        if let previous = reticle, let lastTarget,
           previous.source != source || previous.planeId != planeID ||
           previous.position.distance(to: point) > 0.05 ||
           previous.snapKind != snapKind || screenDistance(lastTarget, target) > 2 ||
           (source == .foregroundEdge && endpoint == nil && edgePosition == nil) {
            stability.reset()
            smoother.reset()
            smoothedNormal = nil
        }
        stability.add(point)
        // 锁定后落点就是锁定坐标，不再经过平滑（锁定点在世界坐标里不动）。
        let displayed = endpoint ?? edgePosition ?? ((mode == .length || depthSupported) ? point : smoother.smooth(point))
        let actualProjection = project(displayed)
        if mode == .length {
            lastCapture = frameTime
            lastProjectionError = actualProjection?.distance(to: measurementTarget) ?? .infinity
            if frameTime != nil && (actualProjection == nil || (endpoint == nil && lastProjectionError > 3)) {
                transientMiss(at: frameTime)
                return
            }
        }
        let projected = actualProjection ?? target
        lastTarget = target
        lastEdgeObservation = source == .foregroundEdge ? projected : nil
        lastResolvedTime = ProcessInfo.processInfo.systemUptime

        // 法线平滑（构建 41）：逐帧法线噪声让圆盘椭圆颤动，
        // 指数滑动平均后圆盘贴面稳定；方向翻转时直接换新法线。
        let displayNormal: ArPoint
        if let lastNormal = smoothedNormal, simd_dot(lastNormal, normal) > 0 {
            displayNormal = (lastNormal + kReticleNormalSmoothingAlpha * (normal - lastNormal)).normalized
        } else {
            displayNormal = normal
        }
        smoothedNormal = displayNormal

        var next = ReticleState(
            position: displayed, normal: displayNormal, normalReliable: normalReliable,
            planeId: planeID, snapKind: snapKind,
            screenPoint: projected, discRatio: discScreenRatio(
                normal: displayNormal, viewDirection: (cameraPosition - displayed).normalized
            ),
            source: source
        )
        // 激光尺和 AR 尺共用同一套准星：圆盘大小按 12cm 世界直径投影，
        // 远了自然变小（构建 126，之前漏了 .laser 固定 72pt）。
        if mode == .length || mode == .laser {
            let disc = projectedDisc(at: displayed, normal: displayNormal, camera: cameraPosition,
                                     cameraTransform: cameraTransform, project: project)
            next.diameter = disc.diameter
            next.rotation = disc.rotation
        }
        if mode == .length, let frameTime {
            showDisc(RulerDisc(diameter: next.diameter, ratio: next.discRatio, rotation: next.rotation), at: frameTime)
        }
        reticle = next
        // 超出测距范围提示（构建 39）：落点离相机超过 5 米，
        // 激光雷达深度不可靠，提示用户走近到 5 米以内再量。
        let outOfRange = cameraPosition.distance(to: displayed) > 5
        if outOfRange != isOutOfRange {
            isOutOfRange = outOfRange
        }
        if mode == .laser {
            let measured = Double(cameraPosition.distance(to: displayed))
            let shown = laserReadoutSmoother.update(measured, at: ProcessInfo.processInfo.systemUptime)
            if laserDistanceMeters != shown { laserDistanceMeters = shown }
        }
        let liveTarget = displayed
        liveCurrentMeters = pendingPoint.map { Double($0.distance(to: liveTarget)) }
            ?? measurement.lastSegmentMeters
        // 实时预览角（构建 28）：放第二段时准星移动，角度实时变。
        updateLiveAngle(liveTarget: liveTarget, snapKind: snapKind)
    }

    func clearReticle() {
        if lengthDisc != nil { lengthDisc = nil }
        lastDiscTime = nil
        invalidateMeasurement()
    }

    private func invalidateMeasurement() {
        smoother.reset()
        smoothedNormal = nil
        stability.reset()
        clearEndpointLock()
        lastTarget = nil
        lastCapture = nil
        lastEdgeObservation = nil
        edgeChallenger = nil
        lengthNeedsStability = false
        liveAngle = nil
        isOutOfRange = false
        laserReadoutSmoother.reset()
        laserDistanceMeters = nil
        if reticle != nil {
            reticle = nil
            liveCurrentMeters = pendingPoint == nil ? measurement.lastSegmentMeters : nil
        }
    }

    private func screenDistance(_ first: CGPoint, _ second: CGPoint) -> CGFloat {
        hypot(first.x - second.x, first.y - second.y)
    }

    // MARK: 放点 / 撤销 / 清除

    func handleRoundButtonTap() { placePoint() }

    /// Confirm against the position shown just before the release.
    func handleReticleDragEnded(at offset: CGSize) {
        dragOffset = hypot(offset.width, offset.height) < 12 ? .zero : offset
        defer { dragOffset = .zero }
        guard reticle != nil else {
            setMessage(previewOnly ? "Wait for the point to settle" : (isOutOfRange ? rangeWarning : "Move your phone and aim at a surface"))
            return
        }
        guard let lastTarget, screenDistance(lastTarget, currentReticleScreenPoint()) <= 3 else {
            setMessage("Hold steady before releasing")
            return
        }
        handleRoundButtonTap()
    }

    private func didComplete(_ segment: ArSegment) {
        pendingPoint = nil
        clearEndpointLock()
        segments = measurement.completed
        segmentsVersion += 1
        sceneVersion += 1
        liveCurrentMeters = segment.meters
        liveAngle = nil
        recomputeAngles()
        recomputeActiveShapes(force: true)
        // 量角模式选点：第一段完成后续链（顶点就是第二段起点）；
        // 第二段完成、量完一个角就自动停（构建 33，用户定），
        // 不再续链，虚线消失，下一个角重新选三个点。
        if mode == .angle {
            angleChainSegmentCount += 1
            if angleChainSegmentCount >= 2 {
                angleChainSegmentCount = 0
            } else {
                measurement.addPoint(segment.to)
                pendingPoint = segment.to
            }
        }
    }


    // Legacy angle slots. Length mode is exclusively synchronized by stable root UUID.
    var anchorSlots: [(key: String, position: ArPoint)] {
        guard mode != .length else { return [] }
        var slots: [(key: String, position: ArPoint)] = []
        if let pendingPoint {
            slots.append((key: "pending", position: pendingPoint))
        }
        for segment in segments {
            slots.append((key: "seg-\(segment.id)-from", position: segment.from))
            slots.append((key: "seg-\(segment.id)-to", position: segment.to))
        }
        return slots
    }

    /// ARAnchor 修正后的位置回填（构建 36）。
    func applyAnchorPosition(key: String, position: ArPoint) {
        guard mode != .length else { return }
        if key == "pending" {
            guard pendingPoint != nil else { return }
            measurement.applyPendingPosition(position)
            pendingPoint = position
            sceneVersion += 1
            return
        }
        let parts = key.split(separator: "-")
        guard parts.count == 3, parts[0] == "seg", let segmentId = Int(parts[1]) else { return }
        measurement.applySegmentEndpointPosition(
            segmentId: segmentId, isFrom: parts[2] == "from", position: position
        )
        segments = measurement.completed
        segmentsVersion += 1
        sceneVersion += 1
        recomputeAngles()
    }

    func placePoint() {
        // 激光测距只读距离，不放点（构建 43）。
        guard mode != .laser else { return }
        guard let current = reticle else {
            setMessage("Aim at a surface")
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if mode == .length {
            guard trackingValid, edgeChallenger == nil, !lengthNeedsStability || stability.isStable else {
                setMessage("Wait for the point to settle")
                return
            }
            if let captured = lastCapture {
                let age = now - captured
                guard age >= -0.01, age < 0.10,
                      current.snapKind == .endpoint || lastProjectionError <= 3 else {
                    setMessage("Hold steady before releasing")
                    return
                }
            }
        }
        guard let resolvedTarget = lastTarget,
              screenDistance(resolvedTarget, currentReticleScreenPoint()) <= 2,
              (mode == .length || stability.isStable), now - lastResolvedTime < 0.2 else {
            setMessage("Wait for the point to settle")
            return
        }
        // 加号取点：reticle.position 本身就是吸附后的坐标（吸上端点时
        // 就是那个端点的精确坐标），直接用它，不再另取锁定坐标。
        let position = current.position
        if measurement.hasPendingPoint {
            if mode == .angle, let vertex = pendingPoint {
                guard vertex.distance(to: position) >= kMinAngleRayMeters else {
                    setMessage("Move farther from the vertex")
                    return
                }
                if angleChainSegmentCount == 0 {
                    // Store the first ray toward the vertex so both rays share the first tap.
                    measurement.undo()
                    let firstRay = measurement.addSegment(from: position, to: vertex)
                    didComplete(firstRay)
                    return
                }
                if let first = measurement.completed.last,
                   first.from.distance(to: position) < kMinAngleRayMeters {
                    setMessage("Choose a different endpoint")
                    return
                }
            }
            if let segment = measurement.addPoint(position, lockDistance: mode == .length) {
                if mode == .length {
                    lengthPins.finish(segment, snapping: current.snapKind == .endpoint)
                    _ = measurement.syncLength(lengthPins)
                }
                didComplete(segment)
                if mode == .length { pinsChanged?() }
            }
        } else {
            measurement.addPoint(position)
            pendingPoint = position
            if mode == .length {
                lengthPins.begin(position, snapping: current.snapKind == .endpoint)
                pinsChanged?()
            }
            clearEndpointLock()
            sceneVersion += 1
        }
    }

    /// 撤销：按一下退一步。先撤没放完的待定点；没有待定点时删掉最后一段。
    /// 量角模式链条锚点（待定点 = 上一段终点）时，撤销删掉锚点所属的
    /// 最后一段，锚点退到上一段终点；量完一段后按撤销必须有反应。
    func undo() {
        if measurement.hasPendingPoint {
            if mode == .angle, angleChainSegmentCount == 1, let first = measurement.completed.last {
                measurement.removeSegment(id: first.id)
                angleChainSegmentCount = 0
                segments = measurement.completed
                segmentsVersion += 1
                liveAngle = nil
                clearEndpointLock()
                recomputeAngles()
                recomputeActiveShapes(force: true)
                sceneVersion += 1
                return
            }
            // 普通待定点（用户刚放的第一点）：只撤它。
            measurement.undo()
            pendingPoint = nil
            if mode == .length {
                lengthPins.discard()
                pinsChanged?()
            }
            clearEndpointLock()
            sceneVersion += 1
            return
        }
        // 没有待定点：删掉最后一段；量角模式下锚点退到上一段终点。
        guard let last = measurement.completed.last else { return }
        measurement.removeSegment(id: last.id)
        if mode == .length {
            lengthPins.discard(segment: last.id)
            pinsChanged?()
        }
        segments = measurement.completed
        segmentsVersion += 1
        if mode == .angle, let newLast = measurement.completed.last,
           newLast.to.distance(to: last.from) <= kSharedEndpointToleranceMeters {
            angleChainSegmentCount = 1
            pendingPoint = newLast.to
            measurement.addPoint(newLast.to)
        }
        clearEndpointLock()
        recomputeAngles()
        recomputeActiveShapes(force: true)
        sceneVersion += 1
    }

    /// 量角模式断开链条：下一段不再续在上一段终点上，另起一段。
    /// 只清待定的链条起点，不删已完成线段。
    func breakChain() {
        guard mode == .angle else { return }
        angleChainSegmentCount = 0
        measurement.undo()
        pendingPoint = nil
        clearEndpointLock()
        sceneVersion += 1
    }

    /// 量角模式链条是否激活：待定点就是上一段的终点，下一段会续上。
    var isChainActive: Bool {
        mode == .angle && pendingPoint != nil && angleChainSegmentCount == 1
    }

    /// 还能不能撤销：有待定点，或至少有一段已完成线段。
    var canUndo: Bool {
        pendingPoint != nil || !measurement.completed.isEmpty
    }


    func clearAll() {
        angleChainSegmentCount = 0
        measurement.clear()
        if mode == .length {
            lengthPins = RulerPins()
            lastValidPinFrame = nil
            previewingPins = false
            trackingValid = true
            publishOverlay(RulerOverlay())
            clearReticle()
            pinsChanged?()
        }
        clearEndpointLock()
        pendingPoint = nil
        segments = []
        activeShapes = []
        angles = []
        liveAngle = nil
        protractorDiscs = []
        segmentsVersion += 1
        sceneVersion += 1
        liveCurrentMeters = nil
        lastNearSegmentId = nil
    }

    // MARK: 图形识别门控

    /// 图形识别只在准星停留在某条线段上时展示：只认包含该线段的图形
    /// （U 形三条边链，见 recognizeShapes；L 形补全构建 21 已删）。
    /// 准星离开线段时图形隐藏；线段变化时强制重算。
    func updateActiveShapes(nearSegment: ArSegment?) {
        let nearId = nearSegment?.id
        if nearId == lastNearSegmentId, lastShapeSegmentVersion == segmentsVersion {
            return
        }
        lastNearSegmentId = nearId
        lastShapeSegmentVersion = segmentsVersion
        recomputeActiveShapes(force: false)
    }

    private func recomputeActiveShapes(force: Bool) {
        // 量角模式不做图形补边（构建 33，用户：选点时还有别的点
        // 自动出现）：量角器只显示用户选的点，不自动补边/出面积。
        guard mode == .length else {
            if !activeShapes.isEmpty {
                activeShapes = []
                sceneVersion += 1
            }
            return
        }
        let all = recognizeShapes(measurement.completed)
        let filtered: [ArShape]
        if let nearId = lastNearSegmentId {
            filtered = all.filter { $0.sourceSegmentIds.contains(nearId) }
        } else {
            filtered = []
        }
        if force || filtered.map(\.id) != activeShapes.map(\.id) {
            activeShapes = filtered
            sceneVersion += 1
        }
    }

    // MARK: 自动识别：矩形

    /// 矩形候选（coordinator 每帧送来；nil 表示本帧没检到，或被门控拦住）。
    /// 校验 + 同一矩形停留满 0.5 秒后才发布；准星挪开、矩形换了就隐藏重计。
    func updateAutoRectangle(_ candidate: AutoRectangleCandidate?, now: TimeInterval) {
        // 量角模式不自动识别矩形（构建 33）：不自动出现角点。
        guard mode == .length, let candidate,
              let measured = measureRectangleCorners(candidate.corners) else {
            dwellAnchor = nil
            rectangleDwell.reset()
            hideAutoRectangle()
            return
        }
        let rect = DetectedRectangle(
            corners: candidate.corners,
            longSideMeters: measured.longSide, shortSideMeters: measured.shortSide,
            areaSquareMeters: measured.area, normal: measured.normal,
            source: candidate.source
        )
        // Anchor the entire dwell window to the first observation, not rounded
        // coordinates from each frame. Vision can rotate the first corner.
        let matches = dwellAnchor.map { anchor in
            (0..<4).contains { offset in
                (0..<4).allSatisfy { i in
                    let delta = anchor.corners[i] - rect.corners[(i + offset) % 4]
                    return simd_length(delta) <= kAutoDetectMatchMeters
                }
            }
        } ?? false
        if !matches {
            dwellAnchor = rect
            rectangleDwell.reset()
            hideAutoRectangle()
        }
        guard let anchor = dwellAnchor else { return }
        if rectangleDwell.update(key: anchor.dwellKey, now: now) {
            if let current = detectedRectangle, current.isSameAs(rect) {
                // 同一个矩形，角点挪动超过 1cm 才更新显示，避免每帧重建实体。
                if !current.isSameAs(rect, tolerance: 0.01) {
                    detectedRectangle = rect
                    sceneVersion += 1
                }
            } else {
                detectedRectangle = rect
                sceneVersion += 1
            }
        }
    }

    private func hideAutoRectangle() {
        if detectedRectangle != nil {
            detectedRectangle = nil
            sceneVersion += 1
        }
    }

    // MARK: 标签覆盖层（coordinator 每帧投影后填入）

    func publishOverlay(_ next: RulerOverlay) {
        if overlay != next { overlay = next }
    }

    /// 量角器圆盘（coordinator 每帧投影后填入）。
    func setProtractorDiscs(_ discs: [ProtractorDiscOverlay]) {
        if discs != protractorDiscs {
            protractorDiscs = discs
        }
    }

    // MARK: 夹角（构建 28）

    /// 从已完成线段重算全部共用端点夹角；线段变化时调。
    private func recomputeAngles() {
        // 长度模式不出角度：尺里只量长度。
        guard mode == .angle else {
            if !angles.isEmpty { angles = [] }
            return
        }
        let next = anglesFromSegments(measurement.completed)
        if next != angles {
            angles = next
        }
    }

    /// 放第二段时的实时预览角：待定点是共用端点（情形一），或准星
    /// 正吸在已有端点上（情形二）时才有；否则为 nil。
    /// 只在角度变化超过 0.05° 时才发布，避免每帧抖动重画。
    private func updateLiveAngle(liveTarget: ArPoint, snapKind: SnapKind) {
        // 长度模式不出角度预览。
        guard mode == .angle else {
            if liveAngle != nil { liveAngle = nil }
            return
        }
        var preview: ArAngle?
        if angleChainSegmentCount == 1, let pending = pendingPoint {
            // 情形一：待定点本身就是已有端点——第二段从它出发，
            // 另一条边是待定点所在已完成线段的另一端。
            if let host = measurement.completed.last(where: { segment in
                segment.from.distance(to: pending) <= kSharedEndpointToleranceMeters
                    || segment.to.distance(to: pending) <= kSharedEndpointToleranceMeters
            }) {
                let otherEnd = host.from.distance(to: pending) <= kSharedEndpointToleranceMeters ? host.to : host.from
                let rayLive = liveTarget - pending
                if simd_length(rayLive) >= kMinAngleRayMeters,
                   otherEnd.distance(to: pending) >= kMinAngleRayMeters {
                    let degrees = angleBetween(otherEnd - pending, rayLive)
                    preview = ArAngle(
                        id: "live", vertex: pending, firstEnd: otherEnd, secondEnd: liveTarget,
                        degrees: degrees, firstSegmentId: host.id, secondSegmentId: -1
                    )
                }
            }
            // 情形二：待定点是新点，准星正吸在已有端点上——
            // 第二点落上去就成段、共用那个端点。
            if preview == nil, snapKind == .endpoint,
               let vertex = reticle?.position,
               let host = measurement.completed.last(where: { segment in
                   segment.from.distance(to: vertex) <= kSharedEndpointToleranceMeters
                       || segment.to.distance(to: vertex) <= kSharedEndpointToleranceMeters
               }) {
                let otherEnd = host.from.distance(to: vertex) <= kSharedEndpointToleranceMeters ? host.to : host.from
                if otherEnd.distance(to: vertex) >= kMinAngleRayMeters,
                   pending.distance(to: vertex) >= kMinAngleRayMeters {
                    let degrees = angleBetween(otherEnd - vertex, pending - vertex)
                    preview = ArAngle(
                        id: "live", vertex: vertex, firstEnd: otherEnd, secondEnd: pending,
                        degrees: degrees, firstSegmentId: host.id, secondSegmentId: -1
                    )
                }
            }
        }
        if let preview {
            if let current = liveAngle, abs(current.degrees - preview.degrees) <= 0.05,
               current.vertex.distance(to: preview.vertex) <= 0.001 {
                return
            }
            liveAngle = preview
        } else if liveAngle != nil {
            liveAngle = nil
        }
    }

    // MARK: 提示

    func setMessage(_ text: String) {
        message = text
        messageToken += 1
        let token = messageToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, self.messageToken == token else { return }
            self.message = nil
        }
    }

    func clearMessage() {
        messageToken += 1
        message = nil
    }
}

struct HeightSamples {
    private var readings = [Float]()
    private var last = -Double.infinity
    var count: Int { readings.count }
    var values: [Float] { readings }
    var spread: Float {
        guard !readings.isEmpty else { return 0 }
        let sorted = readings.sorted()
        return sorted[sorted.count - 1] - sorted[0]
    }
    mutating func add(_ meters: Float, measured: Bool, time: Double) -> Float? {
        // 没测到深度的一帧不清零已攒样本（构建 65）：以前一帧
        // notMeasured 就全清，永远凑不满 5 次。
        guard measured, meters.isFinite, meters > 0 else { return nil }
        if time - last > 2 || time <= last { readings.removeAll() }
        last = time
        readings.append(meters)
        if readings.count > 5 { readings.removeFirst() }
        guard readings.count == 5 else { return nil }
        let sorted = readings.sorted()
        return sorted[4] - sorted[0] <= 0.04 ? sorted[2] : nil
    }
}

// Project a 12 cm world-space diameter along the tangent common to the
// surface and the camera-facing plane. The bounds only affect drawing.
func projectedDisc(at point: ArPoint, normal: ArPoint, camera: ArPoint,
                   cameraTransform: simd_float4x4, project: (ArPoint) -> CGPoint?)
    -> (diameter: CGFloat, rotation: Double) {
    let tangent = simd_cross(normal, (camera - point).normalized)
    let right = cameraTransform.columns.0
    let axis = simd_length(tangent) > 0.001 ? tangent.normalized : ArPoint(right.x, right.y, right.z)
    let half = axis * Float(0.06)
    guard let a = project(point - half), let b = project(point + half) else { return (72, 0) }
    let diameter = a.distance(to: b)
    guard diameter.isFinite, diameter > 0 else { return (72, 0) }
    return (min(128, max(28, diameter)), atan2(Double(b.y - a.y), Double(b.x - a.x)))
}

let segmentNearDepth: Float = 0.05

func visibleSegmentTip(_ world: ArPoint, cameraTransform: simd_float4x4,
                       tip: CGPoint, otherTip: CGPoint, bounds: CGRect,
                       project: (ArPoint) -> CGPoint?) -> Bool {
    guard forwardDepth(world, cameraTransform: cameraTransform) >= segmentNearDepth,
          tip.distance(to: otherTip) > 0, bounds.contains(tip),
          let pixel = project(world), bounds.contains(pixel) else { return false }
    return pixel.distance(to: tip) <= 0.5
}

// Vision .right uses a portrait image with a bottom-left origin.
// Synchronized rear camera depth remains in native landscape coordinates.
enum BodyGeometry {
    static func pixel(_ p: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(x: (1 - p.y) * size.width, y: (1 - p.x) * size.height)
    }

    static func position(_ pixel: CGPoint, z: Float, k: simd_float3x3) -> SIMD3<Float> {
        SIMD3((Float(pixel.x) - k.columns.2.x) * z / k.columns.0.x,
              (Float(pixel.y) - k.columns.2.y) * z / k.columns.1.y, z)
    }

    static func extended(_ points: [CGPoint]) -> Bool {
        guard let start = points.first, let end = points.last,
              abs(end.x - start.x) > 0.12 else { return false }
        let direction: CGFloat = end.x > start.x ? 1 : -1
        return zip(points, points.dropFirst()).allSatisfy { a, b in
            (b.x - a.x) * direction > 0 && abs(b.y - start.y) < 0.065
        }
    }

    static func depth(_ values: [Float], near reference: Float?) -> Float? {
        let valid = values.filter { $0.isFinite && $0 > 0 }.sorted()
        guard valid.count >= 5 else { return nil }
        let median = valid[valid.count / 2]
        if let reference, abs(reference - median) > 0.2 { return nil }
        return valid.filter { abs($0 - median) < 0.06 }.count >= 5 ? median : nil
    }
}

// MARK: - 人体尺：以脚边水平面为零点，沿重力反方向量到头顶

enum StandingHeight {
    struct Reading {
        let meters: Float
        let floorAgreement: Float
        let ankleHeight: Float
    }

    // .right 竖屏后摄：原图 x 向手机下方、y 向左、z 指向被摄者。
    static func elevation(_ point: SIMD3<Float>, gravity: SIMD3<Float>) -> Float {
        simd_dot(point, SIMD3(gravity.y, gravity.x, gravity.z))
    }

    static func solve(crown: SIMD3<Float>, ankle: SIMD3<Float>,
                      nearFloor: [SIMD3<Float>], farFloor: [SIMD3<Float>],
                      gravity: SIMD3<Float>) -> Reading? {
        guard (0.95...1.05).contains(simd_length(gravity)), gravity.y < -0.65,
              (0.5...4.5).contains(crown.z), (0.5...4.5).contains(ankle.z) else { return nil }
        let g = simd_normalize(gravity)
        func level(_ points: [SIMD3<Float>]) -> Float? {
            let heights = points.filter { $0.z > 0.25 && $0.z < 4.6 && abs($0.z - ankle.z) < 0.85 }
                .map { elevation($0, gravity: g) }.filter { $0.isFinite }.sorted()
            guard heights.count >= 6 else { return nil }
            let middle = heights[heights.count / 2]
            let inliers = heights.filter { abs($0 - middle) <= 0.025 }
            guard inliers.count >= max(6, (heights.count * 2 + 2) / 3) else { return nil }
            return inliers[inliers.count / 2]
        }
        guard let a = level(nearFloor), let b = level(farFloor), abs(a - b) <= 0.03 else { return nil }
        let floor = (a + b) / 2
        let feet = elevation(ankle, gravity: g) - floor
        let h = elevation(crown, gravity: g) - floor
        let delta = crown - ankle
        let lean = delta - simd_dot(delta, SIMD3(g.y, g.x, g.z)) * SIMD3(g.y, g.x, g.z)
        guard (0.015...0.20).contains(feet), (0.5...2.5).contains(h),
              simd_length(lean) < min(0.38, 0.24 * h) else { return nil }
        return Reading(meters: h, floorAgreement: abs(a - b), ankleHeight: feet)
    }

    // 连续两行都有足够多的前景像素，避免把孤立噪点或举起的手当成头顶。
    static func edge(width: Int, height: Int, around point: CGPoint, radius: CGFloat,
                     top: Bool, foreground: (Int, Int) -> Bool) -> CGPoint? {
        guard width > 0, height > 0, point.x.isFinite, point.y.isFinite else { return nil }
        let lo = max(0, Int((point.x - radius) * CGFloat(width)))
        let hi = min(width - 1, Int((point.x + radius) * CGFloat(width)))
        guard hi > lo else { return nil }
        var previous: CGPoint?
        for i in 0..<height {
            let y = top ? i : height - 1 - i
            let v = 1 - (CGFloat(y) + 0.5) / CGFloat(height)
            if abs(v - point.y) > 0.12 { continue }
            let xs = (lo...hi).filter { foreground($0, y) }
            guard xs.count >= 3 else { previous = nil; continue }
            let u = (CGFloat(xs[xs.count / 2]) + 0.5) / CGFloat(width)
            if let previous, abs(previous.x - u) < radius { return previous }
            previous = CGPoint(x: u, y: v)
        }
        return nil
    }
}

struct StandingHeightWindow {
    private(set) var values: [Float] = []
    private var last = -Double.infinity
    private var previousBox: CGRect?
    let required = 5
    var spread: Float { (values.max() ?? 0) - (values.min() ?? 0) }

    mutating func expire(at time: Double) {
        if time <= last || time - last > 1.5 { self = Self() }
    }

    mutating func add(_ reading: StandingHeight.Reading, vision: Float?, time: Double,
                      box: CGRect? = nil) -> Float? {
        expire(at: time)
        if let old = previousBox, let box {
            let overlap = old.intersection(box)
            if overlap.isNull || overlap.width * overlap.height < 0.5 * max(old.width * old.height, box.width * box.height) {
                self = Self()
            }
        }
        let h = reading.meters
        guard h.isFinite, (0.5...2.5).contains(h) else { return nil }
        // 骨骼不可靠时仍检查本帧地面和脚踝，但不加倍采样或丢弃之前的有效值。
        let conflict = vision.map { !$0.isFinite || abs(h - $0) > 0.08 } ?? true
        if conflict && (reading.floorAgreement > 0.018 || !(0.03...0.16).contains(reading.ankleHeight)) {
            return nil
        }
        previousBox = box
        last = time
        values.append(h)
        if values.count > required { values.removeFirst() }
        // 4 cm 极差限制；1e-6 m 仅用于消除 Float 边界舍入误差。
        guard values.count == required, spread <= 0.04 + 0.000001 else { return nil }
        return values.max()
    }
}

// MARK: - 共享 AR 尺长度模式落点解算与测物体几何

/// AR 尺长度模式与测物体共用的落点选择逻辑：
/// ARView raycast 优先（`.estimatedPlane + .any` 同时命中场景网格），
/// 只有中心 LiDAR 深度看到更近前景、或同面且无估算命中时才用深度点。
func resolveLengthSurfaceHit(
    target: CGPoint,
    depthPoint: ArPoint?,
    depthNormal: ArPoint?,
    geometryHits: [HitCandidate],
    estimatedHits: [HitCandidate],
    cameraPosition: ArPoint,
    project: (ArPoint) -> CGPoint?
) -> (position: ArPoint, normal: ArPoint?, planeId: UUID?, source: ReticleSource)? {
    let plane = selectPlaceableHit(geometryHits)
    let ray = (estimatedHits + geometryHits)
        .filter { $0.distance.isFinite && $0.distance > 0 }
        .min { $0.distance < $1.distance }
    let usableDepth = depthPoint.flatMap { p -> ArPoint? in
        if let pixel = project(p), pixel.distance(to: target) > 15 { return nil }
        return p
    }
    let useDepth: Bool
    if let hit = ray, let p = usableDepth {
        let sameSurface = hit.position.distance(to: p) <= 0.025
        useDepth = p.distance(to: cameraPosition) < hit.distance ||
            (sameSurface && estimatedHits.isEmpty)
    } else {
        useDepth = ray == nil
    }
    if useDepth, let p = usableDepth {
        let matching = plane.flatMap { $0.position.distance(to: p) <= 0.025 ? $0 : nil }
        return (p, matching?.normal ?? depthNormal, matching?.planeId, .depth)
    } else if let hit = ray {
        let source: ReticleSource
        if case .existingPlaneGeometry = hit.type { source = .plane }
        else { source = .estimatedPlane }
        return (hit.position, hit.normal, hit.planeId, source)
    }
    return nil
}

/// 将测物体底面角点齐平到平均高度（水平面），保证底边、顶边、竖边与半透明柱体严格重合。
func objectBasePolygon(_ corners: [ArPoint]) -> [ArPoint] {
    guard !corners.isEmpty else { return [] }
    let baseY = corners.reduce(Float(0)) { $0 + $1.y } / Float(corners.count)
    return corners.map { ArPoint($0.x, baseY, $0.z) }
}

/// 测物体底面中心点（用于竖直高度估算与柱体局部原点）。
func objectBaseCenter(_ baseCorners: [ArPoint]) -> ArPoint {
    guard !baseCorners.isEmpty else { return .zero }
    return baseCorners.reduce(ArPoint.zero, +) / Float(baseCorners.count)
}

/// 计算底面真实长、宽（米），不再使用世界坐标轴对齐包围盒（AABB）。
/// - 四边形：取两对对边的平均边长，较大为长、较小为宽（任意旋转角都准）。
/// - 其他多边形：在 XZ 平面按各边方向求最小面积有向包围矩形。
func objectBaseDimensions(_ baseCorners: [ArPoint]) -> (length: Double, width: Double)? {
    let n = baseCorners.count
    guard n >= 3 else { return nil }
    if n == 4 {
        let e0 = baseCorners[0].distance(to: baseCorners[1])
        let e1 = baseCorners[1].distance(to: baseCorners[2])
        let e2 = baseCorners[2].distance(to: baseCorners[3])
        let e3 = baseCorners[3].distance(to: baseCorners[0])
        let pairA = Double((e0 + e2) * 0.5)
        let pairB = Double((e1 + e3) * 0.5)
        return (length: max(pairA, pairB), width: min(pairA, pairB))
    }
    var bestArea = Double.greatestFiniteMagnitude
    var bestLong = 0.0
    var bestShort = 0.0
    for i in 0..<n {
        let a = baseCorners[i]
        let b = baseCorners[(i + 1) % n]
        let dx = Double(b.x - a.x)
        let dz = Double(b.z - a.z)
        let len = hypot(dx, dz)
        guard len > 1e-6 else { continue }
        let ux = dx / len, uz = dz / len
        let vx = -uz, vz = ux
        var minU = Double.greatestFiniteMagnitude, maxU = -Double.greatestFiniteMagnitude
        var minV = Double.greatestFiniteMagnitude, maxV = -Double.greatestFiniteMagnitude
        for p in baseCorners {
            let pu = Double(p.x) * ux + Double(p.z) * uz
            let pv = Double(p.x) * vx + Double(p.z) * vz
            minU = min(minU, pu); maxU = max(maxU, pu)
            minV = min(minV, pv); maxV = max(maxV, pv)
        }
        let spanU = maxU - minU
        let spanV = maxV - minV
        let area = spanU * spanV
        if area < bestArea {
            bestArea = area
            bestLong = max(spanU, spanV)
            bestShort = min(spanU, spanV)
        }
    }
    guard bestArea < Double.greatestFiniteMagnitude else { return nil }
    return (length: bestLong, width: bestShort)
}

/// 四边形中哪一对对边对应“长”（true = 边 0、2；false = 边 1、3）。
func objectQuadPairAIsLength(_ baseCorners: [ArPoint]) -> Bool {
    guard baseCorners.count == 4 else { return true }
    let e0 = baseCorners[0].distance(to: baseCorners[1])
    let e1 = baseCorners[1].distance(to: baseCorners[2])
    let e2 = baseCorners[2].distance(to: baseCorners[3])
    let e3 = baseCorners[3].distance(to: baseCorners[0])
    return (e0 + e2) >= (e1 + e3)
}

/// 按相机视线在底面中心水平距离处的高度差估算物体高度（米，带符号，支持向上/向下）。
func objectHeightEstimate(cameraPosition: ArPoint, cameraDirection: ArPoint, baseCenter: ArPoint) -> Float {
    let dx = baseCenter.x - cameraPosition.x
    let dz = baseCenter.z - cameraPosition.z
    let dist = sqrt(dx * dx + dz * dz)
    let horiz = sqrt(cameraDirection.x * cameraDirection.x + cameraDirection.z * cameraDirection.z)
    guard horiz > 0.01 else { return 0 }
    let aimY = cameraPosition.y + cameraDirection.y / horiz * dist
    return aimY - baseCenter.y
}

/// 生成单位高度（底面 y=0、顶面 y=1）的精确棱柱网格顶点与三角形索引。
/// 顶点以 origin 为局部原点，底面与顶面严格贴合用户画的多边形角点；
/// 运行时只需改 entity.scale.y = height，无需每帧重建网格。
func objectPrismMeshData(baseCorners: [ArPoint], origin: ArPoint) -> (vertices: [ArPoint], indices: [UInt32]) {
    let n = baseCorners.count
    guard n >= 3 else { return ([], []) }

    var vertices: [ArPoint] = []
    vertices.reserveCapacity(n * 2 + (n >= 5 ? 2 : 0))
    for c in baseCorners {
        vertices.append(ArPoint(c.x - origin.x, 0, c.z - origin.z))
    }
    for c in baseCorners {
        vertices.append(ArPoint(c.x - origin.x, 1, c.z - origin.z))
    }

    var indices: [UInt32] = []
    // 侧面：每条边两个三角形。
    for i in 0..<n {
        let j = (i + 1) % n
        let bi = UInt32(i), bj = UInt32(j)
        let ti = UInt32(n + i), tj = UInt32(n + j)
        indices.append(contentsOf: [bi, bj, tj, bi, tj, ti])
    }

    // 底面与顶面封口（材质设置 faceCulling = .none，双面可见）。
    if n == 3 {
        indices.append(contentsOf: [0, 1, 2, 3, 5, 4])
    } else if n == 4 {
        func crossXZ(_ a: ArPoint, _ b: ArPoint, _ c: ArPoint) -> Float {
            (b.x - a.x) * (c.z - a.z) - (b.z - a.z) * (c.x - a.x)
        }
        let c1 = crossXZ(vertices[0], vertices[1], vertices[2])
        let c2 = crossXZ(vertices[0], vertices[2], vertices[3])
        if c1 * c2 >= 0 {
            indices.append(contentsOf: [0, 1, 2, 0, 2, 3, 4, 6, 5, 4, 7, 6])
        } else {
            indices.append(contentsOf: [1, 2, 3, 1, 3, 0, 5, 7, 6, 5, 4, 7])
        }
    } else {
        let bottomCenterIndex = UInt32(n * 2)
        let topCenterIndex = UInt32(n * 2 + 1)
        let centerXZ = vertices[0..<n].reduce(ArPoint.zero, +) / Float(n)
        vertices.append(ArPoint(centerXZ.x, 0, centerXZ.z))
        vertices.append(ArPoint(centerXZ.x, 1, centerXZ.z))
        for i in 0..<n {
            let j = (i + 1) % n
            indices.append(contentsOf: [bottomCenterIndex, UInt32(i), UInt32(j)])
            indices.append(contentsOf: [topCenterIndex, UInt32(n + j), UInt32(n + i)])
        }
    }
    return (vertices, indices)
}

// Verify each depth against its own ray / horizontal floor intersection.
// Raw depth gradients on an oblique floor can exceed the edge threshold.
struct FloorSupport {
    private var quadrants = [0, 0, 0, 0]
    private var inner = 0
    private var reliable = 0
    private var conflict = false
    private var nearCenterConflict = false
    private var centerMatches = false
    private var core = [0, 0, 0, 0]
    var hasConflict: Bool { conflict || nearCenterConflict }
    var report: String { "n=\(reliable) inner=\(inner) conflict=\(conflict) core=\(nearCenterConflict)" }

    mutating func add(dx: Int, dy: Int, depth: Float, expected: Float, trusted: Bool) {
        guard depth.isFinite, depth > 0, expected.isFinite, expected > 0 else { return }
        let error = depth - expected
        // Even a low-confidence closer sample may be a foreground corner.
        let tolerance = max(Float(0.035), expected * 0.025)
        if error < -tolerance || (trusted && error > tolerance) { conflict = true }
        let radius = max(abs(dx), abs(dy))
        if radius <= 3 {
            let limit = min(tolerance, Float(0.035))
            if error < -limit || (trusted && error > limit) { nearCenterConflict = true }
            if trusted && abs(error) <= limit {
                if radius == 0 { centerMatches = true }
                if dx != 0 && dy != 0 { core[(dx > 0 ? 1 : 0) + (dy > 0 ? 2 : 0)] += 1 }
            }
        }
        guard trusted, abs(error) <= tolerance else { return }
        reliable += 1
        if max(abs(dx), abs(dy)) <= 2 { inner += 1 }
        if dx != 0 && dy != 0 {
            quadrants[(dx > 0 ? 1 : 0) + (dy > 0 ? 2 : 0)] += 1
        }
    }

    // A reliable center can use the small footprint beside a picture frame.
    // A missing center must retain the full foreground veto.
    var compactVerified: Bool {
        centerMatches && !nearCenterConflict && core.allSatisfy { $0 >= 5 }
    }

    var verified: Bool {
        !nearCenterConflict && !conflict && inner >= 6 && reliable >= 48 && quadrants.allSatisfy { $0 >= 6 }
    }
}

func surfaceDepth(normal: SIMD3<Float>, offset: Float, ray: SIMD3<Float>) -> Float? {
    let denominator = simd_dot(normal, ray)
    guard abs(denominator) > 0.04 else { return nil }
    let z = offset / denominator
    return z.isFinite && z > 0 ? z : nil
}
