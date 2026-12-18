import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// LEC launcher shell: SwiftUI, portrait, deep black + wine red +
/// gold, matching the logo. Self-written product surface: five
/// pages — 主页 / 账号 / 版本 / 世界 / 设置 (日志与关于在设置页内).
///
/// Plan A is unchanged: winit owns main and the event loop, so in an
/// engine build this shell is presented modally inside that same run
/// loop (bridge callback from the engine's first `resumed`), over the
/// landscape engine window. `LauncherViewController` remains the
/// UIKit host the bridge/AppDelegate present; only its content is
/// SwiftUI now. "进入游戏" dismisses it and reveals the engine. In
/// the shell-only fallback it is the root page and entering reports
/// honestly that no engine is embedded.
///
/// File picking deliberately does NOT use SwiftUI's file importer
/// (reported dead on "Open" in sideloaded apps): every picker below
/// is the system-native UIDocumentPickerViewController presented
/// imperatively by UIKit (DocumentPickerPresenter) — never
/// embedded in a SwiftUI sheet, which is dead on sideloaded builds.

/// UIKit colours, still used by the in-game touch overlay.
enum LECTheme {
    static let wine = UIColor(red: 0.29, green: 0.05, blue: 0.09, alpha: 1)
    static let gold = UIColor(red: 0.79, green: 0.64, blue: 0.15, alpha: 1)
    static let background = UIColor(red: 0.04, green: 0.03, blue: 0.04, alpha: 1)
    static let card = UIColor(red: 0.10, green: 0.07, blue: 0.09, alpha: 1)
    static let text = UIColor.white
    static let secondary = UIColor(white: 0.78, alpha: 1)
}

/// SwiftUI house style: deep black, wine red, gold hairlines.
enum LECStyle {
    static let wine = Color(red: 0.29, green: 0.05, blue: 0.09)
    static let gold = Color(red: 0.79, green: 0.64, blue: 0.15)
    static let background = Color(red: 0.04, green: 0.03, blue: 0.04)
    static let card = Color(red: 0.10, green: 0.07, blue: 0.09)
    static let secondary = Color(white: 0.78)
    static let danger = Color(red: 0.95, green: 0.55, blue: 0.45)
}

/// Liquid-glass surface in the house colours. On iOS 26+ (built
/// with a new enough SDK) this is the system Liquid Glass material
/// tinted wine/gold; on older systems — and older SDKs, which
/// cannot even name the iOS 26 API — it falls back to a hand-built
/// glass: frosted material, wine tint gradient, specular top edge
/// and a soft shadow over the coloured backdrop.
struct LECGlassModifier: ViewModifier {
    var cornerRadius: CGFloat = 20
    var tint: Color = LECStyle.wine
    var tintOpacity: Double = 0.35
    var interactive = false

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            content
                .glassEffect(
                    .regular.tint(tint.opacity(tintOpacity))
                        .interactive(interactive),
                    in: .rect(cornerRadius: cornerRadius))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .stroke(LECStyle.gold.opacity(0.35), lineWidth: 1))
        } else {
            fallback(content)
        }
        #else
        fallback(content)
        #endif
    }

    private func fallback(_ content: Content) -> some View {
        content
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(
                            LinearGradient(
                                colors: [
                                    tint.opacity(tintOpacity + 0.25),
                                    LECStyle.card.opacity(0.55),
                                    tint.opacity(tintOpacity * 0.5),
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing))
                    // Specular sheen along the top edge.
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.16),
                                    Color.white.opacity(0.0),
                                ],
                                startPoint: .top, endPoint: .center))
                })
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .stroke(
                        LinearGradient(
                            colors: [
                                LECStyle.gold.opacity(0.75),
                                Color.white.opacity(0.25),
                                LECStyle.gold.opacity(0.25),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing),
                        lineWidth: 1))
            .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
    }
}

extension View {
    func lecGlass(
        cornerRadius: CGFloat = 20, tint: Color = LECStyle.wine,
        tintOpacity: Double = 0.35, interactive: Bool = false
    ) -> some View {
        modifier(LECGlassModifier(
            cornerRadius: cornerRadius, tint: tint,
            tintOpacity: tintOpacity, interactive: interactive))
    }

    /// iOS 26 tab bars are Liquid Glass by themselves; forcing a
    /// solid toolbar background would kill that. Older systems
    /// keep the deep-black bar.
    @ViewBuilder
    func lecTabBar() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self
        } else {
            self.toolbarBackground(LECStyle.background, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)
        }
        #else
        self.toolbarBackground(LECStyle.background, for: .tabBar)
            .toolbarBackground(.visible, for: .tabBar)
        #endif
    }

    /// Latest-SwiftUI chrome, iOS 26 SDK only (CI: macos-26-intel /
    /// Xcode 26, see docs/CI_XCODE26.md): the Liquid Glass tab bar
    /// minimises while scrolling a page. Older SDKs/systems keep
    /// the plain tab bar from lecTabBar().
    @ViewBuilder
    func lecTabBarMinimize() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// iOS 26 scroll-edge effect: page content softens under the
    /// header / glass tab bar instead of hard-clipping.
    @ViewBuilder
    func lecScrollEdge() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.scrollEdgeEffectStyle(.soft, for: .all)
        } else {
            self
        }
        #else
        self
        #endif
    }
}

/// Deep-black backdrop with soft wine/gold glows for the glass
/// surfaces to refract, plus slow flowing red/gold lines. One
/// instance lives behind the whole shell (not per page); the
/// lines are seven sine strokes redrawn at 30 fps in a Canvas,
/// and stand still under Reduce Motion.
struct LECBackdrop: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            LECStyle.background
            Circle()
                .fill(LECStyle.wine.opacity(0.7))
                .frame(width: 340, height: 340)
                .blur(radius: 90)
                .offset(x: 150, y: -320)
            Circle()
                .fill(LECStyle.gold.opacity(0.2))
                .frame(width: 260, height: 260)
                .blur(radius: 90)
                .offset(x: -160, y: 300)
            if reduceMotion {
                flowingLines(phase: 0)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) {
                    context in
                    flowingLines(
                        phase: context.date.timeIntervalSinceReferenceDate)
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private func flowingLines(phase: Double) -> some View {
        Canvas { context, size in
            for index in 0..<7 {
                drawLine(index: index, phase: phase,
                         size: size, context: &context)
            }
        }
    }

    // Split out of the Canvas closure with explicit types: the
    // one-expression version made the compiler time out
    // type-checking (Engine build #13).
    private func drawLine(
        index: Int, phase: Double, size: CGSize,
        context: inout GraphicsContext
    ) {
        let baseY: Double = Double(size.height)
            * (0.14 + 0.12 * Double(index))
        let amplitude: Double = 16.0 + 7.0 * Double(index % 3)
        let wavelength: Double = Double(size.width)
            * (0.9 + 0.18 * Double(index % 4))
        let speed: Double = 0.35 + 0.07 * Double(index)
        let path: Path = linePath(
            baseY: baseY, amplitude: amplitude,
            wavelength: wavelength, speed: speed,
            phase: phase, index: index, width: Double(size.width))
        let shading: GraphicsContext.Shading = lineShading(
            index: index, baseY: baseY, width: Double(size.width))
        // Wide faint pass as glow, thin pass as the line.
        context.stroke(path, with: shading, lineWidth: 5)
        context.stroke(path, with: shading, lineWidth: 1.2)
    }

    private func linePath(
        baseY: Double, amplitude: Double, wavelength: Double,
        speed: Double, phase: Double, index: Int, width: Double
    ) -> Path {
        var path = Path()
        var x: Double = -20.0
        while x <= width + 20.0 {
            let wave1: Double = sin(
                x / wavelength * 2.0 * Double.pi
                    + phase * speed + Double(index) * 1.3)
            let wave2: Double = sin(
                x / (wavelength * 0.37) * 2.0 * Double.pi
                    - phase * speed * 0.6)
            let y: Double = baseY + wave1 * amplitude
                + wave2 * amplitude * 0.3
            let point = CGPoint(x: x, y: y)
            if x == -20.0 {
                path.move(to: point)
            } else {
                path.addLine(to: point)
            }
            x += 12.0
        }
        return path
    }

    private func lineShading(
        index: Int, baseY: Double, width: Double
    ) -> GraphicsContext.Shading {
        let isGold: Bool = index % 2 == 1
        let brightRed = Color(red: 0.75, green: 0.16, blue: 0.24)
        let edge: Color = isGold ? LECStyle.gold : LECStyle.wine
        let middle: Color = isGold ? LECStyle.gold : brightRed
        let middleOpacity: Double = isGold ? 0.55 : 0.7
        let colors: [Color] = [
            edge.opacity(0.0),
            middle.opacity(middleOpacity),
            LECStyle.gold.opacity(0.0),
        ]
        return GraphicsContext.Shading.linearGradient(
            Gradient(colors: colors),
            startPoint: CGPoint(x: 0.0, y: baseY),
            endPoint: CGPoint(x: width, y: baseY))
    }
}

/// One titled card in the house style.
struct LECCard<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(LECStyle.gold)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .lecGlass(cornerRadius: 20)
    }
}

/// Scrollable page scaffold.
struct LECPage<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        // The backdrop lives once in LauncherRootView, behind the
        // tab view, so its animation is not duplicated per page.
        ScrollView {
            VStack(spacing: 14) { content }
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 24)
        }
        .foregroundStyle(.white)
        .lecScrollEdge()
    }
}

/// Gold-outline / wine-filled action button.
struct LECButton: View {
    let title: String
    var filled = false
    var fontSize: CGFloat = 16
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: fontSize, weight: .semibold))
                .foregroundStyle(filled ? .white : LECStyle.gold)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .lecGlass(
                    cornerRadius: 16,
                    tint: filled ? LECStyle.wine : LECStyle.gold,
                    tintOpacity: filled ? 0.55 : 0.12,
                    interactive: true)
        }
        .buttonStyle(.plain)
    }
}

/// Secondary explanatory text.
struct LECNote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(LECStyle.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Simple one-button alert payload.
struct LECAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

extension View {
    func lecAlert(_ alert: Binding<LECAlert?>) -> some View {
        self.alert(item: alert) { item in
            Alert(
                title: Text(item.title), message: Text(item.message),
                dismissButton: .default(Text("好")))
        }
    }
}

/// System-native document picker, presented imperatively.
///
/// Do NOT wrap UIDocumentPickerViewController in a SwiftUI
/// `.sheet` / UIViewControllerRepresentable: on sideloaded
/// builds the picker then never appears (tap does nothing),
/// because the document picker must be presented modally by
/// UIKit itself, not embedded as sheet content. Present it
/// directly from the topmost view controller instead — the
/// launcher is itself a full-screen modal over the winit
/// window, so walk the presented chain to its top.
enum DocumentPickerPresenter {
    private static var activeDelegate: Delegate?
    private static var activePicker: UIDocumentPickerViewController?

    @MainActor
    static func present(
        types: [UTType],
        onPick: @escaping (URL) -> Void,
        onCancel: @escaping () -> Void
    ) {
        // A picker dismissed by swipe may never call the cancel
        // delegate; don't let a stale delegate block every later
        // tap forever. Recover if it is no longer on screen.
        if let active = activePicker, active.view.window == nil,
           !active.isBeingPresented {
            activeDelegate = nil
            activePicker = nil
        }
        guard activeDelegate == nil else { return }
        guard let presenter = topmostViewController() else {
            onCancel()
            return
        }
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: types)
        picker.allowsMultipleSelection = false
        // Default presentation style, as in Apple's directory-picker
        // sample. Forcing .fullScreen left the picker's 打开 button
        // inert on device (picker shown, tap did nothing, delegate
        // never called).
        let delegate = Delegate(onPick: onPick, onCancel: onCancel)
        picker.delegate = delegate
        // Retain picker and delegate until the callback has run:
        // UIDocumentPickerViewController.delegate is weak.
        activeDelegate = delegate
        activePicker = picker
        // Swipe-dismiss must also release the delegate (below).
        picker.presentationController?.delegate = delegate
        presenter.present(picker, animated: true)
    }

    @MainActor
    private static func topmostViewController() -> UIViewController? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
        guard var top = (windows.first { $0.isKeyWindow }
            ?? windows.first)?.rootViewController
        else { return nil }
        while let presented = top.presentedViewController,
              !presented.isBeingDismissed {
            top = presented
        }
        return top
    }

    final class Delegate: NSObject, UIDocumentPickerDelegate,
        UIAdaptivePresentationControllerDelegate
    {
        private let onPick: (URL) -> Void
        private let onCancel: () -> Void
        private var finished = false
        init(onPick: @escaping (URL) -> Void,
             onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(
            _ controller: UIDocumentPickerViewController,
            didPickDocumentsAt urls: [URL]
        ) {
            finish(controller) {
                if let url = urls.first {
                    self.onPick(url)
                } else {
                    self.onCancel()
                }
            }
        }

        func documentPickerWasCancelled(
            _ controller: UIDocumentPickerViewController
        ) {
            finish(controller) { self.onCancel() }
        }

        /// Swipe-dismiss: system may skip documentPickerWasCancelled.
        func presentationControllerDidDismiss(
            _ presentationController: UIPresentationController
        ) {
            guard !finished else { return }
            finished = true
            onCancel()
            DocumentPickerPresenter.activeDelegate = nil
            DocumentPickerPresenter.activePicker = nil
        }

        /// Dismiss first, then run the callback, so a follow-up
        /// alert / chained picker is not swallowed by the
        /// picker's own dismissal.
        private func finish(
            _ controller: UIDocumentPickerViewController,
            then action: @escaping () -> Void
        ) {
            guard !finished else { return }
            finished = true
            controller.dismiss(animated: true) {
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + 0.35
                ) {
                    action()
                    DocumentPickerPresenter.activeDelegate = nil
                    DocumentPickerPresenter.activePicker = nil
                }
            }
        }
    }
}

/// System share sheet bridged into SwiftUI (log export).
struct NativeShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context)
        -> UIActivityViewController
    {
        UIActivityViewController(
            activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(
        _ controller: UIActivityViewController, context: Context
    ) {}
}

/// Logo from the bundle PNG (not an asset-catalog image set).
struct LECLogo: View {
    var body: some View {
        if let image = UIImage(named: "Logo") {
            Image(uiImage: image).resizable().scaledToFit()
        } else {
            Text("LEC")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(LECStyle.gold)
        }
    }
}

/// UIKit host presented by the bridge / AppDelegate. Portrait-locked;
/// content is the SwiftUI five-page shell.
final class LauncherViewController: UIHostingController<LauncherRootView> {
    init(onEnter: (() -> Void)?) {
        super.init(rootView: LauncherRootView(onEnter: onEnter))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        .portrait
    }
    override var prefersStatusBarHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = LECTheme.background
    }
}

struct LauncherRootView: View {
    let onEnter: (() -> Void)?
    @State private var selection = 0

    var body: some View {
        ZStack {
            LECBackdrop()
            VStack(spacing: 0) {
                header
            TabView(selection: $selection) {
                HomePageView(onEnter: onEnter, selection: $selection)
                    .tabItem { Label("主页", systemImage: "house.fill") }
                    .tag(0)
                AccountPageView(selection: $selection)
                    .tabItem { Label("账号", systemImage: "person.crop.circle.fill") }
                    .tag(1)
                VersionPageView()
                    .tabItem { Label("版本", systemImage: "shippingbox.fill") }
                    .tag(2)
                WorldsPageView()
                    .tabItem { Label("世界", systemImage: "globe.asia.australia.fill") }
                    .tag(3)
                SettingsPageView()
                    .tabItem { Label("设置", systemImage: "gearshape.fill") }
                    .tag(4)
            }
                .tint(LECStyle.gold)
                .lecTabBar()
                .lecTabBarMinimize()
            }
        }
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack(spacing: 12) {
            LECLogo()
                .frame(width: 40, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(LECStyle.gold.opacity(0.7), lineWidth: 1))
            Text("LEC 启动器")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(.white)
            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .background(
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                Rectangle().fill(LECStyle.wine.opacity(0.25))
            }
            .overlay(alignment: .bottom) {
                Rectangle().fill(LECStyle.gold.opacity(0.5))
                    .frame(height: 1)
            }
            .ignoresSafeArea(edges: .top))
    }
}

/// 主页: identity, readiness at a glance, enter game.
struct HomePageView: View {
    let onEnter: (() -> Void)?
    @Binding var selection: Int
    @State private var errorText: String?
    @State private var modeText = ""
    @State private var profileText = ""
    @State private var resourceText = ""
    @State private var tablesText = ""
    @State private var worldsText = ""
    @State private var engineReady = false
    @State private var alert: LECAlert?

    var body: some View {
        LECPage {
            LECCard(title: "LEC") {
                LECLogo()
                    .frame(height: 120)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 24))
                    .overlay(
                        RoundedRectangle(cornerRadius: 24)
                            .stroke(LECStyle.gold.opacity(0.7), lineWidth: 1))
                Text("完整启动进世界 · 正版验证后国内源下载 · 离线账号免登录游玩")
                    .font(.system(size: 14))
                    .foregroundStyle(LECStyle.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }

            LECCard(title: "状态") {
                if let errorText {
                    Text(errorText)
                        .font(.system(size: 14))
                        .foregroundStyle(LECStyle.danger)
                }
                Text(modeText).font(.system(size: 15))
                if engineReady {
                    Text("✓ 资源加载完成，点「进入游戏」")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(LECStyle.gold)
                }
                Text(profileText).font(.system(size: 15))
                Text(resourceText).font(.system(size: 15))
                Text(tablesText).font(.system(size: 15))
                Text(worldsText).font(.system(size: 15))
            }

            LECButton(title: "进入游戏", filled: true, fontSize: 20) {
                if let onEnter {
                    // The engine's mode was fixed at process start.
                    // Material imported since then needs a restart;
                    // say so instead of revealing a title-only
                    // engine that silently swallows world entry.
                    if let launched = LaunchPlan.launchedPlan,
                       launched.titleOnly,
                       !LaunchPlan.current().titleOnly {
                        alert = LECAlert(
                            title: "需要重启 App",
                            message: "完整资源已识别，但本次启动还是标题模式。"
                                + "把 App 从后台划掉重开，再点进入游戏。")
                    } else {
                        onEnter()
                    }
                } else {
                    alert = LECAlert(
                        title: "引擎未接入",
                        message: "这是外壳构建，还不能进入游戏。")
                }
            }

            LECCard(title: "快捷入口") {
                LECButton(title: "账号与皮肤") { selection = 1 }
                LECButton(title: "版本与资源下载") { selection = 2 }
                LECButton(title: "世界存档") { selection = 3 }
                LECButton(title: "设置 / 日志 / 关于") { selection = 4 }
            }
        }
        .onAppear(perform: refresh)
        .onReceive(
            NotificationCenter.default.publisher(
                for: .lecEngineReady)
        ) { _ in engineReady = true }
        .lecAlert($alert)
    }

    private func refresh() {
        if let error = BootLog.lastError() {
            errorText = "上次启动失败：\(error)\n请关闭 App 后重新打开；"
                + "详情见设置页启动日志。"
        } else {
            errorText = nil
        }
        let current = LaunchPlan.current()
        if let launched = LaunchPlan.launchedPlan,
           launched.titleOnly != current.titleOnly {
            modeText = "本次启动：\(launched.summary)\n"
                + "下次启动：\(current.summary)（重启 App 生效）"
        } else {
            modeText = current.summary
        }
        profileText = OfflineProfile.loadOrCreate().summary
        resourceText = ResourceStatus.summary()
        tablesText = DataTablePack.status().summary
        let count = WorldsStore.list().count
        worldsText = count == 0
            ? "世界：暂无存档（可在「世界」页导入）"
            : "世界：\(count) 个存档"
    }
}

/// Shared resource-readiness wording (picked folder wins over the
/// downloaded root, same rule as main.swift).
enum ResourceStatus {
    static let bookmarkKey = "lec.resourcesFolderBookmark"

    static func rememberedFolder() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey)
        else { return nil }
        var isStale = false
        return try? URL(
            resolvingBookmarkData: data, options: [],
            relativeTo: nil, bookmarkDataIsStale: &isStale)
    }

    static func summary() -> String {
        // Same判定 as launch (LaunchPlan): complete root means
        // full start next launch, title subset means title-only
        // with the full-start gaps named on the home mode line.
        let plan = LaunchPlan.current()
        if !plan.titleOnly {
            return "资源：完整根齐全（\(plan.source)），重启即完整启动"
        }
        if let url = rememberedFolder() {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let check = ResourceRoot.check(ResourceRoot.detect(under: url))
            if check.missing.isEmpty {
                return "资源「\(url.lastPathComponent)」：标题子集齐全"
                    + "（非完整根，重启进真标题）"
            }
            return "资源「\(url.lastPathComponent)」缺："
                + check.missing.joined(separator: "、")
        }
        let downloaded = ResourceDownloader.downloadedRoot()
        if ResourceRoot.check(downloaded).missing.isEmpty {
            return "资源：已在线下载标题子集（重启进真标题；组装后完整启动）"
        }
        return "资源：尚未下载，也未选择自备资源文件夹"
    }
}

/// What the title screen reads from a user-provided resources root
/// (engine title-only loader: UiResources over this directory).
/// Layout is the prepared-resources shape: `assets/minecraft/...`
/// directly under the root (a nested `resources/` is also accepted).
/// Checking is read-only and downloads nothing.
enum ResourceRoot {
    static func detect(under url: URL) -> URL {
        let fm = FileManager.default
        if fm.fileExists(
            atPath: url.appendingPathComponent("assets/minecraft").path) {
            return url
        }
        let nested = url.appendingPathComponent("resources", isDirectory: true)
        if fm.fileExists(
            atPath: nested.appendingPathComponent("assets/minecraft").path) {
            return nested
        }
        return url
    }

    struct Check { var missing: [String] }

    static func check(_ root: URL) -> Check {
        let fm = FileManager.default
        func has(_ relative: String) -> Bool {
            fm.fileExists(atPath: root.appendingPathComponent(relative).path)
        }
        var missing: [String] = []
        // Font is the readability gate: without it text draws nothing.
        if !has("assets/minecraft/font/default.json") { missing.append("字体") }
        if !has("assets/minecraft/lang/en_us.json")
            && !has("assets/minecraft/lang/zh_cn.json") {
            missing.append("语言")
        }
        if !has("assets/minecraft/textures/gui/title/background/panorama_0.png") {
            missing.append("全景图")
        }
        if !has("assets/minecraft/textures/gui/sprites") {
            missing.append("界面图")
        }
        return Check(missing: missing)
    }
}
