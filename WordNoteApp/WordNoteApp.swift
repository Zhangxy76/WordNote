import SwiftUI
import AppKit
import ServiceManagement
import Combine

@main
struct WordNoteApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    var body: some Scene {
        // 窗口都在 AppDelegate 里建：桌面组件（浮动窗口）+ App 主窗口
        Settings { EmptyView() }
    }
}

/// 组件窗口的固定方式（和 DailyPlan 一样三选一）
enum WidgetWindowMode: String, CaseIterable {
    case desktop   // 桌面：和系统小组件一样贴在桌面上，别的窗口会盖住它
    case pinned    // 置顶：一直在所有窗口上面
    case floating  // 普通：和普通窗口一样，用到时在前面，点别的 App 会盖住它

    var title: String {
        switch self {
        case .desktop: return "桌面"
        case .pinned: return "置顶"
        case .floating: return "普通"
        }
    }
    var detail: String {
        switch self {
        case .desktop: return "和系统小组件一样贴在桌面上，被窗口盖住"
        case .pinned: return "一直在所有窗口上面"
        case .floating: return "和普通窗口一样，用到时在前面"
        }
    }
    var icon: String {
        switch self {
        case .desktop: return "menubar.dock.rectangle"
        case .pinned: return "pin.fill"
        case .floating: return "pin.slash"
        }
    }
}

/// 组件尺寸：和 Mac 桌面上的系统小组件一样几种规格（按这台 Mac 上系统小组件实测：小号约 163，间隔约 17）
enum WidgetSize: String, CaseIterable {
    case small, medium, large, extraLarge, free
    static let unit: CGFloat = 163, gap: CGFloat = 17
    var size: NSSize? {
        let u = Self.unit, g = Self.gap
        switch self {
        case .small: return NSSize(width: u, height: u)
        case .medium: return NSSize(width: 2 * u + g, height: u)
        case .large: return NSSize(width: 2 * u + g, height: 2 * u + g)
        case .extraLarge: return NSSize(width: 4 * u + 3 * g, height: 2 * u + g)
        case .free: return nil
        }
    }
    var title: String {
        switch self {
        case .small: return "小（和系统小号一样）"
        case .medium: return "中（两格宽）"
        case .large: return "大（四格）"
        case .extraLarge: return "特大（八格）"
        case .free: return "自由大小（拖成多大就多大）"
        }
    }
    var short: String {
        switch self {
        case .small: return "小"; case .medium: return "中"; case .large: return "大"
        case .extraLarge: return "特大"; case .free: return "自由"
        }
    }
    /// 拖边缘松手后对齐到最近的规格
    static func nearest(to s: NSSize) -> WidgetSize {
        let fixed: [WidgetSize] = [.small, .medium, .large, .extraLarge]
        return fixed.min { a, b in
            let sa = a.size!, sb = b.size!
            return hypot(sa.width - s.width, sa.height - s.height) < hypot(sb.width - s.width, sb.height - s.height)
        }!
    }
}

/// 组件的形状：和系统桌面小组件一样的 28 点连续圆角。
/// 背景层（AppKit）用 radius，内容层（SwiftUI）在根视图上用 .containerShape(shape) 声明，里面一律用 ContainerRelativeShape 取用，
/// 这样所有圆角都来自同一个地方，不会各写各的
enum WidgetShape {
    static let radius: CGFloat = 28
    static var shape: RoundedRectangle { RoundedRectangle(cornerRadius: radius, style: .continuous) }
    static func round(_ l: CALayer?) {
        l?.cornerRadius = radius
        l?.cornerCurve = .continuous
    }
}

final class WidgetSettings: ObservableObject {
    static let shared = WidgetSettings()
    @Published var pinned: Bool { didSet { d.set(pinned, forKey: "pinned"); changed.send() } }
    @Published var desktopMode: Bool { didSet { d.set(desktopMode, forKey: "desktopMode"); changed.send() } }
    @Published var widgetVisible: Bool { didSet { d.set(widgetVisible, forKey: "widgetVisible"); changed.send() } }
    @Published var mode: ListMode { didSet { d.set(mode.rawValue, forKey: "listMode") } }
    /// 玻璃加深：0 系统原样、1 加一点深色、2 再深一些
    /// 背景：0 跟随系统（默认：系统浅色 = 透亮，深色 = 暗透）、1 透亮、2 清透、3 暗透、4 黑透
    @Published var bgStyle: Int { didSet { d.set(bgStyle, forKey: "bgStyle"); changed.send() } }
    static let bgStyleNames = ["跟随系统（白天透亮、晚上暗透）", "透亮", "清透", "暗透", "黑透"]
    static let bgStyleShort = ["跟随系统", "透亮", "清透", "暗透", "黑透"]
    /// 现在实际用哪一档（跟随系统时看系统是浅色还是深色）
    var resolvedBgStyle: Int {
        guard bgStyle == 0 else { return bgStyle }
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return dark ? 3 : 1
    }
    /// 在程序坞显示图标（默认显示；关掉就只在菜单栏，⌘Tab 里也没有）
    @Published var showInDock: Bool { didSet { d.set(showInDock, forKey: "showInDock"); dockChanged.send() } }
    let dockChanged = PassthroughSubject<Void, Never>()
    /// 小组件样式（和 系统设置 → 桌面与程序坞 → 小组件样式 一样）：0 跟随系统（默认）、1 自动（不操作时退后）、2 单色（一直退后）、3 全彩（一直不退后）
    @Published var colorStyle: Int { didSet { d.set(colorStyle, forKey: "widgetColorStyle"); changed.send() } }
    static let colorStyleNames = ["跟随系统", "自动", "单色", "全彩"]
    /// 实际用哪种：1 自动 / 2 单色 / 3 全彩
    var resolvedColorStyle: Int {
        guard colorStyle == 0 else { return colorStyle }
        // 系统的小组件样式：0 自动、1 单色、2 全彩（读不到就当自动）
        let sys = UserDefaults(suiteName: "com.apple.widgets")?.object(forKey: "widgetAppearance") as? Int ?? 0
        return [0: 1, 1: 2, 2: 3][sys] ?? 1
    }
    /// 组件现在是不是退后（不存盘，AppDelegate.updateRecede 设置）
    @Published var receded = false
    /// 底色是浅的，字要用深色（不存盘，applyGlassTint 设置）
    @Published var darkInk = false
    /// 组件尺寸规格（默认“大”，和系统小组件的四格一样大）
    @Published var sizeFamily: WidgetSize { didSet { d.set(sizeFamily.rawValue, forKey: "widgetSize"); sizeChanged.send() } }
    let sizeChanged = PassthroughSubject<Void, Never>()
    /// 组件字号（单词那一行），11–20，默认 13
    @Published var fontSize: Double { didSet { d.set(fontSize, forKey: "widgetFontSize") } }
    static let fontRange: ClosedRange<Double> = 11...20
    static let fontPresets: [(String, Double)] = [("小", 12), ("标准", 13), ("大", 15), ("特大", 17), ("超大", 20)]

    /// 三选一的固定方式（存的还是原来的两个开关，老设置照样能用）
    var windowMode: WidgetWindowMode {
        get { desktopMode ? .desktop : (pinned ? .pinned : .floating) }
        set {
            objectWillChange.send()
            switch newValue {
            case .desktop: desktopMode = true
            case .pinned: desktopMode = false; pinned = true
            case .floating: desktopMode = false; pinned = false
            }
        }
    }
    let changed = PassthroughSubject<Void, Never>()
    private let d = UserDefaults.standard

    private init() {
        d.register(defaults: ["pinned": false, "desktopMode": true, "widgetVisible": true, "showInDock": true])
        showInDock = d.bool(forKey: "showInDock")
        pinned = d.bool(forKey: "pinned")
        desktopMode = d.bool(forKey: "desktopMode")
        widgetVisible = d.bool(forKey: "widgetVisible")
        mode = ListMode(rawValue: d.string(forKey: "listMode") ?? "") ?? .today
        bgStyle = min(max(d.object(forKey: "bgStyle") as? Int ?? 0, 0), 4)
        sizeFamily = WidgetSize(rawValue: d.string(forKey: "widgetSize") ?? "") ?? .large
        colorStyle = min(max(d.object(forKey: "widgetColorStyle") as? Int ?? 0, 0), 3)
        let f = d.object(forKey: "widgetFontSize") as? Double ?? 13
        fontSize = min(max(f, Self.fontRange.lowerBound), Self.fontRange.upperBound)
    }
}

enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }
    static func set(_ on: Bool) {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
        catch { NSLog("WordNote 开机启动设置失败：\(error.localizedDescription)") }
    }
}

/// 组件用的面板：能接收点击，不抢别的 App 的焦点
final class WidgetPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// 组件里到处都能点（单词弹例句、右键菜单），系统“按住背景拖窗口”轮不到，系统留的调大小边也只有 3 点宽很难拖中；
    /// 所以自己处理：
    /// - 按在边上（8 点内）或角上（18 点内）拖 → 改大小（和 DailyPlan 一样）
    /// - 按在别处，移动超过 3 点 → 跟着鼠标挪窗口
    /// - 只是轻点 → 照常交给界面（单词弹例句）
    private var downAt: CGPoint?        // 按下时鼠标在屏幕上的位置（屏幕坐标，跟窗口挪没挪无关）
    private var frameAtDown: NSRect = .zero
    private var dragging = false
    private var edgesAtDown = (x: 0, y: 0)   // 改大小时抓的是哪条边：x -1 左 / 1 右，y -1 下 / 1 上

    static let edge: CGFloat = 8, corner: CGFloat = 18

    /// 窗口里这一点算不算在边上 / 角上
    func edges(at p: NSPoint) -> (x: Int, y: Int) {
        let w = frame.width, h = frame.height, t = Self.edge, c = Self.corner
        var ex = 0, ey = 0
        if p.x < t { ex = -1 } else if p.x > w - t { ex = 1 }
        if p.y < t { ey = -1 } else if p.y > h - t { ey = 1 }
        // 靠近角：贴着一条边、又离另一条边不远，就当成抓角（斜着拉）
        if ex != 0 && ey == 0 { if p.y < c { ey = -1 } else if p.y > h - c { ey = 1 } }
        if ey != 0 && ex == 0 { if p.x < c { ex = -1 } else if p.x > w - c { ex = 1 } }
        return (ex, ey)
    }

    override func sendEvent(_ e: NSEvent) {
        switch e.type {
        case .leftMouseDown:
            downAt = Self.screenPoint(e)
            frameAtDown = frame
            dragging = false
            edgesAtDown = styleMask.contains(.resizable) ? edges(at: e.locationInWindow) : (0, 0)
            edgesAtDownForSnap = edgesAtDown
            if edgesAtDown != (0, 0) { return }      // 在边上：这次是改大小，不交给界面
        case .leftMouseDragged:
            if let start = downAt {
                let now = Self.screenPoint(e)
                let dx = now.x - start.x, dy = -(now.y - start.y)   // 屏幕坐标 y 向下，窗口坐标 y 向上
                if edgesAtDown != (0, 0) {
                    resize(dx: dx, dy: dy)
                    return
                }
                if !dragging && dx * dx + dy * dy > 9 { dragging = true }
                if dragging {
                    setFrameOrigin(NSPoint(x: frameAtDown.origin.x + dx, y: frameAtDown.origin.y + dy))
                    return
                }
            }
        case .leftMouseUp:
            let handled = dragging || edgesAtDown != (0, 0)
            let resized = edgesAtDown != (0, 0)
            downAt = nil
            dragging = false
            edgesAtDown = (0, 0)
            if handled {
                if resized { snapToFamily() }
                if !resized {
                    // 挪完（或自由大小改完）：吸附到旁边的系统小组件
                    let g = Self.snapped(frame, resizing: resized)
                    if g != frame { setFrame(g, display: true, animate: true) }
                }
                saveFrame(usingName: "WordNoteWidget")   // 记住新位置 / 大小
                return
            }
        default:
            break
        }
        super.sendEvent(e)
    }

    /// 改完大小：不是“自由大小”就对齐到最近的规格（小 / 中 / 大 / 特大），和系统小组件一样整齐
    private func snapToFamily() {
        let s = WidgetSettings.shared
        guard s.sizeFamily != .free else { return }
        let fam = WidgetSize.nearest(to: frame.size)
        if s.sizeFamily != fam { s.sizeFamily = fam } else { applySize(fam) }
    }

    // MARK: 吸附（和系统桌面小组件一样：靠近别的小组件松手，会对齐、隔开固定间距）

    /// 系统桌面小组件看得见的方块（屏幕坐标，左下角原点）。它们是「通知中心」的窗口，窗口 180×180，四周各留 8.5 的空，里面 163×163 才是看得见的
    static func systemWidgetRects() -> [NSRect] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        let inset = (180 - WidgetSize.unit) / 2
        return list.compactMap { w in
            guard (w[kCGWindowOwnerName as String] as? String).map({ $0 == "通知中心" || $0 == "Notification Center" }) == true,
                  let lay = w[kCGWindowLayer as String] as? Int, lay < 0,     // 桌面那一层（通知中心面板本身不算）
                  let b = w[kCGWindowBounds as String] as? [String: Any],
                  let cg = CGRect(dictionaryRepresentation: b as CFDictionary),
                  cg.width < 1200, cg.height < 1200 else { return nil }
            let r = NSRect(x: cg.minX, y: primaryH - cg.maxY, width: cg.width, height: cg.height)
            return r.insetBy(dx: inset, dy: inset)
        }
    }

    /// 算吸附后的位置：边对齐，或隔开一个间距（17）挨着；只在 24 点以内才吸
    static func snapped(_ f: NSRect, resizing: Bool) -> NSRect {
        let others = systemWidgetRects()
        guard !others.isEmpty else { return f }
        let gap = WidgetSize.gap, reach: CGFloat = 24
        var best: (dx: CGFloat?, dy: CGFloat?) = (nil, nil)
        func consider(_ d: CGFloat, _ cur: inout CGFloat?) {
            if abs(d) <= reach, cur == nil || abs(d) < abs(cur!) { cur = d }
        }
        for o in others {
            // 只看附近的：上下或左右离得不远
            let nearX = f.maxX > o.minX - gap - reach && f.minX < o.maxX + gap + reach
            let nearY = f.maxY > o.minY - gap - reach && f.minY < o.maxY + gap + reach
            guard nearX && nearY else { continue }
            // 横向：左边对左边、右边对右边、挨在右边、挨在左边
            for d in [o.minX - f.minX, o.maxX - f.maxX, (o.maxX + gap) - f.minX, (o.minX - gap) - f.maxX] { consider(d, &best.dx) }
            // 纵向：上对上、下对下、挨在下面、挨在上面
            for d in [o.maxY - f.maxY, o.minY - f.minY, (o.minY - gap) - f.maxY, (o.maxY + gap) - f.minY] { consider(d, &best.dy) }
        }
        var g = f
        g.origin.x += best.dx ?? 0
        g.origin.y += best.dy ?? 0
        // 吸完不能和别的小组件叠在一起：叠了就不吸
        if others.contains(where: { $0.insetBy(dx: 1, dy: 1).intersects(g) }) && !others.contains(where: { $0.insetBy(dx: 1, dy: 1).intersects(f) }) { return f }
        return g
    }

    /// 按规格改大小：抓的是哪边就保持对边不动（没抓边时保持左上角不动）
    func applySize(_ fam: WidgetSize) {
        guard let sz = fam.size else { return }
        var f = frame
        let keepRight = edgesAtDownForSnap.x == -1, keepBottom = edgesAtDownForSnap.y == 1   // 拖左边 → 右边不动；拖上边 → 下边不动
        f.origin.x = keepRight ? f.maxX - sz.width : f.minX
        f.origin.y = keepBottom ? f.minY : f.maxY - sz.height
        f.size = sz
        // 别跑出屏幕：超出右边 / 下边就往回挪
        if let vis = (screen ?? NSScreen.main)?.visibleFrame {
            if f.maxX > vis.maxX { f.origin.x = vis.maxX - f.width }
            if f.minX < vis.minX { f.origin.x = vis.minX }
            if f.maxY > vis.maxY { f.origin.y = vis.maxY - f.height }
            if f.minY < vis.minY { f.origin.y = vis.minY }
        }
        f = Self.snapped(f, resizing: false)
        setFrame(f, display: true, animate: true)
    }
    var edgesAtDownForSnap = (x: 0, y: 0)

    private func resize(dx: CGFloat, dy: CGFloat) {
        var f = frameAtDown
        let minW = max(minSize.width, 120), minH = max(minSize.height, 80)
        switch edgesAtDown.x {
        case 1: f.size.width = max(minW, frameAtDown.width + dx)
        case -1:
            let w = max(minW, frameAtDown.width - dx)
            f.origin.x = frameAtDown.maxX - w; f.size.width = w
        default: break
        }
        switch edgesAtDown.y {
        case 1: f.size.height = max(minH, frameAtDown.height + dy)
        case -1:
            let h = max(minH, frameAtDown.height - dy)
            f.origin.y = frameAtDown.maxY - h; f.size.height = h
        default: break
        }
        setFrame(f, display: true)
    }

    /// 鼠标在整个屏幕上的位置：用事件自带的全局坐标，不用“窗口里的位置”（窗口一挪那个就变了）
    private static func screenPoint(_ e: NSEvent) -> CGPoint {
        e.cgEvent?.location ?? CGPoint(x: NSEvent.mouseLocation.x, y: -NSEvent.mouseLocation.y)
    }
}

/// 组件最底下那层：鼠标放到边上 / 角上时换成调大小的箭头（App 在后台也尽量换）
final class WidgetContainer: NSView {
    private var area: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let a = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(a)
        area = a
    }
    override func mouseMoved(with event: NSEvent) { updateCursor(event) }
    override func mouseEntered(with event: NSEvent) { updateCursor(event) }
    override func mouseExited(with event: NSEvent) { NSCursor.arrow.set() }

    private func updateCursor(_ event: NSEvent) {
        guard let w = window as? WidgetPanel, w.styleMask.contains(.resizable) else { return }
        let (ex, ey) = w.edges(at: event.locationInWindow)
        Self.cursor(ex: ex, ey: ey).set()
    }

    static func cursor(ex: Int, ey: Int) -> NSCursor {
        if ex == 0 && ey == 0 { return .arrow }
        if #available(macOS 15.0, *) {
            let pos: NSCursor.FrameResizePosition
            switch (ex, ey) {
            case (-1, 1): pos = .topLeft
            case (1, 1): pos = .topRight
            case (-1, -1): pos = .bottomLeft
            case (1, -1): pos = .bottomRight
            case (-1, 0): pos = .left
            case (1, 0): pos = .right
            case (0, 1): pos = .top
            default: pos = .bottom
            }
            return .frameResize(position: pos, directions: .all)
        }
        return ey == 0 ? .resizeLeftRight : (ex == 0 ? .resizeUpDown : .crosshair)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static private(set) var shared: AppDelegate!
    private var widget: WidgetPanel!
    private var mainWindow: NSWindow?
    private var statusItem: NSStatusItem!
    private var bag = Set<AnyCancellable>()
    private let services = ServiceProvider()
    private var dayTimer: Timer?
    private var trustTimer: Timer?
    private var appearanceObs: NSKeyValueObservation?

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        applyDock()
        makeWidget()
        makeStatusItem()

        // 右键菜单“加入单词书”
        NSApp.servicesProvider = services
        NSUpdateDynamicServices()

        // 全局快捷键
        HotKeyCenter.shared.onPress = { Collector.hotKeyPressed() }
        DoubleTap.shared.onDoubleTap = { Collector.hotKeyPressed() }
        DoubleTap.shared.install()
        if !HotKeyCenter.shared.register() {
            Toast.show("快捷键 \(HotKeyCenter.shared.spec.display) 被别的程序占用了", detail: "在 WordNote 设置里换一个")
        }

        WidgetSettings.shared.changed.receive(on: RunLoop.main)
            .sink { [weak self] in self?.applyWidgetMode() }.store(in: &bag)
        // 系统浅色 / 深色切换（比如设成“自动”，天黑了变深色）：背景跟着变
        appearanceObs = NSApp.observe(\.effectiveAppearance, options: [.new]) { _, _ in
            DispatchQueue.main.async { AppDelegate.shared.applyGlassTint() }
        }
        // 辅助功能里“降低透明度 / 增强对比度”改了：重画背景
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                                                          object: nil, queue: .main) { _ in AppDelegate.shared.applyGlassTint() }
        startRecedeWatch()
        WidgetSettings.shared.changed.receive(on: RunLoop.main)
            .sink { AppDelegate.shared.updateRecede() }.store(in: &bag)
        WidgetSettings.shared.sizeChanged.receive(on: RunLoop.main)
            .sink { [weak self] in
                guard let w = self?.widget else { return }
                w.applySize(WidgetSettings.shared.sizeFamily)
                w.saveFrame(usingName: "WordNoteWidget")
            }.store(in: &bag)
        if WidgetSettings.shared.sizeFamily != .free {
            widget.edgesAtDownForSnap = (0, 0)
            widget.applySize(WidgetSettings.shared.sizeFamily)
        }
        WidgetSettings.shared.dockChanged.receive(on: RunLoop.main)
            .sink { [weak self] in self?.applyDock(reshow: true) }.store(in: &bag)

        // 第一次打开：开机启动、请求辅助功能权限、打开 App 说明怎么用
        let d = UserDefaults.standard
        // 开着开机启动的话，每次都按当前 App 位置重新登记（挪到“应用程序”后也跟着走）
        if d.bool(forKey: "launchedBefore"), LoginItem.isEnabled { LoginItem.set(true) }
        if !d.bool(forKey: "launchedBefore") {
            d.set(true, forKey: "launchedBefore")
            LoginItem.set(true)
            openMainWindow(section: .settings)
            if !Selection.trusted { Selection.askTrust() }
        }

        // 过了半夜，“今天 / 昨天”要换：每分钟让界面重新算一次
        dayTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            WordStore.shared.objectWillChange.send()
            AppDelegate.shared.applyGlassTint()   // 换了壁纸也跟着变
        }

        // 刚允许了“辅助功能”：重装双击监听，不用重启 App 就能用
        var wasTrusted = Selection.trusted
        trustTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            let now = Selection.trusted
            if now && !wasTrusted { DoubleTap.shared.install() }
            wasTrusted = now
        }
    }

    /// 程序坞图标：.regular = 程序坞 + ⌘Tab 里都有；.accessory = 只在菜单栏（和 DailyPlan 一样）
    func applyDock(reshow: Bool = false) {
        let policy: NSApplication.ActivationPolicy = WidgetSettings.shared.showInDock ? .regular : .accessory
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
        if reshow {
            // 切换后系统可能把 App 挪到后台：把开着的主窗口叫回来，组件也重新摆好
            DispatchQueue.main.async {
                if let w = self.mainWindow, w.isVisible {
                    NSApp.activate(ignoringOtherApps: true)
                    w.makeKeyAndOrderFront(nil)
                }
                self.applyWidgetMode()
            }
        }
        rebuildStatusMenu()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openMainWindow()   // 点程序坞图标 → 打开 App
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // MARK: 桌面组件

    private func makeWidget() {
        let size = NSSize(width: 260, height: 340)
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let rect = NSRect(x: screen.maxX - size.width - 24, y: screen.maxY - size.height - 24, width: size.width, height: size.height)
        let p = WidgetPanel(contentRect: rect,
                            // 和系统桌面小组件一样：没有窗框（带标题栏的窗口被点中时系统会套一层玻璃窗框）
                            styleMask: [.borderless, .resizable, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        p.isMovableByWindowBackground = true
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false   // 系统桌面小组件没有投影；置顶 / 普通时 applyGlassTint 会打开
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.becomesKeyOnlyIfNeeded = true                 // 点单词、拖动都不变成当前窗口，玻璃保持小组件的样子
        p.appearance = NSAppearance(named: .darkAqua)   // 先用深色；背景是“透亮”时 applyGlassTint 会换成浅色（黑字）
        p.minSize = NSSize(width: 140, height: 100)   // 系统小号约 163，要放得下
        p.setFrameAutosaveName("WordNoteWidget")

        let container = WidgetContainer()
        // 容器背景（相当于 WidgetKit 的 containerBackground）：所有背景都放在这一层里，内容层（SwiftUI）不画任何背景。
        // 退后时只动这一层（去掉底色），内容和背景互不影响
        let bg = NSView(frame: container.bounds)
        bg.autoresizingMask = [.width, .height]
        container.addSubview(bg)
        // 壁纸那一块（系统模糊接口不可用时的后备）
        let backdrop = WallpaperBackdrop(frame: bg.bounds)
        backdrop.autoresizingMask = [.width, .height]
        bg.addSubview(backdrop)
        widgetBackdrop = backdrop
        // 底色（很薄的一层灰）
        let shade = NSView(frame: bg.bounds)
        shade.autoresizingMask = [.width, .height]
        shade.wantsLayer = true
        WidgetShape.round(shade.layer)
        bg.addSubview(shade)
        widgetShade = shade
        // 系统玻璃（只画亮边；模糊交给 WindowBlur）
        let glass = Self.makeGlass()
        glass.frame = bg.bounds
        glass.autoresizingMask = [.width, .height]
        bg.addSubview(glass)
        widgetGlass = glass
        // 细亮边，连续圆角
        let rim = NSView(frame: bg.bounds)
        rim.autoresizingMask = [.width, .height]
        rim.wantsLayer = true
        WidgetShape.round(rim.layer)
        rim.layer?.borderWidth = 1
        rim.layer?.borderColor = NSColor(white: 1, alpha: 0.16).cgColor
        bg.addSubview(rim)
        widgetRim = rim
        let host = NSHostingView(rootView: WidgetView())
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        p.contentView = container
        // 挪动、拉大小、换桌面、换显示器：重画背后的壁纸
        for n in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification] {
            NotificationCenter.default.addObserver(forName: n, object: p, queue: .main) { [weak self] _ in self?.applyGlassTint() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.applyGlassTint() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.applyGlassTint() }
        applyGlassTint()
        widget = p
        applyWidgetMode()
    }

    private var widgetGlass: NSView?
    private var widgetRim: NSView?
    private var widgetMaterial: NSVisualEffectView?

    /// 置顶 / 普通模式的模糊层（垫在底色下面），第一次用到才建
    private func raisedMaterial(under shade: NSView) -> NSVisualEffectView {
        if let v = widgetMaterial, v.superview === shade.superview { return v }
        let v = NSVisualEffectView(frame: shade.frame)
        v.autoresizingMask = [.width, .height]
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        let r = WidgetShape.radius, side = r * 2 + 1
        let mask = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        mask.resizingMode = .stretch
        v.maskImage = mask
        shade.superview?.addSubview(v, positioned: .below, relativeTo: shade)
        widgetMaterial = v
        return v
    }

    /// 资源目录里的颜色，按“系统”的浅色 / 深色取（组件窗口自己固定用深色外观来显示白字，所以不能按窗口取）
    private static func systemColor(_ name: String) -> NSColor {
        let c = NSColor(named: name) ?? .clear
        var out = c
        NSApp.effectiveAppearance.performAsCurrentDrawingAppearance { out = c.usingColorSpace(.sRGB) ?? c }
        return out
    }

    /// 背景：像系统桌面小组件——系统清透玻璃（会模糊后面的壁纸）+ 一层压暗，边上细亮边由玻璃自己画
    private static func makeGlass() -> NSView {
        if #available(macOS 26.0, *) {
            let g = NSGlassEffectView()
            g.style = .clear
            g.cornerRadius = WidgetShape.radius
            // 点住、拖动时不要切成“按下去”的玻璃效果（macOS 27 才有的属性，运行时判断）
            let setter = NSSelectorFromString("setEffectIsInteractive:")
            if g.responds(to: setter) { g.setValue(false, forKey: "effectIsInteractive") }
            // 和 DailyPlan 一样：系统玻璃背后太糊，能自己定模糊时，玻璃只留亮边，模糊交给 WindowBlur
            if WindowBlur.available, g.responds(to: NSSelectorFromString("set_variant:")) { g.setValue(15, forKey: "_variant") }
            return g
        }
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        v.wantsLayer = true
        WidgetShape.round(v.layer)
        v.layer?.masksToBounds = true
        return v
    }

    private var widgetBackdrop: WallpaperBackdrop?
    private var widgetShade: NSView?

    /// 背景：桌面模式用“壁纸那一块 + 轻模糊 + 一层白 / 黑”（和系统小组件一样）；别的模式或读不到壁纸时用系统玻璃 + 同样的颜色
    /// 透亮 = 壁纸提亮一点、最通透（像白天的系统小组件），清透 / 暗透 / 黑透 = 越来越暗；都是白字。跟随系统时白天透亮、晚上暗透
    func applyGlassTint() {
        guard let glass = widgetGlass, let backdrop = widgetBackdrop, let shade = widgetShade, let p = widget else { return }
        // 退后（= 系统的 vibrant）：只把容器背景减淡到“跟随系统”那一档——白天透亮、晚上暗透，
        // 白天晚上的区别一直保留；比它深的（黑透等）退后时减到这一档。不改透明度、不加模糊、不叠遮罩（规范 7.4 / 7.5）
        let picked = WidgetSettings.shared.resolvedBgStyle
        let systemDark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        // 置顶 / 普通时压在别的窗口上：底色要深得多，字才看得清（退后时也不减淡）；下面只有桌面时照旧通透
        let raised = !WidgetSettings.shared.desktopMode && overWindow
        let style = receded && !raised ? min(picked, systemDark ? 3 : 1) : picked
        let light = style == 1
        // 规范 2.6：浅色外观用浅色背景、深色外观用深色背景，颜色放在资源目录里（WidgetBackground，Any / Dark 两套），
        // 不在代码里按白天黑夜写 if/else。“跟随系统”就用它；退后时比它深的档也减到它
        let followSystem = WidgetSettings.shared.bgStyle == 0 || style != picked
        // 规范 2.6 第 9 条：“降低透明度”时换成不透明底；“增强对比度”时底色加深、亮边加亮
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        func contrasted(_ c: NSColor) -> NSColor {
            increaseContrast ? c.withAlphaComponent(min(1, c.alphaComponent + 0.2)) : c
        }
        // 置顶 / 普通 + 跟随系统 + 浅色外观：底色是浅的，换成深字
        let lightBase = raised && followSystem && !systemDark && !reduceTransparency
        if WidgetSettings.shared.darkInk != lightBase { WidgetSettings.shared.darkInk = lightBase }
        // 边缘：浅底上白边看不见，用淡淡的黑边；置顶 / 普通的边比桌面模式明显一点
        widgetRim?.layer?.borderColor = lightBase
            ? NSColor(white: 0, alpha: increaseContrast ? 0.4 : 0.14).cgColor
            : NSColor(white: 1, alpha: increaseContrast ? 0.4 : (raised ? 0.24 : 0.16)).cgColor
        // 投影只给置顶 / 普通；桌面模式和系统小组件一样没有
        if p.hasShadow != raised { p.hasShadow = raised }
        /// “跟随系统”的底色
        let systemBase = Self.systemColor(raised ? "WidgetBackgroundRaised" : "WidgetBackground")
        // 退后（vibrant）时字要看得清：按组件背后壁纸最亮的地方，算出底色至少要多深，
        // 让「意思」那行灰字（退后时白 0.82）和背景对比度 ≥ 4.5:1（规范 2.6 第 6 条）。只在贴在桌面时算（背后才是壁纸）
        let hasWallpaper = backdrop.refresh()
        let floorAlpha: CGFloat = {
            guard receded, WidgetSettings.shared.desktopMode, hasWallpaper, let bright = backdrop.brightest else { return 0 }
            let target: CGFloat = 0.29        // 壁纸亮度超过这个就加深（玻璃还会再提亮一点，所以比 0.82 灰字算出的 0.35 留余量）
            let dark: CGFloat = 0.08
            guard bright > target else { return 0 }
            return min(0.75, (bright - target) / (bright - dark))
        }()
        /// 底色不够深时，换成同样中性的深色、深到刚好够看清（不带颜色，单色模式下也不会留色块）
        func readable(_ c: NSColor) -> NSColor {
            guard floorAlpha > 0 else { return c }
            let rgb = c.usingColorSpace(.sRGB) ?? c
            let lum = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
            // 已经是够深的暗色就不动
            if lum < 0.2 && rgb.alphaComponent >= floorAlpha { return c }
            return NSColor(white: 0.08, alpha: max(floorAlpha, lum < 0.2 ? rgb.alphaComponent : 0))
        }
        // 桌面模式和系统小组件一样：不管哪一档都是白字；只有上面说的浅色底才用深字
        let want = NSAppearance(named: lightBase ? .aqua : .darkAqua)
        if p.appearance?.name != want?.name { p.appearance = want }
        backdrop.setLight(light)

        // 首选：和 DailyPlan 一样的玻璃——系统玻璃只画亮边，背后（不管是壁纸还是别的窗口）实时轻模糊，再铺一层很薄的底色
        let ownBlur: Bool = {
            guard #available(macOS 26.0, *), let g = glass as? NSGlassEffectView, WindowBlur.available,
                  g.responds(to: NSSelectorFromString("_variant")) else { return false }
            return (g.value(forKey: "_variant") as? Int) == 15
        }()
        if reduceTransparency {
            // 不透明底：不模糊、不透出后面
            widgetMaterial?.isHidden = true
            backdrop.isHidden = true
            glass.isHidden = true
            shade.isHidden = false
            shade.layer?.backgroundColor = Self.systemColor("WidgetBackgroundOpaque").cgColor
            WindowBlur.set(p, radius: 0)
            p.invalidateShadow()
            return
        }
        if ownBlur {
            backdrop.isHidden = true
            shade.isHidden = false
            // 置顶 / 普通有投影：窗口轻模糊和投影一起用时，圆角外会多出一圈切角，所以换成系统的模糊材质，边线自己画
            glass.isHidden = raised
            glass.alphaValue = 1
            if #available(macOS 26.0, *), let g = glass as? NSGlassEffectView { g.tintColor = nil }
            // 底色：透亮几乎没有，越往后越深。
            // 系统只模糊“有颜色的地方”，所以底色至少留一点点
            let depth: [Int: CGFloat] = raised ? [1: 0.70, 2: 0.74, 3: 0.78, 4: 0.88] : [1: 0.02, 2: 0.18, 3: 0.35, 4: 0.55]
            let color = followSystem ? systemBase : NSColor(white: 0.08, alpha: depth[style] ?? depth[3]!)
            shade.layer?.backgroundColor = contrasted(readable(color)).cgColor
            raisedMaterial(under: shade).isHidden = !raised
            WindowBlur.set(p, radius: raised ? 0 : 10)
            p.invalidateShadow()
            return
        }
        WindowBlur.set(p, radius: 0)

        // 退后 / 单色时不铺彩色的壁纸图，只留系统玻璃 + 中性底色（规范 2.5：这些模式下自定义背景由系统替换）
        let useWallpaper = WidgetSettings.shared.desktopMode && hasWallpaper && !receded
        backdrop.isHidden = !useWallpaper
        shade.isHidden = !useWallpaper
        glass.isHidden = useWallpaper
        // 加一点透明的感觉：背景本身也半透明，能直接透出后面一点（字不受影响）
        let see: CGFloat = raised ? 1 : ([1: 0.80, 2: 0.84, 3: 0.88, 4: 0.94][style] ?? 0.88)
        backdrop.alphaValue = see
        glass.alphaValue = see
        // 盖在壁纸上的颜色：透亮是一层白，其余是一层黑
        let overlay: NSColor = light ? NSColor(white: 1, alpha: 0.05)
            : NSColor(white: 0.02, alpha: [2: 0.18, 3: 0.32, 4: 0.50][style] ?? 0.32)
        if useWallpaper {
            shade.layer?.backgroundColor = contrasted(readable(followSystem ? systemBase : overlay)).cgColor
        } else {
            let tint: NSColor = raised ? NSColor(white: 0.08, alpha: [1: 0.70, 2: 0.74, 4: 0.88][style] ?? 0.78)
                : light ? NSColor(white: 1, alpha: 0.02)
                : NSColor(white: 0.03, alpha: [2: 0.28, 3: 0.42, 4: 0.58][style] ?? 0.42)
            let shownTint = contrasted(readable(followSystem ? systemBase : tint))
            if #available(macOS 26.0, *), let g = glass as? NSGlassEffectView {
                g.tintColor = shownTint
            } else {
                glass.wantsLayer = true
                glass.layer?.backgroundColor = shownTint.cgColor
            }
        }
        p.invalidateShadow()
    }

    // MARK: 置顶 / 普通：下面有没有压着别的窗口

    /// 组件现在压在别的窗口上（applyGlassTint 用它决定底色深浅）
    private(set) var overWindow = false
    private var overTimer: Timer?

    /// 看一眼组件下面有没有别的窗口，变了就重画背景
    func updateOverWindow() {
        guard let p = widget, p.isVisible, !WidgetSettings.shared.desktopMode,
              let now = Self.isOverWindow(p.windowNumber), now != overWindow else { return }
        overWindow = now
        applyGlassTint()
    }

    /// 桌面模式不用看；置顶 / 普通时每 0.2 秒看一次（别的窗口挪过来、关掉都没有通知）
    private func watchOverWindow() {
        if WidgetSettings.shared.desktopMode || !WidgetSettings.shared.widgetVisible {
            overTimer?.invalidate(); overTimer = nil
        } else if overTimer == nil {
            let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.updateOverWindow() }
            RunLoop.main.add(t, forMode: .common)
            overTimer = t
        }
    }

    /// nil = 现在说不准（调度中心开着，窗口都缩小挪位了），保持原样
    private static func isOverWindow(_ number: Int) -> Bool? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return nil }
        var mine: CGRect?
        var over = false
        for w in list {                             // 从前往后排，找到自己之后的都在下面
            let layer = w[kCGWindowLayer as String] as? Int ?? 0
            let owner = w[kCGWindowOwnerName as String] as? String
            if layer == 19 || layer == 14, owner == "WindowManager" || owner == "窗口管理器" { return nil }
            guard let b = w[kCGWindowBounds as String] as? [String: Any],
                  let r = CGRect(dictionaryRepresentation: b as CFDictionary) else { continue }
            if w[kCGWindowNumber as String] as? Int == number { mine = r; continue }
            // 负的层是壁纸、桌面图标、桌面小组件，不算；擦个边也不算
            guard let m = mine, layer >= 0, (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.05 else { continue }
            let hit = m.intersection(r)
            if !hit.isNull, hit.width > 6, hit.height > 6 { over = true }
        }
        return mine == nil ? nil : over
    }

    // MARK: 退后（文档 widget-reference 2.5：Mac 桌面上不操作时，小组件退后、去色、模糊）

    /// 现在是不是“退后”状态
    private(set) var receded = false
    private var widgetHovered = false
    private var recedeTimer: Timer?
    /// 调度中心开着时，组件临时当普通窗口（见 applyCollectionBehavior）
    private lazy var missionControl = MissionControlWatcher(
        needed: { [weak self] in
            self?.widget != nil && WidgetSettings.shared.widgetVisible
        },
        changed: { [weak self] in self?.applyCollectionBehavior() })

    /// 组件上有鼠标：算在操作，不退后
    func setWidgetHovered(_ h: Bool) {
        widgetHovered = h
        updateRecede()
    }

    /// 判断要不要退后：自动模式下，你在用别的 App 时退后；点一下桌面、用 WordNote、鼠标放在组件上时变回全彩
    func updateRecede() {
        let want: Bool
        switch WidgetSettings.shared.resolvedColorStyle {
        case 2: want = true          // 单色：一直退后
        case 3: want = false         // 全彩：一直不退后
        default: want = !(widgetHovered || NSApp.isActive || Self.desktopFocused())
        }
        if want != receded {
            receded = want
            WidgetSettings.shared.receded = want
            applyGlassTint()
        }
    }

    /// 桌面是不是当前在用的：访达在最前面，而且最前面的普通窗口不是访达的窗口（= 点了桌面）
    static func desktopFocused() -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" else { return false }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let myPID = ProcessInfo.processInfo.processIdentifier
        for w in list {
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  (w[kCGWindowOwnerPID as String] as? Int32) != myPID else { continue }
            return (w[kCGWindowOwnerName as String] as? String) != "Finder" && (w[kCGWindowOwnerName as String] as? String) != "访达"
                ? true : false
        }
        return true   // 屏幕上没有普通窗口
    }

    // MARK: 三指 / 四指
    // macOS 只有一个开关同时管三指（调度中心）和四指（显示桌面），所以组件（三种固定方式都一样）要换着用：
    // 平时 .stationary：四指时固定在原地不动。
    // 调度中心一开始就临时换成 .managed：系统把它和 App 窗口一样缩小排开，动画全是系统的；退出后换回来。

    func applyCollectionBehavior() {
        guard let p = widget else { return }
        let s = WidgetSettings.shared
        var b: NSWindow.CollectionBehavior
        if s.desktopMode {
            b = [.canJoinAllSpaces, .ignoresCycle, missionControl.isOpen ? .managed : .stationary]
        } else if s.pinned {
            b = [.canJoinAllSpaces, .ignoresCycle, .fullScreenAuxiliary, missionControl.isOpen ? .managed : .stationary]
        } else {
            b = [.canJoinAllSpaces, missionControl.isOpen ? .managed : .stationary]
        }
        p.collectionBehavior = b
        missionControl.update()
    }

    private func startRecedeWatch() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { _ in
            AppDelegate.shared.updateRecede()
        }
        // 访达窗口开开关关、点桌面不一定换 App：每秒看一眼（只算状态，变了才重画）
        recedeTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in AppDelegate.shared.updateRecede() }
        updateRecede()
    }

    private func applyWidgetMode() {
        applyGlassTint()
        let s = WidgetSettings.shared
        guard let p = widget else { return }
        if s.desktopMode {
            // 桌面：桌面图标那一层的上面一层（还能正常点），别的窗口会盖住它
            p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
            // 三指 / 四指的行为见 applyCollectionBehavior
        } else if s.pinned {
            p.level = .floating
        } else {
            p.level = .normal
        }
        applyCollectionBehavior()
        if s.widgetVisible { p.orderFrontRegardless() } else { p.orderOut(nil) }
        watchOverWindow()
        updateOverWindow()
        rebuildStatusMenu()
    }

    // MARK: App 主窗口

    func openMainWindow(section: MainSection? = nil, word: UUID? = nil) {
        if let section { MainNav.shared.section = section }
        if let word { MainNav.shared.section = .words; MainNav.shared.selected = word }
        if mainWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 560),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "WordNote"
            w.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: MainView())
            host.sizingOptions = []      // 窗口大小由你自己拖，不跟着页面内容（比如词典页）突然变大变小
            w.contentView = host
            w.minSize = NSSize(width: 800, height: 480)   // 侧边栏 + 最宽的一页（词典约 560）都放得下
            w.setFrameAutosaveName("WordNoteMain")
            if !w.setFrameUsingName("WordNoteMain") { w.center() }
            w.delegate = self
            mainWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        mainWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: 菜单栏 + 组件右键菜单

    private func makeStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let b = statusItem.button {
            b.image = NSImage(systemSymbolName: "character.book.closed", accessibilityDescription: "WordNote")
        }
        rebuildStatusMenu()
    }

    func buildMenu() -> NSMenu {
        let m = NSMenu()
        func item(_ t: String, _ sel: Selector, on: Bool? = nil, key: String = "") -> NSMenuItem {
            let i = NSMenuItem(title: t, action: sel, keyEquivalent: key)
            i.target = self
            if let on { i.state = on ? .on : .off }
            return i
        }
        let s = WidgetSettings.shared
        m.addItem(item("打开 WordNote", #selector(menuOpen)))
        m.addItem(item(s.widgetVisible ? "隐藏桌面组件" : "显示桌面组件", #selector(menuToggleWidget)))
        m.addItem(.separator())
        for wm in WidgetWindowMode.allCases {
            let i = item(wm.title, #selector(menuWindowMode(_:)), on: s.windowMode == wm)
            i.representedObject = wm.rawValue
            m.addItem(i)
        }
        m.addItem(.separator())
        m.addItem(item("在程序坞显示", #selector(menuDock), on: s.showInDock))
        m.addItem(item("开机启动", #selector(menuLogin), on: LoginItem.isEnabled))
        m.addItem(.separator())
        m.addItem(item("退出 WordNote", #selector(menuQuit), key: "q"))
        return m
    }

    private func rebuildStatusMenu() { statusItem?.menu = buildMenu() }

    @objc private func menuOpen() { openMainWindow() }
    @objc func menuToggleWidget() { WidgetSettings.shared.widgetVisible.toggle() }
    @objc private func menuWindowMode(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let wm = WidgetWindowMode(rawValue: raw) {
            WidgetSettings.shared.windowMode = wm
        }
    }
    @objc private func menuDock() { WidgetSettings.shared.showInDock.toggle() }
    @objc private func menuLogin() { LoginItem.set(!LoginItem.isEnabled); rebuildStatusMenu() }
    @objc private func menuQuit() { NSApp.terminate(nil) }
}


/// 窗口背后的模糊程度（系统私有接口，和 DailyPlan 用的一样；没有这个接口的系统就用原来的办法）
enum WindowBlur {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias SetRadius = @convention(c) (Int32, Int32, Int32) -> Int32
    private static let fns: (MainConnection, SetRadius)? = {
        let h = dlopen(nil, RTLD_NOW)
        guard let a = dlsym(h, "CGSMainConnectionID"), let b = dlsym(h, "CGSSetWindowBackgroundBlurRadius") else { return nil }
        return (unsafeBitCast(a, to: MainConnection.self), unsafeBitCast(b, to: SetRadius.self))
    }()
    static var available: Bool { fns != nil }
    static func set(_ w: NSWindow, radius: Int32) {
        guard let (cid, setR) = fns, w.windowNumber > 0 else { return }
        _ = setR(cid(), Int32(w.windowNumber), radius)
    }
}

/// 看调度中心（三指上划）是不是开着，变了就通知。
/// - 手指刚开始上划，顶部桌面条（WindowManager layer 14）就出来；真正进入时再铺一整屏“遮罩”（layer 19）。
///   看到任何一个就算开始，越早换越好；划到一半缩回去，桌面条没了就算结束
/// - 退出一开始系统小组件就回来了，这时就算结束（没有系统小组件时等遮罩撤掉）。不能等动画放完：
///   晚一点换回 .stationary，紧接着四指的话组件会被推走再弹回来。回来的动画已经开始，提前换不影响它
/// - 显示桌面（四指）的整屏遮罩是 layer 18，不算
/// 只在组件开着时才看，每秒 50 次
final class MissionControlWatcher {
    private(set) var isOpen = false
    private let needed: () -> Bool
    private let changed: () -> Void
    private var timer: Timer?
    private var sawShield = false
    private var sawWidgetsGone = false
    /// 已经算结束，但遮罩 / 桌面条还没撤完：等它们没了，免得当成又开了一次
    private var leaving = false

    init(needed: @escaping () -> Bool, changed: @escaping () -> Void) {
        self.needed = needed
        self.changed = changed
    }

    /// 模式、显示 / 隐藏变了之后叫一下：需要看就开始看，不需要就停
    func update() {
        if needed() {
            guard timer == nil else { return }
            let t = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else {
            timer?.invalidate(); timer = nil
            isOpen = false; leaving = false
        }
    }

    private func tick() {
        let s = Self.state()
        if !s.shield && !s.bar { leaving = false }
        if !isOpen {
            // 退出到一半又划回去：系统小组件重新没了，算又开了
            guard leaving ? (s.shield && sawWidgetsGone && !s.widgets) : (s.shield || s.bar) else { return }
            isOpen = true; leaving = false
            sawShield = s.shield; sawWidgetsGone = false
            changed()
            return
        }
        if s.shield { sawShield = true }
        if !s.widgets { sawWidgetsGone = true }
        let ended = (sawWidgetsGone && s.widgets) || (sawShield && !s.shield) || (!s.shield && !s.bar)
        guard ended else { return }
        isOpen = false
        leaving = s.shield || s.bar
        changed()
    }

    /// shield：整屏遮罩在；bar：顶部桌面条在；widgets：桌面上看得到系统小组件
    private static func state() -> (shield: Bool, bar: Bool, widgets: Bool) {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        var shield = false, bar = false, widgets = false
        for w in list {
            let layer = w[kCGWindowLayer as String] as? Int ?? 0
            guard layer == 19 || layer == 14 || layer < 0, let owner = w[kCGWindowOwnerName as String] as? String else { continue }
            if layer < 0 {
                if owner == "通知中心" || owner == "Notification Center" { widgets = true }
            } else if owner == "WindowManager" || owner == "窗口管理器" {
                if layer == 19 { shield = true } else { bar = true }
            }
        }
        return (shield, bar, widgets)
    }
}
