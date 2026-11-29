import AgentKit
import Foundation

/// Snapshot captured before deleting one or more messages so the action can be undone cleanly.
struct DeletedMessagesSnapshot: Sendable {
    let chatKey: String
    let previousEntries: [Entry]
    let removedCount: Int
}

extension TeamModel {
    /// Computes the full set of entry IDs to remove when deleting `requestedIDs`,
    /// automatically including dependent `.tool` results for any removed assistant tool-call entry
    /// so subsequent turns never send orphaned tool calls/results to the provider.
    static func effectiveDeletedEntryIDs(in entries: [Entry], requestedIDs: Set<String>) -> (effectiveIDs: Set<String>, matchedRequestedCount: Int) {
        guard !requestedIDs.isEmpty else { return ([], 0) }
        var effective = Set<String>()
        var removedCallIDs = Set<String>()
        var matchedRequested = 0

        for entry in entries where requestedIDs.contains(entry.id) {
            matchedRequested += 1
            effective.insert(entry.id)
            if entry.message.role == .assistant {
                for call in entry.message.toolCalls {
                    removedCallIDs.insert(call.id)
                }
            }
        }

        if !removedCallIDs.isEmpty {
            for entry in entries where entry.message.role == .tool {
                if let callID = entry.message.toolCallId, removedCallIDs.contains(callID) {
                    effective.insert(entry.id)
                }
            }
        }

        return (effective, matchedRequested)
    }

    /// Deletes one or more messages from a conversation (when idle) and returns an undo snapshot.
    @discardableResult
    func deleteMessages(ids: Set<String>, in key: String) -> DeletedMessagesSnapshot? {
        guard phase != .demo, !isWorking(key), !ids.isEmpty else { return nil }
        let before = history(key)
        let plan = Self.effectiveDeletedEntryIDs(in: before, requestedIDs: ids)
        guard plan.matchedRequestedCount > 0 else { return nil }

        let next = before.filter { !plan.effectiveIDs.contains($0.id) }
        entries[key] = next
        if keeping { ChatDisk.save(next, chat: key) }
        scheduleIndexSync(key, entries: next)
        refreshPreviewAfterHistoryEdit(key, entries: next)
        notify(key, .changed)

        return DeletedMessagesSnapshot(
            chatKey: key,
            previousEntries: before,
            removedCount: plan.matchedRequestedCount
        )
    }

    /// Restores messages from a `DeletedMessagesSnapshot` (e.g., from the 5-second undo toast).
    @discardableResult
    func restoreDeletedMessages(_ snapshot: DeletedMessagesSnapshot) -> Bool {
        guard phase != .demo, !isWorking(snapshot.chatKey) else { return false }
        entries[snapshot.chatKey] = snapshot.previousEntries
        if keeping { ChatDisk.save(snapshot.previousEntries, chat: snapshot.chatKey) }
        scheduleIndexSync(snapshot.chatKey, entries: snapshot.previousEntries)
        refreshPreviewAfterHistoryEdit(snapshot.chatKey, entries: snapshot.previousEntries)
        notify(snapshot.chatKey, .changed)
        return true
    }

    private func refreshPreviewAfterHistoryEdit(_ key: String, entries list: [Entry]) {
        if let lastVisible = list.last(where: { $0.note != true && !$0.message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            touch(key, preview: lastVisible.message.text, speaker: lastVisible.speaker, at: lastVisible.at)
        } else {
            touch(key, preview: nil)
        }
    }
}
