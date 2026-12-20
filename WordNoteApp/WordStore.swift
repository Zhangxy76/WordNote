import Foundation
import Combine

/// 单词本里的一个词
struct Word: Codable, Identifiable, Hashable {
    var id = UUID()
    /// 显示的单词 / 短语（变形词会还原成原形，比如 studies → study）
    var text: String
    /// 组件上显示的意思（1–2 个常用义，可以在 App 里改）
    var meaning: String
    /// 意思是从哪本词典查到的
    var dictName: String?
    /// 收词时选中的原样子（比如 studies），弹出来源句时用来加粗
    var forms: [String] = []
    /// 来源句：收词时所在的那句话
    var sourceSentence: String?
    /// 在哪个 App 里收的
    var sourceApp: String?
    var addedAt: Date
    /// 最近一次遇到（收录 / 又收一次）的时间，“今天 / 昨天”按它分
    var lastSeenAt: Date
    /// 一共收了几次（又遇到一次就 +1）
    var seenCount: Int = 1
    /// 自己加的句子
    var mySentences: [String] = []
}

/// 组件的三个视图
enum ListMode: String, CaseIterable {
    case today, yesterday, all
}

final class WordStore: ObservableObject {
    static let shared = WordStore()

    @Published private(set) var words: [Word] = []

    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("WordNote", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    private var file: URL { Self.folder.appendingPathComponent("words.json") }

    private init() { load() }

    // MARK: 读写

    private func load() {
        guard let data = try? Data(contentsOf: file) else { return }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        if let list = try? dec.decode([Word].self, from: data) { words = list }
    }

    private func save() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(words) { try? data.write(to: file, options: .atomic) }
    }

    // MARK: 收词

    enum CollectResult { case added(Word), bumped(Word) }

    /// 收一个词：已经有了就不重复加，只顶到“今天”最上面
    @discardableResult
    func collect(selected raw: String, sentence: String?, app: String?, now: Date = Date()) -> CollectResult {
        let selected = TextClean.selection(raw)
        let hit = DictionaryManager.shared.quickLookup(selected)
        let text = hit?.headword ?? selected
        let key = TextClean.key(text)

        if let i = words.firstIndex(where: { TextClean.key($0.text) == key }) {
            words[i].lastSeenAt = now
            words[i].seenCount += 1
            if !words[i].forms.contains(where: { $0.caseInsensitiveCompare(selected) == .orderedSame }) {
                words[i].forms.append(selected)
            }
            // 原来没有来源句的，补上这次的
            if (words[i].sourceSentence ?? "").isEmpty, let s = sentence, !s.isEmpty {
                words[i].sourceSentence = s
                words[i].sourceApp = app
            }
            if words[i].meaning.isEmpty, let h = hit { words[i].meaning = h.short; words[i].dictName = h.dictName }
            let w = words[i]
            save()
            return .bumped(w)
        }
        let w = Word(text: text, meaning: hit?.short ?? "", dictName: hit?.dictName, forms: [selected],
                     sourceSentence: sentence, sourceApp: app, addedAt: now, lastSeenAt: now)
        words.append(w)
        save()
        return .added(w)
    }

    func update(_ w: Word) {
        guard let i = words.firstIndex(where: { $0.id == w.id }) else { return }
        words[i] = w
        save()
    }

    func delete(_ id: UUID) {
        words.removeAll { $0.id == id }
        save()
    }

    func word(_ id: UUID?) -> Word? {
        guard let id else { return nil }
        return words.first { $0.id == id }
    }

    // MARK: 分组

    /// 今天 / 昨天 / 全部；都按最近遇到的排在前面
    func list(_ mode: ListMode, now: Date = Date()) -> [Word] {
        let cal = Calendar.current
        let sorted = words.sorted { $0.lastSeenAt > $1.lastSeenAt }
        switch mode {
        case .today: return sorted.filter { cal.isDate($0.lastSeenAt, inSameDayAs: now) }
        case .yesterday:
            guard let y = cal.date(byAdding: .day, value: -1, to: now) else { return [] }
            return sorted.filter { cal.isDate($0.lastSeenAt, inSameDayAs: y) }
        case .all: return sorted
        }
    }
}

/// 处理选中文字的小工具
enum TextClean {
    static let edgePunct = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: ",.;:!?\"'()[]{}<>“”‘’«»…—–-·*_/\\|"))

    /// 选中的文字 → 去掉两头的标点和空白，中间多个空白合成一个
    static func selection(_ s: String) -> String {
        let t = s.trimmingCharacters(in: edgePunct)
        return t.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// 比较用的键：小写 + 统一弯引号
    static func key(_ s: String) -> String {
        selection(s).lowercased().replacingOccurrences(of: "’", with: "'")
    }

    /// 看起来像单词或短语吗（不是一大段话）
    static func looksLikeWord(_ s: String) -> Bool {
        let t = selection(s)
        guard !t.isEmpty, t.count <= 60 else { return false }
        guard t.split(separator: " ").count <= 6 else { return false }
        return t.unicodeScalars.contains { CharacterSet.letters.contains($0) }
    }
}
