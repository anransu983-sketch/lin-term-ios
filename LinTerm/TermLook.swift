import SwiftUI
import Observation

// MARK: - 外观：背景配色和脚本页排版（各自独立，都记住上次的选择）

enum TermSkin: String, CaseIterable, Identifiable {
    case cream, black, rose, tea
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cream: return "奶油"
        case .black: return "纯黑"
        case .rose: return "浅粉"
        case .tea: return "抹茶"
        }
    }
    var scheme: ColorScheme { self == .black ? .dark : .light }
    var palette: TermPalette {
        switch self {
        case .cream: return .cream
        case .black: return .black
        case .rose: return .rose
        case .tea: return .tea
        }
    }
}

enum ScriptLayout: String, CaseIterable, Identifiable {
    case grid, stage, list
    var id: String { rawValue }
    var title: String {
        switch self {
        case .grid: return "宫格"
        case .stage: return "舞台"
        case .list: return "清单"
        }
    }
}

/// 视图在 body 里读到 skin / layout 就会自动跟着刷新，TermTheme 的颜色也由此切换。
@Observable
final class TermLook {
    static let shared = TermLook()
    private static let skinKey = "linterm.skin"
    private static let layoutKey = "linterm.scriptLayout"

    var skin: TermSkin {
        didSet { UserDefaults.standard.set(skin.rawValue, forKey: Self.skinKey) }
    }
    var layout: ScriptLayout {
        didSet { UserDefaults.standard.set(layout.rawValue, forKey: Self.layoutKey) }
    }

    private init() {
        let defaults = UserDefaults.standard
        skin = defaults.string(forKey: Self.skinKey).flatMap(TermSkin.init) ?? .cream
        layout = defaults.string(forKey: Self.layoutKey).flatMap(ScriptLayout.init) ?? .grid
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double(hex >> 16 & 0xFF) / 255,
                  green: Double(hex >> 8 & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

struct TermPalette {
    let bg, text, sub, sheet, control, selected, line, accent: Color
    let go: [Color]
    let onGo: Color
    let cardTop, cardBottom, strip: Color
    let ok, running, warn, danger, snow: Color

    static let cream = TermPalette(
        bg: Color(hex: 0xFAF2E3), text: Color(hex: 0x38271A), sub: Color(hex: 0x705C48),
        sheet: Color(hex: 0xFFFAF0), control: Color(hex: 0xF2E5CF),
        selected: Color(hex: 0xF8DCAE), line: Color(hex: 0xC79F63, opacity: 0.32),
        accent: Color(hex: 0xA04E12),
        go: [Color(hex: 0xFBC66F), Color(hex: 0xF2935F)], onGo: Color(hex: 0x2B1708),
        cardTop: Color(hex: 0xFFF1D6), cardBottom: Color(hex: 0xFFFAF0),
        strip: Color(hex: 0xE9CF9F, opacity: 0.35),
        ok: Color(hex: 0x17774A), running: Color(hex: 0xB92C70),
        warn: Color(hex: 0x955600), danger: Color(hex: 0xB32742), snow: Color(hex: 0xDEB066))
    static let black = TermPalette(
        bg: .black, text: Color(hex: 0xF5F5F7), sub: Color(hex: 0xA6A6AE),
        sheet: Color(hex: 0x19191C), control: Color(hex: 0x222226),
        selected: Color(hex: 0x303036), line: Color(hex: 0xFFFFFF, opacity: 0.15),
        accent: Color(hex: 0xFFCF8A),
        go: [Color(hex: 0xFFDB9C), Color(hex: 0xFF9F6B)], onGo: Color(hex: 0x221003),
        cardTop: Color(hex: 0x1D1D20), cardBottom: Color(hex: 0x131315),
        strip: Color(hex: 0xFFFFFF, opacity: 0.07),
        ok: Color(hex: 0x4ADE9F), running: Color(hex: 0xF9A8D4),
        warn: Color(hex: 0xFBBF24), danger: Color(hex: 0xFDA4AF), snow: Color(hex: 0x8A8A92))
    static let rose = TermPalette(
        bg: Color(hex: 0xFDEEF5), text: Color(hex: 0x331F2C), sub: Color(hex: 0x775A6E),
        sheet: Color(hex: 0xFFFAFD), control: Color(hex: 0xF9E0EC),
        selected: Color(hex: 0xF4CFE3), line: Color(hex: 0xD483B0, opacity: 0.30),
        accent: Color(hex: 0xA92370),
        go: [Color(hex: 0xEF7DB4), Color(hex: 0xB98AF5)], onGo: Color(hex: 0x2A0A1D),
        cardTop: Color(hex: 0xFFE6F1), cardBottom: Color(hex: 0xFFFAFD),
        strip: Color(hex: 0xEFB9D4, opacity: 0.30),
        ok: Color(hex: 0x17774A), running: Color(hex: 0xB92C70),
        warn: Color(hex: 0x955600), danger: Color(hex: 0xB32742), snow: Color(hex: 0xEC8DBA))
    static let tea = TermPalette(
        bg: Color(hex: 0xEDF3E3), text: Color(hex: 0x21301D), sub: Color(hex: 0x566650),
        sheet: Color(hex: 0xFAFCF4), control: Color(hex: 0xDFE9D0),
        selected: Color(hex: 0xC9DEB2), line: Color(hex: 0x7D9F64, opacity: 0.32),
        accent: Color(hex: 0x38681F),
        go: [Color(hex: 0xBCDC8A), Color(hex: 0x74BD82)], onGo: Color(hex: 0x10240D),
        cardTop: Color(hex: 0xE6F2D5), cardBottom: Color(hex: 0xFAFCF4),
        strip: Color(hex: 0xB7D29A, opacity: 0.30),
        ok: Color(hex: 0x17774A), running: Color(hex: 0xB92C70),
        warn: Color(hex: 0x955600), danger: Color(hex: 0xB32742), snow: Color(hex: 0x9DBF7E))
}

/// 当前背景的配色。
enum TermTheme {
    private static var p: TermPalette { TermLook.shared.skin.palette }
    static var bg: Color { p.bg }
    static var text: Color { p.text }
    static var sub: Color { p.sub }
    static var sheet: Color { p.sheet }
    static var control: Color { p.control }
    static var selected: Color { p.selected }
    static var line: Color { p.line }
    static var accent: Color { p.accent }
    static var onGo: Color { p.onGo }
    static var cardTop: Color { p.cardTop }
    static var cardBottom: Color { p.cardBottom }
    static var strip: Color { p.strip }
    static var ok: Color { p.ok }
    static var running: Color { p.running }
    static var warn: Color { p.warn }
    static var danger: Color { p.danger }
    static var snow: Color { p.snow }
    static var gradient: LinearGradient {
        LinearGradient(colors: p.go, startPoint: .leading, endPoint: .trailing)
    }
}

/// 终端会话和日志框固定用深灰，不随背景变，保证 ANSI 颜色看得清。
enum TermDark {
    static let bg = Color(hex: 0x0C0C0E)
    static let bar = Color(hex: 0x17171A)
    static let key = Color(hex: 0x29292E)
    static let line = Color(hex: 0xFFFFFF, opacity: 0.16)
    static let text = Color(hex: 0xF2F2F4)
    static let sub = Color(hex: 0xA6A6AE)
    static let accent = Color(hex: 0xFFD79A)
    static let ok = Color(hex: 0x4ADE9F)
    static let danger = Color(hex: 0xFDA4AF)
}

// MARK: - 通用外观组件

struct TermBackground: View {
    var body: some View {
        ZStack {
            TermTheme.bg
            // 开了下雨或烟花就不再飘小点
            if TermFx.shared.saved.scene.mode == .none { SnowView() }
        }
        .ignoresSafeArea()
    }
}

/// 缓慢飘落的小点。
private struct SnowView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        let color = TermTheme.snow
        TimelineView(.animation(minimumInterval: 1.0 / 24,
                                paused: reduceMotion || scenePhase != .active)) { timeline in
            Canvas { context, size in
                guard !reduceMotion, size.width > 0 else { return }
                let t = timeline.date.timeIntervalSinceReferenceDate
                    .truncatingRemainder(dividingBy: 100_000)
                for i in 0..<30 {
                    let s = Double(i) * 17.371
                    let x = (s * 97.3).truncatingRemainder(dividingBy: size.width)
                        + sin(t * (0.7 + Double(i % 5) * 0.18) + s) * 18
                    let y = (t * Double(14 + i % 7 * 5) + s * 43)
                        .truncatingRemainder(dividingBy: size.height + 30) - 15
                    let r = 1.4 + Double(i % 4) * 0.9
                    context.fill(
                        Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                        with: .color(color.opacity(0.28 + 0.12 * sin(t * 1.6 + s))))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 仓鼠/图标原图（sshtty web/*.png 打进包内，松散资源文件）
struct HamImage: View {
    let name: String
    var width: CGFloat
    var height: CGFloat? = nil
    private static var cache: [String: UIImage] = [:]

    private static func load(_ name: String) -> UIImage? {
        if let hit = cache[name] { return hit }
        guard let url = Bundle.main.url(forResource: name, withExtension: "png"),
              let image = UIImage(contentsOfFile: url.path) else { return nil }
        cache[name] = image
        return image
    }

    var body: some View {
        if let image = Self.load(name) {
            Image(uiImage: image)
                .resizable().scaledToFit()
                .frame(width: width, height: height)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "terminal.fill")
                .foregroundStyle(TermTheme.accent)
                .frame(width: width, height: height ?? width)
                .accessibilityHidden(true)
        }
    }
}

/// 会自己换动作的小仓鼠。
struct PetView: View {
    var width: CGFloat = 48
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var frame = "ham-f0"
    private static let moves = [
        ["ham-e0", "ham-e1", "ham-e2", "ham-f0"],
        ["ham-g0", "ham-g1", "ham-g2", "ham-f0"],
        ["ham-f0", "ham-f7", "ham-f0"],
        ["ham-f1", "ham-f2", "ham-f3", "ham-f4"],
        ["ham-r0", "ham-r1", "ham-p0", "ham-f0"],
    ]
    var body: some View {
        HamImage(name: frame, width: width)
            .task(id: reduceMotion) {
                guard !reduceMotion else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(Int.random(in: 900...3200)))
                    for next in Self.moves.randomElement() ?? [] {
                        if Task.isCancelled { return }
                        frame = next
                        try? await Task.sleep(for: .milliseconds(420))
                    }
                }
            }
    }
}

private struct HopValue {
    var y: CGFloat = 0
    var sx: CGFloat = 1
    var sy: CGFloat = 1
}

extension View {
    /// trigger 变化时蹦一下。
    func hop<T: Equatable>(_ trigger: T) -> some View {
        keyframeAnimator(initialValue: HopValue(), trigger: trigger) { view, v in
            view.scaleEffect(x: v.sx, y: v.sy, anchor: .bottom).offset(y: v.y)
        } keyframes: { _ in
            KeyframeTrack(\.y) {
                CubicKeyframe(0, duration: 0.11)
                CubicKeyframe(-17, duration: 0.19)
                CubicKeyframe(0, duration: 0.19)
                CubicKeyframe(0, duration: 0.13)
            }
            KeyframeTrack(\.sx) {
                CubicKeyframe(1.14, duration: 0.11)
                CubicKeyframe(0.94, duration: 0.19)
                CubicKeyframe(1.10, duration: 0.19)
                CubicKeyframe(1, duration: 0.13)
            }
            KeyframeTrack(\.sy) {
                CubicKeyframe(0.82, duration: 0.11)
                CubicKeyframe(1.08, duration: 0.19)
                CubicKeyframe(0.88, duration: 0.19)
                CubicKeyframe(1, duration: 0.13)
            }
        }
    }

    /// active 期间一直小跳（运行中、连接中）。
    @ViewBuilder
    func bouncing(_ active: Bool) -> some View {
        if active {
            phaseAnimator([false, true]) { view, up in
                view.scaleEffect(x: up ? 0.98 : 1.04, y: up ? 1.03 : 0.95, anchor: .bottom)
                    .offset(y: up ? -7 : 0)
            } animation: { _ in .easeInOut(duration: 0.36) }
        } else {
            self
        }
    }

    func termCard() -> some View {
        self.background(TermTheme.sheet, in: RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20)
                .strokeBorder(TermTheme.line, lineWidth: 1))
    }
    func termField() -> some View {
        self.foregroundStyle(TermTheme.text)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(TermTheme.control, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12)
                .strokeBorder(TermTheme.line, lineWidth: 1))
    }
    /// 导航栏与页面同底色且不透明，滚动内容不透到栏下叠字（修重影）。
    func termNavBar() -> some View {
        self.toolbarBackground(TermTheme.bg, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(TermLook.shared.skin.scheme, for: .navigationBar)
    }
}

struct PressStyle: ButtonStyle {
    var scale: CGFloat = 0.95
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(.spring(response: 0.28, dampingFraction: 0.55),
                       value: configuration.isPressed)
    }
}

/// 二选一的胶囊按钮（登录方式、导出/导入）
struct OvalTab: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.subheadline)
                .fontWeight(selected ? .semibold : .regular)
                .foregroundStyle(selected ? TermTheme.text : TermTheme.sub)
                .padding(.horizontal, 18)
                .frame(minHeight: 44)
                .background(selected ? TermTheme.selected : TermTheme.control, in: Capsule())
                .overlay(Capsule().strokeBorder(
                    selected ? TermTheme.accent : TermTheme.line, lineWidth: 1.5))
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// 渐变主按钮
struct GoButton: View {
    let title: String
    var disabled = false
    let action: () -> Void
    var body: some View {
        Button(action: action) { GoLabel(title: title).opacity(disabled ? 0.45 : 1) }
            .buttonStyle(PressStyle())
            .disabled(disabled)
    }
}

struct GoLabel: View {
    let title: String
    var body: some View {
        Text(title).font(.subheadline.bold())
            .lineLimit(1)
            .foregroundStyle(TermTheme.onGo)
            .padding(.horizontal, 22)
            .frame(minHeight: 44)
            .background(TermTheme.gradient, in: Capsule())
            .shadow(color: TermTheme.accent.opacity(0.2), radius: 4, y: 2)
    }
}

/// 次要按钮
struct MiniButton: View {
    let title: String
    var danger = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.subheadline)
                .foregroundStyle(danger ? TermTheme.danger : TermTheme.text)
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .background(TermTheme.control, in: Capsule())
                .overlay(Capsule().strokeBorder(
                    danger ? TermTheme.danger.opacity(0.45) : TermTheme.line, lineWidth: 1))
        }
        .buttonStyle(PressStyle())
    }
}

// MARK: - 顶部的终端小窗

struct TermLine: Equatable {
    var command: String
    var output: String
    var stamp = 0
}

/// 会打字的两行小终端，说明刚刚做了什么。
struct TypingWindow: View {
    let line: TermLine
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var typed = ""
    @State private var output = ""
    @State private var cursorOn = true

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            (Text("琳 ❯ ").foregroundStyle(TermTheme.ok)
                + Text(typed).foregroundStyle(TermTheme.accent)
                + Text(output.isEmpty ? cursor : "").foregroundStyle(TermTheme.accent))
                .lineLimit(1)
            (Text(output.isEmpty ? " " : output).foregroundStyle(TermTheme.sub)
                + Text(output.isEmpty ? "" : cursor).foregroundStyle(TermTheme.accent))
                .lineLimit(1)
        }
        .font(.footnote.monospaced())
        .padding(.horizontal, 13).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TermTheme.control, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(TermTheme.line, lineWidth: 1))
        .task(id: line) {
            output = ""
            if reduceMotion {
                typed = line.command
            } else {
                typed = ""
                for character in line.command {
                    try? await Task.sleep(for: .milliseconds(38))
                    if Task.isCancelled { return }
                    typed.append(character)
                }
                try? await Task.sleep(for: .milliseconds(180))
            }
            if Task.isCancelled { return }
            output = line.output
            while !reduceMotion {
                try? await Task.sleep(for: .milliseconds(530))
                if Task.isCancelled { return }
                cursorOn.toggle()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.output)
    }

    private var cursor: String { cursorOn ? "▋" : " " }
}

// MARK: - 外观面板

struct LookSheet: View {
    @Bindable private var look = TermLook.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("外观").font(.title3.bold()).foregroundStyle(TermTheme.text)
            Text("脚本页排版").font(.subheadline).foregroundStyle(TermTheme.sub)
            HStack(spacing: 10) {
                ForEach(ScriptLayout.allCases) { layout in
                    choice(layout.title, selected: look.layout == layout) {
                        LayoutGlyph(layout: layout)
                    } action: { look.layout = layout }
                }
            }
            Text("背景").font(.subheadline).foregroundStyle(TermTheme.sub).padding(.top, 6)
            HStack(spacing: 10) {
                ForEach(TermSkin.allCases) { skin in
                    choice(skin.title, selected: look.skin == skin) {
                        Circle().fill(skin.palette.bg)
                            .overlay(Circle().strokeBorder(TermTheme.sub.opacity(0.5), lineWidth: 1))
                            .overlay(Circle().fill(skin.palette.accent).frame(width: 14))
                            .frame(width: 38, height: 38)
                    } action: { look.skin = skin }
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(TermTheme.sheet.ignoresSafeArea())
        .animation(.easeInOut(duration: 0.25), value: look.skin)
        .presentationDetents([.height(340)])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(look.skin.scheme)
    }

    private func choice<Glyph: View>(_ title: String, selected: Bool,
                                     @ViewBuilder glyph: () -> Glyph,
                                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                glyph().frame(height: 40)
                Text(title).font(.subheadline.weight(selected ? .semibold : .regular))
                    .foregroundStyle(TermTheme.text)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(selected ? TermTheme.selected : TermTheme.control,
                        in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16)
                .strokeBorder(selected ? TermTheme.accent : TermTheme.line,
                              lineWidth: selected ? 2 : 1))
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct LayoutGlyph: View {
    let layout: ScriptLayout
    var body: some View {
        switch layout {
        case .grid:
            VStack(spacing: 4) {
                HStack(spacing: 4) { block(18, 18); block(18, 18) }
                HStack(spacing: 4) { block(18, 18); block(18, 18) }
            }
        case .stage:
            HStack(spacing: 4) { block(7, 28); block(30, 40); block(7, 28) }
        case .list:
            VStack(spacing: 5) { block(46, 10); block(46, 10); block(46, 10) }
        }
    }
    private func block(_ width: CGFloat, _ height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 4).fill(TermTheme.accent.opacity(0.7))
            .frame(width: width, height: height)
    }
}
