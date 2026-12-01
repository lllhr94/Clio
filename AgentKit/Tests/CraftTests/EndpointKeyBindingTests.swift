import Craft
import Foundation
import XCTest

final class EndpointKeyBindingTests: XCTestCase {
    private final class FakeServiceEnvironment {
        var endpoints: [String: String]
        var credentialSlots: [String: UUID] = [:]
        var boundRecords: [String: Data]
        var boundMarkers: Set<String>
        var legacyKeys: [String: String]

        var failWriteSlots: Set<String> = []
        var failRemove = false
        var failSettingsCommit = false
        var nextGeneratedIDs: [String] = []
        private var generatedCount = 0

        init(
            endpoints: [String: String] = [:],
            boundRecords: [String: Data] = [:],
            boundMarkers: Set<String> = [],
            legacyKeys: [String: String] = [:]
        ) {
            self.endpoints = endpoints
            self.boundRecords = boundRecords
            self.boundMarkers = boundMarkers
            self.legacyKeys = legacyKeys
        }

        /// Seeds an endpoint with a properly bound single-record credential.
        func seedBound(id: String, baseURL: String, key: String) {
            endpoints[id] = baseURL
            let origin = EndpointAddressPolicy.rawOrigin(baseURL)!
            let saved = EndpointKeyCoordinator.saveBoundCredential(
                endpointID: id,
                origin: origin,
                key: key,
                writeBoundRecord: { slot, data in self.boundRecords[slot] = data; return true },
                writeBoundMarker: { slot in self.boundMarkers.insert(slot); return true },
                writeLegacyKey: { slot, value in self.legacyKeys[slot] = value; return true },
                removeKey: { _ in }
            )
            XCTAssertTrue(saved)
        }

        /// Simulates an app restart by constructing a brand-new environment from persisted state only.
        func restarted() -> FakeServiceEnvironment {
            let restarted = FakeServiceEnvironment(
                endpoints: endpoints,
                boundRecords: boundRecords,
                boundMarkers: boundMarkers,
                legacyKeys: legacyKeys
            )
            restarted.credentialSlots = credentialSlots
            return restarted
        }

        func makeStore(for currentID: String) -> EndpointKeyCoordinator.Store {
            EndpointKeyCoordinator.Store(
                readBoundRecord: { [weak self] slot in self?.boundRecords[slot] },
                writeBoundRecord: { [weak self] slot, data in
                    guard let self, !self.failWriteSlots.contains(slot) else { return false }
                    self.boundRecords[slot] = data
                    return true
                },
                hasBoundMarker: { [weak self] slot in self?.boundMarkers.contains(slot) == true },
                writeBoundMarker: { [weak self] slot in
                    guard let self, !self.failWriteSlots.contains(slot) else { return false }
                    self.boundMarkers.insert(slot)
                    return true
                },
                readLegacyKey: { [weak self] slot in self?.legacyKeys[slot] },
                writeLegacyKey: { [weak self] slot, value in
                    guard let self, !self.failWriteSlots.contains(slot) else { return false }
                    self.legacyKeys[slot] = value
                    return true
                },
                removeKey: { [weak self] slot in
                    guard let self, !self.failRemove else { return }
                    self.boundRecords.removeValue(forKey: slot)
                    self.boundMarkers.remove(slot)
                    self.legacyKeys.removeValue(forKey: slot)
                },
                makeEndpointID: { [weak self] in
                    guard let self else { return UUID().uuidString }
                    if !self.nextGeneratedIDs.isEmpty {
                        return self.nextGeneratedIDs.removeFirst()
                    }
                    self.generatedCount += 1
                    return "\(currentID)-migrated-\(self.generatedCount)"
                },
                commitSettings: { [weak self] targetID, normalizedURL in
                    guard let self, !self.failSettingsCommit else { return false }
                    if targetID != currentID {
                        self.endpoints.removeValue(forKey: currentID)
                    }
                    self.endpoints[targetID] = normalizedURL
                    return true
                }
            )
        }

        func resolveKey(endpointID: String, requestURL: String) -> String? {
            EndpointKeyCoordinator.resolveBoundKey(
                endpointID: endpointID,
                requestURL: requestURL,
                readBoundRecord: { self.boundRecords[$0] },
                hasBoundMarker: { self.boundMarkers.contains($0) },
                readLegacyKey: { self.legacyKeys[$0] }
            )
        }

        func activeKey(for id: String) -> String? {
            guard let url = endpoints[id] else { return nil }
            return resolveKey(endpointID: EndpointKeyCoordinator.credentialID(for: id, slot: credentialSlots[id]), requestURL: url)
        }

        // All three runtime request entry points read through the unified origin-bound resolver.
        func chatTurnKey(for id: String) -> String? { activeKey(for: id) }
        func probeKey(for id: String) -> String? { activeKey(for: id) }
        func shortcutKey(for id: String) -> String? { activeKey(for: id) }

        func snapshots() -> [EndpointKeyCoordinator.EndpointSnapshot] {
            endpoints.keys.sorted().compactMap { id in
                guard let url = endpoints[id] else { return nil }
                return EndpointKeyCoordinator.EndpointSnapshot(id: id, baseURL: url, credentialSlot: credentialSlots[id])
            }
        }

        /// Simulates `Backup.make`: captures endpoint snapshots and `#keys` JSON (`[String: String]`).
        func exportBackup(withKeys: Bool) throws -> (endpoints: [String: String], keysPayload: Data?) {
            let savedEndpoints = endpoints
            guard withKeys else { return (savedEndpoints, nil) }
            let keys = EndpointKeyCoordinator.exportBackupKeys(
                endpoints: snapshots(),
                allowedIDs: Set(savedEndpoints.keys),
                readBoundRecord: { self.boundRecords[$0] },
                hasBoundMarker: { self.boundMarkers.contains($0) },
                readLegacyKey: { self.legacyKeys[$0] }
            )
            let payload = try JSONEncoder().encode(keys)
            return (savedEndpoints, payload)
        }

        func prepareBackup(
            endpoints restoredMap: [String: String], keysPayload: Data?,
            archivedSlots: [String: UUID] = [:], failStage: Int? = nil
        ) throws -> [EndpointKeyCoordinator.EndpointSnapshot] {
            let restored = restoredMap.keys.sorted().map { id in
                EndpointKeyCoordinator.EndpointSnapshot(id: id, baseURL: restoredMap[id]!, credentialSlot: archivedSlots[id])
            }
            let keys = try keysPayload.map { try JSONDecoder().decode([String: String].self, from: $0) }
            let store = makeStore(for: "restore")
            var staged = 0
            return try EndpointKeyCoordinator.prepareBackupRestore(
                previousEndpoints: snapshots(),
                restoredEndpoints: restored,
                restoredKeys: keys,
                stage: { snapshot, key in
                    staged += 1
                    if staged == failStage {
                        self.failWriteSlots.insert(EndpointKeyCoordinator.boundMarkerSlot(for: snapshot.credentialID))
                    }
                    if let key, let origin = EndpointAddressPolicy.rawOrigin(snapshot.baseURL) {
                        return EndpointKeyCoordinator.saveBoundCredential(
                            endpointID: snapshot.credentialID, origin: origin, key: key,
                            writeBoundRecord: store.writeBoundRecord, writeBoundMarker: store.writeBoundMarker,
                            writeLegacyKey: store.writeLegacyKey, removeKey: store.removeKey
                        )
                    }
                    return store.writeBoundMarker(EndpointKeyCoordinator.boundMarkerSlot(for: snapshot.credentialID))
                },
                discard: discard
            )
        }

        private func discard(_ endpoint: EndpointKeyCoordinator.EndpointSnapshot) {
            let store = makeStore(for: "restore")
            EndpointKeyCoordinator.cleanupCredentials(
                endpointID: endpoint.credentialID, origin: EndpointAddressPolicy.rawOrigin(endpoint.baseURL),
                readLegacyKey: store.readLegacyKey, removeKey: store.removeKey
            )
        }

        func commitBackup(_ prepared: [EndpointKeyCoordinator.EndpointSnapshot], cleanUp: Bool = true) {
            let previous = snapshots()
            endpoints = Dictionary(uniqueKeysWithValues: prepared.map { ($0.id, $0.baseURL) })
            credentialSlots = Dictionary(uniqueKeysWithValues: prepared.compactMap { endpoint in
                endpoint.credentialSlot.map { (endpoint.id, $0) }
            })
            let active = Set(prepared.map(\.credentialID))
            if cleanUp {
                for endpoint in previous where !active.contains(endpoint.credentialID) { discard(endpoint) }
            }
        }

        func restoreBackup(endpoints restoredMap: [String: String], keysPayload: Data?) throws {
            let prepared = try prepareBackup(endpoints: restoredMap, keysPayload: keysPayload)
            commitBackup(prepared)
        }
    }

    func testBoundCredentialUsesAccessTokenKeyForVaultRedaction() throws {
        let cred = BoundEndpointCredential(origin: "https://api.alpha.example:443", accessToken: "sk-alpha-secret")
        let data = try XCTUnwrap(cred.encodedData())
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["access_token"] as? String, "sk-alpha-secret")
        XCTAssertEqual(json["origin"] as? String, "https://api.alpha.example:443")
        XCTAssertEqual(BoundEndpointCredential.decode(from: data), cred)
    }

    func testCrossHostWithoutNewKeyIsRejectedAndPreservesOriginalConfig() {
        let env = FakeServiceEnvironment()
        env.seedBound(id: "svc-a", baseURL: "https://api.alpha.example/v1", key: "sk-alpha-secret")
        env.seedBound(id: "svc-b", baseURL: "https://api.beta.example/v1", key: "sk-beta-secret")

        let outcome = EndpointKeyCoordinator.applyEdit(
            endpointID: "svc-a",
            currentBaseURL: "https://api.alpha.example/v1",
            newBaseURL: "https://api.other-host.example/v1",
            replacementKey: nil,
            store: env.makeStore(for: "svc-a")
        )

        XCTAssertEqual(outcome, .keyRequiredForNewHost)
        XCTAssertEqual(env.endpoints["svc-a"], "https://api.alpha.example/v1")
        XCTAssertEqual(env.activeKey(for: "svc-a"), "sk-alpha-secret")
        XCTAssertEqual(env.activeKey(for: "svc-b"), "sk-beta-secret")
    }

    func testSameOriginPathAdjustmentReusesExistingKeyAndID() {
        let env = FakeServiceEnvironment()
        env.seedBound(id: "svc-a", baseURL: "https://api.alpha.example/v1", key: "sk-alpha-secret")
        env.seedBound(id: "svc-b", baseURL: "https://api.beta.example/v1", key: "sk-beta-secret")

        let outcome = EndpointKeyCoordinator.applyEdit(
            endpointID: "svc-a",
            currentBaseURL: "https://api.alpha.example/v1",
            newBaseURL: "https://api.alpha.example/v2/openai/",
            replacementKey: nil,
            store: env.makeStore(for: "svc-a")
        )

        XCTAssertEqual(outcome, .saved(endpointID: "svc-a", normalizedURL: "https://api.alpha.example/v2/openai", keyUpdated: false))
        XCTAssertEqual(env.endpoints["svc-a"], "https://api.alpha.example/v2/openai")
        XCTAssertEqual(env.activeKey(for: "svc-a"), "sk-alpha-secret")
        XCTAssertEqual(env.activeKey(for: "svc-b"), "sk-beta-secret")
    }

    func testInterleavedReaderPausedBetweenValidationAndKeyFetchNeverReceivesWrongOriginKey() {
        let env = FakeServiceEnvironment()
        env.seedBound(id: "svc-a", baseURL: "https://api.alpha.example/v1", key: "sk-alpha-secret")
        env.nextGeneratedIDs = ["svc-b-new"]

        // Background reader (e.g. Shortcuts) reads settings BEFORE migration and validates host A.
        let readerEndpointID = "svc-a"
        let readerURL = env.endpoints[readerEndpointID]!
        let validatedOriginA = EndpointAddressPolicy.rawOrigin(readerURL)
        XCTAssertEqual(validatedOriginA, "https://api.alpha.example:443")

        // Reader PAUSES here. Meanwhile main UI migrates svc-a to host B with sk-beta-secret.
        let outcome = EndpointKeyCoordinator.applyEdit(
            endpointID: "svc-a",
            currentBaseURL: "https://api.alpha.example/v1",
            newBaseURL: "https://api.beta.example/v1",
            replacementKey: "sk-beta-secret",
            store: env.makeStore(for: "svc-a")
        )
        XCTAssertEqual(outcome, .saved(endpointID: "svc-b-new", normalizedURL: "https://api.beta.example/v1", keyUpdated: true))

        // Background reader RESUMES and fetches key for (svc-a, host A):
        // Old slot was cleaned up -> returns nil (MUST NEVER receive sk-beta-secret!).
        let staleReaderKey = env.resolveKey(endpointID: readerEndpointID, requestURL: readerURL)
        XCTAssertNil(staleReaderKey, "Background reader for host A must never receive host B's key")

        // New reader on (svc-b-new, host B) receives ONLY sk-beta-secret.
        let newReaderKey = env.activeKey(for: "svc-b-new")
        XCTAssertEqual(newReaderKey, "sk-beta-secret")

        // Even if the paused reader resumed BEFORE old cleanup ran (simulate delete deferred/failed):
        let envDeferred = FakeServiceEnvironment()
        envDeferred.seedBound(id: "svc-a", baseURL: "https://api.alpha.example/v1", key: "sk-alpha-secret")
        envDeferred.nextGeneratedIDs = ["svc-b-new"]
        envDeferred.failRemove = true

        let pausedID = "svc-a"
        let pausedURL = envDeferred.endpoints[pausedID]!
        _ = EndpointKeyCoordinator.applyEdit(
            endpointID: "svc-a",
            currentBaseURL: "https://api.alpha.example/v1",
            newBaseURL: "https://api.beta.example/v1",
            replacementKey: "sk-beta-secret",
            store: envDeferred.makeStore(for: "svc-a")
        )

        // Paused reader targeting host A gets ONLY host A's key; new reader targeting host B gets ONLY host B's key.
        XCTAssertEqual(envDeferred.resolveKey(endpointID: pausedID, requestURL: pausedURL), "sk-alpha-secret")
        XCTAssertEqual(envDeferred.activeKey(for: "svc-b-new"), "sk-beta-secret")
    }

    func testDeleteFailureAndRestartNeverPairsOldKeyWithNewHost() {
        let env = FakeServiceEnvironment()
        env.seedBound(id: "svc-a", baseURL: "https://api.alpha.example/v1", key: "sk-alpha-secret")
        env.nextGeneratedIDs = ["svc-b-new"]
        env.failRemove = true // Vault.remove silently fails

        let outcome = EndpointKeyCoordinator.applyEdit(
            endpointID: "svc-a",
            currentBaseURL: "https://api.alpha.example/v1",
            newBaseURL: "https://api.beta.example/v1",
            replacementKey: "sk-beta-secret",
            store: env.makeStore(for: "svc-a")
        )
        XCTAssertEqual(outcome, .saved(endpointID: "svc-b-new", normalizedURL: "https://api.beta.example/v1", keyUpdated: true))

        // Simulate app restart after failed old-key deletion.
        let afterRestart = env.restarted()
        XCTAssertNil(afterRestart.endpoints["svc-a"])
        XCTAssertEqual(afterRestart.endpoints["svc-b-new"], "https://api.beta.example/v1")
        XCTAssertEqual(afterRestart.activeKey(for: "svc-b-new"), "sk-beta-secret")
        // Even if someone attempted to resolve old ID against host B, bound marker + origin check blocks it.
        XCTAssertNil(afterRestart.resolveKey(endpointID: "svc-a", requestURL: "https://api.beta.example/v1"))
    }

    func testCrashMidMigrationAndRestartPreservesOriginIsolation() {
        // Crash point 1: New credential written, process dies BEFORE settings.json commits (simulated via failSettingsCommit + failRemove).
        let envCrashBeforeCommit = FakeServiceEnvironment()
        envCrashBeforeCommit.seedBound(id: "svc-a", baseURL: "https://api.alpha.example/v1", key: "sk-alpha-secret")
        envCrashBeforeCommit.nextGeneratedIDs = ["svc-b-orphan"]
        envCrashBeforeCommit.failSettingsCommit = true
        envCrashBeforeCommit.failRemove = true // Orphans left on disk as if process crashed mid-step

        let outcome = EndpointKeyCoordinator.applyEdit(
            endpointID: "svc-a",
            currentBaseURL: "https://api.alpha.example/v1",
            newBaseURL: "https://api.beta.example/v1",
            replacementKey: "sk-beta-secret",
            store: envCrashBeforeCommit.makeStore(for: "svc-a")
        )
        XCTAssertEqual(outcome, .settingsSaveFailed)

        let restartedBeforeCommit = envCrashBeforeCommit.restarted()
        XCTAssertEqual(restartedBeforeCommit.endpoints["svc-a"], "https://api.alpha.example/v1")
        XCTAssertEqual(restartedBeforeCommit.activeKey(for: "svc-a"), "sk-alpha-secret")

        // Crash point 2: Key write fails on new ID before settings.json is ever touched.
        let envKeyWriteFail = FakeServiceEnvironment()
        envKeyWriteFail.seedBound(id: "svc-a", baseURL: "https://api.alpha.example/v1", key: "sk-alpha-secret")
        envKeyWriteFail.nextGeneratedIDs = ["svc-b-fail"]
        envKeyWriteFail.failWriteSlots = [EndpointKeyCoordinator.legacyKeySlot(for: "svc-b-fail")]

        let failOutcome = EndpointKeyCoordinator.applyEdit(
            endpointID: "svc-a",
            currentBaseURL: "https://api.alpha.example/v1",
            newBaseURL: "https://api.beta.example/v1",
            replacementKey: "sk-beta-secret",
            store: envKeyWriteFail.makeStore(for: "svc-a")
        )
        XCTAssertEqual(failOutcome, .keySaveFailed)

        let restartedAfterKeyFail = envKeyWriteFail.restarted()
        XCTAssertEqual(restartedAfterKeyFail.endpoints["svc-a"], "https://api.alpha.example/v1")
        XCTAssertEqual(restartedAfterKeyFail.activeKey(for: "svc-a"), "sk-alpha-secret")
    }

    func testTamperedOriginInsideSingleRecordIsRejected() throws {
        let env = FakeServiceEnvironment()
        env.endpoints["svc-a"] = "https://api.beta.example/v1"
        let slotB = EndpointKeyCoordinator.boundRecordSlot(for: "svc-a", origin: "https://api.beta.example:443")
        // Deliberately write a record whose embedded origin is host A into host B's slot.
        env.boundRecords[slotB] = try XCTUnwrap(
            BoundEndpointCredential(origin: "https://api.alpha.example:443", accessToken: "sk-alpha-secret").encodedData()
        )
        env.boundMarkers.insert(EndpointKeyCoordinator.boundMarkerSlot(for: "svc-a"))
        XCTAssertNil(env.activeKey(for: "svc-a"))
    }

    func testBackupRoundTripWithKeysKeepsChatProbeAndShortcutsConsistentAfterKeyRotation() throws {
        let env = FakeServiceEnvironment()
        env.seedBound(id: "svc-a", baseURL: "https://api.alpha.example/v1", key: "sk-alpha-v1")

        // 1. Export a backup containing `#keys` (compatible `[String: String]` payload).
        let backup = try env.exportBackup(withKeys: true)
        let exportedMap = try JSONDecoder().decode([String: String].self, from: try XCTUnwrap(backup.keysPayload))
        XCTAssertEqual(exportedMap, ["svc-a": "sk-alpha-v1"])

        // 2. Rotate key on the same service after the backup.
        let rotate = EndpointKeyCoordinator.applyEdit(
            endpointID: "svc-a",
            currentBaseURL: "https://api.alpha.example/v1",
            newBaseURL: "https://api.alpha.example/v1",
            replacementKey: "sk-alpha-v2",
            store: env.makeStore(for: "svc-a")
        )
        XCTAssertEqual(rotate, .saved(endpointID: "svc-a", normalizedURL: "https://api.alpha.example/v1", keyUpdated: true))
        XCTAssertEqual(env.chatTurnKey(for: "svc-a"), "sk-alpha-v2")
        XCTAssertEqual(env.probeKey(for: "svc-a"), "sk-alpha-v2")
        XCTAssertEqual(env.shortcutKey(for: "svc-a"), "sk-alpha-v2")

        // 3. Restore the earlier keyed backup and simulate app restart.
        try env.restoreBackup(endpoints: backup.endpoints, keysPayload: backup.keysPayload)
        let afterRestart = env.restarted()

        // Chat (`Team.turn`), probe (`CarePage.probe` / `ServicePage`), and Shortcuts must all read the exact same restored key.
        XCTAssertEqual(afterRestart.chatTurnKey(for: "svc-a"), "sk-alpha-v1")
        XCTAssertEqual(afterRestart.probeKey(for: "svc-a"), "sk-alpha-v1")
        XCTAssertEqual(afterRestart.shortcutKey(for: "svc-a"), "sk-alpha-v1")
        let restoredSlot = try XCTUnwrap(afterRestart.snapshots().first?.credentialID)
        XCTAssertNotEqual(restoredSlot, "svc-a")
        XCTAssertEqual(afterRestart.legacyKeys[EndpointKeyCoordinator.legacyKeySlot(for: restoredSlot)], "sk-alpha-v1")
        let reexport = try afterRestart.exportBackup(withKeys: true)
        XCTAssertEqual(reexport.keysPayload, backup.keysPayload)
    }

    func testBackupRestoreDifferentOriginWithoutKeysRejectsOldKeyAcrossChatProbeAndShortcuts() throws {
        // Case A: Device has an origin-bound key for host A; restore an older keyless backup where the same ID points to host B.
        let boundEnv = FakeServiceEnvironment()
        boundEnv.seedBound(id: "svc-a", baseURL: "https://api.alpha.example/v1", key: "sk-alpha-secret")

        try boundEnv.restoreBackup(endpoints: ["svc-a": "https://api.beta.example/v1"], keysPayload: nil)
        let restartedBound = boundEnv.restarted()
        XCTAssertNil(restartedBound.chatTurnKey(for: "svc-a"))
        XCTAssertNil(restartedBound.probeKey(for: "svc-a"))
        XCTAssertNil(restartedBound.shortcutKey(for: "svc-a"))

        // Case B: Device only had a pre-upgrade unbound legacy key for host A AND Vault.remove fails during restore.
        let legacyEnv = FakeServiceEnvironment(
            endpoints: ["svc-a": "https://api.alpha.example/v1"],
            legacyKeys: [EndpointKeyCoordinator.legacyKeySlot(for: "svc-a"): "sk-alpha-legacy"]
        )
        legacyEnv.failRemove = true

        try legacyEnv.restoreBackup(endpoints: ["svc-a": "https://api.beta.example/v1"], keysPayload: nil)
        let restartedLegacy = legacyEnv.restarted()
        XCTAssertNil(restartedLegacy.chatTurnKey(for: "svc-a"))
        XCTAssertNil(restartedLegacy.probeKey(for: "svc-a"))
        XCTAssertNil(restartedLegacy.shortcutKey(for: "svc-a"))

        // Case C: Device had no endpoint in settings.json (e.g. reinstall/deleted) with a leftover legacy key in Vault.
        let orphanEnv = FakeServiceEnvironment(
            endpoints: [:],
            legacyKeys: [EndpointKeyCoordinator.legacyKeySlot(for: "svc-a"): "sk-stale-host-a"]
        )
        try orphanEnv.restoreBackup(endpoints: ["svc-a": "https://api.beta.example/v1"], keysPayload: nil)
        let restartedOrphan = orphanEnv.restarted()
        XCTAssertNil(restartedOrphan.chatTurnKey(for: "svc-a"))
        XCTAssertNil(restartedOrphan.probeKey(for: "svc-a"))
        XCTAssertNil(restartedOrphan.shortcutKey(for: "svc-a"))
    }

    func testBackupRestoreDifferentOriginWithKeysReplacesOriginBindingCleanly() throws {
        let env = FakeServiceEnvironment()
        env.seedBound(id: "svc-a", baseURL: "https://api.alpha.example/v1", key: "sk-alpha-secret")
        let keysPayload = try JSONEncoder().encode(["svc-a": "sk-beta-secret"])

        try env.restoreBackup(endpoints: ["svc-a": "https://api.beta.example/v1"], keysPayload: keysPayload)

        // Even before restart, a stale in-memory request targeting host A must NOT receive host B's restored key.
        XCTAssertNil(env.resolveKey(endpointID: "svc-a", requestURL: "https://api.alpha.example/v1"))

        let afterRestart = env.restarted()
        XCTAssertEqual(afterRestart.chatTurnKey(for: "svc-a"), "sk-beta-secret")
        XCTAssertEqual(afterRestart.probeKey(for: "svc-a"), "sk-beta-secret")
        XCTAssertEqual(afterRestart.shortcutKey(for: "svc-a"), "sk-beta-secret")
    }

    func testBackupRestoreSameOriginWithoutKeysPreservesLegacyKey() throws {
        let env = FakeServiceEnvironment(
            endpoints: ["svc-a": "https://api.alpha.example/v1"],
            legacyKeys: [EndpointKeyCoordinator.legacyKeySlot(for: "svc-a"): "sk-alpha-legacy"]
        )

        // Keyless backup (e.g. WebDAV) with the same origin (path difference only).
        try env.restoreBackup(endpoints: ["svc-a": "https://api.alpha.example/v2/"], keysPayload: nil)
        let afterRestart = env.restarted()

        XCTAssertEqual(afterRestart.chatTurnKey(for: "svc-a"), "sk-alpha-legacy")
        XCTAssertEqual(afterRestart.probeKey(for: "svc-a"), "sk-alpha-legacy")
        XCTAssertEqual(afterRestart.shortcutKey(for: "svc-a"), "sk-alpha-legacy")
        XCTAssertNil(afterRestart.credentialSlots["svc-a"])
    }

    func testRestartBeforeAndAfterPublishingRestoredSettingsUsesOnlyItsOwnSlots() throws {
        let oldURL = "https://api.alpha.example/v1"
        let newURL = "https://api.beta.example/v1"
        let env = FakeServiceEnvironment(
            endpoints: ["svc": oldURL],
            legacyKeys: [EndpointKeyCoordinator.legacyKeySlot(for: "svc"): "fixture-original"]
        )
        let archivedSlot = UUID()
        let prepared = try env.prepareBackup(
            endpoints: ["svc": newURL], keysPayload: nil, archivedSlots: ["svc": archivedSlot]
        )
        XCTAssertNotEqual(prepared.first?.credentialSlot, archivedSlot)

        let beforePublish = env.restarted()
        XCTAssertEqual(beforePublish.endpoints["svc"], oldURL)
        XCTAssertEqual(beforePublish.activeKey(for: "svc"), "fixture-original")

        env.commitBackup(prepared, cleanUp: false)
        let afterPublish = env.restarted()
        XCTAssertEqual(afterPublish.endpoints["svc"], newURL)
        XCTAssertNil(afterPublish.activeKey(for: "svc"))
        XCTAssertEqual(afterPublish.legacyKeys[EndpointKeyCoordinator.legacyKeySlot(for: "svc")], "fixture-original")
    }

    func testFailedBackupCredentialStageDoesNotPublishOrReplaceExistingKeys() throws {
        let oldURL = "https://api.alpha.example/v1"
        let env = FakeServiceEnvironment()
        env.seedBound(id: "a", baseURL: oldURL, key: "fixture-local")
        let oldRecords = env.boundRecords
        let oldMarkers = env.boundMarkers
        let oldLegacy = env.legacyKeys
        let supplied = try JSONEncoder().encode(["a": "fixture-from-backup"])

        XCTAssertThrowsError(try env.prepareBackup(
            endpoints: ["a": oldURL, "b": "https://api.beta.example/v1"],
            keysPayload: supplied, failStage: 2
        )) { error in
            guard let failure = error as? EndpointKeyCoordinator.BackupCredentialError,
                  case .couldNotSave("b") = failure else {
                return XCTFail("Expected credential save error, got \(error)")
            }
        }

        let restarted = env.restarted()
        XCTAssertEqual(restarted.endpoints, ["a": oldURL])
        XCTAssertEqual(restarted.activeKey(for: "a"), "fixture-local")
        XCTAssertEqual(restarted.boundRecords, oldRecords)
        XCTAssertEqual(restarted.boundMarkers, oldMarkers)
        XCTAssertEqual(restarted.legacyKeys, oldLegacy)
    }

    func testKeylessRestoreOfSameOriginKeepsLocalSelectorInsteadOfArchiveSelector() throws {
        let url = "https://api.alpha.example/v1"
        let env = FakeServiceEnvironment()
        let keys = try JSONEncoder().encode(["svc": "fixture-original"])
        try env.restoreBackup(endpoints: ["svc": url], keysPayload: keys)
        let localSelector = try XCTUnwrap(env.credentialSlots["svc"])
        let prepared = try env.prepareBackup(endpoints: ["svc": url + "/chat"], keysPayload: nil, archivedSlots: ["svc": UUID()])
        XCTAssertEqual(prepared.first?.credentialSlot, localSelector)
        env.commitBackup(prepared)
        XCTAssertEqual(env.restarted().activeKey(for: "svc"), "fixture-original")
    }

    func testBackupExportSkipsMismatchedLegacyKeys() throws {
        let env = FakeServiceEnvironment()
        env.seedBound(id: "svc-ok", baseURL: "https://api.alpha.example/v1", key: "sk-alpha-secret")
        // Simulate an endpoint whose host changed while only a bound record for host A + stale legacy key remained.
        env.endpoints["svc-mismatch"] = "https://api.beta.example/v1"
        let slotA = EndpointKeyCoordinator.boundRecordSlot(for: "svc-mismatch", origin: "https://api.alpha.example:443")
        env.boundRecords[slotA] = try XCTUnwrap(
            BoundEndpointCredential(origin: "https://api.alpha.example:443", accessToken: "sk-wrong-host").encodedData()
        )
        env.boundMarkers.insert(EndpointKeyCoordinator.boundMarkerSlot(for: "svc-mismatch"))
        env.legacyKeys[EndpointKeyCoordinator.legacyKeySlot(for: "svc-mismatch")] = "sk-wrong-host"

        let backup = try env.exportBackup(withKeys: true)
        let exported = try JSONDecoder().decode([String: String].self, from: try XCTUnwrap(backup.keysPayload))
        XCTAssertEqual(exported, ["svc-ok": "sk-alpha-secret"])
    }

    func testKeylessMagpieAllowsLocalCrossHostEditButProtectsRealSecret() {
        let env = FakeServiceEnvironment()
        env.seedBound(id: "magpie-local", baseURL: "http://127.0.0.1:3425/v1", key: "magpie")
        let localOutcome = EndpointKeyCoordinator.applyEdit(
            endpointID: "magpie-local",
            currentBaseURL: "http://127.0.0.1:3425/v1",
            newBaseURL: "http://192.168.1.8:3425/v1",
            replacementKey: nil,
            allowKeylessLocalReuse: true,
            store: env.makeStore(for: "magpie-local")
        )
        if case .saved(let nextID, let normalizedURL, let keyUpdated) = localOutcome {
            XCTAssertNotEqual(nextID, "magpie-local")
            XCTAssertEqual(normalizedURL, "http://192.168.1.8:3425/v1")
            XCTAssertFalse(keyUpdated)
            XCTAssertEqual(env.activeKey(for: nextID), "magpie")
        } else {
            XCTFail("Expected local keyless Magpie LAN edit to succeed, got \(localOutcome)")
        }

        env.seedBound(id: "magpie-secret", baseURL: "http://127.0.0.1:3425/v1", key: "sk-real-magpie-secret")
        let protectedOutcome = EndpointKeyCoordinator.applyEdit(
            endpointID: "magpie-secret",
            currentBaseURL: "http://127.0.0.1:3425/v1",
            newBaseURL: "http://192.168.1.8:3425/v1",
            replacementKey: nil,
            allowKeylessLocalReuse: true,
            store: env.makeStore(for: "magpie-secret")
        )
        XCTAssertEqual(protectedOutcome, .keyRequiredForNewHost)
        XCTAssertEqual(env.activeKey(for: "magpie-secret"), "sk-real-magpie-secret")
    }
}

final class DictationDraftMergerTests: XCTestCase {
    func testManualPunctuationEditFreezesRecognizedPrefixWithoutDuplication() {
        var merger = DictationDraftMerger()
        merger.start(initialDraft: "")

        let first = merger.merge(currentDraft: "", heard: "今天")
        XCTAssertEqual(first, "今天")

        // User manually adds a comma to the draft while dictation is still running.
        let edited = "今天，"

        // Recognizer sends cumulative text "今天天气".
        let second = merger.merge(currentDraft: edited, heard: "今天天气")
        XCTAssertEqual(second, "今天，天气")

        // Recognizer continues accumulating.
        let third = merger.merge(currentDraft: second, heard: "今天天气真好")
        XCTAssertEqual(third, "今天，天气真好")
    }

    func testManualEditWithRecognizerRetroactivePunctuationAndHomophoneRevision() {
        var merger = DictationDraftMerger()
        merger.start(initialDraft: "")

        let first = merger.merge(currentDraft: "", heard: "进天")
        XCTAssertEqual(first, "进天")

        // User corrects typo and adds comma manually.
        let edited = "今天，"

        // Recognizer later revises the earlier word and inserts punctuation too.
        let second = merger.merge(currentDraft: edited, heard: "今天，天气真好")
        XCTAssertEqual(second, "今天，天气真好")
    }

    func testClearingDraftMidDictationDoesNotResurrectDeletedPrefix() {
        var merger = DictationDraftMerger()
        merger.start(initialDraft: "")

        let first = merger.merge(currentDraft: "", heard: "今天天气")
        XCTAssertEqual(first, "今天天气")

        // User clears the draft completely.
        let second = merger.merge(currentDraft: "", heard: "今天天气不错")
        XCTAssertEqual(second, "不错")
    }

    func testMultipleManualEditsAndEnglishSpacing() {
        var merger = DictationDraftMerger()
        merger.start(initialDraft: "Note:")

        let first = merger.merge(currentDraft: "Note:", heard: "hello")
        XCTAssertEqual(first, "Note:hello")

        let edited1 = "Note: Hello"
        let second = merger.merge(currentDraft: edited1, heard: "hello world")
        XCTAssertEqual(second, "Note: Hello world")

        let edited2 = "Note: Hello, world!"
        let third = merger.merge(currentDraft: edited2, heard: "hello world again")
        XCTAssertEqual(third, "Note: Hello, world! again")
    }
}
