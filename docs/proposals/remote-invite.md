# Proposal: inviting a relative who isn't in the room (change 40)

Status: revision 3, 16 December 2026. Revision 2 answered Fable's review of `8b8914e`; revision 3 adds Fable's
X1, X2 and low clarifications on `f7fdd8e` (Fable: ready to code once these are in)
(`/mnt/project-files/sinew/fable-remote-invite-review-2026-12-16.md`, verdict "ready after fixes").
No code until Fable passes this revision. Graham approved building change 40 on 16 December; it ships only after
this review, the code review, and a relay deploy that Graham approves separately.

## Why

Today an invitation is a QR code scanned from the keeper's screen, so the relative must be in the same room
(protocol 1.1, first-build scope). Many relatives live far away. Protocol section "Inviting a relative" already
plans a link for remote invites, with the F5 commit-reveal safety code (1.1 item 12, "before public release").

## Who this protects against

| Attacker | What they hold | What stops them |
|---|---|---|
| Someone who sees the link (carrier, forwarded message, another app) | Invite secret | The code check on the call |
| The relay, or whoever breaks into it | No secret | Cannot forge a join request |
| The relay working with a link holder | Secret, plus control of what each phone sees | The code check, with the limits held on the keeper's phone (rule K2) |
| Someone who rewrites the link in transit | A link to their own family | The call: no request arrives, or the code is wrong |

The check is only as good as the call: it assumes the keeper recognises the relative's voice. The doc and the
keeper's screen both say "on a call".

## What the person sees

1. **Keeper:** Invite > "Send by Messages" (next to the QR code). This always makes a **new** invitation; the QR on
   screen is never the same invitation as a link (rule K1). The share sheet text is written for the paste path,
   because a `sinew://` link may not be tappable in Messages:
   "Linda, here's your invitation to our family in Sinew. Install Sinew, open it, tap Join a family, then tap Paste.
   (If the link below is tappable, tapping it does the same.) Then call me to check a code."
2. **Relative:** taps the link or pastes it on the Join screen, gives a name, taps Ask to join. Their screen says
   "Waiting for Graham…", then, only after their reveal has been sent and accepted, shows the six-digit code as two
   groups of three with leading zeros ("042 917") and "Read this code to Graham on a call." A **Cancel request**
   button is always visible.
3. **Keeper:** sees "Linda wants to join". After the relative's reveal matches the commit, the keeper's screen shows
   "Call Linda and ask for the six-digit code on her screen" and a number field. It never shows the code.
   - Right code: the screen shows what will be granted and one button: **Add Linda as a contributor to Linda's
     family and core** (role and family lines filled in from the invite).
   - Wrong code: one retry for a typing mistake ("That code doesn't match. Check with Linda and type it again").
     A second wrong code cancels the invitation and says "Ask Linda to tap Cancel request, then send a new
     invitation."
   - There is no Add button before the right code is typed.
4. **In person:** the QR code stays the default and needs no code check, as now.
5. **A phone that already has a family record ignores invitation links** (today `RootView.swift`,
   `app.isSetUp ? nil`). This is a rule, with a UI test, so it survives later changes. Opening a link never changes
   anything by itself: the relative still types a name and taps Ask to join.

## Rules on the keeper's phone (not the relay's)

The relay cannot be trusted to hold these. The keeper's phone stores, per remote `inviteID`, in the encrypted store:
`remote = true`, the request hashes seen with their request numbers, each request's saved `keeperNonce`, attempt counts and a `dead` flag.

- **K1. Remote invites always need the check.** An invite made by "Send by Messages" is marked `remote` before the
  share sheet opens. A request on a remote invite without a valid `commit` and matching reveal is never addable;
  the keeper sees "Linda's copy of Sinew needs updating before she can join." A link and an on-screen QR never share
  a secret.
- **K2. One keeper nonce per request, keyed by the request's exact bytes.** `keeperNonce` is made once per
  `SHA-256(exact request bytes as fetched)`, saved against that hash before it is sent, and only that saved value is
  ever resent for that hash, whatever the relay reports. If a different request (different hash) appears under a
  request number already answered, the invite is dead (K4): a relay could otherwise show request A, collect its
  nonce, then show a request B chosen with that nonce known.
- **K3. Three requests per remote invite.** The keeper's phone counts distinct request hashes itself and stops
  answering after three, whatever the relay says.
- **K4. Dead stays dead.** A wrong code typed twice, a reveal that doesn't match the commit, a bad signature or HMAC,
  or the keeper's Cancel marks the invite dead locally, then asks the relay to retire it. A dead invite is never
  answered again.
- **K5. Add only what was checked.** On the right code, the keeper adds exactly the keys held locally from that
  request (the ones the commit covered). It never fetches the request again.
- **K5a. Several pending requests.** The keeper types one code. The phone compares it with every pending request on
  that invite whose reveal has matched, and adds the one that matches. If more than one matches, the invite is dead
  (K4) and nobody is added.
- **K6. More than one phone is a warning.** If requests on one remote invite come from two different signing keys,
  the keeper sees "More than one phone answered this invitation. It may have been forwarded." with **Cancel and send
  a new one** as the default button. Each request is still checked on its own if the keeper goes on.

## Rules on the relative's phone

- **J1.** `nonceJ` is made once per request, saved before the commit is sent, and never made again for that request.
- **J1a.** The relative's phone accepts the first valid `keeperNonce` for its request, saves it, and reveals once.
  A second, different `keeperNonce` for the same request is a failure: "This invitation can't be checked. Ask for a
  new one." The relative hashes the exact request bytes it sent, and the relay stores join requests byte for byte,
  so both phones hash the same bytes.
- **J2.** A relative is not a member yet and cannot read the manifest, so the keeper's object at
  `joins/{inviteID}/{n}/keeper` carries the keeper's signing public key. The phone checks its hash against the pin in
  the link, and only then verifies the signature on `keeperNonce`. Any failure: "This
  invitation can't be checked. Ask for a new one."
- **J3.** The code is shown only after the reveal has been posted and the relay has accepted it.

## Protocol changes (version 1.3 draft)

Notation: `||` joins byte strings; every variable-length field is prefixed with its length as a 4-byte big-endian
integer; keys are P-256 public keys in x963 form, 65 bytes (protocol 1.1 item 7); nonces are 32 bytes; `n` is a 4-byte big-endian request number.

The link carries what the QR carries today (familyID, keeper signPub hash, invite secret, role, scopes) as
`sinew://join?...`, parsed by the existing `Invite(url:)`. The app registers the `sinew` URL scheme. A pasted link
works the same.

1. **Commit.** The join request (existing fields) gains
   `commit = SHA-256("sinew-sas-commit-v1" || joinerSignPub || joinerAgreePub || nonceJ)`.
   The existing HMAC with the invite secret covers `commit` too.
2. **Keeper nonce.** On a valid request the keeper posts to `joins/{inviteID}/{n}/keeper`:
   `keeperNonce`, the keeper's signing public key (J2), and a signature by the keeper's signing key over
   `"sinew-sas-keeper-v1" || familyID || inviteID || n || SHA-256(exact request bytes as fetched) || keeperNonce`.
3. **Reveal.** The relative verifies it (J2) and posts `nonceJ` to `joins/{inviteID}/{n}/reveal`, HMAC'd with the
   invite secret over `"sinew-sas-reveal-v1" || inviteID || n || nonceJ`.
4. **Check and code.** The keeper checks `nonceJ` against `commit` (K4 on failure). Both phones compute
   `k = HKDF-SHA256(ikm: inviteSecret, salt: empty, info: "sinew-sas-v1", length: 32)` and
   `SAS = uint32_be(HMAC-SHA256(k, familyID || inviteID || n || commit || role || scopes || keeperSignPub || joinerSignPub || joinerAgreePub || keeperNonce || nonceJ)[0..<4]) mod 1_000_000`,
   where `role` is one length-prefixed UTF-8 string and `scopes` is the sorted scope ids, count-prefixed, each
   length-prefixed. Keying with the invite secret hides the code from the relay. The code is never used as a key or
   password.
5. **Add.** Only after the keeper types the right code and taps the Add button does the keeper write the manifest
   and seal keys, as in step 4 today (K5).

Limits: one link, one successful join, 24 hours (as today); three requests per remote invite, enforced on the
keeper's phone (K3) and also on the relay as a second line.

## Relay changes (relay/src/room.ts, needs Graham's go to deploy)

- Accept `joins/{inviteID}/{n}/keeper` (keeper-signed) and `joins/{inviteID}/{n}/reveal` (HMAC'd), once each;
  a second write is refused. The phones do not depend on this (K2, J1).
- Retire an invite on the keeper's signed cancel. Three requests per remote invite.
- The relay learns that an invite is remote, when both phones were online, and whether a check failed (a cancel
  right after a reveal). That is timing and metadata, which version 1 already lists as not hidden. It cannot
  compute the code. Names stay sealed.

## Test vectors (`relay/test/vectors.json`, both sides must pass)

Positive: commit, keeper-nonce signature, reveal HMAC, the HKDF key and the six-digit code (including one with a
leading zero).

Rejection: a request without `commit` on a remote invite (K1); a reveal that doesn't match the commit; a second,
different `keeperNonce` for the same request (K2, J1a); a different request shown under an already answered
request number (K2, X1); two pending requests that both match the typed code (K5a); a fourth request (K3); any request or reveal after cancel (K4);
a keeper-nonce signature over different request bytes; a keeper key that doesn't match the link's pin (J2).

## Before public release (not TestFlight)

Replace the `sinew://` link with an `https` universal link that only Sinew can claim, with the invite secret after
`#` so it is never sent to a server, and an "install Sinew" page when the app is missing.

## What doesn't change

Keys, envelopes, manifest format, scope keys and removal. In-person QR invites keep working with no code check.

## Changes from revision 1 (Fable's findings)

| Finding | Where |
|---|---|
| R1 link invites always checked; link and QR never share a secret | K1, step 1 of what the person sees |
| R2 limits on the keeper's phone; nonces saved once | K2–K5, J1 |
| Q2 relative reads, keeper types (one retry) | Step 3 of what the person sees |
| Q4 existing family ignores links; share text for the paste path; universal link later | Steps 1 and 5, "Before public release" |
| R3 second phone warning | K6 |
| R4 relative told to cancel on mismatch | Step 3 |
| R5 whole exchange bound, keyed with the secret; nonce signed over request hash | Protocol steps 2 and 4 |
| R6 how the relative gets the keeper key | J2 |
| R7 display order | J3, step 3 |
| R8 scope on the Add button | Step 3 |
| R9 rejection vectors | Test vectors |
| X1 nonce keyed by request hash, not number; relative accepts one keeper nonce | K2, K3, J1a |
| X2 P-256 x963 keys, 65 bytes | Notation |
| Low (a) several pending requests | K5a |
| Low (b) keeper key carried in the keeper object | J2, protocol step 2 |
| Low (c) relay stores requests byte for byte | J1a |
