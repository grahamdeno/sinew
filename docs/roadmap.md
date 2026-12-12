# Sinew roadmap

## Now: TestFlight build 1 (0.1)

Graham's decisions, 11 December 2026: family sharing in the first build, Apple devices only; design and palette as
approved; Fable go/no-go GO; name Sinew (App Store record "Sinew: Family History", Apple ID 6846127370).

In build 1:
- Family tree with two sides, people, relationships, stories (voice and written), photos, documents vault, family
  health patterns and doctor summary PDF, Face ID lock, encrypted backup with recovery code, family book PDF.
- Family sharing per docs/sharing-protocol.md 1.1, first build scope: in-person QR invites, one keeper plus a recovery
  key, view-only and contributor roles, approval inbox, member removal with key rotation.
- Sharing stays switched off in the app until the relay is deployed on Graham's go and `SINEW_RELAY_URL` is set.

## Next (not in build 1)

- Relay deploy (Grok, Cloudflare) and a test build with sharing switched on.
- Remote invite links with commit-reveal safety codes; co-keepers; App Attest; encrypted display names everywhere.
- Face detection and transcription on device; heirs with timed access.
- Legal check before public release: FTC Health Breach Notification Rule, Washington My Health My Data Act, GDPR.
