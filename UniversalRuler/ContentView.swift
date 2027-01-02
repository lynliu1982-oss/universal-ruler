import SwiftUI
import AVKit
import StoreKit
import Security
import UIKit
import Photos
import CoreImage

// All SwiftUI pages and strings rendered outside SwiftUI use this language selection.
enum RulerLanguage {
    static let supported = ["en", "zh-Hans", "zh-Hant", "ja", "de", "fr", "es", "pt", "ko"]

    static func identifier(_ selection: String) -> String {
        if supported.contains(selection) { return selection }
        return Bundle.preferredLocalizations(from: supported, forPreferences: Locale.preferredLanguages).first ?? "en"
    }

    static var current: String {
        identifier(UserDefaults.standard.string(forKey: "rulerLanguage") ?? "")
    }

    static func text(_ key: String, _ arguments: CVarArg...) -> String {
        let language = current
        let bundle = Bundle.main.path(forResource: language, ofType: "lproj")
            .flatMap { Bundle(path: $0) } ?? Bundle.main
        let value = bundle.localizedString(forKey: key, value: key, table: nil)
        return arguments.isEmpty ? value : String(format: value, locale: Locale(identifier: language), arguments: arguments)
    }
}

// A tap or one continuous stationary hold. No pan recognizer on the tile:
// movement before the hold belongs to the enclosing scroll view.
private struct HomeCardInput: UIViewRepresentable {
    let activate: () -> Void
    let press: (UIGestureRecognizer.State, CGPoint, CGRect) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var input: HomeCardInput
        init(_ input: HomeCardInput) { self.input = input }

        // A moving finger fails the hold at 8 pt and the scroll pan takes over.
        // Once the hold begins, that same pan must not cancel the reorder.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard let scroll = other.view as? UIScrollView else { return false }
            return other === scroll.panGestureRecognizer
        }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            if gesture.state == .ended { input.activate() }
        }

        @objc func held(_ gesture: UILongPressGestureRecognizer) {
            guard let view = gesture.view, let window = view.window else {
                input.press(.cancelled, .zero, .zero)
                return
            }
            input.press(gesture.state, gesture.location(in: window), view.convert(view.bounds, to: window))
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let hold = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.held(_:)))
        hold.delegate = context.coordinator
        hold.minimumPressDuration = 0.40
        hold.allowableMovement = 8
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.require(toFail: hold)
        view.addGestureRecognizer(hold)
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.input = self
    }
}

struct ContentView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("rulerLanguage") private var language = ""
    @State private var showSettings = false
    private var appLocale: Locale { Locale(identifier: RulerLanguage.identifier(language)) }
    private static var needsGuide: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("--ruler-") }) { return false }
        #endif
        let defaults = UserDefaults.standard
        return !defaults.bool(forKey: "guide.completed") ||
            (defaults.bool(forKey: "developerMode") && defaults.bool(forKey: "guide.repeat"))
    }
    @State private var showingGuide = ContentView.needsGuide
    @State private var showSubscriptions = ContentView.needsGuide
    @State private var hardPaywall = false
    @State private var checkedLaunchAccess = false
    @StateObject private var rulerSubscription = RulerSubscription()

    private enum HomeModule: String, CaseIterable {
        case ar, height, phone, laser, level, protractor, object
    }
    @AppStorage("homeModuleOrder") private var savedOrder = ""
    @State private var dragging: HomeModule?
    @State private var preview: [HomeModule]?
    @State private var gridFrame: CGRect = .zero
    @State private var finger: CGPoint?
    @State private var grabOffset: CGSize = .zero
    @State private var selectedModule: HomeModule?
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .title3) private var titleHeight: CGFloat = 28
    @ScaledMetric(relativeTo: .footnote) private var detailHeight: CGFloat = 36
    private let columnGap: CGFloat = 10
    private let rowGap: CGFloat = 11
    private let artworkHeight: CGFloat = 122
    private var tileHeight: CGFloat { artworkHeight + titleHeight + detailHeight + 38 }
    private var columnCount: Int { dynamicTypeSize.isAccessibilitySize ? 1 : 2 }
    private var ink: Color { colorScheme == .dark ? Color(red: 0.88, green: 0.94, blue: 0.86) : Color(red: 0.08, green: 0.25, blue: 0.15) }

    private var homeOrder: [HomeModule] {
        var seen = Set<HomeModule>()
        let saved = savedOrder.split(separator: ",").compactMap { HomeModule(rawValue: String($0)) }
        return (saved + HomeModule.allCases).filter { seen.insert($0).inserted }
    }

    private func tileWidth(_ gridWidth: CGFloat) -> CGFloat {
        max(1, (gridWidth - CGFloat(columnCount - 1) * columnGap) / CGFloat(columnCount))
    }

    private func gridHeight(_ count: Int) -> CGFloat {
        let rows = (count + columnCount - 1) / columnCount
        return CGFloat(rows) * tileHeight + CGFloat(max(0, rows - 1)) * rowGap
    }

    private func center(of index: Int, width: CGFloat) -> CGPoint {
        let w = tileWidth(width)
        return CGPoint(x: w / 2 + CGFloat(index % columnCount) * (w + columnGap),
                       y: tileHeight / 2 + CGFloat(index / columnCount) * (tileHeight + rowGap))
    }

    private func floatingCenter(width: CGFloat) -> CGPoint {
        let w = tileWidth(width)
        let h = gridHeight(homeOrder.count)
        guard let finger else { return center(of: 0, width: width) }
        return CGPoint(x: min(max(w / 2, finger.x - gridFrame.minX - grabOffset.width), width - w / 2),
                       y: min(max(tileHeight / 2, finger.y - gridFrame.minY - grabOffset.height), h - tileHeight / 2))
    }

    private func updateOrder(width: CGFloat) {
        guard let dragging, let from = homeOrder.firstIndex(of: dragging), finger != nil else { return }
        let point = floatingCenter(width: width)
        let column = Int(((point.x - tileWidth(width) / 2) / (tileWidth(width) + columnGap)).rounded())
        let row = Int(((point.y - tileHeight / 2) / (tileHeight + rowGap)).rounded())
        let target = min(homeOrder.count - 1, max(0, row * columnCount + column))
        var next = homeOrder
        next.remove(at: from)
        next.insert(dragging, at: target)
        guard next != preview else { return }
        preview = next
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func finishDrag(commit: Bool) {
        if commit, let preview, preview != homeOrder {
            savedOrder = preview.map(\.rawValue).joined(separator: ",")
        }
        dragging = nil
        preview = nil
        finger = nil
        grabOffset = .zero
    }

    private func openModule(_ item: HomeModule) {
        guard dragging == nil, selectedModule == nil else { return }
        UsageCounter.shared.tap("mod_" + item.rawValue)
        selectedModule = item
    }

    private func handlePress(_ state: UIGestureRecognizer.State, on item: HomeModule,
                             at point: CGPoint, tile: CGRect, width: CGFloat) {
        switch state {
        case .began:
            guard dragging == nil, selectedModule == nil,
                  let index = homeOrder.firstIndex(of: item) else { return }
            // Start from the touched view itself, even before a layout update arrives.
            let initial = center(of: index, width: width)
            gridFrame = CGRect(x: tile.midX - initial.x, y: tile.midY - initial.y,
                               width: width, height: gridHeight(homeOrder.count))
            grabOffset = CGSize(width: point.x - tile.midX, height: point.y - tile.midY)
            dragging = item
            preview = homeOrder
            finger = point
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .changed, .ended:
            guard dragging == item else { return }
            finger = point
            updateOrder(width: width)
            if state == .ended { finishDrag(commit: true) }
        case .cancelled, .failed:
            if dragging == item { finishDrag(commit: false) }
        default:
            break
        }
    }

    private func moduleInfo(_ item: HomeModule) -> (title: LocalizedStringKey, detail: LocalizedStringKey, image: String) {
        switch item {
        case .ar: return ("AR Ruler", "Measure with your camera", "HomeSofa")
        case .height: return ("Measure Height", "Measure with LiDAR", "HomeHeight")
        case .laser: return ("Laser Distance", "Measure distance to a target", "HomeLaser")
        case .phone: return ("Screen Ruler", "Read the on-screen scale", "HomeScreen")
        case .object: return ("Object Size", "Measure length, width and height", "HomeChair")
        case .level: return ("Level", "Check if a surface is level", "HomeLevel")
        case .protractor: return ("Protractor", "Measure angles", "HomeAngle")
        }
    }

    @ViewBuilder
    private func destination(for item: HomeModule) -> some View {
        switch item {
        case .ar: ARMeasureView(mode: .length).toolbar(.visible, for: .navigationBar)
        case .height: HeightMeasureView().toolbar(.visible, for: .navigationBar).swipeBackToPrevious()
        case .laser: ARMeasureView(mode: .laser).toolbar(.visible, for: .navigationBar).swipeBackToPrevious()
        case .phone: RulerView().swipeBackToPrevious()
        case .object: ObjectMeasureView().toolbar(.visible, for: .navigationBar).swipeBackToPrevious()
        case .level: AppleLevelView().toolbar(.visible, for: .navigationBar).swipeBackToPrevious()
        case .protractor: ARMeasureView(mode: .angle).toolbar(.visible, for: .navigationBar).swipeBackToPrevious()
        }
    }

    private func homeCard(_ item: HomeModule, floating: Bool = false) -> some View {
        let info = moduleInfo(item)
        let shape = RoundedRectangle(cornerRadius: 32, style: .continuous)
        let content = VStack(spacing: 7) {
            Image(info.image).resizable().scaledToFit()
                .frame(maxWidth: .infinity)
                .frame(height: artworkHeight)
                .shadow(color: .black.opacity(0.12), radius: 4, y: 4)
                .padding(.horizontal, 2)
                .accessibilityHidden(true)
            Text(info.title)
                .font(.title3.bold())
                .foregroundStyle(ink)
                .lineLimit(1).minimumScaleFactor(0.62)
                .frame(height: titleHeight)
            Text(info.detail)
                .font(.footnote)
                .foregroundStyle(ink.opacity(0.74))
                .multilineTextAlignment(.center)
                .lineLimit(2).minimumScaleFactor(0.7)
                .frame(height: detailHeight, alignment: .top)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        return Group {
            if floating {
                content
                    .background(colorScheme == .dark ? Color(red: 0.20, green: 0.28, blue: 0.21) :
                                Color(red: 0.99, green: 0.99, blue: 0.94), in: shape)
                    .clipShape(shape)
                    .shadow(color: .black.opacity(0.23), radius: 12, x: 0, y: 7)
            } else {
                content.modifier(HomeToolGlass(shape: shape))
            }
        }
        .scaleEffect(0.94, anchor: .center)
        .contentShape(shape)
    }

    private func homeTile(_ item: HomeModule, width: CGFloat) -> some View {
        let info = moduleInfo(item)
        return ZStack {
            // Keep the recognizers mounted when the floating artwork takes over.
            homeCard(item)
                .allowsHitTesting(false)
                .opacity(dragging == item ? 0 : 1)
            HomeCardInput(activate: { openModule(item) }) { state, point, tile in
                handlePress(state, on: item, at: point, tile: tile, width: width)
            }
        }
        .frame(width: tileWidth(width), height: tileHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(info.title))
        .accessibilityHint(Text(info.detail))
        .accessibilityIdentifier("home.card." + item.rawValue)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { openModule(item) }
    }

    private func homeGrid(width: CGFloat) -> some View {
        let order = preview ?? homeOrder
        return ZStack(alignment: .topLeading) {
            ForEach(homeOrder, id: \.self) { item in
                // Keep the active touch surface still. Only the floating copy
                // follows the finger and the surrounding cards move into place.
                let slots = item == dragging ? homeOrder : order
                let index = slots.firstIndex(of: item) ?? 0
                homeTile(item, width: width)
                    .position(center(of: index, width: width))
                    .animation(.spring(response: 0.28, dampingFraction: 0.88), value: index)
                    .id(item)
            }
            if let dragging {
                homeCard(dragging, floating: true)
                    .frame(width: tileWidth(width), height: tileHeight)
                    .position(floatingCenter(width: width))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .zIndex(1)
            }
        }
        .frame(width: width, height: gridHeight(order.count))
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .global)
        } action: { frame in
            gridFrame = frame
            if dragging != nil { updateOrder(width: width) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active && dragging != nil { finishDrag(commit: false) }
            if phase == .active && checkedLaunchAccess {
                Task { await recheckExpiredAccess() }
            }
        }
        .onDisappear {
            if dragging != nil { finishDrag(commit: false) }
        }
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 13) {
                        // 邀请评价卡：紧跟表头下边（构建 125，同步 app-review-kit 标准模板）
                        ReviewCardView()

                        homeGrid(width: max(1, min(geometry.size.width - 24, 560)))
                            .overlay(alignment: .top) { Color.clear.frame(height: 1).id("home-grid-start").allowsHitTesting(false) }
                            .overlay(alignment: .bottom) { Color.clear.frame(height: 1).id("home-grid-end").allowsHitTesting(false) }
                    }
                    .frame(width: max(1, min(geometry.size.width - 24, 560)))
                    .padding(.horizontal, 12)
                    .padding(.top, 12)
                    .padding(.bottom, 20)
                    .frame(width: max(1, geometry.size.width))
                }
                .task(id: dragging) {
                    guard dragging != nil else { return }
                    let viewport = geometry.frame(in: .global)
                    while !Task.isCancelled && dragging != nil {
                        if let finger {
                            if finger.y > viewport.maxY - 66 && gridFrame.maxY > viewport.maxY + 16 {
                                withAnimation(.easeOut(duration: 0.3)) { scroll.scrollTo("home-grid-end", anchor: .bottom) }
                            } else if finger.y < viewport.minY + 108 && gridFrame.minY < viewport.minY + 50 {
                                withAnimation(.easeOut(duration: 0.3)) { scroll.scrollTo("home-grid-start", anchor: .top) }
                            }
                        }
                        try? await Task.sleep(nanoseconds: 350_000_000)
                    }
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    homeHeader
                        .frame(maxWidth: 544)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .background(.ultraThinMaterial)
                        .overlay(alignment: .bottom) { Divider() }
                }
                .background { RulerBackdrop() }
                }
            }
            .navigationDestination(item: $selectedModule) { item in
                destination(for: item)
            }
            .navigationTitle("Universal Ruler")
            .toolbar(.hidden, for: .navigationBar)
            .fullScreenCover(isPresented: $showSubscriptions) {
                Group {
                if showingGuide {
                    RulerGuide {
                        await rulerSubscription.refreshAccess()
                        UserDefaults.standard.set(true, forKey: "guide.completed")
                        checkedLaunchAccess = true
                        if rulerSubscription.active {
                            showSubscriptions = false
                        } else {
                            hardPaywall = RulerAccessPolicy.requiresSubscription(
                                firstSeen: RulerFirstUseStore.firstSeen(), now: Date(), isMember: false)
                        }
                        showingGuide = false
                    }
                } else {
                    RulerPaywall(store: rulerSubscription, hard: $hardPaywall)
                }
            }
            .environment(\.locale, appLocale)
            .interactiveDismissDisabled(showingGuide || hardPaywall)
            }
            .task { await checkLaunchAccess() }
            .task { await rulerSubscription.observe() }
            .onChange(of: rulerSubscription.active) { _, active in
                if active && showSubscriptions && !showingGuide {
                    hardPaywall = false
                    showSubscriptions = false
                }
            }
            .sheet(isPresented: $showSettings) {
                RulerSettings(language: $language).environment(\.locale, appLocale)
            }
        }.environment(\.locale, appLocale)
        .onAppear { ReviewKit.scheduleOnLaunch(); UsageCounter.shared.start() }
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

    @MainActor
    private func checkLaunchAccess() async {
        guard !checkedLaunchAccess else { return }
        if showingGuide { _ = RulerFirstUseStore.firstSeen(); return }
        await rulerSubscription.refreshAccess()
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--ruler-test-hard-paywall") || args.contains("--ruler-test-soft-paywall") {
            checkedLaunchAccess = true
            hardPaywall = args.contains("--ruler-test-hard-paywall")
            showSubscriptions = true
            return
        }
        if args.contains("--ruler-ui-test") {
            checkedLaunchAccess = true
            return
        }
        #endif
        checkedLaunchAccess = true
        let firstSeen = RulerFirstUseStore.firstSeen()
        guard !rulerSubscription.active else { return }
        hardPaywall = RulerAccessPolicy.requiresSubscription(
            firstSeen: firstSeen, now: Date(), isMember: false)
        showSubscriptions = true
    }

    @MainActor
    private func recheckExpiredAccess() async {
        await rulerSubscription.refreshAccess()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ruler-ui-test") { return }
        #endif
        guard !rulerSubscription.active else { return }
        if RulerAccessPolicy.requiresSubscription(firstSeen: RulerFirstUseStore.firstSeen(),
                                                  now: Date(), isMember: false) {
            hardPaywall = true
            showSubscriptions = true
        }
    }

    private var brand: some View {
        HStack(spacing: 8) {
            Image("TapeMeasureLogo")
                .resizable().scaledToFit()
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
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
                UsageCounter.shared.tap("home_crown")
                showSubscriptions = true
            }
            headerButton("gearshape", label: "Settings", color: ink) {
                UsageCounter.shared.tap("home_settings")
                showSettings = true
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


}

private struct RulerBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        LinearGradient(
            colors: colorScheme == .dark ?
            [Color(red: 0.16, green: 0.24, blue: 0.17), Color(red: 0.26, green: 0.24, blue: 0.18)] :
            [Color(red: 0.82, green: 0.90, blue: 0.79), Color(red: 0.96, green: 0.96, blue: 0.89), Color(red: 1.0, green: 0.95, blue: 0.84)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
            .ignoresSafeArea()
    }
}

// Keep a separate counter at each entrance. A pause starts a new sequence.
private struct DeveloperBadge: View {
    let compact: Bool
    @AppStorage("developerMode") private var enabled = false
    @State private var taps = 0
    @State private var previous: TimeInterval = 0
    @State private var presented = false

    var body: some View {
        Button {
            let now = ProcessInfo.processInfo.systemUptime
            taps = now - previous < 1.2 ? taps + 1 : 1
            previous = now
            guard taps == 7 else { return }
            taps = 0
            enabled = true
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            presented = true
        } label: {
            HStack(spacing: 7) {
                Image("TapeMeasureLogo").resizable().scaledToFit()
                    .frame(width: compact ? 23 : 38, height: compact ? 23 : 38)
                    .clipShape(RoundedRectangle(cornerRadius: compact ? 6 : 10))
                if !compact {
                    Text("Universal Ruler").font(.title3.bold()).lineLimit(1).minimumScaleFactor(0.65)
                }
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Universal Ruler"))
        .sheet(isPresented: $presented) {
            VStack(spacing: 20) {
                Toggle("Developer mode", isOn: $enabled).font(.headline)
                Button("Done") { presented = false }.buttonStyle(.borderedProminent)
            }
            .padding(24)
            .background { RulerBackdrop() }
            .presentationDetents([.height(200), .medium])
        }
    }
}

private struct RulerSettings: View {
    @AppStorage("guide.repeat") private var repeatGuide = false
    @AppStorage("developerMode") private var diagnosticsEnabled = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var language: String
    @AppStorage(RulerUnitPreference.key) private var unitPreference = RulerUnitPreference.saved()
    @AppStorage("ar.autoSnapEndpoints") private var snap = true
    @AppStorage("ar.autoDetectSegments") private var detect = true
    private let languages = [
        ("en", "English"), ("zh-Hans", "简体中文"), ("zh-Hant", "繁體中文"),
        ("ja", "日本語"), ("de", "Deutsch"), ("fr", "Français"),
        ("es", "Español"), ("pt", "Português"), ("ko", "한국어")
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                DeveloperBadge(compact: false)
                Spacer()
                Button("Done") { dismiss() }
                    .font(.subheadline.bold())
                    .padding(.horizontal, 16).frame(minHeight: 44)
                    .modifier(HomeToolGlass(shape: Capsule()))
                    .buttonStyle(.plain)
            }
            .padding(.vertical, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Settings").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    group("Language", symbol: "globe") {
                        option(Text("Follow System"), selected: language.isEmpty) { language = "" }
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6),
                                                 count: typeSize.isAccessibilitySize ? 1 : 3), spacing: 6) {
                            ForEach(languages.indices, id: \.self) { index in
                                let entry = languages[index]
                                option(Text(verbatim: entry.1), selected: language == entry.0) {
                                    language = entry.0
                                }
                            }
                        }
                    }
                    group("Units", symbol: "ruler") {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6),
                                                 count: typeSize.isAccessibilitySize ? 1 : 3), spacing: 6) {
                            option(Text("System Units"), selected: unitPreference == .system) { unitPreference = .system }
                            option(Text("Metric (cm / m)"), selected: unitPreference == .metric) { unitPreference = .metric }
                            option(Text("Imperial (in / ft)"), selected: unitPreference == .imperial) { unitPreference = .imperial }
                        }
                    }
                    group("AR Ruler", symbol: "viewfinder") {
                        Toggle("Snap to endpoints", isOn: $snap).frame(minHeight: 40)
                        Divider()
                        Toggle("Detect rectangles", isOn: $detect).frame(minHeight: 40)
                    }
                    group("Developer mode", symbol: "hammer") {
                    Toggle("Developer mode", isOn: $diagnosticsEnabled)
                    if diagnosticsEnabled {
                        Toggle("Guide.12", isOn: $repeatGuide)
                        Divider()
                        Text("AR Ruler").bold()
                        Text(verbatim: ARMeasureModel.lastDiagnosticReport)
                            .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    }
                }
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                       let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
                        Text(verbatim: "v\(version) (\(build))")
                            .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                    }
                }
                .padding(.bottom, 18)
            }
            .scrollIndicators(.hidden)
        }
        .frame(maxWidth: 550)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
        .background { RulerBackdrop() }
    }

    private func group<Content: View>(_ title: LocalizedStringKey, symbol: String,
                                      @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol).font(.headline)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(HomeToolGlass(shape: RoundedRectangle(cornerRadius: 24, style: .continuous)))
    }

    private func option(_ title: Text, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            title.font(.subheadline.weight(.semibold))
                .minimumScaleFactor(0.75).multilineTextAlignment(.center)
                .foregroundStyle(selected ? Color.black : Color.primary)
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(selected ? Color(red: 1, green: 0.82, blue: 0.17) : Color.secondary.opacity(0.1),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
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
                    .regular.tint(Color(white: 0.90).opacity(colorScheme == .dark ? 0.13 : 0.29)).interactive(),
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

import AVFoundation
import Vision
import simd

import CoreMotion
import ARKit
import RealityKit

private struct HeightSampleProgress: View {
    let filled: Int
    let total: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(0..<total, id: \.self) { index in
                    Capsule()
                        .fill(index < filled ? Color.yellow : Color.white.opacity(0.28))
                        .frame(width: 23, height: 6)
                }
            }
            if filled == total {
                Label("Done", systemImage: "checkmark").foregroundStyle(.white)
            } else {
                Text(verbatim: "\(filled)/\(total)").monospacedDigit()
            }
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 14).frame(height: 34)
        .background(.black.opacity(0.62), in: Capsule())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: filled)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(filled == total ? Text("Done") : Text("Measuring…"))
        .accessibilityValue(Text(verbatim: "\(filled)/\(total)"))
    }
}

private struct HeightMeasureView: View {
    @Environment(\.scenePhase) private var phase
    @State private var generation = 0
    @State private var state: HeightState = .frame
    @State private var debug = HeightDebug()
    @State private var measuring = false
    @AppStorage("developerMode") private var developerMode = false
    @StateObject private var snapshotStore = HeightSnapshotStore()
    @State private var isSavingPhoto = false
    @State private var saveMessage: String?

    private var result: Float? {
        if case .done(let value) = state { return value }
        return nil
    }

    private func reset(start: Bool) {
        generation += 1
        state = .frame
        debug = HeightDebug()
        measuring = start
        snapshotStore.cameraStopped = false
        snapshotStore.frame = HeightVisual()
        saveMessage = nil
    }

    var body: some View {
        ZStack {
            Color.black
            if (phase == .active || result != nil) && !snapshotStore.cameraStopped {
                HeightCamera(status: $state, debug: $debug, store: snapshotStore, measuring: measuring)
                    .id(generation)
            }
            HeightScene(frame: snapshotStore.frame, meters: result, measuring: measuring)
                .id(result != nil)
                .allowsHitTesting(false)
        }
        .ignoresSafeArea()
        .overlay(alignment: .topLeading) {
            if developerMode { HeightReadout(debug: debug).padding(.leading, 8) }
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 10) {
                Group {
                    switch state {
                    case .unsupported: Text("A rear LiDAR camera is required")
                    case .denied:
                        Button("Allow camera access in Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                    case .failure: Text("Camera unavailable")
                    case .floor: Text("Show a small patch of floor beneath both feet and hold the phone steady.")
                    case .depth: Text("No height reading. Stand 1–4 m away with head and feet in view.")
                    case .frame:
                        if measuring { Text("Fit one person in the frame from head to toe") }
                    case .steady, .checking, .done: EmptyView()
                    }
                }
                .font(.subheadline).foregroundStyle(.white).shadow(radius: 3)
                if let saveMessage {
                    Text(LocalizedStringKey(saveMessage)).font(.footnote).foregroundStyle(.white).shadow(radius: 3)
                }
                if measuring && state != .failure && state != .denied && state != .unsupported {
                    HeightSampleProgress(filled: result == nil ? debug.progress : debug.sampleLimit,
                                         total: debug.sampleLimit)
                }
                if state != .denied && state != .unsupported {
                    HStack(spacing: 14) {
                        let busy = measuring && result == nil && state != .failure
                        Button {
                            if result != nil || state == .failure { reset(start: true) }
                            else { measuring = true }
                        } label: {
                            Group {
                                if busy { Text("Measuring…") }
                                else if result != nil { Text("Measure again") }
                                else { Text("Start measuring") }
                            }
                            .font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                            .foregroundStyle(busy ? Color.white : .black)
                            .frame(width: 196, height: 52)
                            .background(busy ? Color.black.opacity(0.48) : .yellow, in: Capsule())
                        }
                        .buttonStyle(.plain).disabled(busy || isSavingPhoto)
                        if result != nil {
                            MeasurementShutter(saving: isSavingPhoto, action: saveSnapshot)
                        }
                    }
                }
            }
            .multilineTextAlignment(.center).padding()
        }
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .navigationTitle("Measure Height").navigationBarTitleDisplayMode(.inline)
        .onChange(of: phase) { _, new in if new != .active && result == nil { reset(start: false) } }
    }

    @MainActor private func saveSnapshot() {
        guard !isSavingPhoto, let meters = result, let base = snapshotStore.frame.photo else { return }
        let width: CGFloat = 390
        let renderer = ImageRenderer(content: HeightScene(frame: snapshotStore.frame, meters: meters,
            measuring: false, animate: false).frame(width: width, height: width * base.size.height / base.size.width))
        renderer.scale = base.size.width / width
        guard let composed = renderer.uiImage else { showSaveMessage("Save failed"); return }
        isSavingPhoto = true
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


}

// A rounded guide, independent of the raw mask used by measureStanding.
private struct HeightPersonGuide: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 50, y: 0))
        p.addCurve(to: CGPoint(x: 61, y: 38), control1: CGPoint(x: 75, y: 0), control2: CGPoint(x: 71, y: 29))
        p.addCurve(to: CGPoint(x: 94, y: 63), control1: CGPoint(x: 55, y: 47), control2: CGPoint(x: 90, y: 41))
        p.addQuadCurve(to: CGPoint(x: 100, y: 139), control: CGPoint(x: 100, y: 91))
        p.addCurve(to: CGPoint(x: 84, y: 139), control1: CGPoint(x: 100, y: 152), control2: CGPoint(x: 85, y: 152))
        p.addQuadCurve(to: CGPoint(x: 79, y: 96), control: CGPoint(x: 81, y: 107))
        p.addCurve(to: CGPoint(x: 77, y: 283), control1: CGPoint(x: 77, y: 141), control2: CGPoint(x: 81, y: 224))
        p.addCurve(to: CGPoint(x: 53, y: 281), control1: CGPoint(x: 78, y: 307), control2: CGPoint(x: 53, y: 303))
        p.addLine(to: CGPoint(x: 51, y: 169))
        p.addQuadCurve(to: CGPoint(x: 50, y: 165), control: CGPoint(x: 51, y: 165))
        let mirror = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 100, ty: 0)
        let otherHalf = p.applying(mirror)
        p.addPath(otherHalf)
        return p.applying(CGAffineTransform(a: rect.width / 100, b: 0, c: 0,
                                           d: rect.height / 300, tx: rect.minX, ty: rect.minY))
    }
}

private struct HeightVisual {
    var photo: UIImage?
    var box: CGRect = .zero
    var aspect: CGFloat = 9.0 / 16
}

private struct HeightScene: View {
    let frame: HeightVisual
    let meters: Float?
    let measuring: Bool
    var animate = true
    @State private var pulse = false

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let w = max(size.width, size.height * frame.aspect)
            let h = w / frame.aspect
            let gold = Color(red: 1, green: 0.82, blue: 0.16)
            ZStack {
                if let photo = frame.photo {
                    Image(uiImage: photo).resizable().frame(width: w, height: h)
                }
                if meters == nil && !frame.box.isEmpty {
                    let height = frame.box.height * h
                    let width = min(max(frame.box.width * w, height * 0.28), height * 0.39)
                    HeightPersonGuide()
                        .stroke(gold, style: StrokeStyle(lineWidth: 2,
                            lineCap: .round, lineJoin: .round))
                        .frame(width: width + 8, height: height + 8)
                        .position(x: size.width / 2 + (frame.box.midX - 0.5) * w,
                                  y: size.height / 2 + (0.5 - frame.box.midY) * h)
                        .frame(width: size.width, height: size.height)
                        .opacity(measuring ? (pulse ? 0.88 : 0.65) : 0.6)
                        .animation(.easeInOut(duration: 0.24), value: frame.box)
                        .transition(.opacity)
                }
                if let meters {
                    let x = min(size.width - 18, max(18, (size.width - w)/2 + frame.box.maxX * w + 12))
                    let top = max(12, (size.height - h)/2 + (1 - frame.box.maxY) * h)
                    let foot = min(size.height - 12, (size.height - h)/2 + (1 - frame.box.minY) * h)
                    Path { path in
                        path.move(to: CGPoint(x: x, y: top))
                        path.addLine(to: CGPoint(x: x, y: foot))
                        for y in [top, foot] {
                            path.move(to: CGPoint(x: x - 8, y: y))
                            path.addLine(to: CGPoint(x: x + 8, y: y))
                        }
                    }
                    .stroke(.white, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .shadow(color: .black.opacity(0.55), radius: 2)
                    .frame(width: size.width, height: size.height)
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(gold)
                        Text(verbatim: RulerUnitPreference.formatHeight(Double(meters))).foregroundStyle(.white)
                    }
                    .font(.system(size: 17, weight: .semibold)).monospacedDigit().fixedSize()
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(Color.black.opacity(0.68), in: Capsule())
                    .position(x: min(size.width - 63, max(63, x + 62)), y: max(60, top + (foot - top) * 0.28))
                    .frame(width: size.width, height: size.height)
                }
            }
            .frame(width: size.width, height: size.height).clipped()
        }
        .task(id: measuring && meters == nil) {
            pulse = false
            if animate && measuring && meters == nil {
                withAnimation(.easeInOut(duration: 1.65).repeatForever(autoreverses: true)) { pulse = true }
            }
        }
    }
}

private enum HeightState: Equatable {
    case frame, steady, depth, floor, checking, unsupported, denied, failure, done(Float)
}

// Live diagnostics for the optional Developer mode overlay.
private struct HeightDebug: Equatable {
    var state = "Starting"
    var pose = "No person in frame"
    var points = "-"
    var estimate = "-"
    var height = "-"
    var progress = 0
    var sampleValues: [Float] = []
    var sampleLimit = StandingHeightWindow().required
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
    @Published var frame = HeightVisual()
    @Published var cameraStopped = false
}

private struct HeightCamera: UIViewRepresentable {
    @Binding var status: HeightState
    @Binding var debug: HeightDebug
    let store: HeightSnapshotStore
    let measuring: Bool
    func makeCoordinator() -> HeightCapture {
        HeightCapture($status, debug: $debug, store: store)
    }
    func makeUIView(context: Context) -> HeightPreview {
        let view = HeightPreview()
        view.preview.videoGravity = .resizeAspectFill
        view.preview.session = context.coordinator.session
        context.coordinator.start()
        return view
    }
    func updateUIView(_ view: HeightPreview, context: Context) {
        if measuring { context.coordinator.beginMeasurement() }
    }
    static func dismantleUIView(_ view: HeightPreview, coordinator: HeightCapture) {
        coordinator.stop()
        view.preview.session = nil
    }
}

private final class HeightCapture: NSObject, AVCaptureDataOutputSynchronizerDelegate {
    private var sync: AVCaptureDataOutputSynchronizer?
    private let motion = CMMotionManager()
    private var standing = StandingHeightWindow()
    let session = AVCaptureSession()
    private static let captureQueue = DispatchQueue(label: "ruler.height", qos: .userInitiated)
    private var queue: DispatchQueue { Self.captureQueue }
    private let video = AVCaptureVideoDataOutput()
    private let depth = AVCaptureDepthDataOutput()
    private var active = true // main queue only
    private var locked = false
    private var lastFrame = -Double.infinity
    private var deviceInfo = "-"
    private let status: Binding<HeightState>
    private let debug: Binding<HeightDebug>
    private let store: HeightSnapshotStore
    init(_ status: Binding<HeightState>, debug: Binding<HeightDebug>, store: HeightSnapshotStore) {
        self.status = status
        self.debug = debug
        self.store = store
        super.init()
    }

    private func publish(_ value: HeightState) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.active else { return }
            self.status.wrappedValue = value
            self.debug.wrappedValue.state = ["frame":"Waiting for full body","steady":"Stand still","floor":"Waiting for floor","checking":"Verifying","depth":"No depth reading","unsupported":"Unsupported","denied":"Camera permission denied","failure":"Camera unavailable"].first { String(describing: value).hasPrefix($0.key) }?.value ?? "Measured"
        }
    }

    // Presentation only. The measurement window alone decides when to lock.
    private var sampleProgress = 0

    private func updateDebug(_ value: HeightDebug) {
        // Snapshot the exact rolling window on the capture queue, including resets.
        var current = value
        if standing.values.isEmpty { sampleProgress = 0 }
        current.progress = sampleProgress
        current.sampleValues = standing.values
        current.sampleLimit = standing.required
        current.spread = String(format: "%.1f", Double(standing.spread * 100))
        DispatchQueue.main.async { [weak self, current] in
            guard let self, self.active else { return }
            var updated = current
            updated.state = self.debug.wrappedValue.state
            self.debug.wrappedValue = updated
        }
    }

    func start() {
        let camera = AVCaptureDevice.default(.builtInLiDARDepthCamera, for: .video, position: .back)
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
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    private func configure(_ camera: AVCaptureDevice) {
        guard let input = try? AVCaptureDeviceInput(device: camera),
              session.canAddInput(input) else { publish(.failure); return }
        session.beginConfiguration()
        session.addInput(input)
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
        guard motion.isDeviceMotionAvailable else { publish(.failure); return }
        let pair = AVCaptureDataOutputSynchronizer(dataOutputs: [depth, video])
        sync = pair
        pair.setDelegate(self, queue: queue)
        session.startRunning()
        if !session.isRunning { motion.stopDeviceMotionUpdates(); publish(.failure) }
    }

    func dataOutputSynchronizer(_ synchronizer: AVCaptureDataOutputSynchronizer,
                                didOutput data: AVCaptureSynchronizedDataCollection) {
        guard !locked, synchronizer === sync else { return }
        guard let image = data.synchronizedData(for: video) as? AVCaptureSynchronizedSampleBufferData,
              !image.sampleBufferWasDropped else { return }
        let time = CACurrentMediaTime()
        guard time - lastFrame >= 0.125 else { return }
        if !measuring {
            lastFrame = time
            preview(image.sampleBuffer)
            return
        }
        guard let lidar = data.synchronizedData(for: depth) as? AVCaptureSynchronizedDepthData,
              !lidar.depthDataWasDropped else {
            if time - lastFrame > 1.5 {
                standing = StandingHeightWindow()
                publish(.depth)
                updateDebug(HeightDebug())
            }
            return
        }
        process(image.sampleBuffer, paired: lidar.depthData)
    }

    private let imageContext = CIContext(options: [.cacheIntermediates: false])
    private var measuring = false
    private var started = false

    func beginMeasurement() {
        guard !started else { return }
        started = true
        queue.async {
            guard !self.locked else { return }
            self.measuring = true
            self.lastFrame = -.infinity
            self.motion.deviceMotionUpdateInterval = 1.0 / 60
            self.motion.startDeviceMotionUpdates()
        }
    }

    private var lastPersonTime = -Double.infinity

    @discardableResult private func showPerson(_ box: CGRect?, sample: CMSampleBuffer, result: Float? = nil) -> Bool {
        let freeze = result != nil
        let now = CACurrentMediaTime()
        if box == nil && now - lastPersonTime < 0.45 { return false }
        if box != nil { lastPersonTime = now }
        guard let rgb = CMSampleBufferGetImageBuffer(sample) else { return false }
        let photo = CIImage(cvPixelBuffer: rgb).oriented(.right)
        var frame = HeightVisual()
        frame.aspect = photo.extent.width / photo.extent.height
        frame.box = box ?? .zero
        if freeze, let cg = imageContext.createCGImage(photo, from: photo.extent) {
            frame.photo = UIImage(cgImage: cg)
        }
        if freeze {
            guard frame.photo != nil else { return false }
            locked = true
        }
        let display = frame
        DispatchQueue.main.async { [weak self] in
            guard let self, self.active else { return }
            guard let result else {
                withAnimation(.easeInOut(duration: 0.3)) { self.store.frame = display }
                return
            }
            // Commit the photo and ruler together. Keep the preview attached
            // until stopRunning finishes so teardown cannot block this update.
            var transaction = SwiftUI.Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                self.store.frame = display
                self.status.wrappedValue = .done(result)
                self.debug.wrappedValue.state = "Measured"
            }
            self.queue.async {
                self.motion.stopDeviceMotionUpdates()
                if self.session.isRunning { self.session.stopRunning() }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.active else { return }
                    self.store.cameraStopped = true
                }
            }
        }
        return true
    }

    private func preview(_ sample: CMSampleBuffer) {
        let request = VNDetectHumanRectanglesRequest()
        request.upperBodyOnly = false
        let handler = VNImageRequestHandler(cmSampleBuffer: sample, orientation: .right, options: [:])
        try? handler.perform([request])
        let person = request.results?.filter { $0.confidence > 0.5 }.max { $0.confidence < $1.confidence }
        showPerson(person?.boundingBox, sample: sample)
    }

    private func process(_ sampleBuffer: CMSampleBuffer, paired: AVDepthData?) {
        let time = CACurrentMediaTime()
        let motionSample = motion.deviceMotion
        let interval = lastFrame == -.infinity ? 0 : time - lastFrame
        lastFrame = time
        var d = HeightDebug()
        d.device = deviceInfo
        d.depth = "OK"
        d.fps = interval > 0 ? String(format: "%.1f/s", 1 / interval) : "-"
        standing.expire(at: time)
        guard let depthData = paired else {
            d.depth = "Waiting for depth"; publish(.depth); updateDebug(d); return
        }
        d.calib = depthData.cameraCalibrationData == nil ? "No" : "Yes"
        let request = VNDetectHumanBodyPose3DRequest()
        let handler = VNImageRequestHandler(cmSampleBuffer: sampleBuffer,
            depthData: depthData, orientation: .right, options: [:])
        func retry(_ state: HeightState, _ reason: String) {
            if let box = d.humanBox { showPerson(box, sample: sampleBuffer) }
            else { preview(sampleBuffer) }
            d.pose = reason; d.height = "-"
            publish(state); updateDebug(d)
        }
        guard let motionSample else { retry(.steady, "Waiting for gravity"); return }
        let rotation = motionSample.rotationRate
        guard max(abs(rotation.x), abs(rotation.y), abs(rotation.z)) < 0.35 else {
            standing = StandingHeightWindow()
            retry(.steady, "Hold the phone steady"); return
        }
        let rectReq = VNDetectHumanRectanglesRequest()
        rectReq.upperBodyOnly = false
        let rh = VNImageRequestHandler(cmSampleBuffer: sampleBuffer, orientation: .right, options: [:])
        try? rh.perform([rectReq])
        let people = rectReq.results?.filter { $0.confidence > 0.5 } ?? []
        guard people.count == 1, let bestRect = people.first else {
            if people.count > 1 {
                standing = StandingHeightWindow()
            }
            retry(.frame, "Only one person in frame"); return
        }
        let box = bestRect.boundingBox
        d.humanBox = box; d.humanConf = bestRect.confidence
        let segmentation = VNGeneratePersonSegmentationRequest()
        segmentation.qualityLevel = .balanced
        segmentation.outputPixelFormat = kCVPixelFormatType_OneComponent8
        do { try handler.perform([request, segmentation]) }
        catch { retry(.depth, "Waiting for synchronized frames"); return }
        d.pose = request.results?.isEmpty == false ? "Person detected" : "No person in frame"
        guard let pose = request.results?.first,
              let head = try? pose.pointInImage(.topHead),
              let left = try? pose.pointInImage(.leftAnkle),
              let right = try? pose.pointInImage(.rightAnkle) else {
            retry(.frame, "Show head and both feet"); return
        }
        d.marks = [("Head", head), ("Left foot", left), ("Right foot", right)].map {
            HeightDebug.Mark(name: $0.0, x: Double($0.1.x), y: Double($0.1.y))
        }
        d.points = String(format: "h %.2f,%.2f  l %.2f,%.2f  r %.2f,%.2f",
                          Double(head.x), Double(head.y), Double(left.x), Double(left.y),
                          Double(right.x), Double(right.y))
        let vision: Float? = pose.heightEstimation == .measured ? pose.bodyHeight : nil
        d.estimate = vision.map { RulerLanguage.text("Body pose %@", String(format: "%.0f cm", Double($0 * 100))) } ?? RulerLanguage.text("No measured body pose")
        let pointsInFrame: Bool = [head, left, right].allSatisfy { (point: VNPoint) -> Bool in
            point.x > 0 && point.x < 1 && point.y > 0.01 && point.y < 0.995
        }
        guard pointsInFrame, head.y > max(left.y, right.y) else {
            retry(.frame, "Show head and both feet"); return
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
            retry(.frame, "Stand straight with feet visible"); return
        }
        let g = motionSample.gravity
        let gravity = SIMD3(Float(g.x), Float(g.y), Float(g.z))
        let reading: StandingHeight.Reading
        do {
            reading = try measureStanding(mask: mask, depth: depthData, box: box,
                head: CGPoint(x: head.x, y: head.y), left: CGPoint(x: left.x, y: left.y),
                right: CGPoint(x: right.x, y: right.y), gravity: gravity)
        } catch is MissingPose { retry(.frame, "Show head, feet and floor"); return }
        catch { retry(.floor, "Aim at flat floor near feet"); return }
        let previous = standing.values
        let result = standing.add(reading, vision: vision, time: time, box: box)
        let samples = standing.values
        if samples.isEmpty {
            sampleProgress = 0
        } else if samples == previous && result == nil {
            // Rejected reading. A missing camera frame alone does not count.
            sampleProgress = max(0, sampleProgress - 1)
        } else {
            let tolerance: Float = 0.04 + 0.000001
            if standing.spread <= tolerance {
                sampleProgress = min(samples.count, standing.required - 1)
            } else {
                // Keep the largest mutually consistent group in view. A new
                // outlier costs one segment until a replacement agrees.
                var best = 0
                for low in samples {
                    let group = samples.filter { $0 >= low && $0 - low <= tolerance }
                    let score = group.count - (group.contains(reading.meters) ? 0 : 1)
                    best = max(best, score)
                }
                sampleProgress = min(best, standing.required - 1)
            }
        }
        guard showPerson(box, sample: sampleBuffer, result: result) else {
            updateDebug(d)
            return
        }
        d.pose = "Head to floor"
        d.height = result.map { String(format: "%.1f cm", Double($0 * 100)) } ?? "Verifying"
        if result == nil { publish(.steady) }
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

struct MeasurementTopBar: View {
    let clear: () -> Void

    var body: some View {
        HStack {
            Spacer()
            Button(action: clear) { icon("trash") }
                .accessibilityLabel(Text("Clear"))
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .background(.black.opacity(0.4), in: Circle())
    }
}

struct MeasurementShutter: View {
    let saving: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                if #available(iOS 26.0, *) {
                    Circle().fill(.white.opacity(0.32))
                        .glassEffect(.regular.tint(.white.opacity(0.56)).interactive(), in: Circle())
                } else {
                    Circle().fill(.white)
                }
                if saving { ProgressView().tint(.black) }
            }
            .frame(width: 56, height: 56)
            .overlay(Circle().stroke(Color(.systemGray3), lineWidth: 3))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(saving)
        .accessibilityLabel(Text("Save"))
    }
}

struct MeasurementUndo: View {
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.uturn.backward")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 56, height: 56)
                .background(.black.opacity(0.4), in: Circle())
        }
        .disabled(!enabled)
        .accessibilityLabel(Text("Undo"))
    }
}

struct MeasurementPoint: View {
    var body: some View {
        Circle().stroke(.white, lineWidth: 3)
            .background(Circle().fill(Color.white.opacity(0.15)))
            .frame(width: 76, height: 76)
            .overlay(Image(systemName: "plus")
                .font(.system(size: 26, weight: .semibold)).foregroundStyle(.white))
    }
}

struct ObjectMeasureView: View {
    @StateObject private var model = ObjectMeasureModel()
    @State private var saving = false
    @State private var feedback: String?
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
                MeasurementTopBar(clear: { model.reset() })
                VStack(spacing: 4) {
                    Text(verbatim: model.prompt)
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
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .topTrailing) {
                        if !guideDismissed {
                            ObjectMeasureGuideOverlay { guideDismissed = true }
                                .padding(.trailing, 16)
                        }
                    }
                if let dims = model.dims {
                    Text(verbatim: RulerLanguage.text("Length %@  Width %@  Height %@", formatArDistance(dims.length, unit: model.unit), formatArDistance(dims.width, unit: model.unit), formatArDistance(model.liveHeight, unit: model.unit)))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .font(.title3.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 18))
                        .padding(.horizontal, 12)
                }
                HStack {
                    MeasurementUndo(enabled: !model.corners.isEmpty || model.closed || model.fixed) { model.undo() }
                    Spacer()
                    Button { model.confirm() } label: { MeasurementPoint() }
                    Spacer()
                    MeasurementShutter(saving: saving, action: captureObject)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let feedback {
                Text(LocalizedStringKey(feedback)).foregroundStyle(.white)
                    .padding(12).background(.black.opacity(0.75), in: Capsule())
                    .allowsHitTesting(false)
            }
        }
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .navigationTitle("Object Size")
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

    @MainActor private func captureObject() {
        guard !saving, let view = model.captureView, view.bounds.width > 0 else { return }
        saving = true
        let size = view.bounds.size
        let lines = model.segmentLines
        let dots = model.endpointDots
        let labels = model.labelOverlays
        let summary = model.dims.map { d in
            RulerLanguage.text("Length %@  Width %@  Height %@", formatArDistance(d.length, unit: model.unit), formatArDistance(d.width, unit: model.unit), formatArDistance(model.liveHeight, unit: model.unit))
        }
        view.snapshot(saveToHDR: false) { image in
            DispatchQueue.main.async {
                guard let image else { finishCapture("Capture failed. Try again."); return }
                let picture = ZStack(alignment: .bottom) {
                    Image(uiImage: image).resizable()
                    ARSegmentLinesCanvas(lines: lines)
                    AREndpointDotsOverlayView(dots: dots)
                    ARLabelOverlaysView(overlays: labels)
                    if let summary {
                        Text(verbatim: summary).font(.headline).lineLimit(1).minimumScaleFactor(0.6)
                            .foregroundStyle(.white).padding(12)
                            .background(.black.opacity(0.7), in: Capsule()).padding()
                    }
                }.frame(width: size.width, height: size.height)
                let renderer = ImageRenderer(content: picture)
                renderer.scale = CGFloat(image.cgImage?.width ?? Int(size.width)) / size.width
                guard let photo = renderer.uiImage else { finishCapture("Save failed"); return }
                PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                    guard status == .authorized || status == .limited else {
                        DispatchQueue.main.async { finishCapture("Allow photo access in Settings") }
                        return
                    }
                    PHPhotoLibrary.shared().performChanges({
                        PHAssetChangeRequest.creationRequestForAsset(from: photo)
                    }) { ok, _ in
                        DispatchQueue.main.async { finishCapture(ok ? "Saved to Photos" : "Save failed") }
                    }
                }
            }
        }
    }

    private func finishCapture(_ message: String) {
        saving = false
        feedback = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if feedback == message { feedback = nil }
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
        model.captureView = arView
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
                        text: RulerLanguage.text("Length %@", formatArDistance(dims.length, unit: model.unit)),
                        point: edge.labelPoint,
                        tint: .white
                    ))
                }
                if let edge = closestCandidate(widthCandidates) {
                    labels.append(LabelOverlay(
                        id: "dim-width",
                        text: RulerLanguage.text("Width %@", formatArDistance(dims.width, unit: model.unit)),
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
                    text: RulerLanguage.text("Height %@", formatArDistance(model.liveHeight, unit: model.unit)),
                    point: vEdge.labelPoint,
                    tint: .white
                ))
            }
        }

        model.setOverlays(lines: lines, dots: dots, labels: labels)
    }
}

private final class ObjectMeasureModel: ObservableObject {
    weak var captureView: ARView?
    let unit = RulerUnit.preferred()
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
        if fixed { return RulerLanguage.text("Measurement complete. Tap the trash icon to start over.") }
        if !closed {
            return corners.count >= 3 ? RulerLanguage.text("Add corners or aim at the first point to close the shape.") : RulerLanguage.text("Aim at base corner %@ and tap +.", String(corners.count + 1))
        }
        return RulerLanguage.text("Raise or lower your phone to align the top, then tap +.")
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
        UsageCounter.shared.tap("app_store_review")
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


// MARK: - Weekly subscription

@MainActor
private final class RulerSubscription: ObservableObject {
    static let weeklyID = "com.lennywang1331.universalruler.weekly"
    @Published private(set) var product: Product?
    @Published private(set) var trial = false
    @Published private(set) var active = false
    @Published private(set) var busy = false
    @Published var notice: LocalizedStringKey?

    func refreshAccess() async {
        for await result in StoreKit.Transaction.currentEntitlements {
            if case .verified(let transaction) = result,
               transaction.productID == Self.weeklyID, transaction.revocationDate == nil,
               !transaction.isUpgraded {
                active = true
                return
            }
        }
        active = false
    }

    func observe() async {
        for await result in StoreKit.Transaction.updates {
            guard case .verified(let transaction) = result,
                  transaction.productID == Self.weeklyID else { continue }
            await refreshAccess()
            await transaction.finish()
        }
    }

    func load() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        await refreshAccess()
        product = nil
        trial = false
        guard !active,
              let products = try? await Product.products(for: [Self.weeklyID]),
              let item = products.first, item.type == .autoRenewable,
              let info = item.subscription, info.subscriptionPeriod.unit == .week,
              info.subscriptionPeriod.value == 1 else { return }
        if let offer = info.introductoryOffer {
            let period = offer.period
            let week = (period.unit == .day && period.value == 7) ||
                (period.unit == .week && period.value == 1)
            let eligible = await info.isEligibleForIntroOffer
            if eligible {
                guard offer.paymentMode == .freeTrial, offer.periodCount == 1, week else { return }
                trial = true
            }
        }
        product = item
    }

    func purchase() async {
        guard !busy, !active, let product else { return }
        busy = true
        defer { busy = false }
        do {
            switch try await product.purchase() {
            case .success(.verified(let transaction)):
                guard transaction.productID == Self.weeklyID else { return }
                await refreshAccess()
                await transaction.finish()
                if !active { notice = "Could not verify subscription." }
            case .pending: notice = "Purchase pending approval."
            case .userCancelled: break
            default: notice = "Could not verify subscription."
            }
        } catch { notice = "Please try again later." }
    }

    func restore() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await AppStore.sync()
            await refreshAccess()
            if !active { notice = "No active subscription found." }
        } catch { notice = "Please try again later." }
    }
}

private struct RulerPaywall: View {
    @ObservedObject var store: RulerSubscription
    @Binding var hard: Bool
    @State private var logoTaps = 0
    @State private var lastLogoTap: TimeInterval = 0
    @State private var showDebugDays = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var privacy = false
    @State private var manage = false
    private let tools: [(String, LocalizedStringKey)] = [
        ("HomeHeight", "Height"), ("HomeLaser", "Distance"), ("HomeChair", "Object Size"),
        ("HomeScreen", "Screen Ruler"), ("HomeLevel", "Level"), ("HomeAngle", "Protractor")
    ]

    var body: some View {
        GeometryReader { proxy in
            let height = min(880, max(590, proxy.size.height))
            ScrollView {
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Button {
                            let now = ProcessInfo.processInfo.systemUptime
                            logoTaps = now - lastLogoTap < 2 ? logoTaps + 1 : 1
                            lastLogoTap = now
                            if logoTaps >= 7 { logoTaps = 0; showDebugDays = true }
                        } label: {
                            Image("TapeMeasureLogo").resizable().scaledToFit()
                                .frame(width: 40, height: 40)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .accessibilityLabel(Text("Universal Ruler"))
                        Text("Universal Ruler").font(.title2.bold()).minimumScaleFactor(0.7)
                        Spacer()
                        if !hard || store.active {
                            Button { UsageCounter.shared.tap("paywall_close"); dismiss() } label: {
                                Image(systemName: "xmark").font(.headline).foregroundStyle(.secondary)
                                    .frame(width: 44, height: 44).background(.white.opacity(0.64), in: Circle())
                            }.accessibilityLabel(Text("Close")).accessibilityIdentifier("paywall.close")
                        }
                    }
                    Spacer(minLength: 0)
                    Text("One App to\nMeasure It All")
                        .font(.system(size: min(42, height * 0.049), weight: .heavy))
                        .lineLimit(2).minimumScaleFactor(0.63).accessibilityAddTraits(.isHeader)
                    Image("HomeSofa").resizable().scaledToFit()
                        .frame(height: height * 0.252)
                        .accessibilityLabel(Text("AR Ruler"))
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6),
                                             count: typeSize.isAccessibilitySize ? 2 : 3), spacing: 10) {
                        ForEach(tools.indices, id: \.self) { index in
                            VStack(spacing: 3) {
                                Image(tools[index].0).resizable().scaledToFit()
                                    .frame(height: height * 0.065)
                                    .padding(8)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: height * 0.092)
                                    .modifier(HomeToolGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous)))
                                    .accessibilityHidden(true)
                                Text(tools[index].1).font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.black.opacity(0.72))
                                    .minimumScaleFactor(0.77).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    Spacer(minLength: 2)
                    checkout
                    footer.frame(maxWidth: .infinity)
                }
                .frame(maxWidth: 480, minHeight: max(0, proxy.size.height - 16))
                .padding(.horizontal, 20).padding(.vertical, 8)
                .frame(maxWidth: .infinity)
            }
        }
        .multilineTextAlignment(.center)
        .buttonStyle(.plain)
        .foregroundStyle(Color(white: 0.14))
        .background {
            ZStack {
                Color(red: 1, green: 0.985, blue: 0.95)
                RadialGradient(colors: [Color(red: 0.68, green: 0.96, blue: 0.9), .clear],
                               center: .topLeading, startRadius: 0, endRadius: 520)
                RadialGradient(colors: [Color(red: 1, green: 0.85, blue: 0.84), .clear],
                               center: .bottomTrailing, startRadius: 0, endRadius: 490)
            }.ignoresSafeArea()
        }
        .preferredColorScheme(.light)
        .task {
            store.notice = nil
            await store.load()
        }
        .confirmationDialog("开发者页面", isPresented: $showDebugDays, titleVisibility: .visible) {
            Button("天数归零") { RulerFirstUseStore.setElapsedDays(0); hard = false }
            Button("天数打满（7天）") { RulerFirstUseStore.setElapsedDays(7); hard = !store.active }
            Button("减1天") { adjustDays(-1) }
            Button("加1天") { adjustDays(1) }
            Button("取消", role: .cancel) { }
        } message: {
            Text(String(format: "已用 %.2f 天", RulerFirstUseStore.elapsedDays()))
        }
        .manageSubscriptionsSheet(isPresented: $manage)
        .onChange(of: manage) { _, showing in
            if !showing { Task { await store.load() } }
        }
        .alert("Universal Ruler", isPresented: Binding(get: { store.notice != nil },
                                                      set: { if !$0 { store.notice = nil } })) {
            Button("Done") { store.notice = nil }
        } message: { if let notice = store.notice { Text(notice) } }
        .sheet(isPresented: $privacy) {
            NavigationStack {
                ScrollView {
                    Text("Camera and depth data are processed on your device. Saved measurement photos go to your photo library. Apple handles subscriptions and restores. The app contacts Apple for App Store information.")
                        .padding()
                }
                .navigationTitle("Privacy")
                .toolbar { Button("Done") { privacy = false } }
            }
        }
    }

    private func adjustDays(_ change: Double) {
        let days = max(0, RulerFirstUseStore.elapsedDays() + change)
        RulerFirstUseStore.setElapsedDays(days)
        hard = !store.active && days >= 7
    }

    private var actionTitle: LocalizedStringKey {
        if store.active { return "Manage subscription" }
        if store.product == nil { return "Try again" }
        return store.trial ? "Start free trial" : "Subscribe"
    }

    private var checkout: some View {
        VStack(spacing: 6) {
            Button {
                if store.active { manage = true }
                else if store.product == nil { Task { await store.load() } }
                else { UsageCounter.shared.tap("free_trial"); Task { await store.purchase() } }
            } label: {
                Group {
                    if store.busy { ProgressView().tint(.black) }
                    else { Text(actionTitle).font(.title2.bold()) }
                }
                .foregroundStyle(Color(white: 0.14))
                .frame(maxWidth: .infinity, minHeight: 56)
                .background(Color(red: 1, green: 0.81, blue: 0.04), in: Capsule())
                .contentShape(Capsule())
            }
            .disabled(store.busy)
            Text("AR ruler, height, distance and more.")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color(white: 0.18))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("paywall.subscription.benefits")
            Text("Use all tools free for 7 days.")
                .font(.footnote)
                .foregroundStyle(Color(white: 0.26))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("paywall.subscription.terms")
            if store.active {
                Text("Subscription active").font(.subheadline)
            } else if let product = store.product {
                VStack(spacing: 2) {
                    if store.trial {
                        Text("After the 7-day trial, \(product.displayPrice)/week.")
                    } else {
                        Text("\(product.displayPrice)/week.")
                    }
                    Text("Renews automatically until canceled.")
                }.font(.footnote)
            } else if !store.busy {
                Text("Subscription unavailable.").font(.footnote)
            }
        }.foregroundStyle(Color(white: 0.32))
    }

    private var footer: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 0)) :
            AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Button("Restore Purchases") { Task { await store.restore() } }
                .disabled(store.busy).frame(minHeight: 44)
            Link("Terms", destination: URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!)
                .frame(minHeight: 44)
            Button("Privacy") { privacy = true }.frame(minHeight: 44)
        }
        .font(.footnote).foregroundStyle(Color(white: 0.32))
    }
}

// 使用计数（2027-01-01 用户定）：每个按钮一个字段，按设备+日期累计点击次数。
// 本地计数存 UserDefaults，定时批量上传；接口地址等后端建好后填 endpoint（留空只计数不上传）。
final class UsageCounter {
    static let shared = UsageCounter()
    // TODO: 后端管理会话建好数据库后把接收接口地址填这里。
    private let endpoint = "https://voicebrain.duckdns.org/usage/universal-ruler"
    private let defaults = UserDefaults.standard
    private let storeKey = "usageCountsByDay"
    private var timer: Timer?

    private var deviceID: String {
        let account = "usageDeviceID"
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrAccount as String: account,
                                    kSecReturnData as String: true]
        var item: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
           let data = item as? Data, let id = String(data: data, encoding: .utf8) { return id }
        let id = UUID().uuidString
        let add: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                  kSecAttrAccount as String: account,
                                  kSecValueData as String: Data(id.utf8),
                                  kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        SecItemAdd(add as CFDictionary, nil)
        return id
    }

    func tap(_ field: String) {
        let day = Self.dayString(Date())
        var all = defaults.dictionary(forKey: storeKey) as? [String: [String: Int]] ?? [:]
        var today = all[day] ?? [:]
        today[field, default: 0] += 1
        all[day] = today
        defaults.set(all, forKey: storeKey)
    }

    func start() {
        tap("app_launch")
        upload()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in self?.upload() }
    }

    private func upload() {
        guard let url = URL(string: endpoint),
              let all = defaults.dictionary(forKey: storeKey) as? [String: [String: Int]], !all.isEmpty
        else { return }
        // 增量上传：batch_id 持久化，失败重试用同一个，服务端去重；成功后清零这批。
        let batchKey = "usagePendingBatch"
        var batchID = defaults.string(forKey: batchKey)
        if batchID == nil { batchID = UUID().uuidString; defaults.set(batchID, forKey: batchKey) }
        let sent = all
        let rows = sent.keys.sorted().suffix(31).map { day in
            ["date": day, "counts": sent[day] ?? [:]] as [String: Any]
        }
        let payload: [String: Any] = ["device_id": deviceID, "batch_id": batchID!, "rows": rows]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        URLSession.shared.dataTask(with: request) { [weak self] _, response, _ in
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                var current = self.defaults.dictionary(forKey: self.storeKey) as? [String: [String: Int]] ?? [:]
                for (day, fields) in sent {
                    for (field, count) in fields {
                        let left = (current[day]?[field] ?? 0) - count
                        if left > 0 { current[day]?[field] = left } else { current[day]?.removeValue(forKey: field) }
                    }
                    if current[day]?.isEmpty == true { current.removeValue(forKey: day) }
                }
                self.defaults.set(current, forKey: self.storeKey)
                self.defaults.removeObject(forKey: batchKey)
            }
        }.resume()
    }

    private static func dayString(_ date: Date) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
}

/// The local clock controls the paywall only; it never grants StoreKit entitlements.
private enum RulerFirstUseStore {
    private static let service = "com.lennywang1331.universalruler"
    private static let account = "universalRuler.firstSeen.v1"
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func firstSeen() -> Date? {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data,
           let seconds = Double(String(decoding: data, as: UTF8.self)), seconds.isFinite, seconds > 0 {
            return Date(timeIntervalSince1970: seconds)
        }
        // Do not replace an inaccessible or corrupt item with a new date.
        guard status == errSecItemNotFound else { return nil }
        let now = Date()
        var add = query
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        add[kSecValueData as String] = Data(String(now.timeIntervalSince1970).utf8)
        let saved = SecItemAdd(add as CFDictionary, nil)
        if saved == errSecDuplicateItem { return firstSeen() }
        return saved == errSecSuccess ? now : nil
    }

    static func elapsedDays() -> Double {
        guard let first = firstSeen() else { return 0 }
        return max(0, Date().timeIntervalSince(first) / 86400)
    }

    static func setElapsedDays(_ days: Double) {
        let stamp = Date().timeIntervalSince1970 - max(0, days) * 86400
        let attributes: [String: Any] = [kSecValueData as String: Data(String(stamp).utf8)]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            add[kSecValueData as String] = Data(String(stamp).utf8)
            SecItemAdd(add as CFDictionary, nil)
        }
    }
}

private struct HeightReadout: View {
    let debug: HeightDebug
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: RulerLanguage.text("Status") + ": " + RulerLanguage.text(debug.state))
                .accessibilityIdentifier("height.debug.status")
            Text(verbatim: RulerLanguage.text("Person detection") + ": " + RulerLanguage.text(debug.pose))
            Text(verbatim: RulerLanguage.text("Head and feet") + ": " + debug.points)
            Text(verbatim: RulerLanguage.text("Depth") + ": " + debug.estimate + "  " + RulerLanguage.text("Highest value") + ": " + RulerLanguage.text(debug.height))
            Text(verbatim: RulerLanguage.text("Samples (cm, oldest first)") + " \(debug.sampleValues.count)/\(debug.sampleLimit)")
            HStack(spacing: 6) {
                ForEach(0..<debug.sampleLimit, id: \.self) { index in
                    VStack(spacing: 1) {
                        Text("#\(index + 1)").font(.caption2)
                        if debug.sampleValues.indices.contains(index) {
                            Text(String(format: "%.1f", Double(debug.sampleValues[index] * 100)))
                        } else {
                            Text("—")
                        }
                    }
                    .frame(width: 46)
                }
            }
            Text(verbatim: RulerLanguage.text("Spread (cm)") + ": " + debug.spread)
            Text(verbatim: debug.humanBox == nil ? RulerLanguage.text("No person in frame") : RulerLanguage.text("Person confidence") + " " + String(format: "%.2f", debug.humanConf))
        }
        .font(.system(size: 13, weight: .medium, design: .monospaced))
        .foregroundStyle(.green)
        .padding(7)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
        .allowsHitTesting(false)
    }
}

private struct RulerGuide: View {
    let finish: @MainActor () async -> Void
    @State private var page = 0
    @State private var finishing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let art = ["HomeSofa", "HomeHeight", "HomeLaser", "HomeChair", "HomeLevel"]
    private let titles: [LocalizedStringKey] = ["Guide.0", "Guide.2", "Guide.4", "Guide.6", "Guide.8"]
    private let details: [LocalizedStringKey] = ["Guide.1", "Guide.3", "Guide.5", "Guide.7", "Guide.9"]

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text("Universal Ruler").font(.headline)
                Spacer()
                Text(verbatim: "\(page + 1) / 5").monospacedDigit().foregroundStyle(.secondary)
            }.padding(.horizontal, 24)
            TabView(selection: $page) {
                ForEach(0..<5, id: \.self) { index in
                    GeometryReader { box in
                        ScrollView {
                            VStack(spacing: 18) {
                                artwork(index)
                                    .frame(height: min(330, box.size.height * 0.51))
                                    .padding(.bottom, 8)
                                Text(titles[index]).font(.largeTitle.bold())
                                Text(details[index]).font(.title3).foregroundStyle(.secondary)
                                    .lineSpacing(4)
                            }
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                            .frame(maxWidth: .infinity, minHeight: box.size.height)
                        }.scrollBounceBehavior(.basedOnSize)
                    }.tag(index)
                }
            }.tabViewStyle(.page(indexDisplayMode: .never)).disabled(finishing)
            HStack(spacing: 7) {
                ForEach(0..<5, id: \.self) { i in
                    Capsule().fill(Color.primary.opacity(page == i ? 0.85 : 0.16))
                        .frame(width: page == i ? 22 : 7, height: 7)
                }
            }.accessibilityHidden(true)
            Button {
                if page < 4 {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) { page += 1 }
                } else if !finishing {
                    finishing = true
                    Task { await finish() }
                }
            } label: {
                HStack {
                    if finishing { ProgressView() }
                    Text(page == 4 ? LocalizedStringKey("Guide.11") : LocalizedStringKey("Guide.10"))
                    Image(systemName: "arrow.right")
                }
                .font(.headline).frame(maxWidth: .infinity, minHeight: 56)
                .foregroundStyle(.black).background(Color.yellow, in: Capsule())
            }.buttonStyle(.plain).disabled(finishing).padding(.horizontal, 24)
        }
        .padding(.vertical, 16).background { RulerBackdrop() }
    }

    private func artwork(_ index: Int) -> some View {
        ZStack {
            Circle().fill(.ultraThinMaterial)
            if index == 4 {
                VStack(spacing: 0) {
                    Image(art[index]).resizable().scaledToFit()
                    HStack(spacing: 8) {
                        Image("HomeScreen").resizable().scaledToFit()
                        Image("HomeAngle").resizable().scaledToFit()
                    }
                }.padding(12)
            } else {
                Image(art[index]).resizable().scaledToFit().padding(12)
            }
        }.shadow(color: .black.opacity(0.10), radius: 12, y: 8).accessibilityHidden(true)
    }
}
