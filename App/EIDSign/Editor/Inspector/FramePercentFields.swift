import EIDSignAppModel
import EIDSignStamp
import SwiftUI

/// "Position and Size, % of Canvas": X, Y, W, H of the element in % of the canvas with two decimals (1 pt is 0.51 % of
/// a 196 pt width). The frame goes through canvas points, so width and height keep `minimumElementSize`.
struct FramePercentFields: View {
    let editor: ElementEditor

    private enum Edge { case x, y, width, height }

    var body: some View {
        InspectorSection(title: String(localized: "Position and Size, % of Canvas")) {
            Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 6) {
                GridRow {
                    label("X")
                    field(.x, AXID.Editor.frameX)
                    label("Y")
                    field(.y, AXID.Editor.frameY)
                }
                GridRow {
                    label(String(localized: "W"))
                    field(.width, AXID.Editor.frameW)
                    label(String(localized: "H"))
                    field(.height, AXID.Editor.frameH)
                }
            }
        }
    }

    private func label(_ text: String) -> some View {
        Text(verbatim: text)
            .frame(minWidth: 14, alignment: .leading)
    }

    private func field(_ edge: Edge, _ identifier: String) -> some View {
        PreviewField(title: title(edge), value: { Self.format(editor.element?.frame, edge) },
                     accept: { text in accept(text, edge) }, end: editor.endTyping, discard: editor.discardTyping,
                     identifier: identifier, width: 70)
    }

    private func title(_ edge: Edge) -> String {
        switch edge {
        case .x: "X"
        case .y: "Y"
        case .width: String(localized: "Width")
        case .height: String(localized: "Height")
        }
    }

    private static func format(_ frame: StampRect?, _ edge: Edge) -> String {
        guard let frame else { return "" }
        let fraction = switch edge {
        case .x: frame.x
        case .y: frame.y
        case .width: frame.width
        case .height: frame.height
        }
        return InspectorNumber.format(fraction * 100, digits: 2)
    }

    private func accept(_ text: String, _ edge: Edge) -> Bool {
        let range: ClosedRange<Double> = edge == .x || edge == .y ? -1000...1000 : 0.01...1000
        guard let percent = InspectorNumber.parse(text, digits: 2, in: range) else { return false }
        let id = editor.id
        editor.previewTemplate { template in
            guard let rect = template.frameInPoints(id) else { return }
            let width = template.canvas.width, height = template.canvas.height
            var frame = rect
            switch edge {
            case .x: frame.origin.x = percent / 100 * width
            case .y: frame.origin.y = percent / 100 * height
            case .width: frame.size.width = percent / 100 * width
            case .height: frame.size.height = percent / 100 * height
            }
            template.setFrame(id, points: frame)
        }
        return true
    }
}
