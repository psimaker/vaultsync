# 056 — The socket's answer names the Hubs that answered; its words and `needs` stay

**Status.** Accepted.

**Context.** When several Hubs answer, the agent refuses with `needs: hub`, because a code goes only to the Hub the person chose (decision 045). The terminal offers a numbered list; the menu could only ask for an address under the refusal's words (#250). A Finder drag replaces the app while the old menu-bar app runs on, so the two ends of the socket can differ.

**Decision.** `PairResult` gains `hubs` (`name`, `address`) beside the refusal. A menu that gets `hubs` offers them by name and sends the chosen one's address as `hub`, as `--hub` does; the agent checks it like any other. One that gets none asks for an address, as before. The refusal's words and `needs: hub` stay as they were, and on Linux the list of Hubs starts with a row that chooses nothing, as the list of vaults does (decision 055).

**Why.** A field an older client ignores needs no new path or version (decision 049), and each mix of versions keeps working: a v0.2.0 menu beside a new agent asks for the address under the words it knows, a new menu beside a v0.2.0 agent does the same. A Hub's name is only a hint from the network and can claim anything, so the row begins with its address, the one field an answer cannot write. The name loses its control and format characters and its line and paragraph separators, which could reverse or hide the address (the joiners U+200C and U+200D go with them), and a left-to-right mark (U+200E) follows the address and the space after it: an IPv4 address has no letter, so one Hebrew or Arabic letter in the name laid the whole row out from the right, the name's words first and the address last. A row is read back by its tag or number, never its words. Beside an agent that sends no `hubs`, its sentence is shown above the address prompt without those characters as well, its own line breaks kept: desktop-v0.2.0 puts names into it as they came.

**Rejected alternatives.** A new `needs` value for the list: a v0.2.0 menu would read it as a flag it cannot ask for and end the pairing. Parsing the names from the refusal (decision 050). The menu searching for Hubs itself: it talks to nothing but the agent (decision 048). Preselecting the first Hub: Return would send the code to whichever answered first.

**Links.** #250; decisions 045, 048, 049, 050, 055.
