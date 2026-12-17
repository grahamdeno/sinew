#!/usr/bin/env python3
"""Fails CI if app code could break Sinew's privacy promises.

- Only Sync/RelayClient.swift may use the network, and it talks only to the zero-knowledge relay.
- No analytics, ads or crash SDKs.
- No iCloud or CloudKit (App Store guideline 5.1.3(ii): no personal health information in iCloud).
- Keychain items are this-device-only and never synchronised.
- Files the app writes use complete file protection.
Usage: privacy_guard.py check | selftest
"""
import re
import sys
from pathlib import Path

NETWORK_ALLOWED = {"App/Sinew/Sync/RelayClient.swift"}

NETWORK = [
    (r"\bURLSession\b", "network (URLSession)"),
    (r"\bNWConnection\b", "network (Network.framework)"),
    (r"\bURLRequest\b", "network request"),
    (r"\bWKWebView\b", "web view"),
]

FORBIDDEN = [
    (r"import\s+(Firebase\w*|Mixpanel|Amplitude|Segment|Sentry|TelemetryDeck|AppsFlyer\w*|FBSDK\w*|GoogleMobileAds)", "analytics, ads or crash SDK"),
    (r"import\s+CloudKit\b", "CloudKit"),
    (r"NSUbiquitous|ubiquityIdentityToken|forUbiquityContainerIdentifier", "iCloud storage"),
    (r"cloudKitDatabase:\s*\.(automatic|private)", "SwiftData CloudKit sync"),
    (r"kSecAttrSynchronizable", "synchronised Keychain item"),
    (r"kSecAttrAccessible(AfterFirstUnlock|WhenUnlocked|WhenPasscodeSetThisDeviceOnly)?(?!ThisDeviceOnly)\b(?=\s*[,\]\)])", "Keychain item not limited to this device"),
    (r"\.write\(to:(?![^\n]*completeFileProtection)", "file written without complete file protection"),
]


def scan(text: str, network_ok: bool = False):
    hits = []
    rules = FORBIDDEN + ([] if network_ok else NETWORK)
    for pattern, why in rules:
        for m in re.finditer(pattern, text):
            line = text.count("\n", 0, m.start()) + 1
            hits.append((line, why))
    return hits


def check() -> int:
    bad = 0
    # The app, the code it shares with the widget, and the widget itself.
    files = sorted(p for d in ("App/Sinew", "App/Shared", "App/SinewWidgets") for p in Path(d).rglob("*.swift"))
    if not files:
        print("::error::No app sources found")
        return 1
    for path in files:
        for line, why in scan(path.read_text(encoding="utf-8"), network_ok=str(path) in NETWORK_ALLOWED):
            print(f"::error file={path},line={line}::{why} is not allowed in Sinew")
            bad += 1
    if bad:
        return 1
    print(f"Privacy guard: {len(files)} files checked. Network only in the relay client; no analytics, iCloud or unprotected files.")
    return 0


def selftest() -> int:
    samples = {
        "let s = URLSession.shared": True,
        "import FirebaseAnalytics": True,
        "import CloudKit": True,
        "ModelConfiguration(cloudKitDatabase: .automatic)": True,
        "ModelConfiguration(url: u, cloudKitDatabase: .none)": False,
        "add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly": False,
        "q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock]": True,
        "q[kSecAttrSynchronizable as String] = true": True,
        "try data.write(to: url, options: [.atomic, .completeFileProtection])": False,
        "try data.write(to: url)": True,
        "model.save(person)": False,
    }
    ok = True
    for text, should_hit in samples.items():
        if bool(scan(text)) != should_hit:
            print(f"selftest failed for: {text}")
            ok = False
    if scan("let s = URLSession.shared", network_ok=True):
        print("selftest failed: the relay client must be allowed the network")
        ok = False
    print("Privacy guard selftest passed." if ok else "Privacy guard selftest FAILED.")
    return 0 if ok else 1


if __name__ == "__main__":
    mode = sys.argv[1] if len(sys.argv) > 1 else "check"
    sys.exit(selftest() if mode == "selftest" else check())
