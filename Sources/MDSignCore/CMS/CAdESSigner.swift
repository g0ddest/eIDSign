import CryptoKit
import Foundation
import SwiftASN1

public enum CAdESError: Error, Equatable {
    case invalidCertificate
    case invalidTimestampToken
}

/// A signed CAdES-BES SignerInfo ready to be wrapped (optionally with a signature timestamp) into a ContentInfo.
public struct CMSSignatureDraft: Sendable {
    /// DER SET (tag 0x31): exactly the bytes the signature was computed over (via SHA-256).
    public let signedAttributesDER: Data
    public let signatureValue: Data
    public let algorithm: SignatureAlgorithm
    /// Signer first, then the chain, without duplicates.
    public let certificatesDER: [Data]
    /// DER IssuerAndSerialNumber (issuer Name copied verbatim from the certificate).
    let issuerAndSerialDER: Data

    init(signedAttributesDER: Data, signatureValue: Data, algorithm: SignatureAlgorithm,
         certificatesDER: [Data], issuerAndSerialDER: Data) {
        self.signedAttributesDER = signedAttributesDER
        self.signatureValue = signatureValue
        self.algorithm = algorithm
        self.certificatesDER = certificatesDER
        self.issuerAndSerialDER = issuerAndSerialDER
    }

    /// ContentInfo(signedData) in DER. `timestampToken` (a DER ContentInfo) goes verbatim into the
    /// unsigned attribute id-aa-signatureTimeStampToken.
    public func encodedContentInfo(timestampToken: Data?) throws -> Data {
        let sha256 = try CAdES.algorithmIdentifier(OIDs.sha256, parameters: nil)
        let signatureAlgorithm = switch algorithm {
        case .rsaPKCS1v15SHA256: try CAdES.algorithmIdentifier(OIDs.sha256WithRSAEncryption, parameters: ASN1Null())
        case .ecdsaSHA256: try CAdES.algorithmIdentifier(OIDs.ecdsaWithSHA256, parameters: nil)
        }
        // signedAttrs [0] IMPLICIT: same content as the signed SET, tag 0xA0 instead of 0x31.
        var implicitSignedAttrs = [UInt8](signedAttributesDER)
        implicitSignedAttrs[0] = 0xA0
        let unsignedAttribute: ASN1Any?
        if let timestampToken {
            let token: ASN1Any
            do { token = try ASN1Any(derEncoded: [UInt8](timestampToken)) } catch { throw CAdESError.invalidTimestampToken }
            unsignedAttribute = try CAdES.attribute(OIDs.signatureTimeStampToken, value: token)
        } else {
            unsignedAttribute = nil
        }

        let certificateSet = try certificatesDER.map { try ASN1Any(derEncoded: [UInt8]($0)) }

        var serializer = DER.Serializer()
        try serializer.appendConstructedNode(identifier: .sequence) { s in
            try s.serialize(OIDs.signedData)
            try s.appendConstructedNode(identifier: CAdES.context(0)) { s in
                try s.appendConstructedNode(identifier: .sequence) { s in            // SignedData
                    try s.serialize(1)
                    try s.serializeSetOf([sha256])
                    try s.appendConstructedNode(identifier: .sequence) { s in         // EncapsulatedContentInfo
                        try s.serialize(OIDs.data)                                    // eContent absent: detached
                    }
                    // certificates [0] IMPLICIT SET OF: DER requires sorted elements.
                    try s.serializeSetOf(certificateSet, identifier: CAdES.context(0))
                    try s.appendConstructedNode(identifier: .set) { s in              // signerInfos
                        try s.appendConstructedNode(identifier: .sequence) { s in
                            try s.serialize(1)
                            try s.serialize(ASN1Any(derEncoded: [UInt8](issuerAndSerialDER)))
                            try s.serialize(sha256)
                            try s.serialize(ASN1Any(derEncoded: implicitSignedAttrs))
                            try s.serialize(signatureAlgorithm)
                            try s.serialize(ASN1OctetString(contentBytes: ArraySlice(signatureValue)))
                            if let unsignedAttribute {
                                try s.appendConstructedNode(identifier: CAdES.context(1)) { s in
                                    try s.serialize(unsignedAttribute)
                                }
                            }
                        }
                    }
                }
            }
        }
        return Data(serializer.serializedBytes)
    }
}

public enum CAdESSigner {
    /// Builds the CAdES-BES signed attributes and asks `provider` for one signature over them
    /// (a single PIN request). Nothing sensitive is logged.
    public static func sign(contentDigest: Data, identity: SigningIdentity, chainDER: [Data],
                            provider: SigningProvider, pin: PinSource) async throws -> CMSSignatureDraft {
        let signer = identity.certificateDER
        let (issuer, serial) = try CAdES.issuerAndSerial(of: signer)
        let issuerAndSerialDER = try CAdES.issuerAndSerialNumber(issuer: issuer, serial: serial)

        let signingCertificate = try CAdES.signingCertificateV2(certificateDER: signer, issuer: issuer, serial: serial)
        let attributes = [
            try CAdES.attribute(OIDs.contentType, value: ASN1Any(erasing: OIDs.data)),
            try CAdES.attribute(OIDs.messageDigest, value: ASN1Any(erasing: ASN1OctetString(contentBytes: ArraySlice(contentDigest)))),
            try CAdES.attribute(OIDs.signingCertificateV2, value: signingCertificate),
        ]
        var serializer = DER.Serializer()
        try serializer.serializeSetOf(attributes)       // DER SET OF: sorted by encoding
        let signedAttributesDER = Data(serializer.serializedBytes)

        let algorithm: SignatureAlgorithm
        if case .rsa = identity.keyAlgorithm { algorithm = .rsaPKCS1v15SHA256 } else { algorithm = .ecdsaSHA256 }
        let signature = try await provider.sign(
            digest: Data(SHA256.hash(data: signedAttributesDER)), algorithm: algorithm, identity: identity, pin: pin)

        var certificates: [Data] = []
        for certificate in [signer] + chainDER where !certificates.contains(certificate) { certificates.append(certificate) }
        return CMSSignatureDraft(signedAttributesDER: signedAttributesDER, signatureValue: signature, algorithm: algorithm,
                                 certificatesDER: certificates, issuerAndSerialDER: issuerAndSerialDER)
    }
}

/// DER building blocks shared by the signer and the draft.
private enum CAdES {}

extension CAdES {
    static func context(_ number: UInt) -> ASN1Identifier {
        ASN1Identifier(tagWithNumber: number, tagClass: .contextSpecific)
    }

    static func algorithmIdentifier(_ oid: ASN1ObjectIdentifier, parameters: ASN1Null?) throws -> ASN1Any {
        var serializer = DER.Serializer()
        try serializer.appendConstructedNode(identifier: .sequence) { s in
            try s.serialize(oid)
            if let parameters { try s.serialize(parameters) }
        }
        return try ASN1Any(derEncoded: serializer.serializedBytes)
    }

    /// Attribute ::= SEQUENCE { attrType OID, attrValues SET OF value }
    static func attribute(_ oid: ASN1ObjectIdentifier, value: ASN1Any) throws -> ASN1Any {
        var serializer = DER.Serializer()
        try serializer.appendConstructedNode(identifier: .sequence) { s in
            try s.serialize(oid)
            try s.serializeSetOf([value])
        }
        return try ASN1Any(derEncoded: serializer.serializedBytes)
    }

    /// The issuer Name and serialNumber INTEGER of a certificate, as verbatim DER (not re-encoded).
    static func issuerAndSerial(of certificateDER: Data) throws -> (issuer: ASN1Any, serial: ASN1Any) {
        do {
            let certificate = try DER.parse([UInt8](certificateDER))
            guard case .constructed(let top) = certificate.content, let tbs = Array(top).first,
                  case .constructed(let fields) = tbs.content else { throw CAdESError.invalidCertificate }
            var iterator = Array(fields)[...]
            if iterator.first?.identifier == context(0) { iterator = iterator.dropFirst() }   // [0] version
            let fixed = Array(iterator.prefix(3))                                              // serial, signature, issuer
            guard fixed.count == 3, fixed[0].identifier == .integer else { throw CAdESError.invalidCertificate }
            return (ASN1Any(derEncoded: fixed[2]), ASN1Any(derEncoded: fixed[0]))
        } catch {
            throw CAdESError.invalidCertificate
        }
    }

    /// IssuerAndSerialNumber ::= SEQUENCE { issuer Name, serialNumber INTEGER }
    static func issuerAndSerialNumber(issuer: ASN1Any, serial: ASN1Any) throws -> Data {
        var serializer = DER.Serializer()
        try serializer.appendConstructedNode(identifier: .sequence) { s in
            try s.serialize(issuer)
            try s.serialize(serial)
        }
        return Data(serializer.serializedBytes)
    }

    /// SigningCertificateV2 { certs { ESSCertIDv2 { certHash, issuerSerial } } }; the sha256 hashAlgorithm
    /// is the DEFAULT and therefore omitted.
    static func signingCertificateV2(certificateDER: Data, issuer: ASN1Any, serial: ASN1Any) throws -> ASN1Any {
        let hash = Array(SHA256.hash(data: certificateDER))
        var serializer = DER.Serializer()
        try serializer.appendConstructedNode(identifier: .sequence) { s in               // SigningCertificateV2
            try s.appendConstructedNode(identifier: .sequence) { s in                    // certs
                try s.appendConstructedNode(identifier: .sequence) { s in                // ESSCertIDv2
                    try s.serialize(ASN1OctetString(contentBytes: hash[...]))
                    try s.appendConstructedNode(identifier: .sequence) { s in            // IssuerSerial
                        try s.appendConstructedNode(identifier: .sequence) { s in        // GeneralNames
                            try s.appendConstructedNode(identifier: context(4)) { s in   // directoryName
                                try s.serialize(issuer)
                            }
                        }
                        try s.serialize(serial)
                    }
                }
            }
        }
        return try ASN1Any(derEncoded: serializer.serializedBytes)
    }
}
