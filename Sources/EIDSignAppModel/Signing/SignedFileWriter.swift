import Darwin
import Foundation

public enum SignedFileWriterError: Error, Equatable {
    case wouldOverwriteOriginal
    case destinationExists
    case io(String)
}

/// Writes the signed PDF without ever touching the original or an existing file by accident.
public struct SignedFileWriter: Sendable {
    /// The three moves, injectable so tests can simulate volumes without exclusive rename. Each returns the
    /// syscall's result and leaves its error in `errno`.
    struct Syscalls: Sendable {
        var renameExclusive: @Sendable (_ from: String, _ to: String) -> Int32
        var link: @Sendable (_ from: String, _ to: String) -> Int32
        var rename: @Sendable (_ from: String, _ to: String) -> Int32

        static let real = Syscalls(
            renameExclusive: { renamex_np($0, $1, UInt32(RENAME_EXCL)) },
            link: { Darwin.link($0, $1) },
            rename: { Darwin.rename($0, $1) })
    }

    private let syscalls: Syscalls

    public init() { syscalls = .real }

    init(syscalls: Syscalls) { self.syscalls = syscalls }

    /// A temporary file in the destination's directory, then an atomic move. Destination == source (also through
    /// symlinks, hard links or a symlinked directory) → `.wouldOverwriteOriginal`, always. Without
    /// `replacingExisting` an existing file → `.destinationExists`, decided by the kernel in the move itself
    /// (exclusive rename, else link, else an exclusive placeholder create on volumes with neither).
    /// The temporary file is removed on every path. It is created with the default permissions (0666 & ~umask);
    /// nothing is copied from the source.
    public func write(_ data: Data, to destination: URL, source: URL, replacingExisting: Bool) throws {
        guard !Self.sameFile(destination, source) else { throw SignedFileWriterError.wouldOverwriteOriginal }

        let tmp = destination.deletingLastPathComponent().appendingPathComponent(".eidsign-\(UUID().uuidString).tmp")
        try Self.createAndFill(tmp, with: data)
        do {
            try move(tmp, to: destination, replacingExisting: replacingExisting)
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

    private func move(_ tmp: URL, to destination: URL, replacingExisting: Bool) throws {
        if replacingExisting {
            guard syscalls.rename(tmp.path, destination.path) == 0 else { throw SignedFileWriterError.io(Self.errnoText()) }
            return
        }
        if syscalls.renameExclusive(tmp.path, destination.path) == 0 { return }
        switch errno {
        case EEXIST:
            throw SignedFileWriterError.destinationExists
        case ENOTSUP, EINVAL, EPERM, EXDEV:
            try linkInstead(tmp, destination)
        default:
            throw SignedFileWriterError.io(Self.errnoText())
        }
    }

    /// The volume has no exclusive rename: link() is just as atomic and refuses an existing name.
    private func linkInstead(_ tmp: URL, _ destination: URL) throws {
        if syscalls.link(tmp.path, destination.path) == 0 {
            unlink(tmp.path)
            return
        }
        switch errno {
        case EEXIST: throw SignedFileWriterError.destinationExists
        case ENOTSUP, EPERM, EXDEV: try placeholderThenRename(tmp, destination)
        default: throw SignedFileWriterError.io(Self.errnoText())
        }
    }

    /// Neither exclusive rename nor link (exFAT, FAT): claim the name with an exclusive create, then rename over
    /// our own placeholder. The name can only be taken by someone else before the claim, which is refused.
    private func placeholderThenRename(_ tmp: URL, _ destination: URL) throws {
        let fd = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o666)
        guard fd >= 0 else {
            throw errno == EEXIST ? SignedFileWriterError.destinationExists : .io(Self.errnoText())
        }
        close(fd)
        guard syscalls.rename(tmp.path, destination.path) == 0 else {
            let text = Self.errnoText()
            unlink(destination.path)
            throw SignedFileWriterError.io(text)
        }
    }

    private static func errnoText() -> String { String(cString: strerror(errno)) }
}
