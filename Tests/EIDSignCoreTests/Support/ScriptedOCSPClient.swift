import Foundation
import SwiftASN1
@testable import EIDSignCore

/// The CertID of an OCSPRequest, decoded for assertions.
struct OCSPRequestCertID {
    let hashOID: ASN1ObjectIdentifier
    let hasNullParameters: Bool
    let nameHash: Data
    let keyHash: Data
    let serial: Data

    init?(request: Data) {
        // OCSPRequest > tbsRequest > requestList > Request > reqCert
        guard let root = try? DER.parse([UInt8](request)), case .constructed(let top) = root.content,
              let tbs = Array(top).first, case .constructed(let tbsNodes) = tbs.content,
              let list = tbsNodes.first(where: { $0.identifier == .sequence }), case .constructed(let requests) = list.content,
              let item = Array(requests).first, case .constructed(let itemParts) = item.content,
              let certID = Array(itemParts).first, case .constructed(let idParts) = certID.content else { return nil }
        let id = Array(idParts)
        guard id.count == 4, case .constructed(let algorithmParts) = id[0].content,
              let algorithmNode = Array(algorithmParts).first, let oid = try? ASN1ObjectIdentifier(derEncoded: algorithmNode),
              case .primitive(let name) = id[1].content, case .primitive(let key) = id[2].content,
              case .primitive(let serial) = id[3].content else { return nil }
        hashOID = oid
        hasNullParameters = Array(algorithmParts).dropFirst().first.map { $0.identifier == .null } ?? false
        nameHash = Data(name)
        keyHash = Data(key)
        self.serial = Data(serial)
    }
}

/// POST replies are chosen by the CertID hash algorithm of the request body; every request is journaled.
final class ScriptedOCSPClient: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var journal: [HTTPRequest] = []
    private let reply: @Sendable (_ hashOID: ASN1ObjectIdentifier?) -> HTTPResponse

    init(reply: @escaping @Sendable (_ hashOID: ASN1ObjectIdentifier?) -> HTTPResponse) {
        self.reply = reply
    }

    var requests: [HTTPRequest] {
        lock.lock(); defer { lock.unlock() }
        return journal
    }

    private func record(_ request: HTTPRequest) {
        lock.lock(); defer { lock.unlock() }
        journal.append(request)
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        record(request)
        guard request.method == "POST" else { return HTTPResponse(status: 404, body: Data()) }
        return reply(request.body.flatMap { OCSPRequestCertID(request: $0)?.hashOID })
    }
}
