import Foundation

enum DigestInfo {
    /// DER DigestInfo prefix for SHA-256 (RFC 8017 section 9.2, note 1).
    private static let sha256Prefix = Data([
        0x30, 0x31, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01,
        0x05, 0x00, 0x04, 0x20,
    ])

    /// DigestInfo ::= SEQUENCE { digestAlgorithm sha256, digest OCTET STRING }, the input of CKM_RSA_PKCS.
    static func sha256(_ digest: Data) -> Data {
        sha256Prefix + digest
    }
}
