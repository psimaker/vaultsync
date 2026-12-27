# 116 — Leave out the system's hyphens in German before iOS 27

**Status.** Accepted.

**Context.** On iOS 18 and iOS 26 a German text on several lines could lose its last words to "…", although nothing limits its lines (#677). In German, alone of the app's languages, the system hyphenates wherever that saves room. SwiftUI measured such a text with its hyphens and drew it with other lines, so it needed one line more than it had. In renderings of the app's German texts, 53 of 14,592 lost words at the default text size, 185 of 21,536 at the largest. iOS 27 draws the lines it measured. English and Spanish lost none.

**Decision.** Before iOS 27 the app in German sets its texts without the system's hyphens: `keepingGermanTextWhole` sets the window's typesetting language to Swiss German, "gsw". With it no text lost words. It is off in every other language, from iOS 27 on, and while VoiceOver, Switch Control, or Speak Screen can read the screen aloud, because the setting is also a text's speech language.

A text with a language of its own keeps that one, and `Text("…")` has its translation's. A text that can wrap is made with `L10n.tr`.

Rejected:

- "zxx", no linguistic content: the system takes the closing mark “ for an opening one, begins a line with it and breaks the next word.
- Other frames, or a hidden copy that asks for the height: the lines drawn still differ.
- Drawing each line as measured with a `TextRenderer`: a text taller than 8,192 pixels stays blank.
- Dutch, which hyphenates most German words correctly: a Dutch voice could speak German texts.
- The setting on the root view: it does not reach sheets and popovers.

**Consequences.**

- The choice rests on iOS 18 and iOS 26 having no hyphenation for "gsw", as measured on 18.0 and 26.5.
- Many German texts break elsewhere, and some get a line taller.
- A word longer than its line breaks at any letter, without a hyphen: rarely at the default text size, often at the accessibility sizes.
- With such a reader on, German texts can still lose words.
- When the app requires iOS 27, `GermanTypesetting.swift` and its call are deleted.
- `Issue677GermanTextTests` holds the rule, draws the texts that lost words, and finds a new string key.

**Links.** Issue #677; decision 005; `ios/VaultSync/Views/GermanTypesetting.swift`.
