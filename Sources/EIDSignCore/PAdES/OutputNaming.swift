import Foundation

public enum OutputNaming {
    /// `dir/a.pdf` → `dir/a-signed.pdf` (the suffix is configurable); when that exists, `a-signed-2.pdf`, `a-signed-3.pdf`, ...
    /// The extension keeps its case (`b.PDF` → `b-signed.PDF`).
    public static func signedURL(for source: URL, suffix: String = "-signed", fileManager: FileManager = .default) -> URL {
        let directory = source.deletingLastPathComponent()
        let ext = source.pathExtension
        let base = source.deletingPathExtension().lastPathComponent

        func candidate(_ suffix: String) -> URL {
            let name = base + suffix
            return directory.appendingPathComponent(ext.isEmpty ? name : name + "." + ext)
        }
        var url = candidate(suffix)
        var counter = 2
        while fileManager.fileExists(atPath: url.path) {
            url = candidate("\(suffix)-\(counter)")
            counter += 1
        }
        return url
    }
}
