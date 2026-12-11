import Foundation
import Testing
@testable import VaultSync

/// Syncthing names a conflict copy after the device whose change won, on
/// whichever device made the copy, so the copy can hold this iPhone's text or
/// another device's. The comparison called the note "This Device" and the copy
/// "Other Device", which was reversed when this iPhone made the copy (#544).
@Suite("The conflict list and comparison name each side by its role and attribute only the winning change (#544)")
struct Issue544ConflictLabelsTests {

    // MARK: - The bridge's flag reaches the app

    @Test("A copy named after this iPhone's index keeps the bridge's thisDevice flag")
    func thisDeviceSurvivesTheModel() throws {
        let json = #"[{"originalPath":"only-here-newer.md","conflictPath":"only-here-newer.sync-conflict-20261211-000617-JLTAVOC.md","conflictDate":"20261211-000617","deviceShortID":"JLTAVOC","thisDevice":true}]"#
        let decoded = try JSONDecoder().decode([SyncthingManager.ConflictInfo].self, from: Data(json.utf8))
        let encoded = try JSONEncoder().encode(decoded)
        let object = try #require(try JSONSerialization.jsonObject(with: encoded) as? [[String: Any]])
        #expect(
            object.first?["thisDevice"] as? Bool == true,
            "the app's ConflictInfo drops the bridge's thisDevice: \(String(decoding: encoded, as: UTF8.self))"
        )
    }

    @Test("A list without thisDevice still decodes, and no copy in it is this iPhone's")
    func aListWithoutTheFlagDecodes() throws {
        let json = #"[{"originalPath":"a.md","conflictPath":"a.sync-conflict-20261211-000617-ABCDEFG.md","conflictDate":"20261211-000617","deviceShortID":"ABCDEFG"}]"#
        let decoded = try JSONDecoder().decode([SyncthingManager.ConflictInfo].self, from: Data(json.utf8))
        #expect(decoded.count == 1)
        #expect(decoded.first?.thisDevice == false)
    }

    @Test("The views label a decoded copy by the bridge's flag and the decoded devices' names")
    func theViewsReadTheDecodedLists() throws {
        let conflicts = #"[{"originalPath":"a.md","conflictPath":"a.sync-conflict-20261211-000617-4G7IEQ4.md","conflictDate":"20261211-000617","deviceShortID":"4G7IEQ4","thisDevice":true},{"originalPath":"b.md","conflictPath":"b.sync-conflict-20261211-000617-4G7IEQ4.md","conflictDate":"20261211-000617","deviceShortID":"4G7IEQ4","thisDevice":false}]"#
        let devices = #"[{"deviceID":"4G7IEQ4-UG7G2YH-SUPZTAU-KUV3MWA-VQP4MNU-2J2HDN3-AH4KJGR-5WZAHAK","name":"MacBook","connected":true}]"#
        let decoded = try JSONDecoder().decode([SyncthingManager.ConflictInfo].self, from: Data(conflicts.utf8))
        let paired = try JSONDecoder().decode([SyncthingManager.DeviceInfo].self, from: Data(devices.utf8))
        try #require(decoded.count == 2)
        #expect(ConflictLabels(conflict: decoded[0], devices: paired).source == .thisIPhone)
        #expect(ConflictLabels(conflict: decoded[1], devices: paired).source == .device(name: "MacBook"))
    }

    // MARK: - Rows A to F

    struct Paired: Sendable {
        let deviceID: String
        let name: String
    }

    /// A row's name is a device's short ID, or this iPhone's folder index before
    /// the removal (JKMDXMU) or after the accept (JLTAVOC): VaultSync's Syncthing
    /// names a folder's changes after its local index, as `TestIssue331_CombiningAShareWithAnEarlierCopy` asserts.
    static let peer = Paired(deviceID: "KNC626L-IZTWT4S-BZSBSTE-FTEBQZ3-KEDPOT5-FNXS7AE-7RRVEAL-JYCDEA2", name: "Home Server")
    static let macBook = Paired(deviceID: "4G7IEQ4-UG7G2YH-SUPZTAU-KUV3MWA-VQP4MNU-2J2HDN3-AH4KJGR-5WZAHAK", name: "MacBook")

    struct Row: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let deviceShortID: String
        let thisDevice: Bool
        let paired: [Paired]
        let source: ConflictLabels.Source
        let attribution: String
    }

    static let rows: [Row] = [
        Row(testDescription: "A: this iPhone takes a paired device's change",
            deviceShortID: "KNC626L", thisDevice: false, paired: [peer, macBook],
            source: .device(name: "Home Server"), attribution: "In conflict with a change from “Home Server”"),
        Row(testDescription: "A: this iPhone takes the change of a device it is not paired with",
            deviceShortID: "KNC626L", thisDevice: false, paired: [macBook],
            source: .id("KNC626L"), attribution: "In conflict with a change made under the ID KNC626L"),
        Row(testDescription: "B: another device takes this iPhone's change, named after the folder's index",
            deviceShortID: "JLTAVOC", thisDevice: true, paired: [peer, macBook],
            source: .thisIPhone, attribution: "In conflict with a change from this iPhone"),
        Row(testDescription: "C: this iPhone takes its own change from before a removal",
            deviceShortID: "JKMDXMU", thisDevice: false, paired: [peer, macBook],
            source: .id("JKMDXMU"), attribution: "In conflict with a change made under the ID JKMDXMU"),
        Row(testDescription: "D: a deletion from before a removal wins",
            deviceShortID: "JKMDXMU", thisDevice: false, paired: [peer, macBook],
            source: .id("JKMDXMU"), attribution: "In conflict with a change made under the ID JKMDXMU"),
        Row(testDescription: "E: a paired device took another paired device's change",
            deviceShortID: "4G7IEQ4", thisDevice: false, paired: [peer, macBook],
            source: .device(name: "MacBook"), attribution: "In conflict with a change from “MacBook”"),
        Row(testDescription: "E: a paired device took the change of a device this iPhone is not paired with",
            deviceShortID: "4G7IEQ4", thisDevice: false, paired: [peer],
            source: .id("4G7IEQ4"), attribution: "In conflict with a change made under the ID 4G7IEQ4"),
        Row(testDescription: "F: the note edited again after the conflict, labelled as its row",
            deviceShortID: "KNC626L", thisDevice: false, paired: [peer, macBook],
            source: .device(name: "Home Server"), attribution: "In conflict with a change from “Home Server”"),
    ]

    @Test("Each row names the winning change truly; the sides are the note and the copy", arguments: rows)
    func row(_ row: Row) {
        let labels = ConflictLabels(
            deviceShortID: row.deviceShortID,
            thisDevice: row.thisDevice,
            pairedDevices: row.paired.map { (deviceID: $0.deviceID, name: $0.name) }
        )
        #expect(labels.source == row.source)
        #expect(labels.attribution == row.attribution)
        #expect(labels.listSubtitle(date: "Oct 5, 2026") == "Oct 5, 2026 · " + row.attribution)
        #expect(ConflictLabels.title(.note) == "Current Note")
        #expect(ConflictLabels.title(.copy) == "Conflict Copy")
    }

    // MARK: - A paired device's name

    @Test("A copy named after another VaultSync's folder index matches no paired device and shows the ID")
    func anIndexNameShowsTheID() {
        // DQO77KC's changes are named after its folder's index, JLTAVOC (decision 087).
        let otherVaultSync = (deviceID: "DQO77KC-D5NWY42-A2V22VO-WJE3HDE-3B2M67I-GXH5GOE-SOYSAUP-FSIAPAT", name: "Second iPhone")
        let labels = ConflictLabels(deviceShortID: "JLTAVOC", thisDevice: false, pairedDevices: [otherVaultSync])
        #expect(labels.source == .id("JLTAVOC"))
        // A version it wrote before decision 087 carries its short ID.
        let earlier = ConflictLabels(deviceShortID: "DQO77KC", thisDevice: false, pairedDevices: [otherVaultSync])
        #expect(earlier.source == .device(name: "Second iPhone"))
    }

    @Test("Only the whole first group of a device ID matches, in any spelling of the ID")
    func onlyTheFirstGroupMatches() {
        let id = Self.macBook.deviceID
        #expect(ConflictLabels.shortID(ofDeviceID: id) == "4G7IEQ4")
        #expect(ConflictLabels.shortID(ofDeviceID: id.lowercased()) == "4G7IEQ4")
        #expect(ConflictLabels.shortID(ofDeviceID: id.replacingOccurrences(of: "-", with: "")) == "4G7IEQ4")
        let paired = [(deviceID: id, name: "MacBook")]
        #expect(ConflictLabels(deviceShortID: "UG7G2YH", thisDevice: false, pairedDevices: paired).source == .id("UG7G2YH"))
        #expect(ConflictLabels(deviceShortID: "4G7IEQ", thisDevice: false, pairedDevices: paired).source == .id("4G7IEQ"))
    }

    @Test("A device without a name, or two devices with one short ID, show the ID")
    func noNameOrTwoMatchesShowTheID() {
        let unnamed = [(deviceID: Self.macBook.deviceID, name: "")]
        #expect(ConflictLabels(deviceShortID: "4G7IEQ4", thisDevice: false, pairedDevices: unnamed).source == .id("4G7IEQ4"))
        let twice = [
            (deviceID: Self.macBook.deviceID, name: "MacBook"),
            (deviceID: "4G7IEQ4-UN43KUW-WBUYND6-YQRTVOC-OPTS7CG-5LUGSPK-3BSCLNJ-Y2GS5A3", name: "Other"),
        ]
        #expect(ConflictLabels(deviceShortID: "4G7IEQ4", thisDevice: false, pairedDevices: twice).source == .id("4G7IEQ4"))
    }

    @Test("The bridge's word that a copy is this iPhone's wins over a paired device's name")
    func thisIPhoneWins() {
        let paired = [(deviceID: Self.macBook.deviceID, name: "MacBook")]
        #expect(ConflictLabels(deviceShortID: "4G7IEQ4", thisDevice: true, pairedDevices: paired).source == .thisIPhone)
    }

    // MARK: - What each side and choice is

    @Test("The note pane reads the note's path and the copy pane the copy's")
    func sidesReadTheirFiles() {
        let conflict = SyncthingManager.ConflictInfo(
            originalPath: "Daily/note.md",
            conflictPath: "Daily/note.sync-conflict-20261211-120000-ABCDEFG.md",
            conflictDate: "20261211-120000",
            deviceShortID: "ABCDEFG"
        )
        #expect(ConflictLabels.relativePath(.note, of: conflict) == "Daily/note.md")
        #expect(ConflictLabels.relativePath(.copy, of: conflict) == "Daily/note.sync-conflict-20261211-120000-ABCDEFG.md")
        #expect(ConflictLabels.title(.note) == "Current Note")
        #expect(ConflictLabels.title(.copy) == "Conflict Copy")
    }

    @Test("Each choice says what the bridge does with the two files")
    func choicesSayWhatTheyDo() {
        #expect(ConflictLabels.bridgeCall(.keepNote) == .resolve(keepConflict: false))
        #expect(ConflictLabels.buttonTitle(.keepNote) == "Keep Current Note")
        #expect(ConflictLabels.hint(.keepNote) == "Deletes the conflict copy.")
        #expect(ConflictLabels.confirmation(.keepNote) == "This permanently deletes the conflict copy.")
        #expect(ConflictLabels.result(.keepNote, noteName: "note.md") == "The note 'note.md' was kept, and this conflict copy was deleted.")

        #expect(ConflictLabels.bridgeCall(.keepCopy) == .resolve(keepConflict: true))
        #expect(ConflictLabels.buttonTitle(.keepCopy) == "Keep Conflict Copy")
        #expect(ConflictLabels.hint(.keepCopy) == "Replaces the note's text with the conflict copy's and deletes the copy.")
        #expect(ConflictLabels.confirmation(.keepCopy) == "This replaces the note's text with the conflict copy's. The note's current text is discarded.")
        #expect(ConflictLabels.result(.keepCopy, noteName: "note.md") == "The note 'note.md' now holds the conflict copy's text.")

        #expect(ConflictLabels.bridgeCall(.keepBoth) == .keepBoth)
        #expect(ConflictLabels.buttonTitle(.keepBoth) == "Keep Both")
        #expect(ConflictLabels.hint(.keepBoth) == "Keeps the note and gives the conflict copy a new name.")
        #expect(ConflictLabels.confirmation(.keepBoth) == "The note stays as it is, and the conflict copy is kept under a new name. Nothing is discarded.")
        #expect(ConflictLabels.result(.keepBoth, noteName: "note.md", renamedTo: "note.conflict-ABCDEFG.md")
            == "Both versions were kept.\n\nThe note is still 'note.md'.\nThe conflict copy was renamed to 'note.conflict-ABCDEFG.md'.")
    }

    // MARK: - All four languages

    static let idKey = "In conflict with a change made under the ID %@"
    static let nameKey = "In conflict with a change from “%@”"
    static let thisIPhoneKey = "In conflict with a change from this iPhone"
    /// Every text that names a side or a choice; none of them names a device.
    static let roleKeys = [
        "Current Note",
        "Conflict Copy",
        "Keep Current Note",
        "Keep Conflict Copy",
        "Keep Both",
        "Keeps the note and gives the conflict copy a new name.",
        "Deletes the conflict copy.",
        "Replaces the note's text with the conflict copy's and deletes the copy.",
        "This permanently deletes the conflict copy.",
        "This replaces the note's text with the conflict copy's. The note's current text is discarded.",
        "The note stays as it is, and the conflict copy is kept under a new name. Nothing is discarded.",
        "The note '%@' was kept, and this conflict copy was deleted.",
        "The note '%@' now holds the conflict copy's text.",
        "Both versions were kept.\n\nThe note is still '%@'.\nThe conflict copy was renamed to '%@'.",
        "Added lines are only in the conflict copy; removed lines are only in the current note.",
        "Each of these notes was changed in two places that were out of sync. Nothing is deleted until you choose, and “Keep Both” never overwrites a copy.",
    ]
    static let deviceWords = ["en": "device", "de": "gerät", "es": "dispositivo", "zh-Hans": "设备"]
    static let languages = ["en", "de", "es", "zh-Hans"]

    @Test("Every text is in all four languages with its placeholders, and no side or choice names a device")
    func everyKeyInEveryLanguage() throws {
        for language in Self.languages {
            let strings = try TestSupport.localizedStrings(language)
            let deviceWord = try #require(Self.deviceWords[language])
            for key in Self.roleKeys + [Self.idKey, Self.nameKey, Self.thisIPhoneKey] {
                let text = try #require(strings[key], "\(language) has no text for: \(key)")
                #expect(text.components(separatedBy: "%@").count == key.components(separatedBy: "%@").count, "\(language): \(text)")
            }
            for key in Self.roleKeys {
                let text = try #require(strings[key])
                #expect(!text.lowercased().contains(deviceWord), "\(language) names a device: \(text)")
            }
        }
    }

    @Test("An ID reads as an ID: no quotation marks around it and no word for a device")
    func anIDIsNotADevice() throws {
        let quotes: Set<Character> = ["\"", "'", "“", "”", "„", "«", "»", "「", "」", "‘", "’"]
        for language in Self.languages {
            let strings = try TestSupport.localizedStrings(language)
            let deviceWord = try #require(Self.deviceWords[language])
            let idText = try #require(strings[Self.idKey])
            let range = try #require(idText.range(of: "%@"))
            let before = idText[..<range.lowerBound].last
            let after = idText[range.upperBound...].first
            #expect(before.map { !quotes.contains($0) } ?? true, "\(language): \(idText)")
            #expect(after.map { !quotes.contains($0) } ?? true, "\(language): \(idText)")
            #expect(!idText.lowercased().contains(deviceWord), "\(language): \(idText)")
            // A paired device's name is quoted.
            let nameText = try #require(strings[Self.nameKey])
            let nameRange = try #require(nameText.range(of: "%@"))
            #expect(nameText[..<nameRange.lowerBound].last.map { quotes.contains($0) } == true, "\(language): \(nameText)")
        }
    }

    @Test("The texts that named a side after a device are gone from every language")
    func oldKeysRemoved() throws {
        let removed = [
            "Other Device",
            "Other Device (%@)",
            "Keep This Device's Version",
            "Keep Other Device's Version",
            "Keeps your local file and renames the other device's file.",
            "Discards the version from the other device.",
            "Overwrites your local file with the version from the other device.",
            "This will permanently discard the version from the other device.",
            "This will permanently discard your local version.",
            "Your local version is kept, and the other device’s version is added under a new name. Nothing is discarded.",
            "The file '%@' was overwritten with the version from the other device.",
            "The file '%@' was kept as your local version. The other device's version was discarded.",
            "Both versions were kept.\n\nYour local version remains as '%@'.\nThe other device's version was renamed to '%@'.",
            "Added lines come from the other device; removed lines are your version on this device.",
            "Two devices changed the same note while apart. Nothing is deleted until you choose, and “Keep Both” never overwrites a copy.",
        ]
        for language in Self.languages {
            let strings = try TestSupport.localizedStrings(language)
            for key in removed {
                #expect(strings[key] == nil, "\(language) still has: \(key)")
            }
        }
    }
}

extension EngineBridgeSuites {
    /// A paired device's name is shown where a copy's name is that device's
    /// short ID; this holds it to the name Syncthing itself gives a device (#544).
    @Suite("The first group of a real device ID is the short ID Syncthing names its changes after (#544)")
    struct Issue544ShortIDThroughTheBridgeTests {

        @MainActor
        @Test("A copy named after the first group of this engine's device ID is reported as this device's; one named after the second group is not")
        func firstGroupIsTheShortID() async throws {
            TestSupport.resetSyncthingState()
            #expect(SyncBridgeService.startSyncthing(configDir: TestSupport.syncthingConfigPath()) == nil)
            defer { TestSupport.resetSyncthingState() }

            let deviceID = SyncBridgeService.deviceID()
            let groups = deviceID.split(separator: "-").map(String.init)
            try #require(groups.count == 8 && groups.allSatisfy { $0.count == 7 }, "device ID: \(deviceID)")
            let short = ConflictLabels.shortID(ofDeviceID: deviceID)
            #expect(short == groups[0])

            let folderID = "issue544-\(UUID().uuidString)"
            let folderURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("vaultsync-tests", isDirectory: true)
                .appendingPathComponent(folderID, isDirectory: true)
            try? FileManager.default.removeItem(at: folderURL)
            defer { try? FileManager.default.removeItem(at: folderURL) }
            #expect(SyncBridgeService.addFolder(id: folderID, label: "Issue 544", path: folderURL.path) == nil)
            try #require(await TestSupport.waitForFolderMarker(folderID: folderID, in: folderURL))

            try "# Note\n".write(to: folderURL.appendingPathComponent("Note.md"), atomically: true, encoding: .utf8)
            for name in [short, groups[1]] {
                try "# Note\n\nanother text\n".write(
                    to: folderURL.appendingPathComponent("Note.sync-conflict-20261211-120000-\(name).md"),
                    atomically: true,
                    encoding: .utf8
                )
            }
            let conflicts = try JSONDecoder().decode(
                [SyncthingManager.ConflictInfo].self,
                from: Data(SyncBridgeService.getConflictFilesJSON(folderID: folderID).utf8)
            )
            let byName = Dictionary(conflicts.map { ($0.deviceShortID, $0) }, uniquingKeysWith: { first, _ in first })
            #expect(byName.count == 2, "\(conflicts)")
            #expect(byName[short]?.thisDevice == true)
            #expect(byName[groups[1]]?.thisDevice == false)

            // On a device paired with this one, its copy carries its name.
            let paired = [(deviceID: deviceID, name: "Phone")]
            #expect(ConflictLabels(deviceShortID: short, thisDevice: false, pairedDevices: paired).source == .device(name: "Phone"))
            #expect(ConflictLabels(deviceShortID: groups[1], thisDevice: false, pairedDevices: paired).source == .id(groups[1]))

            // The views label the bridge's list through the decoded devices.
            let phone = try JSONDecoder().decode(
                [SyncthingManager.DeviceInfo].self,
                from: JSONSerialization.data(withJSONObject: [["deviceID": deviceID, "name": "Phone", "connected": true]])
            )
            let mine = try #require(byName[short])
            let other = try #require(byName[groups[1]])
            #expect(ConflictLabels(conflict: mine, devices: phone).source == .thisIPhone)
            #expect(ConflictLabels(conflict: other, devices: phone).source == .id(groups[1]))
        }
    }
}
