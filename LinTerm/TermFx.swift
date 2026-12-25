import SwiftUI
import Observation
import WebKit

// MARK: - 背景动画（无 / 下雨 / 烟花）
// 画面和声音由 Fx/fx.js 生成，跑在一个透明、不接触摸的 WKWebView 里，
// 盖在所有页面上面；这里负责状态、选择面板和两边的通信。

enum FxMode: String, Codable, CaseIterable, Identifiable {
    case none, rain, fire
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return "无"
        case .rain: return "下雨"
        case .fire: return "烟花"
        }
    }
}

/// 雨势、落点、周围声音，都是目录里的序号。
struct FxRain: Codable, Hashable {
    var f = 2, p = 3, a = 5
}

/// 花型、颜色、尾迹，都是目录里的序号。
struct FxFire: Codable, Hashable {
    var s = 0, c = 0, t = 0
}

/// 发给动画引擎的一组设置，字段名与 fx.js 的 cfg 一致。
struct FxScene: Codable, Equatable {
    var mode = FxMode.fire
    var rain = FxRain()
    var fire = FxFire()
    var size = 1
    /// -1 表示爆炸声随花型。
    var bang = -1
    /// 烟花随机混放。
    var mix = true
    /// 雨自动轮换。
    var auto = false
}

/// 目录以 fx.js 为准，网页加载好后发过来。
struct FxCatalog: Decodable {
    struct Shape: Decodable { let name: String; let tails: [Int] }
    struct Ink: Decodable { let name: String; let colors: [[Double]] }
    let force, place, air: [String]
    let shape: [Shape]
    let ink: [Ink]
    let tail, size, bang: [String]

    var rainCount: Int { force.count * place.count * air.count }
    var fireCount: Int { shape.reduce(0) { $0 + $1.tails.count } * ink.count }

    func number(_ rain: FxRain) -> Int {
        (rain.f * place.count + rain.p) * air.count + rain.a + 1
    }
    func number(_ fire: FxFire) -> Int {
        let before = shape[..<fire.s].reduce(0) { $0 + $1.tails.count }
        let tail = shape[fire.s].tails.firstIndex(of: fire.t) ?? 0
        return (before + tail) * ink.count + fire.c + 1
    }
    func name(_ rain: FxRain) -> String {
        "\(force[rain.f]) · \(place[rain.p])" + (rain.a == 0 ? "" : " · \(air[rain.a])")
    }
    func name(_ fire: FxFire) -> String {
        "\(ink[fire.c].name) · \(shape[fire.s].name) · \(tail[fire.t])"
    }
    func has(_ rain: FxRain) -> Bool {
        force.indices.contains(rain.f) && place.indices.contains(rain.p)
            && air.indices.contains(rain.a)
    }
    func has(_ fire: FxFire) -> Bool {
        shape.indices.contains(fire.s) && ink.indices.contains(fire.c)
            && shape[fire.s].tails.contains(fire.t)
    }
    func randomRain() -> FxRain {
        FxRain(f: .random(in: force.indices), p: .random(in: place.indices),
               a: .random(in: air.indices))
    }
    func randomFire() -> FxFire {
        let s = Int.random(in: shape.indices)
        return FxFire(s: s, c: .random(in: ink.indices), t: shape[s].tails.randomElement() ?? 0)
    }
}

@Observable
final class TermFx {
    static let shared = TermFx()
    private static let key = "linterm.fx"

    struct Saved: Codable, Equatable {
        var scene = FxScene()
        var sound = true
        /// 手机静音时也出声。默认跟随静音开关。
        var loud = false
        var rains: [FxRain] = []
        var fires: [FxFire] = []
    }
    var saved: Saved {
        didSet {
            guard saved != oldValue, let data = try? JSONEncoder().encode(saved) else { return }
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
    var catalog: FxCatalog? {
        didSet {
            guard let catalog else { return }
            // 目录以后变了，旧的选择对不上就换掉。
            if !catalog.has(saved.scene.rain) { saved.scene.rain = catalog.randomRain() }
            if !catalog.has(saved.scene.fire) { saved.scene.fire = catalog.randomFire() }
            saved.rains.removeAll { !catalog.has($0) }
            saved.fires.removeAll { !catalog.has($0) }
        }
    }
    var status = ""
    /// 进了终端或脚本结果页：画面收起来，不挡字，雨声继续。
    var covered = false
    var panelOpen = false
    /// 服务器卡片在屏幕上的位置，雨点会落在上沿。
    @ObservationIgnored var cards: [String: CGRect] = [:]

    private init() {
        saved = UserDefaults.standard.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
    }
}

/// 盖在最上面的动画层。
struct FxOverlay: View {
    private let fx = TermFx.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if fx.saved.scene.mode != .none {
            GeometryReader { proxy in
                FxWebView(state: FxWebView.State(
                    scene: fx.saved.scene, sound: fx.saved.sound, loud: fx.saved.loud,
                    dark: TermLook.shared.skin == .black, hidden: fx.covered,
                    panel: fx.panelOpen, foot: proxy.safeAreaInsets.bottom + 76))
                    .ignoresSafeArea()
            }
            // 键盘弹出时不要把画面挤小
            .ignoresSafeArea(.keyboard)
            .id(reduceMotion)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

private struct FxWebView: UIViewRepresentable {
    struct State: Encodable, Equatable {
        let scene: FxScene
        let sound, loud, dark, hidden, panel: Bool
        let foot: Double
    }
    let state: State

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(FxFiles(), forURLScheme: FxFiles.scheme)
        config.userContentController.add(WeakHandler(context.coordinator), name: "fx")
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.isScrollEnabled = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.isUserInteractionEnabled = false
        view.navigationDelegate = context.coordinator
        context.coordinator.view = view
        context.coordinator.state = state
        view.load(URLRequest(url: FxFiles.page))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.state = state
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
        view.configuration.userContentController.removeScriptMessageHandler(forName: "fx")
        // 换成空白页，声音立刻停下
        view.loadHTMLString("", baseURL: nil)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        weak var view: WKWebView?
        private var ready = false
        private var timer: Timer?
        private var sentCards = ""
        var state: State? {
            didSet { if state != oldValue { send() } }
        }

        func userContentController(_ controller: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any] else { return }
            let fx = TermFx.shared
            if let status = body["status"] as? String { fx.status = status }
            if let rain: FxRain = decode(body["rain"]) { fx.saved.scene.rain = rain }
            if let catalog: FxCatalog = decode(body["catalog"]) {
                fx.catalog = catalog
                ready = true
                send()
                startCards()
            }
        }
        /// 网页进程被系统回收后重新加载。
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            stop()
            webView.load(URLRequest(url: FxFiles.page))
        }
        func stop() {
            ready = false
            timer?.invalidate()
            timer = nil
            sentCards = ""
            TermFx.shared.status = ""
        }

        private func decode<T: Decodable>(_ value: Any?) -> T? {
            guard let value, JSONSerialization.isValidJSONObject(value),
                  let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }
            return try? JSONDecoder().decode(T.self, from: data)
        }
        private func send() {
            guard ready, let state, let data = try? JSONEncoder().encode(state) else { return }
            view?.evaluateJavaScript("update(\(String(decoding: data, as: UTF8.self)))")
        }
        /// 滚动时卡片位置一直变，隔一会儿发一次就够。
        private func startCards() {
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.sendCards() }
            }
        }
        private func sendCards() {
            guard state?.scene.mode == .rain else { return }
            let list = TermFx.shared.cards.values
                .map { "{l:\(Int($0.minX)),r:\(Int($0.maxX)),y:\(Int($0.minY))}" }
                .sorted().joined(separator: ",")
            guard list != sentCards else { return }
            sentCards = list
            view?.evaluateJavaScript("cards([\(list)])")
        }
    }

    /// WKUserContentController 会强引用处理者，隔一层避免循环引用。
    private final class WeakHandler: NSObject, WKScriptMessageHandler {
        weak var target: Coordinator?
        init(_ target: Coordinator) { self.target = target }
        func userContentController(_ controller: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            target?.userContentController(controller, didReceive: message)
        }
    }
}

/// 把包里 Fx 文件夹的内容交给网页（file:// 下网页读不了录音）。
private final class FxFiles: NSObject, WKURLSchemeHandler {
    static let scheme = "linterm-fx"
    static let page = URL(string: "\(scheme)://app/index.html")!
    private static let types = ["html": "text/html", "js": "text/javascript", "mp3": "audio/mpeg"]

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let type = Self.types[url.pathExtension],
              let file = Bundle.main.resourceURL?
                .appendingPathComponent("Fx").appendingPathComponent(url.path),
              let data = try? Data(contentsOf: file),
              let response = HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": type, "Content-Length": "\(data.count)"])
        else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

// MARK: - 选择面板

struct FxSheet: View {
    @Bindable private var fx = TermFx.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("背景动画").font(.title3.bold()).foregroundStyle(TermTheme.text)
                    Spacer()
                    Button("完成") { dismiss() }.font(.body.bold())
                        .frame(minHeight: 44)
                }
                Picker("动画", selection: $fx.saved.scene.mode) {
                    ForEach(FxMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                if fx.saved.scene.mode == .none {
                    Text("选下雨或烟花，画面和声音会一起出来。")
                        .font(.subheadline).foregroundStyle(TermTheme.sub)
                } else {
                    sound
                    if let catalog = fx.catalog {
                        current(catalog)
                        if fx.saved.scene.mode == .rain { rainRows(catalog) } else { fireRows(catalog) }
                    } else {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 120)
                    }
                    Text("录音来自 Moodist（Pixabay 许可、CC0）、SFX Kit by Wyzowl（CC0）、OpenGameArt 和 Freesound（CC0）。")
                        .font(.caption).foregroundStyle(TermTheme.sub)
                }
            }
            .padding(20)
        }
        .background(TermTheme.sheet.ignoresSafeArea())
        .tint(TermTheme.accent)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .preferredColorScheme(TermLook.shared.skin.scheme)
        .onAppear { fx.panelOpen = true }
        .onDisappear { fx.panelOpen = false }
    }

    private var sound: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("声音", isOn: $fx.saved.sound)
            if fx.saved.sound {
                Toggle("静音时也播放", isOn: $fx.saved.loud)
                Text(fx.saved.loud ? "会盖过正在放的音乐。"
                     : fx.status == "play" ? "正在出声。听不到的话，看看手机是不是静音了。"
                     : "跟随手机的静音开关，可以和音乐一起放。")
                    .font(.footnote).foregroundStyle(TermTheme.sub)
            }
            if reduceMotion {
                Text(fx.saved.scene.mode == .rain ? "手机开了“减弱动态效果”，只放声音，不放画面。"
                     : "手机开了“减弱动态效果”，烟花不会放。")
                    .font(.footnote).foregroundStyle(TermTheme.warn)
            }
        }
        .foregroundStyle(TermTheme.text)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(TermTheme.control, in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private func current(_ catalog: FxCatalog) -> some View {
        let scene = fx.saved.scene
        let rain = scene.mode == .rain
        let mixing = !rain && scene.mix
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(rain ? catalog.name(scene.rain) : mixing ? "随机混放" : catalog.name(scene.fire))
                    .font(.headline).foregroundStyle(TermTheme.text)
                Text(rain ? "第 \(catalog.number(scene.rain)) 种，共 \(catalog.rainCount) 种"
                     : mixing ? "从 \(catalog.fireCount) 种里随机放"
                     : "第 \(catalog.number(scene.fire)) 种，共 \(catalog.fireCount) 种")
                    .font(.footnote).foregroundStyle(TermTheme.sub)
            }
            Spacer(minLength: 0)
            if !mixing {
                let liked = rain ? fx.saved.rains.contains(scene.rain)
                    : fx.saved.fires.contains(scene.fire)
                Button {
                    if rain { toggle(&fx.saved.rains, scene.rain) }
                    else { toggle(&fx.saved.fires, scene.fire) }
                } label: {
                    Image(systemName: liked ? "heart.fill" : "heart").font(.title3)
                        .foregroundStyle(TermTheme.danger)
                        .frame(width: 44, height: 44)
                        .background(TermTheme.control, in: Circle())
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel(liked ? "取消收藏" : "收藏")
            }
        }
        HStack(spacing: 10) {
            GoButton(title: "随机换一个") {
                if rain {
                    fx.saved.scene.rain = catalog.randomRain()
                } else {
                    fx.saved.scene.fire = catalog.randomFire()
                    fx.saved.scene.size = .random(in: catalog.size.indices)
                    fx.saved.scene.mix = false
                }
            }
            if rain {
                OvalTab(title: "自动轮换", selected: scene.auto) { fx.saved.scene.auto.toggle() }
            } else {
                OvalTab(title: "随机混放", selected: scene.mix) { fx.saved.scene.mix.toggle() }
            }
        }
        if rain, !fx.saved.rains.isEmpty {
            row("收藏", fx.saved.rains.map(catalog.name),
                selected: fx.saved.rains.firstIndex(of: scene.rain)) { i in
                fx.saved.scene.rain = fx.saved.rains[i]
                fx.saved.scene.auto = false
            }
        }
        if !rain, !fx.saved.fires.isEmpty {
            row("收藏", fx.saved.fires.map(catalog.name),
                selected: mixing ? nil : fx.saved.fires.firstIndex(of: scene.fire)) { i in
                fx.saved.scene.fire = fx.saved.fires[i]
                fx.saved.scene.mix = false
            }
        }
    }
    private func toggle<T: Equatable>(_ list: inout [T], _ value: T) {
        if let i = list.firstIndex(of: value) { list.remove(at: i) } else { list.insert(value, at: 0) }
    }

    @ViewBuilder
    private func rainRows(_ catalog: FxCatalog) -> some View {
        let rain = fx.saved.scene.rain
        row("雨势", catalog.force, selected: rain.f) { pick(\.f, $0) }
        row("落在", catalog.place, selected: rain.p) { pick(\.p, $0) }
        row("周围", catalog.air, selected: rain.a) { pick(\.a, $0) }
    }
    private func pick(_ part: WritableKeyPath<FxRain, Int>, _ index: Int) {
        fx.saved.scene.rain[keyPath: part] = index
        fx.saved.scene.auto = false
    }

    @ViewBuilder
    private func fireRows(_ catalog: FxCatalog) -> some View {
        let scene = fx.saved.scene
        let mix = scene.mix
        row("花型", catalog.shape.map(\.name), selected: mix ? nil : scene.fire.s) { i in
            fire(catalog) { $0.s = i }
        }
        row("颜色", catalog.ink.map(\.name), selected: mix ? nil : scene.fire.c,
            colors: catalog.ink.map(Self.colors)) { i in
            fire(catalog) { $0.c = i }
        }
        let tails = mix ? Array(catalog.tail.indices) : catalog.shape[scene.fire.s].tails
        row("尾迹", tails.map { catalog.tail[$0] },
            selected: mix ? nil : tails.firstIndex(of: scene.fire.t)) { i in
            fire(catalog) { $0.t = tails[i] }
        }
        if !mix {
            row("大小", catalog.size, selected: scene.size) { fx.saved.scene.size = $0 }
        }
        row("爆炸声", ["随花型"] + catalog.bang, selected: scene.bang + 1) {
            fx.saved.scene.bang = $0 - 1
        }
    }
    private func fire(_ catalog: FxCatalog, change: (inout FxFire) -> Void) {
        var next = fx.saved.scene.fire
        change(&next)
        let tails = catalog.shape[next.s].tails
        if !tails.contains(next.t) { next.t = tails.first ?? 0 }
        fx.saved.scene.fire = next
        fx.saved.scene.mix = false
    }
    private static func colors(_ ink: FxCatalog.Ink) -> [Color] {
        ink.colors.map { hsl in
            // 目录里是 HSL 的色相和饱和度，亮度按 0.55 换算成 HSB
            let s = hsl[1] / 100, v = 0.55 + s * 0.45
            return Color(hue: hsl[0] / 360, saturation: 2 * (1 - 0.55 / v), brightness: v)
        }
    }

    private func row(_ title: String, _ items: [String], selected: Int?, colors: [[Color]] = [],
                     choose: @escaping (Int) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline).foregroundStyle(TermTheme.sub)
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(items.indices, id: \.self) { i in
                            chip(items[i], selected: i == selected,
                                 colors: colors.isEmpty ? [] : colors[i]) { choose(i) }
                                .id(i)
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .scrollIndicators(.hidden)
                .padding(.horizontal, -20)
                .onAppear { proxy.scrollTo(selected ?? 0, anchor: .center) }
                .onChange(of: selected) { _, new in
                    withAnimation { proxy.scrollTo(new ?? 0, anchor: .center) }
                }
            }
        }
    }
    private func chip(_ title: String, selected: Bool, colors: [Color],
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if !colors.isEmpty {
                    Circle().fill(AngularGradient(colors: colors + colors.prefix(1), center: .center))
                        .frame(width: 14, height: 14)
                }
                Text(title).font(.subheadline.weight(selected ? .semibold : .regular))
                    .foregroundStyle(TermTheme.text)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(selected ? TermTheme.selected : TermTheme.control, in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? TermTheme.accent : .clear, lineWidth: 1.5))
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
