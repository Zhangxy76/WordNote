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

/// 组件窗口的固定方式（和 DailyPlan 一样）
final class WidgetSettings: ObservableObject {
    static let shared = WidgetSettings()
    @Published var pinned: Bool { didSet { d.set(pinned, forKey: "pinned"); changed.send() } }
    @Published var desktopMode: Bool { didSet { d.set(desktopMode, forKey: "desktopMode"); changed.send() } }
    @Published var widgetVisible: Bool { didSet { d.set(widgetVisible, forKey: "widgetVisible"); changed.send() } }
    @Published var mode: ListMode { didSet { d.set(mode.rawValue, forKey: "listMode") } }
    /// 玻璃加深：0 系统原样、1 加一点深色、2 再深一些
    @Published var glassLevel: Int { didSet { d.set(glassLevel, forKey: "glassLevel"); changed.send() } }
    static let glassLevelNames = ["系统原样（像小组件）", "加一点深色", "再深一些（亮色背景也看得清）"]
    let changed = PassthroughSubject<Void, Never>()
    private let d = UserDefaults.standard

    private init() {
        d.register(defaults: ["pinned": false, "desktopMode": true, "widgetVisible": true])
        pinned = d.bool(forKey: "pinned")
        desktopMode = d.bool(forKey: "desktopMode")
        widgetVisible = d.bool(forKey: "widgetVisible")
        mode = ListMode(rawValue: d.string(forKey: "listMode") ?? "") ?? .today
        glassLevel = d.object(forKey: "glassLevel") as? Int ?? 0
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

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        NSApp.setActivationPolicy(.regular)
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
        }

        // 刚允许了“辅助功能”：重装双击监听，不用重启 App 就能用
        var wasTrusted = Selection.trusted
        trustTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            let now = Selection.trusted
            if now && !wasTrusted { DoubleTap.shared.install() }
            wasTrusted = now
        }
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
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.becomesKeyOnlyIfNeeded = true                 // 点单词、拖动都不变成当前窗口，玻璃保持小组件的样子
        p.appearance = NSAppearance(named: .darkAqua)   // 白字，跟系统小组件一样
        p.minSize = NSSize(width: 180, height: 120)
        p.setFrameAutosaveName("WordNoteWidget")

        let container = NSView()
        let glass = Self.makeGlass()
        glass.frame = container.bounds
        glass.autoresizingMask = [.width, .height]
        container.addSubview(glass)
        widgetGlass = glass
        let host = NSHostingView(rootView: WidgetView())
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        p.contentView = container
        applyGlassTint()
        widget = p
        applyWidgetMode()
    }

    private var widgetGlass: NSView?

    /// 玻璃：macOS 26 起用系统的“清透玻璃”（和桌面小组件一样，DailyPlan 也是这个），更早的系统退回深色毛玻璃
    private static func makeGlass() -> NSView {
        if #available(macOS 26.0, *) {
            let g = NSGlassEffectView()
            g.style = .clear
            g.cornerRadius = 22
            // 点住、拖动时不要切成“按下去”的玻璃效果（macOS 27 才有的属性，运行时判断）
            let setter = NSSelectorFromString("setEffectIsInteractive:")
            if g.responds(to: setter) { g.setValue(false, forKey: "effectIsInteractive") }
            return g
        }
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        v.wantsLayer = true
        v.layer?.cornerRadius = 22
        v.layer?.masksToBounds = true
        return v
    }

    /// 玻璃底下的深色：0 系统原样（像小组件）、1 加一点、2 再深一些（背后很亮时字更清楚）
    func applyGlassTint() {
        guard let glass = widgetGlass else { return }
        let alpha: CGFloat = [0, 0.28, 0.5][max(0, min(2, WidgetSettings.shared.glassLevel))]
        let tint = NSColor(white: 0.08, alpha: alpha)
        if #available(macOS 26.0, *), let g = glass as? NSGlassEffectView {
            g.tintColor = tint
        } else {
            glass.wantsLayer = true
            glass.layer?.backgroundColor = tint.cgColor
        }
        widget?.invalidateShadow()
    }

    private func applyWidgetMode() {
        applyGlassTint()
        let s = WidgetSettings.shared
        guard let p = widget else { return }
        if s.desktopMode {
            // 贴在桌面上：桌面图标那一层的上面一层（还能正常点），别的窗口会盖住它
            p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        } else if s.pinned {
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        } else {
            p.level = .normal
            p.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle]
        }
        if s.widgetVisible { p.orderFrontRegardless() } else { p.orderOut(nil) }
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
            w.contentView = NSHostingView(rootView: MainView())
            w.minSize = NSSize(width: 640, height: 420)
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
        m.addItem(item("钉住（一直在最前面）", #selector(menuPin), on: s.pinned && !s.desktopMode))
        m.addItem(item("桌面模式（贴在桌面上）", #selector(menuDesktop), on: s.desktopMode))
        m.addItem(item("开机启动", #selector(menuLogin), on: LoginItem.isEnabled))
        m.addItem(.separator())
        m.addItem(item("退出 WordNote", #selector(menuQuit), key: "q"))
        return m
    }

    private func rebuildStatusMenu() { statusItem?.menu = buildMenu() }

    @objc private func menuOpen() { openMainWindow() }
    @objc func menuToggleWidget() { WidgetSettings.shared.widgetVisible.toggle() }
    @objc private func menuPin() {
        let s = WidgetSettings.shared
        if s.desktopMode { s.desktopMode = false; s.pinned = true } else { s.pinned.toggle() }
    }
    @objc private func menuDesktop() { WidgetSettings.shared.desktopMode.toggle() }
    @objc private func menuLogin() { LoginItem.set(!LoginItem.isEnabled); rebuildStatusMenu() }
    @objc private func menuQuit() { NSApp.terminate(nil) }
}
