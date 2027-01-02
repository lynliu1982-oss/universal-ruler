import CoreGraphics
import CoreVideo
import Foundation
import simd
import XCTest

/// AR 测量纯逻辑的数学测试（构建 11）。
///
/// 背景：构建 10 真机上报“测的不准，偏差很大”。审计结论（Python 验算
/// /tmp/depth_math_check.py ＋ 坐标约定核查）：
/// 主因是反投影缺了 Y、Z 轴翻转——内参反投影给出 OpenCV 相机坐标
/// （x 右、y 下、z 朝前），ARKit 相机变换是 OpenGL 约定（x 右、y 上、
/// z 朝后），旧版直接相乘等于把深度点以相机 X 轴为轴镜像 180°、
/// 落到手机背后；单段不动手机量时长度碰巧守恒，一挪手机偏差几十厘米。
/// 次因是棱角吸附把准的激光雷达点换成 8cm 内最近的原始特征点
/// （每端点误差中位数 3.9cm、最大 8cm），再次因是 ±2px 三点法求法线
/// 在 ±1cm 噪声下误差中位数 53°。这些测试把修好的数学钉住，
/// 用合成数据验证，不依赖真机 AR 会话，可在模拟器上跑。
/// 注意：合成数据一律按真实 ARKit 约定构造——前方点局部 z 为负、
/// 深度值取正的 −z；投影/深度缓冲辅助函数里含 Y、Z 翻转，
/// 与被测代码的约定一致（不是把两边同时写错来自洽）。

final class ARMeasureMathTests: XCTestCase {
    func testSharedSettingsApplyToNewMeasurementSessions() throws {
        let suite = "ruler.settings." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let initial = ARMeasureModel(defaults: defaults)
        XCTAssertEqual(initial.unit, RulerUnitPreference.system.unit(for: .autoupdatingCurrent))
        XCTAssertTrue(initial.autoSnapEndpoints)
        defaults.set(true, forKey: "screenRulerUsesInches")
        defaults.set(false, forKey: "ar.autoSnapEndpoints")
        defaults.set(false, forKey: "ar.autoDetectSegments")
        let next = ARMeasureModel(defaults: defaults)
        XCTAssertEqual(next.unit, .inch)
        XCTAssertFalse(next.autoSnapEndpoints)
        XCTAssertFalse(next.autoDetectSegments)
        XCTAssertEqual(ARMeasureModel(mode: .laser, defaults: defaults).unit, .inch)
        XCTAssertEqual(RulerUnit.preferred(defaults), .inch)
    }


    func testRegionalUnitDefaultsAndHeight() {
        let system = RulerUnitPreference.system
        for region in ["en_US", "es_US"] {
            XCTAssertEqual(system.unit(for: Locale(identifier: region)), .inch)
            XCTAssertEqual(system.heightUnit(for: Locale(identifier: region)), .inch)
        }
        for region in ["en_GB", "en_CA", "fr_CA"] {
            XCTAssertEqual(system.unit(for: Locale(identifier: region)), .cm)
            XCTAssertEqual(system.heightUnit(for: Locale(identifier: region)), .inch)
        }
        for region in ["en_AU", "zh_CN", "ja_JP", "de_DE", "en_FR"] {
            XCTAssertEqual(system.unit(for: Locale(identifier: region)), .cm)
            XCTAssertEqual(system.heightUnit(for: Locale(identifier: region)), .cm)
        }
    }

    func testManualUnitPreferenceOverridesRegionAndCanReturnToSystem() throws {
        let suite = "ruler.units." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let us = Locale(identifier: "en_US")
        let uk = Locale(identifier: "en_GB")
        XCTAssertEqual(RulerUnitPreference.saved(defaults), .system)
        XCTAssertEqual(RulerUnit.preferred(defaults, locale: us), .inch)
        defaults.set(false, forKey: RulerUnit.inchesKey)
        XCTAssertEqual(RulerUnit.preferred(defaults, locale: us), .cm)
        defaults.set(true, forKey: RulerUnit.inchesKey)
        XCTAssertEqual(RulerUnit.preferred(defaults, locale: uk), .inch)

        defaults.set(RulerUnitPreference.metric.rawValue, forKey: RulerUnitPreference.key)
        XCTAssertEqual(RulerUnit.preferred(defaults, locale: us), .cm)
        XCTAssertEqual(RulerUnitPreference.formatHeight(1.7272, defaults: defaults, locale: uk), "173 cm")
        defaults.set(RulerUnitPreference.imperial.rawValue, forKey: RulerUnitPreference.key)
        XCTAssertEqual(RulerUnit.preferred(defaults, locale: uk), .inch)
        XCTAssertEqual(RulerUnitPreference.formatHeight(1.7272, defaults: defaults, locale: uk), "5′ 8″")
        XCTAssertEqual(RulerUnitPreference.formatHeight(71.8 * 0.0254, defaults: defaults, locale: uk), "6′ 0″")
        defaults.set(RulerUnitPreference.system.rawValue, forKey: RulerUnitPreference.key)
        XCTAssertEqual(RulerUnit.preferred(defaults, locale: uk), .cm)
        XCTAssertEqual(RulerUnit.preferred(defaults, locale: us), .inch)
        XCTAssertEqual(RulerUnitPreference.formatHeight(1.7272, defaults: defaults, locale: uk), "5′ 8″")
        XCTAssertEqual(RulerUnitPreference.formatHeight(1.7272, defaults: defaults, locale: Locale(identifier: "en_AU")), "173 cm")
        XCTAssertEqual(formatArArea(0.09290304, unit: .inch), "1.00 ft²")
    }

    func testLevelQuarterTurnsAreAlignedOnlyWhenUpright() {
        for angle in [0.0, 90, -90, 180, -180, 89.8, -90.2, 179.8, -179.8] {
            XCTAssertTrue(rulerLevelAligned(angle: angle, allowsQuarterTurns: true), "\(angle)")
        }
        for angle in [0.7, 45, 89, -89, 91, 135, 179, -179] {
            XCTAssertFalse(rulerLevelAligned(angle: angle, allowsQuarterTurns: true), "\(angle)")
        }
        XCTAssertTrue(rulerLevelAligned(angle: 0.2, allowsQuarterTurns: false))
        XCTAssertFalse(rulerLevelAligned(angle: 90, allowsQuarterTurns: false))
        XCTAssertFalse(rulerLevelAligned(angle: -90, allowsQuarterTurns: false))
        XCTAssertFalse(rulerLevelAligned(angle: 180, allowsQuarterTurns: false))
        XCTAssertFalse(rulerLevelAligned(angle: .nan, allowsQuarterTurns: true))
    }

    // MARK: - 辅助

    private func makeK(fx: Float, fy: Float, cx: Float, cy: Float) -> simd_float3x3 {
        simd_float3x3(
            SIMD3<Float>(fx, 0, 0),
            SIMD3<Float>(0, fy, 0),
            SIMD3<Float>(cx, cy, 1)
        )
    }

    /// 按相机内参把世界点投影到深度图像素，返回 (x, y, Z)。
    /// 世界点 → ARKit 相机坐标（OpenGL：y 上、z 朝后，前方 z 为负）
    /// → 翻转 Y、Z 到 OpenCV 像素坐标（y 下、z 朝前）→ 内参投影；
    /// 返回的 Z 是正的沿光轴深度（−z），与深度图的值一致。
    private func projectToDepthPixel(
        _ world: ArPoint,
        cameraTransform: simd_float4x4,
        intrinsics: simd_float3x3
    ) -> (Float, Float, Float) {
        let cam4 = cameraTransform.inverse * SIMD4<Float>(world, 1)
        let cam = SIMD3<Float>(cam4.x, cam4.y, cam4.z)
        // OpenGL（y 上、z 朝后）→ OpenCV（y 下、z 朝前）。
        let cv = SIMD3<Float>(cam.x, -cam.y, -cam.z)
        let z = cv.z
        let pix = intrinsics * (cv / z)
        return (pix.x, pix.y, z)
    }

    /// 建一个 256x192 Float32 深度图：每个像素的深度由相机空间里的
    /// 一个平面（法线 normal、过点 p0）沿该像素射线求得；可加高斯噪声。
    /// 平面按真实 ARKit 约定给：前方点局部 z 为负，法线朝向相机。
    /// 像素射线先由内参求得（OpenCV：y 下、z 朝前），再翻转 Y、Z
    /// 到 ARKit 相机空间（y 上、z 朝后）求交；深度值取正的沿光轴
    /// 距离（射线参数 t），与真实深度图的值一致。
    private func makeDepthBuffer(
        width: Int = 256,
        height: Int = 192,
        intrinsics: simd_float3x3,
        planeNormal: ArPoint,
        planePoint: ArPoint,
        noise: Float = 0,
        seed: UInt64 = 42
    ) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height,
            kCVPixelFormatType_DepthFloat32, nil, &buffer
        )
        XCTAssertEqual(status, kCVReturnSuccess)
        guard let buffer else { fatalError("depth buffer alloc failed") }
        let n = planeNormal.normalized
        let kInv = intrinsics.inverse
        // 确定性伪随机（LCG），测试不依赖真随机。
        var state = seed
        func nextNoise() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let u = Float((state >> 33) & 0xFFFF) / Float(0xFFFF) - 0.5
            return u * 2 * noise
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = CVPixelBufferGetBaseAddress(buffer)!
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height {
            for x in 0..<width {
                // OpenCV 射线（y 下、z 朝前）→ 翻转 Y、Z 到 ARKit 相机空间。
                let rayCV = kInv * SIMD3<Float>(Float(x), Float(y), 1)
                let ray = SIMD3<Float>(rayCV.x, -rayCV.y, -rayCV.z)
                let denom = simd_dot(n, ray)
                var z: Float = 0
                if abs(denom) > 1e-9 {
                    // 射线参数 t：交点 = ray * t，前方 t > 0，深度值就是 t。
                    z = simd_dot(n, planePoint) / denom
                }
                if noise > 0 { z += nextNoise() }
                base.storeBytes(of: z, toByteOffset: y * bytesPerRow + x * MemoryLayout<Float>.size, as: Float.self)
            }
        }
        return buffer
    }

    private func angleDegrees(_ a: ArPoint, _ b: ArPoint) -> Double {
        angleBetween(a, b)
    }

    // MARK: - 内参缩放

    func testScaledDepthIntrinsics() {
        // 相机图像 1920x1440，fx=fy=1500，主点 (960, 720)；深度图 256x192。
        let k = makeK(fx: 1500, fy: 1500, cx: 960, cy: 720)
        let scaled = scaledDepthIntrinsics(
            cameraIntrinsics: k,
            imageSize: CGSize(width: 1920, height: 1440),
            depthSize: CGSize(width: 256, height: 192)
        )
        // K_depth 必须等于 diag(sx, sy, 1) * K：fx、fy、主点同比例缩。
        let sx: Float = 256.0 / 1920.0
        let sy: Float = 192.0 / 1440.0
        let expected = makeK(fx: 1500 * sx, fy: 1500 * sy, cx: 960 * sx, cy: 720 * sy)
        // simd_float3x3.columns 是三元组，不能用下标取列，先拆成数组。
        let scaledCols = [scaled.columns.0, scaled.columns.1, scaled.columns.2]
        let expectedCols = [expected.columns.0, expected.columns.1, expected.columns.2]
        for c in 0..<3 {
            for r in 0..<3 {
                XCTAssertEqual(scaledCols[c][r], expectedCols[c][r], accuracy: 1e-5,
                               "scaled K mismatch at column \(c) row \(r)")
            }
        }
    }

    func testOffsetReticleAccountsForCameraRotationAndCrop() throws {
        // x_view = 1.2 - 1.4 * y_image; y_view = x_image.
        let transform = CGAffineTransform(a: 0, b: 1, c: -1.4, d: 0, tx: 1.2, ty: 0)
        let pixel = try XCTUnwrap(reticleDepthPixel(
            screenPoint: CGPoint(x: 130, y: 600),
            viewportSize: CGSize(width: 400, height: 800),
            displayTransform: transform,
            depthSize: CGSize(width: 256, height: 192)
        ))
        XCTAssertEqual(pixel.x, 192, accuracy: 0.001)
        XCTAssertEqual(pixel.y, 120, accuracy: 0.001)
    }

    func testFinishingSegmentClearsStartAndUsesThreeDimensionalDistance() throws {
        let model = ARMeasureModel()
        model.viewSize = CGSize(width: 400, height: 800)

        func place(_ point: ArPoint, normal: ArPoint) {
            for _ in 0..<4 {
                model.resolveReticle(
                    depthPoint: point, depthZ: -point.z, depthNormal: normal,
                    geometryHits: [], estimatedHits: [],
                    cameraPosition: .zero, cameraTransform: matrix_identity_float4x4,
                    project: { _ in nil }
                )
            }
            model.placePoint()
        }

        place(ArPoint(0, 0, -1), normal: ArPoint(0, 1, 0))
        XCTAssertNotNil(model.pendingPoint)
        // 构建 15：同平面门已恢复，第二点必须和第一点在同一平面上，
        // 所以这里用法线 +Y（同一水平面），三维距离仍是 0.5 米；
        // 旧版写 +Z 是跨面点，门恢复后会被拒（正是截图里 17.5 厘米
        // 线跨台面边沿的那种情况）。
        place(ArPoint(0.3, 0, -1.4), normal: ArPoint(0, 1, 0))
        XCTAssertNil(model.pendingPoint)
        XCTAssertEqual(try XCTUnwrap(model.segments.first).meters, 0.5, accuracy: 0.0001)
        place(ArPoint(0.7, 0, -1.4), normal: ArPoint(0, 0, 1))
        XCTAssertNotNil(model.pendingPoint)
        XCTAssertEqual(model.segments.count, 1)
    }

    // MARK: - 反投影

    func testUnprojectCenterPixelIsOpticalAxis() {
        // 中心像素就是光轴：深度 0.8 米的点必须落在相机前方 0.8 米处。
        let k = makeK(fx: 1500, fy: 1500, cx: 960, cy: 720)
        let depthK = scaledDepthIntrinsics(
            cameraIntrinsics: k,
            imageSize: CGSize(width: 1920, height: 1440),
            depthSize: CGSize(width: 256, height: 192)
        )
        // 相机在 (0.2, 1.2, 0.5)，绕 X 轴俯 30°。
        let angle: Float = .pi / 6
        var transform = matrix_identity_float4x4
        transform.columns.1 = SIMD4<Float>(0, cos(angle), sin(angle), 0)
        transform.columns.2 = SIMD4<Float>(0, -sin(angle), cos(angle), 0)
        transform.columns.3 = SIMD4<Float>(0.2, 1.2, 0.5, 1)
        let forward = SIMD3<Float>(transform.columns.2.x, transform.columns.2.y, transform.columns.2.z)
        let cameraPosition = SIMD3<Float>(0.2, 1.2, 0.5)
        let point = unprojectDepthPoint(
            pixelX: 128, pixelY: 96, depth: 0.8,
            intrinsics: depthK, cameraTransform: transform
        )
        // 光轴方向是相机局部 -Z。
        let expected = cameraPosition - forward * 0.8
        XCTAssertEqual(point.x, expected.x, accuracy: 1e-4)
        XCTAssertEqual(point.y, expected.y, accuracy: 1e-4)
        XCTAssertEqual(point.z, expected.z, accuracy: 1e-4)
    }

    func testUnprojectFlipsYZToARKitConvention() {
        // 专钉 Y、Z 翻转（构建 11 主因）：单位相机变换下，
        // 中心右侧 20px、上方 10px、深度 1.0 米的像素，
        // 必须落在相机前方 1 米、x 为正（右）、y 为正（上）、z 为负（前方）。
        // 旧版（缺翻转）会给出 (0.1, -0.05, +1.0)：上下颠倒且在手机背后。
        let depthK = makeK(fx: 200, fy: 200, cx: 128, cy: 96)
        let point = unprojectDepthPoint(
            pixelX: 148, pixelY: 86, depth: 1.0,
            intrinsics: depthK, cameraTransform: matrix_identity_float4x4
        )
        XCTAssertEqual(point.x, 0.1, accuracy: 1e-5)
        XCTAssertEqual(point.y, 0.05, accuracy: 1e-5)
        XCTAssertEqual(point.z, -1.0, accuracy: 1e-5)
    }

    func testUnprojectRoundTrip() {
        // 合成相机 + 随机世界点：投影到深度像素再反投影回来，
        // 误差必须在像素量化（0.5px ≈ 2.5mm）以内。
        let k = makeK(fx: 1500, fy: 1500, cx: 960, cy: 720)
        let depthK = scaledDepthIntrinsics(
            cameraIntrinsics: k,
            imageSize: CGSize(width: 1920, height: 1440),
            depthSize: CGSize(width: 256, height: 192)
        )
        let angle: Float = .pi / 6
        var transform = matrix_identity_float4x4
        transform.columns.1 = SIMD4<Float>(0, cos(angle), sin(angle), 0)
        transform.columns.2 = SIMD4<Float>(0, -sin(angle), cos(angle), 0)
        transform.columns.3 = SIMD4<Float>(0.2, 1.2, 0.5, 1)
        // 确定性伪随机点（ARKit 相机空间：前方 z 为负）。
        var state: UInt64 = 1234
        func nextUniform() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float((state >> 33) & 0xFFFFFF) / Float(0xFFFFFF)
        }
        var worst: Float = 0
        for _ in 0..<50 {
            let camPoint = SIMD3<Float>(
                (nextUniform() - 0.5) * 0.8,
                (nextUniform() - 0.5) * 0.6,
                -(0.3 + nextUniform() * 1.7)
            )
            let world4 = transform * SIMD4<Float>(camPoint, 1)
            let world = SIMD3<Float>(world4.x, world4.y, world4.z)
            let (px, py, z) = projectToDepthPixel(world, cameraTransform: transform, intrinsics: depthK)
            guard px >= 0, px < 256, py >= 0, py < 192 else { continue }
            let recovered = unprojectDepthPoint(
                pixelX: Int(px.rounded()), pixelY: Int(py.rounded()), depth: z,
                intrinsics: depthK, cameraTransform: transform
            )
            worst = max(worst, recovered.distance(to: world))
        }
        XCTAssertLessThan(worst, 0.01, "round-trip error \(worst) m exceeds pixel quantisation")
    }

    // MARK: - 深度法线（对角线 ±6px）

    func testDepthSurfaceNormalDiagonal() {
        // 相机空间里一块倾斜平面：法线朝向相机 (−0.3, 0.2, 1) 归一化，
        // 过点 (0.05, −0.03, −1.0)（前方 1 米，z 为负）。
        let k = makeK(fx: 1500, fy: 1500, cx: 960, cy: 720)
        let depthK = scaledDepthIntrinsics(
            cameraIntrinsics: k,
            imageSize: CGSize(width: 1920, height: 1440),
            depthSize: CGSize(width: 256, height: 192)
        )
        let normal = SIMD3<Float>(-0.3, 0.2, 1.0).normalized
        let buffer = makeDepthBuffer(
            intrinsics: depthK, planeNormal: normal,
            planePoint: SIMD3<Float>(0.05, -0.03, -1.0)
        )
        let estimated = depthSurfaceNormal(
            depthMap: buffer, intrinsics: depthK,
            cameraTransform: matrix_identity_float4x4,
            cameraPosition: SIMD3<Float>(0, 0, 0)
        )
        XCTAssertNotNil(estimated)
        XCTAssertLessThan(angleDegrees(estimated!, normal), 5.0,
                          "noiseless normal should match the plane")
    }

    func testDepthSurfaceNormalWithNoise() {
        // 同一块平面，加 ±1cm 激光雷达噪声：对角线法误差应 < 20°。
        // 旧版 ±2px 三点法同样本下误差中位数 53°（Python 验算）。
        let k = makeK(fx: 1500, fy: 1500, cx: 960, cy: 720)
        let depthK = scaledDepthIntrinsics(
            cameraIntrinsics: k,
            imageSize: CGSize(width: 1920, height: 1440),
            depthSize: CGSize(width: 256, height: 192)
        )
        let normal = SIMD3<Float>(-0.3, 0.2, 1.0).normalized
        let buffer = makeDepthBuffer(
            intrinsics: depthK, planeNormal: normal,
            planePoint: SIMD3<Float>(0.05, -0.03, -1.0),
            noise: 0.01
        )
        let estimated = depthSurfaceNormal(
            depthMap: buffer, intrinsics: depthK,
            cameraTransform: matrix_identity_float4x4,
            cameraPosition: SIMD3<Float>(0, 0, 0)
        )
        XCTAssertNotNil(estimated)
        XCTAssertLessThan(angleDegrees(estimated!, normal), 20.0,
                          "diagonal normal under 1cm noise should stay within 20 deg")
    }

    // MARK: - 圆盘比值与 Z 深度

    func testDiscScreenRatio() {
        XCTAssertEqual(discScreenRatio(normal: SIMD3<Float>(0, 0, 1), viewDirection: SIMD3<Float>(0, 0, 1)), 1.0, accuracy: 1e-6)
        XCTAssertEqual(discScreenRatio(normal: SIMD3<Float>(0, 0, 1), viewDirection: SIMD3<Float>(1, 0, 1).normalized), 0.7071, accuracy: 1e-3)
        XCTAssertEqual(discScreenRatio(normal: SIMD3<Float>(0, 0, 1), viewDirection: SIMD3<Float>(1, 0, 0)), 0.0, accuracy: 1e-6)
    }

    func testForwardDepthIsZNotEuclidean() {
        // 相机在原点、无旋转：前方偏轴的点，Z 深度 0.8 米，
        // 欧氏距离却是 0.806 米——深度一致校验必须按 Z 比。
        let point = SIMD3<Float>(0.1, 0.05, -0.8)
        XCTAssertEqual(forwardDepth(point, cameraTransform: matrix_identity_float4x4), 0.8, accuracy: 1e-6)
        XCTAssertGreaterThan(simd_length(point), 0.8)
    }

    // MARK: 自动识别：矩形

    func testRectangleCornersMeasureSidesAndArea() {
        // 桌面上的 0.5×0.3 矩形（水平面 y=0.9，角点顺时针）。
        let corners: [ArPoint] = [
            SIMD3<Float>(0, 0.9, 0),
            SIMD3<Float>(0.5, 0.9, 0),
            SIMD3<Float>(0.5, 0.9, 0.3),
            SIMD3<Float>(0, 0.9, 0.3),
        ]
        guard let measured = measureRectangleCorners(corners) else {
            return XCTFail("应认出矩形")
        }
        XCTAssertEqual(measured.longSide, 0.5, accuracy: 0.001)
        XCTAssertEqual(measured.shortSide, 0.3, accuracy: 0.001)
        XCTAssertEqual(measured.area, 0.15, accuracy: 0.001)
    }

    func testRectangleCornersOnVerticalPlane() {
        // 墙面上的 0.5×0.3 矩形（竖直面 x=0）：倾斜平面上也要量对。
        let corners: [ArPoint] = [
            SIMD3<Float>(0, 0.9, 0),
            SIMD3<Float>(0, 1.4, 0),
            SIMD3<Float>(0, 1.4, 0.3),
            SIMD3<Float>(0, 0.9, 0.3),
        ]
        guard let measured = measureRectangleCorners(corners) else {
            return XCTFail("应认出矩形")
        }
        XCTAssertEqual(measured.longSide, 0.5, accuracy: 0.001)
        XCTAssertEqual(measured.shortSide, 0.3, accuracy: 0.001)
    }

    func testRectangleCornersRejectNonCoplanar() {
        // 第四个角抬高 5cm，四角不在同一平面上（容差 2cm）→ 不认。
        let corners: [ArPoint] = [
            SIMD3<Float>(0, 0.9, 0),
            SIMD3<Float>(0.5, 0.9, 0),
            SIMD3<Float>(0.5, 0.9, 0.3),
            SIMD3<Float>(0, 0.95, 0.3),
        ]
        XCTAssertNil(measureRectangleCorners(corners))
    }

    func testRectangleCornersRejectShortSide() {
        // 短边 3cm（<5cm）→ 不认。
        let corners: [ArPoint] = [
            SIMD3<Float>(0, 0.9, 0),
            SIMD3<Float>(0.5, 0.9, 0),
            SIMD3<Float>(0.5, 0.9, 0.03),
            SIMD3<Float>(0, 0.9, 0.03),
        ]
        XCTAssertNil(measureRectangleCorners(corners))
    }

    // MARK: 自动识别：停留计时 + 多边形

    func testAutoDetectDwellRequiresStableHalfSecond() {
        var dwell = AutoDetectDwell()
        XCTAssertFalse(dwell.update(key: "a", now: 0))
        XCTAssertFalse(dwell.update(key: "a", now: 0.4))
        XCTAssertTrue(dwell.update(key: "a", now: 0.5))
        // 换 key 重计。
        XCTAssertFalse(dwell.update(key: "b", now: 0.6))
        XCTAssertTrue(dwell.update(key: "b", now: 1.1))
        // key 为 nil 重计。
        XCTAssertFalse(dwell.update(key: nil, now: 1.2))
        XCTAssertFalse(dwell.update(key: "b", now: 1.3))
    }

    func testPointInPolygonAndArea() {
        let square: [CGPoint] = [
            CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0),
            CGPoint(x: 100, y: 100), CGPoint(x: 0, y: 100),
        ]
        XCTAssertEqual(polygonArea(square), 10_000, accuracy: 0.001)
        XCTAssertTrue(pointInPolygon(CGPoint(x: 50, y: 50), square))
        XCTAssertFalse(pointInPolygon(CGPoint(x: 150, y: 50), square))
    }

    // MARK: - 构建 18：同一平面投影

    func testIntersectPlaneHitsPlane() throws {
        // 相机在 (0, 1, 0)，射线穿过 (0.3, 0.015, -1.4)，与地面 y=0 相交。
        let hit = try XCTUnwrap(intersectPlane(
            origin: ArPoint(0, 1, 0),
            direction: ArPoint(0.3, -0.985, -1.4).normalized,
            planePoint: ArPoint(0, 0, -1),
            planeNormal: ArPoint(0, 1, 0)
        ))
        XCTAssertEqual(hit.y, 0, accuracy: 0.001)
        XCTAssertEqual(hit.x, 0.3046, accuracy: 0.001)
        XCTAssertEqual(hit.z, -1.4213, accuracy: 0.001)
    }

    func testIntersectPlaneParallelRayReturnsNil() {
        XCTAssertNil(intersectPlane(
            origin: ArPoint(0, 1, 0),
            direction: ArPoint(1, 0, 0),
            planePoint: ArPoint(0, 0, 0),
            planeNormal: ArPoint(0, 1, 0)
        ))
    }

    func testIntersectPlaneRayPointingAwayReturnsNil() {
        XCTAssertNil(intersectPlane(
            origin: ArPoint(0, 1, 0),
            direction: ArPoint(0, 1, 0),
            planePoint: ArPoint(0, 0, 0),
            planeNormal: ArPoint(0, 1, 0)
        ))
    }

    func testLegacyPlaneSettingDoesNotProjectSecondPoint() throws {
        // 相机在平面上方 1 米处（不在平面上，否则射线平行平面无交点）。
        let defaults = UserDefaults(suiteName: "UniversalRulerSettingsTests")!
        defaults.removePersistentDomain(forName: "UniversalRulerSettingsTests")
        defaults.set(true, forKey: "ar.samePlaneCheck")
        let model = ARMeasureModel(defaults: defaults)
        model.viewSize = CGSize(width: 400, height: 800)
        let cameraPosition = ArPoint(0, 1, 0)
        var cameraTransform = matrix_identity_float4x4
        cameraTransform.columns.3 = SIMD4<Float>(0, 1, 0, 1)

        func place(_ point: ArPoint, normal: ArPoint) {
            for _ in 0..<4 {
                model.resolveReticle(
                    depthPoint: point, depthZ: 1.4, depthNormal: normal,
                    geometryHits: [], estimatedHits: [],
                    cameraPosition: cameraPosition, cameraTransform: cameraTransform,
                    project: { _ in nil }
                )
            }
            model.placePoint()
        }

        place(ArPoint(0, 0, -1), normal: ArPoint(0, 1, 0))
        XCTAssertNotNil(model.pendingPoint)
        place(ArPoint(0.3, 0.015, -1.4), normal: ArPoint(0, 1, 0))
        XCTAssertNil(model.pendingPoint)
        XCTAssertEqual(try XCTUnwrap(model.segments.first).meters, 0.500225, accuracy: 0.001)
    }

    // MARK: - 构建 19：设置开关

    func testAutoSnapEndpointsOffDisablesSnap() {
        // 关掉自动吸附端点：已标记的端点就在白圈内也不吸，落点就是准星当前位置。
        let defaults = UserDefaults(suiteName: "UniversalRulerSettingsTests")!
        defaults.removePersistentDomain(forName: "UniversalRulerSettingsTests")
        let model = ARMeasureModel(defaults: defaults)
        model.viewSize = CGSize(width: 400, height: 800)
        model.autoSnapEndpoints = false
        let a = ArPoint(0, 0, -1)
        let b = ArPoint(0.3, 0, -1)
        func place(_ point: ArPoint) {
            for _ in 0..<4 {
                model.resolveReticle(
                    depthPoint: point, depthZ: 1.4, depthNormal: ArPoint(0, 1, 0),
                    geometryHits: [], estimatedHits: [],
                    cameraPosition: ArPoint(0, 1, 0), cameraTransform: matrix_identity_float4x4,
                    project: { _ in nil }
                )
            }
            model.placePoint()
        }
        place(a)
        place(b)
        XCTAssertEqual(model.segments.count, 1)
        // 准星回到 B 附近（B 投到 30pt 外，在白圈内），开关关着 → 不吸。
        for _ in 0..<4 {
            model.resolveReticle(
                depthPoint: ArPoint(0.28, 0, -1), depthZ: 1.4, depthNormal: ArPoint(0, 1, 0),
                geometryHits: [], estimatedHits: [],
                cameraPosition: ArPoint(0, 1, 0), cameraTransform: matrix_identity_float4x4,
                project: { $0.distance(to: b) < 0.001 ? CGPoint(x: 230, y: 400) : nil }
            )
        }
        XCTAssertEqual(model.reticle?.snapKind, SnapKind.none)
        XCTAssertEqual(model.reticle?.position.x ?? 1, 0.28, accuracy: 0.005)
    }

    func testAutoDetectSegmentsOffPersists() {
        // 自动识别线段开关只做持久化：关掉再进，开关仍是关的；
        // 它只管矩形轮廓显示，不再给吸附提供目标。
        let defaults = UserDefaults(suiteName: "UniversalRulerSettingsTests")!
        defaults.removePersistentDomain(forName: "UniversalRulerSettingsTests")
        let model = ARMeasureModel(defaults: defaults)
        XCTAssertTrue(model.autoDetectSegments)
        model.autoDetectSegments = false
        let reopened = ARMeasureModel(defaults: defaults)
        XCTAssertFalse(reopened.autoDetectSegments)
        reopened.autoDetectSegments = true
        XCTAssertTrue(ARMeasureModel(defaults: defaults).autoDetectSegments)
    }
    // MARK: - 构建 19：空白墙落点漂移

    func testResolveReticlePrefersDepthOverPlane() {
        // 深度与平面都对得上时，落点用激光雷达深度（来源显示深度），
        // 不再用平面锚点——空白墙上平面锚点会飘。
        let model = ARMeasureModel()
        model.viewSize = CGSize(width: 400, height: 800)
        let planeHit = HitCandidate(
            type: .existingPlaneGeometry, position: ArPoint(0, 0, -1),
            normal: ArPoint(0, 0, 1), planeId: UUID(), distance: 1,
            planeCenter: nil, planeExtent: nil, planeTransform: nil
        )
        for _ in 0..<4 {
            model.resolveReticle(
                depthPoint: SIMD3<Float>(0.02, 0, -1), depthZ: 1, depthNormal: SIMD3<Float>(0, 0, 1),
                geometryHits: [planeHit], estimatedHits: [],
                cameraPosition: .zero, cameraTransform: matrix_identity_float4x4,
                project: { _ in CGPoint(x: 200, y: 400) }
            )
        }
        XCTAssertEqual(model.reticle?.source, .depth)
        XCTAssertEqual(model.reticle?.position.x ?? 1, 0.02, accuracy: 0.005)
    }

    func testResolveReticleFallsBackToPlaneWhenDepthDisagrees() {
        // 构建 45 瞄哪定哪：深度打到前景（离墙 50cm）就定前景，
        // 不再退到后面平面。
        let model = ARMeasureModel()
        model.viewSize = CGSize(width: 400, height: 800)
        let planeHit = HitCandidate(
            type: .existingPlaneGeometry, position: ArPoint(0, 0, -1),
            normal: ArPoint(0, 0, 1), planeId: UUID(), distance: 1,
            planeCenter: nil, planeExtent: nil, planeTransform: nil
        )
        for _ in 0..<4 {
            model.resolveReticle(
                depthPoint: SIMD3<Float>(0, 0, -0.5), depthZ: 0.5, depthNormal: SIMD3<Float>(0, 0, 1),
                geometryHits: [planeHit], estimatedHits: [],
                cameraPosition: .zero, cameraTransform: matrix_identity_float4x4,
                project: { _ in CGPoint(x: 200, y: 400) }
            )
        }
        XCTAssertEqual(model.reticle?.source, .depth)
        XCTAssertEqual(model.reticle?.position.z ?? 0, -0.5, accuracy: 0.005)
    }

    func testPlacementStabilityMedianThreeCentimeters() {
        // 构建 21：门放宽到 3cm。4 个样本在 2.5cm 内抖动（2cm 门过不去），
        // 中位数门放行；再来一个 10cm 外的跳变样本，门重新关上。
        let stability = PlacementStability()
        XCTAssertFalse(stability.isStable)
        stability.add(ArPoint(0, 0, 0))
        stability.add(ArPoint(0.025, 0, 0))
        stability.add(ArPoint(-0.025, 0, 0))
        XCTAssertFalse(stability.isStable)
        stability.add(ArPoint(0, 0.025, 0))
        XCTAssertTrue(stability.isStable)
        stability.add(ArPoint(0.1, 0, 0))
        XCTAssertFalse(stability.isStable)
    }

    func testCrossPlaneSegmentUsesDirectDistance() throws {
        // 跨面第二点直接放，不拦、也不投影，量的是两点之间的
        // 直线距离。第一点在水平面 y=0（法线 +Y），第二点在竖面
        // （法线 +Z），直线距离约 0.539 米；若仍投影到 y=0 平面，
        // 距离会变成约 0.706 米——断言 0.539 就能钉住“没投影”。
        let defaults = UserDefaults(suiteName: "UniversalRulerSettingsTests")!
        defaults.removePersistentDomain(forName: "UniversalRulerSettingsTests")
        let model = ARMeasureModel(defaults: defaults)
        model.viewSize = CGSize(width: 400, height: 800)
        let camera = SIMD3<Float>(0, 1.5, 0)

        func place(_ point: ArPoint, normal: ArPoint) {
            for _ in 0..<4 {
                model.resolveReticle(
                    depthPoint: point, depthZ: -point.z, depthNormal: normal,
                    geometryHits: [], estimatedHits: [],
                    cameraPosition: camera, cameraTransform: matrix_identity_float4x4,
                    project: { _ in nil }
                )
            }
            model.placePoint()
        }

        place(ArPoint(0, 0, -1), normal: ArPoint(0, 1, 0))
        XCTAssertNotNil(model.pendingPoint)
        // 第二点解析后、放点前：实时长度已是直线距离，不是投影距离。
        for _ in 0..<4 {
            model.resolveReticle(
                depthPoint: ArPoint(0.3, 0.2, -1.4), depthZ: 1.4, depthNormal: ArPoint(0, 0, 1),
                geometryHits: [], estimatedHits: [],
                cameraPosition: camera, cameraTransform: matrix_identity_float4x4,
                project: { _ in nil }
            )
        }
        XCTAssertEqual(try XCTUnwrap(model.liveCurrentMeters), 0.5385, accuracy: 0.002)
        model.placePoint()
        XCTAssertNil(model.pendingPoint)
        XCTAssertEqual(try XCTUnwrap(model.segments.first).meters, 0.5385, accuracy: 0.002)
    }

    // MARK: - 构建 21：L 形补全删除，U 形补全保留

    func testLShapeNoLongerRecognized() {
        // 两条共端点的垂直邻边：以前会补两条边拼矩形、显示面积；
        // 构建 21 删掉 L 形补全，现在什么图形都不认。
        let segments = [
            ArSegment(id: 1, from: ArPoint(0, 0, 0), to: ArPoint(0.5, 0, 0)),
            ArSegment(id: 2, from: ArPoint(0, 0, 0), to: ArPoint(0, 0.3, 0)),
        ]
        XCTAssertTrue(recognizeShapes(segments).isEmpty)
    }

    func testUShapeStillRecognized() {
        // 三条边连成的 U 形链：补最后一条边，认作矩形，面积 0.15 平方米。
        let segments = [
            ArSegment(id: 1, from: ArPoint(0, 0, 0), to: ArPoint(0.5, 0, 0)),
            ArSegment(id: 2, from: ArPoint(0.5, 0, 0), to: ArPoint(0.5, 0.3, 0)),
            ArSegment(id: 3, from: ArPoint(0.5, 0.3, 0), to: ArPoint(0, 0.3, 0)),
        ]
        let shapes = recognizeShapes(segments)
        XCTAssertEqual(shapes.count, 1)
        XCTAssertEqual(shapes.first?.kind.label, "矩形")
        XCTAssertEqual(shapes.first?.areaSquareMeters ?? 0, 0.15, accuracy: 0.001)
        XCTAssertEqual(shapes.first?.missingEdges.count, 1)
    }

    // planeTransform 是共享工具（量角器圆盘基底用它），构建 25 的其余测试随管线删除。
    func testPlaneTransformBuildsOrthonormalBasis() {
        // 平面变换：旋转列 (t, b, n) 两两正交、单位长、右手系；平移为 position。
        let m = planeTransform(position: ArPoint(1, 2, 3), normal: ArPoint(0, 0, 1))
        let t = SIMD3<Float>(m.columns.0.x, m.columns.0.y, m.columns.0.z)
        let b = SIMD3<Float>(m.columns.1.x, m.columns.1.y, m.columns.1.z)
        let n = SIMD3<Float>(m.columns.2.x, m.columns.2.y, m.columns.2.z)
        XCTAssertEqual(simd_dot(t, b), 0, accuracy: 0.001)
        XCTAssertEqual(simd_dot(t, n), 0, accuracy: 0.001)
        XCTAssertEqual(simd_dot(b, n), 0, accuracy: 0.001)
        XCTAssertEqual(simd_length(t), 1, accuracy: 0.001)
        XCTAssertEqual(simd_length(n), 1, accuracy: 0.001)
        XCTAssertEqual(m.columns.3.x, 1, accuracy: 0.001)
        XCTAssertEqual(m.columns.3.y, 2, accuracy: 0.001)
        XCTAssertEqual(m.columns.3.z, 3, accuracy: 0.001)
        XCTAssertEqual(simd_cross(t, b).x, n.x, accuracy: 0.001)
        XCTAssertEqual(simd_cross(t, b).y, n.y, accuracy: 0.001)
        XCTAssertEqual(simd_cross(t, b).z, n.z, accuracy: 0.001)
    }

    // MARK: - 夹角（构建 28）

    func testAnglesFromSegmentsRightAngle() {
        // 直角墙角：(0,0,0)-(1,0,0) 与 (1,0,0)-(1,1,0) 共用 (1,0,0)，90°。
        let segments = [
            ArSegment(id: 1, from: SIMD3<Float>(0, 0, 0), to: SIMD3<Float>(1, 0, 0)),
            ArSegment(id: 2, from: SIMD3<Float>(1, 0, 0), to: SIMD3<Float>(1, 1, 0)),
        ]
        let angles = anglesFromSegments(segments)
        XCTAssertEqual(angles.count, 1)
        XCTAssertEqual(angles[0].degrees, 90, accuracy: 1e-4)
        XCTAssertEqual(angles[0].vertex, SIMD3<Float>(1, 0, 0))
    }

    func testAnglesFromSegmentsChainGivesOneAnglePerCorner() {
        // 连量三段：一圈量出两个拐点（90° + 135°）。
        let segments = [
            ArSegment(id: 1, from: SIMD3<Float>(0, 0, 0), to: SIMD3<Float>(1, 0, 0)),
            ArSegment(id: 2, from: SIMD3<Float>(1, 0, 0), to: SIMD3<Float>(1, 1, 0)),
            ArSegment(id: 3, from: SIMD3<Float>(1, 1, 0), to: SIMD3<Float>(2, 2, 0)),
        ]
        let angles = anglesFromSegments(segments)
        XCTAssertEqual(angles.count, 2)
        XCTAssertEqual(angles[0].degrees, 90, accuracy: 1e-4)
        XCTAssertEqual(angles[1].degrees, 135, accuracy: 1e-6)
    }

    func testAnglesFromSegmentsIgnoresUnconnectedSegments() {
        // 两段没共用端点：不出角。
        let segments = [
            ArSegment(id: 1, from: SIMD3<Float>(0, 0, 0), to: SIMD3<Float>(1, 0, 0)),
            ArSegment(id: 2, from: SIMD3<Float>(5, 5, 0), to: SIMD3<Float>(6, 5, 0)),
        ]
        XCTAssertTrue(anglesFromSegments(segments).isEmpty)
    }

    func testAnglesFromSegmentsSkipsShortRay() {
        // 共用端点但一条边只有 5mm（放点抖动）：不算角。
        let segments = [
            ArSegment(id: 1, from: SIMD3<Float>(0, 0, 0), to: SIMD3<Float>(1, 0, 0)),
            ArSegment(id: 2, from: SIMD3<Float>(1, 0, 0), to: SIMD3<Float>(1.005, 0, 0)),
        ]
        XCTAssertTrue(anglesFromSegments(segments).isEmpty)
    }

    func testProtractorBasisIsOrthonormalAndZeroOnFirstRay() {
        // 直角：u 沿第一条边，v ⊥ u，第二条边在 +v 侧，法线 ⊥ 两边。
        let vertex = SIMD3<Float>(1, 0, 0)
        let first = SIMD3<Float>(0, 0, 0)
        let second = SIMD3<Float>(1, 1, 0)
        guard let basis = protractorBasis(vertex: vertex, firstEnd: first, secondEnd: second) else {
            XCTFail("直角应有圆盘基")
            return
        }
        XCTAssertEqual(basis.degrees, 90, accuracy: 1e-4)
        XCTAssertEqual(simd_dot(basis.u, basis.v), 0, accuracy: 1e-6)
        XCTAssertEqual(simd_dot(basis.u, basis.normal), 0, accuracy: 1e-6)
        XCTAssertEqual(simd_dot(basis.v, basis.normal), 0, accuracy: 1e-6)
        XCTAssertEqual(basis.u, SIMD3<Float>(-1, 0, 0))
        // 0° 处在第一条边上，90° 处在第二条边方向上。
        let p0 = protractorCirclePoint(vertex: vertex, radius: 0.1, angleDegrees: 0, u: basis.u, v: basis.v)
        XCTAssertEqual(p0.x, 0.9, accuracy: 1e-6)
        XCTAssertEqual(p0.y, 0, accuracy: 1e-6)
        let p90 = protractorCirclePoint(vertex: vertex, radius: 0.1, angleDegrees: 90, u: basis.u, v: basis.v)
        XCTAssertEqual(p90.x, 1, accuracy: 1e-6)
        XCTAssertEqual(p90.y, 0.1, accuracy: 1e-6)
    }

    func testProtractorBasisParallelRaysReturnNil() {
        // 两边近乎平行（0°）：法线不可靠，只显示度数、不画盘。
        let vertex = SIMD3<Float>(0, 0, 0)
        XCTAssertNil(protractorBasis(
            vertex: vertex, firstEnd: SIMD3<Float>(1, 0, 0), secondEnd: SIMD3<Float>(2, 0, 0)
        ))
    }

    func testFormatArAngleOneDecimal() {
        XCTAssertEqual(formatArAngle(87.53), "87.5°")
        XCTAssertEqual(formatArAngle(90), "90.0°")
    }
    // MARK: - 构建 31：白圈端点吸附 + 模式分开 + 连续选点 + 撤销

    /// 白圈吸附测试共用搭台：先量出 A(0,0,-1) → B(0.3,0,-1) 一段，
    /// 再用可变的 B 投影点模拟准星在白圈内外的移动。
    private func makeEndpointSnapModel() -> (ARMeasureModel, ArPoint) {
        let defaults = UserDefaults(suiteName: "UniversalRulerBuild31Tests")!
        defaults.removePersistentDomain(forName: "UniversalRulerBuild31Tests")
        let model = ARMeasureModel(defaults: defaults)
        model.autoSnapEndpoints = true
        model.viewSize = CGSize(width: 400, height: 800)
        let cameraPosition = ArPoint(0, 1, 0)
        func place(_ point: ArPoint) {
            for _ in 0..<4 {
                model.resolveReticle(
                    depthPoint: point, depthZ: 1.4, depthNormal: ArPoint(0, 1, 0),
                    geometryHits: [], estimatedHits: [],
                    cameraPosition: cameraPosition, cameraTransform: matrix_identity_float4x4,
                    project: { _ in nil }
                )
            }
            model.placePoint()
        }
        place(ArPoint(0, 0, -1))
        place(ArPoint(0.3, 0, -1))
        XCTAssertEqual(model.segments.count, 1)
        return (model, ArPoint(0.3, 0, -1))
    }

    /// 准星回到 B 附近：B 的投影点由 bScreen 控制，准星原位置固定在
    /// (0.28, 0, -1)（project 返回 nil → 目标点是屏幕中心 (200, 400)）。
    private func resolveNearEndpoint(_ model: ARMeasureModel, _ b: ArPoint, _ bScreen: CGPoint) {
        for _ in 0..<4 {
            model.resolveReticle(
                depthPoint: ArPoint(0.28, 0, -1), depthZ: 1.4, depthNormal: ArPoint(0, 1, 0),
                geometryHits: [], estimatedHits: [],
                cameraPosition: ArPoint(0, 1, 0), cameraTransform: matrix_identity_float4x4,
                project: { $0.distance(to: b) < 0.001 ? bScreen : nil }
            )
        }
    }

    func testEndpointSnapEntersCircleAndLocks() {
        let (model, b) = makeEndpointSnapModel()
        // 构建 32 吸附改弱：B 投到 30pt 外（白圈内但超 1/3 半径 12pt）
        // → 不吸；挪进 10pt（12pt 内）→ 吸上，落点就是 B 的精确坐标。
        resolveNearEndpoint(model, b, CGPoint(x: 230, y: 400))
        XCTAssertEqual(model.reticle?.snapKind, SnapKind.none)
        resolveNearEndpoint(model, b, CGPoint(x: 210, y: 400))
        XCTAssertEqual(model.reticle?.snapKind, SnapKind.endpoint)
        XCTAssertEqual(model.reticle?.position.x ?? 1, 0.3, accuracy: 0.0001)
        XCTAssertEqual(model.reticle?.position.y ?? 1, 0, accuracy: 0.0001)
        XCTAssertEqual(model.reticle?.position.z ?? 1, -1, accuracy: 0.0001)
    }

    func testEndpointSnapHoldsWithinExitRadius() {
        let (model, b) = makeEndpointSnapModel()
        resolveNearEndpoint(model, b, CGPoint(x: 210, y: 400))
        XCTAssertEqual(model.reticle?.snapKind, SnapKind.endpoint)
        // 手抖：B 的投影漂到 16pt 外（仍在 18pt 解锁半径内）→ 锁还在。
        resolveNearEndpoint(model, b, CGPoint(x: 216, y: 400))
        XCTAssertEqual(model.reticle?.snapKind, SnapKind.endpoint)
        XCTAssertEqual(model.reticle?.position.x ?? 1, 0.3, accuracy: 0.0001)
    }

    func testEndpointSnapReleasesBeyondExitRadiusAndResnaps() {
        let (model, b) = makeEndpointSnapModel()
        resolveNearEndpoint(model, b, CGPoint(x: 210, y: 400))
        XCTAssertEqual(model.reticle?.snapKind, SnapKind.endpoint)
        // 往外拽：B 的投影到 25pt 外（超 18pt 解锁半径）→ 松开。
        resolveNearEndpoint(model, b, CGPoint(x: 225, y: 400))
        XCTAssertEqual(model.reticle?.snapKind, SnapKind.none)
        // 往里挪回 12pt 内 → 重新吸上。
        resolveNearEndpoint(model, b, CGPoint(x: 210, y: 400))
        XCTAssertEqual(model.reticle?.snapKind, SnapKind.endpoint)
        XCTAssertEqual(model.reticle?.position.x ?? 1, 0.3, accuracy: 0.0001)
    }

    // MARK: 线段屏幕裁剪（构建 32：点跑屏幕外也要有线）

    func testClipSegmentFullyInside() throws {
        let rect = CGRect(x: 0, y: 0, width: 400, height: 800)
        let clipped = try XCTUnwrap(
            clipSegmentToRect(CGPoint(x: 100, y: 200), CGPoint(x: 300, y: 600), rect: rect)
        )
        XCTAssertEqual(clipped.0.x, 100, accuracy: 0.001)
        XCTAssertEqual(clipped.0.y, 200, accuracy: 0.001)
        XCTAssertEqual(clipped.1.x, 300, accuracy: 0.001)
        XCTAssertEqual(clipped.1.y, 600, accuracy: 0.001)
    }

    func testClipSegmentOneEndOutside() throws {
        // 一端出左界：裁到左边缘，屏幕内那段保留。
        let rect = CGRect(x: 0, y: 0, width: 400, height: 800)
        let clipped = try XCTUnwrap(
            clipSegmentToRect(CGPoint(x: -100, y: 400), CGPoint(x: 300, y: 400), rect: rect)
        )
        XCTAssertEqual(clipped.0.x, 0, accuracy: 0.001)
        XCTAssertEqual(clipped.0.y, 400, accuracy: 0.001)
        XCTAssertEqual(clipped.1.x, 300, accuracy: 0.001)
        XCTAssertEqual(clipped.1.y, 400, accuracy: 0.001)
    }

    func testClipSegmentCrossingThrough() throws {
        // 两端都在外、线段穿过屏幕：裁出屏幕内整段。
        let rect = CGRect(x: 0, y: 0, width: 400, height: 800)
        let clipped = try XCTUnwrap(
            clipSegmentToRect(CGPoint(x: -200, y: 400), CGPoint(x: 600, y: 400), rect: rect)
        )
        XCTAssertEqual(clipped.0.x, 0, accuracy: 0.001)
        XCTAssertEqual(clipped.0.y, 400, accuracy: 0.001)
        XCTAssertEqual(clipped.1.x, 400, accuracy: 0.001)
        XCTAssertEqual(clipped.1.y, 400, accuracy: 0.001)
    }

    func testClipSegmentFullyOutside() {
        let rect = CGRect(x: 0, y: 0, width: 400, height: 800)
        XCTAssertNil(clipSegmentToRect(CGPoint(x: -100, y: 400), CGPoint(x: -50, y: 500), rect: rect))
        XCTAssertNil(clipSegmentToRect(CGPoint(x: 100, y: -100), CGPoint(x: 300, y: -50), rect: rect))
    }

    func testEndpointSnapPlacesExactEndpoint() {
        let (model, b) = makeEndpointSnapModel()
        // 吸上 B 后按加号：新段的起点就是 B 的精确坐标，不是准星原位置。
        resolveNearEndpoint(model, b, CGPoint(x: 210, y: 400))
        XCTAssertEqual(model.reticle?.snapKind, SnapKind.endpoint)
        model.placePoint()
        XCTAssertNotNil(model.pendingPoint)
        XCTAssertEqual(model.pendingPoint?.x ?? 1, 0.3, accuracy: 0.0001)
        XCTAssertEqual(model.pendingPoint?.y ?? 1, 0, accuracy: 0.0001)
        XCTAssertEqual(model.pendingPoint?.z ?? 1, -1, accuracy: 0.0001)
    }

    private func makeBuild31Model(mode: ARMeasureMode = .length) -> ARMeasureModel {
        let defaults = UserDefaults(suiteName: "UniversalRulerBuild31Tests")!
        defaults.removePersistentDomain(forName: "UniversalRulerBuild31Tests")
        let model = ARMeasureModel(mode: mode, defaults: defaults)
        return model
    }

    /// 量角/长度共用搭台：按给定点列依次放点（project 一律 nil，不触发吸附）。
    private func placePoints(_ model: ARMeasureModel, _ points: [ArPoint]) {
        let cameraPosition = ArPoint(0, 1, 0)
        for point in points {
            for _ in 0..<4 {
                model.resolveReticle(
                    depthPoint: point, depthZ: 1.4, depthNormal: ArPoint(0, 1, 0),
                    geometryHits: [], estimatedHits: [],
                    cameraPosition: cameraPosition, cameraTransform: matrix_identity_float4x4,
                    project: { _ in nil }
                )
            }
            model.placePoint()
        }
    }

    func testAngleModeStopsAfterOneAngle() throws {
        // 量角模式（构建 33，用户定）：A → B → C 量完一个角自动停，
        // 不再续链（没有待定点，虚线消失）；下一个角重新选三个点。
        let model = makeBuild31Model(mode: .angle)
        model.viewSize = CGSize(width: 400, height: 800)
        let a = ArPoint(0, 0, -1)
        let b = ArPoint(0.3, 0, -1)
        let c = ArPoint(0.3, 0.3, -1)
        placePoints(model, [b, a])
        XCTAssertEqual(model.pendingPoint, b)
        // 第一段完成：锚点在 B，等第二边。
        XCTAssertEqual(model.segments.count, 1)
        XCTAssertTrue(model.isChainActive)
        placePoints(model, [c])
        // 第二段完成、角度出来：自动停。
        XCTAssertEqual(model.segments.count, 2)
        XCTAssertEqual(model.angles.count, 1)
        XCTAssertEqual(try XCTUnwrap(model.angles.first).degrees, 90, accuracy: 0.5)
        XCTAssertNil(model.pendingPoint)
        XCTAssertFalse(model.isChainActive)
        // 下一个角重新选三个点 D → E → F。
        placePoints(model, [ArPoint(0.6, 0, -1), ArPoint(0.9, 0, -1), ArPoint(0.9, 0.3, -1)])
        XCTAssertEqual(model.segments.count, 4)
        XCTAssertEqual(model.angles.count, 2)
        XCTAssertNil(model.pendingPoint)
        XCTAssertFalse(model.isChainActive)
    }

    func testAngleModeBreakChainMidAngle() {
        // 量角中途断开：第一段保留，待定锚点清掉，下一段另起。
        let model = makeBuild31Model(mode: .angle)
        model.viewSize = CGSize(width: 400, height: 800)
        placePoints(model, [ArPoint(0, 0, -1), ArPoint(0.3, 0, -1)])
        XCTAssertTrue(model.isChainActive)
        model.breakChain()
        XCTAssertNil(model.pendingPoint)
        XCTAssertFalse(model.isChainActive)
        XCTAssertEqual(model.segments.count, 1)
    }

    func testAngleModeNoAutoDetectedPoints() {
        // 量角模式不自动识别（构建 33，用户：选点时还有别的点自动
        // 出现）：U 形补边、矩形识别都不发布，只显示用户选的点。
        let model = makeBuild31Model(mode: .angle)
        model.viewSize = CGSize(width: 400, height: 800)
        placePoints(model, [ArPoint(0, 0, -1), ArPoint(0.5, 0, -1)])
        model.breakChain()
        placePoints(model, [ArPoint(0.5, 0, -1), ArPoint(0.5, 0.3, -1)])
        model.breakChain()
        placePoints(model, [ArPoint(0.5, 0.3, -1), ArPoint(0, 0.3, -1)])
        XCTAssertEqual(model.segments.count, 3)
        // 这三段本身是能认出的 U 形，但量角模式不发布补边。
        XCTAssertEqual(recognizeShapes(model.segments).count, 1)
        model.updateActiveShapes(nearSegment: model.segments.first)
        XCTAssertTrue(model.activeShapes.isEmpty)
        // 矩形候选送进来也不发布。
        let rect = AutoRectangleCandidate(
            corners: [ArPoint(0, 0, -1), ArPoint(0.5, 0, -1),
                      ArPoint(0.5, 0.3, -1), ArPoint(0, 0.3, -1)],
            source: .depth
        )
        model.updateAutoRectangle(rect, now: 100)
        model.updateAutoRectangle(rect, now: 101)
        XCTAssertNil(model.detectedRectangle)
    }

    func testLengthModeShowsNoAngles() {
        // 长度模式走同一条共享端点流程：B → C 续在 A → B 的终点上，
        // 也不出角度、不出圆盘（角度数组为空）。
        let model = makeBuild31Model(mode: .length)
        model.viewSize = CGSize(width: 400, height: 800)
        let a = ArPoint(0, 0, -1)
        let b = ArPoint(0.3, 0, -1)
        let c = ArPoint(0.3, 0.3, -1)
        placePoints(model, [a, b])
        XCTAssertEqual(model.segments.count, 1)
        XCTAssertTrue(model.angles.isEmpty)
        // 长度模式不自动续链：再放 B（起点）→ C，第二段 B → C 与第一段
        // 共端点 B，但角度仍为空。
        placePoints(model, [b, c])
        XCTAssertEqual(model.segments.count, 2)
        XCTAssertTrue(model.angles.isEmpty)
        XCTAssertFalse(model.isChainActive)
    }

    func testUndoStepsBack() {
        let model = makeBuild31Model()
        model.viewSize = CGSize(width: 400, height: 800)
        let a = ArPoint(0, 0, -1)
        let b = ArPoint(0.3, 0, -1)
        let c = ArPoint(0.6, 0, -1)
        let d = ArPoint(0.9, 0, -1)
        // 先撤没放完的待定点。
        placePoints(model, [a])
        XCTAssertNotNil(model.pendingPoint)
        XCTAssertTrue(model.canUndo)
        model.undo()
        XCTAssertNil(model.pendingPoint)
        // 量完一段后按撤销：必须有反应，段被删掉。
        placePoints(model, [a, b])
        XCTAssertEqual(model.segments.count, 1)
        model.undo()
        XCTAssertEqual(model.segments.count, 0)
        // 两段后连按两下：一段一段退。
        placePoints(model, [a, b, c, d])
        XCTAssertEqual(model.segments.count, 2)
        model.undo()
        XCTAssertEqual(model.segments.count, 1)
        model.undo()
        XCTAssertEqual(model.segments.count, 0)
        XCTAssertFalse(model.canUndo)
        model.undo()
        XCTAssertEqual(model.segments.count, 0)
    }

    func testUndoInAngleModeReanchorsChain() {
        // 量角模式：A → B → C 量完一个角自动停（无待定点）；撤销删
        // B → C，锚点退回 B 可重选第二边；再撤销删 A → B，锚点没了。
        let model = makeBuild31Model(mode: .angle)
        model.viewSize = CGSize(width: 400, height: 800)
        placePoints(model, [ArPoint(0.3, 0, -1), ArPoint(0, 0, -1), ArPoint(0.3, 0.3, -1)])
        XCTAssertEqual(model.segments.count, 2)
        XCTAssertEqual(model.angles.count, 1)
        model.undo()
        XCTAssertEqual(model.segments.count, 1)
        XCTAssertEqual(model.angles.count, 0)
        XCTAssertEqual(model.pendingPoint?.x ?? 1, 0.3, accuracy: 0.0001)
        XCTAssertEqual(model.pendingPoint?.y ?? 1, 0, accuracy: 0.0001)
        XCTAssertTrue(model.isChainActive)
        model.undo()
        XCTAssertEqual(model.segments.count, 0)
        XCTAssertEqual(model.pendingPoint, ArPoint(0.3, 0, -1))
        model.undo()
        XCTAssertNil(model.pendingPoint)
        XCTAssertFalse(model.isChainActive)
    }

    func testLengthRetainsRootAndIgnoresIndependentEndpointWrites() throws {
        let model = makeBuild31Model()
        model.viewSize = CGSize(width: 400, height: 800)
        placePoints(model, [ArPoint(0, 0, -1)])
        let id = try XCTUnwrap(model.lengthPins.pending)
        var frame = matrix_identity_float4x4
        frame.columns.3 = SIMD4<Float>(0.01, 0, -1, 1)
        XCTAssertTrue(model.syncLengthPoses([id: frame], time: 1))
        XCTAssertEqual(model.pendingPoint?.x ?? 0, 0.01, accuracy: 0.0001)
        placePoints(model, [ArPoint(0.31, 0, -1)])
        let line = try XCTUnwrap(model.segments.first)
        XCTAssertEqual(model.lengthPins.ends[line.id]?.from, id)
        XCTAssertEqual(model.lengthPins.roots.count, 1)
        XCTAssertTrue(model.anchorSlots.isEmpty)
        XCTAssertEqual(line.meters, 0.30, accuracy: 0.0001)
        model.applyAnchorPosition(key: "seg-\(line.id)-to", position: ArPoint(0.41, 0, -1))
        XCTAssertEqual(model.segments[0].to, line.to)
        frame.columns.3.x += 0.006
        XCTAssertTrue(model.syncLengthPoses([id: frame], time: 1.05))
        XCTAssertEqual(model.segments[0].from.x, 0.016, accuracy: 0.00001)
        XCTAssertEqual(model.segments[0].to.x, 0.316, accuracy: 0.00001)
        XCTAssertEqual(model.totalMeters, line.meters)
    }

    func testLengthSnapSharesRigidFrameThroughRotationAndUndo() throws {
        let (model, b) = makeEndpointSnapModel()
        let original = try XCTUnwrap(model.segments.first)
        let id = try XCTUnwrap(model.lengthPins.ends[original.id]?.from)
        resolveNearEndpoint(model, b, CGPoint(x: 207, y: 400))
        model.placePoint()
        XCTAssertEqual(model.lengthPins.pending, model.lengthPins.ends[original.id]?.to)
        placePoints(model, [ArPoint(0.3, 0.4, -1)])
        XCTAssertEqual(model.lengthPins.roots.count, 1)
        let frozen = model.totalMeters
        var rotation = simd_float4x4(simd_quatf(angle: .pi / 2, axis: ArPoint(0, 0, 1)))
        rotation.columns.3 = SIMD4<Float>(0.2, 0, -1, 1)
        for i in 0..<5 {
            XCTAssertFalse(model.syncLengthPoses([id: rotation], time: 2 + Double(i) * 0.02))
        }
        XCTAssertTrue(model.syncLengthPoses([id: rotation], time: 2.12))
        XCTAssertEqual(model.segments[0].to, model.segments[1].from)
        XCTAssertEqual(model.segments[1].to.x, -0.2, accuracy: 0.0001)
        XCTAssertEqual(model.segments[1].to.y, 0.3, accuracy: 0.0001)
        XCTAssertEqual(model.totalMeters, frozen)
        model.undo()
        XCTAssertEqual(model.lengthPins.pins.count, 2)
        model.clearAll()
        XCTAssertTrue(model.lengthPins.roots.isEmpty)
    }

    func testLossJumpAndUndoCannotMoveOrResurrectPin() throws {
        let model = makeBuild31Model()
        model.viewSize = CGSize(width: 400, height: 800)
        let point = ArPoint(0, 0, -1)
        placePoints(model, [point])
        let id = try XCTUnwrap(model.lengthPins.pending)
        var pose = try XCTUnwrap(model.lengthPins.roots[id]?.accepted)
        pose.columns.3.x = 0.2
        XCTAssertFalse(model.syncLengthPoses([id: pose], time: 1))
        XCTAssertEqual(model.pendingPoint, point)
        XCTAssertFalse(model.syncLengthPoses([:], time: 1.02))
        XCTAssertNil(model.reticle)
        model.placePoint()
        XCTAssertTrue(model.segments.isEmpty)
        pose.columns.3.x = 0
        for i in 0...6 { _ = model.syncLengthPoses([id: pose], time: 1.1 + Double(i) * 0.02) }
        model.undo()
        placePoints(model, [ArPoint(0.5, 0, -1)])
        XCTAssertNotEqual(model.lengthPins.pending, id)
        XCTAssertFalse(model.syncLengthPoses([id: pose], time: 1.3))
        XCTAssertEqual(model.pendingPoint, ArPoint(0.5, 0, -1))
    }

    func testMalformedPoseAndDuplicateFramesCannotAuthorizeJump() {
        var lock = RulerPose(at: .zero)
        var transform = matrix_identity_float4x4
        transform.columns.0.x = 2
        XCTAssertFalse(lock.observe(transform, time: 0))
        transform.columns.0.x = 1
        transform.columns.3.x = .nan
        XCTAssertFalse(lock.observe(transform, time: 0.01))
        transform.columns.3.x = 0.15
        for _ in 0..<8 { XCTAssertFalse(lock.observe(transform, time: 0.05)) }
        XCTAssertEqual(lock.accepted.columns.3.x, 0)
    }

    func testAngleSlotsStillUseAngleCorrectionOnly() {
        let model = makeBuild31Model(mode: .angle)
        model.viewSize = CGSize(width: 400, height: 800)
        placePoints(model, [ArPoint(0, 0, -1)])
        XCTAssertEqual(model.anchorSlots.map(\.key), ["pending"])
        model.applyAnchorPosition(key: "pending", position: ArPoint(0.01, 0, -1))
        XCTAssertEqual(model.pendingPoint?.x ?? 0, 0.01, accuracy: 0.0001)
    }

    func testAmbiguousEdgeRejectsBackground() {
        XCTAssertFalse(acceptsReticleEdge(nearbyCloser: 6, closestRadius: 1,
                                            sameContrast: 0, otherContrast: 80))
        XCTAssertFalse(acceptsReticleEdge(nearbyCloser: 5, closestRadius: 4,
                                            sameContrast: 6, otherContrast: 7))
        XCTAssertTrue(acceptsReticleEdge(nearbyCloser: 0, closestRadius: 7,
                                           sameContrast: nil, otherContrast: nil))
    }

    func testMissingCenterRequiresConsistentNeighborhoodBeforeUsingPlane() {
        let model = makeBuild31Model(mode: .length)
        model.viewSize = CGSize(width: 400, height: 800)
        let floorPoint = ArPoint(0, 0, -1.4)
        let floorHit = HitCandidate(
            type: .existingPlaneGeometry, position: floorPoint,
            normal: ArPoint(0, 1, 0), planeId: UUID(), distance: 1.4,
            planeCenter: floorPoint, planeExtent: ArPoint(2, 0, 2),
            planeTransform: matrix_identity_float4x4
        )
        model.setDepthSupported(true)
        func sample(_ evidence: RulerEvidence) {
            model.resolveReticle(
                depthPoint: nil, depthZ: 1.4, depthNormal: nil,
                geometryHits: [floorHit], estimatedHits: [],
                cameraPosition: ArPoint(0, 1, 0), cameraTransform: matrix_identity_float4x4,
                evidence: evidence, project: { _ in CGPoint(x: 200, y: 400) }
            )
        }
        sample(.ambiguous)
        XCTAssertNil(model.reticle)
        sample(.missingCenter(near: 0.75, far: 1.4))
        XCTAssertNil(model.reticle)
        sample(.missingCenter(near: 0.74, far: 0.76))
        XCTAssertNil(model.reticle)
        sample(.missingCenter(near: 1.39, far: 1.41))
        model.placePoint()
        XCTAssertNil(model.pendingPoint)
        for _ in 0..<3 { sample(.missingCenter(near: 1.39, far: 1.41)) }
        XCTAssertEqual(model.reticle?.source, .plane)
        model.placePoint()
        XCTAssertEqual(model.pendingPoint, floorPoint)
    }

    func testStaleFrameAndOffRayProjectionCannotConfirmLength() {
        let model = makeBuild31Model()
        model.viewSize = CGSize(width: 400, height: 800)
        func aim(_ age: Double, _ offset: CGFloat) {
            model.resolveReticle(depthPoint: ArPoint(0, 0, -1), depthZ: 1, depthNormal: nil,
                                  geometryHits: [], estimatedHits: [], cameraPosition: .zero,
                                  cameraTransform: matrix_identity_float4x4,
                                  frameTime: ProcessInfo.processInfo.systemUptime - age,
                                  project: { _ in CGPoint(x: 200 + offset, y: 400) })
            model.placePoint()
        }
        aim(0.5, 0)
        XCTAssertNil(model.pendingPoint)
        aim(0, 8)
        XCTAssertNil(model.pendingPoint)
        aim(0, 0)
        XCTAssertEqual(model.pendingPoint, ArPoint(0,0,-1))
    }

    func testDepthPointProjectingOffReticleFallsBackToPlane() {
        // 构建 38：瞄地面、深度采样打到桌面时，深度落点投影回屏幕
        // 偏离准星中心，改用平面命中，不把点钉到没瞄的位置；
        // 没有平面命中时不出准星。
        let model = makeBuild31Model(mode: .length)
        model.viewSize = CGSize(width: 400, height: 800)
        let floorPoint = ArPoint(0, 0, -1.4)
        let tablePoint = ArPoint(0, 0.75, -1)
        let floorHit = HitCandidate(
            type: .existingPlaneGeometry, position: floorPoint,
            normal: ArPoint(0, 1, 0), planeId: UUID(), distance: 1.4,
            planeCenter: floorPoint, planeExtent: ArPoint(2, 0, 2),
            planeTransform: matrix_identity_float4x4
        )
        model.resolveReticle(
            depthPoint: tablePoint, depthZ: 1.4, depthNormal: ArPoint(0, 1, 0),
            geometryHits: [floorHit], estimatedHits: [],
            cameraPosition: ArPoint(0, 1, 0), cameraTransform: matrix_identity_float4x4,
            project: { $0.distance(to: tablePoint) < 0.001 ? CGPoint(x: 200, y: 300) : CGPoint(x: 200, y: 400) }
        )
        XCTAssertEqual(model.reticle?.source, ReticleSource.plane)
        XCTAssertEqual(model.reticle?.position.y ?? 1, 0, accuracy: 0.0001)

        model.resolveReticle(
            depthPoint: tablePoint, depthZ: 1.4, depthNormal: ArPoint(0, 1, 0),
            geometryHits: [], estimatedHits: [],
            cameraPosition: ArPoint(0, 1, 0), cameraTransform: matrix_identity_float4x4,
            project: { _ in CGPoint(x: 200, y: 300) }
        )
        XCTAssertNil(model.reticle)
    }

    func testOutOfRangePromptBeyondFiveMeters() {
        // 构建 39：落点离相机超过 5 米提示超出测距范围，5 米内不提示。
        let model = makeBuild31Model(mode: .length)
        model.viewSize = CGSize(width: 400, height: 800)
        model.resolveReticle(
            depthPoint: ArPoint(0, 0, -6), depthZ: 6, depthNormal: ArPoint(0, 1, 0),
            geometryHits: [], estimatedHits: [],
            cameraPosition: ArPoint(0, 0, 0), cameraTransform: matrix_identity_float4x4,
            project: { _ in CGPoint(x: 200, y: 400) }
        )
        XCTAssertTrue(model.isOutOfRange)
        model.resolveReticle(
            depthPoint: ArPoint(0, 0, -3), depthZ: 3, depthNormal: ArPoint(0, 1, 0),
            geometryHits: [], estimatedHits: [],
            cameraPosition: ArPoint(0, 0, 0), cameraTransform: matrix_identity_float4x4,
            project: { _ in CGPoint(x: 200, y: 400) }
        )
        XCTAssertFalse(model.isOutOfRange)
    }

    func testRulerLineDistanceMm() {
        // 构建 40：两条测量线点数差 / 每毫米点数 = 距离毫米，
        // 与上下顺序无关；pxPerMm 异常时返回 0 不崩。
        XCTAssertEqual(rulerLineDistanceMm(y1: 100, y2: 100 + 6.04 * 24, pxPerMm: 6.04), 24, accuracy: 0.001)
        XCTAssertEqual(rulerLineDistanceMm(y1: 300, y2: 100, pxPerMm: 5), 40, accuracy: 0.001)
        XCTAssertEqual(rulerLineDistanceMm(y1: 0, y2: 100, pxPerMm: 0), 0, accuracy: 0.001)
    }

    func testReticleNormalPrefersPlaneAndSmooths() {
        // 构建 41：有平面命中时圆盘法线用平面法线（瞄哪个面贴哪个
        // 面），不用噪声大的深度梯度法线；无平面时法线逐帧平滑，
        // 交替噪声法线下圆盘法线不跟着全幅跳。
        let model = makeBuild31Model(mode: .length)
        model.viewSize = CGSize(width: 400, height: 800)
        let planeHit = HitCandidate(
            type: .existingPlaneGeometry, position: ArPoint(0, 0, -1),
            normal: ArPoint(0, 1, 0), planeId: UUID(), distance: 1,
            planeCenter: nil, planeExtent: nil, planeTransform: nil
        )
        model.resolveReticle(
            depthPoint: ArPoint(0, 0, -1), depthZ: 1,
            depthNormal: ArPoint(0.7, 0.7, 0).normalized,
            geometryHits: [planeHit], estimatedHits: [],
            cameraPosition: ArPoint(0, 1, 0), cameraTransform: matrix_identity_float4x4,
            project: { _ in CGPoint(x: 200, y: 400) }
        )
        XCTAssertEqual(model.reticle?.normal.y ?? 0, 1, accuracy: 0.001)

        // 无平面：法线在两个方向间交替跳，平滑后单帧变化远小于原始跳变。
        var lastY: Float = 1
        var maxStep: Float = 0
        for i in 0..<10 {
            let n = i % 2 == 0 ? ArPoint(0, 1, 0) : ArPoint(0.6, 0.8, 0)
            model.resolveReticle(
                depthPoint: ArPoint(0, 0, -1), depthZ: 1, depthNormal: n,
                geometryHits: [], estimatedHits: [],
                cameraPosition: ArPoint(0, 1, 0), cameraTransform: matrix_identity_float4x4,
                project: { _ in CGPoint(x: 200, y: 400) }
            )
            let y = model.reticle?.normal.y ?? 0
            if i > 0 { maxStep = max(maxStep, abs(y - lastY)) }
            lastY = y
        }
        XCTAssertLessThan(maxStep, 0.1)
    }

    func testLaserModeSharesReticleAndDoesNotPlace() {
        // 构建 43：激光测距与 AR 尺同一套准星落点，读数=相机到
        // 落点距离；激光模式不放点。
        let model = makeBuild31Model(mode: .laser)
        model.viewSize = CGSize(width: 400, height: 800)
        for _ in 0..<4 {
            model.resolveReticle(
                depthPoint: ArPoint(0, 0, -2), depthZ: 2,
                depthNormal: ArPoint(0, 0, 1),
                geometryHits: [], estimatedHits: [],
                cameraPosition: .zero, cameraTransform: matrix_identity_float4x4,
                project: { _ in CGPoint(x: 200, y: 400) }
            )
        }
        XCTAssertEqual(model.laserDistanceMeters ?? 0, 2, accuracy: 0.01)
        model.placePoint()
        XCTAssertNil(model.pendingPoint)
        XCTAssertTrue(model.segments.isEmpty)
        model.clearReticle()
        XCTAssertNil(model.laserDistanceMeters)
    }

    func testLaserMeasuresForegroundObjectNotPlaneBehind() {
        // 构建 44：瞄 30 厘米的前景物体、后面平面在 80 厘米，
        // 激光读数必须是 30 厘米（深度优先），不能用平面读数。
        let model = makeBuild31Model(mode: .laser)
        model.viewSize = CGSize(width: 400, height: 800)
        let planeHit = HitCandidate(
            type: .existingPlaneGeometry, position: ArPoint(0, 0, -0.8),
            normal: ArPoint(0, 0, 1), planeId: UUID(), distance: 0.8,
            planeCenter: nil, planeExtent: nil, planeTransform: nil
        )
        for _ in 0..<4 {
            model.resolveReticle(
                depthPoint: ArPoint(0, 0, -0.3), depthZ: 0.3,
                depthNormal: ArPoint(0, 0, 1),
                geometryHits: [planeHit], estimatedHits: [],
                cameraPosition: .zero, cameraTransform: matrix_identity_float4x4,
                project: { _ in CGPoint(x: 200, y: 400) }
            )
        }
        XCTAssertEqual(model.reticle?.source, .depth)
        XCTAssertEqual(model.laserDistanceMeters ?? 0, 0.3, accuracy: 0.01)
    }

}

extension ARMeasureMathTests {
    func testStandingHeightRejectsShortSkeletonAsResult() {
        var samples = StandingHeightWindow()
        let reading = StandingHeight.Reading(meters: 1.65, floorAgreement: 0.005, ankleHeight: 0.08)
        let estimates: [Float] = [1.44, 1.46, 1.45, 1.44, 1.46]
        for i in 0..<4 {
            XCTAssertNil(samples.add(reading, vision: estimates[i], time: Double(i) / 4))
        }
        XCTAssertEqual(samples.add(reading, vision: estimates[4], time: 1), 1.65)
    }

    func testStandingHeightTakesHighestOfFiveValidFrames() {
        var samples = StandingHeightWindow()
        let heights: [Float] = [1.63, 1.67, 1.65, 1.64, 1.66]
        for (index, height) in heights.enumerated() {
            let reading = StandingHeight.Reading(meters: height, floorAgreement: 0.01, ankleHeight: 0.08)
            let result = samples.add(reading, vision: nil, time: Double(index) / 4)
            if index < 4 { XCTAssertNil(result) } else { XCTAssertEqual(result, 1.67) }
        }
    }

    func testStandingHeightWaitsUntilFiveReadingsAreWithinFourCentimeters() {
        var samples = StandingHeightWindow()
        let heights: [Float] = [1.80, 1.64, 1.65, 1.63, 1.66, 1.67]
        for (index, height) in heights.enumerated() {
            let reading = StandingHeight.Reading(meters: height, floorAgreement: 0.01, ankleHeight: 0.08)
            let result = samples.add(reading, vision: nil, time: Double(index) / 4)
            if index < 5 { XCTAssertNil(result) } else { XCTAssertEqual(result, 1.67) }
        }
    }

    func testStandingHeightSkipsBadFrameAndResetsOnSubjectChange() {
        var samples = StandingHeightWindow()
        let good = StandingHeight.Reading(meters: 1.7, floorAgreement: 0.01, ankleHeight: 0.08)
        let bad = StandingHeight.Reading(meters: 1.9, floorAgreement: 0.025, ankleHeight: 0.08)
        let box = CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.8)
        XCTAssertNil(samples.add(good, vision: nil, time: 0, box: box))
        XCTAssertNil(samples.add(bad, vision: nil, time: 0.2, box: box))
        XCTAssertEqual(samples.values, [1.7])
        XCTAssertNil(samples.add(good, vision: nil, time: 0.4, box: box.offsetBy(dx: 0.5, dy: 0)))
        XCTAssertEqual(samples.values.count, 1)
    }

    func testStandingHeightUsesGravityNotAnkleOrCameraAxis() throws {
        for degrees in [-20, 0, 15, 25] {
            let angle = Float(degrees) * .pi / 180
            let c = cos(angle), s = sin(angle)
            let gravity = SIMD3<Float>(0, -c, s)
            func camera(_ height: Float, _ distance: Float) -> SIMD3<Float> {
                let y = height - 1.1
                return SIMD3(-c * y + s * distance, 0, s * y + c * distance)
            }
            let near = Array(repeating: camera(0, 2.2), count: 12) + [camera(0.4, 2.2)]
            let far = Array(repeating: camera(0, 2.4), count: 12)
            let reading = try XCTUnwrap(StandingHeight.solve(crown: camera(1.65, 2.5), ankle: camera(0.09, 2.5),
                nearFloor: near, farFloor: far, gravity: gravity))
            XCTAssertEqual(reading.meters, 1.65, accuracy: 0.001)
            XCTAssertEqual(reading.ankleHeight, 0.09, accuracy: 0.001)
        }
    }

    func testStandingHeightRejectsMissingOrSplitFloorAndInvalidDepth() {
        let floor = Array(repeating: SIMD3<Float>(1, 0, 2.1), count: 12)
        let step = Array(repeating: SIMD3<Float>(0.86, 0, 2.2), count: 12)
        func measure(_ far: [SIMD3<Float>], _ depth: Float = 2.4) -> StandingHeight.Reading? {
            StandingHeight.solve(crown: SIMD3(-0.65, 0, depth), ankle: SIMD3(0.92, 0, 2.4),
                                 nearFloor: floor, farFloor: far, gravity: SIMD3(0, -1, 0))
        }
        XCTAssertNotNil(measure(floor))
        XCTAssertNil(measure([])); XCTAssertNil(measure(step))
        XCTAssertNil(measure(floor, .nan)); XCTAssertNil(measure(floor, 5))
    }

    func testStandingHeightRestartsAfterGap() {
        var samples = StandingHeightWindow()
        let reading = StandingHeight.Reading(meters: 1.45, floorAgreement: 0.01, ankleHeight: 0.08)
        for i in 0..<4 { XCTAssertNil(samples.add(reading, vision: 1.46, time: Double(i) / 4)) }
        XCTAssertNil(samples.add(reading, vision: 1.46, time: 3))
        XCTAssertEqual(samples.values.count, 1)
        for i in 1...3 { XCTAssertNil(samples.add(reading, vision: 1.46, time: 3 + Double(i) / 4)) }
        XCTAssertEqual(samples.add(reading, vision: 1.46, time: 4), 1.45)
        samples.expire(at: 6)
        XCTAssertTrue(samples.values.isEmpty)
    }

    func testStandingHeightEdgeIgnoresNoiseAndMapsPortrait() throws {
        let edge = try XCTUnwrap(StandingHeight.edge(width: 100, height: 200,
            around: CGPoint(x: 0.5, y: 0.89), radius: 0.08, top: true) { x, y in
            (y == 12 || (20...40).contains(y)) && (47...53).contains(x)
        })
        XCTAssertEqual(edge.y, 0.8975, accuracy: 0.0001)
        let pixel = BodyGeometry.pixel(edge, size: CGSize(width: 200, height: 100))
        XCTAssertEqual(pixel.x, 20.5, accuracy: 0.001)
        XCTAssertEqual(pixel.y, 49.5, accuracy: 0.001)
    }

    func testHeightOnlyLocksStableMeasuredSamples() {
        var samples = HeightSamples()
        for i in 0..<6 {
            XCTAssertNil(samples.add(1.8, measured: false, time: Double(i)))
        }
        for i in 6..<10 { XCTAssertNil(samples.add(1.8, measured: true, time: Double(i))) }
        XCTAssertEqual(samples.add(1.8, measured: true, time: 10), 1.8)
        XCTAssertNil(samples.add(1.65, measured: true, time: 11))
        XCTAssertNil(samples.add(1.65, measured: true, time: 14))
    }
}

extension ARMeasureMathTests {
    func testLostDepthKeepsAimAndStartWithoutPlacingStaleEnd() {
        let model = makeBuild31Model()
        model.viewSize = CGSize(width: 400, height: 800)
        let start = ArPoint(0, 0, -1)
        placePoints(model, [start])
        model.clearReticle()
        XCTAssertNil(model.reticle)
        XCTAssertEqual(model.aimScreenPoint, CGPoint(x: 200, y: 400))
        model.dragOffset = CGSize(width: 25, height: -30)
        XCTAssertEqual(model.aimScreenPoint, CGPoint(x: 225, y: 370))
        model.handleReticleDragEnded(at: model.dragOffset)
        XCTAssertEqual(model.pendingPoint, start)
        XCTAssertTrue(model.segments.isEmpty)
        placePoints(model, [ArPoint(0.3, 0, -1)])
        XCTAssertEqual(model.segments.count, 1)
    }

    func testStartBearingUsesScreenCoordinates() {
        XCTAssertEqual(startBearing(x: 1, y: 0), 0, accuracy: 0.001)
        XCTAssertEqual(startBearing(x: 0, y: 1), -Double.pi / 2, accuracy: 0.001)
        XCTAssertEqual(startBearing(x: 0, y: -1), Double.pi / 2, accuracy: 0.001)
    }
}

extension ARMeasureMathTests {
    func testNearestRayWinsAndFirstFrameCanBePlaced() {
        let model = makeBuild31Model()
        model.viewSize = CGSize(width: 400, height: 800)
        model.setDepthSupported(true)
        func hit(_ type: HitType, _ z: Float) -> HitCandidate {
            HitCandidate(type: type, position: ArPoint(0, 0, -z),
                normal: ArPoint(0, 0, 1), planeId: nil, distance: z,
                planeCenter: nil, planeExtent: nil, planeTransform: nil)
        }
        func sample(_ depth: Float?, _ estimated: [HitCandidate]) {
            model.resolveReticle(depthPoint: depth.map { ArPoint(0,0,-$0) }, depthZ: depth,
                depthNormal: nil, geometryHits: [hit(.existingPlaneGeometry, 2)], estimatedHits: estimated,
                cameraPosition: .zero, cameraTransform: matrix_identity_float4x4,
                project: { _ in CGPoint(x: 200, y: 400) })
        }
        sample(nil, [hit(.estimatedPlane, 1)])
        XCTAssertEqual(model.reticle?.source, .estimatedPlane)
        model.placePoint()
        XCTAssertEqual(model.pendingPoint, ArPoint(0,0,-1))
        sample(0.7, [hit(.estimatedPlane, 1)])
        XCTAssertEqual(model.reticle?.source, .depth)
        sample(3, [hit(.estimatedPlane, 4)])
        XCTAssertEqual(model.reticle?.source, .plane)
    }

    func testProjectedDiscScalesWithDepth() {
        func diameter(_ z: Float) -> CGFloat {
            projectedDisc(at: ArPoint(0,0,-z), normal: ArPoint(0,0,1),
                          camera: .zero, cameraTransform: matrix_identity_float4x4) { p in
                CGPoint(x: CGFloat(-500 * p.x / p.z), y: 0)
            }.diameter
        }
        XCTAssertEqual(diameter(1), 60, accuracy: 0.01)
        XCTAssertEqual(diameter(2), 30, accuracy: 0.01)
        XCTAssertEqual(diameter(0.1), 128)
        XCTAssertEqual(diameter(10), 28)
    }

    func testObjectOcclusionKeepsFrontAndContactEdges() {
        XCTAssertFalse(SegmentLineOverlay.isOccluded(depth: 0.8, by: 1))
        XCTAssertFalse(SegmentLineOverlay.isOccluded(depth: 1.02, by: 1))
        XCTAssertTrue(SegmentLineOverlay.isOccluded(depth: 1.12, by: 1))
        XCTAssertFalse(SegmentLineOverlay.isOccluded(depth: 2, by: nil))
        XCTAssertFalse(SegmentLineOverlay.isOccluded(depth: 2, by: .nan))
        XCTAssertFalse(SegmentLineOverlay.isOccluded(depth: 2, by: 0))
    }

    func testObjectOcclusionOnlyMasksDashesBehindForeground() {
        var line = SegmentLineOverlay(id: "edge", from: .zero, to: CGPoint(x: 60, y: 0))
        line.maskDashes(startInverseZ: 0.5, endInverseZ: 0.5) { point in
            (20...40).contains(point.x) ? 1 : 3
        }
        var starts: [CGFloat] = []
        line.forEachDash { a, _, _ in starts.append(a.x) }
        XCTAssertEqual(starts, [0, 12, 48])
        line.maskDashes(startInverseZ: 0.5, endInverseZ: 0.5) { _ in nil }
        XCTAssertTrue(line.hiddenDashes.isEmpty)
    }

    func testObjectOcclusionInterpolatesInverseDepthRatherThanDistance() {
        var line = SegmentLineOverlay(id: "edge", from: .zero, to: CGPoint(x: 60, y: 0))
        // 1 m → 4 m：屏幕中点深度 1.6 m，而非 2.5 m。
        line.maskDashes(startInverseZ: 1, endInverseZ: 0.25) { _ in 2 }
        XCTAssertEqual(Array(line.hiddenDashes), [4])
        line.maskDashes(startInverseZ: 0.25, endInverseZ: 1) { _ in 2 }
        XCTAssertEqual(Array(line.hiddenDashes), [0, 1])
    }

    func testDashTaperReversesWithCameraDepth() {
        func widths(_ a: CGFloat, _ b: CGFloat) -> [CGFloat] {
            let line = SegmentLineOverlay(id: "test", from: .zero, to: CGPoint(x: 200, y: 0),
                                          startScale: a, endScale: b)
            var values = [CGFloat]()
            line.forEachDash { _, _, width in values.append(width) }
            return values
        }
        let near = SegmentLineOverlay.scale(2)
        let far = SegmentLineOverlay.scale(0.5)
        let forward = widths(near, far), reverse = widths(far, near)
        XCTAssertGreaterThan(forward.first ?? 0, forward.last ?? 0)
        XCTAssertLessThan(reverse.first ?? 0, reverse.last ?? 0)
        XCTAssertEqual(Set(widths(near, near)).count, 1)
    }
}

extension ARMeasureMathTests {
    func testWhiteDotsStayOnVisibleSegmentTips() {
        let tip = CGPoint(x: 300, y: 200)
        func visible(_ z: Float, _ pixel: CGPoint, _ other: CGPoint = .zero) -> Bool {
            visibleSegmentTip(ArPoint(0,0,z), cameraTransform: matrix_identity_float4x4,
                              tip: tip, otherTip: other, bounds: CGRect(x: 0, y: 0, width: 400, height: 800),
                              project: { _ in pixel })
        }
        XCTAssertTrue(visible(-1, tip))
        XCTAssertFalse(visible(1, tip))
        XCTAssertFalse(visible(-0.01, tip))
        XCTAssertFalse(visible(-1, CGPoint(x: 401, y: 200)))
        XCTAssertFalse(visible(-1, CGPoint(x: 240, y: 200)))
        XCTAssertFalse(visible(-1, tip, tip))
    }
}

extension ARMeasureMathTests {
    func testBodyPortraitProjection() {
        let size = CGSize(width: 640, height: 480)
        let a = BodyGeometry.pixel(CGPoint(x: 0.25, y: 0.75), size: size)
        XCTAssertEqual(a, CGPoint(x: 160, y: 360))
        let b = BodyGeometry.pixel(CGPoint(x: 0.75, y: 0.75), size: size)
        let k = simd_float3x3(columns: (SIMD3(600,0,0), SIMD3(0,600,0), SIMD3(320,240,1)))
        XCTAssertEqual(simd_distance(BodyGeometry.position(a, z: 2, k: k),
                                     BodyGeometry.position(b, z: 2, k: k)), 0.8, accuracy: 0.001)
    }

    func testArmDirectionAndBodyDepth() {
        let arm = [0.4, 0.3, 0.2, 0.1].map { CGPoint(x: $0, y: 0.5) }
        XCTAssertTrue(BodyGeometry.extended(arm))
        XCTAssertTrue(BodyGeometry.extended(Array(arm.reversed())))
        XCTAssertFalse(BodyGeometry.extended(arm + [arm[1]]))
        XCTAssertFalse(BodyGeometry.extended(arm + [CGPoint(x: 0.05, y: 0.2)]))
        XCTAssertNil(BodyGeometry.depth([3,3,3,3,3,2,2], near: 2))
        XCTAssertNil(BodyGeometry.depth([2,2,2,.nan,0], near: nil))
        XCTAssertEqual(BodyGeometry.depth([2,2,2,2,2,4,4], near: 2), 2)
    }

    func testObjectBaseDimensionsIgnoresWorldRotation() throws {
        // 60cm × 80cm rectangle rotated 25° in XZ: old AABB inflated 60cm to ~88cm.
        let angle: Float = 25 * .pi / 180
        let c = cos(angle), s = sin(angle)
        func rot(_ x: Float, _ z: Float, _ y: Float) -> ArPoint {
            ArPoint(x * c - z * s, y, x * s + z * c)
        }
        let corners = [
            rot(0, 0, 0.002),
            rot(0.80, 0, -0.002),
            rot(0.80, 0.60, 0.001),
            rot(0, 0.60, -0.001),
        ]
        let base = objectBasePolygon(corners)
        XCTAssertEqual(base.count, 4)
        for p in base { XCTAssertEqual(p.y, 0, accuracy: 0.0001) }

        let dims = try XCTUnwrap(objectBaseDimensions(base))
        XCTAssertEqual(dims.length, 0.80, accuracy: 0.001)
        XCTAssertEqual(dims.width, 0.60, accuracy: 0.001)
        XCTAssertTrue(objectQuadPairAIsLength(base))

        let rotatedFirst = [base[1], base[2], base[3], base[0]]
        XCTAssertFalse(objectQuadPairAIsLength(rotatedFirst))
    }

    func testObjectPrismMeshMatchesBaseCornersAndHeightEstimate() throws {
        let base = objectBasePolygon([
            ArPoint(0, 0.1, 0),
            ArPoint(0.5, 0.1, 0.2),
            ArPoint(0.3, 0.1, 0.7),
            ArPoint(-0.2, 0.1, 0.5),
        ])
        let origin = objectBaseCenter(base)
        let mesh = objectPrismMeshData(baseCorners: base, origin: origin)
        XCTAssertEqual(mesh.vertices.count, 8)
        XCTAssertEqual(mesh.indices.count, 36) // 4 sides (24) + bottom (6) + top (6)
        XCTAssertTrue(mesh.indices.allSatisfy { Int($0) < mesh.vertices.count })
        for i in 0..<4 {
            let worldBottom = origin + mesh.vertices[i]
            XCTAssertEqual(worldBottom.x, base[i].x, accuracy: 1e-5)
            XCTAssertEqual(worldBottom.y, base[i].y, accuracy: 1e-5)
            XCTAssertEqual(worldBottom.z, base[i].z, accuracy: 1e-5)
            XCTAssertEqual(mesh.vertices[i + 4].y, 1, accuracy: 1e-5)
        }

        // Camera 2m away at y=1.0 looking upward at 14° toward box top at center.
        let cameraPos = ArPoint(origin.x, 1.0, origin.z + 2.0)
        let cameraDir = ArPoint(0, 0.25, -1).normalized
        let h = objectHeightEstimate(cameraPosition: cameraPos, cameraDirection: cameraDir, baseCenter: origin)
        XCTAssertEqual(h, 1.4, accuracy: 0.001)
    }

    func testResolveLengthSurfaceHitPrefersCloserDepth() throws {
        let hit = HitCandidate(
            type: .existingPlaneGeometry,
            position: ArPoint(0, 0, -1.2),
            normal: ArPoint(0, 0, 1),
            planeId: UUID(),
            distance: 1.2,
            planeCenter: nil, planeExtent: nil, planeTransform: nil
        )
        let resolved = try XCTUnwrap(resolveLengthSurfaceHit(
            target: CGPoint(x: 200, y: 400),
            depthPoint: ArPoint(0, 0, -0.8),
            depthNormal: ArPoint(0, 0, 1),
            geometryHits: [hit],
            estimatedHits: [],
            cameraPosition: .zero,
            project: { _ in CGPoint(x: 200, y: 400) }
        ))
        XCTAssertEqual(resolved.source, .depth)
        XCTAssertEqual(resolved.position.z, -0.8, accuracy: 1e-5)
    }
    func testLaserReadoutSmoothingAndReset() {
        var smoother = LaserReadoutSmoother()
        XCTAssertEqual(smoother.update(2, at: 1), 2)
        XCTAssertEqual(smoother.update(2.01, at: 1.05), 2)
        let next = smoother.update(2.04, at: 1.15)!
        XCTAssertGreaterThan(next, 2)
        XCTAssertLessThan(next, 2.04)
        XCTAssertEqual(smoother.update(3, at: 1.3), 3)
        XCTAssertNil(smoother.update(.nan, at: 1.5))
        XCTAssertEqual(smoother.update(1, at: 1.6), 1)
    }

    func testLocalAccessWindowAndVerifiedMembership() {
        let first = Date(timeIntervalSince1970: 1_700_000_000)
        let end = first.addingTimeInterval(RulerAccessPolicy.freeWindow)
        XCTAssertFalse(RulerAccessPolicy.requiresSubscription(firstSeen: first, now: end.addingTimeInterval(-1), isMember: false))
        XCTAssertTrue(RulerAccessPolicy.requiresSubscription(firstSeen: first, now: end, isMember: false))
        XCTAssertFalse(RulerAccessPolicy.requiresSubscription(firstSeen: first, now: end.addingTimeInterval(100), isMember: true))
        XCTAssertFalse(RulerAccessPolicy.requiresSubscription(firstSeen: nil, now: end, isMember: false))
        XCTAssertFalse(RulerAccessPolicy.requiresSubscription(firstSeen: end, now: first, isMember: false))
    }
}

extension ARMeasureMathTests {
    func testObliqueFloorWithMissingCenterAndForegroundCorner() {
        var floor = FloorSupport()
        for y in -6...6 {
            for x in -6...6 where x != 0 || y != 0 {
                let z: Float = 1.2 / (0.45 + Float(y) / 200)
                floor.add(dx: x, dy: y, depth: z + 0.005, expected: z, trusted: true)
            }
        }
        XCTAssertTrue(floor.verified)
        floor.add(dx: 0, dy: 0, depth: 1.4, expected: 2.67, trusted: false)
        XCTAssertFalse(floor.verified)
    }

    func testFloorRejectsOneSidedSupport() {
        var floor = FloorSupport()
        for y in -6...6 {
            for x in 0...6 {
                floor.add(dx: x, dy: y, depth: 2.5, expected: 2.5, trusted: true)
            }
        }
        XCTAssertFalse(floor.verified)
    }
}

extension ARMeasureMathTests {
    func testWallSupportNearFrameAndCorner() {
        var wall = FloorSupport()
        for j in -3...3 {
            for i in -3...3 {
                wall.add(dx: i, dy: j, depth: 2.49, expected: 2.5, trusted: true)
            }
        }
        wall.add(dx: 5, dy: 0, depth: 2.3, expected: 2.5, trusted: true)
        XCTAssertTrue(wall.compactVerified)
        XCTAssertFalse(wall.verified)
        wall.add(dx: 1, dy: 0, depth: 1.3, expected: 2.5, trusted: false)
        XCTAssertFalse(wall.compactVerified)
    }

    func testPlaneIntersectionForwardDepth() {
        let ray = SIMD3<Float>(0.5, 0.25, -1)
        XCTAssertEqual(surfaceDepth(normal: SIMD3(1,0,0), offset: 1.5, ray: ray), Float(3))
        XCTAssertEqual(surfaceDepth(normal: SIMD3(0,1,0), offset: 0.5, ray: ray), Float(2))
        XCTAssertEqual(surfaceDepth(normal: SIMD3(1,0,1), offset: -1.25, ray: ray), Float(2.5))
        XCTAssertNil(surfaceDepth(normal: SIMD3(0,1,0), offset: -1, ray: ray))
    }
}

extension ARMeasureMathTests {
    private func motionModel() -> ARMeasureModel {
        let model = makeBuild31Model()
        model.viewSize = CGSize(width: 400, height: 800)
        model.setDepthSupported(true)
        return model
    }

    private func aimFrame(_ model: ARMeasureModel, at time: TimeInterval,
                          evidence: RulerEvidence = .plain, offset: CGFloat = 0,
                          floor: HitCandidate? = nil) {
        let point: ArPoint? = evidence == .plain ? ArPoint(0, 0, -1) : nil
        model.resolveReticle(depthPoint: point, depthZ: point == nil ? nil : 1,
                              depthNormal: nil, geometryHits: floor.map { [$0] } ?? [], estimatedHits: [],
                              cameraPosition: .zero, cameraTransform: matrix_identity_float4x4,
                              frameTime: time, evidence: evidence,
                              project: { _ in CGPoint(x: 200 + offset, y: 400) })
    }

    func testFastPanOnSupportedFloorDrawsBeforeConfirmationAndRecovers() {
        let model = motionModel()
        let id = UUID()
        var track = RulerSurfaceTrack()
        let end = ProcessInfo.processInfo.systemUptime
        for i in 0...15 {
            let t = end - Double(15 - i) / 60
            let depth = Float(2) + Float(min(i, 10)) * 0.08
            let floor = HitCandidate(type: .existingPlaneGeometry, position: ArPoint(0, 0, -depth),
                                     normal: ArPoint(0, 0.8, 0.6), planeId: id, distance: depth,
                                     planeCenter: nil, planeExtent: nil, planeTransform: nil)
            aimFrame(model, at: t, evidence: track.observe(floor, time: t), floor: floor)
            XCTAssertNotNil(model.lengthDisc)
            if i <= 11 { XCTAssertNil(model.reticle) }
            if i < 15 {
                XCTAssertTrue(model.previewOnly)
                model.placePoint()
                XCTAssertNil(model.pendingPoint)
            }
        }
        XCTAssertFalse(model.previewOnly)
        model.placePoint()
        XCTAssertEqual(model.pendingPoint?.z ?? 0, -2.8, accuracy: 0.001)
    }

    func testShortMissAndOffRayPreviewNeverRefreshOrPlaceOldPoint() {
        let model = motionModel()
        let t = ProcessInfo.processInfo.systemUptime - 0.05
        aimFrame(model, at: t)
        let disc = model.lengthDisc
        XCTAssertNotNil(disc)
        aimFrame(model, at: t + 0.016, offset: 8)
        XCTAssertNil(model.reticle)
        XCTAssertTrue(model.previewOnly)
        XCTAssertEqual(model.lengthDisc, disc)
        model.placePoint()
        XCTAssertNil(model.pendingPoint)
        aimFrame(model, at: t + 0.04, evidence: .ambiguous)
        XCTAssertTrue(model.previewOnly)
        model.dragOffset = CGSize(width: 32, height: -12)
        XCTAssertEqual(model.aimScreenPoint, CGPoint(x: 232, y: 388))
        model.handleReticleDragEnded(at: model.dragOffset)
        XCTAssertNil(model.pendingPoint)
        aimFrame(model, at: t + 0.11, evidence: .ambiguous)
        XCTAssertNil(model.lengthDisc)
        XCTAssertNil(model.reticle)
    }

    func testTrackingLossDropsDiscAndRequiresNewMeasurementAfterRecovery() {
        let model = motionModel()
        let t = ProcessInfo.processInfo.systemUptime - 0.06
        aimFrame(model, at: t)
        model.suspendLengthTracking()
        XCTAssertNil(model.lengthDisc)
        aimFrame(model, at: t + 0.01)
        XCTAssertNil(model.reticle)
        XCTAssertNil(model.lengthDisc)
        XCTAssertTrue(model.syncLengthPoses([:], time: t + 0.02))
        aimFrame(model, at: t + 0.03, evidence: .ambiguous)
        model.placePoint()
        XCTAssertNil(model.pendingPoint)
        aimFrame(model, at: t + 0.05)
        XCTAssertFalse(model.previewOnly)
        model.placePoint()
        XCTAssertEqual(model.pendingPoint, ArPoint(0, 0, -1))
    }

    func testForegroundCornerCancelsPreviewWithoutMovingStartOrChoosingFloor() {
        let model = motionModel()
        let t = ProcessInfo.processInfo.systemUptime - 0.055
        aimFrame(model, at: t)
        model.placePoint()
        let root = model.lengthPins.pending
        XCTAssertNotNil(root)
        let floor = HitCandidate(type: .existingPlaneGeometry, position: ArPoint(0, 0, -2.5),
                                 normal: ArPoint(0, 0.8, 0.6), planeId: UUID(), distance: 2.5,
                                 planeCenter: nil, planeExtent: nil, planeTransform: nil)
        aimFrame(model, at: t + 0.01, evidence: .previewSurface, floor: floor)
        XCTAssertTrue(model.previewOnly)
        var support = FloorSupport()
        for y in -6...6 {
            for x in -6...6 {
                let z: Float = 1.2 / (0.48 + Float(y) / 200)
                support.add(dx: x, dy: y, depth: z, expected: z, trusted: true)
            }
        }
        XCTAssertTrue(support.verified)
        support.add(dx: 1, dy: 0, depth: 1.1, expected: 2.5, trusted: false)
        XCTAssertFalse(support.verified)
        XCTAssertTrue(support.hasConflict)
        aimFrame(model, at: t + 0.02, evidence: support.hasConflict ? .conflict : .edge, floor: floor)
        XCTAssertNil(model.lengthDisc)
        XCTAssertNil(model.reticle)
        model.placePoint()
        XCTAssertFalse(RulerEvidence.missingCenter(near: 2.4, far: 2.5).permits(2.5))
        XCTAssertEqual(model.lengthPins.pending, root)
        XCTAssertEqual(model.pendingPoint, ArPoint(0, 0, -1))
        XCTAssertTrue(model.segments.isEmpty)
    }

    func testDiscSmoothingUsesShortestEllipseRotation() {
        let previous = RulerDisc(diameter: 32, ratio: 0.4, rotation: 0.01)
        let next = RulerDisc(diameter: 96, ratio: 0.9, rotation: .pi - 0.01)
        let blended = next.blended(from: previous, elapsed: 1.0 / 60)
        XCTAssertLessThan(abs(blended.rotation), 0.01)
        XCTAssertGreaterThan(blended.diameter, 32)
        XCTAssertLessThan(blended.diameter, 96)
    }
}

extension ARMeasureMathTests {
    private func counterPixel(display: CGAffineTransform = .identity,
                              read: (Int, Int) -> (Float, Bool)) -> RulerEdgePixel? {
        foregroundEdgePixel(aim: CGPoint(x: 200, y: 200), viewport: CGSize(width: 400, height: 400),
                            display: display, width: 100, height: 100, read: read)
    }

    func testCounterCornerBesideGapSelectsRealNearPixelInPortrait() throws {
        // A portrait preview rotates the native depth buffer. The aim sees a gap,
        // the front corner is on one side and the cabinet / floor is behind it.
        let rotated = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1, ty: 0)
        let edge = try XCTUnwrap(counterPixel(display: rotated) { x, y in
            if x == 50 && y == 50 { return (.nan, false) }
            if x <= 48 && y <= 49 { return (1.21, true) }
            return (2.5, true)
        })
        XCTAssertEqual(edge.x, 48)
        XCTAssertEqual(edge.y, 49)
        XCTAssertEqual(edge.screen.x, 204, accuracy: 0.001)
        XCTAssertEqual(edge.screen.y, 192, accuracy: 0.001)
        XCTAssertEqual(edge.depth, 1.21, accuracy: 0.001)
    }

    func testCounterEdgeRejectsGlintsStreaksFlatHolesAndDistantEdges() {
        XCTAssertNil(counterPixel { x, y in x == 50 && y == 50 ? (1, true) : (2.5, true) })
        XCTAssertNil(counterPixel { x, _ in x == 49 ? (1, true) : (2.5, true) })
        XCTAssertNil(counterPixel { x, y in x == 50 && y == 50 ? (.nan, false) : (2.5, true) })
        XCTAssertNil(counterPixel { x, _ in x <= 46 ? (1, true) : (2.5, true) })
        XCTAssertNil(counterPixel { x, _ in x <= 48 ? (1, false) : (2.5, true) })
        XCTAssertNil(counterPixel { x, y in
            if x == 50 && y == 50 { return (0.75, false) }
            return x <= 48 ? (1.5, true) : (2.5, true)
        })
    }

    func testEdgeSearchNeverDisplacesUsableCenterOrVerifyingSurface() {
        for evidence in [RulerEvidence.plain, .edge, .previewSurface,
                         .missingCenter(near: 1.49, far: 1.51)] {
            XCTAssertFalse(evidence.needsEdgeSearch(rayDepth: 1.5))
        }
        XCTAssertTrue(RulerEvidence.missingCenter(near: 1.25, far: 2.6).needsEdgeSearch(rayDepth: 2.6))
        XCTAssertTrue(RulerEvidence.ambiguous.needsEdgeSearch(rayDepth: nil))
    }

    private func aimCounter(_ model: ARMeasureModel, time: TimeInterval, distance: Float = 2.5,
                            screenX: CGFloat = 192, projectedX: CGFloat = 192) {
        let hit = HitCandidate(type: .existingPlaneGeometry, position: ArPoint(0, 0, -distance),
                               normal: ArPoint(0, 1, 0), planeId: UUID(), distance: distance,
                               planeCenter: nil, planeExtent: nil, planeTransform: nil)
        model.resolveReticle(depthPoint: ArPoint(-0.02, 0, -1.2), depthZ: 1.2, depthNormal: nil,
                              geometryHits: [hit], estimatedHits: [], cameraPosition: .zero,
                              cameraTransform: matrix_identity_float4x4, frameTime: time,
                              evidence: .foregroundEdge(screen: CGPoint(x: screenX, y: 400)),
                              project: { _ in CGPoint(x: projectedX, y: 400) })
    }

    func testCounterPlacesOnlyStableVisibleEdgeNotCenterOrFloor() {
        let model = motionModel()
        let t = ProcessInfo.processInfo.systemUptime
        for i in 0..<4 {
            aimCounter(model, time: t - Double(3-i) / 60)
            XCTAssertEqual(model.reticle?.source, .foregroundEdge)
            XCTAssertEqual(model.reticle?.screenPoint, CGPoint(x: 192, y: 400))
            if i < 3 {
                XCTAssertTrue(model.previewOnly)
                model.placePoint()
                XCTAssertNil(model.pendingPoint)
            }
        }
        XCTAssertFalse(model.previewOnly)
        model.handleReticleDragEnded(at: .zero)
        XCTAssertEqual(model.pendingPoint, ArPoint(-0.02, 0, -1.2))
    }

    func testCounterBlocksNearerHitOffRayAndExpiredMeasurements() {
        let model = motionModel()
        let t = ProcessInfo.processInfo.systemUptime
        for i in 0..<4 { aimCounter(model, time: t - 0.4 + Double(i) / 60) }
        model.placePoint()
        XCTAssertNil(model.pendingPoint)
        aimCounter(model, time: t - 0.04, distance: 0.85)
        XCTAssertNil(model.reticle)
        aimCounter(model, time: t - 0.02, projectedX: 196)
        XCTAssertNil(model.reticle)
        aimCounter(model, time: t, screenX: 187, projectedX: 187)
        XCTAssertNil(model.reticle)
        model.placePoint()
        XCTAssertNil(model.pendingPoint)
    }
}

extension ARMeasureMathTests {
    func testEdgeLockRanksReprojectedCornerBeforeNearestScreenPixel() throws {
        let aim = CGPoint(x: 200, y: 200)
        func sample(_ hint: RulerEdgeHint?) -> RulerEdgePixel? {
            foregroundEdgePixel(aim: aim, viewport: CGSize(width: 400, height: 400),
                                display: .identity, width: 100, height: 100, hint: hint) { x, _ in
                x <= 49 ? (1.2, true) : (2.5, true)
            }
        }
        XCTAssertEqual(sample(nil)?.x, 49)
        let hint = RulerEdgeHint(screen: CGPoint(x: 192, y: 200), depth: 1.2)
        let corner = try XCTUnwrap(sample(hint))
        XCTAssertEqual(corner.x, 48)
        XCTAssertEqual(corner.y, 50)
        XCTAssertTrue(corner.preferred(over: 2.5, aim: aim, hint: nil))
        XCTAssertTrue(corner.preferred(over: 1.2, aim: aim, hint: hint))
        XCTAssertFalse(corner.preferred(over: 0.7, aim: aim, hint: hint))
        XCTAssertFalse(corner.preferred(over: 1.2, aim: aim, hint: nil))
        XCTAssertEqual(sample(RulerEdgeHint(screen: hint.screen, depth: 2.5))?.x, 49)
    }

    private func lockFrame(_ model: ARMeasureModel, _ t: TimeInterval, x: Float = -0.008, z: Float = 1.2,
                           cameraShift: CGFloat = 0, kind: RulerEvidence? = nil) {
        let point = ArPoint(x, 0, -z)
        func project(_ p: ArPoint) -> CGPoint {
            CGPoint(x: 200 + CGFloat(p.x) * 1000 + cameraShift, y: 400)
        }
        let evidence = kind ?? .foregroundEdge(screen: project(point))
        let missing = evidence == .ambiguous || evidence == .conflict
        model.resolveReticle(depthPoint: missing ? nil : point, depthZ: missing ? nil : z, depthNormal: nil,
                              geometryHits: [], estimatedHits: [], cameraPosition: .zero,
                              cameraTransform: matrix_identity_float4x4, frameTime: t,
                              evidence: evidence, project: project)
    }

    func testEdgeAlternatingWithBackgroundKeepsOnePlaceableForeground() {
        let model = motionModel()
        let t = ProcessInfo.processInfo.systemUptime
        for i in 0..<7 {
            let time = t - Double(6-i) / 90
            if i.isMultiple(of: 2) {
                lockFrame(model, time, z: i == 0 ? 1.2 : 1.208)
            } else {
                lockFrame(model, time, x: 0, z: 2.5, kind: .plain)
            }
            XCTAssertEqual(model.reticle?.source, .foregroundEdge)
            XCTAssertEqual(model.reticle?.position, ArPoint(-0.008, 0, -1.2))
            if i < 6 { XCTAssertTrue(model.previewOnly) }
        }
        XCTAssertFalse(model.previewOnly)
        model.placePoint()
        XCTAssertEqual(model.pendingPoint, ArPoint(-0.008, 0, -1.2))
    }

    func testEdgeLockDampsAdjacentPixelsAndFollowsCamera() throws {
        let model = motionModel()
        let t = ProcessInfo.processInfo.systemUptime
        for i in 0..<8 {
            let x: Float = i.isMultiple(of: 2) ? -0.009 : -0.004
            lockFrame(model, t - Double(8-i) / 120, x: x)
            if i > 0 {
                let reticle = try XCTUnwrap(model.reticle)
                XCTAssertEqual(reticle.screenPoint.x, 193.5, accuracy: 0.01)
                XCTAssertEqual(reticle.position.x, -0.0065, accuracy: 0.0001)
            }
        }
        XCTAssertFalse(model.previewOnly)
        lockFrame(model, t, x: -0.0065, cameraShift: 5)
        XCTAssertEqual(model.reticle?.screenPoint.x ?? 0, 198.5, accuracy: 0.01)
        XCTAssertFalse(model.previewOnly)
        model.placePoint()
        XCTAssertEqual(model.pendingPoint?.x ?? 0, -0.0065, accuracy: 0.0001)
    }

    func testEdgeMissCannotBuildConfidenceOrRefreshDeadline() {
        let model = motionModel()
        let t = ProcessInfo.processInfo.systemUptime - 0.15
        lockFrame(model, t)
        for i in 1...5 {
            lockFrame(model, t + Double(i) / 60, kind: .ambiguous)
            XCTAssertTrue(model.previewOnly)
            model.placePoint()
            XCTAssertNil(model.pendingPoint)
        }
        lockFrame(model, t + 0.11, kind: .ambiguous)
        XCTAssertNil(model.reticle)
        XCTAssertNil(model.lengthDisc)
    }

    func testEdgeLockReleasesForCloserObjectConflictTrackingLossAndPan() {
        let model = motionModel()
        let t = ProcessInfo.processInfo.systemUptime - 0.1
        lockFrame(model, t)
        lockFrame(model, t + 0.01, x: 0, z: 0.65, kind: .plain)
        XCTAssertEqual(model.reticle?.position.z, -0.65)
        lockFrame(model, t + 0.02)
        lockFrame(model, t + 0.03, kind: .conflict)
        XCTAssertNil(model.reticle)
        lockFrame(model, t + 0.04)
        model.suspendLengthTracking()
        XCTAssertNil(model.reticle)
        XCTAssertTrue(model.syncLengthPoses([:], time: t + 0.05))
        lockFrame(model, t + 0.06)
        lockFrame(model, t + 0.07, cameraShift: 2, kind: .ambiguous)
        XCTAssertNotNil(model.reticle)
        // Cumulative camera motion is relative to the last measured frame.
        lockFrame(model, t + 0.08, cameraShift: 4, kind: .ambiguous)
        XCTAssertNil(model.reticle)
    }

    func testDirectCenterOnSameCornerDoesNotRestartStability() {
        let model = motionModel()
        let t = ProcessInfo.processInfo.systemUptime
        for i in 0..<4 {
            if i.isMultiple(of: 2) {
                lockFrame(model, t - Double(3-i) / 60, x: -0.002)
            } else {
                lockFrame(model, t - Double(3-i) / 60, x: 0, kind: .edge)
            }
        }
        XCTAssertEqual(model.reticle?.source, .foregroundEdge)
        XCTAssertFalse(model.previewOnly)
        model.placePoint()
        XCTAssertEqual(model.pendingPoint, ArPoint(-0.002, 0, -1.2))
    }
}

extension ARMeasureMathTests {
    func testAlternatingLeftRightCornerDoesNotOscillateOrCommitChallenger() {
        let model = motionModel()
        let t = ProcessInfo.processInfo.systemUptime
        for i in 0...60 {
            let left = i.isMultiple(of: 2)
            lockFrame(model, t - Double(60-i) / 60, x: left ? -0.008 : 0.008)
            XCTAssertEqual(model.reticle?.screenPoint.x ?? 0, 192, accuracy: 0.01)
            XCTAssertEqual(model.reticle?.position, ArPoint(-0.008, 0, -1.2))
            if !left {
                XCTAssertTrue(model.previewOnly)
                model.placePoint()
                XCTAssertNil(model.pendingPoint)
            } else if i >= 6 {
                XCTAssertFalse(model.previewOnly)
            }
        }
        model.placePoint()
        XCTAssertEqual(model.pendingPoint, ArPoint(-0.008, 0, -1.2))
    }

    func testPersistentCornerSwitchNeedsAgreementAndFreshPlacementSamples() {
        let model = motionModel()
        let t = ProcessInfo.processInfo.systemUptime
        for i in 0...9 {
            lockFrame(model, t - Double(9-i) / 60, x: i < 4 ? -0.008 : 0.008)
            let expected: CGFloat = i < 6 ? 192 : 208
            XCTAssertEqual(model.reticle?.screenPoint.x ?? 0, expected, accuracy: 0.01)
            if (4...8).contains(i) {
                model.placePoint()
                XCTAssertNil(model.pendingPoint)
            }
        }
        model.placePoint()
        XCTAssertEqual(model.pendingPoint, ArPoint(0.008, 0, -1.2))
    }

    func testEdgeSwitchCannotSurviveOcclusionOrTrackingLoss() {
        let model = motionModel()
        let t = ProcessInfo.processInfo.systemUptime - 0.09
        lockFrame(model, t)
        lockFrame(model, t + 0.01, x: 0.008)
        lockFrame(model, t + 0.02, x: 0.008, z: 0.8)
        XCTAssertEqual(model.reticle?.position, ArPoint(0.008, 0, -0.8))
        lockFrame(model, t + 0.03, x: -0.008, z: 0.8)
        model.suspendLengthTracking()
        XCTAssertNil(model.reticle)
        XCTAssertNil(model.lengthDisc)
        XCTAssertTrue(model.syncLengthPoses([:], time: t + 0.04))
        lockFrame(model, t + 0.05, x: -0.008, z: 0.8)
        XCTAssertTrue(model.previewOnly)
        model.placePoint()
        XCTAssertNil(model.pendingPoint)
    }

    func testCornerReconfirmsFreshForegroundWithoutBackgroundButCannotSeedIt() throws {
        let aim = CGPoint(x: 200, y: 200)
        let hint = RulerEdgeHint(screen: CGPoint(x: 192, y: 200), depth: 1.2)
        func sample(_ previous: RulerEdgeHint?, depth: Float = 1.2,
                    trust: Bool = true, obstruction: Bool = false) -> RulerEdgePixel? {
            foregroundEdgePixel(aim: aim, viewport: CGSize(width: 400, height: 400),
                                display: .identity, width: 100, height: 100, hint: previous) { x, y in
                if obstruction && x == 50 && y == 50 { return (0.75, false) }
                if x <= 48 { return (depth, trust) }
                return (2.5, false)
            }
        }
        XCTAssertNil(sample(nil))
        let measured = try XCTUnwrap(sample(hint, depth: 1.207))
        XCTAssertTrue(measured.confirmedWithoutBackground)
        XCTAssertEqual(measured.screen, hint.screen)
        XCTAssertEqual(measured.depth, 1.207, accuracy: 0.0001)
        XCTAssertNil(sample(hint, depth: 2.5))
        XCTAssertNil(sample(hint, trust: false))
        XCTAssertNil(sample(hint, obstruction: true))
        XCTAssertNil(sample(RulerEdgeHint(screen: aim, depth: 1.2)))
    }

    func testDiagonalCornerRequiresSixConnectedTrustedPixelsAndBackground() throws {
        func triangle(_ omitTip: Bool, background: Bool = true) -> RulerEdgePixel? {
            counterPixel { x, y in
                let dx = x - 51, dy = y - 50
                if dx >= 0 && dy >= 0 && dx + dy <= 2 && !(omitTip && dy == 2) {
                    return (1.2, true)
                }
                return (2.5, background)
            }
        }
        let sample = try XCTUnwrap(triangle(false))
        XCTAssertEqual(sample.x, 51)
        XCTAssertEqual(sample.y, 50)
        XCTAssertNil(triangle(true))
        XCTAssertNil(triangle(false, background: false))
    }
}
