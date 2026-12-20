import Foundation
import Combine
import SwiftData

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

/// 数据库里存的一条（字段和 Word 一一对应）
@Model
final class WordRecord {
    @Attribute(.unique) var id: UUID
    var text: String
    var meaning: String
    var dictName: String?
    var forms: [String]
    var sourceSentence: String?
    var sourceApp: String?
    var addedAt: Date
    var lastSeenAt: Date
    var seenCount: Int
    var mySentences: [String]

    init(_ w: Word) {
        id = w.id; text = w.text; meaning = w.meaning; dictName = w.dictName; forms = w.forms
        sourceSentence = w.sourceSentence; sourceApp = w.sourceApp; addedAt = w.addedAt
        lastSeenAt = w.lastSeenAt; seenCount = w.seenCount; mySentences = w.mySentences
    }

    func apply(_ w: Word) {
        text = w.text; meaning = w.meaning; dictName = w.dictName; forms = w.forms
        sourceSentence = w.sourceSentence; sourceApp = w.sourceApp; addedAt = w.addedAt
        lastSeenAt = w.lastSeenAt; seenCount = w.seenCount; mySentences = w.mySentences
    }

    var word: Word {
        Word(id: id, text: text, meaning: meaning, dictName: dictName, forms: forms,
             sourceSentence: sourceSentence, sourceApp: sourceApp, addedAt: addedAt,
             lastSeenAt: lastSeenAt, seenCount: seenCount, mySentences: mySentences)
    }
}

/// 组件的三个视图
enum ListMode: String, CaseIterable {
    case today, yesterday, all
}

final class WordStore: ObservableObject {
    static let shared = WordStore()

    @Published private(set) var words: [Word] = []

    /// 数据文件夹。测试时可以用环境变量 WORDNOTE_DATA_DIR 指到别的地方，不碰真数据
    static var folder: URL {
        let dir: URL
        if let custom = ProcessInfo.processInfo.environment["WORDNOTE_DATA_DIR"], !custom.isEmpty {
            dir = URL(fileURLWithPath: custom, isDirectory: true)
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            dir = base.appendingPathComponent("WordNote", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    /// SwiftData 数据库（底层是 SQLite）
    static var storeFile: URL { folder.appendingPathComponent("words.store") }
    /// 老版本的 JSON 文件：第一次打开新版时自动导进数据库，然后改名成 words.json.bak 留作备份
    private var jsonFile: URL { Self.folder.appendingPathComponent("words.json") }

    private var context: ModelContext?

    private init() {
        do {
            let config = ModelConfiguration(url: Self.storeFile)
            let container = try ModelContainer(for: WordRecord.self, configurations: config)
            let ctx = ModelContext(container)
            ctx.autosaveEnabled = false          // 每次改完马上自己存，不等系统
            context = ctx
        } catch {
            // 数据库打不开（极少见）：退回老的 JSON 文件，保证词不丢
            Diag.log("SwiftData open failed: \(error) → fallback JSON")
            context = nil
        }
        load()
    }

    // MARK: 读写

    private func load() {
        guard let ctx = context else { words = loadJSON() ?? []; return }
        let records = (try? ctx.fetch(FetchDescriptor<WordRecord>())) ?? []
        words = records.map(\.word)
        if records.isEmpty { migrateFromJSON() }
    }

    /// 老版本的 words.json → 数据库（只在数据库是空的时候做一次）
    private func migrateFromJSON() {
        guard let ctx = context, let list = loadJSON(), !list.isEmpty else { return }
        for w in list { ctx.insert(WordRecord(w)) }
        do {
            try ctx.save()
            words = list
            let bak = Self.folder.appendingPathComponent("words.json.bak")
            try? FileManager.default.removeItem(at: bak)
            try? FileManager.default.moveItem(at: jsonFile, to: bak)
            Diag.log("migrated \(list.count) words from words.json")
        } catch {
            ctx.rollback()
            Diag.log("migration failed: \(error)")
        }
    }

    private func loadJSON() -> [Word]? {
        guard let data = try? Data(contentsOf: jsonFile) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try? dec.decode([Word].self, from: data)
    }

    private func saveJSON() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(words) { try? data.write(to: jsonFile, options: .atomic) }
    }

    private func record(_ id: UUID) -> WordRecord? {
        guard let ctx = context else { return nil }
        var d = FetchDescriptor<WordRecord>(predicate: #Predicate { $0.id == id })
        d.fetchLimit = 1
        return try? ctx.fetch(d).first
    }

    /// 存一个词（新加或改过的）：数据库里只写这一条
    private func persist(_ w: Word) {
        guard let ctx = context else { saveJSON(); return }
        if let r = record(w.id) { r.apply(w) } else { ctx.insert(WordRecord(w)) }
        do { try ctx.save() } catch { Diag.log("save failed: \(error)") }
    }

    private func persistDelete(_ id: UUID) {
        guard let ctx = context else { saveJSON(); return }
        if let r = record(id) { ctx.delete(r) }
        do { try ctx.save() } catch { Diag.log("delete failed: \(error)") }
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
            persist(w)
            return .bumped(w)
        }
        let w = Word(text: text, meaning: hit?.short ?? "", dictName: hit?.dictName, forms: [selected],
                     sourceSentence: sentence, sourceApp: app, addedAt: now, lastSeenAt: now)
        words.append(w)
        persist(w)
        return .added(w)
    }

    func update(_ w: Word) {
        guard let i = words.firstIndex(where: { $0.id == w.id }) else { return }
        words[i] = w
        persist(w)
    }

    func delete(_ id: UUID) {
        words.removeAll { $0.id == id }
        persistDelete(id)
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
