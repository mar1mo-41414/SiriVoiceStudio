import Foundation

/// 長文を、合成 1 回分の短い塊に分ける。中止の反応を速くし、メモリの使用量を抑えるため。
struct TextChunk: Equatable {
    enum Boundary { case sentence, clause, none }
    var text: String
    /// この塊の終わり方。つなぐときに補う間の長さを決める。
    var boundary: Boundary
}

enum TextSplitter {
    static let maximumLength = 200
    private static let terminators: Set<Character> = ["。", "！", "？", "!", "?", "．", "…", "\n", "\r\n"]
    private static let closers: Set<Character> = ["」", "』", "）", ")", "】", "”", "\"", "’", "'"]
    private static let clauses: Set<Character> = ["、", "，", ",", "；", ";", "：", ":", " ", "　"]

    static func endsSentence(_ text: String) -> Bool {
        var rest = Substring(text)
        while let c = rest.last, c.isWhitespace && !c.isNewline || closers.contains(c) { rest.removeLast() }
        guard let c = rest.last else { return false }
        return terminators.contains(c) || c == "."
    }

    static func split(_ text: String, limit: Int = maximumLength) -> [TextChunk] {
        var result: [TextChunk] = [], current = ""
        var count = 0
        func flush() {
            let t = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { result.append(TextChunk(text: t, boundary: .sentence)) }
            current = ""; count = 0
        }
        for sentence in sentences(text) {
            let n = sentence.count
            if count + n > limit { flush() }
            if n > limit { result += splitLong(sentence, limit: limit) } else { current += sentence; count += n }
        }
        flush()
        if let last = result.indices.last, !endsSentence(text) { result[last].boundary = .none }
        return result
    }

    private static func sentences(_ text: String) -> [String] {
        let c = Array(text)
        var out: [String] = [], start = 0, i = 0
        while i < c.count {
            let dot = c[i] == "." && (i + 1 == c.count || c[i + 1].isWhitespace)
            if terminators.contains(c[i]) || dot {
                while i + 1 < c.count, terminators.contains(c[i + 1]) || closers.contains(c[i + 1]) { i += 1 }
                out.append(String(c[start...i])); start = i + 1
            }
            i += 1
        }
        if start < c.count { out.append(String(c[start...])) }
        return out
    }

    /// 句点の無い長い文。読点か空白、それも無ければ文字数で切る。
    private static func splitLong(_ sentence: String, limit: Int) -> [TextChunk] {
        var c = Array(sentence)[...], out: [TextChunk] = []
        while c.count > limit {
            let window = c.prefix(limit)
            let cut = window.lastIndex { clauses.contains($0) }
            let end = cut ?? window.index(before: window.endIndex)
            out.append(TextChunk(text: String(c[c.startIndex...end]), boundary: cut == nil ? .none : .clause))
            c = c[(end + 1)...]
        }
        if !c.isEmpty { out.append(TextChunk(text: String(c), boundary: .sentence)) }
        return out.compactMap {
            let t = $0.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : TextChunk(text: t, boundary: $0.boundary)
        }
    }
}
