/// Accessibility identifiers shared by the app and its UI tests. Every value is "<group>.<name>".
enum AXID {
    enum Start {
        static let window = "start.window"
        static let dropZone = "start.dropZone"
        static let dropRejected = "start.dropRejected"
        static let chooseFile = "start.chooseFile"
        static let cardStatus = "start.cardStatus"
        static let openSettings = "start.openSettings"
    }

    enum Doc {
        static let stage = "doc.stage"
        /// value: "page=<n> x=<n> y=<n> w=<n> h=<n>" (page 1-based; whole points in the visible page space: origin at the
        /// lower left of the page as shown, y up; the same space as `StampPlacement`).
        static let stamp = "doc.stamp"
        static let pageIndicator = "doc.pageIndicator"
        static let previousPage = "doc.previousPage"
        static let nextPage = "doc.nextPage"
        static let zoomIn = "doc.zoomIn"
        static let zoomOut = "doc.zoomOut"
        static let zoomLabel = "doc.zoomLabel"
        static let sign = "doc.sign"
        static let issueBanner = "doc.issueBanner"
        static let signaturesHint = "doc.signaturesHint"
        static let pdfaNote = "doc.pdfaNote"
        static let checking = "doc.checking"
        static let openAnother = "doc.openAnother"
        /// The thumbnail strip (the sidebar's scroll view).
        static let thumbnails = "doc.thumbnails"
        /// The thumbnail of page `page` (1-based, as in "page N of M"). Label "page N of M"; the current page is selected.
        static func thumbnail(page: Int) -> String { "doc.thumbnail.\(page)" }
    }

    enum Inspector {
        static let signer = "inspector.signer"
        static let identityPicker = "inspector.identityPicker"
        static let visibility = "inspector.visibility"
        static let gallery = "inspector.gallery"
        static let editTemplate = "inspector.editTemplate"
        static let reason = "inspector.reason"
        static let location = "inspector.location"
        static let reasonOmit = "inspector.reasonOmit"
        static let locationOmit = "inspector.locationOmit"
        static let output = "inspector.output"
        static let blocker = "inspector.blocker"
        static let signatures = "inspector.signatures"
        /// The inspector's scroll view; the bottom block (blocker and output line) sits outside it.
        static let scroll = "inspector.scroll"
        /// The "Settings…" link in the signer section (driver problems).
        static let openSettings = "inspector.openSettings"
        /// Grey line under "Visible / Invisible": how to move and resize the stamp.
        static let moveHint = "inspector.moveHint"
        /// Grey line shown while there is no card: the stamp carries a sample name.
        static let sampleNameHint = "inspector.sampleNameHint"
        static func template(_ index: Int) -> String { "inspector.template.\(index)" }
    }

    enum Sheet {
        static let title = "sheet.title"
        /// Signer, where, timestamp server, file name: one element, the rows joined in its label.
        static let summary = "sheet.summary"
        static let pin = "sheet.pin"
        /// The attempts warning above the PIN field (few attempts left, last attempt); absent for the normal hint.
        static let hint = "sheet.hint"
        /// The calm line under the PIN field: "The PIN is never stored.".
        static let pinNote = "sheet.pinNote"
        /// In place of the calm line: why "Sign" is unavailable while the sheet is open.
        static let blocker = "sheet.blocker"
        /// A message: a wrong or rejected PIN, the locked PIN, a timestamp failure, a failure.
        static let message = "sheet.message"
        /// Technical details in small type (English diagnostics).
        static let details = "sheet.details"
        /// The steps; label: one line per step, "<title> — done / in progress / waiting".
        static let progress = "sheet.progress"
        /// Under the steps while the card is in use: "Don't remove the card…".
        static let keepCard = "sheet.keepCard"
        /// In place of the PIN field when the signer is a keychain certificate: "macOS may ask for your keychain password.".
        static let keychainNote = "sheet.keychainNote"
        static let sign = "sheet.sign"
        static let cancel = "sheet.cancel"
        static let retry = "sheet.retry"
        static let continueWithout = "sheet.continueWithout"
        static let saveAs = "sheet.saveAs"
        static let dontSave = "sheet.dontSave"
        static let close = "sheet.close"
    }

    enum Result {
        static let banner = "result.banner"
        static let reveal = "result.reveal"
        static let signAnother = "result.signAnother"
        /// "Add Signature": only in the window of the signed file itself.
        static let addSignature = "result.addSignature"
        /// The "Settings…" link of the banner when long-term validation is off.
        static let openSettings = "result.openSettings"
        /// Under the banner: the stamp sits on a rotated page.
        static let rotatedNote = "result.rotatedNote"
    }

    enum Settings {
        /// The Settings window itself.
        static let window = "settings.window"
        static let language = "settings.language"
        static let restartNote = "settings.restartNote"
        static let saveLocation = "settings.saveLocation"
        static let suffix = "settings.suffix"
        static let suffixError = "settings.suffixError"
        static let tsa = "settings.tsa"
        static let tsaError = "settings.tsaError"
        static let tsaDefault = "settings.tsaDefault"
        static let ocsp = "settings.ocsp"
        static let crl = "settings.crl"
        static let tsaPolicy = "settings.tsaPolicy"
        /// Signing tab: "Show all keychain certificates".
        static let showAllKeychain = "settings.showAllKeychain"
        static let driverPath = "settings.driverPath"
        static let chooseDriver = "settings.chooseDriver"
        static let autoDriver = "settings.autoDriver"
        /// The token line: label and model of the card in the reader.
        static let cardState = "settings.cardState"
        static let reader = "settings.reader"
        static let signer = "settings.signer"
        /// "not blocked / few attempts left / last attempt / blocked".
        static let pinState = "settings.pinState"
        /// The `CardStatusLine` of the card tab.
        static let cardLine = "settings.cardLine"
        static let cardLineSettings = "settings.cardLineSettings"
    }

    enum Editor {
        /// The template editor window itself.
        static let window = "editor.window"
        /// The list of templates (sidebar, top).
        static let templateList = "editor.templateList"
        static let newTemplate = "editor.newTemplate"
        static let deleteTemplate = "editor.deleteTemplate"
        static let duplicateTemplate = "editor.duplicateTemplate"
        /// "…" under the template list: "Make Default Template" (`makeDefault`), "Restore Default Templates"
        /// (`restoreDefaults`), "Export Template…" (`exportTemplate`), "Import Template…" (`importTemplate`).
        static let templateMenu = "editor.templateMenu"
        static let makeDefault = "editor.makeDefault"
        static let restoreDefaults = "editor.restoreDefaults"
        static let exportTemplate = "editor.exportTemplate"
        static let importTemplate = "editor.importTemplate"
        /// The name field of a template row being renamed (double click on the row).
        static let templateRename = "editor.templateRename"
        /// A folder of the library whose template could not be loaded: an inactive row. Label: why, and the folder.
        static func skippedTemplate(_ index: Int) -> String { "editor.skipped.\(index)" }
        /// The row saying `library.json` can't be read; its button (`repairIndex`) restores the default templates.
        static let indexUnreadable = "editor.indexUnreadable"
        static let repairIndex = "editor.repairIndex"
        /// The layers of the selected template (sidebar, bottom).
        static let layers = "editor.layers"
        static let layerUp = "editor.layerUp"
        static let layerDown = "editor.layerDown"
        /// "…" under the layer list: "Bring to Front" (`bringToFront`), "Send to Back" (`sendToBack`).
        static let layerMenu = "editor.layerMenu"
        static let bringToFront = "editor.bringToFront"
        static let sendToBack = "editor.sendToBack"
        /// The stamp canvas; label: the stamp's text with the preview data (`StampTemplate.plainText(data:)`).
        static let canvas = "editor.canvas"
        static let addText = "editor.addText"
        static let addImage = "editor.addImage"
        /// The items of "+ Image": "From File…" and "Coat of Arms".
        static let addImageFile = "editor.addImageFile"
        static let addEmblem = "editor.addEmblem"
        static let addShape = "editor.addShape"
        static let addRectangle = "editor.addRectangle"
        static let addLine = "editor.addLine"
        static let addQR = "editor.addQR"
        /// ↶ and ↷: the editor's own undo steps (the window's undo manager).
        static let undo = "editor.undo"
        static let redo = "editor.redo"
        static let canvasWidth = "editor.canvasWidth"
        static let canvasHeight = "editor.canvasHeight"
        static let done = "editor.done"
        /// "Preview data": the segments "From Card" / "Sample"; "From Card" is inactive without a card.
        static let previewSource = "editor.previewSource"
        /// The inspector's warning lines for the selected element (text that does not fit, a missing font, a QR code too long, a missing or damaged
        /// image, naming the file); absent when there are none. Label: the lines.
        static let warnings = "editor.warnings"
        /// The selected text element's text (a multi-line text view).
        static let text = "editor.text"
        static let fontFamily = "editor.fontFamily"
        /// Value: the size in pt, "." as the decimal separator (as every number field of the inspector).
        static let fontSize = "editor.fontSize"
        static let fit = "editor.fit"
        /// "Line Spacing, pt"; empty means automatic.
        static let lineSpacing = "editor.lineSpacing"
        static let kerning = "editor.kerning"
        static let bold = "editor.bold"
        static let italic = "editor.italic"
        static let alignment = "editor.alignment"
        static let color = "editor.color"
        static let opacity = "editor.opacity"
        static let frameX = "editor.frameX"
        static let frameY = "editor.frameY"
        static let frameW = "editor.frameW"
        static let frameH = "editor.frameH"
        static let imageMode = "editor.imageMode"
        static let replaceImage = "editor.replaceImage"
        static let shapeKind = "editor.shapeKind"
        static let stroke = "editor.stroke"
        static let strokeWidth = "editor.strokeWidth"
        static let fill = "editor.fill"
        static let fillColor = "editor.fillColor"
        static let cornerRadius = "editor.cornerRadius"
        static let qrText = "editor.qrText"
        static let templateName = "editor.templateName"
        static let templateReason = "editor.templateReason"
        static let templateLocation = "editor.templateLocation"
        /// "Make Default Template" in the inspector (nothing selected); inactive for the default template.
        static let templateMakeDefault = "editor.templateMakeDefault"
        /// A row of the template list; index in `TemplateLibrary.templates`. Label: the name, plus "default" for the default.
        static func template(_ index: Int) -> String { "editor.template.\(index)" }
        /// A row of the layer list, top to bottom (`TemplateEditorModel.layers`). Label: its caption; value: "Has a
        /// warning" when the layer has a problem (a missing image, a QR code too long).
        static func layer(_ index: Int) -> String { "editor.layer.\(index)" }
        /// An element on the canvas; index as in `layer(_:)`.
        static func element(_ index: Int) -> String { "editor.element.\(index)" }
        /// A placeholder chip of the inspector, e.g. `chip("{name}")`.
        static func chip(_ token: String) -> String { "editor.chip.\(token)" }
    }
}
