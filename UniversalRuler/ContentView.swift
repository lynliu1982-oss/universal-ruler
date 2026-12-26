import SwiftUI
import AVKit
import StoreKit
import UIKit
import Photos
import CoreImage

struct ContentView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("rulerLanguage") private var language = ""
    @AppStorage("developerMode") private var developerMode = false
    @State private var showLanguage = false
    private var appLocale: Locale { language.isEmpty ? .autoupdatingCurrent : Locale(identifier: language) }
    @State private var showSubscriptions = false

    private var ink: Color { colorScheme == .dark ? Color(red: 0.88, green: 0.94, blue: 0.86) : Color(red: 0.08, green: 0.25, blue: 0.15) }
    private var columns: [GridItem] {
        dynamicTypeSize.isAccessibilitySize ? [GridItem(.flexible())] :
            Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 2)
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                ScrollView {
                    VStack(alignment: .leading, spacing: 13) {
                        homeHeader
                            .padding(.horizontal, 8)
                            .padding(.bottom, 7)

                        // 邀请评价卡：紧跟表头下边（构建 125，同步 app-review-kit 标准模板）
                        ReviewCardView()

                        LazyVGrid(columns: columns, spacing: 11) {
                            tool("AR Ruler", detail: "Measure with your camera") {
                                ARToolPreview()
                            } destination: {
                                ARMeasureView(mode: .length).toolbar(.visible, for: .navigationBar)
                            }
                            tool("Screen Ruler", detail: "Read the on-screen scale", image: "PhoneRuler") {
                                RulerView()
                            }
                            tool("Protractor", detail: "Measure angles", image: "AngleTool") {
                                ARMeasureView(mode: .angle).toolbar(.visible, for: .navigationBar)
                            }
                            tool("Laser Distance", detail: "Measure distance to a target", image: "LaserTool") {
                                ARMeasureView(mode: .laser).toolbar(.visible, for: .navigationBar)
                            }
                            tool("Body Measure", detail: "Measure with LiDAR", image: "HeightTool") {
                                HeightMeasureView().toolbar(.visible, for: .navigationBar)
                            }
                            tool("轮廓测身高", detail: "轮廓头顶脚底实测", image: "HeightTool") {
                                ContourHeightView().toolbar(.visible, for: .navigationBar)
                            }
                            tool("手动测身高", detail: "点地面拉圆盘到头顶", image: "HeightTool") {
                                ManualHeightView().toolbar(.visible, for: .navigationBar)
                            }
                            tool("测物体", detail: "地面四点拉长宽高", image: "HeightTool") {
                                ObjectMeasureView().toolbar(.visible, for: .navigationBar)
                            }
                            tool("Apple Level", detail: "Replicates the iPhone level") {
                                AppleLevelPreview()
                            } destination: {
                                AppleLevelView().toolbar(.visible, for: .navigationBar)
                            }
                        }
                        NavigationLink {
                            LevelView().toolbar(.visible, for: .navigationBar).swipeBackToPrevious()
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "level").font(.title).foregroundStyle(.orange)
                                Text("Level").font(.title3.bold())
                                Spacer()
                                Image(systemName: "chevron.right").font(.footnote.bold())
                            }
                            .foregroundStyle(ink).padding(20)
                            .modifier(HomeToolGlass(shape: RoundedRectangle(cornerRadius: 22)))
                        }.buttonStyle(.plain)
                    }
                    .frame(width: max(1, min(geometry.size.width - 24, 560)))
                    .padding(.horizontal, 12)
                    .padding(.top, 12)
                    .padding(.bottom, 20)
                    .frame(width: max(1, geometry.size.width))
                }
                .background {
                    LinearGradient(
                        colors: colorScheme == .dark ?
                        [Color(red: 0.16, green: 0.24, blue: 0.17), Color(red: 0.26, green: 0.24, blue: 0.18)] :
                        [Color(red: 0.82, green: 0.90, blue: 0.79), Color(red: 0.96, green: 0.96, blue: 0.89), Color(red: 1.0, green: 0.95, blue: 0.84)],
                        startPoint: .topLeading, endPoint: .bottomTrailing)
                        .ignoresSafeArea()
                }
            }
            .navigationTitle("Universal Ruler")
            .toolbar(.hidden, for: .navigationBar)
            .manageSubscriptionsSheet(isPresented: $showSubscriptions)
            .sheet(isPresented: $showLanguage) {
                NavigationStack {
                    List {
                        Picker("Language", selection: $language) {
                            Text("Follow System").tag("")
                            Text(verbatim: "English").tag("en")
                            Text(verbatim: "简体中文").tag("zh-Hans")
                            Text(verbatim: "繁體中文").tag("zh-Hant")
                            Text(verbatim: "日本語").tag("ja")
                            Text(verbatim: "Deutsch").tag("de")
                            Text(verbatim: "Français").tag("fr")
                            Text(verbatim: "Español").tag("es")
                            Text(verbatim: "Português").tag("pt")
                            Text(verbatim: "한국어").tag("ko")
                        }.pickerStyle(.inline)
                        Toggle("Developer mode", isOn: $developerMode)
                    }
                    .navigationTitle("Settings")
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showLanguage = false } } }
                }.environment(\.locale, appLocale)
            }
        }.environment(\.locale, appLocale)
        .onAppear { ReviewKit.scheduleOnLaunch() }
    }

    @ViewBuilder
    private var homeHeader: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                headerActions.frame(maxWidth: .infinity, alignment: .trailing)
                brand
            }
        } else {
            HStack(spacing: 8) {
                brand
                Spacer(minLength: 0)
                headerActions
            }
        }
    }

    private var brand: some View {
        HStack(spacing: 8) {
            Image("TapeMeasureLogo")
                .resizable().scaledToFit()
                .frame(width: 58, height: 58)
                .accessibilityHidden(true)
            // 表头字号稍微收小，英文名保证单行放得下（构建 139）。
            Text("Universal Ruler")
                .font(.title.bold())
                .foregroundStyle(ink)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .minimumScaleFactor(0.62)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var headerActions: some View {
        HStack(spacing: 8) {
            headerButton("crown.fill", label: "Subscriptions",
                         color: Color(red: 0.90, green: 0.61, blue: 0.05)) {
                showSubscriptions = true
            }
            headerButton("gearshape", label: "Settings", color: ink) {
                showLanguage = true
            }
        }
        .fixedSize()
    }

    private func headerButton(_ symbol: String, label: LocalizedStringKey, color: Color,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 44, height: 44)
                .modifier(HomeToolGlass(shape: Circle()))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }

    private func tool<Destination: View>(_ title: LocalizedStringKey, detail: LocalizedStringKey, image: String,
                                        @ViewBuilder destination: () -> Destination) -> some View {
        tool(title, detail: detail) {
            if image == "HeightTool" {
                HStack(spacing: 3) {
                    Image(systemName: "figure.stand").font(.system(size: 64))
                    Image(systemName: "arrow.up.and.down").font(.system(size: 42)).foregroundStyle(.orange)
                }.foregroundStyle(ink)
            } else {
                Image(image).resizable().scaledToFit()
            }
        } destination: {
            destination().swipeBackToPrevious()
        }
    }

    private func tool<Artwork: View, Destination: View>(_ title: LocalizedStringKey, detail: LocalizedStringKey,
                                                       @ViewBuilder artwork: () -> Artwork,
                                                       @ViewBuilder destination: () -> Destination) -> some View {
        NavigationLink(destination: destination()) {
            VStack(spacing: 7) {
                artwork()
                    .frame(maxWidth: .infinity)
                    .frame(height: 114)
                    .padding(.horizontal, 8)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.title3.bold())
                    .foregroundStyle(ink)
                    .multilineTextAlignment(.center)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(ink.opacity(0.86))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 191)
            .modifier(HomeToolGlass(shape: RoundedRectangle(cornerRadius: 22, style: .continuous)))
            .contentShape(RoundedRectangle(cornerRadius: 22))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityHint(Text(detail))
    }
}

// All home tools share the same glass surface.
private struct HomeToolGlass<S: InsettableShape>: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.requestReview) private var requestReview

    let shape: S

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .glassEffect(
                    .regular.tint(Color(white: 0.72).opacity(colorScheme == .dark ? 0.18 : 0.24)).interactive(),
                    in: shape
                )
        } else {
            content
                .background {
                    shape.fill(.ultraThinMaterial)
                        .overlay {
                            shape.fill(
                                LinearGradient(
                                    colors: colorScheme == .dark
                                        ? [Color(white: 0.32).opacity(0.36), Color(white: 0.20).opacity(0.16)]
                                        : [Color(white: 0.90).opacity(0.27), Color(white: 0.75).opacity(0.20)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                        }
                        .overlay {
                            shape.strokeBorder(
                                LinearGradient(
                                    colors: [.white.opacity(colorScheme == .dark ? 0.25 : 0.88),
                                             .gray.opacity(0.34),
                                             .white.opacity(colorScheme == .dark ? 0.14 : 0.64)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.75
                            )
                        }
                        .shadow(color: .black.opacity(colorScheme == .dark ? 0.14 : 0.07), radius: 7, x: 0, y: 3)
                }
        }
    }
}

private struct ARToolPreview: View {
    var body: some View {
        Color.clear
            .aspectRatio(3.0 / 2.0, contentMode: .fit)
            .overlay {
                GeometryReader { proxy in
                    // The phone and cube sit below and slightly right of center in the 2:1 clip.
                    let height = proxy.size.height * 1.2
                    ARHomeAnimation()
                        .frame(width: height * 2, height: height)
                        .position(x: proxy.size.width * 0.44, y: proxy.size.height * 0.40)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .allowsHitTesting(false)
    }
}

private struct ARHomeAnimation: UIViewRepresentable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    final class PlayerSurface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        var looper: AVPlayerLooper?
        let queue = AVQueuePlayer()
    }

    func makeUIView(context: Context) -> PlayerSurface {
        let view = PlayerSurface()
        view.isUserInteractionEnabled = false
        view.backgroundColor = UIColor(red: 0.94, green: 0.95, blue: 0.9, alpha: 1)
        view.playerLayer.player = view.queue
        view.playerLayer.videoGravity = .resizeAspectFill
        if let url = Bundle.main.url(forResource: "ARPreview", withExtension: "mp4") {
            view.queue.isMuted = true
            view.looper = AVPlayerLooper(player: view.queue, templateItem: AVPlayerItem(url: url))
        }
        return view
    }

    func updateUIView(_ view: PlayerSurface, context: Context) {
        if scenePhase == .active && !reduceMotion { view.queue.play() }
        else { view.queue.pause() }
    }

    static func dismantleUIView(_ view: PlayerSurface, coordinator: ()) {
        view.queue.pause()
        view.looper?.disableLooping()
        view.queue.removeAllItems()
    }
}

import AVFoundation
import Vision
import simd

private struct HeightMeasureView: View {
    @Environment(\.scenePhase) private var phase
    @State private var generation = 0
    @State private var state: HeightState = .frame
    @State private var debug = HeightDebug()
    @State private var humanTest = false
    @State private var frontTest = false
    @AppStorage("developerMode") private var developerMode = false
    // 快照保存（构建 138）：相机最近一帧 + 可爱身高尺合成后存相册
    @StateObject private var snapshotStore = HeightSnapshotStore()
    @State private var isSavingPhoto = false
    @State private var saveMessage: String?
    var body: some View {
        GeometryReader { size in
            ZStack(alignment: .bottom) {
                Color.black.ignoresSafeArea()
                if phase == .active && size.size.height > size.size.width {
                    HeightCamera(status: $state, debug: $debug, store: snapshotStore, test: humanTest, front: frontTest).id(generation).ignoresSafeArea()
                }
                VStack(spacing: 12) {
                    if size.size.height <= size.size.width {
                        Text("Hold your phone upright")
                    } else {
                        switch state {
                        case .frame:
                            Text("Fit one person in the frame from head to toe")
                        case .steady: Text("Stand straight and hold still")
                        case .floor: Text("请露出双脚下方一小片平地，保持手机稳定")
                        case .checking: Text("正在复核身高，请站直别动")
                        case .depth:
                            // "Not measured" means Vision had no usable LiDAR depth on the body;
                            // moving closer would push the feet out of frame, so don't suggest it.
                            Text("No height reading. Stand 1–4 m away with head and feet in view.")
                        case .unsupported: Text("A rear LiDAR camera is required")
                        case .denied:
                            Button("Allow camera access in Settings") {
                                if let url = URL(string: UIApplication.openSettingsURLString) {
                                    UIApplication.shared.open(url)
                                }
                            }
                        case .failure: Text("Camera unavailable")
                        case .done(let meters):
                            Text(String(format: "%.0f cm", meters * 100))
                                .font(.largeTitle.bold()).monospacedDigit()
                        }
                        HStack(spacing: 16) {
                            if state.canRetry {
                                Button("Measure again") { state = .frame; generation += 1 }
                                    .buttonStyle(.borderedProminent).tint(.yellow).foregroundStyle(.black)
                            }
                            if case .done = state {
                                shutterButton
                            }
                        }
                        if let saveMessage {
                            Text(LocalizedStringKey(saveMessage))
                                .font(.footnote)
                                .foregroundStyle(.white.opacity(0.9))
                        }
                    }
                    Button(humanTest ? "人形框测试：开（点关）" : "人形框测试") {
                        humanTest.toggle()
                    }
                    .buttonStyle(.borderedProminent).tint(humanTest ? .green : .gray)
                    if humanTest {
                        Button(frontTest ? "前置摄像头（点切后置）" : "后置摄像头（点切前置）") {
                            frontTest.toggle()
                        }
                        .buttonStyle(.borderedProminent).tint(.blue)
                    }
                }
                .multilineTextAlignment(.center).foregroundStyle(.white)
                .padding().background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 18))
                .padding()
                .onChange(of: humanTest) { _, _ in state = .frame; debug = HeightDebug(); generation += 1 }
                .onChange(of: frontTest) { _, _ in state = .frame; debug = HeightDebug(); generation += 1 }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .overlay(alignment: .topLeading) {
                if developerMode || humanTest {
                    debugPanel.padding(.top, 58).padding(.leading, 8)
                }
            }
            .overlay {
                if (humanTest || developerMode), let box = debug.humanBox {
                    Canvas { ctx, size in
                        let iw: CGFloat = 720, ih: CGFloat = 1280
                        let scale = max(size.width / iw, size.height / ih)
                        let ox = (size.width - iw * scale) / 2, oy = (size.height - ih * scale) / 2
                        // 前置预览镜像：框 x 坐标翻转（构建 81）
                        let bx = humanTest && frontTest ? 1 - box.maxX : box.minX
                        let r = CGRect(x: ox + bx * iw * scale,
                                       y: oy + (1 - box.maxY) * ih * scale,
                                       width: box.width * iw * scale,
                                       height: box.height * ih * scale)
                        ctx.stroke(Path(r), with: .color(.green), lineWidth: 3)
                        ctx.draw(Text(String(format: "人 %.2f", debug.humanConf))
                            .font(.system(size: 16, weight: .bold)).foregroundStyle(.green),
                            at: CGPoint(x: r.minX + 30, y: max(20, r.minY - 14)))
                    }
                    .ignoresSafeArea().allowsHitTesting(false)
                }
            }
            .overlay {
                // 测完后在人体旁边显示可爱身高尺（构建 138）
                if case .done(let meters) = state {
                    HeightRulerOverlay(meters: CGFloat(meters), marks: debug.marks)
                }
            }
            .overlay {
                // 开发者模式才标出测的标的物（构建 71）：关节点+连线+名称
                if developerMode {
                    Canvas { ctx, size in
                        func pt(_ m: HeightDebug.Mark) -> CGPoint {
                            // 画面 720x1280 竖版、预览铺满裁切的坐标换算
                            let iw: CGFloat = 720, ih: CGFloat = 1280
                            let scale = max(size.width / iw, size.height / ih)
                            let ox = (size.width - iw * scale) / 2, oy = (size.height - ih * scale) / 2
                            return CGPoint(x: ox + CGFloat(m.x) * iw * scale,
                                           y: oy + CGFloat(1 - m.y) * ih * scale)
                        }
                        let byName = Dictionary(uniqueKeysWithValues: debug.marks.map { ($0.name, pt($0)) })
                        for (a, b) in [("头","左脚"),("头","右脚"),("左脚","右脚")] {
                            guard let pa = byName[a], let pb = byName[b] else { continue }
                            var line = Path(); line.move(to: pa); line.addLine(to: pb)
                            ctx.stroke(line, with: .color(.yellow.opacity(0.85)), lineWidth: 2)
                        }
                        for m in debug.marks {
                            let p = pt(m)
                            ctx.fill(Path(ellipseIn: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12)),
                                     with: .color(.red))
                            ctx.draw(Text(m.name).font(.system(size: 12, weight: .bold)).foregroundStyle(.yellow),
                                     at: CGPoint(x: p.x + 22, y: p.y))
                        }
                    }
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                }
            }

        }
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .navigationTitle("Body Measure").navigationBarTitleDisplayMode(.inline)
        .onChange(of: phase) { _, new in if new != .active { state = .frame } }
    }

    private var shutterButton: some View {
        Button(action: saveSnapshot) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.95), lineWidth: 3.5).frame(width: 58, height: 58)
                Circle().fill(Color.white).frame(width: 44, height: 44)
                if isSavingPhoto { ProgressView().tint(.black) }
            }
        }
        .buttonStyle(.plain)
        .disabled(isSavingPhoto)
        .accessibilityLabel(Text("Save"))
    }

    private func saveSnapshot() {
        guard !isSavingPhoto, case .done(let meters) = state, let base = snapshotStore.latestImage else { return }
        isSavingPhoto = true
        let composed = HeightSnapshotComposer.render(base: base, meters: CGFloat(meters), marks: debug.marks)
        switch PHPhotoLibrary.authorizationStatus(for: .addOnly) {
        case .authorized, .limited:
            performSavePhoto(composed)
        case .notDetermined:
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                DispatchQueue.main.async {
                    if status == .authorized || status == .limited {
                        performSavePhoto(composed)
                    } else {
                        photoDenied()
                    }
                }
            }
        case .denied, .restricted:
            photoDenied()
        @unknown default:
            isSavingPhoto = false
            showSaveMessage("Save failed")
        }
    }

    private func performSavePhoto(_ image: UIImage) {
        PHPhotoLibrary.shared().performChanges({
            PHAssetChangeRequest.creationRequestForAsset(from: image)
        }) { success, error in
            if !success {
                NSLog("UniversalRuler: save height photo failed: %@", error?.localizedDescription ?? "unknown error")
            }
            let nsError = error as NSError?
            let permissionError = nsError?.domain == PHPhotosErrorDomain && (nsError?.code == 3311 || nsError?.code == 3312)
            DispatchQueue.main.async {
                if success {
                    isSavingPhoto = false
                    showSaveMessage("Saved to Photos")
                } else if permissionError {
                    photoDenied()
                } else {
                    isSavingPhoto = false
                    showSaveMessage("Save failed")
                }
            }
        }
    }

    private func photoDenied() {
        isSavingPhoto = false
        showSaveMessage("Allow photo access in Settings")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        }
    }

    private func showSaveMessage(_ message: String) {
        saveMessage = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            if saveMessage == message { saveMessage = nil }
        }
    }

    private var debugPanel: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("状态 \(debug.state)")
            Text("认人 \(debug.pose)")
            Text("头脚位置 \(debug.points)")
            Text("深度 \(debug.estimate)  中位数 \(debug.height)")
            Text("采样 \(debug.samples)")
            Text("波动 \(debug.spread) 厘米（窗口内）")
            Text(debug.humanBox == nil ? "人形框：没人" : String(format: "人形框：有人 置信度 %.2f", debug.humanConf))
        }
        .font(.system(size: 13, weight: .medium, design: .monospaced))
        .foregroundStyle(.green)
        .padding(7)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
        .allowsHitTesting(false)
    }
}

/// 测完后人体旁边的可爱身高尺（构建 138）：参考苹果原生 AR 尺的简洁感，
/// 只画竖向白线 + 每 10cm 一根圆头短刻度，不标刻度数字和单位，顶端旁一个胶囊写身高。
private struct HeightRulerLayout {
    let size: CGSize
    let scale: CGFloat
    let rulerX: CGFloat
    let topY: CGFloat
    let bottomY: CGFloat
    let towardRight: Bool
    let tickYs: [CGFloat]
    let cm: Int

    init?(size: CGSize, head: CGPoint, left: CGPoint, right: CGPoint, meters: CGFloat) {
        guard meters > 0.4, size.width > 0 else { return nil }
        let s = max(1, size.width / 393)
        let foot = left.y >= right.y ? left : right
        let gap = 54 * s
        let candRight = head.x + gap
        let rightOK = candRight <= size.width - 34 * s
        let rx = rightOK ? candRight : max(34 * s, head.x - gap)
        let ty = head.y
        let by = foot.y
        guard by - ty > 70 * s else { return nil }
        self.size = size
        self.scale = s
        rulerX = rx
        topY = ty
        bottomY = by
        towardRight = rightOK
        cm = Int((meters * 100).rounded())
        let span = by - ty
        var ys: [CGFloat] = []
        var step = 10
        while step < cm {
            let f = CGFloat(step) / CGFloat(cm)
            if f < 0.97 { ys.append(by - span * f) }
            step += 10
        }
        tickYs = ys
    }
}

private enum HeightRulerPainter {
    static let accent = Color(red: 1.0, green: 0.83, blue: 0.16)

    static func draw(ctx: inout GraphicsContext, layout l: HeightRulerLayout) {
        let s = l.scale
        let dir: CGFloat = l.towardRight ? 1 : -1
        let cx = l.rulerX
        // 主竖线：先画深色衬底再画白线
        var line = Path()
        line.move(to: CGPoint(x: cx, y: l.topY))
        line.addLine(to: CGPoint(x: cx, y: l.bottomY))
        ctx.stroke(line, with: .color(.black.opacity(0.28)), style: StrokeStyle(lineWidth: 4 * s + 3 * s, lineCap: .round))
        ctx.stroke(line, with: .color(.white.opacity(0.96)), style: StrokeStyle(lineWidth: 4 * s, lineCap: .round))
        // 每 10cm 一根圆头短刻度（不标数字、不标单位）
        for y in l.tickYs {
            var tick = Path()
            tick.move(to: CGPoint(x: cx, y: y))
            tick.addLine(to: CGPoint(x: cx + dir * 15 * s, y: y))
            ctx.stroke(tick, with: .color(.black.opacity(0.22)), style: StrokeStyle(lineWidth: 3.2 * s, lineCap: .round))
            ctx.stroke(tick, with: .color(.white.opacity(0.96)), style: StrokeStyle(lineWidth: 2.2 * s, lineCap: .round))
        }
        // 两端圆帽：白圈 + 小黄点，可爱一点
        for y in [l.topY, l.bottomY] {
            let r = 6.5 * s
            ctx.fill(Path(ellipseIn: CGRect(x: cx - r, y: y - r, width: r * 2, height: r * 2)), with: .color(.white))
            let r2 = 3.0 * s
            ctx.fill(Path(ellipseIn: CGRect(x: cx - r2, y: y - r2, width: r2 * 2, height: r2 * 2)), with: .color(accent))
        }
        // 尺子顶端旁的身高胶囊
        let pillW = 108 * s
        let pillH = 36 * s
        let labelY = max(pillH / 2 + 8 * s, l.topY - 30 * s)
        let center = CGPoint(x: cx, y: labelY)
        let rect = CGRect(x: center.x - pillW / 2, y: center.y - pillH / 2, width: pillW, height: pillH)
        ctx.fill(Path(roundedRect: rect, cornerRadius: pillH / 2), with: .color(.white.opacity(0.96)))
        ctx.draw(Text("\(l.cm) cm")
                    .font(.system(size: 18 * s, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.black),
                 at: center, anchor: .center)
    }
}

private struct HeightRulerOverlay: View {
    let meters: CGFloat
    let marks: [HeightDebug.Mark]

    var body: some View {
        Canvas { ctx, size in
            guard let head = marks.first(where: { $0.name == "头" }),
                  let left = marks.first(where: { $0.name == "左脚" }),
                  let right = marks.first(where: { $0.name == "右脚" }) else { return }
            let iw: CGFloat = 720, ih: CGFloat = 1280
            let sc = max(size.width / iw, size.height / ih)
            let ox = (size.width - iw * sc) / 2, oy = (size.height - ih * sc) / 2
            func pt(_ m: HeightDebug.Mark) -> CGPoint {
                CGPoint(x: ox + CGFloat(m.x) * iw * sc, y: oy + CGFloat(1 - m.y) * ih * sc)
            }
            guard let layout = HeightRulerLayout(size: size, head: pt(head), left: pt(left), right: pt(right), meters: meters) else { return }
            HeightRulerPainter.draw(ctx: &ctx, layout: layout)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// 快照合成：相机最近一帧 + 可爱身高尺 + 身高胶囊（构建 138）。
private enum HeightSnapshotComposer {
    static func render(base: UIImage, meters: CGFloat, marks: [HeightDebug.Mark]) -> UIImage {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: base.size, format: format).image { rc in
            base.draw(in: CGRect(origin: .zero, size: base.size))
            guard let head = marks.first(where: { $0.name == "头" }),
                  let left = marks.first(where: { $0.name == "左脚" }),
                  let right = marks.first(where: { $0.name == "右脚" }) else { return }
            let W = base.size.width, H = base.size.height
            func pt(_ m: HeightDebug.Mark) -> CGPoint {
                CGPoint(x: CGFloat(m.x) * W, y: CGFloat(1 - m.y) * H)
            }
            guard let l = HeightRulerLayout(size: base.size, head: pt(head), left: pt(left), right: pt(right), meters: meters) else { return }
            let s = l.scale
            let dir: CGFloat = l.towardRight ? 1 : -1
            let cx = l.rulerX
            func strokeLine(from a: CGPoint, to b: CGPoint, color: UIColor, width: CGFloat) {
                let path = UIBezierPath()
                path.move(to: a); path.addLine(to: b)
                path.lineCapStyle = .round
                path.lineWidth = width
                color.setStroke()
                path.stroke()
            }
            strokeLine(from: CGPoint(x: cx, y: l.topY), to: CGPoint(x: cx, y: l.bottomY),
                       color: UIColor.black.withAlphaComponent(0.28), width: 4 * s + 3 * s)
            strokeLine(from: CGPoint(x: cx, y: l.topY), to: CGPoint(x: cx, y: l.bottomY),
                       color: UIColor.white.withAlphaComponent(0.96), width: 4 * s)
            for y in l.tickYs {
                strokeLine(from: CGPoint(x: cx, y: y), to: CGPoint(x: cx + dir * 15 * s, y: y),
                           color: UIColor.black.withAlphaComponent(0.22), width: 3.2 * s)
                strokeLine(from: CGPoint(x: cx, y: y), to: CGPoint(x: cx + dir * 15 * s, y: y),
                           color: UIColor.white.withAlphaComponent(0.96), width: 2.2 * s)
            }
            let accent = UIColor(red: 1.0, green: 0.83, blue: 0.16, alpha: 1)
            for y in [l.topY, l.bottomY] {
                let r = 6.5 * s
                UIColor.white.setFill()
                UIBezierPath(ovalIn: CGRect(x: cx - r, y: y - r, width: r * 2, height: r * 2)).fill()
                let r2 = 3.0 * s
                accent.setFill()
                UIBezierPath(ovalIn: CGRect(x: cx - r2, y: y - r2, width: r2 * 2, height: r2 * 2)).fill()
            }
            let pillW = 108 * s, pillH = 36 * s
            let labelY = max(pillH / 2 + 8 * s, l.topY - 30 * s)
            let rect = CGRect(x: cx - pillW / 2, y: labelY - pillH / 2, width: pillW, height: pillH)
            UIColor.white.withAlphaComponent(0.96).setFill()
            UIBezierPath(roundedRect: rect, cornerRadius: pillH / 2).fill()
            let text = "\(l.cm) cm" as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 18 * s, weight: .bold),
                .foregroundColor: UIColor.black
            ]
            let ts = text.size(withAttributes: attrs)
            text.draw(at: CGPoint(x: cx - ts.width / 2, y: labelY - ts.height / 2), withAttributes: attrs)
        }
    }
}

private enum HeightState: Equatable {
    case frame, steady, depth, floor, checking, unsupported, denied, failure, done(Float)
    var canRetry: Bool {
        switch self {
        case .failure, .done, .depth, .steady, .floor, .checking: return true
        default: return false
        }
    }
}

// Live diagnostics for the optional Developer mode overlay.
private struct HeightDebug: Equatable {
    var state = "starting"
    var pose = "no person"
    var points = "-"
    var estimate = "-"
    var height = "-"
    var samples = "0/5"
    var depth = "-"
    var fps = "-"
    var device = "-"
    var calib = "-"
    var spread = "-"
    var marks: [Mark] = []
    var humanBox: CGRect? = nil
    var humanConf: Float = 0
    struct Mark: Equatable { var name: String; var x: Double; var y: Double }
}

private final class HeightPreview: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}

private final class HeightSnapshotStore: ObservableObject {
    var latestImage: UIImage?
}

private struct HeightCamera: UIViewRepresentable {
    @Binding var status: HeightState
    @Binding var debug: HeightDebug
    let store: HeightSnapshotStore
    let test: Bool
    let front: Bool
    func makeCoordinator() -> HeightCapture {
        HeightCapture($status, debug: $debug, store: store, test: test, front: front)
    }
    func makeUIView(context: Context) -> HeightPreview {
        let view = HeightPreview()
        view.preview.videoGravity = .resizeAspectFill
        view.preview.session = context.coordinator.session
        context.coordinator.start()
        return view
    }
    func updateUIView(_ view: HeightPreview, context: Context) {}
    static func dismantleUIView(_ view: HeightPreview, coordinator: HeightCapture) {
        coordinator.stop()
        view.preview.session = nil
    }
}

private final class HeightCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureDataOutputSynchronizerDelegate {
    private let test: Bool
    private let useFront: Bool
    private var sync: AVCaptureDataOutputSynchronizer?
    private let motion = CMMotionManager()
    private var standing = StandingHeightWindow()
    let session = AVCaptureSession()
    private static let captureQueue = DispatchQueue(label: "ruler.height", qos: .userInitiated)
    private var queue: DispatchQueue { Self.captureQueue }
    private let video = AVCaptureVideoDataOutput()
    private let depth = AVCaptureDepthDataOutput()
    private var samples = HeightSamples()
    private var active = true // main queue only
    private var locked = false
    private var lastFrame = -Double.infinity
    private var deviceInfo = "-"
    private let status: Binding<HeightState>
    private let debug: Binding<HeightDebug>
    private let store: HeightSnapshotStore
    init(_ status: Binding<HeightState>, debug: Binding<HeightDebug>, store: HeightSnapshotStore, test: Bool, front: Bool) {
        self.test = test
        self.useFront = test && front
        self.status = status
        self.debug = debug
        self.store = store
        super.init()
    }

    private func publish(_ value: HeightState) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.active else { return }
            self.status.wrappedValue = value
            self.debug.wrappedValue.state = ["frame":"等全身入镜","steady":"站直别动","floor":"等脚下地面","checking":"复核中","depth":"没测到深度","unsupported":"不支持","denied":"没相机权限","failure":"相机不可用"].first { String(describing: value).hasPrefix($0.key) }?.value ?? "已测出"
        }
    }

    private func updateDebug(_ value: HeightDebug) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.active else { return }
            var updated = value
            updated.state = self.debug.wrappedValue.state
            self.debug.wrappedValue = updated
        }
    }

    func start() {
        // 人形框只看画面不用雷达（构建 76）：测试模式可切前置
        let camera = useFront
            ? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
            : AVCaptureDevice.default(.builtInLiDARDepthCamera, for: .video, position: .back)
        guard let camera else { publish(.unsupported); return }
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async {
                guard let self, self.active else { return }
                guard granted else { self.publish(.denied); return }
                self.queue.async { self.configure(camera) }
            }
        }
    }

    func stop() {
        active = false
        queue.async {
            self.locked = true
            self.motion.stopDeviceMotionUpdates()
            self.sync?.setDelegate(nil, queue: nil)
            self.sync = nil
            self.video.setSampleBufferDelegate(nil, queue: nil)
            self.depth.setDelegate(nil, callbackQueue: nil)
            self.session.stopRunning()
        }
    }

    private func configure(_ camera: AVCaptureDevice) {
        guard let input = try? AVCaptureDeviceInput(device: camera),
              session.canAddInput(input) else { publish(.failure); return }
        session.beginConfiguration()
        session.addInput(input)
        // 前置测试：只要画面，不要深度（构建 76）
        if camera.position == .front {
            video.alwaysDiscardsLateVideoFrames = true
            guard session.canAddOutput(video) else {
                session.commitConfiguration(); publish(.failure); return
            }
            session.addOutput(video)
            session.commitConfiguration()
            video.setSampleBufferDelegate(self, queue: queue)
            session.startRunning()
            return
        }
        if session.canSetSessionPreset(.inputPriority) { session.sessionPreset = .inputPriority }
        let formats = camera.formats.filter {
            CMVideoFormatDescriptionGetDimensions($0.formatDescription).width <= 1280 &&
            !$0.supportedDepthDataFormats.isEmpty && !$0.isVideoBinned
        }
        guard let format = formats.last,
              let map = format.supportedDepthDataFormats.last(where: {
                  CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_DepthFloat16
              }) ?? format.supportedDepthDataFormats.last else {
            session.commitConfiguration(); publish(.unsupported); return
        }
        let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        deviceInfo = "\(UIDevice.current.model) \(dims.width)x\(dims.height) LiDAR"
        do {
            try camera.lockForConfiguration()
            camera.activeFormat = format
            camera.activeDepthDataFormat = map
            camera.unlockForConfiguration()
        } catch { session.commitConfiguration(); publish(.failure); return }
        video.alwaysDiscardsLateVideoFrames = true
        depth.alwaysDiscardsLateDepthData = true
        // LiDAR depth on clothing is sparse; filtering fills holes so Vision is more
        // likely to get usable depth on the body and return a measured height.
        depth.isFilteringEnabled = true
        for output in [video as AVCaptureOutput, depth as AVCaptureOutput] {
            guard session.canAddOutput(output) else {
                session.commitConfiguration(); publish(.failure); return
            }
            session.addOutput(output)
        }
        if let c = video.connection(with: .video), c.isCameraIntrinsicMatrixDeliverySupported {
            c.isCameraIntrinsicMatrixDeliveryEnabled = true
        }
        session.commitConfiguration()
        if !test {
            guard motion.isDeviceMotionAvailable else { publish(.failure); return }
            motion.deviceMotionUpdateInterval = 1.0 / 60
            motion.startDeviceMotionUpdates()
            // 以较慢的深度流为主时钟；只处理同一采集时刻的画面，不复用上次深度。
            let pair = AVCaptureDataOutputSynchronizer(dataOutputs: [depth, video])
            sync = pair
            pair.setDelegate(self, queue: queue)
        } else {
            video.setSampleBufferDelegate(self, queue: queue)
        }
        session.startRunning()
        if !session.isRunning { motion.stopDeviceMotionUpdates(); publish(.failure) }
    }

    func dataOutputSynchronizer(_ synchronizer: AVCaptureDataOutputSynchronizer,
                                didOutput data: AVCaptureSynchronizedDataCollection) {
        guard !locked, synchronizer === sync else { return }
        guard let image = data.synchronizedData(for: video) as? AVCaptureSynchronizedSampleBufferData,
              !image.sampleBufferWasDropped,
              let lidar = data.synchronizedData(for: depth) as? AVCaptureSynchronizedDepthData,
              !lidar.depthDataWasDropped else {
            if CACurrentMediaTime() - lastFrame > 1.5 { standing = StandingHeightWindow(); publish(.depth) }
            return
        }
        process(image.sampleBuffer, paired: lidar.depthData)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        process(sampleBuffer, paired: nil)
    }

    private func process(_ sampleBuffer: CMSampleBuffer, paired: AVDepthData?) {
        let time = CACurrentMediaTime()
        guard !locked, time - lastFrame >= 0.25 else { return }
        // 留住最近一帧正确朝上的画面，测完后用来合成快照（构建 138）。
        if let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) {
            store.latestImage = UIImage(ciImage: CIImage(cvPixelBuffer: pixelBuffer).oriented(.right))
        }
        let motionSample = motion.deviceMotion
        let interval = lastFrame == -.infinity ? 0 : time - lastFrame
        lastFrame = time
        var d = HeightDebug()
        d.device = deviceInfo
        // 人形框测试（构建 75）：后置摄像头，单独判有没有人
        if test {
            let rectReq = VNDetectHumanRectanglesRequest()
            rectReq.upperBodyOnly = false
            let rh = VNImageRequestHandler(cmSampleBuffer: sampleBuffer, orientation: .right, options: [:])
            try? rh.perform([rectReq])
            if let best = rectReq.results?.max(by: { $0.confidence < $1.confidence }) {
                d.humanBox = best.boundingBox; d.humanConf = best.confidence
            }
            d.pose = d.humanBox == nil ? "人形框：没人" : "人形框：有人"
            updateDebug(d); return
        }
        d.depth = "正常"
        d.fps = interval > 0 ? String(format: "%.1f/s", 1 / interval) : "-"
        d.samples = samples.values.map { String(format: "%.0f", Double($0 * 100)) }.joined(separator: " ") + "  (\(samples.count)/5)"
        d.spread = samples.count > 0 ? String(format: "%.1f", Double(samples.spread * 100)) : "-"
        guard let depthData = paired else {
            d.depth = "等深度"; publish(.depth); updateDebug(d); return
        }
        d.calib = depthData.cameraCalibrationData == nil ? "无" : "有"
        let request = VNDetectHumanBodyPose3DRequest()
        let handler = VNImageRequestHandler(cmSampleBuffer: sampleBuffer,
            depthData: depthData, orientation: .right, options: [:])
        func retry(_ state: HeightState, _ reason: String) {
            standing = StandingHeightWindow()
            d.pose = reason; d.samples = "0/5"; d.height = "-"
            publish(state); updateDebug(d)
        }
        guard let motionSample else { retry(.steady, "等待重力方向"); return }
        let rotation = motionSample.rotationRate
        guard max(abs(rotation.x), abs(rotation.y), abs(rotation.z)) < 0.35 else {
            retry(.steady, "请握稳手机"); return
        }
        let rectReq = VNDetectHumanRectanglesRequest()
        rectReq.upperBodyOnly = false
        let rh = VNImageRequestHandler(cmSampleBuffer: sampleBuffer, orientation: .right, options: [:])
        try? rh.perform([rectReq])
        guard let people = rectReq.results?.filter({ $0.confidence > 0.5 }), people.count == 1,
              let bestRect = people.first else { retry(.frame, "请只让一个人入镜"); return }
        let box = bestRect.boundingBox
        d.humanBox = box; d.humanConf = bestRect.confidence
        let segmentation = VNGeneratePersonSegmentationRequest()
        segmentation.qualityLevel = .balanced
        segmentation.outputPixelFormat = kCVPixelFormatType_OneComponent8
        do { try handler.perform([request, segmentation]) }
        catch { retry(.depth, "等待有效的同步画面"); return }
        d.pose = request.results?.isEmpty == false ? "识别到人" : "没识别到人"
        guard let pose = request.results?.first,
              let head = try? pose.pointInImage(.topHead),
              let left = try? pose.pointInImage(.leftAnkle),
              let right = try? pose.pointInImage(.rightAnkle) else {
            retry(.frame, "请完整露出头和双脚"); return
        }
        d.marks = [("头", head), ("左脚", left), ("右脚", right)].map {
            HeightDebug.Mark(name: $0.0, x: Double($0.1.x), y: Double($0.1.y))
        }
        d.points = String(format: "h %.2f,%.2f  l %.2f,%.2f  r %.2f,%.2f",
                          Double(head.x), Double(head.y), Double(left.x), Double(left.y),
                          Double(right.x), Double(right.y))
        let vision: Float? = pose.heightEstimation == .measured ? pose.bodyHeight : nil
        d.estimate = vision.map { String(format: "骨骼 %.0f cm", Double($0 * 100)) } ?? "无骨骼实测"
        let pointsInFrame: Bool = [head, left, right].allSatisfy { (point: VNPoint) -> Bool in
            point.x > 0 && point.x < 1 && point.y > 0.01 && point.y < 0.995
        }
        guard pointsInFrame, head.y > max(left.y, right.y) else {
            retry(.frame, "请完整露出头和双脚"); return
        }
        // 框内比例把关（构建 91）：头贴框顶、脚贴框底、跨度占框高六成以上，
        // 框角落里的小人三维点不算
        let boxH = box.height
        let headInBox = head.y > box.maxY - boxH * 0.25 && head.y < box.maxY + boxH * 0.1
        let feetInBox = min(left.y, right.y) < box.minY + boxH * 0.25
        let spanOK = (head.y - min(left.y, right.y)) > boxH * 0.6
        let xInBox = [head, left, right].allSatisfy { $0.x > box.minX - box.width * 0.2 && $0.x < box.maxX + box.width * 0.2 }
        guard headInBox, feetInBox, spanOK, xInBox, boxH > 0.28,
              let mask = segmentation.results?.first?.pixelBuffer else {
            retry(.frame, "请站直并露出双脚"); return
        }
        let g = motionSample.gravity
        let gravity = SIMD3(Float(g.x), Float(g.y), Float(g.z))
        let reading: StandingHeight.Reading
        do {
            reading = try measureStanding(mask: mask, depth: depthData, box: box,
                head: CGPoint(x: head.x, y: head.y), left: CGPoint(x: left.x, y: left.y),
                right: CGPoint(x: right.x, y: right.y), gravity: gravity)
        } catch is MissingPose { retry(.frame, "请完整露出头顶、双脚和脚下地面"); return }
        catch { retry(.floor, "请对准脚边平坦地面，保持手机稳定"); return }
        let result = standing.add(reading, vision: vision, time: time)
        d.pose = standing.verifying ? "正在复核地面与头顶" : "头顶至地面"
        d.samples = "\(standing.values.count)/\(standing.required)"
        d.spread = String(format: "%.1f", Double(standing.spread * 100))
        d.height = result.map { String(format: "%.1f cm", Double($0 * 100)) } ?? "复核中"
        if let result {
            locked = true; motion.stopDeviceMotionUpdates()
            publish(.done(result)); session.stopRunning()
        } else { publish(standing.verifying ? .checking : .steady) }
        updateDebug(d)
    }

}

private extension HeightCapture {
    struct MissingDepth: Error {}
    struct MissingPose: Error {}

    func measureStanding(mask: CVPixelBuffer, depth: AVDepthData, box: CGRect, head: CGPoint,
                         left: CGPoint, right: CGPoint, gravity: SIMD3<Float>) throws -> StandingHeight.Reading {
        guard let calibration = depth.cameraCalibrationData,
              CVPixelBufferGetPixelFormatType(mask) == kCVPixelFormatType_OneComponent8,
              CVPixelBufferLockBaseAddress(mask, .readOnly) == kCVReturnSuccess else { throw MissingDepth() }
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        let mw = CVPixelBufferGetWidth(mask), mh = CVPixelBufferGetHeight(mask)
        let maskStride = CVPixelBufferGetBytesPerRow(mask)
        guard let pixels = CVPixelBufferGetBaseAddress(mask), mw > 0, mh > 0 else { throw MissingPose() }
        let w = min(mw, mh), h = max(mw, mh)
        func person(_ x: Int, _ y: Int) -> Bool {
            guard x >= 0, y >= 0, x < w, y < h else { return false }
            let offset = mw <= mh ? y * maskStride + x : (mh - 1 - x) * maskStride + y
            return pixels.load(fromByteOffset: offset, as: UInt8.self) > 127
        }
        func inside(_ p: CGPoint) -> Bool { person(Int(p.x * CGFloat(w)), Int((1 - p.y) * CGFloat(h))) }
        let foot = left.y < right.y ? left : right
        let radius = min(0.11, max(0.04, box.width * 0.24))
        guard let top = StandingHeight.edge(width: w, height: h, around: head, radius: radius,
                                           top: true, foreground: person),
              let sole = StandingHeight.edge(width: w, height: h, around: foot, radius: radius,
                                            top: false, foreground: person),
              top.y < 0.994, sole.y > 0.03, abs(top.y - head.y) < box.height * 0.09,
              sole.y <= foot.y + 0.01, abs(left.y - right.y) < box.height * 0.085 else { throw MissingPose() }
        let map = depth.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32).depthDataMap
        let dw = CVPixelBufferGetWidth(map), dh = CVPixelBufferGetHeight(map)
        guard dw > dh, dh > 0, CVPixelBufferGetPixelFormatType(map) == kCVPixelFormatType_DepthFloat32,
              CVPixelBufferLockBaseAddress(map, .readOnly) == kCVReturnSuccess else { throw MissingDepth() }
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(map) else { throw MissingDepth() }
        let row = CVPixelBufferGetBytesPerRow(map)
        let size = CGSize(width: dw, height: dh)
        let k = scaledDepthIntrinsics(cameraIntrinsics: calibration.intrinsicMatrix,
                                      imageSize: calibration.intrinsicMatrixReferenceDimensions, depthSize: size)
        func z(_ x: Int, _ y: Int) -> Float? {
            guard x >= 0, y >= 0, x < dw, y < dh else { return nil }
            let v = base.load(fromByteOffset: y * row + x * MemoryLayout<Float>.stride, as: Float.self)
            return v.isFinite && v > 0.25 && v <= 4.5 ? v : nil
        }
        func portrait(_ x: Int, _ y: Int) -> CGPoint {
            CGPoint(x: 1 - (CGFloat(y) + 0.5) / size.height, y: 1 - (CGFloat(x) + 0.5) / size.width)
        }
        // 用轮廓内侧的小片前景测距，反投影仍使用真正的头顶边缘，避免采到墙面。
        func surface(_ p: CGPoint, inset: CGFloat) throws -> SIMD3<Float> {
            let pixel = BodyGeometry.pixel(p, size: size)
            let cx = Int(pixel.x + inset * size.width), cy = Int(pixel.y)
            var values: [Float] = []
            for x in (cx - 2)...(cx + 2) {
                for y in (cy - 2)...(cy + 2) where inside(portrait(x, y)) {
                    if let value = z(x, y) { values.append(value) }
                }
            }
            guard let depth = BodyGeometry.depth(values, near: nil) else { throw MissingDepth() }
            return BodyGeometry.position(pixel, z: depth, k: k)
        }
        let crown = try surface(top, inset: max(0.018 * box.height, 2.5 / size.width))
        let ankle = try surface(foot, inset: -0.009 * box.height)
        // 脚前两条不同距离的地面采样带，剔除鞋和人体；高度不一致时不锁定。
        let origin = BodyGeometry.pixel(sole, size: size)
        let gap = max(3, Int(min(0.025 * box.height, sole.y * 0.35) * size.width))
        let half = max(5, Int(min(0.15, box.width * 0.55) * size.height))
        func ground(_ offset: Int) -> [SIMD3<Float>] {
            var points: [SIMD3<Float>] = []
            let cx = Int(origin.x) + offset, cy = Int(origin.y)
            for x in (cx - 1)...(cx + 1) {
                for y in stride(from: cy - half, through: cy + half, by: max(1, half / 10)) {
                    guard let value = z(x, y), !inside(portrait(x, y)) else { continue }
                    let p = CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)
                    points.append(BodyGeometry.position(p, z: value, k: k))
                }
            }
            return points
        }
        guard let result = StandingHeight.solve(crown: crown, ankle: ankle, nearFloor: ground(gap * 2),
                                                farFloor: ground(gap), gravity: gravity) else { throw MissingDepth() }
        return result
    }

}

// MARK: - 轮廓测身高（构建 77）：人体分割轮廓头顶/脚底 + 雷达深度实测
import Vision
import CoreMotion

struct ContourHeightView: View {
    @AppStorage("developerMode") private var developerMode = false
    @State private var info = "站到画面里，头脚都要入镜"
    @State private var result: Double? = nil
    @State private var samples: [Double] = []
    @State private var topMark: CGPoint? = nil
    @State private var bottomMark: CGPoint? = nil
    @State private var maskImage: UIImage? = nil
    @State private var contourFront = false
    @State private var frozenFrame: UIImage? = nil
    @State private var contourBox: CGRect? = nil
    @State private var generation = 0

    var body: some View {
        ZStack {
            ContourPreview(info: $info, result: $result, samples: $samples,
                           topMark: $topMark, bottomMark: $bottomMark, maskImage: $maskImage,
                           frozenFrame: $frozenFrame, contourBox: $contourBox, front: contourFront)
                .id(generation).ignoresSafeArea()
            // 测完定格（构建 89）：锁定帧画面停在屏幕上，轮廓压在上面
            if let frozenFrame {
                GeometryReader { geo in
                    Image(uiImage: frozenFrame).resizable()
                        .aspectRatio(720.0 / 1280.0, contentMode: .fill)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                }
                .ignoresSafeArea().allowsHitTesting(false)
            }
            // 轮廓标出（构建 78）：人以外压暗半透明，轮廓一眼可见；锁定后是中位数那帧
            if let maskImage {
                GeometryReader { geo in
                    Image(uiImage: maskImage).resizable()
                        .aspectRatio(720.0 / 1280.0, contentMode: .fill)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                }
                .ignoresSafeArea().allowsHitTesting(false)
            }
            if developerMode, let box = contourBox {
                Canvas { ctx, size in
                    let iw: CGFloat = 720, ih: CGFloat = 1280
                    let scale = max(size.width / iw, size.height / ih)
                    let ox = (size.width - iw * scale) / 2, oy = (size.height - ih * scale) / 2
                    let bx = contourFront ? 1 - box.maxX : box.minX
                    let r = CGRect(x: ox + bx * iw * scale, y: oy + (1 - box.maxY) * ih * scale,
                                   width: box.width * iw * scale, height: box.height * ih * scale)
                    ctx.stroke(Path(r), with: .color(.green), lineWidth: 3)
                }.ignoresSafeArea().allowsHitTesting(false)
            }
            // 定格后身高尺（构建 92）：人旁边宽的一侧画竖尺+身高标注
            if let result, let t = topMark, let b = bottomMark {
                Canvas { ctx, size in
                    let iw: CGFloat = 720, ih: CGFloat = 1280
                    let scale = max(size.width / iw, size.height / ih)
                    let ox = (size.width - iw * scale) / 2, oy = (size.height - ih * scale) / 2
                    func pt(_ p: CGPoint) -> CGPoint {
                        CGPoint(x: ox + p.x * iw * scale, y: oy + (1 - p.y) * ih * scale)
                    }
                    let top = pt(t), bot = pt(b)
                    let midX = (top.x + bot.x) / 2
                    let rulerX = midX < size.width / 2 ? min(size.width - 56, midX + 110) : max(56, midX - 110)
                    var line = Path()
                    line.move(to: CGPoint(x: rulerX, y: top.y))
                    line.addLine(to: CGPoint(x: rulerX, y: bot.y))
                    ctx.stroke(line, with: .color(.yellow), lineWidth: 3)
                    let totalCm = result * 100
                    let steps = max(1, Int(totalCm / 10))
                    for i in 0...steps {
                        let frac = Double(i * 10) / totalCm
                        guard frac <= 1 else { break }
                        let y = bot.y - (bot.y - top.y) * frac
                        var tick = Path()
                        tick.move(to: CGPoint(x: rulerX - 8, y: y))
                        tick.addLine(to: CGPoint(x: rulerX + 8, y: y))
                        ctx.stroke(tick, with: .color(.yellow), lineWidth: 2)
                        ctx.draw(Text("\(i * 10)").font(.system(size: 11, weight: .bold)).foregroundStyle(.yellow),
                                 at: CGPoint(x: rulerX + (rulerX < size.width / 2 ? 26 : -26), y: y))
                    }
                    ctx.draw(Text(String(format: "%.0f cm", totalCm))
                                .font(.system(size: 22, weight: .bold)).foregroundStyle(.yellow),
                             at: CGPoint(x: rulerX, y: top.y - 22))
                }.ignoresSafeArea().allowsHitTesting(false)
            }
            if developerMode {
                Canvas { ctx, size in
                    func pt(_ p: CGPoint) -> CGPoint {
                        let iw: CGFloat = 720, ih: CGFloat = 1280
                        let scale = max(size.width / iw, size.height / ih)
                        let ox = (size.width - iw * scale) / 2, oy = (size.height - ih * scale) / 2
                        return CGPoint(x: ox + p.x * iw * scale, y: oy + (1 - p.y) * ih * scale)
                    }
                    if let t = topMark, let b = bottomMark {
                        var line = Path(); line.move(to: pt(t)); line.addLine(to: pt(b))
                        ctx.stroke(line, with: .color(.yellow), lineWidth: 2)
                        for (p, name) in [(t, "头顶"), (b, "脚底")] {
                            let q = pt(p)
                            ctx.fill(Path(ellipseIn: CGRect(x: q.x - 7, y: q.y - 7, width: 14, height: 14)), with: .color(.red))
                            ctx.draw(Text(name).font(.system(size: 14, weight: .bold)).foregroundStyle(.yellow),
                                     at: CGPoint(x: q.x + 34, y: q.y))
                        }
                    }
                }.ignoresSafeArea().allowsHitTesting(false)
            }
            VStack {
                Spacer()
                VStack(spacing: 8) {
                    if let result {
                        Text(String(format: "%.0f cm", result * 100)).font(.largeTitle.bold())
                        Text("轮廓实测（5 次中位数）")
                    } else {
                        Text(info)
                        if !samples.isEmpty {
                            Text("采样 " + samples.map { String(format: "%.0f", $0 * 100) }.joined(separator: " ") + " (\(samples.count)/5)")
                                .font(.system(.body, design: .monospaced))
                        }
                    }
                    HStack {
                        Button("重新测量") { result = nil; samples = []; maskImage = nil; frozenFrame = nil; generation += 1 }
                        Button(contourFront ? "前置（点切后置）" : "后置（点切前置）") {
                            contourFront.toggle()
                            UserDefaults.standard.set(contourFront, forKey: "contourFront")
                            result = nil; samples = []; maskImage = nil; frozenFrame = nil; generation += 1
                        }
                    }
                        .buttonStyle(.borderedProminent).tint(.yellow).foregroundStyle(.black)
                }
                .multilineTextAlignment(.center).foregroundStyle(.white)
                .padding().background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 18))
                .padding()
            }
        }
        .navigationTitle("轮廓测身高").navigationBarTitleDisplayMode(.inline)
    }
}

private struct ContourPreview: UIViewRepresentable {
    @Binding var info: String
    @Binding var result: Double?
    @Binding var samples: [Double]
    @Binding var topMark: CGPoint?
    @Binding var bottomMark: CGPoint?
    @Binding var maskImage: UIImage?
    @Binding var frozenFrame: UIImage?
    @Binding var contourBox: CGRect?
    let front: Bool
    func makeCoordinator() -> ContourCapture {
        ContourCapture(info: $info, result: $result, samples: $samples, topMark: $topMark, bottomMark: $bottomMark, maskImage: $maskImage, frozenFrame: $frozenFrame, contourBox: $contourBox, front: front)
    }
    func makeUIView(context: Context) -> HeightPreview {
        let view = HeightPreview()
        view.preview.videoGravity = .resizeAspectFill
        view.preview.session = context.coordinator.session
        context.coordinator.start()
        return view
    }
    func updateUIView(_ view: HeightPreview, context: Context) {}
    static func dismantleUIView(_ view: HeightPreview, coordinator: ContourCapture) {
        coordinator.stop(); view.preview.session = nil
    }
}

private final class ContourCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureDepthDataOutputDelegate {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "ruler.contour", qos: .userInitiated)
    private let video = AVCaptureVideoDataOutput()
    private let depth = AVCaptureDepthDataOutput()
    private var latestDepth: AVDepthData?
    private var latestDepthTime = -Double.infinity
    private var lastFrame = -Double.infinity
    private var readings: [Double] = []
    private var locked = false
    private var active = true
    private let motion = CMMotionManager()
    private let info: Binding<String>
    private let result: Binding<Double?>
    private let samples: Binding<[Double]>
    private let topMark: Binding<CGPoint?>
    private let bottomMark: Binding<CGPoint?>
    private let maskImage: Binding<UIImage?>
    private var masks: [UIImage?] = []
    private let front: Bool
    private let frozenFrame: Binding<UIImage?>
    private let contourBox: Binding<CGRect?>
    private var lastFrameImage: UIImage?

    init(info: Binding<String>, result: Binding<Double?>, samples: Binding<[Double]>,
         topMark: Binding<CGPoint?>, bottomMark: Binding<CGPoint?>, maskImage: Binding<UIImage?>,
         frozenFrame: Binding<UIImage?>, contourBox: Binding<CGRect?>, front: Bool) {
        self.info = info; self.result = result; self.samples = samples
        self.topMark = topMark; self.bottomMark = bottomMark; self.maskImage = maskImage
        self.frozenFrame = frozenFrame
        self.contourBox = contourBox
        self.front = front
        super.init()
    }

    // 轮廓图：人以外黑色半透明，人以内透明
    private func makeMaskImage(_ mask: CVPixelBuffer) -> UIImage? {
        CVPixelBufferLockBaseAddress(mask, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        let w = CVPixelBufferGetWidth(mask), h = CVPixelBufferGetHeight(mask)
        let stride = CVPixelBufferGetBytesPerRow(mask)
        guard let base = CVPixelBufferGetBaseAddress(mask) else { return nil }
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        func rawPerson(_ x: Int, _ y: Int) -> Bool {
            guard x >= 0, x < w, y >= 0, y < h else { return false }
            return base.advanced(by: y * stride + x).assumingMemoryBound(to: UInt8.self).pointee > 127
        }
        func isPerson(_ x: Int, _ y: Int) -> Bool {
            guard rawPerson(x, y) else { return false }
            var n = 0
            for dy in -2...2 { for dx in -2...2 where rawPerson(x + dx, y + dy) { n += 1 } }
            return n >= 12 // 孤立噪点（花斑）不算人
        }
        for y in 0..<h {
            for x in 0..<w where isPerson(x, y) {
                // 边界像素画黄线（加粗：邻域 2 像素内有非人）
                let edge = !isPerson(x - 2, y) || !isPerson(x + 2, y) || !isPerson(x, y - 2) || !isPerson(x, y + 2)
                if edge {
                    let i = (y * w + x) * 4
                    rgba[i] = 255; rgba[i + 1] = 220; rgba[i + 2] = 0; rgba[i + 3] = 255
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let cg = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                               bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return nil }
        return UIImage(cgImage: cg, scale: 1, orientation: front ? .upMirrored : .up)
    }

    func start() {
        motion.deviceMotionUpdateInterval = 1.0 / 30
        motion.startDeviceMotionUpdates()
        let camera = front
            ? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
            : AVCaptureDevice.default(.builtInLiDARDepthCamera, for: .video, position: .back)
        guard let camera else { publish(info: "摄像头不可用"); return }
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            guard let self, granted else { self?.publish(info: "没相机权限"); return }
            self.queue.async { self.configure(camera) }
        }
    }

    func stop() {
        active = false
        motion.stopDeviceMotionUpdates()
        queue.async {
            self.locked = true
            self.video.setSampleBufferDelegate(nil, queue: nil)
            self.depth.setDelegate(nil, callbackQueue: nil)
            self.session.stopRunning()
        }
    }

    private func configure(_ camera: AVCaptureDevice) {
        guard let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input)
        else { publish(info: "相机不可用"); return }
        session.beginConfiguration()
        session.addInput(input)
        if camera.position == .front {
            video.alwaysDiscardsLateVideoFrames = true
            guard session.canAddOutput(video) else {
                session.commitConfiguration(); publish(info: "相机不可用"); return
            }
            session.addOutput(video)
            session.commitConfiguration()
            video.setSampleBufferDelegate(self, queue: queue)
            session.startRunning()
            return
        }
        if session.canSetSessionPreset(.inputPriority) { session.sessionPreset = .inputPriority }
        let formats = camera.formats.filter {
            CMVideoFormatDescriptionGetDimensions($0.formatDescription).width <= 1280 &&
            !$0.supportedDepthDataFormats.isEmpty && !$0.isVideoBinned
        }
        guard let format = formats.last,
              let map = format.supportedDepthDataFormats.last(where: {
                  CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_DepthFloat16
              }) ?? format.supportedDepthDataFormats.last else {
            session.commitConfiguration(); publish(info: "不支持"); return
        }
        do {
            try camera.lockForConfiguration()
            camera.activeFormat = format
            camera.activeDepthDataFormat = map
            camera.unlockForConfiguration()
        } catch { session.commitConfiguration(); publish(info: "相机不可用"); return }
        video.alwaysDiscardsLateVideoFrames = true
        depth.alwaysDiscardsLateDepthData = true
        depth.isFilteringEnabled = true
        for output in [video as AVCaptureOutput, depth as AVCaptureOutput] {
            guard session.canAddOutput(output) else {
                session.commitConfiguration(); publish(info: "相机不可用"); return
            }
            session.addOutput(output)
        }
        session.commitConfiguration()
        video.setSampleBufferDelegate(self, queue: queue)
        depth.setDelegate(self, callbackQueue: queue)
        session.startRunning()
    }

    func depthDataOutput(_ output: AVCaptureDepthDataOutput, didOutput depthData: AVDepthData,
                         timestamp: CMTime, connection: AVCaptureConnection) {
        latestDepth = depthData
        latestDepthTime = CACurrentMediaTime()
    }

    private func publish(info text: String? = nil, top: CGPoint? = nil, bottom: CGPoint? = nil) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.active else { return }
            if let text { self.info.wrappedValue = text }
            self.topMark.wrappedValue = top
            self.bottomMark.wrappedValue = bottom
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        let time = CACurrentMediaTime()
        guard !locked, time - lastFrame >= 0.25 else { return }
        lastFrame = time
        // 人形框前置把关（构建 93）
        let rectReq = VNDetectHumanRectanglesRequest()
        rectReq.upperBodyOnly = false
        let rh = VNImageRequestHandler(cmSampleBuffer: sampleBuffer, orientation: .right, options: [:])
        try? rh.perform([rectReq])
        guard let bestBox = rectReq.results?.max(by: { $0.confidence < $1.confidence })?.boundingBox else {
            DispatchQueue.main.async { [weak self] in self?.contourBox.wrappedValue = nil }
            publish(info: "没识别到人"); return
        }
        DispatchQueue.main.async { [weak self] in self?.contourBox.wrappedValue = bestBox }
        if front {
            let seg = VNGeneratePersonSegmentationRequest()
            seg.qualityLevel = .balanced
            seg.outputPixelFormat = kCVPixelFormatType_OneComponent8
            let handler = VNImageRequestHandler(cmSampleBuffer: sampleBuffer, orientation: .right, options: [:])
            try? handler.perform([seg])
            if let mask = seg.results?.first?.pixelBuffer, let img = makeMaskImage(mask) {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.active else { return }
                    self.maskImage.wrappedValue = img
                    self.info.wrappedValue = "前置只描轮廓，测高请切后置"
                }
            } else {
                publish(info: "没识别到人")
            }
            return
        }
        guard let depthData = latestDepth, time - latestDepthTime <= 0.5,
              let calib = depthData.cameraCalibrationData else {
            publish(info: "等深度…"); return
        }
        // 人体分割轮廓
        let seg = VNGeneratePersonSegmentationRequest()
        seg.qualityLevel = .balanced
        seg.outputPixelFormat = kCVPixelFormatType_OneComponent8
        let handler = VNImageRequestHandler(cmSampleBuffer: sampleBuffer, orientation: .right, options: [:])
        try? handler.perform([seg])
        guard let mask = seg.results?.first?.pixelBuffer else {
            publish(info: "没识别到人"); return
        }
        // 轮廓最高/最低行（每行至少 3 个像素算数，防噪点）
        CVPixelBufferLockBaseAddress(mask, .readOnly)
        let mw = CVPixelBufferGetWidth(mask), mh = CVPixelBufferGetHeight(mask)
        let stride = CVPixelBufferGetBytesPerRow(mask)
        guard let base = CVPixelBufferGetBaseAddress(mask) else {
            CVPixelBufferUnlockBaseAddress(mask, .readOnly); return
        }
        func rowInfo(_ y: Int) -> (count: Int, cx: Double) {
            var count = 0; var sum = 0
            let row = base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
            for x in 0..<mw where row[x] > 127 { count += 1; sum += x }
            return (count, count > 0 ? Double(sum) / Double(count) : 0)
        }
        var topY: Int? = nil, bottomY: Int? = nil
        var topX = 0.0, bottomX = 0.0
        for y in 0..<mh {
            let r = rowInfo(y)
            if r.count >= 3 { topY = y; topX = r.cx; break }
        }
        for y in (0..<mh).reversed() {
            let r = rowInfo(y)
            if r.count >= 3 { bottomY = y; bottomX = r.cx; break }
        }
        CVPixelBufferUnlockBaseAddress(mask, .readOnly)
        guard let ty = topY, let by = bottomY, by > ty else {
            publish(info: "没识别到人"); return
        }
        // 归一化坐标（Vision: 原点左下）
        let topN = CGPoint(x: topX / Double(mw), y: 1 - Double(ty) / Double(mh))
        let botN = CGPoint(x: bottomX / Double(mw), y: 1 - Double(by) / Double(mh))
        guard topN.y < 0.995, botN.y > 0.005 else {
            publish(info: "头脚要完整入镜，退后一点", top: topN, bottom: botN); return
        }
        // 两点深度（深度图坐标系与画面同向，取 5x5 中位数）
        let dmap = depthData.depthDataMap
        CVPixelBufferLockBaseAddress(dmap, .readOnly)
        let dw = CVPixelBufferGetWidth(dmap), dh = CVPixelBufferGetHeight(dmap)
        let dstride = CVPixelBufferGetBytesPerRow(dmap)
        let isFloat16 = CVPixelBufferGetPixelFormatType(dmap) == kCVPixelFormatType_DepthFloat16
        func depthAt(_ p: CGPoint) -> Double? {
            guard let dbase = CVPixelBufferGetBaseAddress(dmap) else { return nil }
            let cx = Int(p.x * Double(dw)), cy = Int((1 - p.y) * Double(dh))
            var vals: [Double] = []
            for dy in -2...2 { for dx in -2...2 {
                let x = min(max(cx + dx, 0), dw - 1), y = min(max(cy + dy, 0), dh - 1)
                let v: Double
                if isFloat16 {
                    let ptr = dbase.advanced(by: y * dstride + x * 2).assumingMemoryBound(to: Float16.self)
                    v = Double(ptr.pointee)
                } else {
                    let ptr = dbase.advanced(by: y * dstride + x * 4).assumingMemoryBound(to: Float32.self)
                    v = Double(ptr.pointee)
                }
                if v > 0.2, v < 8 { vals.append(v) }
            } }
            guard !vals.isEmpty else { return nil }
            return vals.sorted()[vals.count / 2]
        }
        let zt = depthAt(topN), zb = depthAt(botN)
        CVPixelBufferUnlockBaseAddress(dmap, .readOnly)
        guard let zt, let zb else {
            publish(info: "深度没测到，站近一点", top: topN, bottom: botN); return
        }
        // 超过 4.5 米深度不可靠，不采样（构建 87）
        guard zt < 4.5, zb < 4.5 else {
            publish(info: String(format: "太远了（%.1f 米），请站到 4 米内", max(zt, zb)), top: topN, bottom: botN); return
        }
        // 反投影到相机坐标（画面竖版：宽高互换，内参按参考尺寸缩放）
        let intr = calib.intrinsicMatrix
        let ref = calib.intrinsicMatrixReferenceDimensions
        // 竖版画面 720x1280：横版内参 fx/fy 互换后按参考尺寸缩放（构建 90 修正）
        let imgW = 720.0, imgH = 1280.0
        let fx = Double(intr.columns.1.y) * (imgW / Double(ref.height))
        let fy = Double(intr.columns.0.x) * (imgH / Double(ref.width))
        let cx0 = imgW / 2, cy0 = imgH / 2
        func unproject(_ p: CGPoint, _ z: Double) -> SIMD3<Double> {
            let px = Double(p.x) * imgW, py = (1 - Double(p.y)) * imgH
            return SIMD3((px - cx0) / fx * z, -(py - cy0) / fy * z, -z)
        }
        let pt = unproject(topN, zt), pb = unproject(botN, zb)
        // 竖直高度：差向量投影到重力反方向（相机坐标近似：用设备重力）
        var height = simd_length(pt - pb)
        if let g = motion.deviceMotion?.gravity {
            // 设备坐标到相机坐标近似：x 右、y 上、z 朝向观察者
            let up = SIMD3<Double>(-g.x, -g.y, -g.z)
            let len = simd_length(up)
            if len > 0.5 { height = abs(simd_dot(pt - pb, up / len)) }
        }
        guard height > 0.5, height < 2.5 else {
            publish(info: String(format: "读数不合理 %.0f cm", height * 100), top: topN, bottom: botN); return
        }
        readings.append(height)
        masks.append(makeMaskImage(mask))
        if let pb = CMSampleBufferGetImageBuffer(sampleBuffer) {
            let ci = CIImage(cvPixelBuffer: pb)
            if let cg = CIContext().createCGImage(ci, from: ci.extent) {
                lastFrameImage = UIImage(cgImage: cg, scale: 1, orientation: .right)
            }
        }
        if readings.count > 5 { readings.removeFirst(); masks.removeFirst() }
        let spread = (readings.max() ?? 0) - (readings.min() ?? 0)
        let snapshot = readings
        DispatchQueue.main.async { [weak self] in
            guard let self, self.active else { return }
            self.samples.wrappedValue = snapshot
            if let m = self.masks.last ?? nil { self.maskImage.wrappedValue = m }
            self.topMark.wrappedValue = topN
            self.bottomMark.wrappedValue = botN
            self.info.wrappedValue = "站直别动"
        }
        if readings.count == 5, spread <= 0.04 {
            locked = true
            session.stopRunning()
            let median = readings.sorted()[2]
            let frozen = lastFrameImage
            // 定格中位数那帧的轮廓（构建 78）
            let medianMask = masks[readings.firstIndex(of: median) ?? 2]
            DispatchQueue.main.async { [weak self] in
                guard let self, self.active else { return }
                self.result.wrappedValue = median
                if let frozen { self.frozenFrame.wrappedValue = frozen }
                if let medianMask { self.maskImage.wrappedValue = medianMask }
            }
        }
    }
}


// MARK: - 手动测身高 / 测物体（构建 103）：AR 尺式瞄点 + 大加号定点
import ARKit
import RealityKit

private func discEntity(radius: Float = 0.35) -> ModelEntity {
    // 明确使用透明混合，让靠近镜头的一段仍能看见衣服和脚面。
    var material = UnlitMaterial(color: .white)
    material.blending = .transparent(opacity: .init(floatLiteral: 0.30))
    let e = ModelEntity(mesh: .generateSphere(radius: radius), materials: [material])
    e.scale = SIMD3<Float>(1, 0.02, 1)
    return e
}
private func dotEntity(color: UIColor = .white) -> ModelEntity {
    ModelEntity(mesh: .generateSphere(radius: 0.01), materials: [UnlitMaterial(color: color)])
}
private func lineEntity(_ a: SIMD3<Float>, _ b: SIMD3<Float>, color: UIColor = .yellow) -> ModelEntity? {
    let len = simd_distance(a, b)
    guard len > 0.001 else { return nil }
    let e = ModelEntity(mesh: .generateBox(width: 0.004, height: 0.004, depth: len),
                        materials: [SimpleMaterial(color: color, isMetallic: false)])
    e.position = (a + b) / 2
    e.look(at: b, from: (a + b) / 2, relativeTo: nil)
    return e
}

/// 瞄点引擎：每帧中心射线找落点，描点圆盘贴在落点上（跟 AR 尺一样）
private final class AimEngine: NSObject, ARSessionDelegate {
    weak var arView: ARView?
    var onAim: ((SIMD3<Float>?) -> Void)?
    var cameraPos: SIMD3<Float> = .zero
    var cameraDir: SIMD3<Float> = SIMD3<Float>(0, 0, -1)
    private var aimDot: ModelEntity?
    private var anchor: AnchorEntity?
    func start(_ view: ARView) {
        arView = view
        view.automaticallyConfigureSession = false
        view.session.delegateQueue = .main
        view.session.delegate = self
        let config = ARWorldTrackingConfiguration()
        config.planeDetection = [.horizontal, .vertical]
        // 只遮住人身后的盘面；纯人像蒙版会连身前的部分一起抹掉。
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.personSegmentationWithDepth) {
            config.frameSemantics.insert(.personSegmentationWithDepth)
        }
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            config.sceneReconstruction = .mesh
            view.environment.sceneUnderstanding.options = [.occlusion]
        }
        view.session.run(config)
        let anchor = AnchorEntity(world: .zero)
        view.scene.addAnchor(anchor)
        self.anchor = anchor
        let dot = dotEntity(color: .white)
        dot.isEnabled = false
        anchor.addChild(dot)
        aimDot = dot
    }
    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard let arView else { return }
        let t = frame.camera.transform
        cameraPos = SIMD3<Float>(t.columns.3.x, t.columns.3.y, t.columns.3.z)
        cameraDir = -SIMD3<Float>(t.columns.2.x, t.columns.2.y, t.columns.2.z)
        let center = CGPoint(x: arView.bounds.midX, y: arView.bounds.midY)
        let hit = arView.raycast(from: center, allowing: .existingPlaneGeometry, alignment: .any).first
            ?? arView.raycast(from: center, allowing: .estimatedPlane, alignment: .any).first
        if let hit {
            let p = SIMD3<Float>(hit.worldTransform.columns.3.x, hit.worldTransform.columns.3.y, hit.worldTransform.columns.3.z)
            aimDot?.position = p
            aimDot?.isEnabled = true
            onAim?(p)
        } else {
            aimDot?.isEnabled = false
            onAim?(nil)
        }
    }
    func add(_ entity: Entity) { anchor?.addChild(entity) }
    func clear() {
        anchor?.children.forEach { if $0 !== aimDot { $0.removeFromParent() } }
    }
}

private struct AimARView: UIViewRepresentable {
    let engine: AimEngine
    func makeUIView(context: Context) -> ARView {
        let view = ARView(frame: .zero)
        engine.start(view)
        return view
    }
    func updateUIView(_ view: ARView, context: Context) {}
    static func dismantleUIView(_ view: ARView, coordinator: ()) { view.session.pause() }
}

private struct AimOverlay: View {
    var body: some View {
        GeometryReader { geo in
            ZStack {
                Circle().stroke(.white, lineWidth: 2).frame(width: 72, height: 72)
                Circle().fill(.white).frame(width: 8, height: 8)
            }.position(x: geo.size.width / 2, y: geo.size.height / 2)
        }.ignoresSafeArea().allowsHitTesting(false)
    }
}
private struct PlusButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Circle().stroke(.white, lineWidth: 3)
                .background(Circle().fill(Color.white.opacity(0.15)))
                .frame(width: 76, height: 76)
                .overlay(Image(systemName: "plus").font(.system(size: 26, weight: .semibold)).foregroundStyle(.white))
        }
    }
}

struct ManualHeightView: View {
    @StateObject private var model = ManualHeightModel()
    var body: some View {
        ZStack {
            AimARView(engine: model.engine).ignoresSafeArea()
            AimOverlay()
            VStack {
                Text(model.prompt).font(.headline).foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.black.opacity(0.65), in: Capsule()).padding(.top, 12)
                Spacer()
                if let h = model.result {
                    Text(String(format: "身高 %.0f cm", h * 100)).font(.largeTitle.bold()).foregroundStyle(.white)
                        .padding().background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 18))
                } else if model.ground != nil {
                    Text(String(format: "%.0f cm", model.liveHeight * 100)).font(.largeTitle.bold()).foregroundStyle(.white)
                        .padding().background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 18))
                }
                ZStack {
                    PlusButton { model.confirm() }
                    HStack {
                        Button("重测") { model.reset() }
                            .buttonStyle(.borderedProminent).tint(.white).foregroundStyle(.black)
                        Spacer()
                    }
                    .padding(.horizontal, 24)
                }
                .padding(.bottom, 16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("手动测身高").navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor private final class ManualHeightModel: ObservableObject {
    let engine = AimEngine()
    @Published var ground: SIMD3<Float>? = nil
    @Published var liveHeight: Double = 0
    @Published var result: Double? = nil
    private var aim: SIMD3<Float>? = nil
    private var topDisc: ModelEntity? = nil
    var prompt: String {
        if result != nil { return "测完了，点重测再来" }
        if ground == nil { return "瞄准被测人脚边的地面，点加号" }
        return "抬手机让圆盘升到头顶相平，点加号"
    }
    init() {
        engine.onAim = { [weak self] p in
            Task { @MainActor in self?.aimUpdated(p) }
        }
    }
    private func aimUpdated(_ p: SIMD3<Float>?) {
        aim = p
        guard let ground, result == nil else { return }
        // 高度按瞄准方向在地面盘距离处的高度算，盖子跟瞄点同高
        let dx = ground.x - engine.cameraPos.x, dz = ground.z - engine.cameraPos.z
        let dist = sqrt(dx * dx + dz * dz)
        let horiz = sqrt(engine.cameraDir.x * engine.cameraDir.x + engine.cameraDir.z * engine.cameraDir.z)
        let aimY = horiz > 0.01 ? engine.cameraPos.y + engine.cameraDir.y / horiz * dist : ground.y
        let h = max(0, Double(aimY - ground.y))
        liveHeight = h
        topDisc?.position = SIMD3<Float>(ground.x, ground.y + Float(h), ground.z)
    }
    func confirm() {
        if result != nil { return }
        guard let aim else { return }
        if ground == nil {
            ground = aim
            let g = discEntity()
            g.position = aim
            engine.add(g)
            let t = discEntity()
            t.position = aim
            engine.add(t)
            topDisc = t
            liveHeight = 0
        } else {
            result = liveHeight
        }
    }
    func reset() {
        engine.clear()
        ground = nil; result = nil; liveHeight = 0; topDisc = nil
    }
}

struct ObjectMeasureView: View {
    @StateObject private var model = ObjectMeasureModel()
    // 测物体新手演示动画：点叉关掉后永久不再显示（构建 128）。
    @AppStorage("objectMeasureGuideDismissed") private var guideDismissed = false
    var body: some View {
        ZStack {
            ZStack {
                ObjectMeasureARView(model: model)
                ZStack {
                    ARReticleOverlayView(reticle: model.reticle, aimScreenPoint: model.aimScreenPoint)
                    ARSegmentLinesCanvas(lines: model.segmentLines)
                    AREndpointDotsOverlayView(dots: model.endpointDots)
                    ARLabelOverlaysView(overlays: model.labelOverlays)
                }
                .allowsHitTesting(false)
            }
            .ignoresSafeArea()

            VStack {
                HStack {
                    Spacer()
                    // 右上角清空，样式对齐 AR 尺（构建 140）
                    Button { model.reset() } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(.black.opacity(0.4), in: Circle())
                    }
                    .accessibilityLabel(Text("Clear"))
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                VStack(spacing: 4) {
                    Text(model.prompt)
                        .font(.headline)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.black.opacity(0.65), in: Capsule())
                    if let reticle = model.reticle {
                        Text(LocalizedStringKey(reticle.source.label))
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                }
                .padding(.top, 12)
                Spacer()
                if let dims = model.dims {
                    Text(verbatim: "长 \(formatArDistance(dims.length, unit: model.unit))  宽 \(formatArDistance(dims.width, unit: model.unit))  高 \(formatArDistance(model.liveHeight, unit: model.unit))")
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .font(.title3.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 18))
                        .padding(.horizontal, 12)
                }
                ZStack {
                    PlusButton { model.confirm() }
                    HStack {
                        // 原来重测的位置改成回退一步（构建 140）
                        Button("Undo") { model.undo() }
                            .buttonStyle(.borderedProminent).tint(.white).foregroundStyle(.black)
                        Spacer()
                    }
                    .padding(.horizontal, 24)
                }
                .padding(.bottom, 16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if !guideDismissed {
                ObjectMeasureGuideOverlay { guideDismissed = true }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.top, 8)
                    .padding(.trailing, 12)
            }
        }
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .navigationTitle("测物体")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: model.reticle?.snapKind) { old, new in
            if shouldVibrateOnSnapChange(
                wasSnapped: old != nil && old != SnapKind.none,
                isSnapped: new != nil && new != SnapKind.none
            ) {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        }
    }
}

/// 测物体新手演示：先依次描四个角点，再上拉出立体矩形；右上角叉可关闭，关掉后不再提示。
private struct ObjectMeasureGuideOverlay: View {
    var onClose: () -> Void
    private let teal = Color(red: 0.14, green: 0.78, blue: 0.82)

    var body: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .topTrailing) {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                    Canvas { context, size in
                        ObjectMeasureGuidePainter.draw(context: &context, size: size, time: timeline.date.timeIntervalSinceReferenceDate)
                    }
                }
                .frame(width: 204, height: 172)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: 26, height: 26)
                        .background(.white.opacity(0.18), in: Circle())
                }
                .buttonStyle(.plain)
                .padding(.top, 6)
                .padding(.trailing, 6)
                .accessibilityLabel(Text("Close"))
            }
            Text("Tap four corners, then lift your phone to build the rectangle")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
        }
        .frame(width: 236)
        .background(.black.opacity(0.74), in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(.white.opacity(0.18), lineWidth: 1))
    }
}

private enum ObjectMeasureGuidePainter {
    static let cycle: Double = 4.8

    static func clamp(_ v: Double) -> Double { min(1, max(0, v)) }
    static func ease(_ v: Double) -> Double { let x = clamp(v); return x * x * (3 - 2 * x) }

    static func draw(context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let t = time.truncatingRemainder(dividingBy: cycle)
        let w = size.width, h = size.height
        func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * w, y: y * h) }

        // 底面四个角（近大远小的透视梯形）
        let base = [pt(0.28, 0.62), pt(0.72, 0.62), pt(0.86, 0.86), pt(0.14, 0.86)]
        let teal = Color(red: 0.14, green: 0.78, blue: 0.82)
        let dash = StrokeStyle(lineWidth: 1.8, lineCap: .round, dash: [5, 4])

        let fadeIn = ease(t / 0.15)
        let fadeOut = 1 - ease((t - (cycle - 0.45)) / 0.45)
        let alpha = fadeIn * fadeOut

        // 第一段：依次点出四个角
        for (i, p) in base.enumerated() {
            let appear = ease((t - Double(i) * 0.28) / 0.22)
            guard appear > 0 else { continue }
            let r = 5.0 * appear
            let dot = Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
            context.fill(dot, with: .color(.white.opacity(0.95 * alpha * appear)))
            let ring = Path(ellipseIn: CGRect(x: p.x - r - 4, y: p.y - r - 4, width: (r + 4) * 2, height: (r + 4) * 2))
            context.stroke(ring, with: .color(teal.opacity(0.55 * alpha * appear)), lineWidth: 1.5)
        }

        // 四个角点完后用虚线连起来
        let baseLine = ease((t - 1.18) / 0.30)
        if baseLine > 0 {
            var path = Path()
            path.move(to: base[0])
            for p in base.dropFirst() { path.addLine(to: p) }
            path.closeSubpath()
            context.stroke(path, with: .color(.white.opacity(0.7 * alpha * baseLine)), style: dash)
        }

        // 第二段：向上的箭头，提示把手机往上抬
        let arrow = ease((t - 1.25) / 0.30) * (1 - ease((t - 2.65) / 0.30))
        if arrow > 0 {
            let bob = sin((t - 1.25) * 5.2) * 4.0
            let x = w * 0.5
            let topY = h * 0.30 + bob
            let bottomY = h * 0.54 + bob
            var shaft = Path()
            shaft.move(to: CGPoint(x: x, y: bottomY))
            shaft.addLine(to: CGPoint(x: x, y: topY))
            context.stroke(shaft, with: .color(teal.opacity(0.95 * arrow * alpha)), style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
            var head = Path()
            head.move(to: CGPoint(x: x - 8, y: topY + 9))
            head.addLine(to: CGPoint(x: x, y: topY))
            head.addLine(to: CGPoint(x: x + 8, y: topY + 9))
            context.stroke(head, with: .color(teal.opacity(0.95 * arrow * alpha)), style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
        }

        // 第三段：往上一拉，虚线连接顶面，拉出半透明立方体
        let r = ease((t - 1.95) / 1.35)
        if r > 0 {
            let cx = w * 0.5
            let rise = 0.34 * h * r
            let shrink = 1 - 0.16 * r
            let top = base.map { p in
                CGPoint(x: cx + (p.x - cx) * shrink, y: p.y - rise)
            }
            func quad(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> Path {
                var path = Path()
                path.move(to: a); path.addLine(to: b); path.addLine(to: c); path.addLine(to: d)
                path.closeSubpath()
                return path
            }
            // 半透明立方体三个可见面
            context.fill(quad(base[1], base[2], top[2], top[1]), with: .color(teal.opacity(0.13 * alpha * r)))
            context.fill(quad(base[3], base[2], top[2], top[3]), with: .color(teal.opacity(0.20 * alpha * r)))
            context.fill(quad(top[0], top[1], top[2], top[3]), with: .color(teal.opacity(0.30 * alpha * r)))
            // 四条竖棱：虚线连接
            for i in 0..<4 {
                var edge = Path()
                edge.move(to: base[i]); edge.addLine(to: top[i])
                context.stroke(edge, with: .color(.white.opacity(0.85 * alpha * r)), style: dash)
            }
            // 顶面矩形轮廓
            context.stroke(quad(top[0], top[1], top[2], top[3]), with: .color(teal.opacity(0.95 * alpha * r)),
                           style: StrokeStyle(lineWidth: 2.2, lineJoin: .round))
            // 顶面四角小点
            for p in top {
                let dot = Path(ellipseIn: CGRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7))
                context.fill(dot, with: .color(.white.opacity(0.95 * alpha * r)))
            }
        }
    }
}

private struct ObjectMeasureARView: UIViewRepresentable {
    let model: ObjectMeasureModel

    func makeCoordinator() -> ObjectMeasureCoordinator {
        let coordinator = ObjectMeasureCoordinator(model: model)
        model.resetHandler = { [weak coordinator] in coordinator?.clearSceneAndAnchors() }
        return coordinator
    }

    func makeUIView(context: Context) -> ARView {
        let arView = ARView(frame: .zero)
        arView.automaticallyConfigureSession = false
        let (configuration, depthSupported) = makeARLengthConfiguration(includeSmoothedDepth: true)
        if configuration.sceneReconstruction == .mesh {
            arView.environment.sceneUnderstanding.options = [.occlusion]
        }
        model.setDepthSupported(depthSupported)
        context.coordinator.arView = arView
        arView.session.delegateQueue = .main
        arView.session.delegate = context.coordinator
        arView.session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
        return arView
    }

    func updateUIView(_ uiView: ARView, context: Context) {}

    static func dismantleUIView(_ uiView: ARView, coordinator: ObjectMeasureCoordinator) {
        coordinator.model.resetHandler = nil
        uiView.session.delegate = nil
        uiView.session.pause()
    }
}

// 虚线和白点是 SwiftUI 覆盖层，不参与 RealityKit 的深度测试。
// 每帧只锁一次深度图，完成本帧投影后立即释放。
private final class ObjectOverlayDepth {
    private let map: CVPixelBuffer
    private let confidence: CVPixelBuffer?
    private let viewport: CGSize
    private let imageTransform: CGAffineTransform
    private let width: Int
    private let height: Int

    init?(frame: ARFrame, viewport: CGSize, displayTransform: CGAffineTransform) {
        guard let data = frame.smoothedSceneDepth ?? frame.sceneDepth else { return nil }
        let depth = data.depthMap
        guard CVPixelBufferGetPixelFormatType(depth) == kCVPixelFormatType_DepthFloat32,
              CVPixelBufferLockBaseAddress(depth, .readOnly) == kCVReturnSuccess else { return nil }
        map = depth
        width = CVPixelBufferGetWidth(depth)
        height = CVPixelBufferGetHeight(depth)
        self.viewport = viewport
        imageTransform = displayTransform.inverted()
        if let levels = data.confidenceMap,
           CVPixelBufferGetPixelFormatType(levels) == kCVPixelFormatType_OneComponent8,
           CVPixelBufferGetWidth(levels) == CVPixelBufferGetWidth(depth),
           CVPixelBufferGetHeight(levels) == CVPixelBufferGetHeight(depth),
           CVPixelBufferLockBaseAddress(levels, .readOnly) == kCVReturnSuccess {
            confidence = levels
        } else {
            confidence = nil
        }
    }

    deinit {
        if let confidence { CVPixelBufferUnlockBaseAddress(confidence, .readOnly) }
        CVPixelBufferUnlockBaseAddress(map, .readOnly)
    }

    func surface(at screen: CGPoint) -> Float? {
        let uv = CGPoint(x: screen.x / viewport.width, y: screen.y / viewport.height).applying(imageTransform)
        guard uv.x >= 0, uv.x < 1, uv.y >= 0, uv.y < 1,
              let base = CVPixelBufferGetBaseAddress(map) else { return nil }
        let x = Int(uv.x * CGFloat(width)), y = Int(uv.y * CGFloat(height))
        if let confidence, let levels = CVPixelBufferGetBaseAddress(confidence) {
            let offset = y * CVPixelBufferGetBytesPerRow(confidence) + x
            guard levels.load(fromByteOffset: offset, as: UInt8.self) >= UInt8(ARConfidenceLevel.medium.rawValue) else { return nil }
        }
        let offset = y * CVPixelBufferGetBytesPerRow(map) + x * MemoryLayout<Float>.stride
        return base.load(fromByteOffset: offset, as: Float.self)
    }
}

private final class ObjectMeasureCoordinator: NSObject, ARSessionDelegate {
    weak var arView: ARView?
    let model: ObjectMeasureModel

    private var rootAnchor: AnchorEntity?
    private var prismEntity: ModelEntity?
    private var lastBuiltPrismVersion = -1
    private var cornerAnchors: [Int: ARAnchor] = [:]

    init(model: ObjectMeasureModel) {
        self.model = model
    }

    func clearSceneAndAnchors() {
        if let session = arView?.session {
            for (_, anchor) in cornerAnchors {
                session.remove(anchor: anchor)
            }
        }
        cornerAnchors.removeAll()
        prismEntity?.removeFromParent()
        prismEntity = nil
        lastBuiltPrismVersion = -1
    }

    // 测物体重计算降到 30Hz（构建 127）：深度采样、平面检测、投影和界面刷新
    // 隔帧做一次，相机画面仍 60 帧，肉眼无差别，主线程压力减半。
    private var frameTick = 0

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard let arView else { return }
        let viewSize = arView.bounds.size
        if viewSize != .zero, model.viewSize != viewSize {
            model.viewSize = viewSize
        }
        guard viewSize != .zero else { return }

        let camera = frame.camera
        guard case .normal = camera.trackingState else {
            model.clearReticle()
            updateOverlays(arView: arView, camera: nil)
            return
        }

        frameTick &+= 1
        if frameTick % 2 != 0 { return }

        let cameraTransform = camera.transform
        let cameraPos = ArPoint(cameraTransform.columns.3.x, cameraTransform.columns.3.y, cameraTransform.columns.3.z)
        let cameraDir = -ArPoint(cameraTransform.columns.2.x, cameraTransform.columns.2.y, cameraTransform.columns.2.z)
        let screenPoint = model.aimScreenPoint
        let orientation = arView.window?.windowScene?.interfaceOrientation ?? .portrait
        let displayTransform = frame.displayTransform(for: orientation, viewportSize: viewSize)

        let sampled = sampleARLengthDepth(
            frame: frame, screenPoint: screenPoint, viewSize: viewSize,
            displayTransform: displayTransform, cameraPosition: cameraPos
        )
        let geometryHits = arView.raycast(from: screenPoint, allowing: .existingPlaneGeometry, alignment: .any)
            .map(makeARHitCandidate(type: .existingPlaneGeometry, cameraPosition: cameraPos))
        // 估算平面只是没命中已检测平面时的后备（构建 127），
        // 已有平面命中就不再查，每帧少做一次重射线检测。
        let estimatedHits: [HitCandidate]
        if geometryHits.isEmpty {
            estimatedHits = arView.raycast(from: screenPoint, allowing: .estimatedPlane, alignment: .any)
                .map(makeARHitCandidate(type: .estimatedPlane, cameraPosition: cameraPos))
        } else {
            estimatedHits = []
        }

        model.resolveReticle(
            depthPoint: sampled.depthPoint,
            depthNormal: sampled.depthNormal,
            geometryHits: geometryHits,
            estimatedHits: estimatedHits,
            cameraPosition: cameraPos,
            cameraTransform: cameraTransform,
            project: { arView.project($0) }
        )

        syncCornerAnchors(session: session)
        model.updateHeight(cameraPosition: cameraPos, cameraDirection: cameraDir)
        syncPrismEntity(arView: arView)
        let depth = model.closed ? ObjectOverlayDepth(frame: frame, viewport: viewSize, displayTransform: displayTransform) : nil
        updateOverlays(arView: arView, camera: camera, depth: depth)
    }

    private func syncCornerAnchors(session: ARSession) {
        let corners = model.corners
        for (index, anchor) in cornerAnchors where index >= corners.count {
            session.remove(anchor: anchor)
            cornerAnchors[index] = nil
        }
        for (index, pos) in corners.enumerated() {
            if let anchor = cornerAnchors[index] {
                let col = anchor.transform.columns.3
                let corrected = ArPoint(col.x, col.y, col.z)
                if corrected.distance(to: pos) > 0.001 {
                    model.applyAnchorPosition(index: index, position: corrected)
                }
            } else {
                var transform = matrix_identity_float4x4
                transform.columns.3 = SIMD4<Float>(pos.x, pos.y, pos.z, 1)
                let anchor = ARAnchor(transform: transform)
                cornerAnchors[index] = anchor
                session.add(anchor: anchor)
            }
        }
    }

    private func syncPrismEntity(arView: ARView) {
        guard model.closed, model.baseCorners.count >= 3 else {
            prismEntity?.removeFromParent()
            prismEntity = nil
            lastBuiltPrismVersion = -1
            return
        }
        if rootAnchor == nil {
            let anchor = AnchorEntity(world: .zero)
            arView.scene.addAnchor(anchor)
            rootAnchor = anchor
        }
        guard let rootAnchor else { return }

        let origin = objectBaseCenter(model.baseCorners)
        if model.prismVersion != lastBuiltPrismVersion || prismEntity == nil {
            prismEntity?.removeFromParent()
            let meshData = objectPrismMeshData(baseCorners: model.baseCorners, origin: origin)
            var descriptor = MeshDescriptor(name: "objectPrism")
            descriptor.positions = MeshBuffer(meshData.vertices)
            descriptor.primitives = .triangles(meshData.indices)
            if let mesh = try? MeshResource.generate(from: [descriptor]) {
                var material = UnlitMaterial(color: .yellow)
                // 前后面重叠时也能看清物体，背面交给场景深度遮挡。
                material.blending = .transparent(opacity: .init(floatLiteral: 0.24))
                if #available(iOS 18.0, *) { material.faceCulling = .none }
                let entity = ModelEntity(mesh: mesh, materials: [material])
                rootAnchor.addChild(entity)
                prismEntity = entity
            }
            lastBuiltPrismVersion = model.prismVersion
        }

        if let prismEntity {
            let h = model.signedHeight
            prismEntity.isEnabled = abs(h) >= 0.002
            prismEntity.position = origin
            prismEntity.scale = SIMD3<Float>(1, abs(h) < 0.002 ? 0.002 : h, 1)
        }
    }

    private func updateOverlays(arView: ARView, camera: ARCamera?, depth: ObjectOverlayDepth? = nil) {
        var lines: [SegmentLineOverlay] = []
        var dots: [EndpointDotOverlay] = []
        var labels: [LabelOverlay] = []
        let bounds = arView.bounds
        let cameraTransform = camera?.transform
        let cameraPos = cameraTransform.map { ArPoint($0.columns.3.x, $0.columns.3.y, $0.columns.3.z) }

        func dotScale(_ world: ArPoint) -> CGFloat {
            guard let cameraTransform else { return 1 }
            return SegmentLineOverlay.scale(1 / CGFloat(max(0.05, forwardDepth(world, cameraTransform: cameraTransform))))
        }

        func appendDot(_ id: String, world: ArPoint, tip: CGPoint, otherTip: CGPoint, isPending: Bool, scale: CGFloat) {
            guard let cameraTransform,
                  visibleSegmentTip(world, cameraTransform: cameraTransform, tip: tip,
                                    otherTip: otherTip, bounds: bounds, project: { arView.project($0) }) else { return }
            if let depth, SegmentLineOverlay.isOccluded(depth: forwardDepth(world, cameraTransform: cameraTransform),
                                                       by: depth.surface(at: tip)) { return }
            dots.append(EndpointDotOverlay(id: id, point: tip, isPending: isPending, scale: scale))
        }

        if !model.closed {
            let corners = model.corners
            let snappedToFirst = model.reticle?.snapKind == .endpoint
            if corners.count >= 2 {
                for i in 0..<(corners.count - 1) {
                    let a = corners[i], b = corners[i + 1]
                    if let (from, to, start, end) = arClippedScreenSegment(arView: arView, from: a, to: b) {
                        lines.append(SegmentLineOverlay(id: "base-\(i)", from: from, to: to, startScale: start, endScale: end))
                        if !(i == 0 && snappedToFirst) {
                            appendDot("dot-base-\(i)", world: a, tip: from, otherTip: to, isPending: false, scale: start)
                        }
                        labels.append(LabelOverlay(
                            id: "base-\(i)",
                            text: formatArDistance(Double(a.distance(to: b)), unit: model.unit),
                            point: arClampedLabelPoint(CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2), in: bounds),
                            tint: .white
                        ))
                    }
                }
            }
            if let last = corners.last, let reticle = model.reticle {
                if let (from, to, start, end) = arClippedScreenSegment(
                    arView: arView, from: last, to: reticle.position, toScreenPoint: reticle.screenPoint
                ) {
                    lines.append(SegmentLineOverlay(id: "pending", from: from, to: to, startScale: start, endScale: end))
                    labels.append(LabelOverlay(
                        id: "pending",
                        text: formatArDistance(Double(last.distance(to: reticle.position)), unit: model.unit),
                        point: arClampedLabelPoint(CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2), in: bounds),
                        tint: .white
                    ))
                }
            }
            if let last = corners.last, let p = arProjectIfVisible(arView: arView, world: last) {
                dots.append(EndpointDotOverlay(id: "pending-corner", point: p, isPending: true, scale: dotScale(last)))
            }
        } else {
            let base = model.baseCorners
            let n = base.count
            let h = model.signedHeight
            let hasHeight = abs(h) >= 0.005
            let top = base.map { ArPoint($0.x, $0.y + h, $0.z) }

            struct CandidateEdge {
                let midpoint3D: ArPoint
                let labelPoint: CGPoint
            }
            var edgeCandidates: [[CandidateEdge]] = Array(repeating: [], count: n)
            var verticalCandidates: [CandidateEdge] = []

            func appendEdge(_ id: String, _ a: ArPoint, _ b: ArPoint) -> SegmentLineOverlay? {
                guard let edge = arProjectedEdge(arView: arView, from: a, to: b) else { return nil }
                var line = SegmentLineOverlay(id: id, from: edge.from, to: edge.to)
                if let z = edge.inverseDepth {
                    line.startScale = SegmentLineOverlay.scale(z.start)
                    line.endScale = SegmentLineOverlay.scale(z.end)
                    if let depth {
                        line.maskDashes(startInverseZ: z.start, endInverseZ: z.end, surfaceAt: depth.surface(at:))
                    }
                }
                lines.append(line)
                return line
            }

            // 底面边、顶面边与竖直边统一用 AR 尺黄色虚线与白点绘制。
            for i in 0..<n {
                let j = (i + 1) % n
                let ba = base[i], bb = base[j]
                if let line = appendEdge("bot-\(i)", ba, bb) {
                    let from = line.from, to = line.to
                    appendDot("dot-bot-\(i)", world: ba, tip: from, otherTip: to, isPending: false, scale: line.startScale)
                    edgeCandidates[i].append(CandidateEdge(
                        midpoint3D: ba.midpoint(bb),
                        labelPoint: arClampedLabelPoint(CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2), in: bounds)
                    ))
                }
                if hasHeight {
                    let ta = top[i], tb = top[j]
                    if let line = appendEdge("top-\(i)", ta, tb) {
                        let from = line.from, to = line.to
                        appendDot("dot-top-\(i)", world: ta, tip: from, otherTip: to, isPending: false, scale: line.startScale)
                        edgeCandidates[i].append(CandidateEdge(
                            midpoint3D: ta.midpoint(tb),
                            labelPoint: arClampedLabelPoint(CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2), in: bounds)
                        ))
                    }
                    if let line = appendEdge("vert-\(i)", ba, ta) {
                        let from = line.from, to = line.to
                        verticalCandidates.append(CandidateEdge(
                            midpoint3D: ba.midpoint(ta),
                            labelPoint: arClampedLabelPoint(CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2), in: bounds)
                        ))
                    }
                }
            }

            func closestCandidate(_ candidates: [CandidateEdge]) -> CandidateEdge? {
                guard let cameraPos else { return candidates.first }
                return candidates.min { $0.midpoint3D.distance(to: cameraPos) < $1.midpoint3D.distance(to: cameraPos) }
            }

            // 把长、宽、高尺寸直接标在各自对应的最近可见边上。
            if n == 4, let dims = model.dims {
                let pairAIsLength = objectQuadPairAIsLength(base)
                let lengthCandidates = pairAIsLength
                    ? (edgeCandidates[0] + edgeCandidates[2])
                    : (edgeCandidates[1] + edgeCandidates[3])
                let widthCandidates = pairAIsLength
                    ? (edgeCandidates[1] + edgeCandidates[3])
                    : (edgeCandidates[0] + edgeCandidates[2])
                if let edge = closestCandidate(lengthCandidates) {
                    labels.append(LabelOverlay(
                        id: "dim-length",
                        text: "长 \(formatArDistance(dims.length, unit: model.unit))",
                        point: edge.labelPoint,
                        tint: .white
                    ))
                }
                if let edge = closestCandidate(widthCandidates) {
                    labels.append(LabelOverlay(
                        id: "dim-width",
                        text: "宽 \(formatArDistance(dims.width, unit: model.unit))",
                        point: edge.labelPoint,
                        tint: .white
                    ))
                }
            } else {
                for i in 0..<n {
                    if let edge = closestCandidate(edgeCandidates[i]) {
                        let len = Double(base[i].distance(to: base[(i + 1) % n]))
                        labels.append(LabelOverlay(
                            id: "dim-edge-\(i)",
                            text: formatArDistance(len, unit: model.unit),
                            point: edge.labelPoint,
                            tint: .white
                        ))
                    }
                }
            }

            if hasHeight, let vEdge = closestCandidate(verticalCandidates) {
                labels.append(LabelOverlay(
                    id: "dim-height",
                    text: "高 \(formatArDistance(model.liveHeight, unit: model.unit))",
                    point: vEdge.labelPoint,
                    tint: .white
                ))
            }
        }

        model.setOverlays(lines: lines, dots: dots, labels: labels)
    }
}

private final class ObjectMeasureModel: ObservableObject {
    @Published var unit: RulerUnit = .cm
    @Published var viewSize: CGSize = .zero
    @Published private(set) var corners: [ArPoint] = []
    @Published private(set) var baseCorners: [ArPoint] = []
    @Published private(set) var closed = false
    @Published private(set) var dims: (length: Double, width: Double)? = nil
    @Published private(set) var signedHeight: Float = 0
    @Published private(set) var liveHeight: Double = 0
    @Published private(set) var fixed = false
    @Published private(set) var reticle: ReticleState?
    @Published private(set) var segmentLines: [SegmentLineOverlay] = []
    @Published private(set) var endpointDots: [EndpointDotOverlay] = []
    @Published private(set) var labelOverlays: [LabelOverlay] = []
    @Published private(set) var prismVersion = 0

    var resetHandler: (() -> Void)?
    private var depthSupported = false
    private var smoothedNormal: ArPoint?
    private var lockedFirstCorner = false

    var aimScreenPoint: CGPoint {
        reticleScreenPoint(viewSize: viewSize, dragOffset: .zero)
    }

    var prompt: String {
        if fixed { return "测完了，点右上角垃圾箱重来" }
        if !closed {
            return corners.count >= 3 ? "继续点角，瞄回第一个点自动闭合" : "瞄准底面第 \(corners.count + 1) 个角，点加号"
        }
        return "抬/降手机让顶面与物体顶相平，点加号定高"
    }

    func setDepthSupported(_ supported: Bool) {
        depthSupported = supported
    }

    func clearReticle() {
        smoothedNormal = nil
        lockedFirstCorner = false
        if reticle != nil { reticle = nil }
    }

    func resolveReticle(
        depthPoint: ArPoint?,
        depthNormal: ArPoint?,
        geometryHits: [HitCandidate],
        estimatedHits: [HitCandidate],
        cameraPosition: ArPoint,
        cameraTransform: simd_float4x4,
        project: (ArPoint) -> CGPoint?
    ) {
        let target = aimScreenPoint
        guard let resolved = resolveLengthSurfaceHit(
            target: target,
            depthPoint: depthPoint,
            depthNormal: depthNormal,
            geometryHits: geometryHits,
            estimatedHits: estimatedHits,
            cameraPosition: cameraPosition,
            project: project
        ) else {
            clearReticle()
            return
        }

        var point = resolved.position
        var snapKind: SnapKind = .none
        var projected = target

        // 闭合吸附：完全沿用 AR 尺的白圈半径规则（12pt 吸入、18pt 松开、深度设备 4cm 校验）。
        if !closed, corners.count >= 3, let first = corners.first, let firstScreen = project(first) {
            let screenDist = firstScreen.distance(to: target)
            let radius = lockedFirstCorner ? kEndpointSnapExitRadiusPoints : kEndpointSnapRadiusPoints
            let depthOK = !depthSupported || first.distance(to: resolved.position) <= 0.04
            if depthOK && screenDist <= radius {
                lockedFirstCorner = true
                point = first
                snapKind = .endpoint
                projected = firstScreen
            } else {
                lockedFirstCorner = false
            }
        } else {
            lockedFirstCorner = false
        }

        let normal = resolved.normal ?? (cameraPosition - point).normalized
        let displayNormal: ArPoint
        if let lastNormal = smoothedNormal, simd_dot(lastNormal, normal) > 0 {
            displayNormal = (lastNormal + kReticleNormalSmoothingAlpha * (normal - lastNormal)).normalized
        } else {
            displayNormal = normal
        }
        smoothedNormal = displayNormal

        let disc = projectedDisc(at: point, normal: displayNormal, camera: cameraPosition,
                                 cameraTransform: cameraTransform, project: project)
        reticle = ReticleState(
            position: point,
            normal: displayNormal,
            normalReliable: resolved.normal != nil,
            planeId: resolved.planeId,
            snapKind: snapKind,
            screenPoint: projected,
            discRatio: discScreenRatio(normal: displayNormal, viewDirection: (cameraPosition - point).normalized),
            source: resolved.source,
            diameter: disc.diameter,
            rotation: disc.rotation
        )
    }

    func applyAnchorPosition(index: Int, position: ArPoint) {
        guard index >= 0, index < corners.count else { return }
        corners[index] = position
        if closed {
            recomputeBaseGeometry()
        }
    }

    private func recomputeBaseGeometry() {
        baseCorners = objectBasePolygon(corners)
        dims = objectBaseDimensions(baseCorners)
        prismVersion += 1
    }

    func updateHeight(cameraPosition: ArPoint, cameraDirection: ArPoint) {
        guard closed, !fixed, !baseCorners.isEmpty else { return }
        let center = objectBaseCenter(baseCorners)
        let h = objectHeightEstimate(cameraPosition: cameraPosition, cameraDirection: cameraDirection, baseCenter: center)
        // 变化小于 0.5mm 不重复推给界面，减少无意义的整页刷新（构建 127）。
        if abs(h - signedHeight) > 0.0005 || abs(Double(h) - liveHeight) > 0.0005 {
            signedHeight = h
            liveHeight = abs(Double(h))
        }
    }

    func confirm() {
        if closed {
            fixed = true
            return
        }
        guard let reticle else { return }
        if corners.count >= 3, reticle.snapKind == .endpoint {
            close()
            return
        }
        corners.append(reticle.position)
        lockedFirstCorner = false
    }

    func close() {
        guard corners.count >= 3, !closed else { return }
        closed = true
        lockedFirstCorner = false
        recomputeBaseGeometry()
        signedHeight = 0
        liveHeight = 0
    }

    func setOverlays(lines: [SegmentLineOverlay], dots: [EndpointDotOverlay], labels: [LabelOverlay]) {
        if lines != segmentLines { segmentLines = lines }
        if dots != endpointDots { endpointDots = dots }
        if labels != labelOverlays { labelOverlays = labels }
    }

    /// 回退一步（构建 140）：定高了先退回调高度，闭合了退回最后一个角，
    /// 没闭合就去掉最后一个角（5 段回退到 4 段）。
    func undo() {
        if fixed {
            fixed = false
            return
        }
        if closed {
            closed = false
            baseCorners = []
            dims = nil
            signedHeight = 0
            liveHeight = 0
            prismVersion += 1
        }
        guard !corners.isEmpty else { return }
        corners.removeLast()
        lockedFirstCorner = false
    }

    func reset() {
        resetHandler?()
        corners = []
        baseCorners = []
        closed = false
        dims = nil
        signedHeight = 0
        liveHeight = 0
        fixed = false
        lockedFirstCorner = false
        smoothedNormal = nil
        segmentLines = []
        endpointDots = []
        labelOverlays = []
        prismVersion += 1
    }
}


// 邀请评价卡 + 苹果评分弹框，同步自 app-review-kit（提词器标准模板，构建 125）。
// 卡片进首页显示，点叉只关本次，点进评价页后永久停；
// 冷启动满 60 秒请求一次系统评分弹窗，实际弹出由苹果控制。
@MainActor
enum ReviewKit {
    private static var bundle: String { Bundle.main.bundleIdentifier ?? "" }
    private static var openedKey: String { "reviewKit." + bundle + ".opened" }
    static var opened: Bool { UserDefaults.standard.bool(forKey: openedKey) }
    private static var dismissed = false
    private static var opening = false
    private static var scheduled = false
    private static var due = false

    static var cardVisible: Bool { !bundle.isEmpty && !dismissed && !opened }
    static func dismiss() { dismissed = true }

    private struct Lookup: Decodable {
        struct Product: Decodable { let bundleId: String; let trackId: UInt64 }
        let results: [Product]
    }

    // 签名交易优先；否则按 Bundle ID 查 iTunes Lookup（不带 country，默认美国区，
    // 避免未上架地区查不到而拦死按钮）。不写死任何 App 的 ID。
    private static func resolveID() async -> UInt64? {
        guard !bundle.isEmpty else { return nil }
        if #available(iOS 16.0, *),
           let result = try? await AppTransaction.shared,
           case .verified(let transaction) = result {
            guard transaction.bundleID == bundle else { return nil }
            if let appID = transaction.appID, appID > 0 { return appID }
        }
        var lookup = URLComponents(string: "https://itunes.apple.com/lookup")
        lookup?.queryItems = [URLQueryItem(name: "bundleId", value: bundle)]
        guard let url = lookup?.url,
              let (data, _) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 8)),
              let response = try? JSONDecoder().decode(Lookup.self, from: data) else { return nil }
        return response.results.first { $0.bundleId == bundle && $0.trackId > 0 }?.trackId
    }

    static func openReview() async -> Bool {
        guard cardVisible, !opening else { return false }
        opening = true
        defer { opening = false }
        guard let id = await resolveID(), !dismissed,
              UIApplication.shared.applicationState == .active,
              let url = URL(string: "https://apps.apple.com/app/id\(id)?action=write-review") else { return false }
        let success = await UIApplication.shared.open(url, options: [:])
        if success { UserDefaults.standard.set(true, forKey: openedKey); due = false }
        return success
    }

    static func scheduleOnLaunch() {
        guard !bundle.isEmpty, !scheduled, !opened else { return }
        scheduled = true
        NotificationCenter.default.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in requestIfDue() }
        }
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + 60) { due = true; requestIfDue() }
    }

    private static func requestIfDue() {
        guard due, !bundle.isEmpty, !opened else { return }
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive && $0.windows.contains(where: { $0.isKeyWindow }) })
        else { return }
        if opening || scene.windows.first(where: { $0.isKeyWindow })?.rootViewController?.presentedViewController != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { requestIfDue() }
            return
        }
        due = false
        if #available(iOS 18.0, *) { AppStore.requestReview(in: scene) }
        else { SKStoreReviewController.requestReview(in: scene) }
    }
}

/// 评价卡：app-review-kit 标准模板（单行：信封 44×48 + 竖分隔线 + 标题与五星 + 右侧玻璃胶囊按钮）。
/// 所有二级页面支持从屏幕左边缘往右滑返回上一页（构建 131）。
private struct SwipeBackToPreviousModifier: ViewModifier {
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content.overlay(alignment: .leading) {
            Color.clear
                .frame(width: 24)
                .contentShape(Rectangle())
                .highPriorityGesture(
                    DragGesture(minimumDistance: 20)
                        .onEnded { value in
                            guard value.translation.width > 60,
                                  abs(value.translation.height) < 100 else { return }
                            dismiss()
                        }
                )
        }
    }
}

extension View {
    func swipeBackToPrevious() -> some View { modifier(SwipeBackToPreviousModifier()) }
}

private struct ReviewCardView: View {
    @State private var visible = ReviewKit.cardVisible
    @State private var busy = false
    @State private var failed = false
    private let ink = Color(red: 0x2C / 255, green: 0x2C / 255, blue: 0x2E / 255)

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
    }

    var body: some View {
        if visible {
            VStack(spacing: 6) {
                HStack(spacing: 0) {
                    Image("ReviewEnvelope")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 44, height: 48)
                        .accessibilityHidden(true)
                    Spacer().frame(width: 8)
                    Rectangle()
                        .fill(Color(red: 0x65 / 255, green: 0x4B / 255, blue: 0x13 / 255).opacity(0.15))
                        .frame(width: 1, height: 44)
                    Spacer().frame(width: 10)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Your support means a lot")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                        HStack(spacing: 0) {
                            ForEach(0..<5, id: \.self) { _ in
                                Image(systemName: "star.fill")
                                    .font(.system(size: 19))
                                    .foregroundStyle(Color(red: 0xF4 / 255, green: 0xAD / 255, blue: 0))
                            }
                        }
                        .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Spacer().frame(width: 6)
                    Button {
                        rate()
                    } label: {
                        Group {
                            if busy {
                                ProgressView()
                                    .tint(ink)
                                    .frame(width: 18, height: 18)
                            } else {
                                Text("Rate us")
                                    .font(.system(size: 13, weight: .semibold))
                                    .multilineTextAlignment(.center)
                            }
                        }
                        .foregroundStyle(ink)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .frame(minWidth: 78, minHeight: 34)
                        .background(
                            Capsule().fill(LinearGradient(
                                stops: [
                                    .init(color: Color(red: 1.0, green: 0xFB / 255, blue: 0xE7 / 255), location: 0),
                                    .init(color: Color(red: 1.0, green: 0xF0 / 255, blue: 0xBC / 255), location: 0.20),
                                    .init(color: Color(red: 1.0, green: 0xEB / 255, blue: 0xAC / 255), location: 0.76),
                                    .init(color: Color(red: 1.0, green: 0xF5 / 255, blue: 0xD6 / 255), location: 1)
                                ],
                                startPoint: .top, endPoint: .bottom))
                        )
                        .overlay(Capsule().stroke(Color.white.opacity(0xED / 255), lineWidth: 0.95))
                        .shadow(color: Color(red: 0x0E / 255, green: 0x1E / 255, blue: 0x2A / 255).opacity(0.10),
                                radius: 10, x: 0, y: 4)
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)
                    .frame(maxWidth: 96)
                }
                if failed {
                    Text("Couldn’t open the App Store. Try again.")
                        .font(.system(size: 12))
                        .foregroundStyle(ink)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(EdgeInsets(top: 14, leading: 12, bottom: 14, trailing: 19))
            .background(
                cardShape.fill(LinearGradient(
                    colors: [
                        Color(red: 1.0, green: 0xF3 / 255, blue: 0xC8 / 255),
                        Color(red: 1.0, green: 0xE4 / 255, blue: 0x99 / 255),
                        Color(red: 1.0, green: 0xED / 255, blue: 0xB6 / 255)
                    ],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
            )
            .overlay(cardShape.stroke(Color.white.opacity(0x88 / 255), lineWidth: 0.8))
            .shadow(color: Color(red: 0x7B / 255, green: 0x80 / 255, blue: 0x8B / 255).opacity(0.28), radius: 4)
            .shadow(color: Color(red: 0x0E / 255, green: 0x1E / 255, blue: 0x2A / 255).opacity(0x16 / 255), radius: 9, x: 0, y: 3)
            // 关闭叉挪到卡片右上角外边，带小圆圈，不挤在卡片里（构建 130）。
            .overlay(alignment: .topTrailing) {
                Button {
                    visible = false
                    ReviewKit.dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color(red: 0x60 / 255, green: 0x60 / 255, blue: 0x64 / 255))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.white))
                        .overlay(Circle().stroke(Color(red: 0x7B / 255, green: 0x80 / 255, blue: 0x8B / 255).opacity(0.28), lineWidth: 0.8))
                        .shadow(color: .black.opacity(0.14), radius: 3, y: 1)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Close"))
                .offset(x: 8, y: -9)
            }
            .padding(.top, 1)
            .padding(.bottom, 2)
        }
    }

    private func rate() {
        guard !busy else { return }
        busy = true
        failed = false
        Task {
            let opened = await ReviewKit.openReview()
            busy = false
            failed = !opened
            if opened { visible = false }
        }
    }
}
