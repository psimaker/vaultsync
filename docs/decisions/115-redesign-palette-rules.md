# 115 — Draw the redesign in opaque sRGB colors with 4.8:1 for all text

**Status.** Accepted.

**Context.** The released tokens are Display P3 values, and their washes are translucent. What lies beneath a wash therefore changes the contrast of the text on it, and the secondary label falls to 4.7:1 on some washes over a card in light. Decision 044 asks for 4.8:1 for text on a wash but names only each wash's own text color. The redesign (decision 114) brings a new palette.

**Decision.** The redesign's palette keeps these rules:

1. Every color is one sRGB value for light and one for dark. Read as Display P3, the same numbers would draw more saturated blues and reds.
2. Washes are opaque. Only the hairline is translucent: the label color at 13 %.
3. Every text pair reaches 4.8:1 (WCAG 2 relative luminance): each wash's text color and the secondary label on that wash; the label, the secondary label, and accent text on the page and on a surface; and the text on the primary fill. A glyph reaches 3:1 on its wash.
4. Increase Contrast takes a stronger color from the same palette. An accent or status glyph takes the text color of its wash, and accent text takes the info text color. The primary fill takes accent text in light and info text in dark. The secondary label takes inactive text, and the label becomes black or white. The status text colors stay, because they already reach 7:1 on their washes.
5. "Starting" uses the inactive colors and "Syncing" the info colors.

Rejected:

- Translucent washes: one pair would have a different contrast on every background.
- Separate colors for Increase Contrast: a second palette to choose, measure, and keep in step with the first.

**Consequences.**

- `RedesignContrastTests` checks the floors and the opaque washes in light and dark, each with and without Increase Contrast, and that Increase Contrast lowers no pair. A color that misses its floor is changed; the floor stays.
- The accent color is for glyphs and fills only. It reaches 4.55:1 on a surface and 4.19:1 on its wash in light, so text uses the accent text color, as in decision 044.

**Links.** PR #651; decisions 044, 114; `ios/VaultSync/Resources/Theme.swift`.
