# eIDSign

A native macOS app for signing PDF files with the Moldovan electronic ID card (*carte de identitate*, issued since
2025). Drop a PDF on the window, put the stamp where you want it, type the PIN, and get a signed copy next to the
original.

Signatures are **PAdES B-LT**: a CAdES detached signature inside the PDF (SHA-256), an RFC 3161 timestamp, and
OCSP/CRL revocation data in the document security store, so the signature can still be checked after the
certificate expires. Adobe Acrobat validates them.

The app is written entirely in Swift and SwiftUI. It talks to the card through the vendor's PKCS#11 driver and has
no Java, no browser plugin and no background service.

![Document window with the stamp placed on the page](screenshots/document.png)

## Features

- **Drag and drop signing.** Open or drop a PDF, then drag the stamp to any page and resize it. You can also sign
  without a visible stamp. The original file is never modified: the signed copy is saved as `<name>-signed.pdf`, or
  wherever you choose.
- **Card handling.** The card is detected when you insert it. The PIN is never stored and never retried
  automatically, and the PIN sheet warns you when few attempts are left and before the last one.
- **Stamp template editor.** Build your own stamp from text, images (PNG/JPEG with transparency), frames, lines
  and a QR code. Text can use placeholders filled in at signing time: `{name}`, `{date}`, `{time}`, `{seconds}`,
  `{zone}`, `{reason}`, `{location}`, `{issuer}`, `{idnp}`. The editor has a live preview with sample data or the
  data from your card, snapping guides, layers, and undo.
- **Built-in templates.** The default `eIDSign` template reproduces the look of the stamp used on Moldovan state
  documents. There are also simple framed templates in Romanian, Russian and English.
- **Template files.** Export a template to one `.eidstamp` file and import it on another Mac (see
  [Stamp templates: export and import](#stamp-templates-export-and-import)).
- **Keychain certificates.** Besides the card, you can sign with a certificate from your macOS keychain, for
  example your organization's `.pfx` (see [Signing with a keychain certificate](#signing-with-a-keychain-certificate)).
- **Reason and location.** Each template has default values for the reason and location. You can override them
  per document, or leave them out of the signature entirely.
- **Three languages.** The interface is available in Romanian, Russian and English.
- **Command-line tool.** `eidsign` lists tokens and signs PDFs from the terminal.

| | |
|---|---|
| ![Signing sheet](screenshots/signing-sheet.png) | ![Signed document](screenshots/result.png) |
| ![Stamp template editor](screenshots/editor.png) | ![Editing a text element](screenshots/editor-text.png) |

## Stamp templates: export and import

A template travels as one `.eidstamp` file: a ZIP archive with the template's `template.json` and its images.

- **Export.** In the template editor, select the template and choose **Export Template…** from the **⋯** menu under
  the template list, or from the **File** menu.
- **Import.** Choose **Import Template…** from the same menus, drop `.eidstamp` files on the template list, or
  double-click a `.eidstamp` file in Finder: eIDSign opens the template editor with the imported template selected.
  An import never replaces a template: it adds a new one at the end of the list, with the same name. The default
  template stays as it was.

Fonts are not part of the file. If a text uses a font that isn't installed on the Mac that imports the template,
the text is drawn in the system font, and the editor says which font is missing.

## Signing with a keychain certificate

Instead of the card you can sign with any certificate that has a private key in your macOS keychain. There is no
PIN: macOS guards the key.

1. **Import the certificate.** Double-click the `.pfx` or `.p12` file, choose the **login** keychain, and enter the
   file's password.
2. **Pick it as the signer.** Open a PDF and choose the certificate under **Signer** in the inspector. eIDSign never
   picks a keychain certificate by itself; it remembers your choice for the next documents. Card and keychain
   certificates are listed in separate groups. By default, certificates not meant for signing documents
   (developer, iCloud and similar) are hidden; turn on **Show all keychain certificates** in Settings → Signature to
   list them all.
3. **Allow the key on the first signature.** macOS asks whether eIDSign may use the key (you may have to enter your
   keychain password). **Always Allow** stops it from asking again; **Allow** asks every time. The choice is tied to
   the app's code signature, so a different build of eIDSign asks again.
4. **Check the result in Acrobat.** A self-signed certificate, and one from an organization's own CA, is not in
   Acrobat's trust list, so Acrobat shows "the signer's identity is unknown". The document is intact; Acrobat only
   doesn't know who the signer is. The recipient can add your certificate to their trusted identities.

The signature gets a timestamp and, where possible, revocation data. A self-signed certificate has no revocation
data to fetch and gives PAdES B-LT. If the revocation data of a certificate from an organization's CA can't be
fetched (the OCSP or CRL server is reachable only from the company network, say), the signature is B-T:
timestamped, but without data for checking after the certificate expires.

**Both card and keychain on one file.** Sign it once with the keychain certificate, then use **Add Signature**. The
keychain certificate is still the remembered signer, in the new window too, so choose the card under **Signer** before
you sign again. The result keeps both signatures.

## Requirements

- macOS 15 or later.
- A smart card reader and a Moldovan eID card with a qualified signing certificate. Signing with a keychain
  certificate needs neither.
- The Bit4id PKCS#11 driver, `libbit4xpki.dylib`. It is proprietary and not included. Install either of these, and
  eIDSign finds the driver on its own:
  - [Bit4id Universal Middleware](https://cdn.bit4id.com/es/middleware/MacOs/MacOS.html), Bit4id's free official
    installer (`/Applications/PKIManager-bit4id.app/Contents/Resources/etc/`);
  - MoldSign Desktop from STISC (`/Applications/STISC/MoldSign/native_lib/`).

  eIDSign also looks in `~/Library/Application Support/eIDSign/drivers/`, and you can choose the file in Settings.

## Building

You need Xcode 16 or later and [Homebrew](https://brew.sh).

```sh
scripts/bootstrap.sh          # installs xcodegen and the test tools (SoftHSM, OpenSC, qpdf, poppler), creates .venv
scripts/app.sh build release  # builds .build/xcode/Build/Products/Release/eIDSign.app
```

A Release build can include the driver in `eIDSign.app/Contents/Frameworks` with Bit4id's own signature. Set
`BIT4ID_DRIVER=/path/to/libbit4xpki.dylib` to do that. Without it, the build has no driver. Bit4id's licence allows
personal use only: a build that includes the driver may be distributed to others only with Bit4id's written
consent. Debug builds and tests never include it.

The Xcode project is generated from `App/project.yml` with XcodeGen (`scripts/app.sh generate`). The signing core,
the stamp renderer and the app model are Swift packages (`Package.swift`) that can be built and tested without
Xcode:

```sh
swift build
swift run eidsign --help
```

### Release

`scripts/release.sh` builds the universal app, signs it with Developer ID, and notarizes and staples it. It then
packs the app into a signed, notarized DMG with a drag-to-Applications window (`dist/eIDSign-<version>.dmg`). It
needs [create-dmg](https://github.com/create-dmg/create-dmg) and a notarytool keychain profile. `scripts/make-dmg-background.swift`
draws the window background. `scripts/make-acknowledgements.py` regenerates the open-source notices shown in
the About panel; run it after updating dependencies.

### Command line

```sh
eidsign tokens                       # slots, tokens and certificates
eidsign sign contract.pdf            # invisible signature → contract-signed.pdf
eidsign sign contract.pdf --page 1 --rect 380,60,196,56 --image stamp.png --reason "Approved"
```

The timestamp server is `http://tsp.pki.gov.md/moldsign2/` by default (`--tsa` to change it). Use `--no-tsa` or
`--no-ltv` for lower PAdES levels.

## Tests

The tests never touch a real card. They sign with a SoftHSM token, a test PKI and local OCSP, CRL and TSA servers.

```sh
scripts/setup-softhsm.sh                # once: the SoftHSM test token
scripts/test-env.sh up                  # local OCSP/CRL/TSA servers
swift test                              # unit tests
EIDSIGN_INTEGRATION=1 swift test        # + signing end to end, checked with pyHanko, qpdf and pdfsig
scripts/app.sh ui-test EditorTests      # XCUITest suites (one class at a time)
scripts/test-env.sh down
```

## Project layout

| Path | What it is |
|---|---|
| `Sources/EIDSignCore` | PKCS#11, PDF parsing and incremental update, CMS/CAdES, timestamps, OCSP/CRL, DSS |
| `Sources/EIDSignStamp` | Stamp templates, their storage, and the renderer shared by the editor and the signed file |
| `Sources/EIDSignAppModel` | App logic without UI: card monitoring, documents, placement, signing flow, the editor model |
| `Sources/eidsign` | The command-line tool |
| `App/` | The SwiftUI app and its UI tests |
| `Tests/` | Unit and integration tests, fixtures, the test PKI |
| `scripts/` | Build, test environment and fixture scripts |

## Notes

- This is a personal project. It is not affiliated with or endorsed by STISC, ASP or Bit4id.
- The coat-of-arms image used by the built-in `eIDSign` template comes from MoldSign Desktop.
- The Bit4id driver is proprietary software, © Bit4id srl. It is not part of this project and is not covered by its
  license.
- Use it at your own risk. Check the signed files with your usual validator before relying on them.

## License

[MIT](LICENSE)
