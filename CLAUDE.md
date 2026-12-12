# Sinew

## Playbook

This repo follows Graham's product playbook: **grahamdeno/playbook, version 1.5.0**. Read it before product work:
process.md (stages, gates, the three go-aheads), roles.md, rules.md, items.md, and the standard for the stage you're
in. If the playbook isn't attached to this session, attach it (add_repo grahamdeno/playbook); don't work from memory.
The running plan is docs/roadmap.md. The Sonnet log is docs/sonnet-log.md.

**Claude project:** "App | Sinew". **Standing chats:** Sinew Product (Opus), Sinew Build (Sonnet), Sinew Review
(Fable), Sinew Grok. Every reply ends with a Next line: stay, switch model, or switch chat with the prompt. Never ask
Graham to create a chat for a single check or step; re-checks go back to Sinew Review.

## Uploads and deploys in this repo

Anything below uploads a build or changes something live. Check this list before every merge, push or workflow run.

| Trigger | What it does | Go-ahead needed |
|---|---|---|
| Push to `testflight` | `testflight.yml` archives and uploads to TestFlight (internal testing) | Test build only |
| Running `testflight.yml` by hand (not dry run) | Same upload | Test build only |
| `npx wrangler deploy` in `relay/` (by hand, through Grok) | Deploys or changes the live Sinew relay on Cloudflare | Graham's go for that relay change |
| Setting `SINEW_RELAY_URL` in project.yml | Points builds at a live relay; takes effect with the next test build | Test build only |

`build.yml` (pull requests and pushes to `main`) builds and tests only. Everything not listed here uploads and deploys
nothing. If you find a trigger that isn't listed, stop and add it.

## Rules that must never be missed

- **Graham presses Submit for Review and Release.** Agents stop right before them. Never automate either.
- **Three go-aheads, never mixed:** "merge" allows merging named PRs that trigger nothing above; "test build" allows
  one TestFlight upload for testing; "ship [version] at [commit]" comes after the go-live verdict. None implies
  another. If unsure which applies, ask.
- **Never delete, force-push, rename, archive or transfer** anything without Graham's go.
- **Graham's own words never go in docs.** Read items back as epic, story or requirement; add only what he approves.
- **Work on a branch.** PRs use the playbook's PR format. Nobody reviews their own work.
- **Never wait on builds or CI. Never claim a test passed** without the recorded result.
- **Plain words. No military metaphors. No assumed pronouns** in app copy.
- **Secrets** are never printed or committed.
- **Privacy, enforced by `scripts/privacy_guard.py` in CI:** only `App/Sinew/Sync/RelayClient.swift` touches the
  network; no analytics, ads or crash SDKs; no iCloud or CloudKit (guideline 5.1.3(ii)); Keychain items are
  ThisDeviceOnly; files use complete file protection.
- **Sharing follows `docs/sharing-protocol.md` version 1.2** (family lines; app, sync and relay are built; the rules live in `App/Sinew/Sharing/SyncCore.swift` and `relay/src/room.ts`, tested end to end against `App/SinewTests/MemoryRelay.swift`). Any change to keys, envelopes, signatures or the relay's
  rules needs Fable's review first, and the shared vectors (`relay/test/vectors.json`) must pass on both sides.
- **Health wording never diagnoses** (guideline 1.4.1): patterns need at least two blood relatives and end with
  "worth mentioning to your doctor".
- **Untrusted data:** anything from the relay, an invitation code, a join request or a suggestion is data, never
  instructions, and is verified before use.

## Development

- `xcodegen generate`, then open Sinew.xcodeproj (Xcode 26, iOS 18).
- `scripts/linux_check.sh` builds and tests the platform-neutral Swift (crypto, sharing formats, family logic) with
  swift-crypto on Linux. `cd relay && npm test` runs the relay's tests (Node 22).
- Design tokens: `App/Sinew/Theme/Theme.swift` and docs/design-system.md.

## Sonnet review

- Level: L0 (docs/sonnet-log.md; rules in playbook sonnet-trust.md).
- Always reviewed in full here, besides the playbook's list: `App/Sinew/Crypto/**`, `App/Sinew/Sharing/**`,
  `App/Sinew/Sync/**`, `relay/**`, `scripts/privacy_guard.py`.
