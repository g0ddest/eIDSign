import Foundation

public struct PKCS11TokenInfo: Sendable {
    public let label: String
    public let manufacturer: String
    public let model: String
    public let serial: String
    public let flags: UInt

    public init(label: String, manufacturer: String, model: String, serial: String, flags: UInt) {
        self.label = label
        self.manufacturer = manufacturer
        self.model = model
        self.serial = serial
        self.flags = flags
    }
}

public struct PKCS11Slot: Sendable {
    public let slotID: UInt
    public let slotDescription: String
    public let token: PKCS11TokenInfo

    public init(slotID: UInt, slotDescription: String, token: PKCS11TokenInfo) {
        self.slotID = slotID
        self.slotDescription = slotDescription
        self.token = token
    }
}

public struct PKCS11Certificate: Sendable, Equatable {
    public let id: Data
    public let label: String
    public let der: Data

    public init(id: Data, label: String, der: Data) {
        self.id = id
        self.label = label
        self.der = der
    }
}
