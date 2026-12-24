import AppKit
import StudioCore
import SwiftUI

final class SegmentNSTextView: NSTextView {
    var onFocus: (() -> Void)?
    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocus?() }
        return ok
    }
    /// 文字以外(文章の並べ替えなど)のドラッグは受け取らず、行に任せる。
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [.string] }
    /// 変換中の文字は台本に反映せず、変更の通知も来ないので、欄の高さだけをここで合わせる。
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        invalidateIntrinsicContentSize()
    }
    /// 高さを測るためだけの配置。画面側は実際とは違う幅でも高さを尋ねてくるので、
    /// 表示用の配置で測ると、その幅で折り返されたまま残ってしまう。
    private let measuring = (manager: NSLayoutManager(), container: NSTextContainer())
    func height(for width: CGFloat) -> CGFloat {
        guard let storage = textStorage, let shown = textContainer else { return 24 }
        if measuring.manager.textStorage !== storage {
            measuring.container.lineFragmentPadding = shown.lineFragmentPadding
            measuring.manager.addTextContainer(measuring.container)
            storage.addLayoutManager(measuring.manager)
        }
        if measuring.container.size.width != width { measuring.container.size = NSSize(width: width, height: .greatestFiniteMagnitude) }
        measuring.manager.ensureLayout(for: measuring.container)
        return ceil(max(measuring.manager.usedRect(for: measuring.container).height, 20)) + textContainerInset.height * 2
    }
    /// カーソルが最初の行 / 最後の行にあるか。
    func caretIsOnEdge(up: Bool) -> Bool {
        guard let manager = layoutManager, manager.numberOfGlyphs > 0 else { return true }
        let caret = selectedRange().location, length = (string as NSString).length
        if up { var first = NSRange(); manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: &first); return manager.glyphIndexForCharacter(at: min(caret, length - 1)) < NSMaxRange(first) && !(caret == length && string.hasSuffix("\n")) }
        if string.hasSuffix("\n") { return caret == length }
        var last = NSRange(); manager.lineFragmentRect(forGlyphAt: manager.numberOfGlyphs - 1, effectiveRange: &last)
        return caret >= length || manager.glyphIndexForCharacter(at: caret) >= last.location
    }
}

/// 文章 1 つ分の編集欄。範囲の設定と読みを、色と下線で示す。
struct SegmentTextView: NSViewRepresentable {
    let document: Document
    let segment: Segment
    let conversion: Conversion?
    let isFocused: Bool
    let focusRequest: Document.FocusRequest?

    static let font = NSFont.systemFont(ofSize: 15)

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> SegmentNSTextView {
        let manager = NSLayoutManager(), container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 2; container.widthTracksTextView = true  // 折り返す幅は、常に欄の実際の幅に合わせる
        context.coordinator.storage.addLayoutManager(manager); manager.addTextContainer(container)
        let v = SegmentNSTextView(frame: .zero, textContainer: container)
        v.delegate = context.coordinator
        v.isRichText = false; v.importsGraphics = false; v.drawsBackground = false
        v.isVerticallyResizable = false; v.isHorizontallyResizable = false
        v.textContainerInset = NSSize(width: 0, height: 3)
        v.allowsUndo = false  // 取り消しは台本全体でまとめて管理する
        v.isAutomaticQuoteSubstitutionEnabled = false; v.isAutomaticDashSubstitutionEnabled = false
        v.isAutomaticTextReplacementEnabled = false; v.isAutomaticSpellingCorrectionEnabled = false
        v.isContinuousSpellCheckingEnabled = false; v.isAutomaticLinkDetectionEnabled = false; v.isAutomaticDataDetectionEnabled = false
        v.font = Self.font
        v.setAccessibilityLabel("文章")
        let coordinator = context.coordinator
        v.onFocus = { [weak v] in if let v { coordinator.focused(v) } }
        return v
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SegmentNSTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        return CGSize(width: width, height: nsView.height(for: width))
    }

    func updateNSView(_ v: SegmentNSTextView, context: Context) {
        let c = context.coordinator
        c.parent = self
        guard !v.hasMarkedText() else { return }  // 変換中の文字には触らない
        c.updating = true
        defer { c.updating = false }
        if !TextEdit.identical(v.string, segment.text) {
            let caret = v.selectedRange()
            v.string = segment.text
            v.setSelectedRange(NSRange(location: min(caret.location, segment.length), length: 0))
            c.styled = nil
        }
        c.applyStyle(v)
        if !isFocused, v.selectedRange().length > 0 { v.setSelectedRange(NSRange(location: v.selectedRange().location, length: 0)) }
        if let r = focusRequest, r.id == segment.id {
            DispatchQueue.main.async {
                guard self.document.focusRequest == r, let w = v.window else { return }
                self.document.focusRequest = nil
                c.updating = true
                w.makeFirstResponder(v)
                let length = (v.string as NSString).length
                v.setSelectedRange(NSRange(location: min(r.range.location, length), length: min(r.range.length, max(0, length - r.range.location))))
                c.updating = false
                v.scrollRangeToVisible(v.selectedRange())
            }
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        struct Style: Equatable { let ranges: [StyledRange], readings: [Reading], words: [Conversion.Word], enabled: Bool }
        var parent: SegmentTextView, updating = false, styled: Style?
        let storage = NSTextStorage()  // NSTextView は保持しないので、ここで持つ
        init(_ p: SegmentTextView) { parent = p }
        private var document: Document { parent.document }
        private var id: String { parent.segment.id }

        func applyStyle(_ v: NSTextView) {
            let s = parent.segment, words = parent.conversion?.words.filter { $0.source == .dictionary } ?? []
            let style = Style(ranges: s.ranges, readings: s.readings, words: words, enabled: s.enabled)
            guard style != styled, TextEdit.identical(storage.string, s.text) else { return }
            styled = style
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 3
            let base: [NSAttributedString.Key: Any] = [.font: SegmentTextView.font, .paragraphStyle: paragraph, .foregroundColor: s.enabled ? NSColor.labelColor : .tertiaryLabelColor]
            storage.beginEditing()
            storage.setAttributes(base, range: NSRange(location: 0, length: storage.length))
            for r in s.ranges { storage.addAttributes([.backgroundColor: NSColor.controlAccentColor.withAlphaComponent(0.2), .toolTip: r.settings.summary], range: r.range) }
            for w in words { storage.addAttributes([.underlineStyle: NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue, .underlineColor: NSColor.systemGreen, .toolTip: "辞書: \(w.reading)"], range: w.range) }
            for r in s.readings { storage.addAttributes([.underlineStyle: NSUnderlineStyle.thick.rawValue, .underlineColor: NSColor.systemOrange, .toolTip: "読み: \(r.reading.isEmpty ? "(読まない)" : r.reading)"], range: r.range) }
            storage.endEditing()
            v.typingAttributes = base
        }

        func focused(_ v: NSTextView) {
            guard !updating else { return }
            // 画面の更新中に呼ばれることがあるため、状態の変更は次の周期に回す。
            DispatchQueue.main.async { [self] in
                guard v.window?.firstResponder === v else { return }
                document.selectedIDs = [id]; document.focusedID = id; document.textSelection = v.selectedRange()
            }
        }
        func textDidChange(_ n: Notification) {
            guard let v = n.object as? NSTextView, !updating else { return }
            guard !v.hasMarkedText(), let old = document.segment(id)?.text, !TextEdit.identical(old, v.string) else { return }
            let d = TextEdit.difference(from: old, to: v.string, caret: v.selectedRange().location)
            document.editSegment(id, "text") { $0.replaceText(in: d.range, with: d.replacement) }
            document.focusedID = id; document.textSelection = v.selectedRange()
        }
        func textViewDidChangeSelection(_ n: Notification) {
            guard let v = n.object as? NSTextView, !updating, !v.hasMarkedText(), v.window?.firstResponder === v else { return }
            guard TextEdit.identical(document.segment(id)?.text ?? "", v.string) else { return }  // 直後の textDidChange で更新される
            if document.selectedIDs != [id] { document.selectedIDs = [id] }
            document.focusedID = id; document.textSelection = v.selectedRange()
        }
        func textView(_ v: NSTextView, doCommandBy selector: Selector) -> Bool {
            let r = v.selectedRange()
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { v.insertNewlineIgnoringFieldEditor(nil) } else { document.split(id, at: r) }
                return true
            case #selector(NSResponder.deleteBackward(_:)) where r.location == 0 && r.length == 0:
                document.mergeWithPrevious(id); return true
            case #selector(NSResponder.insertTab(_:)): return move(1, end: false)
            case #selector(NSResponder.insertBacktab(_:)): return move(-1, end: false)
            case #selector(NSResponder.moveUp(_:)) where (v as? SegmentNSTextView)?.caretIsOnEdge(up: true) == true: return move(-1, end: true)
            case #selector(NSResponder.moveDown(_:)) where (v as? SegmentNSTextView)?.caretIsOnEdge(up: false) == true: return move(1, end: false)
            default: return false
            }
        }
        private func move(_ offset: Int, end: Bool) -> Bool {
            guard let i = document.index(id) else { return false }
            let list = document.script.segments, rest = offset > 0 ? Array(list[(i + 1)...]) : list[..<i].reversed()
            guard let s = rest.first(where: { !$0.isWait }) else { return false }
            document.focus(s.id, NSRange(location: end ? s.length : 0, length: 0))
            return true
        }
    }
}
