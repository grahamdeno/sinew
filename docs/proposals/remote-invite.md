# Proposal: inviting a relative who isn't in the room (change 40)

Status: proposal for Fable's review, 16 December 2026. No code until it passes. Graham approved building change 40
on 16 December; it ships only after this review, the code review, and a relay deploy that Graham approves separately.

## Why

Today an invitation is a QR code scanned from the keeper's screen, so the relative must be in the same room
(protocol 1.1, first-build scope). Many relatives live far away. Protocol section "Inviting a relative" already
plans a link for remote invites, with the F5 commit-reveal safety code (1.1 item 12, "before public release").

## What the person sees

1. Keeper: Invite > "Send by Messages" (next to the QR code). The share sheet opens with the link and one line:
   "Open this on your iPhone with Sinew installed. Then call me to check the code."
2. Relative: taps the link (or pastes it on the Join screen), gives a name, taps Ask to join. Their screen shows a
   six-digit code once both sides have revealed (below).
3. Keeper: sees "Linda wants to join", then the same six-digit code with "Read this to Linda on a call. Does Linda's
   screen show the same code?" and two buttons: **Codes match, add Linda** / **Codes don't match**. "Don't match"
   cancels the invitation and tells the keeper to make a new one. There is no Add button before the codes are shown.
4. The QR code in person stays the default and needs no code check, as now.

## Protocol changes (version 1.3 draft)

The invite link carries exactly what the QR carries today (familyID, keeper signPub hash, invite secret, role,
scopes), as `sinew://join?...` (parsed by the existing `Invite(url:)`). The app registers the `sinew` URL scheme;
a pasted link works too.

Commit-reveal safety code, so that someone who intercepted or forwarded the link cannot grind keys until the
six digits match:

1. Join request (unchanged fields) gains `commit = SHA-256("sinew-sas-commit-v1" || joinerSignPub || joinerAgreePub || nonceJ)`,
   with a fresh 32-byte `nonceJ`. The HMAC with the invite secret covers `commit` too.
2. The keeper's phone, on seeing a valid request, posts `keeperNonce` (fresh 32 bytes), signed by the keeper and
   bound to `inviteID` and the request number, to `joins/{inviteID}/{n}/keeper`.
3. The relative's phone fetches and verifies `keeperNonce` (keeper signPub is pinned by the link), then posts
   `nonceJ` to `joins/{inviteID}/{n}/reveal`, HMAC'd with the invite secret.
4. The keeper checks `nonceJ` against `commit`. Both phones compute
   `SAS = uint32(SHA-256("sinew-sas-v1" || inviteID || keeperSignPub || joinerSignPub || joinerAgreePub || keeperNonce || nonceJ)[0..<4]) mod 1_000_000`,
   shown as six digits.
5. Only after the keeper taps "Codes match" does the keeper write the manifest and seal keys, as in step 4 today.

Limits: one link, one successful join, 24 hours (as today); at most 3 join requests per remote invite (down from 5);
"Codes don't match" or a failed reveal retires the invite on the relay.

## Relay changes (relay/src/room.ts, needs Graham's go to deploy)

- Accept `joins/{inviteID}/{n}/keeper` (keeper-signed) and `joins/{inviteID}/{n}/reveal` (HMAC'd), once each.
- Retire an invite on the keeper's signed "cancel".
- New shared vectors in `relay/test/vectors.json` for commit, SAS and the new objects; both sides must pass.

## What doesn't change

Keys, envelopes, manifest format, scope keys and removal. In-person QR invites keep working with no code check.

## Questions for Fable

1. Is 6 digits with commit-reveal enough here (an attacker gets one guess per request, 3 requests per invite)?
2. Should the remote invite also require the relative to read the code back (two-way), or is keeper-reads enough?
3. Anything the relay learns from the extra objects that it doesn't learn today?
4. Is registering the `sinew` URL scheme acceptable, given that `Invite(url:)` already verifies every field?
