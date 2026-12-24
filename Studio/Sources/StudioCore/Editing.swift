import Foundation

public enum TextEdit {
    /// 編集前後の文章から、変わった部分を求める。同じ文字が続くと候補が複数あるので、カーソルの位置で決める。
    public static func difference(from old: String, to new: String, caret: Int) -> (range: NSRange, replacement: String) {
        let a = Array(old.utf16), b = Array(new.utf16)
        let limit = max(0, min(a.count, b.count, b.count - caret))
        var suffix = 0, prefix = 0
        while suffix < limit, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
        // 絵文字などの途中で切らない。
        if suffix > 0, UTF16.isTrailSurrogate(a[a.count - suffix]) { suffix -= 1 }
        let rest = min(a.count, b.count) - suffix
        while prefix < rest, a[prefix] == b[prefix] { prefix += 1 }
        if prefix > 0, UTF16.isLeadSurrogate(a[prefix - 1]) { prefix -= 1 }
        return (NSRange(location: prefix, length: a.count - suffix - prefix), String(decoding: b[prefix..<(b.count - suffix)], as: UTF16.self))
    }
    /// Swift の `==` は「が」と「か+濁点」を同じとみなすが、位置の計算では区別が必要。
    public static func identical(_ a: String, _ b: String) -> Bool { a.utf16.elementsEqual(b.utf16) }
}

extension Segment {
    /// 文ごとに分ける。1 文だけなら自分自身を返す。
    public func sentences() -> [Segment] {
        let source = text as NSString
        var parts: [Segment] = [], position = 0
        for sentence in SentenceSplitter.split(text) {
            let r = source.range(of: sentence, options: .literal, range: NSRange(location: position, length: source.length - position))
            guard r.location != NSNotFound else { continue }
            parts.append(slice(r)); position = NSMaxRange(r)
        }
        guard parts.count > 1 else { return [self] }
        for i in parts.indices {
            if i > 0 { parts[i].settings.preSilence = nil }
            if i < parts.count - 1 { parts[i].settings.postSilence = nil; parts[i].settings.gapAfter = nil }
        }
        parts[0].id = id
        return parts
    }

    /// 一部分だけを、文章全体の中にあるときと同じ読みで取り出す。
    /// 単純に切り出すと前後の文字が無くなり、辞書の「独立した語だけに一致」の結果が変わってしまう。
    public func slice(_ part: NSRange, words: [Conversion.Word]) -> Segment {
        var s = slice(part)
        for w in words where w.source != .manual {
            let common = NSIntersectionRange(w.range, part)
            guard common.length > 0 else { continue }
            let place = NSRange(location: common.location - part.location, length: common.length)
            if w.source == .dictionary {
                if common == w.range { s.setReading(w.reading, for: place) }
            } else if common.location == part.location || NSMaxRange(common) == NSMaxRange(part) {
                s.setReading((text as NSString).substring(with: common), for: place)
            }
        }
        return s
    }
}
