// Purpose: Task 0227 — threads of replies on a highlight. Pure values: the reader
// feeds in the user's highlights and the teammates' annotations it knows, and gets
// back the thread for a tap and what to draw (one highlight per thread, with the
// repliers' badges stacked at the root).
//
// Rules (booksync `reply_to`):
// - A reply names its root by (author, annotation id): rows are keyed per user, so
//   the author is part of the key.
// - Clients always point at the root. A reply that names another reply (another
//   client's mistake) is followed up to the root, a few hops at most.
// - A reply whose root is missing (deleted, sharing off) is drawn as a normal
//   highlight. Its thread still opens, headed by its earliest reply.
//
// @coordinates-with: AnnotationReplyTo.swift, AnnotationThreadSheet.swift,
//   ReadiumDecorationHighlightAdapter+Teammates.swift, PDFTeammateAnnotationRenderer.swift,
//   MergedAnnotationList.swift

import Foundation

/// One annotation's identity on the server: its author and id, both lowercased.
struct AnnotationKey: Hashable, Sendable {
    let userId: String
    let annotationId: String

    init(userId: String, annotationId: String) {
        self.userId = userId.lowercased()
        self.annotationId = annotationId.lowercased()
    }

    init(_ replyTo: AnnotationReplyTo) {
        self.init(userId: replyTo.userId, annotationId: replyTo.annotationId)
    }
}

/// Which annotation an entry is: one of yours (record id) or a teammate's (wire id).
enum AnnotationThreadSource: Hashable, Sendable {
    case own(UUID)
    case teammate(String)

    /// The id a tap event carries for this annotation (`TeammateAnnotationTapEvent`).
    var tapId: String {
        switch self {
        case .own(let id): return Self.ownTapPrefix + id.uuidString.lowercased()
        case .teammate(let id): return id
        }
    }

    init(tapId: String) {
        if tapId.hasPrefix(Self.ownTapPrefix), let id = UUID(uuidString: String(tapId.dropFirst(Self.ownTapPrefix.count))) {
            self = .own(id)
        } else {
            self = .teammate(tapId)
        }
    }

    static let ownTapPrefix = "own-"
}

/// Who wrote an entry, as the thread and the badges show it.
struct AnnotationThreadAuthor: Equatable, Sendable {
    let initial: String
    let colorSlot: Int
    /// "You", or the teammate's name ("S (teammate)" when unknown).
    let label: String
    let isMe: Bool
    /// The teammate's username; nil for you or when unknown.
    var name: String? = nil

    /// "Your highlight", "Sara's highlight", "Teammate's highlight".
    var possessive: String { isMe ? "Your" : "\(name ?? "Teammate")'s" }
}

/// One highlight or note in a thread.
struct AnnotationThreadItem: Identifiable, Equatable, Sendable {
    let source: AnnotationThreadSource
    let key: AnnotationKey
    let replyTo: AnnotationReplyTo?
    let author: AnnotationThreadAuthor
    let quote: String
    let note: String?
    let createdAt: Date?

    var id: String { source.tapId }
    var isMine: Bool { if case .own = source { return true } else { return false } }
}

/// A root and its replies, in created order.
struct AnnotationThread: Equatable, Sendable {
    /// The thread's key: the root's, whether or not the root is here.
    let rootKey: AnnotationKey
    /// Nil when the root is missing (deleted, or its author stopped sharing).
    let root: AnnotationThreadItem?
    let replies: [AnnotationThreadItem]

    /// What the sheet shows first: the root, else the earliest reply.
    var head: AnnotationThreadItem? { root ?? replies.first }
    /// Everything under the head.
    var tail: [AnnotationThreadItem] { root == nil ? Array(replies.dropFirst()) : replies }
    /// The `reply_to` a new reply in this thread carries: always the root.
    var replyTarget: AnnotationReplyTo? {
        AnnotationReplyTo(userId: rootKey.userId, annotationId: rootKey.annotationId)
    }
}

/// What to draw for the threads on a page.
struct AnnotationThreadRenderPlan: Equatable, Sendable {
    /// Your replies whose root is drawn: not drawn themselves.
    var hiddenOwn: Set<UUID> = []
    /// Teammates' replies whose root is drawn: not drawn themselves.
    var hiddenTeammates: Set<String> = []
    /// For each drawn root, the authors of its hidden replies, in created order:
    /// their badges stack after the root's own.
    var replyBadges: [AnnotationThreadSource: [AnnotationThreadAuthor]] = [:]

    static let empty = AnnotationThreadRenderPlan()

    func isHidden(_ source: AnnotationThreadSource) -> Bool {
        switch source {
        case .own(let id): return hiddenOwn.contains(id)
        case .teammate(let id): return hiddenTeammates.contains(id)
        }
    }
}

enum AnnotationThreads {
    /// Hops followed from a reply that names another reply.
    static let maxHops = 4
    /// The fallback badge letter for you when the account name is unknown.
    static let fallbackMyInitial = "Y"

    // MARK: - Items

    /// Your highlights and the teammates' annotations as thread items. `me` is your
    /// server identity (its id keys your rows; nil when signed out: then nothing of
    /// a teammate's can name one of yours).
    static func items(
        own: [HighlightRecord], teammates: [TeammateAnnotationDisplay], me: TeamMember?
    ) -> [AnnotationThreadItem] {
        let myAuthor = author(me: me)
        let myId = me?.id ?? ""
        let mine = own.map { record in
            AnnotationThreadItem(
                source: .own(record.highlightId),
                key: AnnotationKey(userId: myId, annotationId: record.highlightId.uuidString),
                replyTo: record.replyTo, author: myAuthor, quote: record.selectedText,
                note: record.note?.isEmpty == false ? record.note : nil, createdAt: record.createdAt)
        }
        let theirs = teammates.map { display in
            let content = TeammateAnnotationCardContent(display)
            return AnnotationThreadItem(
                source: .teammate(display.annotation.id),
                key: AnnotationKey(userId: display.annotation.userId, annotationId: display.annotation.id),
                replyTo: display.annotation.replyTo,
                author: AnnotationThreadAuthor(
                    initial: content.initial, colorSlot: content.colorSlot, label: content.authorLabel, isMe: false,
                    name: display.member.username),
                quote: display.annotation.quote, note: content.note?.isEmpty == false ? content.note : nil,
                createdAt: display.annotation.createdAt)
        }
        return mine + theirs
    }

    static func author(me: TeamMember?) -> AnnotationThreadAuthor {
        AnnotationThreadAuthor(
            initial: me?.initial ?? fallbackMyInitial, colorSlot: me?.colorSlot ?? -1, label: "You", isMe: true)
    }

    // MARK: - Threads

    /// The key of the thread an item belongs to: its root's (followed past replies
    /// to replies), or its own when it is not a reply.
    static func threadKey(of item: AnnotationThreadItem, byKey: [AnnotationKey: AnnotationThreadItem]) -> AnnotationKey {
        guard var target = item.replyTo.map(AnnotationKey.init) else { return item.key }
        var seen: Set<AnnotationKey> = [item.key]
        for _ in 0..<maxHops {
            guard seen.insert(target).inserted, let parent = byKey[target],
                  let next = parent.replyTo.map(AnnotationKey.init) else { break }
            target = next
        }
        return target
    }

    /// Every thread with more than its root, keyed by root key. A lone annotation
    /// is no thread.
    static func threads(in items: [AnnotationThreadItem]) -> [AnnotationKey: AnnotationThread] {
        let byKey = keyed(items)
        var members: [AnnotationKey: [AnnotationThreadItem]] = [:]
        for item in items where item.replyTo != nil {
            let key = threadKey(of: item, byKey: byKey)
            guard key != item.key else { continue } // a reply to itself is no reply
            members[key, default: []].append(item)
        }
        return members.reduce(into: [:]) { result, entry in
            result[entry.key] = AnnotationThread(
                rootKey: entry.key, root: byKey[entry.key], replies: ordered(entry.value))
        }
    }

    /// The thread an annotation is in (as root or reply). A lone annotation gives a
    /// thread of just its root. Nil when the source is not among `items`.
    static func thread(containing source: AnnotationThreadSource, in items: [AnnotationThreadItem]) -> AnnotationThread? {
        guard let item = items.first(where: { $0.source == source }) else { return nil }
        let byKey = keyed(items)
        let key = threadKey(of: item, byKey: byKey)
        let replies = items.filter { other in
            other.replyTo != nil && other.key != key && threadKey(of: other, byKey: byKey) == key
        }
        return AnnotationThread(rootKey: key, root: byKey[key], replies: ordered(replies))
    }

    /// Created order, oldest first; unknown times last, ties by id.
    static func ordered(_ items: [AnnotationThreadItem]) -> [AnnotationThreadItem] {
        items.sorted { a, b in
            switch (a.createdAt, b.createdAt) {
            case let (x?, y?) where x != y: return x < y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return a.id < b.id
            }
        }
    }

    // MARK: - Drawing

    /// One highlight per thread whose root is here: the replies are hidden and their
    /// authors' badges stack at the root. Replies whose root is missing are drawn as
    /// they are.
    static func renderPlan(for items: [AnnotationThreadItem]) -> AnnotationThreadRenderPlan {
        var plan = AnnotationThreadRenderPlan()
        for (_, thread) in threads(in: items) {
            guard let root = thread.root else { continue }
            for reply in thread.replies {
                switch reply.source {
                case .own(let id): plan.hiddenOwn.insert(id)
                case .teammate(let id): plan.hiddenTeammates.insert(id)
                }
            }
            plan.replyBadges[root.source] = thread.replies.map(\.author)
        }
        return plan
    }

    static func renderPlan(
        own: [HighlightRecord], teammates: [TeammateAnnotationDisplay], me: TeamMember?
    ) -> AnnotationThreadRenderPlan {
        guard own.contains(where: { $0.replyTo != nil }) || teammates.contains(where: { $0.annotation.replyTo != nil })
        else { return .empty }
        return renderPlan(for: items(own: own, teammates: teammates, me: me))
    }

    private static func keyed(_ items: [AnnotationThreadItem]) -> [AnnotationKey: AnnotationThreadItem] {
        Dictionary(items.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
    }
}
