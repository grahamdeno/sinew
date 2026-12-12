# Fable's review of the sharing protocol draft (11 December 2026)

Verdict: yes with fixes. Every severity 4 and 3 finding must be fixed before any build syncs real family data.
The full findings are applied in sharing-protocol.md, section "Version 1.1 changes after review".

Severity 4: F1 members must pin and verify the manifest chain from the invite; F2 sealed scope keys must be keeper-signed and bound in HPKE info.
Severity 3: F3 minors' and core people's health defaults to private; F4 no display names in the manifest; F5 safety code commit-reveal (needed when links ship); F6 rollback protection with per-record rev and signed per-scope heads; F7 write-once content-addressed blobs, keeper-only inbox reads, viewers cannot suggest; F8 raw r||s signatures, x963 public keys, exact signed bytes, cross-platform test vectors; F9 atomic manifest writes (Durable Object per family); F10 seed-derived recovery signing key, rotate all scopes after restore; F11 on-device store excluded from iCloud backup, ThisDeviceOnly keys, complete file protection.
Severity 2: request nonce and conditional writes; record type inside ciphertext; suggestion signature inside the seal and declined-ID list; rescoping by new record plus deletion, sideA-sideB relationships private; re-sign records on keeper removal; founder cannot be removed by a co-keeper; per-family quotas; TestFlight family allowlist and App Attest before public release; chunked AEAD for large files; spike HPKE with Secure Enclave keys; living-person consent prompt and export warnings; legal check before public release.
