import SwiftUI

/// «‹ стр. N из M ›», «− 100% +» and the main button.
struct DocumentToolbar: ToolbarContent {
    let model: DocumentWindowModel

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .principal) {
            Button { model.goToPreviousPage() } label: { Image(systemName: "chevron.left") }
                .disabled(!model.canGoToPreviousPage)
                .help(Text("Previous Page"))
                .accessibilityLabel(Text("Previous Page"))
                .accessibilityIdentifier(AXID.Doc.previousPage)
            Text(model.pageCount > 0 ? Messages.pageIndicator(model.currentPageIndex + 1, of: model.pageCount) : "")
                .monospacedDigit()
                .accessibilityIdentifier(AXID.Doc.pageIndicator)
            Button { model.goToNextPage() } label: { Image(systemName: "chevron.right") }
                .disabled(!model.canGoToNextPage)
                .help(Text("Next Page"))
                .accessibilityLabel(Text("Next Page"))
                .accessibilityIdentifier(AXID.Doc.nextPage)
        }
        ToolbarItemGroup(placement: .automatic) {
            Button { model.stage.zoomOut() } label: { Image(systemName: "minus") }
                .help(Text("Zoom Out"))
                .accessibilityLabel(Text("Zoom Out"))
                .accessibilityIdentifier(AXID.Doc.zoomOut)
            Text(verbatim: "\(model.zoomPercent)%")
                .monospacedDigit()
                .accessibilityIdentifier(AXID.Doc.zoomLabel)
            Button { model.stage.zoomIn() } label: { Image(systemName: "plus") }
                .help(Text("Zoom In"))
                .accessibilityLabel(Text("Zoom In"))
                .accessibilityIdentifier(AXID.Doc.zoomIn)
        }
        ToolbarItem(placement: .primaryAction) {
            Button("Sign…") {}   // the signing flow arrives with the signing sheet
                .buttonStyle(.borderedProminent)
                .disabled(model.session.map { !$0.blockers.isEmpty } ?? true)
                .accessibilityIdentifier(AXID.Doc.sign)
        }
    }
}
