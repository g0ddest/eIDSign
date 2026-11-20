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
    private let load: (String) throws -> Functions
    private let finalize: (Functions) -> Void

    init(load: @escaping (String) throws -> Functions, finalize: @escaping (Functions) -> Void) {
        self.load = load
        self.finalize = finalize
    }

    /// Normalizes a path so that different spellings of one library share an entry.
    static func resolvedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    func acquire(path: String) throws -> Functions {
        lock.lock()
        defer { lock.unlock() }
        if var entry = entries[path] {
            entry.count += 1
            entries[path] = entry
            return entry.functions
        }
        let functions = try load(path)
        entries[path] = Entry(functions: functions, count: 1)
        return functions
    }

    func release(path: String) {
        lock.lock()
        defer { lock.unlock() }
        guard var entry = entries[path] else { return }
        entry.count -= 1
        if entry.count == 0 {
            entries[path] = nil
            finalize(entry.functions)
        } else {
            entries[path] = entry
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
        var args = CK_C_INITIALIZE_ARGS()
        args.flags = CK_FLAGS(CKF_OS_LOCKING_OK)
        let rv = withUnsafeMutablePointer(to: &args) { pointer in
            list.pointee.C_Initialize!(UnsafeMutableRawPointer(pointer))
        }
        guard rv == CKR_OK || rv == CKR_CRYPTOKI_ALREADY_INITIALIZED else {
            dlclose(handle)
            throw SigningProviderError.pkcs11(function: "C_Initialize", rv: UInt(rv))
        }
        return list
    }

    private static func finalizeLibrary(_ functions: Functions) {
        _ = functions.pointee.C_Finalize?(nil)
    }
}
