import SwiftUI

/// «‹ стр. N из M ›», «− 100% +» and the main button. Each element is a View of its own: the observation of the
/// model is only reliable inside a View body (a ToolbarContent body did not refresh when the page or zoom changed),
/// and one View per item keeps each accessibility identifier on its own element.
struct DocumentToolbar: ToolbarContent {
    let model: DocumentWindowModel

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .principal) {
            PageNavigator(model: model)
        }
        ToolbarItemGroup(placement: .automatic) {
            ZoomButton(model: model, zoomsIn: false)
            ZoomLabel(model: model)
            ZoomButton(model: model, zoomsIn: true)
        }
        ToolbarItem(placement: .primaryAction) { SignButton(model: model) }
    }
}

/// «‹ стр. N из M ›»; nothing at all for a document without pages, so no empty pill is drawn.
private struct PageNavigator: View {
    let model: DocumentWindowModel

    var body: some View {
        if model.pageCount > 0 {
            HStack(spacing: 4) {
                PageStepButton(model: model, step: -1)
                PageIndicator(model: model)
                PageStepButton(model: model, step: 1)
            }
        }
    }
}

private struct PageStepButton: View {
    let model: DocumentWindowModel
    let step: Int

    var body: some View {
        let forward = step > 0
        Button { forward ? model.goToNextPage() : model.goToPreviousPage() } label: {
            Image(systemName: forward ? "chevron.right" : "chevron.left")
        }
        .disabled(forward ? !model.canGoToNextPage : !model.canGoToPreviousPage)
        .help(forward ? Text("Next Page") : Text("Previous Page"))
        .accessibilityLabel(forward ? Text("Next Page") : Text("Previous Page"))
        .accessibilityIdentifier(forward ? AXID.Doc.nextPage : AXID.Doc.previousPage)
    }
}

private struct PageIndicator: View {
    let model: DocumentWindowModel

    var body: some View {
        let text = model.pageCount > 0 ? Messages.pageIndicator(model.currentPageIndex + 1, of: model.pageCount) : ""
        Text(text).monospacedDigit().exposingText(text, as: AXID.Doc.pageIndicator).id(text)
    }
}

private struct ZoomButton: View {
    let model: DocumentWindowModel
    let zoomsIn: Bool

    var body: some View {
        Button { zoomsIn ? model.stage.zoomIn() : model.stage.zoomOut() } label: {
            Image(systemName: zoomsIn ? "plus" : "minus")
        }
        .help(zoomsIn ? Text("Zoom In") : Text("Zoom Out"))
        .accessibilityLabel(zoomsIn ? Text("Zoom In") : Text("Zoom Out"))
        .accessibilityIdentifier(zoomsIn ? AXID.Doc.zoomIn : AXID.Doc.zoomOut)
    }
}

private struct ZoomLabel: View {
    let model: DocumentWindowModel

    var body: some View {
        let text = "\(model.zoomPercent)%"
        Text(verbatim: text).monospacedDigit().fixedSize().exposingText(text, as: AXID.Doc.zoomLabel).id(text)
    }
}

private struct SignButton: View {
    let model: DocumentWindowModel

    var body: some View {
        Button("Sign…") { Task { await model.beginSigning() } }
            .buttonStyle(.borderedProminent)
            .disabled(!model.canBeginSigning)
            .accessibilityIdentifier(AXID.Doc.sign)
    }
}

extension View {
    /// The visible text as the accessibility label (a plain Text exposes it as the value, and UI tests read the label).
    func exposingText(_ text: String, as identifier: String) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .accessibilityIdentifier(identifier)
    }
}
