import Foundation
import SQLite3
import Combine

/// 很薄的一层 SQLite 包装
final class SQLiteDB {
    private(set) var db: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init?(path: String, readOnly: Bool) {
        let flags = readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        if sqlite3_open_v2(path, &db, flags | SQLITE_OPEN_FULLMUTEX, nil) != SQLITE_OK {
            sqlite3_close(db); return nil
        }
    }
    deinit { sqlite3_close(db) }

    @discardableResult
    func exec(_ sql: String) -> Bool { sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK }

    func query(_ sql: String, _ args: [String] = []) -> [[String?]] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        for (i, a) in args.enumerated() { sqlite3_bind_text(stmt, Int32(i + 1), a, -1, Self.transient) }
        var rows: [[String?]] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let n = sqlite3_column_count(stmt)
            rows.append((0..<n).map { c in
                sqlite3_column_text(stmt, c).map { String(cString: $0) }
            })
        }
        return rows
    }

    /// 批量插入用：准备一次，反复绑定执行
    func prepare(_ sql: String) -> OpaquePointer? {
        var stmt: OpaquePointer?
        return sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK ? stmt : nil
    }
    static func bind(_ stmt: OpaquePointer?, _ args: [String]) {
        sqlite3_reset(stmt)
        for (i, a) in args.enumerated() { sqlite3_bind_text(stmt, Int32(i + 1), a, -1, transient) }
        sqlite3_step(stmt)
    }
}

/// 一本词典
struct DictSource: Codable, Identifiable, Hashable {
    enum Kind: String, Codable { case builtin, mdx, text }
    var id: String
    var name: String
    var kind: Kind
    /// 导入的词库转成的数据库文件名（在 dicts 文件夹里）；内置词典为空
    var file: String?
    var enabled: Bool = true
    var entryCount: Int = 0

    static let builtinID = "builtin.ecdict"
}

/// 查到的一条
struct DictHit: Identifiable {
    var id: String { dictID + headword }
    let dictID: String
    let dictName: String
    /// 词典里的词头（变形词还原后的原形）
    let headword: String
    /// 组件上显示的短意思
    let short: String
    /// 完整内容（内置 / 文本词库是纯文字，MDict 是 HTML）
    let full: String
    let isHTML: Bool
}

final class DictionaryManager: ObservableObject {
    static let shared = DictionaryManager()

    @Published private(set) var sources: [DictSource] = []
    @Published var importing: String?     // 正在导入的文件名（显示进度用）

    private var dbs: [String: SQLiteDB] = [:]
    private let builtinDB: SQLiteDB?

    static var dictFolder: URL {
        let dir = WordStore.folder.appendingPathComponent("dicts", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    private var listFile: URL { Self.dictFolder.appendingPathComponent("dicts.json") }

    private init() {
        if let url = Bundle.main.url(forResource: "ecdict", withExtension: "db") {
            builtinDB = SQLiteDB(path: url.path, readOnly: true)
        } else { builtinDB = nil }
        load()
    }

    // MARK: 列表

    private func load() {
        if let data = try? Data(contentsOf: listFile),
           let list = try? JSONDecoder().decode([DictSource].self, from: data) {
            sources = list
        }
        if !sources.contains(where: { $0.kind == .builtin }) {
            sources.append(DictSource(id: DictSource.builtinID, name: "简明英汉（内置 ECDICT）", kind: .builtin, file: nil))
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(sources) { try? data.write(to: listFile, options: .atomic) }
    }

    func setEnabled(_ id: String, _ on: Bool) {
        guard let i = sources.firstIndex(where: { $0.id == id }) else { return }
        sources[i].enabled = on; save()
    }

    func move(_ id: String, by delta: Int) {
        guard let i = sources.firstIndex(where: { $0.id == id }) else { return }
        let j = i + delta
        guard sources.indices.contains(j) else { return }
        sources.swapAt(i, j); save()
    }

    func rename(_ id: String, _ name: String) {
        guard let i = sources.firstIndex(where: { $0.id == id }), !name.isEmpty else { return }
        sources[i].name = name; save()
    }

    func remove(_ id: String) {
        guard let i = sources.firstIndex(where: { $0.id == id }), sources[i].kind != .builtin else { return }
        if let f = sources[i].file { try? FileManager.default.removeItem(at: Self.dictFolder.appendingPathComponent(f)) }
        dbs[id] = nil
        sources.remove(at: i); save()
    }

    func add(_ s: DictSource) {
        sources.insert(s, at: 0)   // 新导入的放最前面（最优先），不想要可以往下挪
        save()
    }

    private func db(for s: DictSource) -> SQLiteDB? {
        if s.kind == .builtin { return builtinDB }
        if let d = dbs[s.id] { return d }
        guard let f = s.file else { return nil }
        let d = SQLiteDB(path: Self.dictFolder.appendingPathComponent(f).path, readOnly: true)
        dbs[s.id] = d
        return d
    }

    // MARK: 查词

    /// 原形：看内置词典的变形表（running → run，studies → study）。
    /// 只在这个词本身就是“变形”时才还原：词典里写着“study的复数 / go的过去式”，或者是动词的 -ing / -ed 形式。
    /// 这样 better、data、means、leaves（树叶）这类本身有意思的词保持原样。
    func lemma(_ word: String) -> String? {
        guard let row = builtinDB?.query("SELECT ex, tr FROM dict WHERE word = ? LIMIT 1", [word]).first,
              let ex = row[0] ?? nil else { return nil }
        let tr = (row[1] ?? nil) ?? ""
        var lemma: String?, types = ""
        for part in ex.split(separator: "/") {
            if part.hasPrefix("0:") { lemma = String(part.dropFirst(2)) }
            if part.hasPrefix("1:") { types = String(part.dropFirst(2)) }
        }
        guard let l = lemma, !l.isEmpty, l.lowercased() != word.lowercased() else { return nil }
        let mentions = tr.range(of: l + "的", options: .caseInsensitive) != nil || tr.contains("复数")
        let verbForm = !types.isEmpty && types.allSatisfy { "pdi".contains($0) }
        return (mentions || verbForm) ? l : nil
    }

    /// 在一本词典里查（查不到就试原形）
    func lookup(_ word: String, in s: DictSource) -> DictHit? {
        guard let db = db(for: s) else { return nil }
        var candidates: [String] = []
        if let l = lemma(word) { candidates.append(l) }   // 变形词优先查原形
        candidates.append(word)
        if word != word.lowercased() { candidates.append(word.lowercased()) }
        for c in candidates {
            switch s.kind {
            case .builtin:
                if let row = db.query("SELECT word, tr FROM dict WHERE word = ? LIMIT 1", [c]).first,
                   let head = row[0] ?? nil, let tr = row[1] ?? nil {
                    return DictHit(dictID: s.id, dictName: s.name, headword: head,
                                   short: Meaning.short(fromPlain: tr), full: tr, isHTML: false)
                }
            case .mdx, .text:
                if let row = db.query("SELECT word, def FROM entries WHERE word = ? LIMIT 1", [c]).first,
                   let head = row[0] ?? nil, var def = row[1] ?? nil {
                    // MDict 的跳转：@@@LINK=别的词
                    var hops = 0
                    while def.hasPrefix("@@@LINK="), hops < 3 {
                        let target = def.dropFirst(8).trimmingCharacters(in: .whitespacesAndNewlines)
                        guard let r = db.query("SELECT def FROM entries WHERE word = ? LIMIT 1", [target]).first,
                              let d = r[0] ?? nil else { break }
                        def = d; hops += 1
                    }
                    let html = s.kind == .mdx
                    let short = html ? Meaning.short(fromHTML: def, headword: head) : Meaning.short(fromPlain: def)
                    return DictHit(dictID: s.id, dictName: s.name, headword: head, short: short, full: def, isHTML: html)
                }
            }
        }
        return nil
    }

    /// 收词时用：按顺序查，第一本查到的就用它
    func quickLookup(_ word: String) -> DictHit? {
        for s in sources where s.enabled {
            if let h = lookup(word, in: s), !h.short.isEmpty { return h }
        }
        return nil
    }

    /// 详情页用：所有开着的词典都查一遍
    func lookupAll(_ word: String) -> [DictHit] {
        sources.filter(\.enabled).compactMap { lookup(word, in: $0) }
    }
}

/// 把词典里的一大段意思压成组件上的一小行（最常用 1–2 个意思）
enum Meaning {
    private static let posPrefix = try! NSRegularExpression(
        pattern: #"^\s*((?:[a-z]{1,6}\.\s*(?:&\s*)?)+|\[[^\]]{1,8}\]\s*)"#, options: [.caseInsensitive])
    private static let paren = try! NSRegularExpression(pattern: #"[（(][^）)]*[）)]"#)

    static func short(fromPlain text: String) -> String {
        let lines = text.replacingOccurrences(of: "\\n", with: "\n")
            .split(whereSeparator: \.isNewline).map { String($0) }
        // 优先找带中文的那一行
        let line = lines.first(where: { hasCJK($0) }) ?? lines.first ?? ""
        return squeeze(line)
    }

    static func short(fromHTML html: String, headword: String) -> String {
        let text = HTMLText.plain(html)
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0.caseInsensitiveCompare(headword) != .orderedSame }
        if let cn = lines.first(where: { hasCJK($0) }) {
            // 一行里只留中文开始的那段（前面常是音标、英文释义）
            var s = cn
            if let r = s.unicodeScalars.firstIndex(where: { isCJK($0) }) {
                let idx = r.samePosition(in: s) ?? s.startIndex
                let before = s[s.startIndex..<idx]
                // 前面是词性（n. / adj.）就留着让 squeeze 去掉；是别的英文就丢掉
                if before.count > 12 { s = String(s[idx...]) }
            }
            return squeeze(s)
        }
        let first = lines.first ?? ""
        return first.count > 40 ? String(first.prefix(40)) + "…" : first
    }

    /// 去掉词性、括号说明，只留前两个意思
    static func squeeze(_ line: String) -> String {
        var s = line.trimmingCharacters(in: .whitespaces)
        for _ in 0..<2 {
            let ns = s as NSString
            if let m = posPrefix.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)), m.range.location == 0 {
                s = ns.substring(from: m.range.length)
            }
        }
        s = paren.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: "")
        let parts = s.components(separatedBy: CharacterSet(charactersIn: ",，;；、"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        var out = parts.prefix(2).joined(separator: "，")
        if out.count > 24 { out = String(out.prefix(24)) + "…" }
        return out
    }

    static func isCJK(_ u: Unicode.Scalar) -> Bool { (0x4E00...0x9FFF).contains(u.value) || (0x3400...0x4DBF).contains(u.value) }
    static func hasCJK(_ s: String) -> Bool { s.unicodeScalars.contains(where: isCJK) }
}

/// HTML → 纯文字（块级标签换成换行）
enum HTMLText {
    private static let block = try! NSRegularExpression(
        pattern: #"<\s*(br|/p|/div|/li|/h[1-6]|/tr|/dd|/dt|hr)[^>]*>"#, options: [.caseInsensitive])
    private static let drop = try! NSRegularExpression(
        pattern: #"<(script|style)[^>]*>[\s\S]*?</\1>"#, options: [.caseInsensitive])
    private static let tag = try! NSRegularExpression(pattern: #"<[^>]+>"#)

    static func plain(_ html: String) -> String {
        var s = html
        func rep(_ re: NSRegularExpression, _ t: String) {
            s = re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: t)
        }
        rep(drop, ""); rep(block, "\n"); rep(tag, "")
        let ents = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'"]
        for (k, v) in ents { s = s.replacingOccurrences(of: k, with: v) }
        return s
    }
}
