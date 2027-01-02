import Foundation

/// The comments and tracked changes of a project edited live: what there is in the open file and in the others, what
/// people say about it, and what you may do with it.
///
/// Where a comment or a change is, is part of its document and moves with the text (`LiveText.review`). What is said
/// in a comment is kept beside the project, as a thread of messages by the comment's id. So there are three sources:
/// the open document, GET /project/{id}/threads, and for the other files GET /project/{id}/ranges; events keep the
/// threads up to date. Whoever comments says the first message before putting the comment on the text, so a comment
/// without a thread was deleted, and isn't shown.
@MainActor
final class Reviewing: ObservableObject {
    struct Message: Identifiable, Equatable {
        let id: String
        var text: String
        let date: Date
        let user: String

        init?(json: Any?) {
            guard let json = json as? [String: Any], let id = json["id"] as? String, let text = json["content"] as? String else { return nil }
            self.id = id
            self.text = text
            date = OverleafDate.read(json["timestamp"]) ?? Date()
            user = json["user_id"] as? String ?? (json["user"] as? [String: Any])?["id"] as? String ?? ""
        }
    }

    struct Thread: Equatable {
        var messages: [Message] = []
        /// Who resolved it, if it is.
        var resolved: String?
    }

    /// One thing to look at: a comment, or a change, or text taken out and what the same person put in its place.
    struct Item: Identifiable, Equatable {
        var thread: String?
        var changes: [Review.Change] = []
        let range: NSRange
        var id: String { thread ?? changes[0].id }
        var user: String? { changes.first?.user }
    }

    /// What you may do. Who may edit may also accept and reject; a reviewer may reject only their own changes.
    struct Rights: Equatable {
        var comments = false, edits = false
        /// Whether the plan of the project's owner has Track Changes.
        var tracks = false
    }

    /// In the open file, by place.
    @Published private(set) var items: [Item] = []
    /// In the other files, by path.
    @Published private(set) var elsewhere: [(path: String, items: [Item])] = []
    @Published private(set) var threads: [String: Thread] = [:]
    @Published private(set) var people: [String: String] = [:]
    @Published private(set) var rights = Rights()
    /// Your user id, and whether what you type is tracked.
    @Published private(set) var me = ""
    @Published private(set) var isTracking = false

    /// Says what went wrong.
    var report: ((_ title: String, _ why: String) -> Void)?

    weak var live: LiveSession?
    private var web: OverleafWebBackend?, channel: OverleafChannel?
    private var review = Review(), others: [(path: String, doc: String, review: Review)] = []
    /// Changes accepted here or there, which the document may not know yet.
    private(set) var accepted: Set<String> = []
    private var looking: Task<Void, Never>?

    // MARK: What there is

    func connected(_ channel: OverleafChannel, _ joined: OverleafChannel.Joined, _ web: OverleafWebBackend) async {
        (self.channel, self.web) = (channel, web)
        people.merge(joined.people) { _, new in new }
        let isWriter = ["owner", "readAndWrite"].contains(joined.level)
        rights = Rights(comments: isWriter || joined.level == "review", edits: isWriter, tracks: joined.canTrack)
        let me = try? await channel.me(), threads = try? await web.ask("threads") as? [String: Any], users = try? await web.ask("changes/users") as? [[String: Any]]
        guard channel === self.channel else { return }
        self.me = me ?? ""
        if let threads { self.threads = [:]; add(threads) }
        if let users { people.merge(OverleafChannel.names(users)) { old, _ in old } }
        if live?.isNewerForm != true { await lookElsewhere() }        // in the newer form that reads every file: only when asked to
    }

    /// The connection is gone: what is known stays to be read.
    func disconnected() {
        (channel, web) = (nil, nil)
        rights = Rights()
    }

    /// Another project.
    func forget() {
        disconnected()
        (threads, others, accepted, isTracking) = ([:], [], [], false)
        look()
        sort()
    }

    func follow(_ tracker: Tracker?) { if isTracking != (tracker != nil) { isTracking = tracker != nil } }

    /// The open document changed. In the editor the marks move with the text by themselves, so this needn't be at once.
    func look() {
        guard looking == nil else { return }
        looking = Task {
            try? await Task.sleep(for: .milliseconds(60))
            looking = nil
            let now = live?.review ?? Review()
            review = now
            sort()
        }
    }

    /// Look at the files that aren't open, too.
    func lookElsewhere() async {
        guard let web, let channel else { return }
        let files = await channel.files
        func path(_ id: String) -> String? { files.path(id) }
        if live?.isNewerForm == true {
            guard let docs = try? await channel.docs(files.files.filter { $0.value.kind == .doc }.map { ($0.key, $0.value.id) }) else { return }
            others = docs.compactMap { doc in path(doc.id).map { ($0, doc.id, doc.history?.review ?? doc.ranges.review) } }
        } else if let all = try? await web.ask("ranges") as? [[String: Any]] {
            others = all.compactMap { r in
                guard let id = r["id"] as? String, let path = path(id) else { return nil }
                return (path, id, TrackedRanges(json: r["ranges"], isEncoded: false).review)
            }
        }
        others.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        sort()
    }

    private func sort() {
        let here = listed(review), there = others.filter { $0.doc != live?.openId }.map { ($0.path, listed($0.review)) }.filter { !$0.1.isEmpty }
        if here != items { items = here }
        if looking == nil { live?.host?.showReviews(here) }                  // else once the ranges are those of the text again
        if there.map(\.0) != elsewhere.map(\.path) || there.map(\.1) != elsewhere.map(\.items) { elsewhere = there }
    }

    private func listed(_ review: Review) -> [Item] {
        let comments = review.comments.filter { threads[$0.thread].map { $0.resolved == nil } == true }.map { Item(thread: $0.thread, range: $0.range) }
        let changes = review.changes.filter { !accepted.contains($0.id) }.reduce(into: [Item]()) { items, c in
            if let last = items.last?.changes.last, last.inserts, !c.inserts, last.user == c.user, NSMaxRange(last.range) == c.at {
                items[items.count - 1].changes.append(c)
            } else { items.append(Item(changes: [c], range: c.range)) }
        }
        return (comments + changes).enumerated().sorted { ($0.element.range.location, $0.offset) < ($1.element.range.location, $1.offset) }.map(\.element)
    }

    /// The resolved comments of the open file.
    var resolved: [Item] { review.comments.filter { threads[$0.thread]?.resolved != nil }.map { Item(thread: $0.thread, range: $0.range) } }

    /// How many comments and changes the project has, as far as is known.
    var counts: (comments: Int, changes: Int) {
        let all = items + elsewhere.flatMap(\.items), comments = all.filter { $0.thread != nil }.count
        return (comments, all.count - comments)
    }

    func name(_ user: String) -> String { user == me ? "You" : people[user] ?? "Someone" }

    // MARK: What the server says

    /// Follow an event; false if it isn't about comments.
    func take(_ event: OverleafChannel.Event) -> Bool {
        let a = event.args
        guard let id = a.first as? String else {
            guard event.name == "new-comment-threads", let all = a.first as? [String: Any] else { return false }
            add(all)
            return true
        }
        func string(_ i: Int) -> String { a.count > i ? a[i] as? String ?? "" : "" }
        switch event.name {
        case "new-comment":
            guard a.count > 1, let message = Message(json: a[1]) else { return true }
            meet(a[1])
            if threads[id]?.messages.contains(where: { $0.id == message.id }) != true { threads[id, default: Thread()].messages.append(message) }
        case "edit-message":
            if let i = threads[id]?.messages.firstIndex(where: { $0.id == string(1) }) { threads[id]!.messages[i].text = string(2) }
        case "delete-message": threads[id]?.messages.removeAll { $0.id == string(1) }
        case "resolve-thread": threads[id]?.resolved = (a.last as? [String: Any])?["id"] as? String ?? ""
        case "reopen-thread": threads[id]?.resolved = nil
        case "delete-thread": threads[id] = nil
        case "accept-changes":
            guard let ids = a.last as? [String] else { return true }
            accepted.formUnion(ids)
            live?.accepted(Set(ids), in: id)
        default: return false
        }
        sort()
        return true
    }

    private func add(_ all: [String: Any]) {
        for (id, thread) in all {
            guard let thread = thread as? [String: Any] else { continue }
            let messages = thread["messages"] as? [Any] ?? []
            messages.forEach(meet)
            threads[id] = Thread(messages: messages.compactMap(Message.init),
                                 resolved: thread["resolved"] as? Bool == true ? thread["resolved_by_user_id"] as? String ?? "" : nil)
        }
        sort()
    }

    private func meet(_ message: Any) {
        if let user = (message as? [String: Any])?["user"] as? [String: Any] { people.merge(OverleafChannel.names([user])) { _, new in new } }
    }

    // MARK: What you do (what has words answers whether they were sent, so that they aren't lost)

    /// Comment on a piece of the open file's text.
    func comment(_ text: String, on range: NSRange) async -> Bool {
        let id = Signature.id()
        live?.keep(range, as: id)                                   // others may type while the message is on its way
        defer { live?.forget(id) }
        return await act("add the comment") { web in
            try await web.tell("thread/\(id)/messages", ["content": text])
            try self.live?.comment(id)
        }
    }

    func reply(_ text: String, to thread: String) async -> Bool {
        await act("send the reply") { try await $0.tell("thread/\(thread)/messages", ["content": text]) }
    }

    func edit(_ message: Message, in thread: String, to text: String) async -> Bool {
        await act("change the comment") { try await $0.tell("thread/\(thread)/messages/\(message.id)/edit", ["content": text]) }
    }

    func delete(_ message: Message, in thread: String) {
        let own = rights.edits ? "messages" : "own-messages"
        start("delete the comment") { try await $0.tell("thread/\(thread)/\(own)/\(message.id)", method: "DELETE") }
    }

    func resolve(_ thread: String) { settle(thread, "resolve") }
    func reopen(_ thread: String) { settle(thread, "reopen") }
    func delete(_ thread: String) { settle(thread, nil) }

    private func settle(_ thread: String, _ how: String?) {
        guard let doc = doc(of: thread) else { return }
        start("\(how ?? "delete") the comment") {
            try await $0.tell("doc/\(doc)/thread/\(thread)" + (how.map { "/" + $0 } ?? ""), method: how == nil ? "DELETE" : "POST")
        }
    }

    private func doc(of thread: String) -> String? {
        func has(_ r: Review) -> Bool { r.comments.contains { $0.thread == thread } }
        return has(review) ? live?.openId : others.first { has($0.review) }?.doc
    }

    /// Whether a comment can be put on the open file's text now.
    var canComment: Bool { rights.comments && live?.openId != nil }
    /// Whether you choose if your edits are tracked; a reviewer's always are.
    var canTrack: Bool { rights.edits && rights.tracks }
    /// Whether a comment is yours to settle or delete: all are, unless you are a reviewer.
    func isYours(_ thread: String) -> Bool { rights.edits || rights.comments && threads[thread]?.messages.first?.user == me }
    /// Whether you may reject a change in the open file.
    func mayReject(_ item: Item) -> Bool { rights.edits || rights.comments && item.user == me && live?.isNewerForm == false }

    /// Accept changes in the open file. In the newer form of documents that is an edit; in the older one Overleaf is asked
    /// to, once it has them.
    func accept(_ items: [Item]) {
        let ids = Set(items.flatMap(\.changes).map(\.id))
        guard let live, let doc = live.openId, !ids.isEmpty, !live.accept(ids) else { return }
        accepted.formUnion(ids)
        sort()
        start("accept the change") { web in
            do {
                try await live.sent(ids, in: doc)
                try await web.tell("doc/\(doc)/changes/accept", ["change_ids": ids.sorted()])
            } catch {
                self.accepted.subtract(ids)
                self.sort()
                throw error
            }
        }
    }

    /// Reject changes in the open file, which puts the text back as it was: an edit. Undo takes that edit back, but
    /// its text is then an edit of yours: nobody can track a change in someone else's name.
    func reject(_ items: [Item]) {
        let ids = Set(items.flatMap(\.changes).map(\.id))
        if let live { live.host?.takeBack(TextOp(rejecting: live.review.changes.filter { ids.contains($0.id) })) }
    }

    /// Have your edits tracked, or not. Overleaf keeps this for each person, and is always told all of it.
    func track(_ on: Bool) {
        start(on ? "turn on Track Changes" : "turn off Track Changes") { web in
            let now = await self.channel?.tracking
            var all = (now as? [String: Any])?.compactMapValues { $0 as? Bool } ?? [:]
            all["__guests__"] = nil
            if now as? Bool == true { for id in self.people.keys { all[id] = true } }
            guard !self.me.isEmpty else { throw SyncError.offline }
            all[self.me] = on
            try await web.tell("track_changes", ["on_for": all])
        }
    }

    private func start(_ what: String, _ body: @escaping @MainActor (OverleafWebBackend) async throws -> Void) {
        Task { await act(what, body) }
    }

    /// Whether it was done; if not, you are told.
    private func act(_ what: String, _ body: @MainActor (OverleafWebBackend) async throws -> Void) async -> Bool {
        do {
            guard let web else { throw SyncError.offline }
            try await body(web)
            return true
        } catch {
            report?("Couldn’t \(what).", error.localizedDescription)
            return false
        }
    }
}
