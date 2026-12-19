# Sinew sharing protocol, version 1 (draft for review)

Status: draft, 11 December 2026. Written before any sharing code, for Fable's review.

## Goals

1. Relatives contribute; nothing joins the family record until a keeper approves it.
2. Each relative reads only the sides they are given. A relative given only side A can never read side B, even with
   full access to the relay's storage.
3. The relay (our server) and Apple can never read family content.
4. Losing a phone does not lose the family record, if the recovery code or a co-keeper exists.

Non-goals for version 1: hiding metadata from the relay (who is in a family, object sizes and timing); taking back
what a removed member already downloaded; several devices per person; a web or Android client.

## Words

- **Family:** one shared record. Identified by a random 128-bit `familyID`.
- **Member:** one person on one device. Identified by `memberID` = first 16 bytes of SHA-256 of their signing public
  key.
- **Roles:** keeper (approves, invites, removes; holds every key), co-keeper (same as keeper), contributor (reads
  given scopes, suggests changes), viewer (reads given scopes).
- **Scope:** the unit of access, each with its own symmetric key: `core` (the keeper, partner, siblings, children:
  given to every member), `sideA`, `sideB`, and `private` (keepers only).
- **Epoch:** a scope key's generation. Removing a member starts a new epoch for every scope they held.

## Keys

| Key | Type | Where it lives |
|---|---|---|
| Device signing key | P-256 (Secure Enclave when available) | This device only |
| Device agreement key | P-256 (Secure Enclave when available) | This device only |
| Scope key (per scope, per epoch) | 256-bit symmetric | Keychain of members who hold that scope; relay holds it only sealed to each member |
| File key (per attachment) | 256-bit symmetric | Inside the sealed record that references the file |
| Vault seed | 256 random bits, shown once as the recovery code | Keychain (this device only) and the person's printed recovery code |

Algorithms (CryptoKit): AES-256-GCM for records and files; HPKE (`P256_SHA256_AES_GCM_256`, base mode) to seal a
scope key or a suggestion to one member's agreement key; ECDSA P-256 with SHA-256 for signatures; HKDF-SHA256 for
deriving keys from the vault seed.

## Objects on the relay

All bodies are opaque to the relay except the routing fields listed here.

| Path | Body | Who may write |
|---|---|---|
| `families/{familyID}/manifest` | Membership list, signed by a keeper | A keeper listed in the current manifest (the first manifest is trusted on first use) |
| `families/{familyID}/keys/{scope}/{epoch}/{memberID}` | Scope key sealed to that member with HPKE | A keeper |
| `families/{familyID}/records/{scope}/{recordID}` | Record envelope (below) | A keeper |
| `families/{familyID}/blobs/{blobID}` | Attachment sealed with its file key | A keeper, or a contributor for a pending suggestion |
| `families/{familyID}/inbox/{suggestionID}` | Suggestion sealed to every keeper with HPKE, signed by its author | Any member |
| `families/{familyID}/joins/{inviteID}/{n}` | Join request (below) | Anyone holding the invite secret |

**Manifest** (JSON, then signed): `familyID`, `version` (increments), `members` [{`memberID`, `signPub`, `agreePub`,
`displayName`, `role`, `scopes`, `addedAt`}], `epochs` {scope: n}, `signedBy`. The relay keeps every version and
rejects a manifest whose `version` is not exactly one more than the current one, or that a current keeper didn't sign.

**Record envelope:** `recordID`, `scope`, `epoch`, `type` (person, relationship, condition, story, photo, deletion),
`ciphertext` = AES-GCM(scope key, JSON of the record) with associated data `familyID|scope|epoch|recordID|type`,
`signedBy` (a keeper's memberID) and `signature` over the whole envelope. Readers check the signature against a
keeper in the manifest before applying it. The newest `updatedAt` inside the plaintext wins.

## Choosing a record's scope

- A person's own records (profile, conditions) use the person's side: `core`, `sideA` or `sideB`.
- Relationships use the stricter side of the two people.
- Stories and photos about several people: all core gives `core`; core plus one side gives that side; both sides
  give `private` by default, and the keeper can choose otherwise on the item ("Shared with").
- The keeper can mark any item `private`.

## Inviting a relative

1. The keeper picks the scopes and role. The keeper's phone makes a 256-bit invite secret and shows it as a QR code
   (in person) or a link (remote). `inviteID` = first 16 bytes of SHA-256(secret). Valid once, for 24 hours.
2. The relative's phone makes its own key pair, then posts a join request to `joins/{inviteID}`:
   `signPub`, `agreePub`, `displayName`, and HMAC-SHA256(secret, those fields). The relay sees no secret.
3. The keeper's phone checks the HMAC and shows a six-digit safety code made from both phones' public keys. The
   relative's phone shows the same code. In person, the QR scan is enough; for a link, they compare codes on a
   call before the keeper taps Add.
4. The keeper's phone writes a new manifest with the member, then seals each granted scope key to the member.

The link may also carry `n`, the inviter's first name, so the relative's phone can say it. It is display only: not signed, not part of the join request, and never sent to the relay. Older apps ignore it. A missing or unusable name is shown as "the person who invited you".

## Suggesting and approving

- A contributor never writes records. Each addition or edit becomes a suggestion: the proposed record plus a short
  note, sealed with HPKE to every keeper's agreement key, signed by the contributor, posted to `inbox`.
- Photos or audio in a suggestion go to `blobs` sealed with a fresh file key carried inside the suggestion.
- The keeper's Inbox shows each suggestion. Approve or Edit then approve re-signs it as a keeper record in the right
  scope. Decline deletes it from the inbox. The contributor's name stays on the record as its source.

## Removing a member

1. The keeper writes a new manifest without the member.
2. For each scope the member held, the keeper makes a new scope key (next epoch), seals it to every remaining
   holder, and re-encrypts that scope's records and file keys under it.
3. The relay rejects requests from the removed member at once, because they are no longer in the manifest.
4. Limit, stated in the app: anything the member already downloaded stays on their phone.

## Relay requests

Every request carries `X-Kin-Member`, `X-Kin-Time` (Unix seconds, accepted within 5 minutes) and `X-Kin-Signature`:
ECDSA over `method|path|time|SHA-256(body)` with the member's signing key. The relay checks the member is in the
current manifest and that the role allows the write (table above). Join requests are the one unsigned write, and
are limited to 5 per invite. Rate limits: 600 requests an hour per member, 50 MB of blobs a day per family.

The relay is a Cloudflare Worker with R2 storage. It stores what it is given, checks signatures and roles, and never
holds a key that opens content.

## Recovery

- The keeper's recovery code (52 characters, 256 bits) derives, with HKDF, the key that seals the encrypted backup.
  The backup holds every scope key the keeper has, the keeper's records and files, and the device keys' replacement
  plan below.
- Secure Enclave keys can't be exported, so on a new phone the keeper restores the backup, makes new device keys,
  and signs a manifest replacing their old member entry. That needs a keeper signature: the old device's, or a
  co-keeper's. **Without a co-keeper or the old phone, a restored keeper can read everything but must start a new
  family manifest and re-invite members.** Version 1 recommends naming a co-keeper.
- Members other than keepers recover by being invited again.

## What the relay can see

Family IDs, member IDs and public keys, display names inside the manifest (signed, not encrypted: to be encrypted in
version 2), roles and scope names, object counts, sizes and timing, and IP addresses. Never names of relatives,
stories, photos or health details.

## Open questions for review

1. Should display names in the manifest be sealed to members in version 1?
2. Is re-encrypting a whole scope on removal acceptable for families of up to about 200 people and 2 GB of photos,
   or should file keys alone be re-sealed?
3. Is trust on first use for the first manifest acceptable, given the keeper's phone writes it?

## Version 1.1 changes after review (Fable, 11 December 2026)

These override anything above that conflicts.

**First build scope (simplified, guarantees unchanged):** QR invites in person only (links later, with the F5
commit-reveal safety code); one keeper plus a recovery key, no co-keepers yet; items about both sides are always
`private` (no "Shared with" override); removal re-encrypts records only, not blobs.

1. **Pinned manifest chain (F1).** The invite QR carries `familyID` and SHA-256 of the keeper's `signPub`. Every
   manifest carries `prevHash` (SHA-256 of the previous manifest's exact bytes). Clients verify the chain from the
   pinned keeper, store the highest version seen, and refuse anything lower or unchained.
2. **Signed scope keys (F2).** Each sealed scope key is stored with a keeper signature over
   `familyID|scope|epoch|memberID|ciphertext`; the same string is the HPKE `info`. Clients verify before storing.
3. **Private by default for core and minors' health (F3).** Conditions for `core` people and for anyone under 18
   default to `private`. Sharing one is an explicit choice on the item.
4. **No names in the manifest (F4).** The manifest holds IDs, keys, roles and scopes only. A member's display name
   is a record in that member's own scope.
5. **Rollback protection (F6).** Every envelope carries a monotonic `rev` inside the associated data and the signed
   bytes. Each scope has a keeper-signed, encrypted head: sequence number and SHA-256 of the sorted
   `recordID:rev` list. Clients reject lower revs and a head older than the last one seen.
6. **Blobs and inbox (F7).** Blobs are write-once, `blobID` = SHA-256(ciphertext), and the record carries the hash.
   Only keepers read or delete inbox items. Viewers cannot write to the inbox.
7. **Exact bytes (F8).** Signatures are CryptoKit `rawRepresentation` (64 bytes, r||s); public keys are
   `x963Representation` (65 bytes); neither side pre-hashes. Manifests and envelopes are signed and stored as exact
   bytes and never re-serialised. Shared test vectors run in both the iOS tests and the relay tests.
8. **Atomic writes (F9).** One Cloudflare Durable Object per family serialises manifest and head writes; the first
   manifest is create-if-absent.
9. **Recovery key (F10).** HKDF from the vault seed derives a P-256 recovery signing key, listed in the manifest. It
   may only fetch the keeper's encrypted backup and replace the keeper's device entry. After any restore, every
   scope rotates. The backup holds scope keys, `familyID` and the manifest head; content is already on the relay.
10. **Device store (F11).** The local database and files use complete file protection and are excluded from iCloud
    device backup. Keychain items are ThisDeviceOnly. The encrypted backup file is the only backup path.
11. **Severity 2 items adopted now:** a request nonce and conditional writes, with the query string signed; record
    `type` inside the ciphertext; suggestion signature inside the seal, binding `familyID`, `suggestionID` and the
    recipients, plus a declined-ID list; rescoping as a new record plus a deletion; relationships between side A and
    side B people are `private`; per-family storage quota instead of the 50 MB daily cap; family creation limited to
    an allowlist during TestFlight; files over 4 MB sealed in 1 MB chunks; a spike confirms HPKE with Secure Enclave
    keys (fallback: software P-256 keys in the ThisDeviceOnly Keychain); a consent prompt when adding a living
    relative's health details; warnings on every export that leaves encryption.
12. **Before public release (not first build):** App Attest, encrypted display names for all members, links with
    commit-reveal safety codes, co-keepers, and a legal check (FTC Health Breach Notification Rule, Washington My
    Health My Data Act, GDPR).

## Record format note (build 1006)

- A partner relationship record may carry `ended: true` (divorced, separated or widowed). The field is optional and written only when true; absent means false. No key, envelope, signature or relay rule changes. Builds before 1006 ignore the field and drop it if they re-save that record.

## Record format note (change 45, other last names)

- A person record may carry `otherNames`, a list of other last names. The field is optional: a record without it (written by an older build) means "not stated", and applying it or approving a suggestion that lacks it keeps the stored list. Builds with this change always write the field, so an empty list clears. Readers clamp what they receive: at most 8 entries, 60 characters each, trimmed, no blanks, no repeats, none equal to the current or birth last name. The names are inside the person record, sealed in that person's scope, so exactly the members who can see the person see them. No key, envelope, signature or relay rule changes. Builds before this change ignore the field and drop it if they re-save that record; the keeper's stored list survives because a missing field never erases.

## Version 1.2: family lines (reviewed by Fable twice, 12 December 2026; all findings folded in)

Replaces the fixed `sideA` and `sideB` scopes with any number of family lines, so a blended family can keep, for
example, the keeper's mother's family, father's family, a former partner's family and a current partner's family
apart. Overrides anything above that conflicts. Guarantees unchanged: a member reads only the lines they are given,
and the relay reads nothing.

1. **Scope names.** A scope is `core`, `private`, or a line. A line's ID is `ln-` plus 16 lowercase hex characters
   (64 random bits), made on the keeper's device. The two lines every family starts with keep the IDs `sideA` and
   `sideB`, so earlier bytes stay valid. Valid scope strings: `^(core|private|sideA|sideB|ln-[0-9a-f]{16})$`; the
   `Scope` type validates this pattern and throws on anything else. **A line exists only if it has an entry in the
   manifest's `epochs`.** Clients and the relay reject any grant, record or head whose scope has no entry or is retired; there is
   no default epoch. The first manifest lists `core`, `private`, `sideA` and `sideB` at epoch 1. `retired` is always
   present and may be empty. The relay rejects a manifest that removes an `epochs` or `retired` entry or lowers an
   epoch. Every member scope must be `core` or a live line. Line IDs are never reused.
2. **One key per line.** Each line is its own scope with its own key, epochs, grants and signed head, exactly as
   `sideA` and `sideB` were. Grant `info`, record `aad` and head `aad` strings are unchanged apart from carrying the
   line ID in the scope field. A head's epoch must equal the manifest's epoch for that scope; clients and the relay
   reject others.
3. **Choosing a record's scope.** A person belongs to `core` or exactly one line (a person can't be in two lines). A
   record about people in more than one line is `private`; core plus one line gives that line. The app shows "Only
   you" with the reason when an item becomes private this way. Scopes are recomputed when a person moves. Narrowing is
   automatic. Widening is any change after which someone can read an item who could not before: `private` to a line
   or to `core`, a line to `core`, or a line to one with different holders. It needs the keeper's confirmation,
   showing how many items and who will see them.
4. **Line names are records, not manifest fields.** A new record type `line` (`id`, `name`, `colorIndex`,
   `sortIndex`) is sealed under that line's own scope. It is the first record written to a line, before its first
   head, for every line including empty ones. Its `recordID` is the fixed string `line`. Readers ignore one whose `id`
   differs from the envelope scope, cap `name` at 40 characters and clamp `colorIndex`. The keeper's device keeps
   lines in its local store, so names never depend on the relay. Readers show "Family line" when there is no valid
   `line` record, and ignore a `line` type under any other `recordID`, or any other type or a deletion at `recordID`
   `line`. `sideA` and `sideB` are ordinary lines in every way
   but their ID: they can be renamed and retired. `sideAName` and `sideBName` are removed from the core settings
   record; their values move to `line` records. Members given a line see its name.
5. **Granting lines.** A member's `scopes` is `core` plus any set of live lines; never `private` for a non-keeper.
   Taking a line from a member who stays starts a new epoch for that line, exactly as removal does; the relay deletes
   that member's grants for it. The same manifest that removes the line from the member raises that line's epoch;
   the relay rejects one that does not. Limit, stated in the app: photos and files already in that line stay
   readable to that member. A member's display name record stays in `core`.
6. **Retiring a line.** The manifest gains `retired` (a list of line IDs). Retiring a line adds it to `retired` and
   removes it from every member's `scopes` in the same manifest. The relay then refuses all writes and non-keeper
   reads for it and deletes its records, head and grants. Clients ignore anything under a retired scope and delete
   their local copy and key. A retired line never comes back. The keeper's app refuses to retire a line that holds any record other
   than its `line` record. People are moved out first (rescoping: new record plus
   deletion), following item 3.
7. **Limits and the relay.** At most 12 live lines (in `epochs`, not in `retired`; `sideA` and `sideB` count; `core`
   and `private` do not), and at most 64 `epochs` entries in all. The keeper's app enforces this when making a line;
   the relay enforces it on manifest writes; readers do not reject on count. The relay's fixed scope list becomes the
   pattern in item 1 plus the live-line check. Shared vectors gain a line-scoped envelope and grant, and rejection
   cases: an unknown line, an uppercase ID, a 13th line, a write to a retired line, a head at the wrong epoch, a line
   removed from a member without an epoch rise, a member scope naming a retired line, and an invite carrying an
   invalid scope (refused whole, never silently dropped).
8. **What others can see.** Every member can see how many lines exist and which member holds which line. The relay can
   also see record counts, sizes and timing per line. Only names and content are hidden. The app says so on the sharing screen.
9. **Old builds.** Sharing is never switched on in a build earlier than the first one that implements version 1.2
   (older builds can't decode an `ln-` scope). The first build with the full 1.2 client and relay is 0.1 (1009) or later.
10. **Not changed:** keys and their types, envelope and signature formats, the manifest chain, rollback heads,
    recovery, inbox and blob rules.
