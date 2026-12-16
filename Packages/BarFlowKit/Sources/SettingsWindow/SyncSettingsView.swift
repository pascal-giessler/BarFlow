import BartopStore
import SwiftUI

struct SyncSettingsView: View {
    @Bindable var model: SyncSettingsModel
    let snapshot: BartopSnapshot
    let perform: PerformSettingsAction

    var body: some View {
        Form {
            Section {
                Text(snapshot.settingsURL.path(percentEncoded: false))
                    .textSelection(.enabled).font(.body.monospaced())
                Button("Choose folder…", systemImage: "folder") { perform { try await model.select(.folder) } }
                    .disabled(snapshot.fileStatus != .writable)
            } header: {
                Text("Settings file")
            } footer: {
                Text("Choose a shared folder like iCloud Drive to sync your Bartops, Shelf settings and shortcuts across Macs.")
            }
            Section("Transfer settings") {
                HStack {
                    Button("Export…") { perform { try await model.select(.exportFile) } }
                    Button("Import…") { perform { try await model.select(.importFile) } }
                        .disabled(snapshot.fileStatus != .writable)
                }
            }
            Section("Previous versions") {
                if model.loadingHistory && model.versions.isEmpty {
                    ProgressView("Loading previous versions…").controlSize(.small)
                } else if let error = model.historyError {
                    Label(error, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                    Button("Try again") { perform { await model.refresh() } }
                } else if model.versions.isEmpty {
                    Label("Previous versions appear here when you save changes.", systemImage: "clock.arrow.circlepath")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.versions) { version in
                        LabeledContent {
                            Button("Restore…") { model.pendingRestore = version }
                                .disabled(!version.canRestore)
                                .accessibilityLabel("Restore version \(version.number)")
                        } label: {
                            Text(version.number == 1 ? "Most recent version" : "\(version.number) versions ago")
                            Text(version.date.formatted(date: .abbreviated, time: .standard))
                            Text(version.summary).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .task(id: snapshot) { await model.refresh() }
        .alert(item: $model.pendingRestore) { version in
            Alert(title: Text("Restore this version?"),
                  message: Text("This replaces the current synced settings with the selected version."),
                  primaryButton: .default(Text("Restore")) { perform { try await model.restore(version) } },
                  secondaryButton: .cancel())
        }
    }
}
