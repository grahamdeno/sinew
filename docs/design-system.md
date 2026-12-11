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
| Rosewood | #A5525E | First side (default "Mom's side") and alerts |
| Sage | #7F9478 | Second side (default "Dad's side") fills |

Text variants that pass AA on Linen: gold ink #7D6320, sage ink #5C6E55, muted #6B5867. Cards #FCF9F5. Side tags
always carry a word; color is never the only signal.

## Type

Newsreader (bundled, OFL) for headings and names, scaled with Dynamic Type. System font for body text.

## Components

`Theme.swift`: PrimaryButtonStyle (Mulberry), GoldButtonStyle (approve), SecondaryButtonStyle, Tag, SectionLabel,
ScreenTitle, cardStyle, screenBackground. Views/Components: SideTag, AudienceLabel ("who can see this"),
InitialBadge, EmptyStateView, BannerView.

## Screens (build 1)

Welcome, Family tree, Person, Record a story, Photo archive, Vault, Family health, Invite a relative, Inbox, Pass it
down, plus Settings, Family sharing, Join, Restore.
