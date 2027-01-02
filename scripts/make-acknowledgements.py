#!/usr/bin/env python3
"""Writes App/EIDSign/Resources/Acknowledgements.txt, the credits of the About panel: eIDSign's own license, the
open-source packages the app links (the Apache 2.0 ones with their NOTICE files and the full Apache 2.0 text they
share at the end, the MIT ones with their own license text).
Run after `swift package resolve` whenever Package.resolved changes:  scripts/make-acknowledgements.py"""
import json
import pathlib

root = pathlib.Path(__file__).resolve().parent.parent
checkouts = root / ".build" / "checkouts"
pins = {p["identity"]: p for p in json.loads((root / "Package.resolved").read_text())["pins"]}

# The packages linked into the app (swift-argument-parser is only in the command-line tool).
app_packages = ["swift-crypto", "swift-certificates", "swift-asn1"]
# MIT-licensed packages linked into the app, each with its license file, which must be reproduced in full.
mit_packages = {"zipfoundation": ("ZIPFoundation", "LICENSE")}

out = [
    "eIDSign",
    "",
    "Copyright (c) 2026 Vitaliy Velikodniy. Released under the MIT License.",
    "",
    "https://github.com/g0ddest/eIDSign",
    "",
    "eIDSign uses the Bit4id PKCS#11 driver (libbit4xpki.dylib) installed on this Mac. The driver is",
    "proprietary software (c) Bit4id srl. It is not part of eIDSign and is not covered by the MIT License.",
    "",
    "The PKCS#11 headers are (c) OASIS Open 2016, distributed under the terms of the OASIS IPR Policy.",
    "",
    "Open-source software in this app",
    "",
]
for name in app_packages:
    pin = pins[name]
    out += [f"{name} {pin['state'].get('version', '')}".strip(), "", pin["location"], "", "License: Apache License 2.0", ""]
    notice = checkouts / name / "NOTICE.txt"
    if notice.exists():
        out += [line.rstrip() for line in notice.read_text().strip("\n").splitlines()]
    out += ["", "-" * 60, ""]
for identity, (name, license_file) in mit_packages.items():
    pin = pins[identity]
    out += [f"{name} {pin['state'].get('version', '')}".strip(), "", pin["location"], "", "License: MIT License", ""]
    text = (checkouts / name / license_file).read_text()
    out += [line.rstrip() for line in text.strip("\n").splitlines()]
    out += ["", "-" * 60, ""]

license_text = (checkouts / "swift-crypto" / "LICENSE.txt").read_text()
out += ["Apache License 2.0", ""] + [line.rstrip() for line in license_text.strip("\n").splitlines()]

target = root / "App" / "EIDSign" / "Resources" / "Acknowledgements.txt"
target.write_text("\n".join(out) + "\n")
print(f"wrote {target.relative_to(root)} ({len(out)} lines)")
