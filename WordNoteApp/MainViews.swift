import SwiftUI
import WebKit
import UniformTypeIdentifiers

enum MainSection: String, CaseIterable, Identifiable {
    case words, story, dicts, settings
    var id: String { rawValue }
    var title: String {
        switch self { case .words: "单词本"; case .story: "每日小故事"; case .dicts: "词典"; case .settings: "设置" }
    }
    var icon: String {
        switch self { case .words: "text.book.closed"; case .story: "book.pages"; case .dicts: "character.book.closed"; case .settings: "gearshape" }
    }
}

final class MainNav: ObservableObject {
    static let shared = MainNav()
    @Published var section: MainSection = .words
    @Published var selected: UUID?
}

struct MainView: View {
    @ObservedObject private var nav = MainNav.shared
    var body: some View {
        NavigationSplitView {
            List(MainSection.allCases, selection: Binding(get: { nav.section }, set: { if let v = $0 { nav.section = v } })) { s in
                Label(s.title, systemImage: s.icon).tag(s)
            }
            .navigationSplitViewColumnWidth(min: 150, ideal: 160, max: 200)
        } detail: {
            switch nav.section {
            case .words: WordBookView()
            case .story: StoryView()
            case .dicts: DictsView()
            case .settings: SettingsView()
            }
        }
    }
}

// MARK: - 单词本

struct WordBookView: View {
    @ObservedObject private var store = WordStore.shared
    @ObservedObject private var nav = MainNav.shared
    @State private var mode: ListMode = .today
    @State private var search = ""
    @State private var newWord = ""

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                Picker("", selection: $mode) {
                    Text("今天").tag(ListMode.today)
                    Text("昨天").tag(ListMode.yesterday)
                    Text("全部").tag(ListMode.all)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(8)
                TextField("搜索", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal, 8)
                List(selection: $nav.selected) {
                    ForEach(filtered) { w in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(w.text).fontWeight(.semibold)
                            Text(w.meaning.isEmpty ? "（没有意思）" : w.meaning)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .tag(w.id)
                    }
                }
                Divider()
                // 手动加词（快捷键取不到的时候用）
                HStack {
                    TextField("手动加一个词", text: $newWord).textFieldStyle(.roundedBorder)
                        .onSubmit(addManual)
                    Button("加", action: addManual).disabled(newWord.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(8)
                Text("共 \(store.words.count) 个词").font(.caption).foregroundStyle(.secondary).padding(.bottom, 6)
            }
            .frame(minWidth: 220, idealWidth: 250, maxWidth: 340)

            Group {
                if let w = store.word(nav.selected) {
                    WordDetail(word: w).id(w.id)
                } else {
                    Text("选一个词看详情").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var filtered: [Word] {
        let list = store.list(mode)
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return list }
        return list.filter { $0.text.lowercased().contains(q) || $0.meaning.contains(q) }
    }

    private func addManual() {
        let t = newWord.trimmingCharacters(in: .whitespaces)
        guard TextClean.looksLikeWord(t) else { return }
        switch store.collect(selected: t, sentence: nil, app: "手动添加") {
        case .added(let w), .bumped(let w): nav.selected = w.id
        }
        newWord = ""
    }
}

struct WordDetail: View {
    @State var word: Word
    @State private var newSentence = ""
    @State private var confirmDelete = false
    @State private var hits: [DictHit] = []
    @ObservedObject private var nav = MainNav.shared

    private static let df: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; return f
    }()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline) {
                    Text(word.text).font(.system(size: 26, weight: .bold))
                    Spacer()
                    Button(role: .destructive) { confirmDelete = true } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .help("从单词书删掉")
                }

                section("组件上显示的意思") {
                    TextField("意思", text: $word.meaning, onCommit: save)
                        .textFieldStyle(.roundedBorder)
                    if let d = word.dictName {
                        Text("来自：\(d)").font(.caption).foregroundStyle(.secondary)
                    }
                }

                section("来源句") {
                    if let s = word.sourceSentence, !s.isEmpty {
                        Highlight.text(s, words: [word.text] + word.forms).textSelection(.enabled)
                        Text([word.sourceApp, Self.df.string(from: word.addedAt)].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("收词时没取到所在的句子").foregroundStyle(.secondary)
                    }
                }

                section("我的句子") {
                    ForEach(word.mySentences.indices, id: \.self) { i in
                        HStack(alignment: .top) {
                            Highlight.text(word.mySentences[i], words: [word.text] + word.forms).textSelection(.enabled)
                            Spacer()
                            Button { word.mySentences.remove(at: i); save() } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless)
                        }
                    }
                    HStack {
                        TextField("自己造一句，回车添加", text: $newSentence).textFieldStyle(.roundedBorder)
                            .onSubmit(addSentence)
                        Button("添加", action: addSentence)
                            .disabled(newSentence.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    Text("组件里点这个词时，你的句子会和来源句一起弹出来").font(.caption).foregroundStyle(.secondary)
                }

                section("词典") {
                    if hits.isEmpty {
                        Text("开着的词典里都没查到").foregroundStyle(.secondary)
                    }
                    ForEach(hits) { h in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(h.dictName).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                Spacer()
                                Button("用这个意思") { word.meaning = h.short; word.dictName = h.dictName; save() }
                                    .buttonStyle(.link).font(.caption)
                            }
                            if h.isHTML {
                                HTMLView(html: h.full)
                                    .frame(height: 220)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                            } else {
                                Text(h.full).textSelection(.enabled)
                            }
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
                    }
                }

                Text("第一次收录 \(Self.df.string(from: word.addedAt)) · 最近遇到 \(Self.df.string(from: word.lastSeenAt)) · 收了 \(word.seenCount) 次")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { hits = DictionaryManager.shared.lookupAll(word.text) }
        .onDisappear(perform: save)
        .confirmationDialog("从单词书删掉“\(word.text)”？", isPresented: $confirmDelete) {
            Button("删除", role: .destructive) { nav.selected = nil; WordStore.shared.delete(word.id) }
        } message: { Text("自己加的句子也会一起删掉，不能撤回。") }
    }

    @ViewBuilder private func section<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            c()
        }
    }

    private func addSentence() {
        let s = newSentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return }
        word.mySentences.append(s); newSentence = ""; save()
    }

    private func save() {
        // 只写这页能改的字段，期间又收了一次（时间、次数、来源句）不会被盖掉
        guard var cur = WordStore.shared.word(word.id) else { return }
        guard cur.meaning != word.meaning || cur.mySentences != word.mySentences || cur.dictName != word.dictName else { return }
        cur.meaning = word.meaning
        cur.dictName = word.dictName
        cur.mySentences = word.mySentences
        WordStore.shared.update(cur)
    }
}

/// MDict 词库的 HTML 释义
struct HTMLView: NSViewRepresentable {
    let html: String
    func makeNSView(context: Context) -> WKWebView {
        let v = WKWebView()
        v.setValue(false, forKey: "drawsBackground")
        return v
    }
    func updateNSView(_ v: WKWebView, context: Context) {
        let page = """
        <html><head><meta charset="utf-8"><style>
        body{font:13px -apple-system;color:#222;margin:4px;background:transparent}
        @media (prefers-color-scheme: dark){body{color:#ddd} a{color:#8ab4f8}}
        img{max-width:100%}
        </style></head><body>\(html)</body></html>
        """
        v.loadHTMLString(page, baseURL: nil)
    }
}

// MARK: - 故事（第二版）

struct StoryView: View {
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "book.pages").font(.system(size: 40)).foregroundStyle(.secondary)
            Text("每日小故事").font(.title2.bold())
            Text("第二版接 AI 后上线")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                Text("· 每天用你收的词编一个有趣的小故事：今天的词 + 昨天的词 + 从全部里随机捞的旧词")
                Text("· 随机有趣 : 贴近生活 = 6 : 4，到时候在设置里能调")
                Text("· 目标词加粗，点一下弹意思；中文翻译读完再点开")
                Text("· 入口：这里（能翻历史）、桌面组件故事模式、每天定时通知")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: 420, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}

// MARK: - 词典

struct DictsView: View {
    @ObservedObject private var dm = DictionaryManager.shared
    @State private var error: String?
    @State private var confirmRemove: DictSource?
    @State private var testWord = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("词典").font(.title2.bold())
            Text("收词时从上往下查，第一本查到的意思显示在组件上；单词详情里会列出所有开着的词典。可以像欧陆词典一样导入自己下载的词库：MDict（.mdx）或文本词表（.txt / .csv，每行“单词 + Tab 或逗号 + 意思”）。")
                .font(.callout).foregroundStyle(.secondary)
                .lineLimit(nil)
                .frame(maxWidth: 520, alignment: .leading)   // 限宽自动换行，不然这一段想排成一行，整页要 1000 多宽

            List {
                ForEach(Array(dm.sources.enumerated()), id: \.element.id) { i, s in
                    HStack {
                        Toggle("", isOn: Binding(get: { s.enabled }, set: { dm.setEnabled(s.id, $0) })).labelsHidden()
                        VStack(alignment: .leading) {
                            Text(s.name)
                            Text(detail(s)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button { dm.move(s.id, by: -1) } label: { Image(systemName: "chevron.up") }
                            .buttonStyle(.borderless).disabled(i == 0).help("往上挪（更优先）")
                        Button { dm.move(s.id, by: 1) } label: { Image(systemName: "chevron.down") }
                            .buttonStyle(.borderless).disabled(i == dm.sources.count - 1).help("往下挪")
                        if s.kind != .builtin {
                            Button { confirmRemove = s } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless).help("删除这本词库")
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .frame(minHeight: 180)

            HStack {
                Button("导入词库…", action: pick).disabled(dm.importing != nil)
                if let f = dm.importing {
                    ProgressView().controlSize(.small)
                    Text("正在导入 \(f)…").font(.caption).foregroundStyle(.secondary)
                }
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
            }

            Divider()
            HStack {
                TextField("查一个词试试", text: $testWord).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                if let h = dm.quickLookup(testWord.trimmingCharacters(in: .whitespaces)), !testWord.isEmpty {
                    Text("\(h.headword)  \(h.short)").lineLimit(1)
                    Text("· \(h.dictName)").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .confirmationDialog("删除词库“\(confirmRemove?.name ?? "")”？", isPresented: Binding(get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } })) {
            Button("删除", role: .destructive) { if let s = confirmRemove { dm.remove(s.id) }; confirmRemove = nil }
        } message: { Text("只删 WordNote 里导入的副本，你原来的 .mdx / .txt 文件不动。已收的词和意思不受影响。") }
    }

    private func detail(_ s: DictSource) -> String {
        switch s.kind {
        case .builtin: return "内置 · 约 68 万词条（单词 + 常用短语）"
        case .mdx: return "MDict · \(s.entryCount) 词条"
        case .text: return "文本词表 · \(s.entryCount) 词条"
        }
    }

    private func pick() {
        let p = NSOpenPanel()
        p.allowedContentTypes = ["mdx", "txt", "csv", "tsv"].compactMap { UTType(filenameExtension: $0) }
        p.allowsMultipleSelection = false
        p.message = "选一个 MDict（.mdx）词库或文本词表"
        guard p.runModal() == .OK, let url = p.url else { return }
        error = nil
        DictImporter.importFile(url) { r in
            if case .failure(let e) = r { error = e.localizedDescription }
        }
    }
}

// MARK: - 设置

struct SettingsView: View {
    @ObservedObject private var ws = WidgetSettings.shared
    @State private var trusted = Selection.trusted
    @State private var recording = false
    @State private var hotkey = HotKeyCenter.shared.spec.display
    @State private var trigger = HotKeyCenter.shared.trigger
    @State private var hotkeyError: String?
    @State private var login = LoginItem.isEnabled
    @State private var monitor: Any?
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section("怎么收词") {
                Picker("收词按键", selection: Binding(get: { trigger }, set: { v in
                    stopRecording(reRegister: false)
                    trigger = v
                    HotKeyCenter.shared.trigger = v
                    hotkeyError = nil
                    if v == .combo, !HotKeyCenter.shared.register() {
                        hotkeyError = "\(HotKeyCenter.shared.spec.display) 被别的程序占用了，换一个"
                    }
                })) {
                    ForEach(TriggerMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if trigger == .combo {
                    LabeledContent("组合键") {
                        HStack {
                            Text(recording ? "按下新的组合键…" : hotkey)
                                .font(.system(.body, design: .monospaced))
                            Button(recording ? "取消" : "修改") { recording ? stopRecording() : startRecording() }
                        }
                    }
                }
                if let hotkeyError { Text(hotkeyError).font(.caption).foregroundStyle(.red) }
                Text(trigger == .combo
                     ? "在任何地方选中单词或短语，按组合键就收进单词书，意思和所在的句子自动补上。"
                     : "在任何地方选中单词或短语，左手连按两下 \(trigger.title.replacingOccurrences(of: "双击 ", with: ""))（快一点、单独按）就收进单词书，意思和所在的句子自动补上。")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("右键菜单") {
                    Text("选中文字 → 右键 → 加入单词书（有的 App 里在“服务”子菜单里）")
                        .font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent("辅助功能权限") {
                    HStack {
                        Image(systemName: trusted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(trusted ? .green : .orange)
                        Text(trusted ? "已允许" : "还没允许（快捷键收词要用）")
                        if !trusted {
                            Button("去打开") { Selection.askTrust(); Selection.openAccessibilitySettings() }
                        }
                    }
                }
            }
            Section("桌面组件") {
                Toggle("显示桌面组件", isOn: $ws.widgetVisible)
                Picker("固定方式", selection: Binding(get: { ws.windowMode }, set: { ws.windowMode = $0 })) {
                    ForEach(WidgetWindowMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(ws.windowMode.detail).font(.caption).foregroundStyle(.secondary)
                Picker("小组件样式", selection: $ws.colorStyle) {
                    ForEach(0..<4) { Text(WidgetSettings.colorStyleNames[$0]).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(["和 系统设置 → 桌面与程序坞 → 小组件样式 一样",
                      "你在用别的 App 时组件退后（去色、更模糊、更透），点一下桌面或鼠标移上来变回全彩",
                      "一直是退后的样子（去色）",
                      "一直全彩，不退后"][ws.colorStyle]).font(.caption).foregroundStyle(.secondary)
                Picker("尺寸", selection: $ws.sizeFamily) {
                    ForEach(WidgetSize.allCases, id: \.self) { Text($0.short).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(ws.sizeFamily == .free ? "拖边缘想多大就多大" : "和系统小组件一样的规格；拖边缘松手后会对齐到最近的一种")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("字体大小") {
                    HStack(spacing: 8) {
                        Text("A").font(.system(size: 11))
                        Slider(value: $ws.fontSize, in: WidgetSettings.fontRange, step: 1).frame(width: 160)
                        Text("A").font(.system(size: 18))
                        Text("\(Int(ws.fontSize))").monospacedDigit().foregroundStyle(.secondary).frame(width: 22)
                    }
                }
                Picker("背景", selection: $ws.bgStyle) {
                    ForEach(0..<5) { Text(WidgetSettings.bgStyleShort[$0]).tag($0) }
                }
                Text(ws.bgStyle == 0 ? "白天（系统浅色）透亮、晚上（系统深色）暗透。系统设置 → 外观 选“自动”，就会按时间自己换"
                     : "透亮最通透（像白天的系统小组件）；清透、暗透、黑透一个比一个暗，背后很亮时字更清楚").font(.caption).foregroundStyle(.secondary)
                LabeledContent("桌面模式背景用的壁纸") {
                    HStack {
                        Text(wallpaperStatus).font(.caption).foregroundStyle(.secondary)
                        Button("选择壁纸图片…", action: pickWallpaper)
                    }
                }
                Text("组件可以拖动、拉大小；右键组件也能改这些；组件右上角第四个点（虚线圈）点开可以换固定方式。").font(.caption).foregroundStyle(.secondary)
            }
            Section("其他") {
                Toggle("在程序坞显示", isOn: $ws.showInDock)
                if !ws.showInDock {
                    Text("关掉后 WordNote 只在屏幕顶部菜单栏有图标（⌘Tab 里也没有），点那个图标打开 App 和设置").font(.caption).foregroundStyle(.secondary)
                }
                Toggle("开机启动", isOn: Binding(get: { login }, set: { LoginItem.set($0); login = LoginItem.isEnabled }))
                LabeledContent("数据位置") {
                    Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([WordStore.folder]) }
                }
            }
        }
        .formStyle(.grouped)
        .onReceive(timer) { _ in trusted = Selection.trusted }
        .onDisappear { stopRecording() }
    }

    private var wallpaperStatus: String {
        if WallpaperBackdrop.systemWallpaperReadable() { return "自动用当前壁纸" }
        if WallpaperBackdrop.savedCopy != nil { return "用你选的图片" }
        return "读不到壁纸文件（原图被删了），先选一下"
    }

    private func pickWallpaper() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        p.message = "选你现在用的桌面壁纸图片（组件背景会取这张图上被挡住的那一块）"
        guard p.runModal() == .OK, let url = p.url else { return }
        try? WallpaperBackdrop.saveCopy(from: url)
        AppDelegate.shared.applyGlassTint()
        ws.objectWillChange.send()
    }

    private func startRecording() {
        recording = true; hotkeyError = nil
        HotKeyCenter.shared.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.keyCode == 53 { stopRecording(); return nil }   // Esc 取消
            guard let spec = HotKeySpec.from(event: e) else {
                hotkeyError = "要带上 ⌘、⌥ 或 ⌃ 中的至少一个"; return nil
            }
            HotKeyCenter.shared.spec = spec       // 存起来并重新注册
            if HotKeyCenter.shared.register() {
                hotkey = spec.display
            } else {
                hotkeyError = "\(spec.display) 被别的程序占用了，换一个"
                HotKeyCenter.shared.spec = .default
                hotkey = HotKeySpec.default.display
            }
            stopRecording(reRegister: false)
            return nil
        }
    }

    private func stopRecording(reRegister: Bool = true) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording && reRegister { HotKeyCenter.shared.register() }
        recording = false
    }
}
