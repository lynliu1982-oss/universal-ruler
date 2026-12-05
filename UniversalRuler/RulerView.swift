import SwiftUI

/// 直尺沿竖屏左侧长边显示。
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
                            Text("拖滑块，让左边蓝线的长度等于银行卡的长边，再点保存。")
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
        .ignoresSafeArea(.container, edges: .leading)
        .environment(\.layoutDirection, .leftToRight)
    }
}

/// 刻度朝向左边缘，厘米和英寸的整刻度都延伸到边缘。
private struct RulerCanvas: View {
    let pxPerMm: Double
    let unit: RulerUnit
    let height: CGFloat

    /// 基线距屏幕左边缘 34pt。
    private let baselineX: CGFloat = 34

    var body: some View {
        Canvas { context, size in
            // 基线在刻度条右侧
            var basePath = Path()
            basePath.move(to: CGPoint(x: baselineX, y: 0))
            basePath.addLine(to: CGPoint(x: baselineX, y: size.height))
            context.stroke(basePath, with: .color(.black), lineWidth: 2)

            let zeroY: CGFloat = 10
            let span = max(0, size.height - 2 * zeroY)
            let calibrationLineX = size.width - 16
            let calibrationLength = CGFloat(pxPerMm * kBankCardMm)
            var calibrationLine = Path()
            calibrationLine.move(to: CGPoint(x: calibrationLineX, y: zeroY))
            calibrationLine.addLine(to: CGPoint(x: calibrationLineX, y: zeroY + calibrationLength))
            context.stroke(calibrationLine, with: .color(.blue), lineWidth: 3)

            if unit == .cm {
                let totalMm = Int(span / pxPerMm)
                for mm in 0...totalMm {
                    let y = zeroY + CGFloat(mm) * pxPerMm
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
                let total = Int(span / pxPerSixteenth)
                for s in 0...total {
                    let y = zeroY + CGFloat(s) * pxPerSixteenth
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
