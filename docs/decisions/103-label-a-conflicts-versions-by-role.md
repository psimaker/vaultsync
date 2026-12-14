# 103 — Label a conflict's versions by role, not by device

**Status.** Accepted. Amends 087.

**Context.** When Syncthing receives a change that conflicts with its local file, it renames the local file to `<name>.sync-conflict-<date>-<short ID>.<ext>` and puts the incoming file in its place. The short ID is the incoming file's `ModifiedBy`: the author of the change that won. The copy holds the text that lost on the device that made it, this iPhone or any other. The comparison labeled the note "This Device" and the copy "Other Device (<short ID>)": both labels were reversed whenever this iPhone made the copy, and a copy from elsewhere could name this iPhone's own index as the other device. Since decision 087 a VaultSync folder's changes carry the folder's index ID, so a name can also be an index no paired device has, including an earlier index of this iPhone's.

**Decision.** The two sides are named by role: "Current Note" for the file under the note's name, "Conflict Copy" for the copy. Buttons, hints, confirmations and results say what happens to those two files. One line names the author of the winning change:

- "this iPhone" when the bridge reports the name as one of this iPhone's: its short ID or the folder's current index ID;
- a paired device's name, in quotation marks, when the name equals the first group of exactly one paired device's ID and that device has a name;
- otherwise the ID itself, without quotation marks and without a word for a device.

The conflict list shows the copy's date and the same line.

Rejected: labeling each side with the device whose text it holds. A copy made on this iPhone and one made elsewhere carry the same name and flag, so the app cannot know whose text a side holds. Reading Syncthing's index for each version's author: the role is always known and is enough to choose.

**Consequences.** No text attributes a side's content to a device. A copy from another VaultSync with decision 087, or one named after an earlier index of this iPhone's, shows an ID: its name matches no paired device, and nothing stores earlier indexes. The three actions are unchanged. The match relies on Syncthing's short ID being the first group of a device ID, which a test checks against a running engine.

**Links.** #544, #331; decisions 066, 087; `ios/VaultSync/ViewModels/ConflictLabels.swift`, `Issue544ConflictLabelsTests`.
