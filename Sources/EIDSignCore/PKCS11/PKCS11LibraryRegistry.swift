import CPKCS11
import Foundation

/// Process-wide, reference-counted ownership of initialized PKCS#11 libraries.
///
/// A PKCS#11 library has one global state per process. Several `PKCS11Module`
/// instances for the same library share one initialization, and `C_Finalize`
/// runs only when the last of them is released. `acquire` and `release` take the
/// same lock, so a new user never initializes while an old one is finalizing.
/// Libraries are never `dlclose`d: unloading libraries that spawn threads is unsafe.
final class PKCS11LibraryRegistry: @unchecked Sendable {
    typealias Functions = UnsafeMutablePointer<CK_FUNCTION_LIST>

    static let shared = PKCS11LibraryRegistry(load: PKCS11LibraryRegistry.loadAndInitialize,
                                              finalize: PKCS11LibraryRegistry.finalizeLibrary)

    private struct Entry {
        let functions: Functions
        var count: Int
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private let load: @Sendable (String) throws -> Functions
    private let finalize: @Sendable (Functions) -> Void

    init(load: @escaping @Sendable (String) throws -> Functions,
         finalize: @escaping @Sendable (Functions) -> Void) {
        self.load = load
        self.finalize = finalize
    }

    /// Normalizes a path so that different spellings of one library share an entry.
    static func resolvedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    /// Entries are keyed by the resolved path, but the library is loaded from the
    /// caller's spelling, so bare names still go through dyld's search.
    func acquire(path: String) throws -> Functions {
        let key = Self.resolvedPath(path)
        lock.lock()
        defer { lock.unlock() }
        if var entry = entries[key] {
            entry.count += 1
            entries[key] = entry
            return entry.functions
        }
        let functions = try load(path)
        entries[key] = Entry(functions: functions, count: 1)
        return functions
    }

    func release(path: String) {
        let key = Self.resolvedPath(path)
        lock.lock()
        defer { lock.unlock() }
        guard var entry = entries[key] else {
            assertionFailure("PKCS11LibraryRegistry: release of a path that was never acquired: \(path)")
            return
        }
        entry.count -= 1
        if entry.count == 0 {
            entries[key] = nil
            finalize(entry.functions)
        } else {
            entries[key] = entry
        }
    }

    // MARK: - Real library

    /// dlopen + C_GetFunctionList + C_Initialize(CKF_OS_LOCKING_OK)
    private static func loadAndInitialize(path: String) throws -> Functions {
        guard let handle = dlopen(path, RTLD_NOW | RTLD_LOCAL) else {
            throw SigningProviderError.driverLoadFailed(path)
        }
        guard let symbol = dlsym(handle, "C_GetFunctionList") else {
            dlclose(handle)
            throw SigningProviderError.driverLoadFailed(path)
        }
        let getFunctionList = unsafeBitCast(symbol, to: CK_C_GetFunctionList.self)
        var list: Functions?
        guard getFunctionList(&list) == CKR_OK, let list else {
            dlclose(handle)
            throw SigningProviderError.driverLoadFailed(path)
        }
        let initialize = try function(list, "C_Initialize", \.C_Initialize)
        var args = CK_C_INITIALIZE_ARGS()
        args.flags = CK_FLAGS(CKF_OS_LOCKING_OK)
        let rv = withUnsafeMutablePointer(to: &args) { pointer in
            initialize(UnsafeMutableRawPointer(pointer))
        }
        pkcs11Log.info("C_Initialize rv=\(pkcs11Hex(rv), privacy: .public)")
        // No dlclose after a failed C_Initialize: the library may have started threads.
        guard rv == CKR_OK || rv == CKR_CRYPTOKI_ALREADY_INITIALIZED else {
            throw SigningProviderError.pkcs11(function: "C_Initialize", rv: UInt(rv))
        }
        return list
    }

    private static func finalizeLibrary(_ functions: Functions) {
        let rv = functions.pointee.C_Finalize?(nil)
        pkcs11Log.info("C_Finalize rv=\(rv.map { pkcs11Hex($0) } ?? "not provided", privacy: .public)")
    }

    /// Reads a CK_FUNCTION_LIST entry; a NULL entry (some vendor drivers leave
    /// optional ones empty) becomes CKR_FUNCTION_NOT_SUPPORTED instead of a crash.
    static func function<T>(
        _ list: Functions, _ name: String, _ entry: KeyPath<CK_FUNCTION_LIST, T?>
    ) throws -> T {
        guard let function = list.pointee[keyPath: entry] else {
            pkcs11Log.info("\(name, privacy: .public) is not provided by the driver (NULL entry)")
            throw SigningProviderError.pkcs11(function: name, rv: UInt(CKR_FUNCTION_NOT_SUPPORTED))
        }
        return function
    }
}
