import SwiftUI
import UIKit

// MARK: - 服务器卡片右边的小转盘
// 拨到“连接 / 编辑 / 删除”，点一下执行。左右、上下、绕圈都能拨。

enum DialAction: Int, CaseIterable {
    case connect, edit, delete
    var title: String {
        switch self {
        case .connect: return "连接"
        case .edit: return "编辑"
        case .delete: return "删除"
        }
    }
}

struct DialButton: View {
    let name: String
    /// 正在拨的是不是这一个；别的转盘被拨动时自己回到“连接”。
    let active: Bool
    /// 第一次出现时轻轻晃一下，提示可以拨。
    var hint = false
    let touched: () -> Void
    let act: (DialAction) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 停在第几格，可以一直往一个方向拨，所以会超出 0...2。
    @State private var stop = 0
    /// 画面转到的位置，拨的时候是小数。
    @State private var angle = 0.0
    @State private var turn = DialTurn.Axis.x
    @State private var forward = true
    @State private var pressed = false
    @State private var goHome: Task<Void, Never>?
    private let haptic = UIImpactFeedbackGenerator(style: .light)

    private var action: DialAction { Self.action(at: stop) }
    private static func action(at stop: Int) -> DialAction {
        DialAction(rawValue: ((stop % 3) + 3) % 3) ?? .connect
    }

    var body: some View {
        ZStack {
            DialFace()
                .rotationEffect(.degrees(angle * 60))
            hub.padding(14)
            DialPointer().fill(TermTheme.accent)
                .frame(width: 10, height: 7)
                .frame(maxHeight: .infinity, alignment: .top)
                .offset(y: -4)
        }
        .frame(width: 80, height: 80)
        .overlay {
            DialTouch(
                began: {
                    goHome?.cancel()
                    pressed = true
                    haptic.prepare()
                    return stop
                },
                moved: { position, axis in
                    angle = position
                    if abs(position - Double(stop)) > 0.55 { set(Int(position.rounded()), axis) }
                },
                ended: { target, axis in
                    pressed = false
                    set(target, axis)
                    settle()
                    touched()
                    scheduleHome(after: 5)
                },
                tapped: {
                    pressed = false
                    settle()
                    perform()
                })
        }
        .onChange(of: active) { _, now in if !now { home() } }
        .onDisappear { goHome?.cancel() }
        .task { if hint { await wiggle() } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(action.title) \(name)")
        .accessibilityHint("上下轻扫可以换成编辑或删除")
        .accessibilityAddTraits(.isButton)
        .accessibilityAdjustableAction { direction in
            step(direction == .increment ? 1 : -1)
        }
        .accessibilityAction { perform() }
    }

    private var hub: some View {
        ZStack {
            Circle().fill(hubFill)
            Text(action.title).font(.system(size: 15, weight: .bold))
                .foregroundStyle(hubText)
                .id(stop)
                .transition(roll)
        }
        .clipShape(Circle())
        .shadow(color: .black.opacity(0.18), radius: 2.5, y: 1)
        .scaleEffect(pressed ? 0.94 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.6), value: pressed)
    }
    private var hubFill: AnyShapeStyle {
        switch action {
        case .connect: return AnyShapeStyle(TermTheme.gradient)
        case .edit: return AnyShapeStyle(TermTheme.selected)
        case .delete: return AnyShapeStyle(TermTheme.danger.opacity(0.18))
        }
    }
    private var hubText: Color {
        switch action {
        case .connect: return TermTheme.onGo
        case .edit: return TermTheme.text
        case .delete: return TermTheme.danger
        }
    }
    /// 新字从拨动的方向滚进来。
    private var roll: AnyTransition {
        let d: CGFloat = forward ? 20 : -20
        return .asymmetric(
            insertion: .offset(x: turn == .x ? d : 0, y: turn == .y ? d : 0)
                .combined(with: .opacity),
            removal: .opacity)
    }

    private func set(_ new: Int, _ axis: DialTurn.Axis) {
        guard new != stop else { return }
        turn = axis
        forward = new > stop
        haptic.impactOccurred()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { stop = new }
    }
    private func settle() {
        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.6)) {
            angle = Double(stop)
        }
    }
    private func step(_ by: Int) {
        set(stop + by, .round)
        settle()
        touched()
        scheduleHome(after: 5)
    }
    private func perform() {
        goHome?.cancel()
        let now = action
        act(now)
        if now != .connect { scheduleHome(after: 0.5) }
    }
    /// 回到“连接”，走近的那边。
    private func home() {
        goHome?.cancel()
        guard action != .connect else { return }
        set(stop + (action == .edit ? -1 : 1), .round)
        settle()
    }
    private func scheduleHome(after seconds: Double) {
        goHome?.cancel()
        guard action != .connect else { return }
        goHome = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { home() }
        }
    }
    private func wiggle() async {
        guard !reduceMotion else { return }
        try? await Task.sleep(for: .milliseconds(700))
        for offset in [0.3, -0.24, 0.14, 0] {
            guard !Task.isCancelled, !pressed, stop == 0 else { return }
            withAnimation(.easeInOut(duration: 0.2)) { angle = offset }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }
}

/// 刻度盘：一圈细刻度，六个点依次对应 连接、编辑、删除。
private struct DialFace: View {
    var body: some View {
        let control = TermTheme.control, line = TermTheme.line, sub = TermTheme.sub
        let dots = [TermTheme.accent, sub, TermTheme.danger]
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let circle = Path(ellipseIn: CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5))
            context.fill(circle, with: .color(control))
            context.stroke(circle, with: .color(line), lineWidth: 1)
            func point(_ degrees: Double, _ radius: Double) -> CGPoint {
                let a: Double = (degrees - 90) * .pi / 180
                let x: Double = radius * cos(a), y: Double = radius * sin(a)
                return CGPoint(x: center.x + CGFloat(x), y: center.y + CGFloat(y))
            }
            for i in 0..<36 where i % 6 != 0 {
                var tick = Path()
                tick.move(to: point(Double(i) * 10, 34.5))
                tick.addLine(to: point(Double(i) * 10, 38))
                context.stroke(tick, with: .color(sub.opacity(0.35)), lineWidth: 1.2)
            }
            for i in 0..<6 {
                // 往前拨一格盘面顺时针转 60 度，所以下一项排在逆时针方向
                let p = point(Double(-i) * 60, 32)
                context.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)),
                             with: .color(dots[i % 3]))
            }
        }
        .shadow(color: .black.opacity(0.12), radius: 3, y: 2)
    }
}

private struct DialPointer: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.minX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            p.closeSubpath()
        }
    }
}

// MARK: - 手势

/// 一次拨动：判断是左右、上下还是绕圈，并换算成转了几格。
/// 26 点或 60 度一格；往左、往上、顺时针是下一项。
struct DialTurn {
    enum Axis { case x, y, round }
    private static let step = 26.0

    private let center: CGPoint
    private let origin: CGPoint
    private var last: CGPoint
    private var corner: CGPoint
    private var heading: Double?
    private var path = 0.0
    /// 路线本身拐了多少度、绕着圆心走了多少度；两个同向才算绕圈。
    private var bend = 0.0
    private var sweep = 0.0
    private var locked: Axis?
    private(set) var moved = false
    private(set) var value = 0.0

    init(at point: CGPoint, center: CGPoint) {
        self.center = center
        origin = point
        last = point
        corner = point
    }

    private var dx: Double { last.x - origin.x }
    private var dy: Double { last.y - origin.y }
    var axis: Axis { locked ?? (abs(dx) >= abs(dy) ? .x : .y) }

    private static func wrap(_ degrees: Double) -> Double {
        degrees > 180 ? degrees - 360 : degrees < -180 ? degrees + 360 : degrees
    }
    private static func angle(_ from: CGPoint, _ to: CGPoint) -> Double {
        atan2(to.y - from.y, to.x - from.x) * 180 / .pi
    }
    private static func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
        hypot(a.x - b.x, a.y - b.y)
    }

    mutating func move(to point: CGPoint) {
        if Self.distance(center, last) > 9, Self.distance(center, point) > 9 {
            sweep += Self.wrap(Self.angle(center, point) - Self.angle(center, last))
        }
        path += Self.distance(last, point)
        last = point
        if Self.distance(corner, point) >= 6 {
            let now = Self.angle(corner, point)
            if let heading { bend += Self.wrap(now - heading) }
            heading = now
            corner = point
        }
        if !moved, hypot(dx, dy) < 7 { return }
        moved = true
        if locked != .round, bend * sweep > 0, abs(sweep) >= 24,
           abs(bend) >= 42 || (locked == nil && abs(bend) >= 20) {
            locked = .round
        }
        if locked == nil, path >= 20 { locked = abs(dx) >= abs(dy) ? .x : .y }
        switch axis {
        case .round: value = sweep / 60
        case .x: value = -dx / Self.step
        case .y: value = -dy / Self.step
        }
        if locked == nil { value = min(0.45, max(-0.45, value)) }
    }

    /// 松手时停在哪一格：没拨够一格但意思明显，也算一格。
    func target(from start: Int, now: Int) -> Int {
        guard now == start, axis != .round, abs(value) >= 0.42 else { return now }
        return start + (value > 0 ? 1 : -1)
    }
}

/// 手指一落下就接管，转盘上的上下拨动不会变成滚动列表。
private struct DialTouch: UIViewRepresentable {
    let began: () -> Int
    let moved: (Double, DialTurn.Axis) -> Void
    let ended: (Int, DialTurn.Axis) -> Void
    let tapped: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let press = UILongPressGestureRecognizer(
            target: context.coordinator, action: #selector(Coordinator.handle))
        press.minimumPressDuration = 0
        press.allowableMovement = .greatestFiniteMagnitude
        view.addGestureRecognizer(press)
        return view
    }
    func updateUIView(_ view: UIView, context: Context) { context.coordinator.parent = self }

    @MainActor
    final class Coordinator: NSObject {
        var parent: DialTouch
        private var turn: DialTurn?
        private var start = 0
        private var stop = 0
        init(_ parent: DialTouch) { self.parent = parent }

        @objc func handle(_ press: UILongPressGestureRecognizer) {
            guard let view = press.view else { return }
            let point = press.location(in: view)
            switch press.state {
            case .began:
                start = parent.began()
                stop = start
                turn = DialTurn(at: point,
                                center: CGPoint(x: view.bounds.midX, y: view.bounds.midY))
            case .changed:
                turn?.move(to: point)
                guard let turn, turn.moved else { return }
                let position = Double(start) + turn.value
                if abs(position - Double(stop)) > 0.55 { stop = Int(position.rounded()) }
                parent.moved(position, turn.axis)
            case .ended:
                guard let turn else { return }
                self.turn = nil
                if turn.moved {
                    parent.ended(turn.target(from: start, now: stop), turn.axis)
                } else if view.bounds.insetBy(dx: -8, dy: -8).contains(point) {
                    parent.tapped()
                }
            case .cancelled, .failed:
                guard let turn else { return }
                self.turn = nil
                parent.ended(stop, turn.axis)
            default:
                break
            }
        }
    }
}
