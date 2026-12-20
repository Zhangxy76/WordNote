import Foundation
import Compression
import SQLite3

/// 导入自己下载的词库：MDict（.mdx）和文本词表（.txt / .csv / .tsv）
/// 导入时整本转成本地 SQLite（dicts 文件夹里），以后查词就很快
enum DictImporter {
    enum ImportError: LocalizedError {
        case message(String)
        var errorDescription: String? { if case .message(let m) = self { return m }; return nil }
    }

    /// 后台导入，完成后回主线程
    static func importFile(_ url: URL, completion: @escaping (Result<DictSource, Error>) -> Void) {
        DictionaryManager.shared.importing = url.lastPathComponent
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try run(url) }
            DispatchQueue.main.async {
                DictionaryManager.shared.importing = nil
                if case .success(let s) = result { DictionaryManager.shared.add(s) }
                completion(result)
            }
        }
    }

    static func run(_ url: URL) throws -> DictSource {
        let id = UUID().uuidString
        let fileName = id + ".db"
        let dbURL = DictionaryManager.dictFolder.appendingPathComponent(fileName)
        guard let db = SQLiteDB(path: dbURL.path, readOnly: false) else { throw ImportError.message("建不了词库文件") }
        db.exec("PRAGMA journal_mode=OFF; PRAGMA synchronous=OFF;")
        db.exec("CREATE TABLE entries(word TEXT NOT NULL COLLATE NOCASE, def TEXT NOT NULL)")
        db.exec("BEGIN")
        let stmt = db.prepare("INSERT INTO entries(word, def) VALUES(?, ?)")
        var count = 0
        let add: (String, String) -> Void = { w, d in
            let word = w.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty, !d.isEmpty else { return }
            SQLiteDB.bind(stmt, [word, d]); count += 1
        }
        let ext = url.pathExtension.lowercased()
        var name = url.deletingPathExtension().lastPathComponent
        var kind: DictSource.Kind = .text
        do {
            if ext == "mdx" {
                kind = .mdx
                let title = try MDictReader.read(url, each: add)
                if let t = title, !t.isEmpty, t.count < 40, !t.contains("<"), t.lowercased() != "title (no html code allowed)" {
                    name = t
                }
            } else {
                try readText(url, each: add)
            }
        } catch {
            sqlite3_finalize(stmt); db.exec("ROLLBACK")
            try? FileManager.default.removeItem(at: dbURL)
            throw error
        }
        sqlite3_finalize(stmt)
        db.exec("COMMIT")
        db.exec("CREATE INDEX idx_word ON entries(word COLLATE NOCASE)")
        guard count > 0 else {
            try? FileManager.default.removeItem(at: dbURL)
            throw ImportError.message("这个文件里没读出词条。文本词表要每行“单词 + Tab 或逗号 + 意思”。")
        }
        return DictSource(id: id, name: name, kind: kind, file: fileName, enabled: true, entryCount: count)
    }

    /// 文本词表：每行 单词<Tab>意思 或 单词,意思（第一个分隔符前是单词）
    static func readText(_ url: URL, each: (String, String) -> Void) throws {
        let data = try Data(contentsOf: url)
        let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) ?? String(data: data, encoding: gb) else {
            throw ImportError.message("读不出这个文件的文字编码（试试另存为 UTF-8）")
        }
        for line in text.split(whereSeparator: \.isNewline) {
            let l = line.hasPrefix("\u{FEFF}") ? line.dropFirst() : Substring(line)
            let sep: Character? = l.contains("\t") ? "\t" : (l.contains(",") ? "," : (l.contains("，") ? "，" : nil))
            guard let sep, let i = l.firstIndex(of: sep) else { continue }
            let w = String(l[..<i]).trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            let d = String(l[l.index(after: i)...]).trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            each(w, d.replacingOccurrences(of: "\\n", with: "\n"))
        }
    }
}

/// MDict .mdx 读取（支持 1.2 / 2.0 版，不压缩 / zlib 压缩，词头索引加密（Encrypted=2））
/// 不支持：LZO 压缩的老词库、要注册码的加密词库（Encrypted=1）
enum MDictReader {
    typealias E = DictImporter.ImportError

    /// 读出每个词条交给 each，返回词库标题
    static func read(_ url: URL, each: (String, String) -> Void) throws -> String? {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        var r = ByteReader(data)

        // 头：长度（大端）+ UTF-16LE 的 XML 属性
        let headerLen = Int(try r.u32be())
        let headerBytes = try r.bytes(headerLen)
        _ = try r.bytes(4)  // adler32
        guard let header = String(data: headerBytes, encoding: .utf16LittleEndian) else { throw E.message("不是 MDict 词库文件") }
        let attrs = parseAttrs(header)
        let version = Double(attrs["GeneratedByEngineVersion"] ?? "2.0") ?? 2.0
        let encrypted = Int(attrs["Encrypted"] ?? "0") ?? (attrs["Encrypted"]?.lowercased() == "yes" ? 1 : 0)
        if encrypted & 1 != 0 { throw E.message("这本词库是加密的（需要注册码），暂时不支持") }
        let v2 = version >= 2.0
        let enc = encoding(attrs["Encoding"] ?? "", v2: v2)
        let utf16 = enc == .utf16LittleEndian

        func num() throws -> Int { v2 ? Int(try r.u64be()) : Int(try r.u32be()) }

        // ---- 词头部分 ----
        let numKeyBlocks = try num()
        _ = try num()                                  // 词条数
        if v2 { _ = try num() }                        // 索引解压后大小
        let keyInfoSize = try num()
        let keyBlocksSize = try num()
        if v2 { _ = try r.bytes(4) }                   // adler32
        var keyInfo = try r.bytes(keyInfoSize)
        if v2 {
            if encrypted & 2 != 0 { keyInfo = decryptKeyInfo(keyInfo) }
            keyInfo = try decompress(keyInfo, expected: nil)
        }
        // 每个词头块的压缩大小
        var compSizes: [Int] = []
        var ir = ByteReader(keyInfo)
        let termWidth = v2 ? (utf16 ? 2 : 1) : 0
        let charWidth = utf16 ? 2 : 1
        for _ in 0..<numKeyBlocks {
            _ = v2 ? try ir.u64be() : UInt64(try ir.u32be())              // 块里词条数
            let firstLen = v2 ? Int(try ir.u16be()) : Int(try ir.u8())
            _ = try ir.bytes(firstLen * charWidth + termWidth)
            let lastLen = v2 ? Int(try ir.u16be()) : Int(try ir.u8())
            _ = try ir.bytes(lastLen * charWidth + termWidth)
            let comp = v2 ? Int(try ir.u64be()) : Int(try ir.u32be())
            _ = v2 ? try ir.u64be() : UInt64(try ir.u32be())              // 解压后大小
            compSizes.append(comp)
        }
        // 词头块：每个词条 = 记录偏移 + 词头文字（以 0 结尾）
        var keys: [(offset: Int, word: String)] = []
        let keyStart = r.pos
        for size in compSizes {
            let block = try decompress(try r.bytes(size), expected: nil)
            var br = ByteReader(block)
            while !br.atEnd {
                let off = v2 ? Int(try br.u64be()) : Int(try br.u32be())
                let textBytes = try br.readTerminated(width: utf16 ? 2 : 1)
                keys.append((off, String(data: textBytes, encoding: enc) ?? ""))
            }
        }
        r.pos = keyStart + keyBlocksSize

        // ---- 内容部分 ----
        let numRecordBlocks = try num()
        _ = try num()
        _ = try num()        // 索引大小
        _ = try num()        // 内容总大小
        var recordSizes: [(comp: Int, decomp: Int)] = []
        for _ in 0..<numRecordBlocks { recordSizes.append((try num(), try num())) }

        keys.sort { $0.offset < $1.offset }
        var k = 0
        var blockStart = 0
        for (comp, decomp) in recordSizes {
            let block = try decompress(try r.bytes(comp), expected: decomp)
            let blockEnd = blockStart + block.count
            while k < keys.count, keys[k].offset < blockEnd {
                let start = keys[k].offset - blockStart
                let next = k + 1 < keys.count ? keys[k + 1].offset : blockEnd
                let end = min(next, blockEnd) - blockStart
                if start >= 0, end > start {
                    var slice = block.subdata(in: start..<end)
                    while let last = slice.last, last == 0 { slice.removeLast() }
                    let text = String(data: slice, encoding: enc) ?? String(decoding: slice, as: UTF8.self)
                    each(keys[k].word, text.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                k += 1
            }
            blockStart = blockEnd
        }
        return attrs["Title"]
    }

    static func parseAttrs(_ header: String) -> [String: String] {
        var out: [String: String] = [:]
        let re = try! NSRegularExpression(pattern: #"(\w+)="((?:.|\n)*?)""#)
        let ns = header as NSString
        for m in re.matches(in: header, range: NSRange(location: 0, length: ns.length)) {
            out[ns.substring(with: m.range(at: 1))] = ns.substring(with: m.range(at: 2))
        }
        return out
    }

    static func encoding(_ name: String, v2: Bool) -> String.Encoding {
        switch name.uppercased() {
        case "UTF-16", "UTF16": return .utf16LittleEndian
        case "GBK", "GB2312", "GB18030":
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        case "BIG5":
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5.rawValue)))
        case "": return .utf8
        default: return .utf8
        }
    }

    /// 压缩块：4 字节类型 + 4 字节校验 + 数据
    static func decompress(_ block: Data, expected: Int?) throws -> Data {
        guard block.count >= 8 else { throw E.message("词库文件不完整") }
        let type = block[block.startIndex]
        let payload = block.subdata(in: (block.startIndex + 8)..<block.endIndex)
        switch type {
        case 0: return payload
        case 2: return try inflate(payload, expected: expected)
        case 1: throw E.message("这本词库用的是 LZO 压缩（老格式），暂时不支持")
        default: throw E.message("不认识的压缩方式")
        }
    }

    /// zlib：跳过 2 字节头，用系统的解压（raw deflate）
    static func inflate(_ data: Data, expected: Int?) throws -> Data {
        guard data.count > 2 else { return Data() }
        let src = data.subdata(in: (data.startIndex + 2)..<data.endIndex)
        var cap = max(expected ?? src.count * 6, 1024)
        while true {
            var out = Data(count: cap)
            let n = out.withUnsafeMutableBytes { dst in
                src.withUnsafeBytes { s in
                    compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, cap,
                                              s.bindMemory(to: UInt8.self).baseAddress!, src.count, nil, COMPRESSION_ZLIB)
                }
            }
            if n == 0 { throw E.message("词库解压失败") }
            if n < cap || expected != nil { out.count = n; return out }
            cap *= 4    // 可能没装下，放大再来
        }
    }

    /// 词头索引的加密（Encrypted=2）：key = RIPEMD128(校验 4 字节 + 0x3695)
    static func decryptKeyInfo(_ info: Data) -> Data {
        var b = [UInt8](info)
        guard b.count > 8 else { return info }
        let key = RIPEMD128.hash(Array(b[4..<8]) + [0x95, 0x36, 0x00, 0x00])
        var prev: UInt8 = 0x36
        for i in 8..<b.count {
            let c = b[i]
            var t = (c >> 4) | (c << 4)
            t = t ^ prev ^ UInt8((i - 8) & 0xff) ^ key[(i - 8) % key.count]
            prev = c
            b[i] = t
        }
        return Data(b)
    }
}

/// 顺序读字节
struct ByteReader {
    let data: Data
    var pos: Int
    init(_ d: Data) { data = d; pos = d.startIndex }
    var atEnd: Bool { pos >= data.endIndex }

    mutating func bytes(_ n: Int) throws -> Data {
        guard n >= 0, pos + n <= data.endIndex else { throw DictImporter.ImportError.message("词库文件不完整") }
        defer { pos += n }
        return data.subdata(in: pos..<(pos + n))
    }
    mutating func u8() throws -> UInt8 { try bytes(1).first! }
    mutating func u16be() throws -> UInt16 { try bytes(2).reduce(0) { $0 << 8 | UInt16($1) } }
    mutating func u32be() throws -> UInt32 { try bytes(4).reduce(0) { $0 << 8 | UInt32($1) } }
    mutating func u64be() throws -> UInt64 { try bytes(8).reduce(0) { $0 << 8 | UInt64($1) } }

    /// 读到 0 结尾（UTF-16 是两个 0，按 2 字节对齐）
    mutating func readTerminated(width: Int) throws -> Data {
        var i = pos
        while i + width <= data.endIndex {
            if width == 1 ? data[i] == 0 : (data[i] == 0 && data[i + 1] == 0) {
                let d = data.subdata(in: pos..<i)
                pos = i + width
                return d
            }
            i += width
        }
        let d = data.subdata(in: pos..<data.endIndex)
        pos = data.endIndex
        return d
    }
}

/// RIPEMD-128（MDict 词头解密要用）
enum RIPEMD128 {
    private static let rl: [Int] = [
        0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,
        7,4,13,1,10,6,15,3,12,0,9,5,2,14,11,8,
        3,10,14,4,9,15,8,1,2,7,0,6,13,11,5,12,
        1,9,11,10,0,8,12,4,13,3,7,15,14,5,6,2]
    private static let rr: [Int] = [
        5,14,7,0,9,2,11,4,13,6,15,8,1,10,3,12,
        6,11,3,7,0,13,5,10,14,15,8,12,4,9,1,2,
        15,5,1,3,7,14,6,9,11,8,12,2,10,0,4,13,
        8,6,4,1,3,11,15,0,5,12,2,13,9,7,10,14]
    private static let sl: [UInt32] = [
        11,14,15,12,5,8,7,9,11,13,14,15,6,7,9,8,
        7,6,8,13,11,9,7,15,7,12,15,9,11,7,13,12,
        11,13,6,7,14,9,13,15,14,8,13,6,5,12,7,5,
        11,12,14,15,14,15,9,8,9,14,5,6,8,6,5,12]
    private static let sr: [UInt32] = [
        8,9,9,11,13,15,15,5,7,7,8,11,14,14,12,6,
        9,13,15,7,12,8,9,11,7,7,12,7,6,15,13,11,
        9,7,15,11,8,6,6,14,12,13,5,14,13,13,7,5,
        15,5,8,11,14,14,6,14,6,9,12,9,12,5,15,8]
    private static let kl: [UInt32] = [0, 0x5A827999, 0x6ED9EBA1, 0x8F1BBCDC]
    private static let kr: [UInt32] = [0x50A28BE6, 0x5C4DD124, 0x6D703EF3, 0]

    private static func rol(_ x: UInt32, _ n: UInt32) -> UInt32 { (x << n) | (x >> (32 - n)) }
    private static func f(_ j: Int, _ x: UInt32, _ y: UInt32, _ z: UInt32) -> UInt32 {
        switch j {
        case 0: return x ^ y ^ z
        case 1: return (x & y) | (~x & z)
        case 2: return (x | ~y) ^ z
        default: return (x & z) | (y & ~z)
        }
    }

    static func hash(_ message: [UInt8]) -> [UInt8] {
        var msg = message
        let bitLen = UInt64(message.count) * 8
        msg.append(0x80)
        while msg.count % 64 != 56 { msg.append(0) }
        for i in 0..<8 { msg.append(UInt8((bitLen >> (8 * UInt64(i))) & 0xff)) }
        var h: [UInt32] = [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476]
        for chunk in stride(from: 0, to: msg.count, by: 64) {
            var x = [UInt32](repeating: 0, count: 16)
            for i in 0..<16 {
                let b = chunk + i * 4
                x[i] = UInt32(msg[b]) | UInt32(msg[b+1]) << 8 | UInt32(msg[b+2]) << 16 | UInt32(msg[b+3]) << 24
            }
            var (a, b, c, d) = (h[0], h[1], h[2], h[3])
            var (a2, b2, c2, d2) = (h[0], h[1], h[2], h[3])
            for i in 0..<64 {
                let j = i / 16
                var t = rol(a &+ f(j, b, c, d) &+ x[rl[i]] &+ kl[j], sl[i])
                (a, d, c, b) = (d, c, b, t)
                t = rol(a2 &+ f(3 - j, b2, c2, d2) &+ x[rr[i]] &+ kr[j], sr[i])
                (a2, d2, c2, b2) = (d2, c2, b2, t)
            }
            let t = h[1] &+ c &+ d2
            h[1] = h[2] &+ d &+ a2
            h[2] = h[3] &+ a &+ b2
            h[3] = h[0] &+ b &+ c2
            h[0] = t
        }
        var out: [UInt8] = []
        for v in h { for i in 0..<4 { out.append(UInt8((v >> (8 * UInt32(i))) & 0xff)) } }
        return out
    }
}
