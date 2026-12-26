import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// Base class of the UI tests. Card safety: every launch points the app at SoftHSM (or "none" / a missing path),
/// never at the real card driver; `launch` refuses a library path that names it.
@MainActor class EIDSignUITestCase: XCTestCase {
    static let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let softHSM = "/opt/homebrew/lib/softhsm/libsofthsm2.so"

    private(set) var runDir: URL!

    override func setUp() async throws {
        continueAfterFailure = false
        runDir = Self.repo.appendingPathComponent(".build/uitest/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: runDir.appendingPathComponent("docs"), withIntermediateDirectories: true)
    }

    /// A copy of Tests/EIDSignCoreTests/Fixtures/pdf/<fixture>.pdf as runDir/docs/<name ?? fixture>.pdf.
    func document(_ fixture: String, as name: String? = nil) -> URL {
        let source = Self.repo.appendingPathComponent("Tests/EIDSignCoreTests/Fixtures/pdf/\(fixture).pdf")
        let target = runDir.appendingPathComponent("docs/\(name ?? fixture).pdf")
        do { try FileManager.default.copyItem(at: source, to: target) } catch { XCTFail("fixture \(fixture): \(error)") }
        return target
    }

    /// `environment`: more variables for this launch; they can't replace the library, the SoftHSM configuration or
    /// the keychain. `importFile`: what the editor's "+ Image → From File…" takes instead of showing the open panel.
    /// `keychain`: the keychain file the app reads identities from (`temporaryKeychain`); without one the app gets a
    /// path that does not exist, so no launch ever reads the keychains of the person running the tests.
    func launch(open: URL? = nil, language: String = "ru", library: String = softHSM, softHSMConf: URL? = nil,
                tsa: String? = "http://127.0.0.1:18083", tokenFlags: String? = nil, reset: Bool = true,
                dark: Bool = false, importFile: URL? = nil, keychain: URL? = nil,
                environment: [String: String] = [:]) -> XCUIApplication {
        precondition(!library.contains("bit4xpki"), "UI tests must never load the real card driver")
        precondition(environment["EIDSIGN_PKCS11_LIBRARY"] == nil && environment["SOFTHSM2_CONF"] == nil
                     && environment["EIDSIGN_KEYCHAIN"] == nil,
                     "the library, its configuration and the keychain come from the parameters")
        let app = XCUIApplication()
        let conf = softHSMConf ?? Self.repo.appendingPathComponent(".build/softhsm/softhsm2.conf")
        var env = [
            "EIDSIGN_PKCS11_LIBRARY": library,
            "SOFTHSM2_CONF": conf.path,
            "EIDSIGN_APP_SUPPORT_DIR": runDir.appendingPathComponent("AppSupport").path,
            "EIDSIGN_DEFAULTS_SUITE": "md.eidsign.uitest",
            "EIDSIGN_KEYCHAIN": (keychain ?? runDir.appendingPathComponent("no-keychain.keychain-db")).path,
        ]
        if reset { env["EIDSIGN_RESET_STATE"] = "1" }
        if let tsa { env["EIDSIGN_TSA_URL"] = tsa }
        if let open { env["EIDSIGN_OPEN"] = open.path }
        if let tokenFlags { env["EIDSIGN_TOKEN_FLAGS_OR"] = tokenFlags }
        if let importFile { env["EIDSIGN_TEST_IMPORT_FILE"] = importFile.path }
        // `-AppleInterfaceStyle Dark` below no longer darkens the windows on its own: the app takes this one.
        if dark { env["EIDSIGN_TEST_DARK"] = "1" }
        env.merge(environment) { _, extra in extra }
        app.launchEnvironment = env
        // Saved window state would be restored by every later launch and keep SwiftUI from presenting the start window.
        var arguments = ["-ApplePersistenceIgnoreState", "YES", "-AppleLanguages", "(\(language))"]
        // Light is pinned too, so the system appearance of the machine running the tests never leaks in.
        arguments += dark ? ["-AppleInterfaceStyle", "Dark"] : ["-NSRequiresAquaSystemAppearance", "YES"]
        app.launchArguments = arguments
        app.launch()
        return app
    }

    /// A 400 × 200 px PNG (a navy band on a transparent background) as runDir/<name>.png.
    func testImage(name: String) -> URL {
        let url = runDir.appendingPathComponent("\(name).png")
        guard let context = CGContext(data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            XCTFail("no bitmap context for \(name).png")
            return url
        }
        context.setFillColor(CGColor(red: 0.1, green: 0.24, blue: 0.49, alpha: 1))
        context.fill(CGRect(x: 20, y: 80, width: 360, height: 40))
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else {
            XCTFail("can't write \(name).png")
            return url
        }
        CGImageDestinationAddImage(destination, image, nil)
        if !CGImageDestinationFinalize(destination) { XCTFail("can't write \(name).png") }
        return url
    }

    /// Opens "Edit" and returns its item `key`: an action ("undo:") or a title ("Duplicate"). ⌘-letter shortcuts
    /// are reached through the menu: typeKey does not match key equivalents on a non-Latin input source.
    func editMenuItem(_ app: XCUIApplication, _ key: String) -> XCUIElement {
        let menuItem = app.menuBars.menuBarItems["Правка"]
        if !menuItem.menus.firstMatch.isHittable { menuItem.click() }
        return menuItem.menus.firstMatch.menuItems[key]
    }

    /// A SoftHSM configuration whose token directory is empty: the driver loads, but there is no card.
    func emptySoftHSMConf() -> URL {
        let dir = runDir.appendingPathComponent("empty-softhsm")
        let tokens = dir.appendingPathComponent("tokens")
        let conf = dir.appendingPathComponent("softhsm2.conf")
        do {
            try FileManager.default.createDirectory(at: tokens, withIntermediateDirectories: true)
            try "directories.tokendir = \(tokens.path)\nobjectstore.backend = file\nlog.level = ERROR\n"
                .write(to: conf, atomically: true, encoding: .utf8)
        } catch { XCTFail("empty SoftHSM conf: \(error)") }
        return conf
    }

    /// A keychain file of its own, $TMPDIR/eidsign-ui-<uuid>.keychain-db, holding the identity of
    /// Tests/EIDSignCoreTests/Fixtures/pki/<p12>.p12 (password "test"), unlocked and open to every app without a
    /// prompt. Deleted when the test ends. Keychain safety: every `security` call names this file; the search list,
    /// the default keychain and the login keychain are never touched.
    func temporaryKeychain(importing p12: String) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("eidsign-ui-\(UUID().uuidString).keychain-db")
        let source = Self.repo.appendingPathComponent("Tests/EIDSignCoreTests/Fixtures/pki/\(p12).p12")
        try Self.security(["create-keychain", "-p", "test", file.path])
        addTeardownBlock { try? Self.security(["delete-keychain", file.path]) }
        try Self.security(["import", source.path, "-P", "test", "-A", "-k", file.path])
        try Self.security(["set-key-partition-list", "-S", "apple-tool:,apple:,unsigned:", "-s", "-k", "test", file.path])
        try Self.security(["unlock-keychain", "-p", "test", file.path])
        return file
    }

    /// Runs /usr/bin/security; its last argument must be the test's own keychain file.
    nonisolated private static func security(_ arguments: [String]) throws {
        let ownFile = FileManager.default.temporaryDirectory.appendingPathComponent("eidsign-ui-").path
        guard let file = arguments.last, file.hasPrefix(ownFile), file.hasSuffix(".keychain-db") else {
            preconditionFailure("security must name the test's own keychain file: \(arguments)")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "security", code: Int(process.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: "security \(arguments.first ?? "") exited \(process.terminationStatus): \(text)"])
        }
    }

    /// The local PKI, OCSP and TSA servers (scripts/test-env.sh up) must be listening.
    func requireTestEnv() {
        for port in 18081...18083 where !Self.isListening(port: UInt16(port)) {
            XCTFail("127.0.0.1:\(port) is not answering: run scripts/test-env.sh up")
            return
        }
    }

    /// The signer on the SoftHSM test token (Tests/EIDSignCoreTests/Fixtures/pki).
    static let softHSMSigner = "Ion Popescu Ș"

    /// Card safety: types `pin` into the sheet's PIN field only once the sheet's summary names the SoftHSM test signer,
    /// so a PIN meant for SoftHSM never reaches another card. Returns false (and fails the test) without typing anything
    /// otherwise. `click`: click the field first (the callers that check its focus themselves pass false).
    @discardableResult
    func typePIN(_ pin: String, in app: XCUIApplication, click: Bool = true, line: UInt = #line) -> Bool {
        let summary = app.descendants(matching: .any)[AXID.Sheet.summary].firstMatch
        let deadline = Date().addingTimeInterval(10)
        while !(summary.exists && summary.label.contains(Self.softHSMSigner)) && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        guard summary.exists, summary.label.contains(Self.softHSMSigner) else {
            XCTFail("the sheet does not name the SoftHSM signer «\(Self.softHSMSigner)» ('\(summary.exists ? summary.label : "no summary")'): no PIN typed", line: line)
            return false
        }
        let field = app.descendants(matching: .any)[AXID.Sheet.pin].firstMatch
        guard field.waitForExistence(timeout: 10) else {
            XCTFail("no PIN field", line: line)
            return false
        }
        if click { field.click() }
        field.typeText(pin)
        return true
    }

    func attachScreenshot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Parses the value of AXID.Doc.stamp: "page=<n> x=<n> y=<n> w=<n> h=<n>".
    func stampValue(_ app: XCUIApplication) -> (page: Int, x: Int, y: Int, w: Int, h: Int) {
        let value = app.descendants(matching: .any)[AXID.Doc.stamp].firstMatch.value as? String ?? ""
        func number(_ key: String) -> Int {
            guard let range = value.range(of: "\(key)=-?[0-9]+", options: .regularExpression),
                  let n = Int(value[range].dropFirst(key.count + 1)) else {
                XCTFail("stamp value '\(value)' has no \(key)")
                return 0
            }
            return n
        }
        return (number("page"), number("x"), number("y"), number("w"), number("h"))
    }

    nonisolated private static func isListening(port: UInt16) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }
}

// MARK: - The template library on disk

extension EIDSignUITestCase {
    /// The library folder of this test's launches.
    var templatesFolder: URL { runDir.appendingPathComponent("AppSupport/templates") }

    /// Lets the app seed the default templates, then quits it; the next launch must pass `reset: false`.
    func seedTemplates() {
        let app = launch()
        XCTAssertTrue(app.windows[AXID.Start.window].waitForExistence(timeout: 10), "no start window")
        app.terminate()
    }

    /// Writes templates/<new uuid>/template.json with `data`.
    func writeTemplateFolder(_ data: Data) throws {
        let folder = templatesFolder.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appendingPathComponent("template.json"))
    }
}

/// A TCP listener on 127.0.0.1 that accepts nothing and answers nothing: the kernel completes the handshake, so a
/// request to it waits for the client's deadline.
final class SilentServer {
    let port: UInt16
    private var fd: Int32

    init?() {
        let socketFD = socket(AF_INET, SOCK_STREAM, 0)
        guard socketFD >= 0 else { return nil }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socketFD, $0, size) }
        }
        var actual = sockaddr_in()
        var actualSize = size
        let named = withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(socketFD, $0, &actualSize) }
        }
        guard bound == 0, listen(socketFD, 16) == 0, named == 0 else {
            Darwin.close(socketFD)
            return nil
        }
        fd = socketFD
        port = UInt16(bigEndian: actual.sin_port)
    }

    func close() {
        guard fd >= 0 else { return }
        Darwin.close(fd)
        fd = -1
    }

    deinit { close() }
}
