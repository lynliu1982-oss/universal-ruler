import SwiftUI

/// 屏幕尺 v1：横向直尺 + 型号自动识别 + 银行卡校准兜底。简单版，不做美化。
/// 进页面时自动转横屏，竖尺贴着屏幕左边缘（0 刻度在上，刻度线朝左、
/// 刻度尖贴着左边缘，量东西时把手机左边贴着物体读数）；退出时回到竖屏。
struct RulerView: View {
    @StateObject private var model = RulerModel()
    @State private var unit: RulerUnit = .cm
    @State private var previewPxPerMm: Double?

    private var pxPerMm: Double {
        previewPxPerMm ?? model.calibration.pxPerMm
    }

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                // 横屏：竖尺贴着屏幕左边缘，0 刻度在上，刻度线朝左、尖贴着左边缘。
                RulerCanvas(pxPerMm: pxPerMm, unit: unit, height: geometry.size.height)
                    .frame(width: 110)
                    .background(Color.white)
                    .border(Color.black, width: 1)

                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("把实物贴到屏幕左沿，对着刻度读数。")
                            .font(.system(size: 14))
                            .padding(.horizontal, 12)

                        Picker("单位", selection: $unit) {
                            ForEach(RulerUnit.allCases) { unit in
                                Text(unit.title).tag(unit)
                            }
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal, 12)

                        // 当前参数
                        VStack(alignment: .leading, spacing: 4) {
                            Text("型号标识：\(model.calibration.modelIdentifier ?? "未知")")
                            Text("机型：\(model.calibration.modelName ?? "未知（不在 PPI 表里）")")
                            if let ppi = model.calibration.ppi {
                                Text("PPI：\(Int(ppi))")
                            } else {
                                Text("PPI：未知")
                            }
                            if let scale = model.calibration.devicePixelRatio {
                                Text(String(format: "scale：%.2f", scale))
                            } else {
                                Text("scale：未知")
                            }
                            Text(String(format: "每毫米逻辑点数：%.2f", pxPerMm))
                            Text("来源：\(model.calibration.source.label)")
                        }
                        .font(.system(size: 14))
                        .padding(.horizontal, 12)

                        // 银行卡校准
                        VStack(alignment: .leading, spacing: 8) {
                            Text("校准：银行卡长边 85.6mm")
                                .fontWeight(.bold)
                            Text("拖滑块，让下面蓝线的长度等于一张银行卡的长边。校准后点保存，下次直接用。")
                            ScrollView(.horizontal, showsIndicators: false) {
                                Rectangle()
                                    .fill(Color.blue)
                                    .frame(width: CGFloat(pxPerMm * kBankCardMm), height: 10)
                            }
                            Slider(
                                value: Binding(
                                    get: { pxPerMm },
                                    set: { previewPxPerMm = $0 }
                                ),
                                in: 4.0...8.0,
                                step: 0.01
                            )
                            HStack(spacing: 12) {
                                Button("保存校准") {
                                    model.saveManual(pxPerMm)
                                    previewPxPerMm = nil
                                }
                                .buttonStyle(.borderedProminent)
                                .frame(maxWidth: .infinity)
                                Button("恢复自动识别") {
                                    model.clearManual()
                                    previewPxPerMm = nil
                                }
                                .buttonStyle(.bordered)
                                .frame(maxWidth: .infinity)
                            }
                        }
                        .font(.system(size: 14))
                        .padding(.horizontal, 12)
                    }
                    .padding(.vertical, 12)
                }
            }
        }
        .navigationTitle("手机尺")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            // 只放开横屏两个方向：进页面就自动转横屏；AR 页和首页不受影响，
            // 它们只在竖屏方向下打开（退出本页时 onDisappear 会恢复竖屏）。
            OrientationLock.lock([.landscapeLeft, .landscapeRight])
        }
        .onDisappear {
            OrientationLock.lock(.portrait)
        }
    }
}

/// 竖尺：基线在刻度条右侧（x=38），0 在上往下增大；刻度线从基线
/// 向左伸，刻度尖贴着屏幕左边缘（量东西时把手机左边贴着物体读数）；
/// 数字横着写在基线右边，上下居中在刻度线上。
/// 构建 11 修：旧版基线贴左边缘、刻度线从左边缘向右伸，刻度朝右；
/// 加上方向锁在 iOS 16+ 上转不过去，页面实际还停在竖屏，用户横着拿
/// 手机时整条尺横过来、刻度朝下。现基线放右侧、刻度一律朝左。
private struct RulerCanvas: View {
    let pxPerMm: Double
    let unit: RulerUnit
    let height: CGFloat

    /// 基线 x（刻度条右侧）；最长刻度 34pt，尖伸到 x=4，贴着左边缘。
    private let baselineX: CGFloat = 38

    var body: some View {
        Canvas { context, size in
            // 基线在刻度条右侧
            var basePath = Path()
            basePath.move(to: CGPoint(x: baselineX, y: 0))
            basePath.addLine(to: CGPoint(x: baselineX, y: size.height))
            context.stroke(basePath, with: .color(.black), lineWidth: 2)

            if unit == .cm {
                let totalMm = Int(size.height / pxPerMm)
                for mm in 0...totalMm {
                    let y = CGFloat(mm) * pxPerMm
                    let isCm = mm % 10 == 0
                    let is5 = mm % 5 == 0
                    let len: CGFloat = isCm ? 34 : (is5 ? 24 : 14)
                    var tick = Path()
                    tick.move(to: CGPoint(x: baselineX, y: y))
                    tick.addLine(to: CGPoint(x: baselineX - len, y: y))
                    context.stroke(tick, with: .color(.black), lineWidth: 1)
                    if isCm {
                        context.draw(
                            Text("\(mm / 10)")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundColor(.black),
                            at: CGPoint(x: baselineX + 8, y: y),
                            anchor: .leading
                        )
                    }
                }
            } else {
                let pxPerInch = pxPerMm * 25.4
                let pxPerSixteenth = pxPerInch / 16
                let total = Int(size.height / pxPerSixteenth)
                for s in 0...total {
                    let y = CGFloat(s) * pxPerSixteenth
                    let isInch = s % 16 == 0
                    let isHalf = s % 8 == 0
                    let isQuarter = s % 4 == 0
                    let len: CGFloat = isInch ? 34 : (isHalf ? 26 : (isQuarter ? 20 : 14))
                    var tick = Path()
                    tick.move(to: CGPoint(x: baselineX, y: y))
                    tick.addLine(to: CGPoint(x: baselineX - len, y: y))
                    context.stroke(tick, with: .color(.black), lineWidth: 1)
                    if isInch {
                        context.draw(
                            Text("\(s / 16)")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundColor(.black),
                            at: CGPoint(x: baselineX + 8, y: y),
                            anchor: .leading
                        )
                    }
                }
            }
        }
        .frame(height: height)
    }
}
