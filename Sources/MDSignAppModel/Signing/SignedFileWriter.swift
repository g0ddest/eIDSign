import Darwin
import Foundation

public enum SignedFileWriterError: Error, Equatable {
    case wouldOverwriteOriginal
    case destinationExists
    case io(String)
}

/// Writes the signed PDF without ever touching the original or an existing file by accident.
public struct SignedFileWriter: Sendable {
    public init() {}

    /// A temporary file in the destination's directory, then an atomic move. Destination == source (also through
    /// symlinks, hard links or a symlinked directory) → `.wouldOverwriteOriginal`, always. Without
    /// `replacingExisting` an existing file → `.destinationExists`, decided by the kernel in the move itself.
    /// The temporary file is removed on every path. It is created with the default permissions (0666 & ~umask);
    /// nothing is copied from the source.
    public func write(_ data: Data, to destination: URL, source: URL, replacingExisting: Bool) throws {
        guard !Self.sameFile(destination, source) else { throw SignedFileWriterError.wouldOverwriteOriginal }

        let tmp = destination.deletingLastPathComponent().appendingPathComponent(".mdsign-\(UUID().uuidString).tmp")
        try Self.createAndFill(tmp, with: data)
        do {
            try Self.move(tmp, to: destination, replacingExisting: replacingExisting)
        } catch {
            unlink(tmp.path)
            throw error
        }
    }

    // MARK: Private

    private static func sameFile(_ a: URL, _ b: URL) -> Bool {
        if a.resolvingSymlinksInPath().standardizedFileURL.path == b.resolvingSymlinksInPath().standardizedFileURL.path {
            return true
        }
        var sa = stat(), sb = stat()
        guard stat(a.path, &sa) == 0, stat(b.path, &sb) == 0 else { return false }
        return sa.st_dev == sb.st_dev && sa.st_ino == sb.st_ino
    }

    private static func createAndFill(_ url: URL, with data: Data) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o666)
        guard fd >= 0 else { throw SignedFileWriterError.io(errnoText()) }
        var failure: String?
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    failure = errnoText()
                    return
                }
                offset += written
            }
        }
        if failure == nil, fsync(fd) != 0 { failure = errnoText() }
        if close(fd) != 0, failure == nil { failure = errnoText() }
        if let failure {
            unlink(url.path)
            throw SignedFileWriterError.io(failure)
        }
    }

    private static func move(_ tmp: URL, to destination: URL, replacingExisting: Bool) throws {
        if replacingExisting {
            guard rename(tmp.path, destination.path) == 0 else { throw SignedFileWriterError.io(errnoText()) }
            return
        }
        if renamex_np(tmp.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return }
        switch errno {
        case EEXIST:
            throw SignedFileWriterError.destinationExists
        case ENOTSUP, EINVAL:
            // The volume has no exclusive rename: link() is just as atomic and refuses an existing name.
            guard link(tmp.path, destination.path) == 0 else {
                throw errno == EEXIST ? SignedFileWriterError.destinationExists : .io(errnoText())
            }
            unlink(tmp.path)
        default:
            throw SignedFileWriterError.io(errnoText())
        }
    }

    private static func errnoText() -> String { String(cString: strerror(errno)) }
}
