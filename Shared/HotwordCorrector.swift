import Foundation

/// 用户词库（热词）工具：解析词条、按拼音把识别结果里的同音错字纠正成词库里的写法。
enum HotwordCorrector {

    /// 是否是汉字（CJK 统一表意文字及扩展 A）
    static func isCJK(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first else { return false }
        return (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
    }

    /// 词库文本按常见分隔符（换行、逗号、顿号、空格、分号、竖线）拆成词条列表，去重、去空。
    /// 只保留含汉字的词条（讯飞等导出的词库带拼音列/数字列，那些英文拼音 token 会被自动丢掉，避免误替换）。
    static func parse(_ raw: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",，、;；\n\r\t |")
        var seen = Set<String>()
        var out: [String] = []
        for part in raw.components(separatedBy: separators) {
            let w = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !w.isEmpty, w.count <= 12, w.contains(where: { isCJK($0) }), !seen.contains(w) else { continue }
            seen.insert(w)
            out.append(w)
        }
        return out
    }

    /// 单字/词的无声调拼音（只保留字母数字，小写）。
    private static func pinyin(_ text: String) -> String {
        var s = text
        if let t = s.applyingTransform(.mandarinToLatin, reverse: false) {
            s = t
        }
        s = s.applyingTransform(.stripDiacritics, reverse: false) ?? s
        return String(s.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) })
    }

    /// 把识别结果里与词库词条「同音」的字串替换成词库里的写法（例如识别成“张珊”→ 词库“张三”）。
    /// 已经是词库原词的不动；只处理 2~8 个汉字、能转出拼音的词条。
    static func correct(_ text: String, hotwords: [String]) -> String {
        guard !text.isEmpty, !hotwords.isEmpty else { return text }
        let chars = Array(text)
        guard !chars.isEmpty else { return text }
        let charPy: [String] = chars.map { pinyin(String($0)) }

        struct Entry {
            let word: String
            let length: Int
            let joined: String
        }
        var entries: [Entry] = []
        for w in hotwords {
            let ws = Array(w)
            guard ws.count >= 2, ws.count <= 8, ws.allSatisfy({ isCJK($0) }) else { continue }
            let py = ws.map { pinyin(String($0)) }
            // 每个字都能转出非空拼音才用
            guard py.allSatisfy({ !$0.isEmpty }) else { continue }
            entries.append(Entry(word: w, length: ws.count, joined: py.joined()))
        }
        guard !entries.isEmpty else { return text }

        var result = ""
        result.reserveCapacity(text.count)
        var i = 0
        while i < chars.count {
            var matched = false
            for e in entries {
                let len = e.length
                if i + len <= chars.count {
                    let sub = String(chars[i..<(i + len)])
                    if sub == e.word {
                        result += e.word
                        i += len
                        matched = true
                        break
                    }
                    let subPy = charPy[i..<(i + len)].joined()
                    if !subPy.isEmpty && subPy == e.joined {
                        result += e.word
                        i += len
                        matched = true
                        break
                    }
                }
            }
            if !matched {
                result.append(chars[i])
                i += 1
            }
        }
        return result
    }
}
