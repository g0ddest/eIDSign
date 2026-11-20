import Foundation
import SwiftASN1

/// Minimal CMS readers for assertions (independent of the production builder).
enum TestCMS {
    struct SignedDataParts {
        var version: Int
        var digestAlgorithms: [Data]          // DER of each AlgorithmIdentifier
        var encapContentInfo: [ASN1Node]      // children of EncapsulatedContentInfo
        var certificates: [Data]              // DER of each certificate
        var signerInfo: [ASN1Node]            // children of the (single) SignerInfo
    }

    static func der(_ node: ASN1Node) throws -> Data {
        var serializer = DER.Serializer()
        serializer.serialize(node)
        return Data(serializer.serializedBytes)
    }

    static func children(_ node: ASN1Node) throws -> [ASN1Node] {
        guard case .constructed(let collection) = node.content else { throw ASN1Error.unexpectedFieldType(node.identifier) }
        return Array(collection)
    }

    static func primitive(_ node: ASN1Node) throws -> Data {
        guard case .primitive(let bytes) = node.content else { throw ASN1Error.unexpectedFieldType(node.identifier) }
        return Data(bytes)
    }

    static func oid(_ node: ASN1Node) throws -> String {
        try ASN1ObjectIdentifier(derEncoded: node).description
    }

    /// DER order of SET OF elements: unsigned lexicographic comparison of the encodings.
    static func derOrder(_ a: Data, _ b: Data) -> Bool {
        a.lexicographicallyPrecedes(b)
    }

    /// Attributes of a SET (tag 0x31) or an IMPLICIT [n] attribute set.
    static func attributes(_ der: Data) throws -> [(oid: String, encoded: Data)] {
        try attributes(node: DER.parse([UInt8](der)))
    }

    static func attributes(node: ASN1Node) throws -> [(oid: String, encoded: Data)] {
        try children(node).map { attribute in
            (try oid(try children(attribute)[0]), try Self.der(attribute))
        }
    }

    private static func values(_ attrs: [(oid: String, encoded: Data)], _ oid: String) throws -> [ASN1Node] {
        let match = try require0(attrs.first { $0.oid == oid })
        let attribute = try DER.parse([UInt8](match.encoded))
        return try children(try children(attribute)[1])
    }

    static func messageDigest(_ attrs: [(oid: String, encoded: Data)]) throws -> Data {
        try primitive(try require0(try values(attrs, "1.2.840.113549.1.9.4").first))
    }

    /// certHash of the first ESSCertIDv2; fails when a hashAlgorithm is present (DEFAULT sha256 must be omitted).
    static func essCertHash(_ attrs: [(oid: String, encoded: Data)]) throws -> Data {
        let signingCertificate = try require0(try values(attrs, "1.2.840.113549.1.9.16.2.47").first)
        let certs = try children(try children(signingCertificate)[0])
        let essCertID = try children(certs[0])
        guard essCertID[0].identifier == .octetString else { throw ASN1Error.unexpectedFieldType(essCertID[0].identifier) }
        return try primitive(essCertID[0])
    }

    static func signedData(_ contentInfo: Data) throws -> SignedDataParts {
        let root = try children(try DER.parse([UInt8](contentInfo)))
        guard try oid(root[0]) == "1.2.840.113549.1.7.2" else { throw ASN1Error.invalidASN1Object(reason: "not signedData") }
        let sd = try children(try children(root[1])[0])
        let version = try primitive(sd[0]).reduce(0) { $0 << 8 | Int($1) }
        let digestAlgs = try children(sd[1]).map { try der($0) }
        let encap = try children(sd[2])
        var certs: [Data] = []
        var index = 3
        if sd[index].identifier == ASN1Identifier(tagWithNumber: 0, tagClass: .contextSpecific) {
            certs = try children(sd[index]).map { try der($0) }
            index += 1
        }
        let signerInfos = try children(sd[index])
        guard signerInfos.count == 1 else { throw ASN1Error.invalidASN1Object(reason: "signerInfos") }
        return SignedDataParts(version: version, digestAlgorithms: digestAlgs, encapContentInfo: encap,
                               certificates: certs, signerInfo: try children(signerInfos[0]))
    }

    /// Attributes of SignerInfo.unsignedAttrs [1]; empty when absent.
    static func unsignedAttributes(contentInfo: Data) throws -> [(oid: String, encoded: Data)] {
        let signerInfo = try signedData(contentInfo).signerInfo
        guard let node = signerInfo.first(where: {
            $0.identifier == ASN1Identifier(tagWithNumber: 1, tagClass: .contextSpecific)
        }) else { return [] }
        return try attributes(node: node)
    }

    /// Value (as node) of the single value of an unsigned attribute.
    static func attributeValue(_ attribute: (oid: String, encoded: Data)) throws -> Data {
        let node = try DER.parse([UInt8](attribute.encoded))
        return try der(try children(try children(node)[1])[0])
    }

    private static func require0<T>(_ value: T?) throws -> T {
        guard let value else { throw ASN1Error.invalidASN1Object(reason: "missing element") }
        return value
    }
}

