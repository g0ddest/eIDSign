import Foundation
import EIDSignStamp

/// Where the editor's preview takes its values from: the inserted card's certificate or `StampData.sample`.
public enum PreviewSource: Sendable, Equatable {
    case card, sample
}

/// One undoable step of the template editor; the app names it (`TemplateEditorModel.init(actionName:)`).
public enum EditorAction: Sendable, Equatable {
    case move, resize, nudge, addText, addImage, addEmblem, addShape, addQR, delete, duplicate, reorder, arrange,
         editText, editProperty, canvasSize, replaceImage
}

public enum LayerKind: Sendable, Equatable {
    case text, image, rectangle, line, qr
}

/// A row of the editor's layer list.
public struct LayerInfo: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let kind: LayerKind
    /// Text: the first line as written (placeholders not substituted); image: the file name; shape and QR: empty
    /// (the app supplies their caption).
    public let title: String
    /// A missing or unreadable image, or a QR code whose text does not fit.
    public let hasProblem: Bool

    public init(id: UUID, kind: LayerKind, title: String, hasProblem: Bool) {
        self.id = id
        self.kind = kind
        self.title = title
        self.hasProblem = hasProblem
    }
}

public enum EditorWarning: Sendable, Equatable {
    /// A folder in the library whose template could not be loaded.
    case skippedTemplate(directoryName: String, SkippedTemplate.Reason)
    /// `library.json` cannot be read; «Восстановить стандартные шаблоны» (`restoreDefaults`) repairs it.
    case indexUnreadable
    /// A problem of the selected template as loaded from disk; a missing font (S8) arrives here too.
    case templateProblem(TemplateProblem)
    /// How many elements reach outside the canvas.
    case overflowingElements(Int)
    case qrTooLong(elementID: UUID)
    /// S5: not all of the text's visible lines fit its frame with the preview data.
    case textDoesNotFit(elementID: UUID)
}
