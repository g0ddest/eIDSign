import Foundation

enum ECDSASignature {
    /// Converts the raw r||s form returned by CKM_ECDSA to a DER ECDSA-Sig-Value.
    static func der(fromRaw rs: Data) throws -> Data {
        let bytes = [UInt8](rs)
        guard bytes.count >= 2, bytes.count % 2 == 0 else {
            throw SigningProviderError.pkcs11(function: "C_Sign", rv: PKCS11ErrorMapping.signatureLenRange)
        }
        let half = bytes.count / 2
        let body = integer(bytes[..<half]) + integer(bytes[half...])
        return Data([0x30] + length(body.count) + body)
    }

    private static func integer(_ magnitude: ArraySlice<UInt8>) -> [UInt8] {
        var value = Array(magnitude.drop(while: { $0 == 0 }))
        if value.isEmpty { value = [0] }
        if value[0] & 0x80 != 0 { value.insert(0, at: 0) }
        return [0x02] + length(value.count) + value
    }

    private static func length(_ n: Int) -> [UInt8] {
        if n < 0x80 { return [UInt8(n)] }
        if n <= 0xFF { return [0x81, UInt8(n)] }
        return [0x82, UInt8(n >> 8), UInt8(n & 0xFF)]
    }
}
