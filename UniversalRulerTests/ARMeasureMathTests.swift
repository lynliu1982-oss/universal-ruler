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

    func testDetectedEdgeSelectsBothEndpointsAndRejectsDuplicate() throws {
        let model = ARMeasureModel()
        let edge = DetectedEdge(
            from: ArPoint(0, 0, -1), to: ArPoint(0.6, 0, -1),
            screenStart: CGPoint(x: 20, y: 200), screenEnd: CGPoint(x: 200, y: 200)
        )
        model.updateDetectedEdge(edge)
        XCTAssertNotNil(model.detectedEdge)
        model.selectDetectedEdge()
        XCTAssertNil(model.pendingPoint)
        XCTAssertNil(model.detectedEdge)
        XCTAssertEqual(try XCTUnwrap(model.segments.first).meters, 0.6, accuracy: 0.0001)
        model.updateDetectedEdge(DetectedEdge(
            from: edge.to, to: edge.from, screenStart: edge.screenEnd, screenEnd: edge.screenStart
        ))
        XCTAssertNil(model.detectedEdge)
        model.selectDetectedEdge()
        XCTAssertEqual(model.segments.count, 1)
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

    // MARK: - 贴面吸附

    func testSurfaceConstrainedSnap() {
        // 表面：z=1 的水平面，法线 +Z；落点在原点 (0, 0, 1)。
        let base = SIMD3<Float>(0, 0, 1)
        let normal = SIMD3<Float>(0, 0, 1)
        // (a) 特征点横向 6cm、垂直方向离面 5cm：不在同一表面上，不认。
        let offPlane = snapToFeaturePoint(
            base: base, normal: normal, planeId: nil,
            featurePoints: [SIMD3<Float>(0.06, 0, 1.05)]
        )
        XCTAssertFalse(offPlane.snapped)
        XCTAssertEqual(offPlane.position, base)
        // (b) 特征点横向 6cm、垂直方向离面 0.5cm：认，吸附点是它在
        // 表面上的投影——z 必须回到 1.0（不离面），横向拉到 6cm 处。
        let onPlane = snapToFeaturePoint(
            base: base, normal: normal, planeId: nil,
            featurePoints: [SIMD3<Float>(0.06, 0, 1.005)]
        )
        XCTAssertTrue(onPlane.snapped)
        XCTAssertEqual(onPlane.position.x, 0.06, accuracy: 1e-5)
        XCTAssertEqual(onPlane.position.y, 0.0, accuracy: 1e-5)
        XCTAssertEqual(onPlane.position.z, 1.0, accuracy: 1e-5)
        // (c) 特征点横向 12cm、在面上：超出 8cm 半径，不认。
        let tooFar = snapToFeaturePoint(
            base: base, normal: normal, planeId: nil,
            featurePoints: [SIMD3<Float>(0.12, 0, 1.0)]
        )
        XCTAssertFalse(tooFar.snapped)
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

    // MARK: - 同平面约束（构建 12）
    //
    // 背景：真机截图（浴室洗手台）里 17.5 厘米的线横跨了台面边沿——
    // 上端点在台面水平面上，下端点在台面正面的竖面上。根因不是构建 10
    // 记过的 noPlane 口子（那条路其实走不到：ReticleState.normal 永远
    // 有值，checkSamePlane 根本返回不了 .noPlane），而是 05d857e 重写
    // 放点流程时把 placePoint 里的同平面门整个删了：checkSamePlane 只剩
    // 死代码，一个调用方都没有。另有两个次因一并修掉：锚点 id 相同的
    // 快捷通道会跳过几何校验；“正对相机”的猜测法线会被当成实测法线。
    // 这组测试把修好的门钉住：跨两个垂直面的第二点必须被拒。

    func testSamePlaneRejectsPerpendicularFaces() {
        // 截图复现：第一点在台面水平面（法线 +Y），第二点在台面正面的
        // 竖面（法线 +Z，朝向相机），两点相距约 17.5cm 跨过边沿。
        let first = PlacedPoint(
            position: SIMD3<Float>(0, 0.90, -0.60), planeId: UUID(),
            normal: SIMD3<Float>(0, 1, 0), normalReliable: true
        )
        let second = PlacedPoint(
            position: SIMD3<Float>(0.05, 0.75, -0.55), planeId: UUID(),
            normal: SIMD3<Float>(0, 0, 1), normalReliable: true
        )
        XCTAssertEqual(first.position.distance(to: second.position), 0.166, accuracy: 0.01)
        XCTAssertEqual(checkSamePlane(first, second), .differentPlane)
    }

    func testSamePlaneIdDoesNotBypassGeometry() {
        // 同一锚点 id 也不再直接放行：法线垂直 → 必须判不同平面。
        // 旧版 id 快捷通道会在这里直接返回 .samePlane。
        let id = UUID()
        let first = PlacedPoint(
            position: SIMD3<Float>(0, 0.90, -0.60), planeId: id,
            normal: SIMD3<Float>(0, 1, 0), normalReliable: true
        )
        let second = PlacedPoint(
            position: SIMD3<Float>(0.05, 0.75, -0.55), planeId: id,
            normal: SIMD3<Float>(0, 0, 1), normalReliable: true
        )
        XCTAssertEqual(checkSamePlane(first, second), .differentPlane)
    }

    func testSamePlaneAcceptsSamePlane() {
        // 同一水平面上的两点：法线平行、第二点到第一点平面距离为 0，
        // 必须判同平面（门不能误拦正常量测）。
        let first = PlacedPoint(
            position: SIMD3<Float>(0, 0.90, -0.60), planeId: UUID(),
            normal: SIMD3<Float>(0, 1, 0), normalReliable: true
        )
        let second = PlacedPoint(
            position: SIMD3<Float>(0.20, 0.90, -0.60), planeId: UUID(),
            normal: SIMD3<Float>(0, 1, 0), normalReliable: true
        )
        XCTAssertEqual(checkSamePlane(first, second), .samePlane)
    }

    func testSamePlaneNoPlaneWhenNormalUnreliable() {
        // 任一方法线是猜的（“正对相机”的显示兜底）→ 无法判定，
        // 必须返回 .noPlane（调用方拦住，不许悄悄放行）。
        // 旧版会把猜的法线当实测法线：两个垂直面上的点可能都指向
        // 相机、夹角很小，几何校验就被蒙过去了。
        let first = PlacedPoint(
            position: SIMD3<Float>(0, 0.90, -0.60), planeId: UUID(),
            normal: SIMD3<Float>(0, 1, 0), normalReliable: true
        )
        let second = PlacedPoint(
            position: SIMD3<Float>(0.05, 0.75, -0.55), planeId: nil,
            normal: SIMD3<Float>(0, 0.3, 0.95).normalized, normalReliable: false
        )
        XCTAssertEqual(checkSamePlane(first, second), .noPlane)
    }
}
