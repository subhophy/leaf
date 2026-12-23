import SwiftUI

/// Maintenance ▸ Check Bibliography: what is wrong with the references, once the document is
/// typeset. A click opens the place, where the card has the fixes.
struct BibliographySheet: View {
    @EnvironmentObject private var store: ProjectStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let found = store.issues.filter(\.isOfBibliography)
        VStack(alignment: .leading, spacing: 14) {
            Text("Bibliography").font(.headline)
            if store.isCompiling {
                message { ProgressView(); Text("Typesetting, to see how each reference prints…") }
            } else if found.isEmpty {
                message {
                    Text(store.issues.contains { $0.severity == .error }
                         ? "The document doesn’t typeset without errors. Fix those first, then check again."
                         : "No problems found in the references.")
                }
            } else {
                Text("\(found.count) to look at. Click one for its fixes.").foregroundStyle(.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(found) { issue in
                            IssueRow(issue: issue) { dismiss(); store.reveal(issue) }
                        }
                    }
                    .padding(6)
                }
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 440)
    }

    private func message<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 10) { content() }
            .foregroundStyle(.secondary).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
