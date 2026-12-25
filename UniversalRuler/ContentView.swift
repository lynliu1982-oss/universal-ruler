import SwiftUI
import AVKit
import StoreKit
import UIKit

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

                        NavigationLink {
                            ARMeasureView(mode: .length).toolbar(.visible, for: .navigationBar)

                        } label: {
                            Color.clear.aspectRatio(2, contentMode: .fit)
                                .background { ARHomeAnimation().accessibilityHidden(true) }
                                .overlay(alignment: .topLeading) {
                                    VStack(alignment: .leading, spacing: 4) {
                                    Text("AR Ruler").font(.title2.bold()).lineLimit(1)
                                    Text("Measure with your camera")
                                        .font(.subheadline).lineLimit(2)
                                    }.dynamicTypeSize(...DynamicTypeSize.large)
                                    .minimumScaleFactor(0.65)
                                    .padding(.horizontal, 12).padding(.top, 8)
                                    .frame(width: max(1, min(geometry.size.width - 24, 560) * 0.55), alignment: .leading)
                                    .frame(height: max(1, min(geometry.size.width - 24, 560) * 0.215), alignment: .topLeading)
                                    .foregroundStyle(Color(red: 0.10, green: 0.26, blue: 0.17))
                                }
                            .clipShape(RoundedRectangle(cornerRadius: 22))
                            .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.78), lineWidth: 1) }
                            .contentShape(RoundedRectangle(cornerRadius: 22))
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text("AR Ruler"))
                        .accessibilityHint(Text("Measure with your camera"))

                        LazyVGrid(columns: columns, spacing: 11) {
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
                        }
                        NavigationLink {
                            LevelView().toolbar(.visible, for: .navigationBar)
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
            Text("Universal Ruler")
                .font(.largeTitle.bold())
                .foregroundStyle(ink)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .minimumScaleFactor(0.72)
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
        NavigationLink(destination: destination()) {
            VStack(spacing: 7) {
                Group {
                    if image == "HeightTool" {
                        HStack(spacing: 3) {
                            Image(systemName: "figure.stand").font(.system(size: 64))
                            Image(systemName: "arrow.up.and.down").font(.system(size: 42)).foregroundStyle(.orange)
                        }.foregroundStyle(ink)
                    } else {
                        Image(image).resizable().scaledToFit()
                    }
                }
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

// Keep the four secondary tools on one neutral, softly lit glass surface.
private struct HomeToolGlass<S: InsettableShape>: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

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

private enum BodyMode: Hashable { case height, span, shoulders }

private struct HeightMeasureView: View {
    @State private var mode = BodyMode.height
    @Environment(\.scenePhase) private var phase
    @State private var generation = 0
    @State private var state: HeightState = .frame
    @State private var debug = HeightDebug()
    @State private var humanTest = false
    @State private var frontTest = false
    @AppStorage("developerMode") private var developerMode = false
    var body: some View {
        GeometryReader { size in
            ZStack(alignment: .bottom) {
                Color.black.ignoresSafeArea()
                if phase == .active && size.size.height > size.size.width {
                    HeightCamera(status: $state, debug: $debug, mode: mode).id(generation).ignoresSafeArea()
                }
                VStack(spacing: 12) {
                    if size.size.height <= size.size.width {
                        Text("Hold your phone upright")
                    } else {
                        switch state {
                        case .frame:
                            switch mode {
                            case .height: Text("Fit one person in the frame from head to toe")
                            case .span: Text("Face the camera. Stretch both arms sideways, palms forward, fingers in view.")
                            case .shoulders: Text("Face the camera with both shoulders relaxed and visible.")
                            }
                        case .steady: Text("Stand straight and hold still")
                        case .depth:
                            // "Not measured" means Vision had no usable LiDAR depth on the body;
                            // moving closer would push the feet out of frame, so don't suggest it.
                            if mode == .height { Text("No height reading. Stand 1–4 m away with head and feet in view.") }
                            else { Text("Depth unclear. Face the camera and move away from the wall.") }
                        case .unsupported: Text("A rear LiDAR camera is required")
                        case .denied:
                            Button("Allow camera access in Settings") {
                                if let url = URL(string: UIApplication.openSettingsURLString) {
                                    UIApplication.shared.open(url)
                                }
                            }
                        case .failure: Text("Camera unavailable")
                        case .done(let meters):
                            if mode == .shoulders { Text("Estimated distance between shoulder joints") }
                            if mode == .span { Text("Estimated fingertip span") }
                            Text(String(format: "%.0f cm", meters * 100))
                                .font(.largeTitle.bold()).monospacedDigit()
                        }
                        if state.canRetry {
                            Button("Measure again") { state = .frame; generation += 1 }
                                .buttonStyle(.borderedProminent).tint(.yellow).foregroundStyle(.black)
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
                    Picker("Body Measure", selection: $mode) {
                        Text("Height").tag(BodyMode.height)
                        Text("Arm span").tag(BodyMode.span)
                        Text("Shoulder width").tag(BodyMode.shoulders)
                    }
                    .pickerStyle(.segmented).environment(\.colorScheme, .dark)
                    .onChange(of: mode) { _, _ in state = .frame; generation += 1 }
                    .onChange(of: humanTest) { _, v in
                        UserDefaults.standard.set(v, forKey: "humanTest")
                        state = .frame; generation += 1
                    }
                    .onChange(of: frontTest) { _, v in
                        UserDefaults.standard.set(v, forKey: "frontTest")
                        state = .frame; generation += 1
                    }
                }
                .multilineTextAlignment(.center).foregroundStyle(.white)
                .padding().background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 18))
                .padding()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .overlay(alignment: .topLeading) {
                debugPanel.padding(.top, 58).padding(.leading, 8) // 常显（构建 65）：认不出时能看到卡在哪
            }
            .overlay {
                if (humanTest || developerMode), let box = debug.humanBox {
                    Canvas { ctx, size in
                        let iw: CGFloat = 720, ih: CGFloat = 1280
                        let scale = max(size.width / iw, size.height / ih)
                        let ox = (size.width - iw * scale) / 2, oy = (size.height - ih * scale) / 2
                        // 前置预览镜像：框 x 坐标翻转（构建 81）
                        let bx = frontTest ? 1 - box.maxX : box.minX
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
                        for (a, b) in [("头","左肩"),("头","右肩"),("左肩","右肩"),("左肩","左髋"),("右肩","右髋"),("左髋","右髋"),("左髋","左脚"),("右髋","右脚")] {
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

private enum HeightState: Equatable {
    case frame, steady, depth, unsupported, denied, failure, done(Float)
    var canRetry: Bool {
        switch self {
        case .failure, .done, .depth, .steady: return true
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

private struct HeightCamera: UIViewRepresentable {
    @Binding var status: HeightState
    @Binding var debug: HeightDebug
    let mode: BodyMode
    func makeCoordinator() -> HeightCapture { HeightCapture($status, debug: $debug, mode: mode) }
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

private final class HeightCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureDepthDataOutputDelegate {
    let session = AVCaptureSession()
    private static let captureQueue = DispatchQueue(label: "ruler.height", qos: .userInitiated)
    private var queue: DispatchQueue { Self.captureQueue }
    private let video = AVCaptureVideoDataOutput()
    private let depth = AVCaptureDepthDataOutput()
    private var latestDepth: AVDepthData?
    private var latestDepthTime = -Double.infinity
    private var samples = HeightSamples()
    private var active = true // main queue only
    private var locked = false
    private var lastFrame = -Double.infinity
    private var deviceInfo = "-"
    private let status: Binding<HeightState>
    private let debug: Binding<HeightDebug>
    private let mode: BodyMode
    init(_ status: Binding<HeightState>, debug: Binding<HeightDebug>, mode: BodyMode) {
        self.status = status
        self.debug = debug
        self.mode = mode
        super.init()
    }

    private func publish(_ value: HeightState) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.active else { return }
            self.status.wrappedValue = value
            self.debug.wrappedValue.state = ["frame":"等全身入镜","steady":"站直别动","depth":"没测到深度","unsupported":"不支持","denied":"没相机权限","failure":"相机不可用"].first { String(describing: value).hasPrefix($0.key) }?.value ?? "已测出"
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
        let useFront = UserDefaults.standard.bool(forKey: "humanTest")
            && UserDefaults.standard.bool(forKey: "frontTest")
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
        // 手动配对（构建 66）：不用系统同步器，画面帧到达时取最近一帧深度，
        // 容差放宽到 0.5 秒；人站着不动，深度晚一点不影响结果，最后取中位数。
        video.setSampleBufferDelegate(self, queue: queue)
        depth.setDelegate(self, callbackQueue: queue)
        session.commitConfiguration()
        session.startRunning()
        if !session.isRunning { publish(.failure) }
    }

    func depthDataOutput(_ output: AVCaptureDepthDataOutput,
                         didOutput depthData: AVDepthData, timestamp: CMTime,
                         connection: AVCaptureConnection) {
        latestDepth = depthData
        latestDepthTime = CACurrentMediaTime()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        let time = CACurrentMediaTime()
        guard !locked, time - lastFrame >= 0.25 else { return }
        let interval = lastFrame == -.infinity ? 0 : time - lastFrame
        lastFrame = time
        var d = HeightDebug()
        d.device = deviceInfo
        // 人形框测试（构建 75）：后置摄像头，单独判有没有人
        if UserDefaults.standard.bool(forKey: "humanTest") {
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
        guard let depthData = latestDepth, time - latestDepthTime <= 0.5 else {
            // 认人和深度解耦（构建 66）：没深度也先认人，反馈不假报没人。
            d.depth = "等深度"
            let poseOnly = VNDetectHumanBodyPoseRequest()
            let h = VNImageRequestHandler(cmSampleBuffer: sampleBuffer, orientation: .right, options: [:])
            try? h.perform([poseOnly])
            d.pose = poseOnly.results?.isEmpty == false ? "识别到人（等深度）" : "没识别到人"
            updateDebug(d); return
        }
        d.calib = depthData.cameraCalibrationData == nil ? "无" : "有"
        let request = VNDetectHumanBodyPose3DRequest()
        let handler = VNImageRequestHandler(cmSampleBuffer: sampleBuffer,
            depthData: depthData, orientation: .right, options: [:])
        if mode != .height {
            do {
                let meters = try width(handler, depth: depthData)
                finish(meters, measured: true, time: time)
                d.pose = "宽度识别到"; d.height = String(format: "%.1f cm", Double(meters * 100))
                d.samples = samples.values.map { String(format: "%.0f", Double($0 * 100)) }.joined(separator: " ") + "  (\(samples.count)/5)"; updateDebug(d)
            } catch {
                samples = HeightSamples()
                publish(error is MissingDepth ? .depth : .frame)
                d.pose = error is MissingDepth ? "宽度：没深度" : "宽度：没识别到"
                d.samples = "0/5"; updateDebug(d)
            }
            return
        }
        // 先认框（构建 91）：没人形框，三维不跑，小物体误读挡在门外
        let rectReq = VNDetectHumanRectanglesRequest()
        rectReq.upperBodyOnly = false
        let rh = VNImageRequestHandler(cmSampleBuffer: sampleBuffer, orientation: .right, options: [:])
        try? rh.perform([rectReq])
        guard let bestRect = rectReq.results?.max(by: { $0.confidence < $1.confidence }), bestRect.confidence > 0.5 else {
            d.pose = "人形框：没人，不测"
            publish(.frame); updateDebug(d); return
        }
        let box = bestRect.boundingBox
        d.humanBox = box; d.humanConf = bestRect.confidence
        do { try handler.perform([request]) }
        catch { samples = HeightSamples(); publish(.failure); return }
        d.pose = request.results?.isEmpty == false ? "识别到人" : "没识别到人"
        guard let pose = request.results?.first,
              let head = try? pose.pointInImage(.topHead),
              let left = try? pose.pointInImage(.leftAnkle),
              let right = try? pose.pointInImage(.rightAnkle) else {
            samples = HeightSamples(); publish(.frame); updateDebug(d); return
        }
        d.marks = [("头", head), ("左脚", left), ("右脚", right)].map {
            HeightDebug.Mark(name: $0.0, x: Double($0.1.x), y: Double($0.1.y))
        }
        if let ls = try? pose.pointInImage(.leftShoulder), let rs = try? pose.pointInImage(.rightShoulder),
           let lh = try? pose.pointInImage(.leftHip), let rh = try? pose.pointInImage(.rightHip) {
            d.marks += [("左肩", ls), ("右肩", rs), ("左髋", lh), ("右髋", rh)].map {
                HeightDebug.Mark(name: $0.0, x: Double($0.1.x), y: Double($0.1.y))
            }
        }
        d.points = String(format: "h %.2f,%.2f  l %.2f,%.2f  r %.2f,%.2f",
                          Double(head.x), Double(head.y), Double(left.x), Double(left.y),
                          Double(right.x), Double(right.y))
        d.estimate = pose.heightEstimation == .measured ? "实测" : "没测到"
        d.height = String(format: "%.1f cm", Double(pose.bodyHeight * 100))
        let pointsInFrame: Bool = [head, left, right].allSatisfy { (point: VNPoint) -> Bool in
            point.x > 0 && point.x < 1 && point.y > 0.01 && point.y < 0.995
        }
        guard pointsInFrame, head.y > max(left.y, right.y) else {
            samples = HeightSamples(); publish(.frame); updateDebug(d); return
        }
        // 框内比例把关（构建 91）：头贴框顶、脚贴框底、跨度占框高六成以上，
        // 框角落里的小人三维点不算
        let boxH = box.height
        let headInBox = head.y > box.maxY - boxH * 0.25 && head.y < box.maxY + boxH * 0.1
        let feetInBox = min(left.y, right.y) < box.minY + boxH * 0.25
        let spanOK = (head.y - min(left.y, right.y)) > boxH * 0.6
        let xInBox = [head, left, right].allSatisfy { $0.x > box.minX - box.width * 0.2 && $0.x < box.maxX + box.width * 0.2 }
        guard headInBox, feetInBox, spanOK, xInBox else {
            d.pose = "三维点不在人形框比例内，不测"
            publish(.frame); updateDebug(d); return
        }
        // 超过 4.5 米深度不可靠，不采样（构建 88）
        let dmap = depthData.depthDataMap
        CVPixelBufferLockBaseAddress(dmap, .readOnly)
        let dw = CVPixelBufferGetWidth(dmap), dh = CVPixelBufferGetHeight(dmap)
        let dstride = CVPixelBufferGetBytesPerRow(dmap)
        let dbase = CVPixelBufferGetBaseAddress(dmap)!
        let dx = min(dw - 1, max(0, Int(Double(head.x) * Double(dw))))
        let dy = min(dh - 1, max(0, Int((1 - Double(head.y)) * Double(dh))))
        let headDepth = Double(dbase.advanced(by: dy * dstride + dx * 4)
            .assumingMemoryBound(to: Float32.self).pointee)
        CVPixelBufferUnlockBaseAddress(dmap, .readOnly)
        if headDepth > 4.5 {
            d.pose = String(format: "太远了（%.1f 米），站到 4 米内", headDepth)
            publish(.depth); updateDebug(d); return
        }
        let measured = pose.heightEstimation == .measured
        finish(pose.bodyHeight, measured: measured, time: time)
        d.samples = samples.values.map { String(format: "%.0f", Double($0 * 100)) }.joined(separator: " ") + "  (\(samples.count)/5)"
        d.spread = String(format: "%.1f", Double(samples.spread * 100))
        // 身高显示中位数（构建 73）：与判定同一组数据，不显示最后一帧
        if samples.count == 5 {
            let sorted = samples.values.sorted()
            d.height = String(format: "%.1f cm", Double(sorted[2] * 100))
        }
        updateDebug(d) // 锁定后 captureOutput 直接返回，指标定格在这组数据
    }

    private func finish(_ value: Float, measured: Bool, time: Double) {
        if let meters = samples.add(value, measured: measured, time: time) {
            locked = true
            publish(.done(meters))
            session.stopRunning()
        } else { publish(measured ? .steady : .depth) }
    }
}

private extension HeightCapture {
    struct MissingDepth: Error {}
    struct MissingPose: Error {}

    func width(_ handler: VNImageRequestHandler, depth: AVDepthData) throws -> Float {
        let bodies = VNDetectHumanBodyPoseRequest()
        let hands = VNDetectHumanHandPoseRequest()
        hands.maximumHandCount = 2
        var requests: [VNRequest] = [bodies]
        if mode == .span { requests.append(hands) }
        try handler.perform(requests)
        guard let poses = bodies.results, poses.count == 1 else { throw MissingPose() }
        let body = poses[0]
        func visible(_ point: VNRecognizedPoint) throws -> CGPoint {
            let p = point.location
            guard point.confidence >= 0.35, p.x > 0.005, p.x < 0.995,
                  p.y > 0.005, p.y < 0.995 else { throw MissingPose() }
            return p
        }
        let a = try visible(body.recognizedPoint(.leftShoulder))
        let b = try visible(body.recognizedPoint(.rightShoulder))
        guard abs(a.x - b.x) > 0.06, abs(a.y - b.y) < 0.06 else { throw MissingPose() }

        guard let calibration = depth.cameraCalibrationData else { throw MissingDepth() }
        let map = depth.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32).depthDataMap
        let size = CGSize(width: CVPixelBufferGetWidth(map), height: CVPixelBufferGetHeight(map))
        let k = scaledDepthIntrinsics(cameraIntrinsics: calibration.intrinsicMatrix,
                                      imageSize: calibration.intrinsicMatrixReferenceDimensions, depthSize: size)
        func read(_ p: CGPoint, near reference: Float? = nil) throws -> Float {
            let pixel = BodyGeometry.pixel(p, size: size)
            var values = [Float]()
            for y in -1...1 {
                for x in -1...1 {
                    if let z = depthValue(atPixelX: Int(pixel.x) + x, y: Int(pixel.y) + y, depthMap: map) {
                        values.append(z)
                    }
                }
            }
            guard let result = BodyGeometry.depth(values, near: reference) else { throw MissingDepth() }
            return result
        }
        func position(_ p: CGPoint, _ z: Float) -> SIMD3<Float> {
            BodyGeometry.position(BodyGeometry.pixel(p, size: size), z: z, k: k)
        }
        let chest = try read(CGPoint(x: (a.x + b.x)/2, y: (a.y + b.y)/2 - 0.035))
        let za = try read(a, near: chest)
        let zb = try read(b, near: chest)
        guard abs(za - zb) < 0.12 else { throw MissingDepth() }
        if mode == .shoulders { return simd_distance(position(a, za), position(b, zb)) }

        guard let observations = hands.results, observations.count == 2 else { throw MissingPose() }
        let pairs = try observations.map { hand in
            (try visible(hand.recognizedPoint(.wrist)), hand)
        }.sorted { $0.0.x < $1.0.x }
        func endpoint(_ shoulder: CGPoint, _ elbow: VNRecognizedPoint, _ wrist: VNRecognizedPoint,
                      _ leftOnScreen: Bool, _ z: Float) throws -> SIMD3<Float> {
            let w = try visible(wrist)
            let (base, hand) = pairs[leftOnScreen ? 0 : 1]
            let knuckle = try visible(hand.recognizedPoint(.middleMCP))
            let tip = try visible(hand.recognizedPoint(.middleTip))
            let e = try visible(elbow)
            guard hypot(w.x - base.x, w.y - base.y) < 0.06,
                  BodyGeometry.extended([shoulder, e, w, knuckle, tip]),
                  (tip.x < shoulder.x) == leftOnScreen else { throw MissingPose() }
            // A thin fingertip can sample the wall. Use the palm plane for outstretched fingers.
            let palm = CGPoint(x: (base.x + knuckle.x)/2, y: (base.y + knuckle.y)/2)
            return try position(tip, read(palm, near: z))
        }
        let first = try endpoint(a, body.recognizedPoint(.leftElbow), body.recognizedPoint(.leftWrist), a.x < b.x, za)
        let second = try endpoint(b, body.recognizedPoint(.rightElbow), body.recognizedPoint(.rightWrist), b.x < a.x, zb)
        return simd_distance(first, second)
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

private func discEntity(color: UIColor, radius: Float = 0.35) -> ModelEntity {
    let e = ModelEntity(mesh: .generateSphere(radius: radius),
                        materials: [SimpleMaterial(color: color, isMetallic: false)])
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
        view.session.delegate = self
        let config = ARWorldTrackingConfiguration()
        config.planeDetection = [.horizontal, .vertical]
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) { config.sceneReconstruction = .mesh }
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
                HStack(spacing: 24) {
                    Button("重测") { model.reset() }
                        .buttonStyle(.borderedProminent).tint(.white).foregroundStyle(.black)
                    PlusButton { model.confirm() }
                    Color.clear.frame(width: 60)
                }.padding(.bottom, 28)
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
            let g = discEntity(color: UIColor.white.withAlphaComponent(0.35))
            g.position = aim
            engine.add(g)
            let t = discEntity(color: UIColor.white.withAlphaComponent(0.35))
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
                HStack(spacing: 24) {
                    Button("重测") { model.reset() }
                        .buttonStyle(.borderedProminent).tint(.white).foregroundStyle(.black)
                    PlusButton { model.confirm() }
                    Color.clear.frame(width: 60)
                }
                .padding(.bottom, 28)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        let estimatedHits = arView.raycast(from: screenPoint, allowing: .estimatedPlane, alignment: .any)
            .map(makeARHitCandidate(type: .estimatedPlane, cameraPosition: cameraPos))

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
        updateOverlays(arView: arView, camera: camera)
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
                material.blending = .transparent(opacity: .init(floatLiteral: 0.5))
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

    private func updateOverlays(arView: ARView, camera: ARCamera?) {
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

            // 底面边、顶面边与竖直边统一用 AR 尺黄色虚线与白点绘制。
            for i in 0..<n {
                let j = (i + 1) % n
                let ba = base[i], bb = base[j]
                if let (from, to, start, end) = arClippedScreenSegment(arView: arView, from: ba, to: bb) {
                    lines.append(SegmentLineOverlay(id: "bot-\(i)", from: from, to: to, startScale: start, endScale: end))
                    appendDot("dot-bot-\(i)", world: ba, tip: from, otherTip: to, isPending: false, scale: start)
                    edgeCandidates[i].append(CandidateEdge(
                        midpoint3D: ba.midpoint(bb),
                        labelPoint: arClampedLabelPoint(CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2), in: bounds)
                    ))
                }
                if hasHeight {
                    let ta = top[i], tb = top[j]
                    if let (from, to, start, end) = arClippedScreenSegment(arView: arView, from: ta, to: tb) {
                        lines.append(SegmentLineOverlay(id: "top-\(i)", from: from, to: to, startScale: start, endScale: end))
                        appendDot("dot-top-\(i)", world: ta, tip: from, otherTip: to, isPending: false, scale: start)
                        edgeCandidates[i].append(CandidateEdge(
                            midpoint3D: ta.midpoint(tb),
                            labelPoint: arClampedLabelPoint(CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2), in: bounds)
                        ))
                    }
                    if let (from, to, start, end) = arClippedScreenSegment(arView: arView, from: ba, to: ta) {
                        lines.append(SegmentLineOverlay(id: "vert-\(i)", from: from, to: to, startScale: start, endScale: end))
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
        if fixed { return "测完了，点重测再来" }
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
        signedHeight = h
        liveHeight = abs(Double(h))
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
