import SwiftUI

/// 组件用的颜色：按苹果小组件规范，用不透明的灰（不用“白色 + 透明度”），叠在各种背景上都一样清楚
/// 退后（vibrant）时整体变灰一点，但仍是不透明的灰。
/// 实测组件底色（玻璃 + 暗透，在壁纸上）亮度约 0.34：意思 0.84 / 退后 0.82 对它都有 4.7:1 以上（规范要求 ≥ 4.5:1）
/// 置顶 / 普通模式的浅色底上换成深字（dark）
struct WidgetInk {
    var receded = false
    var dark = false
    var primary: Color { Color(white: dark ? (receded ? 0.18 : 0.10) : (receded ? 0.90 : 0.97)) }     // 单词
    var secondary: Color { Color(white: dark ? (receded ? 0.34 : 0.30) : (receded ? 0.82 : 0.84)) }   // 意思
    var tertiary: Color { Color(white: dark ? (receded ? 0.46 : 0.42) : (receded ? 0.60 : 0.64)) }    // 提示、小图标、空心点
}

private struct WidgetRecededKey: EnvironmentKey { static let defaultValue = false }
private struct WidgetDarkInkKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// 组件现在是不是退后状态（和系统小组件的 vibrant 一样）
    var widgetReceded: Bool {
        get { self[WidgetRecededKey.self] }
        set { self[WidgetRecededKey.self] = newValue }
    }
    /// 底色是浅的，用深字
    var widgetDarkInk: Bool {
        get { self[WidgetDarkInkKey.self] }
        set { self[WidgetDarkInkKey.self] = newValue }
    }
}

/// 规范：标准边距 16pt，字号不小于 11pt
enum WidgetMetrics {
    static let margin: CGFloat = 16
    static let minFont: Double = 11
}

/// 桌面组件：备忘录一样一行一个「单词 意思」，右上角三个小点切 今天 / 昨天 / 全部
struct WidgetView: View {
    @ObservedObject private var store = WordStore.shared
    @ObservedObject private var settings = WidgetSettings.shared
    @State private var hovering = false
    private var ink: WidgetInk { WidgetInk(receded: settings.receded, dark: settings.darkInk) }

    var body: some View {
        let words = store.list(settings.mode)
        let size = settings.fontSize
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Spacer()
                // 打开 App（去改意思、加句子）：平时藏着，鼠标移到组件上才出现（组件尽量干净）
                Button { AppDelegate.shared.openMainWindow(section: .words) } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 11))
                        .foregroundStyle(ink.tertiary)
                        .padding(2)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("打开 WordNote（改意思、加句子）")
                .opacity(hovering ? 1 : 0)      // 直接出现 / 消失，不加自定义动画
                ModeDots(mode: $settings.mode)
            }
            .padding(.top, WidgetMetrics.margin - 4)        // 点本身四周有 4 点留白，看起来正好 16
            .padding(.trailing, WidgetMetrics.margin - 4)
            .padding(.bottom, 2)

            if words.isEmpty {
                Text(emptyHint)
                    .font(.system(size: max(WidgetMetrics.minFont, size - 1)))
                    .foregroundStyle(ink.tertiary)
                    .padding(.horizontal, WidgetMetrics.margin)
                    .padding(.top, 6)
                Spacer(minLength: 0)
            } else {
                // 像系统小组件一样不滚动：放得下几行就显示几行（档位越大行越多，字号不变），放不下的整行不显示，不会半截露出来
                FitRows(spacing: (size * 0.54).rounded(), columnMinWidth: size * 14, columnGap: WidgetMetrics.margin, maxColumns: 2) {
                    ForEach(words) { w in WordLine(word: w, size: size) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, WidgetMetrics.margin)
                .padding(.bottom, WidgetMetrics.margin)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // 圆角：根视图声明形状，里面用 ContainerRelativeShape 取用（和 WidgetKit 小组件里的用法一样，跟背景层是同一个圆角）
        .containerShape(WidgetShape.shape)
        .clipShape(ContainerRelativeShape())
        .contentShape(ContainerRelativeShape())
        .onHover { hovering = $0; AppDelegate.shared.setWidgetHovered($0) }
        .contextMenu { WidgetMenu() }
        // 退后 / 全彩是直接换颜色，不加动画（跟着系统切换）
        .environment(\.widgetReceded, settings.receded)
        .environment(\.widgetDarkInk, settings.darkInk)
    }

    private var emptyHint: String {
        switch settings.mode {
        case .today: return "选中单词，\(HotKeyCenter.shared.displayName) 收录"
        case .yesterday: return "昨天没有收词"
        case .all: return "单词书还是空的"
        }
    }
}

/// 单词列表的排法（弹性，不写死尺寸）：
/// - 一行一个单词，从上往下排；高度放得下几行就排几行，放不下的整行不显示（不滚动、不露半截）
/// - 宽度够两栏以上（特大档）时分栏，单词平均分到各栏，宽档位不会右边空一大片
/// - 字号不跟档位变：档位变大只是多显示几行
struct FitRows: Layout {
    var spacing: CGFloat
    var columnMinWidth: CGFloat
    var columnGap: CGFloat
    /// 最多几栏：特大档正好是大档的两倍宽，所以最多两栏
    var maxColumns = 2

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let cols = min(maxColumns, max(1, Int((bounds.width + columnGap) / (columnMinWidth + columnGap))))
        let colW = (bounds.width - columnGap * CGFloat(cols - 1)) / CGFloat(cols)
        let heights = subviews.map { $0.sizeThatFits(ProposedViewSize(width: colW, height: nil)).height }
        // 一栏放得下几行（每行都是单行，高度一样）
        let rowH = heights.max() ?? 0
        let perColumn = rowH > 0 ? max(0, Int((bounds.height + spacing + 0.5) / (rowH + spacing))) : 0
        let shown = min(subviews.count, perColumn * cols)
        // 平均分到各栏（特大档单词不多时不会只排左边一栏、右边空着）；shown ≤ perColumn × cols，所以每栏不会超出
        let rowsPerCol = shown > 0 ? Int((Double(shown) / Double(cols)).rounded(.up)) : 0
        for (i, sv) in subviews.enumerated() {
            guard i < shown, rowsPerCol > 0 else {
                // 放不下的行放到组件外面（会被圆角裁掉），不显示
                sv.place(at: CGPoint(x: bounds.minX, y: bounds.maxY + 10_000), proposal: ProposedViewSize(width: colW, height: heights[i]))
                continue
            }
            let col = i / rowsPerCol, row = i % rowsPerCol
            sv.place(at: CGPoint(x: bounds.minX + CGFloat(col) * (colW + columnGap), y: bounds.minY + CGFloat(row) * (rowH + spacing)),
                     proposal: ProposedViewSize(width: colW, height: heights[i]))
        }
    }
}

/// 横排小点：前三个切 今天 / 昨天 / 全部（实心 = 当前），第四个（隔开一点）点开选固定方式
struct ModeDots: View {
    @Binding var mode: ListMode
    @Environment(\.widgetReceded) private var receded
    @Environment(\.widgetDarkInk) private var darkInk
    private var ink: WidgetInk { WidgetInk(receded: receded, dark: darkInk) }
    var body: some View {
        HStack(spacing: 2) {
            ForEach(ListMode.allCases, id: \.self) { m in
                Button { mode = m } label: { dot(filled: m == mode) }
                    .buttonStyle(.plain)
                    .help(m == .today ? "今天" : (m == .yesterday ? "昨天" : "全部"))
            }
            WindowModeDot()
                .padding(.leading, 4)
        }
    }

    private func dot(filled: Bool) -> some View {
        Circle()
            .fill(filled ? ink.primary : Color.clear)
            .overlay(Circle().stroke(filled ? ink.primary : ink.tertiary, lineWidth: 1))
            .frame(width: 6, height: 6)
            .padding(4)              // 点的范围大一点，好点中
            .contentShape(Rectangle())
    }
}

/// 第四个点（虚线圈）：点开选 桌面 / 置顶 / 普通（和原来的小图钉一样的菜单）
struct WindowModeDot: View {
    @ObservedObject private var s = WidgetSettings.shared
    @Environment(\.widgetReceded) private var receded
    @Environment(\.widgetDarkInk) private var darkInk
    private var ink: WidgetInk { WidgetInk(receded: receded, dark: darkInk) }
    var body: some View {
        Menu {
            Picker("固定方式", selection: Binding(get: { s.windowMode }, set: { s.windowMode = $0 })) {
                ForEach(WidgetWindowMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: "circle.dotted")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(ink.tertiary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .controlSize(.mini)
        .fixedSize()
        .scaleEffect(0.78)              // 菜单按钮的图标有最小尺寸，缩到和另外三个点一样大
        .frame(width: 14, height: 14)
        .help("固定方式：\(s.windowMode.title)（点开换）")
    }
}

/// 一行：**单词** 意思；点一下弹例句气泡
struct WordLine: View {
    let word: Word
    var size: Double = 13
    @State private var show = false
    @Environment(\.widgetReceded) private var receded
    @Environment(\.widgetDarkInk) private var darkInk
    private var ink: WidgetInk { WidgetInk(receded: receded, dark: darkInk) }

    var body: some View {
        (Text(word.text).fontWeight(.semibold).foregroundColor(ink.primary) + Text("  ")
         + Text(word.meaning).foregroundColor(ink.secondary))
            .font(.system(size: max(WidgetMetrics.minFont, size)))
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { show.toggle() }
            .popover(isPresented: $show, arrowEdge: .leading) {
                ExampleBubble(word: word, size: size)
            }
    }
}

/// 例句气泡：来源句 + 自己的句子（系统例句第二版 AI 补）
struct ExampleBubble: View {
    let word: Word
    var size: Double = 13

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let s = word.sourceSentence, !s.isEmpty {
                Highlight.text(s, words: [word.text] + word.forms)
                    .font(.system(size: size))
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(word.mySentences.indices, id: \.self) { i in
                Highlight.text(word.mySentences[i], words: [word.text] + word.forms)
                    .font(.system(size: size))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if (word.sourceSentence ?? "").isEmpty && word.mySentences.isEmpty {
                Text("还没有例句")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("在 App 里打开") { AppDelegate.shared.openMainWindow(word: word.id) }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
            }
        }
        .padding(12)
        .frame(width: 280 + (size - 13) * 14, alignment: .leading)   // 字大了气泡也跟着宽一点
    }
}

/// 把句子里的目标词加粗
enum Highlight {
    static func text(_ sentence: String, words: [String]) -> Text {
        var a = AttributedString(sentence)
        let targets = Set(words.filter { !$0.isEmpty }.map { $0.lowercased() }).sorted { $0.count > $1.count }
        for t in targets {
            var searchStart = a.startIndex
            while let r = a[searchStart...].range(of: t, options: .caseInsensitive) {
                a[r].inlinePresentationIntent = .stronglyEmphasized
                searchStart = r.upperBound
            }
        }
        return Text(a)
    }
}

/// 组件上右键的菜单
struct WidgetMenu: View {
    @ObservedObject private var s = WidgetSettings.shared
    var body: some View {
        Button("打开 WordNote") { AppDelegate.shared.openMainWindow() }
        Divider()
        Picker("固定方式", selection: Binding(get: { s.windowMode }, set: { s.windowMode = $0 })) {
            ForEach(WidgetWindowMode.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        Picker("小组件样式", selection: $s.colorStyle) {
            ForEach(0..<4) { Text(WidgetSettings.colorStyleNames[$0]).tag($0) }
        }
        Picker("尺寸", selection: $s.sizeFamily) {
            ForEach(WidgetSize.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        Picker("字体大小", selection: $s.fontSize) {
            ForEach(WidgetSettings.fontPresets, id: \.1) { Text("\($0.0)（\(Int($0.1))）").tag($0.1) }
            if !WidgetSettings.fontPresets.contains(where: { $0.1 == s.fontSize }) {
                Text("自定义（\(Int(s.fontSize))）").tag(s.fontSize)
            }
        }
        Picker("背景", selection: $s.bgStyle) {
            ForEach(0..<5) { Text(WidgetSettings.bgStyleNames[$0]).tag($0) }
        }
        Button("隐藏桌面组件") { s.widgetVisible = false }
        Toggle("在程序坞显示", isOn: $s.showInDock)
        Divider()
        Button("退出 WordNote") { NSApp.terminate(nil) }
    }
}
