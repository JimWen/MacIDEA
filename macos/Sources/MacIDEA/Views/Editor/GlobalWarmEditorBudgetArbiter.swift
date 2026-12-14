import Combine
import Foundation

/// Owns policy metadata only. Native views and undo stacks never leave their window.
@MainActor
final class GlobalWarmEditorBudgetArbiter {
    static let shared = GlobalWarmEditorBudgetArbiter()
    struct EvictionDirective: Hashable {
        let sessionID: UUID
        let documentID: UUID
    }
    private enum State { case active, reserved, evicting }
    private struct Slot {
        var state: State
        let bytes: Int
        let recency: UInt64
    }
    private struct Owner {
        weak var pool: WarmEditorTabs?
    }
    private var slots: [EvictionDirective: Slot] = [:]
    private var owners: [UUID: Owner] = [:]
    private var awaitingSpace = Set<UUID>()
    private var retryScheduled = false
    private var sequence: UInt64 = 0
    private let byteLimit: Int
    private let viewLimit: Int
    var warmEditorBytes: Int { slots.values.reduce(0) { $0 + $1.bytes } }
    var warmEditorViews: Int { slots.count }

    init(byteLimit: Int = 24 * 1024 * 1024, viewLimit: Int = 16) {
        self.byteLimit = byteLimit
        self.viewLimit = viewLimit
    }

    fileprivate func attach(_ owner: WarmEditorTabs) {
        owners[owner.sessionID] = Owner(pool: owner)
    }

    func release(sessionID: UUID, onlyIfUnowned: Bool = false) {
        if onlyIfUnowned && owners[sessionID]?.pool != nil { return }
        awaitingSpace.remove(sessionID)
        slots = slots.filter { $0.key.sessionID != sessionID }
        owners[sessionID] = nil
        scheduleRetries()
    }

    fileprivate func waitForSpace(_ sessionID: UUID) {
        awaitingSpace.insert(sessionID)
    }

    private func scheduleRetries() {
        guard !awaitingSpace.isEmpty, !retryScheduled else { return }
        retryScheduled = true
        // Dismantling happens during SwiftUI updates. Publish membership on the next actor turn.
        Task { @MainActor in
            retryScheduled = false
            let pending = awaitingSpace
            awaitingSpace.removeAll()
            for id in pending { owners[id]?.pool?.retryCurrent() }
        }
    }

    fileprivate func reclaim(_ directive: EvictionDirective) {
        if slots[directive]?.state == .evicting { slots[directive]?.state = .active }
    }

    /// A request needing space must retry after disposal. No speculative credit
    /// is granted for directives already sent to another window.
    func reserve(sessionID: UUID, documentID: UUID, utf8Bytes: Int) -> [EvictionDirective] {
        let key = EvictionDirective(sessionID: sessionID, documentID: documentID)
        guard (0...byteLimit).contains(utf8Bytes), slots[key]?.state != .evicting else { return [] }
        var bytes = warmEditorBytes - (slots[key]?.bytes ?? 0) + utf8Bytes
        var count = slots.count + (slots[key] == nil ? 1 : 0)
        if bytes <= byteLimit && count <= viewLimit {
            sequence &+= 1
            slots[key] = Slot(state: .reserved, bytes: utf8Bytes, recency: sequence)
            return []
        }
        for slot in slots.values where slot.state == .evicting {
            bytes -= slot.bytes
            count -= 1
        }
        var directives: [EvictionDirective] = []
        for (victim, slot) in slots.sorted(by: { $0.value.recency < $1.value.recency }) {
            if bytes <= byteLimit && count <= viewLimit { break }
            guard victim != key, slot.state == .active,
                  owners[victim.sessionID]?.pool?.currentID != victim.documentID else { continue }
            slots[victim]?.state = .evicting
            directives.append(victim)
            bytes -= slot.bytes
            count -= 1
        }
        return directives
    }

    @discardableResult
    func commit(sessionID: UUID, documentID: UUID) -> Bool {
        let key = EvictionDirective(sessionID: sessionID, documentID: documentID)
        guard slots[key]?.state == .reserved else { return false }
        slots[key]?.state = .active
        return true
    }

    func cancelReservation(sessionID: UUID, documentID: UUID) {
        let key = EvictionDirective(sessionID: sessionID, documentID: documentID)
        if slots[key]?.state == .reserved {
            slots[key] = nil
            scheduleRetries()
        }
    }

    func acknowledgeEviction(_ directive: EvictionDirective) {
        guard slots[directive]?.state == .evicting else { return }
        slots[directive] = nil
        scheduleRetries()
    }

    fileprivate func evict(_ directive: EvictionDirective) {
        guard slots[directive] != nil else { return }
        slots[directive]?.state = .evicting
        if let pool = owners[directive.sessionID]?.pool {
            pool.remove(directive.documentID)
        } else {
            acknowledgeEviction(directive)
        }
    }

    @discardableResult
    func trim(sessionID: UUID) -> Bool {
        guard let pool = owners[sessionID]?.pool else { return false }
        let before = pool.members.count
        pool.trim()
        return pool.members.count < before
    }
}

@MainActor
final class WarmEditorTabs: ObservableObject {
    static let maxWarmEditorByteCount = 20 * 1024 * 1024
    private let budget: GlobalWarmEditorBudgetArbiter
    private(set) var sessionID = UUID()
    private(set) var currentID: UUID?
    @Published private(set) var members = Set<UUID>()
    private var mounted = Set<UUID>()
    private var pendingDisposal = Set<UUID>()
    private var recording = false
    private weak var currentDocument: EditorDocument?
    private var textObservation: AnyCancellable?

    init(budget: GlobalWarmEditorBudgetArbiter? = nil) {
        self.budget = budget ?? .shared
    }

    func bind(_ id: UUID) {
        guard sessionID != id else { return }
        budget.release(sessionID: sessionID)
        sessionID = id
        budget.attach(self)
    }

    func mountedEditor(_ id: UUID) { mounted.insert(id) }

    func dismantledEditor(_ id: UUID) {
        mounted.remove(id)
        if pendingDisposal.remove(id) != nil {
            budget.acknowledgeEviction(.init(sessionID: sessionID, documentID: id))
        }
    }

    func retain(_ openIDs: Set<UUID>) {
        for id in members.subtracting(openIDs) { budget.evict(.init(sessionID: sessionID, documentID: id)) }
    }

    func trim() {
        retain(Set([currentID].compactMap { $0 }))
    }

    fileprivate func remove(_ id: UUID) {
        if !recording { members.remove(id) }
        if mounted.contains(id) { pendingDisposal.insert(id) }
        else { budget.acknowledgeEviction(.init(sessionID: sessionID, documentID: id)) }
    }

    func record(_ document: EditorDocument?, lookup: (UUID) -> EditorDocument?) {
        budget.attach(self)
        currentID = document?.id
        currentDocument = document
        if let id = currentID, pendingDisposal.remove(id) != nil {
            budget.reclaim(.init(sessionID: sessionID, documentID: id))
        }
        textObservation = document?.textDidChange.sink { [weak self, weak document] in
            guard let self, let document else { return }
            self.admit(document)
        }
        if let document { admit(document) }
    }

    fileprivate func retryCurrent() {
        if let currentDocument { admit(currentDocument) }
    }

    private func admit(_ document: EditorDocument) {
        let bytes = document.text.utf8.count
        let id = document.id
        guard !document.documentTier.isVirtualized, bytes <= Self.maxWarmEditorByteCount else {
            if members.contains(id) { budget.evict(.init(sessionID: sessionID, documentID: id)) }
            return
        }
        var next = members
        recording = true
        defer {
            recording = false
            if members != next { members = next }
        }
        for _ in 0..<2 {
            let victims = budget.reserve(sessionID: sessionID, documentID: id, utf8Bytes: bytes)
            if budget.commit(sessionID: sessionID, documentID: id) {
                next.insert(id)
                return
            }
            for victim in victims {
                if victim.sessionID == sessionID { next.remove(victim.documentID) }
                budget.evict(victim)
            }
            if victims.isEmpty { break }
        }
        budget.waitForSpace(sessionID)
    }

    deinit {
        let id = sessionID
        let budget = budget
        Task { @MainActor in budget.release(sessionID: id, onlyIfUnowned: true) }
    }
}
