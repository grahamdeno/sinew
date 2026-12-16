# Sinew design system

Approved by Graham, 11 December 2026 (palette and the 10-screen set on the "1.0 screens: final palette" canvas page).

## Color

| Token | Hex | Use |
|---|---|---|
| Plum Noir | #3B1E36 | Brand, headers, icon |
| Night Plum | #22111F | Dark backgrounds, body text |
| Mulberry | #6E3A63 | Buttons, selected states |
| Orchid Mist | #B89AB4 | Tints, chips, dividers (never text) |
| Heirloom Linen | #F5EFE8 | Light background |
| Antique Gold | #C9A14E | Approvals and highlights (fill only; Night Plum text on it, 7.4:1) |
| Rosewood | #A5525E | Family line color (first line by default); never errors |
| Sage | #7F9478 | Family line color (second line by default) fills |
| Error | #B3261E | Errors and failed actions only (6.0:1 on Linen), always with words |

Text variants that pass AA on Linen: gold ink #7D6320, sage ink #5C6E55, muted #6B5867. Cards #FCF9F5.

Family lines (any number, up to 12) cycle four colors by `colorIndex`: Rosewood on Rosewood tint, sage ink on sage
tint, gold ink on gold tint, Mulberry on plum tint. Line tags always carry the line's name; color is never the only
signal.

## Type

Newsreader (bundled, OFL) for headings and names, scaled with Dynamic Type. System font for body text (decided
12 December 2026, in place of Inter: better at small sizes and follows the phone's text size).

## Components

`Theme.swift`: PrimaryButtonStyle (Mulberry), GoldButtonStyle (approve), SecondaryButtonStyle, Tag, SectionLabel,
ScreenTitle, cardStyle, screenBackground. Views/Components: SideTag, AudienceLabel ("who can see this"),
InitialBadge, EmptyStateView, BannerView. Views/Family/FamilyCanvas: the drawn tree (PersonBox with portrait and
line color bar, EmptyBox dashed "add" box, connector lines, pinch and zoom buttons).

## Interaction rules (16 December 2026)

- **One primary action per screen, at the bottom** (`View.bottomAction` in Theme.swift), never top right. Cancel stays
  top left.
- **The thing you tap is the thing that acts:** tapping the person in the middle of the tree opens their page; every
  long-press or swipe action also has a visible button and a VoiceOver action.
- **Confirm only what can't be undone**; never confirm a save. Questions that change a save (consent for a living
  relative's health) sit above the button, not in a pop-up after it.
- **Light appearance only** until a Night Plum dark theme is designed.

## Screens (build 1)

Welcome, Family tree, Person, Record a story, Photo archive, Vault, Family health, Invite a relative, Inbox, Pass it
down, plus Settings, Family sharing, Join, Restore.

## Dark mode, scale and journeys (changes 11 to 20, 16 December 2026)

- **Dark mode follows the system.** Night Plum #22111F is the dark background, cards #2F1C2B. Every Palette text role
  has a dark value that passes AA on both (checked: ink 15.7:1, muted 8.6:1, plum headings 13.6:1, line inks 8.6 to
  10.6:1, error #F2B8B5 10.5:1). Mulberry buttons are #8E4E80 in dark (white text 5.9:1). `Palette.brandSurface` is
  for plum panels with white text (banners, Vault scan card, family card); the error banner keeps #B3261E with white.
- **Scale:** `Space` (4, 8, 12, 16, 24, 32), `Radius` (control 12, card 16, panel 18), `TypeRamp` (display 34,
  title 28, heading 22 in Newsreader; body, label, caption in the system font). Every button is 50 pt tall with
  12 pt corners. Section labels are sentence case, footnote semibold.
- **Empty states carry the action** that fills them where there is one (`EmptyStateView(actionTitle:action:)`).
- **Setup ends on the tree.** The recovery code is asked for only before inviting or backing up.
- **Invite starts from a person's page** (keeper, living relatives who aren't members yet).
- **Typing a name that's already in the tree** offers "Already in the tree? Link …" in place of a duplicate.
- **Undo instead of "Are you sure?"** for steps that can be put back: declining a suggestion (sent after 5 seconds)
  and the keeper removing a link (put back as a new link). Failures show as an error banner with an icon.
- **The tree has one control** (Centre). Search sits at the bottom; "Add someone on their own" is in the list;
  "Build my tree with questions" is in Settings. Zoom in and out are accessibility actions; pinch still works.
- **Vault** takes papers from Files (PDF or picture, 50 MB at most) and Photos (one page per picture).
- **App Shortcut** "Record a story" (Siri, Spotlight, Action button). A Control Center control needs a widget
  extension and a new bundle ID, so it waits for Graham's go.
