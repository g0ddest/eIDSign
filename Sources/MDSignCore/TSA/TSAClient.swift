import CryptoKit
import Foundation
import SwiftASN1

public struct TimestampToken: Sendable {
    /// DER ContentInfo (SignedData) exactly as the TSA returned it.
    public let der: Data
    public let genTime: Date
    public let certificatesDER: [Data]
}

public enum TSAError: Error, Equatable {
    case network(String)
    case http(Int)
    case rejected(status: Int)
    case malformed
    case nonceMismatch
    case imprintMismatch
    /// The token does not fit the space reserved for the signature (raised by the signer, never by the client).
    case tokenTooLarge
}

/// RFC 3161 time-stamp client (SHA-256, certReq = TRUE). The TSA signature is not verified here.
public struct TSAClient: Sendable {
    private let url: URL
    private let http: HTTPClient
    private let nonce: @Sendable () -> UInt64?

    public init(url: URL, http: HTTPClient, nonce: @escaping @Sendable () -> UInt64? = { .random(in: 1...UInt64.max) }) {
        self.url = url
        self.http = http
        self.nonce = nonce
    }

    public func timestamp(_ data: Data) async throws -> TimestampToken {
        let digest = Data(SHA256.hash(data: data))
        let nonce = nonce()
        let body: Data
        do { body = try Self.encodeRequest(digest: digest, nonce: nonce) } catch { throw TSAError.malformed }

        let response: HTTPResponse
        do {
            response = try await http.send(HTTPRequest(
                url: url, method: "POST", body: body, contentType: "application/timestamp-query"))
        } catch {
            throw TSAError.network(error.localizedDescription)
        }
        guard response.status == 200 else { throw TSAError.http(response.status) }
        return try Self.parseResponse(response.body, digest: digest, nonce: nonce)
    }
}

// MARK: - Request

extension TSAClient {
    /// TimeStampReq ::= SEQUENCE { version 1, messageImprint, [nonce], certReq TRUE }
    static func encodeRequest(digest: Data, nonce: UInt64?) throws -> Data {
        var serializer = DER.Serializer()
        try serializer.appendConstructedNode(identifier: .sequence) { s in
            try s.serialize(1)
            try s.appendConstructedNode(identifier: .sequence) { s in            // MessageImprint
                try s.appendConstructedNode(identifier: .sequence) { s in        // AlgorithmIdentifier, no parameters
                    try s.serialize(OIDs.sha256)
                }
                try s.serialize(ASN1OctetString(contentBytes: ArraySlice(digest)))
            }
            if let nonce { try s.serialize(nonce) }
            try s.serialize(true)
        }
        return Data(serializer.serializedBytes)
    }
}

// MARK: - Response

extension TSAClient {
    private static func children(_ node: ASN1Node) throws -> [ASN1Node] {
        guard case .constructed(let nodes) = node.content else { throw TSAError.malformed }
        return Array(nodes)
    }

    private static func parseResponse(_ body: Data, digest: Data, nonce: UInt64?) throws -> TimestampToken {
        do {
            return try parseResponseUnchecked(body, digest: digest, nonce: nonce)
        } catch let error as TSAError {
            throw error
        } catch {
            throw TSAError.malformed
        }
    }

    private static func parseResponseUnchecked(_ body: Data, digest: Data, nonce: UInt64?) throws -> TimestampToken {
        // TimeStampResp ::= SEQUENCE { status PKIStatusInfo, timeStampToken ContentInfo OPTIONAL }
        let response = try children(DER.parse([UInt8](body)))
        guard let statusInfo = response.first, statusInfo.identifier == .sequence,
              let statusNode = try children(statusInfo).first else { throw TSAError.malformed }
        let status = try Int(derEncoded: statusNode)
        guard status == 0 || status == 1 else { throw TSAError.rejected(status: status) }
        guard response.count >= 2 else { throw TSAError.malformed }
        let token = response[1]

        // ContentInfo ::= SEQUENCE { contentType OID, content [0] EXPLICIT SignedData }
        let contentInfo = try children(token)
        guard contentInfo.count == 2, try ASN1ObjectIdentifier(derEncoded: contentInfo[0]) == OIDs.signedData,
              contentInfo[1].identifier == ASN1Identifier(tagWithNumber: 0, tagClass: .contextSpecific),
              let signedDataNode = try children(contentInfo[1]).first else { throw TSAError.malformed }

        // SignedData ::= SEQUENCE { version, digestAlgorithms, encapContentInfo, [0] certificates OPTIONAL, ... }
        let signedData = try children(signedDataNode)
        guard signedData.count >= 3 else { throw TSAError.malformed }
        let encap = try children(signedData[2])
        guard encap.count == 2, try ASN1ObjectIdentifier(derEncoded: encap[0]) == OIDs.tstInfo,
              let eContent = try children(encap[1]).first else { throw TSAError.malformed }
        let tstInfoBytes = try ASN1OctetString(derEncoded: eContent).bytes

        let tstInfo = try verifiedTSTInfo(tstInfoBytes, digest: digest, nonce: nonce)

        var certificates: [Data] = []
        if let set = signedData.dropFirst(3).first(where: {
            $0.identifier == ASN1Identifier(tagWithNumber: 0, tagClass: .contextSpecific)
        }) {
            certificates = try children(set).map { Data($0.encodedBytes) }
        }
        return TimestampToken(der: Data(token.encodedBytes), genTime: tstInfo, certificatesDER: certificates)
    }

    /// Checks messageImprint and nonce; returns genTime.
    private static func verifiedTSTInfo(_ bytes: ArraySlice<UInt8>, digest: Data, nonce: UInt64?) throws -> Date {
        // TSTInfo ::= SEQUENCE { version, policy, messageImprint, serialNumber, genTime, accuracy?, ordering?, nonce?, ... }
        let fields = try children(DER.parse(Array(bytes)))
        guard fields.count >= 5 else { throw TSAError.malformed }
        let imprint = try children(fields[2])
        guard imprint.count == 2, let algorithm = try children(imprint[0]).first else { throw TSAError.malformed }
        let hash = try ASN1OctetString(derEncoded: imprint[1]).bytes
        guard try ASN1ObjectIdentifier(derEncoded: algorithm) == OIDs.sha256, Data(hash) == digest else {
            throw TSAError.imprintMismatch
        }

        guard fields[4].identifier == .generalizedTime, case .primitive(let timeBytes) = fields[4].content else {
            throw TSAError.malformed
        }
        let genTime = try parseGenTime(Array(timeBytes))

        if let nonce {
            // The only INTEGER after genTime is the nonce (accuracy is a SEQUENCE, ordering a BOOLEAN).
            guard let node = fields.dropFirst(5).first(where: { $0.identifier == .integer }),
                  case .primitive(let content) = node.content else { throw TSAError.nonceMismatch }
            // Leading zero octets stripped in linear time on both sides.
            let received = content.drop(while: { $0 == 0 })
            let expected = withUnsafeBytes(of: nonce.bigEndian, Array.init).drop(while: { $0 == 0 })
            guard received.elementsEqual(expected) else { throw TSAError.nonceMismatch }
        }
        return genTime
    }

    /// GeneralizedTime "YYYYMMDDHHMMSS[.f+]Z" (always UTC).
    static func parseGenTime(_ bytes: [UInt8]) throws -> Date {
        guard bytes.last == UInt8(ascii: "Z"), bytes.count >= 15 else { throw TSAError.malformed }
        let body = bytes.dropLast()
        let main = Array(body.prefix(14))
        guard main.allSatisfy({ (0x30...0x39).contains($0) }) else { throw TSAError.malformed }
        func number(_ range: Range<Int>) -> Int { main[range].reduce(0) { $0 * 10 + Int($1 - 0x30) } }

        var fraction = 0.0
        let rest = Array(body.dropFirst(14))
        if !rest.isEmpty {
            guard rest.count >= 2, rest[0] == UInt8(ascii: "."), rest.dropFirst().allSatisfy({ (0x30...0x39).contains($0) }) else {
                throw TSAError.malformed
            }
            fraction = Double("0" + String(decoding: rest, as: UTF8.self)) ?? 0
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let components = DateComponents(year: number(0..<4), month: number(4..<6), day: number(6..<8),
                                        hour: number(8..<10), minute: number(10..<12), second: number(12..<14))
        guard components.isValidDate(in: calendar), let date = calendar.date(from: components) else { throw TSAError.malformed }
        return date.addingTimeInterval(fraction)
    }
}
