import SwiftUI

/// Who said or did something, and when.
private struct Byline: View {
    let person: String, name: String, date: Date?
    @Environment(\.colorScheme) private var scheme

    private var time: String? {
        guard let date else { return nil }
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        let day = Date.FormatStyle().day().month()
        return date.formatted(calendar.isDate(date, equalTo: Date(), toGranularity: .year) ? day.hour().minute() : day.year())
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(name.prefix(1).uppercased()).font(.caption.weight(.bold)).foregroundStyle(scheme == .dark ? .black : .white)
                .frame(width: 24, height: 24)
                .background(Color(nsColor: CoauthorCaret.color(person, dark: scheme == .dark)), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(name).fontWeight(.medium)
                if let time { Text(time).font(.caption).foregroundStyle(.secondary) }
            }
            .lineLimit(1)
        }
    }
}

/// What a change does to the text: what it took out struck through, what it put in underlined.
private struct ChangedText: View {
    let changes: [Review.Change]
    /// In a sentence, as on its card, not only the words.
    var told = false
    @Environment(\.signals) private var signals

    var body: some View {
        let old = changes.first { !$0.inserts }.map { quoted($0).strikethrough().foregroundColor(Color(nsColor: signals.error)) }
        let new = changes.first { $0.inserts }.map { quoted($0).underline().foregroundColor(Color(nsColor: signals.added)) }
        switch (old, new) {
        case let (old?, new?): told ? Text("Replaced ") + old + Text(" by ") + new : old + Text(" → ") + new
        case let (old?, nil): told ? Text("Deleted ") + old : old
        case let (nil, new?): told ? Text("Added ") + new : new
        case (nil, nil): EmptyView()
        }
    }

    /// Its words, as much as a card holds; spaces and line breaks alone would show as nothing.
    private func quoted(_ c: Review.Change) -> Text {
        let words = c.words
        if words.allSatisfy(\.isWhitespace) { return Text(words.contains(where: \.isNewline) ? "a line break" : "a space").italic() }
        return Text(words.count > 300 ? String(words.prefix(300)) + "…" : words)
    }
}

/// A comment with its replies, or a change, and what you can do with it. It follows what the others do.
struct ReviewCard: View {
    @ObservedObject var reviewing: Reviewing
    let id: String
    /// Closes the card, where it is one that opens.
    var close: () -> Void = {}

    var body: some View {
        let item = reviewing.items.first { $0.id == id }
        VStack(alignment: .leading, spacing: 8) {
            if let item {
                if let thread = item.thread { ThreadView(reviewing: reviewing, id: thread) } else { change(item) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusEffectDisabled()      // see IssueCard
        .onChange(of: item == nil) { _, gone in if gone { close() } }
    }

    @ViewBuilder private func change(_ item: Reviewing.Item) -> some View {
        Byline(person: item.user ?? "", name: reviewing.name(item.user ?? ""), date: item.changes.first?.date)
        ChangedText(changes: item.changes, told: true).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        if reviewing.mayReject(item) {
            HStack {
                Spacer()
                Button("Reject") { reviewing.reject([item]) }
                if reviewing.rights.edits { Button("Accept") { reviewing.accept([item]) } }
            }
        }
    }
}

/// The messages of a comment, and a field to reply in.
private struct ThreadView: View {
    @ObservedObject var reviewing: Reviewing
    let id: String
    /// The message being edited.
    @State private var edited: String?

    var body: some View {
        let messages = reviewing.threads[id]?.messages ?? [], first = messages.first?.id
        ForEach(messages) { m in
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Byline(person: m.user, name: reviewing.name(m.user), date: m.date)
                    Spacer(minLength: 0)
                    menu(m, isFirst: m.id == first)
                    if m.id == first, reviewing.isYours(id) {
                        Button("Resolve") { reviewing.resolve(id) }.controlSize(.small)
                    }
                }
                if edited == m.id {
                    MessageField(title: "Comment", text: m.text) { text in
                        guard await reviewing.edit(m, in: id, to: text) else { return false }
                        edited = nil
                        return true
                    }
                    .onExitCommand { edited = nil }
                } else {
                    Text(m.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        if reviewing.rights.comments { MessageField(title: "Reply") { await reviewing.reply($0, to: id) } }
    }

    /// Your own messages can be changed; deleting the first deletes the comment.
    @ViewBuilder private func menu(_ m: Reviewing.Message, isFirst: Bool) -> some View {
        let isMine = m.user == reviewing.me && reviewing.rights.comments
        if isMine || isFirst && reviewing.isYours(id) {
            Menu {
                if isMine { Button("Edit") { edited = m.id } }
                if isFirst { Button("Delete Comment") { reviewing.delete(id) } } else { Button("Delete Reply") { reviewing.delete(m, in: id) } }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("More")
        }
    }
}

/// A field to write a message in: Return sends it, and it keeps what you wrote if that fails.
private struct MessageField: View {
    let title: String
    @State var text = ""
    @State private var isSending = false
    let send: @MainActor (String) async -> Bool

    init(title: String, text: String = "", send: @escaping @MainActor (String) async -> Bool) {
        self.title = title
        _text = State(initialValue: text)
        self.send = send
    }

    var body: some View {
        TextField(title, text: $text, prompt: Text(title + "…"), axis: .vertical)
            .labelsHidden()
            .lineLimit(1...8)
            .textFieldStyle(.roundedBorder)
            .disabled(isSending)
            .onSubmit {
                let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !message.isEmpty, !isSending else { return }
                isSending = true
                Task {
                    if await send(message) { text = "" }
                    isSending = false
                }
            }
    }
}

/// Where a new comment is written.
struct NewCommentCard: View {
    let send: @MainActor (String) async -> Bool
    @FocusState private var isFocused: Bool

    var body: some View {
        MessageField(title: "Comment", send: send).focused($isFocused).onAppear { isFocused = true }
    }
}

/// A card standing beside the text (`ReviewColumn`), in the theme's colours; a click on it chooses it.
struct CardBesideText: ViewModifier {
    let palette: EditorPalette
    let choose: () -> Void

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9)
        content
            .padding(10)
            .background(Color(nsColor: palette.text).opacity(0.04), in: shape)
            .background(Color(nsColor: palette.background), in: shape)
            .overlay { shape.strokeBorder(Color(nsColor: palette.text).opacity(0.14)) }
            .contentShape(shape)
            .simultaneousGesture(TapGesture().onEnded(choose))
            .environment(\.colorScheme, palette.isDark ? .dark : .light)
    }
}

/// The comments and tracked changes in the title bar's list: those of the open file, then of the others, then the
/// comments resolved here. A click opens one at its place.
struct ReviewRows: View {
    @EnvironmentObject var store: ProjectStore
    @ObservedObject var reviewing: Reviewing
    let dismiss: () -> Void

    var body: some View {
        let changes = reviewing.items.filter { $0.thread == nil }, mine = changes.filter(reviewing.mayReject)
        VStack(alignment: .leading, spacing: 0) {
            section("Comments", reviewing.items.filter { $0.thread != nil })
            section("Changes", changes) {
                if reviewing.rights.edits { Button("Accept All") { reviewing.accept(changes) } }
                if !mine.isEmpty { Button("Reject All") { reviewing.reject(mine) } }
            }
            ForEach(reviewing.elsewhere, id: \.path) { file in section("In " + file.path, file.items, in: file.path) }
            section("Resolved Comments", reviewing.resolved)
        }
        .task { await reviewing.lookElsewhere() }
    }

    @ViewBuilder
    private func section<Actions: View>(_ title: String, _ items: [Reviewing.Item], in path: String? = nil,
                                        @ViewBuilder _ actions: () -> Actions = { EmptyView() }) -> some View {
        if !items.isEmpty {
            HStack(spacing: 10) {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                actions().font(.caption).buttonStyle(.link)
            }
            .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 2)
            ForEach(items) { item in
                ReviewRow(reviewing: reviewing, item: item, line: path == nil ? store.line(of: item) : nil) {
                    dismiss()
                    store.reveal(item, in: path)
                }
            }
        }
    }
}

private struct ReviewRow: View {
    @ObservedObject var reviewing: Reviewing
    let item: Reviewing.Item
    let line: Int?
    let open: () -> Void
    @Environment(\.signals) private var signals
    @State private var hovered = false

    var body: some View {
        let thread = item.thread.flatMap { reviewing.threads[$0] }, isResolved = thread?.resolved != nil
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button(action: open) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: thread == nil ? "plusminus" : "text.bubble").font(.caption)
                        .foregroundStyle(Color(nsColor: thread == nil ? signals.added : signals.warning))
                    Group {
                        if let thread { Text(thread.messages.first?.text ?? "") } else { ChangedText(changes: item.changes) }
                    }
                    .lineLimit(2)
                    Spacer(minLength: 10)
                    Text([reviewing.name(item.user ?? thread?.messages.first?.user ?? ""), line.map { ":\($0)" }].compactMap { $0 }.joined(separator: " "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isResolved)
            if isResolved, let id = item.thread, reviewing.isYours(id) {
                Button("Reopen") { reviewing.reopen(id) }.font(.caption).buttonStyle(.link)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(hovered && !isResolved ? Color.primary.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .onHover { hovered = $0 }
    }
}

/// In the title bar where the project's plan has Track Changes: whether what you type is tracked.
struct TrackingMenu: View {
    @ObservedObject var reviewing: Reviewing

    var body: some View {
        if reviewing.rights.tracks || reviewing.isTracking {
            TitlebarMenu(help: reviewing.isTracking ? "Your edits are tracked" : "Your edits aren’t tracked") {
                Picker("Your Edits", selection: Binding(get: { reviewing.isTracking }, set: { reviewing.track($0) })) {
                    Text("Editing").tag(false)
                    Text("Reviewing").tag(true)
                }
                .pickerStyle(.inline).labelsHidden()
                .disabled(!reviewing.canTrack)
            } label: {
                if reviewing.isTracking { Text("Reviewing") } else { TitlebarSymbol(name: "pencil") }
            }
        }
    }
}

/// Edit ▸ Add Comment and Track Changes.
struct ReviewItems: View {
    let reviewing: Reviewing?

    var body: some View {
        if let reviewing { Items(reviewing: reviewing) } else { Items(reviewing: Self.none) }
    }
    /// What there is without a project: nothing that could be done.
    private static let none = Reviewing()

    private struct Items: View {
        @ObservedObject var reviewing: Reviewing
        var body: some View {
            Button("Add Comment…") { NSApp.sendAction(#selector(LeafTextView.addComment(_:)), to: nil, from: nil) }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(!reviewing.rights.comments)
            Toggle("Track Changes", isOn: Binding(get: { reviewing.isTracking }, set: { reviewing.track($0) }))
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(!reviewing.canTrack)
        }
    }
}
