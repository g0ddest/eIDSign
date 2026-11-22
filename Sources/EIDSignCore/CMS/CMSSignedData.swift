import Foundation
import SwiftASN1

/// Read-only structural access to a CMS ContentInfo(SignedData). Everything is total: malformed input gives nil / [].
enum CMSSignedData {
    private static let certificatesTag = ASN1Identifier(tagWithNumber: 0, tagClass: .contextSpecific)

    /// IssuerAndSerialNumber of the first SignerInfo: the issuer `Name` DER and the serial's content octets.
    static func signerIdentifier(in contentInfo: Data) -> (issuer: Data, serial: Data)? {
        guard let signedData = signedDataFields(contentInfo),
              let signerInfos = signedData.last, signerInfos.identifier == .set,
              let info = children(signerInfos)?.first, let fields = children(info), fields.count >= 2,
              fields[1].identifier == .sequence, let sid = children(fields[1]), sid.count == 2,
              case .primitive(let serial) = sid[1].content else { return nil }
        return (Data(sid[0].encodedBytes), Data(serial))
    }

    /// DER of every element of the `certificates [0]` set, in encoded order.
    static func certificates(in contentInfo: Data) -> [Data] {
        guard let signedData = signedDataFields(contentInfo),
              let set = signedData.first(where: { $0.identifier == certificatesTag }),
              let certificates = children(set) else { return [] }
        return certificates.map { Data($0.encodedBytes) }
    }

    /// The DER value at the start of `bytes`, ignoring whatever follows (the zero padding of a reserved /Contents).
    /// The length comes from the DER header; indefinite and oversized lengths give nil.
    static func leadingDER(_ bytes: Data) -> Data? {
        let b = [UInt8](bytes)
        guard b.count >= 2, b[0] & 0x1F != 0x1F else { return nil }
        var length = Int(b[1]), headerEnd = 2
        if b[1] & 0x80 != 0 {
            let count = Int(b[1] & 0x7F)
            guard (1...4).contains(count), b.count >= 2 + count else { return nil }
            length = b[2..<(2 + count)].reduce(0) { $0 << 8 | Int($1) }
            headerEnd = 2 + count
        }
        guard length <= b.count - headerEnd else { return nil }
        return Data(b[0..<(headerEnd + length)])
    }

    /// The children of the SignedData SEQUENCE inside `ContentInfo { contentType, [0] EXPLICIT content }`.
    private static func signedDataFields(_ contentInfo: Data) -> [ASN1Node]? {
        guard let root = try? DER.parse([UInt8](contentInfo)), let top = children(root), top.count == 2,
              let wrapped = children(top[1])?.first else { return nil }
        return children(wrapped)
    }

    private static func children(_ node: ASN1Node) -> [ASN1Node]? {
        guard case .constructed(let nodes) = node.content else { return nil }
        return Array(nodes)
    }
}
