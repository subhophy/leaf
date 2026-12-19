import SwiftUI

extension Todo {
    /// Its ring: dashed while it isn't in the PDF.
    func symbol(_ setup: TodoSetup) -> String { isInPDF(setup) ? "circle" : "circle.dashed" }

    func color(_ s: Signals) -> NSColor {
        switch level {
        case .fatal, .error: return s.error
        case .warning: return s.warning
        case .note: return s.note
        }
    }

    /// Where it is, for the lists: its heading (or file and line), and its author when the
    /// document's to-dos have several.
    func place(shared: Bool) -> String {
        [heading ?? "\(file):\(line)", shared ? author : nil].compactMap { $0 }.joined(separator: " · ")
    }

    /// Why its own switch can't show or hide it, if it can't.
    func noSwitch(_ setup: TodoSetup) -> String? {
        if canSwitch(in: setup) { return nil }
        switch package {
        case .comment: return inBody ? "A comment. Load todonotes to show it in the PDF." : "A comment in the preamble."
        case .fixme: return "fixme stops a final typeset at a fatal note, so it can't be hidden."
        default: return "Shown or hidden with all to-dos (Typeset ▸ Show To-Dos in PDF)."
        }
    }
}

struct TodoRing: View {
    let todo: Todo
    let setup: TodoSetup
    @Environment(\.signals) private var signals
    var body: some View { Image(systemName: todo.symbol(setup)).foregroundStyle(Color(nsColor: todo.color(signals))) }
}

/// Shows or hides one to-do in the PDF, by its own option: an eye, crossed out when hidden.
struct TodoEye: View {
    let todo: Todo
    let setup: TodoSetup
    let set: (Bool) -> Void

    var body: some View {
        let shown = todo.isInPDF(setup)
        Button { set(!shown) } label: {
            Image(systemName: shown ? "eye" : "eye.slash").frame(width: 18)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .disabled(!todo.canSwitch(in: setup) || !(todo.isComment || setup.shows(todo.package)))
        .help(todo.noSwitch(setup) ?? (setup.shows(todo.package) || todo.isComment
                                         ? (shown ? "Hide in the PDF" : "Show in the PDF")
                                         : "All to-dos are hidden (Typeset ▸ Show To-Dos in PDF)."))
    }
}

/// A to-do beside its place in the text: what it says, where, and the two things to do with it.
struct TodoCard: View {
    let todo: Todo
    let list: TodoList
    let setShown: (Bool) -> Void
    let resolve: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                TodoRing(todo: todo, setup: list.setup)
                Text(todo.text).font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Text(todo.place(shared: list.isShared)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 12)
                TodoEye(todo: todo, setup: list.setup, set: setShown)
                Button("Resolve", action: resolve).keyboardShortcut(.defaultAction)
                    .help(todo.kept == nil ? "Remove it from the source" : "Remove the note and keep its text")
            }
            .padding(.leading, 20)
        }
        .frame(minWidth: 260, maxWidth: 400, alignment: .leading)
        .padding(12)
        .focusEffectDisabled()      // see IssueCard
    }
}

/// The to-dos in the title bar's list: each with its place and eye; a click opens it.
struct TodoRows: View {
    @EnvironmentObject var store: ProjectStore
    let dismiss: () -> Void

    var body: some View {
        let list = store.todos
        if !list.isEmpty {
            Text("To Do").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 2)
            ForEach(list.items) { todo in
                TodoRow(todo: todo, list: list, open: { dismiss(); store.reveal(todo) }, setShown: { store.setShown(todo, $0) })
            }
        }
    }
}

private struct TodoRow: View {
    let todo: Todo
    let list: TodoList
    let open: () -> Void
    let setShown: (Bool) -> Void
    @State private var hovered = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button(action: open) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    TodoRing(todo: todo, setup: list.setup).font(.caption)
                    Text(todo.text).lineLimit(2)
                    Spacer(minLength: 10)
                    Text(todo.place(shared: list.isShared)).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.head)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            TodoEye(todo: todo, setup: list.setup, set: setShown)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(hovered ? Color.primary.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .onHover { hovered = $0 }
    }
}
