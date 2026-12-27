import AppKit
import CommanderCore

/// The gutter and search mark are drawn separately so neither ends up on the clipboard.
final class RichTextView: NSTextView {
    weak var workspace: Workspace?
    private var preview: ViewerPreview?
    private var url: URL?
    private var hitTick = 0
    private var mark: NSRange?
    private static let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    static func scrollView(frame: NSRect) -> NSScrollView {
        let scroll = NSScrollView(frame: frame)
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let view = RichTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.lineFragmentPadding = 0
        view.layoutManager?.allowsNonContiguousLayout = true
        view.setAccessibilityLabel("File contents")
        scroll.documentView = view
        return scroll
    }

    /// The first character on screen.
    private var firstShown: Int {
        guard let layoutManager, let textContainer else { return 0 }
        let rect = visibleRect.offsetBy(dx: -textContainerOrigin.x, dy: -textContainerOrigin.y)
        return layoutManager.characterIndexForGlyph(at: layoutManager.glyphRange(forBoundingRect: rect, in: textContainer).location)
    }

    /// A reload of the same file stays where it was.
    func show(_ document: ViewerPreview, url: URL?, hit: NSRange?, tick: Int) {
        if preview !== document {
            let isReload = preview != nil && url == self.url
            let top = isReload && visibleRect.minY > 0 ? firstShown : 0
            let selected = isReload ? selectedRange() : NSRange()
            self.url = url
            preview = document
            mark = nil
            let numbered = !document.lineStarts.isEmpty
            let gutter = numbered ? CGFloat(String(document.lineStarts.count).count * 8 + 12) : 0
            textContainerInset = NSSize(width: 8 + gutter, height: 8)
            let body = numbered ? Self.mono : NSFont.systemFont(ofSize: 13)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 3
            paragraph.lineBreakMode = numbered ? .byCharWrapping : .byWordWrapping
            let text = NSMutableAttributedString(string: document.text, attributes: [
                .font: body, .foregroundColor: Palette.ink, .paragraphStyle: paragraph,
            ])
            let bold = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
            let table = paragraph.mutableCopy() as? NSMutableParagraphStyle
            table?.tabStops = []
            table?.defaultTabInterval = 112
            text.beginEditing()
            for span in document.spans {
                let range = span.range
                switch span.style {
                case .keyword, .key:
                    text.addAttributes([.font: bold, .foregroundColor: Palette.syntaxBlue], range: range)
                case .string, .number:
                    text.addAttribute(.foregroundColor, value: Palette.syntaxViolet, range: range)
                case .comment:
                    text.addAttribute(.foregroundColor, value: Palette.dim, range: range)
                case .heading(let level):
                    text.addAttribute(.font, value: NSFont.systemFont(ofSize: CGFloat(max(14, 23 - level * 2)), weight: .bold), range: range)
                case .table:
                    if let table { text.addAttribute(.paragraphStyle, value: table, range: range) }
                case .code:
                    text.addAttributes([.font: Self.mono, .backgroundColor: Palette.band], range: range)
                case .strong, .emphasis:
                    text.applyFontTraits(span.style == .strong ? .boldFontMask : .italicFontMask, range: range)
                }
            }
            text.endEditing()
            textStorage?.setAttributedString(text)
            let whole = NSRange(location: 0, length: text.length)
            setSelectedRange(NSIntersectionRange(selected, whole))
            if top > 0, top < text.length, let layoutManager, let textContainer {
                let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: top, length: 1), actualCharacterRange: nil)
                scroll(NSPoint(x: 0, y: layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer).minY + textContainerOrigin.y))
            } else if top == 0 {
                scroll(.zero)
            } else {
                scrollToEndOfDocument(nil)
            }
            needsDisplay = true
        }
        guard tick != hitTick else { return }
        hitTick = tick
        if let mark { layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: mark) }
        mark = hit
        if let hit {
            layoutManager?.addTemporaryAttribute(.backgroundColor, value: Palette.cursor.withAlphaComponent(0.25), forCharacterRange: hit)
            scrollRangeToVisible(hit)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        defer { super.draw(dirtyRect) }
        guard let layoutManager, let textContainer, let preview else { return }
        let origin = textContainerOrigin
        let rect = visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layoutManager.glyphRange(forBoundingRect: rect, in: textContainer)
        let first = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil).location
        workspace?.viewer?.shownOffset = Int64(first)
        let starts = preview.lineStarts
        guard !starts.isEmpty else { return }
        var low = 0, high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] < first { low = middle + 1 } else { high = middle }
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.mono, .foregroundColor: Palette.dim]
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, range, _ in
            let index = layoutManager.characterIndexForGlyph(at: range.location)
            while low < starts.count, starts[low] < index { low += 1 }
            guard low < starts.count, starts[low] == index else { return }
            let label = String(low + 1) as NSString
            let x = origin.x - 12 - label.size(withAttributes: attributes).width
            label.draw(at: NSPoint(x: x, y: origin.y + used.minY), withAttributes: attributes)
            low += 1
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, selectedRange().length > 0 {
            setSelectedRange(NSRange(location: selectedRange().location, length: 0))
        } else if workspace?.handleViewerKey(event) != true {
            if event.characters == " " { pageDown(nil) } else { super.keyDown(with: event) }
        }
    }
}
