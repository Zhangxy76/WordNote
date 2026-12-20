import AppKit
import Carbon.HIToolbox
import ApplicationServices
import NaturalLanguage

// MARK: - 全局快捷键

struct HotKeySpec: Codable, Equatable {
    var keyCode: UInt32
    var carbonMods: UInt32
    var display: String

    static let `default` = HotKeySpec(keyCode: UInt32(kVK_ANSI_W), carbonMods: UInt32(optionKey | cmdKey), display: "⌥⌘W")

    static func from(event: NSEvent) -> HotKeySpec? {
        let f = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var mods: UInt32 = 0, s = ""
        if f.contains(.control) { mods |= UInt32(controlKey); s += "⌃" }
        if f.contains(.option) { mods |= UInt32(optionKey); s += "⌥" }
        if f.contains(.shift) { mods |= UInt32(shiftKey); s += "⇧" }
        if f.contains(.command) { mods |= UInt32(cmdKey); s += "⌘" }
        // 至少要有 ⌘ / ⌥ / ⌃ 之一，不然平时打字会被抢
        guard mods & UInt32(cmdKey | optionKey | controlKey) != 0 else { return nil }
        let key = keyName(event)
        guard !key.isEmpty else { return nil }
        return HotKeySpec(keyCode: UInt32(event.keyCode), carbonMods: mods, display: s + key)
    }

    private static func keyName(_ e: NSEvent) -> String {
        switch Int(e.keyCode) {
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        default:
            // 按 ⌥ 时 characters 会变成特殊符号，用不带修饰键的那个
            let c = e.charactersIgnoringModifiers?.uppercased() ?? ""
            return c.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

final class HotKeyCenter {
    static let shared = HotKeyCenter()
    private var ref: EventHotKeyRef?
    private var installed = false
    var onPress: (() -> Void)?

    var spec: HotKeySpec {
        get {
            if let d = UserDefaults.standard.data(forKey: "hotkey"),
               let s = try? JSONDecoder().decode(HotKeySpec.self, from: d) { return s }
            return .default
        }
        set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "hotkey")
            register()
        }
    }

    /// 收词按键：双击 ⌥（默认）/ 双击 ⌘ / 组合键
    var trigger: TriggerMode {
        get { TriggerMode(rawValue: UserDefaults.standard.string(forKey: "triggerMode") ?? "") ?? .doubleControl }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "triggerMode"); register() }
    }

    /// 给人看的名字：“双击 ⌥” 或 “⌥⌘W”
    var displayName: String { trigger == .combo ? spec.display : trigger.title }

    /// 注册（或重新注册）快捷键；返回 false 说明被别的程序占了
    /// 选的是“双击”时，组合键不注册（双击由 DoubleTap 负责）
    @discardableResult
    func register() -> Bool {
        guard trigger == .combo else { suspend(); return true }
        if !installed {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async { HotKeyCenter.shared.onPress?() }
                return noErr
            }, 1, &type, nil, nil)
            installed = true
        }
        if let ref { UnregisterEventHotKey(ref); self.ref = nil }
        let s = spec
        let id = EventHotKeyID(signature: OSType(0x574E4F54), id: 1)   // 'WNOT'
        let status = RegisterEventHotKey(s.keyCode, s.carbonMods, id, GetApplicationEventTarget(), 0, &ref)
        return status == noErr
    }

    /// 录快捷键时先停用，免得录的时候触发
    func suspend() { if let ref { UnregisterEventHotKey(ref); self.ref = nil } }
}

enum TriggerMode: String, CaseIterable {
    case doubleControl, doubleOption, doubleCommand, combo
    var title: String {
        switch self {
        case .doubleControl: "双击 ⌃ Control"
        case .doubleOption: "双击 ⌥ Option"
        case .doubleCommand: "双击 ⌘ Command"
        case .combo: "组合键"
        }
    }
}

/// 双击修饰键收词：单独按一下 ⌃（或 ⌥ / ⌘）松开，0.35 秒内再按一下松开 → 收词。
/// 中间按了别的键、同时按了别的修饰键、按住不放，都不算。左右两边的键都行。
/// 要“辅助功能”权限才收得到别的 App 里的按键（和读选中文字是同一个权限）。
final class DoubleTap {
    static let shared = DoubleTap()
    var onDoubleTap: (() -> Void)?

    private var monitors: [Any] = []
    private var downAt: TimeInterval = 0
    private var firstTapUpAt: TimeInterval?
    private var pressedAlone = false
    private var tapCount = 0
    private var mutedUntil: TimeInterval = 0
    private let tapMax: TimeInterval = 0.3      // 按下到松开不超过这个，才算“点一下”
    private let gapMax: TimeInterval = 0.35     // 两下之间的间隔

    /// 装上监听（拿到辅助功能权限后要重装一次才生效）
    func install() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown, .leftMouseDown], handler: { [weak self] e in
            self?.handle(e)
        }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .leftMouseDown], handler: { [weak self] e in
            self?.handle(e); return e
        }) { monitors.append(l) }
    }

    /// 收词时自己会模拟 ⌘C，这段时间不算
    func mute(for seconds: TimeInterval, from now: TimeInterval = ProcessInfo.processInfo.systemUptime) { mutedUntil = now + seconds; reset() }

    private func reset() { tapCount = 0; firstTapUpAt = nil; pressedAlone = false }

    private func handle(_ e: NSEvent) {
        let target: NSEvent.ModifierFlags
        switch HotKeyCenter.shared.trigger {
        case .doubleControl: target = .control
        case .doubleOption: target = .option
        case .doubleCommand: target = .command
        case .combo: return
        }
        process(isFlags: e.type == .flagsChanged, flags: e.modifierFlags, target: target, now: e.timestamp)
    }

    /// 判断逻辑单独拿出来（好测试）
    func process(isFlags: Bool, flags rawFlags: NSEvent.ModifierFlags, target: NSEvent.ModifierFlags, now: TimeInterval) {
        if now < mutedUntil { return }
        guard isFlags else { reset(); return }   // 中间按了别的键 / 点了鼠标

        let flags = rawFlags.intersection([.shift, .control, .option, .command])
        if flags == target {
            // 按下（只按了这一个修饰键）
            if let up = firstTapUpAt, now - up > gapMax { reset() }
            downAt = now
            pressedAlone = true
        } else if flags.isEmpty, pressedAlone {
            // 松开
            pressedAlone = false
            guard now - downAt <= tapMax else { reset(); return }   // 按住太久，不是“点”
            if tapCount == 1, let up = firstTapUpAt, now - up <= gapMax + tapMax {
                reset()
                mute(for: 0.6, from: now)
                onDoubleTap?()
            } else {
                tapCount = 1
                firstTapUpAt = now
            }
        } else {
            reset()   // 和别的修饰键一起按（比如 ⌥⇧），不算
        }
    }
}

// MARK: - 诊断日志（只记步骤和长度，不记你选中的内容）

enum Diag {
    static var file: URL { WordStore.folder.appendingPathComponent("debug.log") }
    static func log(_ s: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(s)\n"
        if let h = try? FileHandle(forWritingTo: file) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close() }
        else { try? line.data(using: .utf8)!.write(to: file) }
    }
}

// MARK: - 读选中的文字和所在的句子

enum Selection {
    struct Grab { var text: String; var sentence: String?; var app: String? }

    static var trusted: Bool { AXIsProcessTrusted() }

    /// 弹系统的“辅助功能”授权提示
    static func askTrust() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// 快捷键收词：先用辅助功能读，读不到就模拟一次 ⌘C
    static func grab(completion: @escaping (Grab?) -> Void) {
        let app = NSWorkspace.shared.frontmostApplication
        let appName = app?.localizedName
        Diag.log("grab front=\(app?.bundleIdentifier ?? "nil") trusted=\(trusted)")
        if let pid = app?.processIdentifier, let r = readAX(pid: pid), !r.text.isEmpty {
            Diag.log("  AX ok len=\(r.text.count) sentence=\(r.sentence != nil)")
            completion(Grab(text: r.text, sentence: r.sentence, app: appName)); return
        }
        copyViaPasteboard { text in
            Diag.log("  copy result len=\(text?.count ?? -1)")
            guard let text, !text.isEmpty else { completion(nil); return }
            // 复制到了文字，再试试用辅助功能找句子（有的 App 读得到整段但读不到选中）
            var sentence: String?
            if let pid = app?.processIdentifier { sentence = sentenceAX(pid: pid, containing: text) }
            completion(Grab(text: text, sentence: sentence, app: appName))
        }
    }

    /// 右键“服务”拿到的文字：再试着找来源句
    static func sentenceForService(_ text: String) -> (String?, String?) {
        let app = NSWorkspace.shared.frontmostApplication
        guard let pid = app?.processIdentifier, pid != ProcessInfo.processInfo.processIdentifier else { return (nil, nil) }
        if let r = readAX(pid: pid), let s = r.sentence,
           s.range(of: text, options: .caseInsensitive) != nil { return (s, app?.localizedName) }
        return (sentenceAX(pid: pid, containing: text), app?.localizedName)
    }

    // ---- 辅助功能 ----

    private static func attr(_ el: AXUIElement, _ name: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
    }
    private static func param(_ el: AXUIElement, _ name: String, _ arg: AnyObject) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyParameterizedAttributeValue(el, name as CFString, arg, &v) == .success ? v : nil
    }

    private static func focused(pid: pid_t) -> AXUIElement? {
        let appEl = AXUIElementCreateApplication(pid)
        // Chrome / Electron 默认不开放辅助功能树，告诉它“有人要用”
        let setErr = AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        if setErr != .success {
            // 老办法：Chrome 也认这个（打开后它才把网页内容交给辅助功能）
            AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
        var v: AnyObject?
        var err = AXUIElementCopyAttributeValue(appEl, kAXFocusedUIElementAttribute as CFString, &v)
        // Chrome 刚被唤醒辅助功能时头几次常常拿不到，最多再等约 1 秒
        var tries = 0
        while err != .success && tries < 8 {
            usleep(130_000); tries += 1
            err = AXUIElementCopyAttributeValue(appEl, kAXFocusedUIElementAttribute as CFString, &v)
        }
        if tries > 0 { Diag.log("  focused retries=\(tries)") }
        Diag.log("  focused err=\(err.rawValue) manualAX=\(setErr.rawValue)")
        if err == .success, let f = v {
            let el = f as! AXUIElement
            Diag.log("  role=\(attr(el, kAXRoleAttribute) as? String ?? "?")")
            return el
        }
        // 再退一步：在当前窗口里找网页区域（AXWebArea）
        if let win = attr(appEl, kAXFocusedWindowAttribute), let web = findWebArea(win as! AXUIElement, depth: 0) {
            Diag.log("  found AXWebArea in window")
            return web
        }
        return nil
    }

    /// 在窗口里往下找网页区域（最多找 12 层）
    private static func findWebArea(_ el: AXUIElement, depth: Int) -> AXUIElement? {
        if (attr(el, kAXRoleAttribute) as? String) == "AXWebArea" { return el }
        guard depth < 12, let kids = attr(el, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
        for k in kids { if let w = findWebArea(k, depth: depth + 1) { return w } }
        return nil
    }

    private static func readAX(pid: pid_t) -> (text: String, sentence: String?)? {
        guard trusted, let el = focused(pid: pid) else { return nil }

        var sv: AnyObject?
        let selErr = AXUIElementCopyAttributeValue(el, kAXSelectedTextAttribute as CFString, &sv)
        Diag.log("  selectedText err=\(selErr.rawValue) len=\((sv as? String)?.count ?? -1) marker=\(attr(el, "AXSelectedTextMarkerRange") != nil)")
        // 1) 普通文本控件：选中文字 + 整段 + 选中范围
        if let sel = attr(el, kAXSelectedTextAttribute) as? String, !sel.isEmpty {
            var sentence: String?
            if let value = attr(el, kAXValueAttribute) as? String,
               let rv = attr(el, kAXSelectedTextRangeAttribute) {
                var range = CFRange()
                if AXValueGetValue(rv as! AXValue, .cfRange, &range) {
                    sentence = Sentence.around(value, utf16Range: NSRange(location: range.location, length: range.length))
                }
            }
            if sentence == nil { sentence = webSentence(el) }
            return (sel, sentence)
        }
        // 2) 网页（Safari / Chrome）：用文本标记读选中和所在句子
        if let marker = attr(el, "AXSelectedTextMarkerRange") {
            let text = param(el, "AXStringForTextMarkerRange", marker) as? String ?? ""
            if !text.isEmpty { return (text, webSentence(el)) }
        }
        return nil
    }

    /// 网页里：选中位置所在的那句话。浏览器支持的问法不一样，挨个试：
    /// 句子范围 → 段落范围 → 所在那一行 → 所在文字节点；拿到一段后再切出包含选中词的那句
    private static func webSentence(_ el: AXUIElement) -> String? {
        guard let marker = attr(el, "AXSelectedTextMarkerRange") else { Diag.log("  sentence: no marker"); return nil }
        let selected = (param(el, "AXStringForTextMarkerRange", marker) as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = param(el, "AXStartTextMarkerForTextMarkerRange", marker) else {
            Diag.log("  sentence: no start marker, searching page text")
            return searchTree(el, for: selected)
        }

        func cut(_ block: String, via: String) -> String? {
            let t = block.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return nil }
            if selected.isEmpty { return t.count > 600 ? nil : t }
            guard let r = t.range(of: selected, options: .caseInsensitive) else { return nil }
            let s = Sentence.around(t, utf16Range: NSRange(r, in: t))
            if s != nil { Diag.log("  sentence via \(via)") }
            return s
        }
        for name in ["AXSentenceTextMarkerRangeForTextMarker", "AXParagraphTextMarkerRangeForTextMarker",
                     "AXLineTextMarkerRangeForTextMarker"] {
            if let r = param(el, name, start), let s = param(el, "AXStringForTextMarkerRange", r) as? String,
               let out = cut(s, via: name) { return out }
        }
        // 选中位置所在的元素：往上找，直到它的文字里包含选中的词
        if var node = param(el, "AXUIElementForTextMarker", start) {
            for _ in 0..<4 {
                let n = node as! AXUIElement
                let text = (attr(n, kAXValueAttribute) as? String) ?? (attr(n, kAXTitleAttribute) as? String)
                    ?? (attr(n, kAXDescriptionAttribute) as? String) ?? ""
                if let out = cut(text, via: "element") { return out }
                guard let p = attr(n, kAXParentAttribute) else { break }
                node = p
            }
        }
        Diag.log("  sentence: marker methods failed, searching page text")
        return searchTree(el, for: selected)
    }

    /// 最后一招：在网页的文字节点里找包含选中词的那段（同一页出现多次时取第一个）
    private static func searchTree(_ root: AXUIElement, for selected: String) -> String? {
        guard !selected.isEmpty else { return nil }
        var visited = 0
        var queue: [AXUIElement] = [root]
        while !queue.isEmpty, visited < 4000 {
            let n = queue.removeFirst(); visited += 1
            if (attr(n, kAXRoleAttribute) as? String) == "AXStaticText",
               let text = attr(n, kAXValueAttribute) as? String,
               text.count > selected.count + 10,
               let r = text.range(of: selected, options: .caseInsensitive) {
                let s = Sentence.around(text, utf16Range: NSRange(r, in: text))
                if s != nil { Diag.log("  sentence via tree (\(visited) nodes)") }
                return s
            }
            if let kids = attr(n, kAXChildrenAttribute) as? [AXUIElement] { queue.append(contentsOf: kids) }
        }
        Diag.log("  sentence: tree search found nothing (\(visited) nodes)")
        return nil
    }

    /// 只知道选中的词时：在当前控件的整段文字里找这个词所在的句子
    private static func sentenceAX(pid: pid_t, containing text: String) -> String? {
        guard trusted, let el = focused(pid: pid) else { return nil }
        if let s = webSentence(el), s.range(of: text, options: .caseInsensitive) != nil { return s }
        if let value = attr(el, kAXValueAttribute) as? String,
           let r = value.range(of: text, options: .caseInsensitive) {
            return Sentence.around(value, utf16Range: NSRange(r, in: value))
        }
        return nil
    }

    // ---- 模拟 ⌘C（读完把剪贴板还回去）----

    private static func copyViaPasteboard(completion: @escaping (String?) -> Void) {
        let pb = NSPasteboard.general
        let saved: [[NSPasteboard.PasteboardType: Data]] = (pb.pasteboardItems ?? []).map { item in
            var d: [NSPasteboard.PasteboardType: Data] = [:]
            for t in item.types { if let v = item.data(forType: t) { d[t] = v } }
            return d
        }
        let before = pb.changeCount
        let canPost = CGPreflightPostEventAccess()
        Diag.log("  posting cmd+C, preflightPost=\(canPost)")
        if !canPost { _ = CGRequestPostEventAccess() }   // 让系统弹出授权（或把 WordNote 列进对应的权限里）
        let src = CGEventSource(stateID: .combinedSessionState)
        // 用户可能还按着快捷键的修饰键，等手松开一点再发
        let down = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: false)
        down?.flags = .maskCommand; up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap); up?.post(tap: .cghidEventTap)

        var tries = 0
        func check() {
            if pb.changeCount != before {
                let s = pb.string(forType: .string)
                // 还原原来的剪贴板
                pb.clearContents()
                let items: [NSPasteboardItem] = saved.map { dict in
                    let it = NSPasteboardItem()
                    for (t, v) in dict { it.setData(v, forType: t) }
                    return it
                }
                if !items.isEmpty { pb.writeObjects(items) }
                completion(s)
            } else if tries < 8 {
                tries += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: check)
            } else { completion(nil) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: check)
    }
}

/// 从一段文字里切出包含选中位置的那句话
enum Sentence {
    static func around(_ text: String, utf16Range: NSRange) -> String? {
        let ns = text as NSString
        guard utf16Range.location != NSNotFound, utf16Range.location <= ns.length else { return nil }
        // 只看选中前后各 1500 个字符，很长的文档也不卡
        let lo = max(0, utf16Range.location - 1500)
        let hi = min(ns.length, utf16Range.location + utf16Range.length + 1500)
        let chunk = ns.substring(with: NSRange(location: lo, length: hi - lo))
        let rel = utf16Range.location - lo
        let tok = NLTokenizer(unit: .sentence)
        tok.string = chunk
        var found: String?
        tok.enumerateTokens(in: chunk.startIndex..<chunk.endIndex) { r, _ in
            let nr = NSRange(r, in: chunk)
            if rel >= nr.location && rel < nr.location + max(nr.length, 1) {
                found = String(chunk[r]); return false
            }
            return true
        }
        guard var s = found?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        s = s.split(whereSeparator: { $0.isNewline }).joined(separator: " ")
        if s.count > 400 { s = String(s.prefix(400)) + "…" }
        return s
    }
}

// MARK: - 右键菜单“加入单词书”（系统“服务”）

final class ServiceProvider: NSObject {
    @objc func addToWordNote(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let text = pboard.string(forType: .string), !text.isEmpty else {
            error.pointee = "没有拿到选中的文字" as NSString; return
        }
        let (sentence, app) = Selection.sentenceForService(text)
        Collector.collect(text, sentence: sentence, app: app)
    }
}

// MARK: - 收词 + 提示

enum Collector {
    static func hotKeyPressed() {
        if !Selection.trusted {
            Toast.show("收词要先给 WordNote 权限", detail: "系统设置 → 隐私与安全性 → 系统与 App 保护覆盖")
            Selection.askTrust()
            return
        }
        Selection.grab { g in
            guard let g else { Toast.show("没取到选中的文字", detail: "把这个 App 加进 WordNote 的可控制列表，或右键 → 加入单词书"); return }
            collect(g.text, sentence: g.sentence, app: g.app)
        }
    }

    static func collect(_ raw: String, sentence: String?, app: String?) {
        guard TextClean.looksLikeWord(raw) else {
            Toast.show("选中的太长了", detail: "只收单词或短语（6 个词以内）"); return
        }
        // 收到了：只闪一个很小的一行，意思去组件里看
        switch WordStore.shared.collect(selected: raw, sentence: sentence, app: app) {
        case .added(let w): Toast.show("✓ \(w.text)")
        case .bumped(let w): Toast.show("↑ \(w.text)")
        }
    }
}

/// 屏幕上闪一下的小提示（不抢焦点、点不到、不挡操作）
/// 收词成功：一行小字，1.2 秒淡出；出错：多一行小字说明，2.5 秒
enum Toast {
    private static var panel: NSPanel?
    private static var hideWork: DispatchWorkItem?

    static func show(_ title: String, detail: String? = nil) {
        let p = panel ?? {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.level = .statusBar
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel = p
            return p
        }()
        let v = NSVisualEffectView()
        v.material = .hudWindow; v.state = .active; v.blendingMode = .behindWindow
        v.wantsLayer = true; v.layer?.cornerRadius = 6; v.layer?.masksToBounds = true
        let t = NSTextField(labelWithString: title)
        t.font = .systemFont(ofSize: 11, weight: .medium)
        t.lineBreakMode = .byTruncatingTail
        var views: [NSView] = [t]
        if let detail {
            let d = NSTextField(labelWithString: detail)
            d.font = .systemFont(ofSize: 10); d.textColor = .secondaryLabelColor
            d.lineBreakMode = .byTruncatingTail
            views.append(d)
        }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 1
        stack.edgeInsets = NSEdgeInsets(top: 3, left: 7, bottom: 3, right: 7)
        stack.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: v.leadingAnchor), stack.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            stack.topAnchor.constraint(equalTo: v.topAnchor), stack.bottomAnchor.constraint(equalTo: v.bottomAnchor)])
        p.contentView = v
        let size = stack.fittingSize
        let w = min(size.width, 320)
        // 放在鼠标右下方一点，不挡住刚选中的词
        let m = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(m) } ?? NSScreen.main
        var origin = NSPoint(x: m.x + 12, y: m.y - size.height - 18)
        if let f = screen?.visibleFrame {
            origin.x = min(max(origin.x, f.minX + 6), f.maxX - w - 6)
            origin.y = min(max(origin.y, f.minY + 6), f.maxY - size.height - 6)
        }
        p.setFrame(NSRect(x: origin.x, y: origin.y, width: w, height: size.height), display: true)
        p.alphaValue = 0.92
        p.orderFrontRegardless()
        hideWork?.cancel()
        let work = DispatchWorkItem {
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; p.animator().alphaValue = 0 }) { p.orderOut(nil) }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (detail == nil ? 1.2 : 2.5), execute: work)
    }
}

