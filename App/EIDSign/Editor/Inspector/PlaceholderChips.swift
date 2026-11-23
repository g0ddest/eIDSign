import AppKit
import EIDSignAppModel
import EIDSignStamp
import SwiftUI

/// The element's text with «Вставить поле» below it: a chip puts its placeholder at the caret (over the selection;
/// at the end before the text was clicked) as one `.editText` step, and the caret goes right after it.
struct PlaceholderTextEditor: View {
    let model: TemplateEditorModel
    let text: String
    let label: String
    let identifier: String
    /// The new text for the element.
    let setText: (inout StampTemplate, String) -> Void

    @Environment(\.undoManager) private var undoManager
    @State private var selection: NSRange?
    @State private var caret: PlainTextView.Caret?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PlainTextView(text: text, selection: $selection, caret: caret, label: label, identifier: identifier,
                          edit: { new in model.preview { setText(&$0, new) } },
                          end: { model.endPreview(.editText, undoManager: undoManager) })
                .frame(height: textHeight)
            Text("Insert Field")
                .font(.caption)
                .foregroundStyle(.secondary)
            ChipFlow(spacing: 4) {
                ForEach(Placeholders.chips, id: \.self) { token in
                    Button { insert(token) } label: { Text(verbatim: token) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityIdentifier(AXID.Editor.chip(token))
                }
            }
        }
    }

    /// Room for every line up to six (more scroll), at least the former 64 pt: MoldSign's four-line block shows whole.
    private var textHeight: CGFloat {
        let lines = min(text.components(separatedBy: "\n").count, 6)
        return max(64, CGFloat(lines) * Self.lineHeight + 12)
    }

    private static let lineHeight = NSLayoutManager().defaultLineHeight(for: .systemFont(ofSize: NSFont.systemFontSize))

    private func insert(_ token: String) {
        let current = text
        let range = selection.flatMap { Range($0, in: current) }
        let result = PlaceholderInsertion.insert(token, into: current, replacing: range)
        model.commit(.editText, undoManager: undoManager) { setText(&$0, result.text) }
        let range16 = NSRange(location: result.caret.utf16Offset(in: result.text), length: 0)
        selection = range16
        caret = PlainTextView.Caret(id: (caret?.id ?? 0) + 1, range: range16)
    }
}

/// Lays its children out in rows, left to right, wrapping at the available width.
struct ChipFlow: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(for: subviews, width: proposal.width ?? .infinity)
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(rows.count - 1, 0))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(for: subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(for subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if !row.indices.isEmpty, row.width + spacing + size.width > width {
                rows.append(row)
                row = Row()
            }
            row.width += (row.indices.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}
