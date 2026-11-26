import EIDSignCore
import SwiftUI

/// "Signatures in the document": who signed and when, as the file says; nothing is validated here.
struct SignaturesList: View {
    let signatures: [ExistingSignature]

    var body: some View {
        if !signatures.isEmpty {
            let lines = signatures.map(Self.line)
            VStack(alignment: .leading, spacing: 6) {
                SectionHeader("Signatures in the document")
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(lines.joined(separator: "\n"))
            .accessibilityIdentifier(AXID.Inspector.signatures)
        }
    }

    private static func line(_ signature: ExistingSignature) -> String {
        let name = signature.signerName ?? signature.fieldName
        guard let date = signature.signingDate else { return name }
        return "\(name) · \(Messages.shortDate(date, locale: Messages.displayLocale))"
    }
}
