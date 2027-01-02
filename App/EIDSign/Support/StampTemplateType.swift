import EIDSignStamp
import Foundation
import UniformTypeIdentifiers

extension UTType {
    /// A stamp template as one file (`TemplateStore.archiveExtension`), declared in the app's Info.plist; eIDSign is
    /// its owner, so a double-click in Finder opens it here (`AppDelegate.application(_:open:)`).
    static let eidStampTemplate = UTType(exportedAs: "md.eidsign.stamp-template", conformingTo: .zip)

    /// Whether `url` is a stamp template file, by its extension (as the store names them).
    static func isStampTemplate(_ url: URL) -> Bool {
        url.isFileURL && url.pathExtension.lowercased() == TemplateStore.archiveExtension
    }
}
