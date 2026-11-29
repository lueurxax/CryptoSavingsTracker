import SwiftUI

struct LocalBridgeTransientWorkspaceEditorView: View {
    let artifact: LocalBridgeTransientWorkspaceArtifact
    let onSave: (SnapshotEnvelope) throws -> Void
    let onExport: (SnapshotEnvelope) throws -> Void
    let onDiscard: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @State private var draftText: String
    @State private var validationMessage: String?

    init(
        snapshot: SnapshotEnvelope,
        artifact: LocalBridgeTransientWorkspaceArtifact,
        onSave: @escaping (SnapshotEnvelope) throws -> Void,
        onExport: @escaping (SnapshotEnvelope) throws -> Void,
        onDiscard: @escaping () -> Void
    ) {
        self.artifact = artifact
        self.onSave = onSave
        self.onExport = onExport
        self.onDiscard = onDiscard
        _draftText = State(initialValue: Self.prettyPrintedJSON(for: snapshot))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignSystemLayout.contentInset) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("""
                        This editor works on an isolated transient snapshot workspace. \
                        Saving or exporting here does not mutate the live CloudKit-backed store.
                        """)
                        .font(.footnote)
                    Text(artifact.fileURL.path)
                        .font(.caption2.monospaced())
                        .textSelection(.enabled)
                }
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                .designSystemCard()

                TextEditor(text: $draftText)
                    .font(.system(.body, design: .monospaced))
                    .accessibilityLabel("Bridge workspace JSON")
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 420)
                    .designSystemCard(.groupedFields)

                if let validationMessage {
                    Label(validationMessage, systemImage: "exclamationmark.circle")
                        .font(.footnote)
                        .foregroundStyle(DesignSystemColors.error(colorScheme))
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        actions
                    }
                    .fixedSize(horizontal: true, vertical: false)

                    VStack(alignment: .leading, spacing: 8) {
                        actions
                    }
                }
            }
            .frame(maxWidth: 760)
            .padding(DesignSystemLayout.contentInset)
            .frame(maxWidth: .infinity)
        }
        .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
        .background(DesignSystemColors.canvas(colorScheme).ignoresSafeArea())
        .navigationTitle("Bridge Workspace")
    }

    @ViewBuilder
    private var actions: some View {
        Button("Discard Workspace", role: .destructive) {
            onDiscard()
            dismiss()
        }
        .buttonStyle(.bordered)

        Button("Save Workspace") {
            do {
                try onSave(decodeDraft())
                validationMessage = nil
            } catch {
                validationMessage = error.localizedDescription
            }
        }
        .designSystemSecondaryButton()

        Button("Export Signed Package") {
            do {
                let snapshot = try decodeDraft()
                try onExport(snapshot)
                validationMessage = nil
            } catch {
                validationMessage = error.localizedDescription
            }
        }
        .buttonStyle(DesignSystemPrimaryButtonStyle(expands: false))
    }

    private func decodeDraft() throws -> SnapshotEnvelope {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return try decoder.decode(SnapshotEnvelope.self, from: Data(draftText.utf8))
    }

    private static func prettyPrintedJSON(for snapshot: SnapshotEnvelope) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let data = (try? encoder.encode(snapshot)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}
