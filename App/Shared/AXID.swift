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
        /// The thumbnail of page `page` (1-based, as in «стр. N из M»). Label «стр. N из M»; the current page is selected.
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
        static let output = "inspector.output"
        static let blocker = "inspector.blocker"
        static let signatures = "inspector.signatures"
        /// The inspector's scroll view; the bottom block (blocker and output line) sits outside it.
        static let scroll = "inspector.scroll"
        /// The «Settings…» link in the signer section (driver problems).
        static let openSettings = "inspector.openSettings"
        /// Grey line under «Visible / Invisible»: how to move and resize the stamp (G10).
        static let moveHint = "inspector.moveHint"
        /// Grey line shown while there is no card: the stamp carries a sample name (TM4, G9).
        static let sampleNameHint = "inspector.sampleNameHint"
        static func template(_ index: Int) -> String { "inspector.template.\(index)" }
    }

    enum Sheet {
        static let summary = "sheet.summary"
        static let pin = "sheet.pin"
        static let hint = "sheet.hint"
        static let message = "sheet.message"
        static let progress = "sheet.progress"
        static let sign = "sheet.sign"
        static let cancel = "sheet.cancel"
        static let retry = "sheet.retry"
        static let continueWithout = "sheet.continueWithout"
        static let saveAs = "sheet.saveAs"
        static let close = "sheet.close"
    }

    enum Result {
        static let banner = "result.banner"
        static let reveal = "result.reveal"
        static let signAnother = "result.signAnother"
    }

    enum Settings {
        static let language = "settings.language"
        static let restartNote = "settings.restartNote"
        static let saveLocation = "settings.saveLocation"
        static let suffix = "settings.suffix"
        static let suffixError = "settings.suffixError"
        static let tsa = "settings.tsa"
        static let tsaError = "settings.tsaError"
        static let ocsp = "settings.ocsp"
        static let crl = "settings.crl"
        static let tsaPolicy = "settings.tsaPolicy"
        static let driverPath = "settings.driverPath"
        static let chooseDriver = "settings.chooseDriver"
        static let autoDriver = "settings.autoDriver"
        static let cardState = "settings.cardState"
    }

    enum Editor {
        static let window = "editor.window"
    }
}
