import BartopStore
import SwiftUI

struct AppearanceSettingsView: View {
    @Bindable var model: AppearanceSettingsModel
    let current: SpacingPreset
    let animation: String
    let writable: Bool
    let perform: PerformSettingsAction
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let selected = model.selection ?? current
        let options = model.animations
        let active = options.first { $0.id == animation }?.id ?? options.first?.id
        Form {
            if !options.isEmpty {
                Section {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 168), spacing: 12)], spacing: 12) {
                        ForEach(options) { option in
                            AnimationButton(option: option, selected: option.id == active) {
                                perform { try await model.setAnimation(option.id) }
                            }
                        }
                    }
                    .padding(.vertical, 6)
                    if model.canPreviewShelf {
                        LabeledContent("See it at full size and speed") {
                            Button("Show on Shelf") { model.previewShelf() }
                        }
                    }
                } header: {
                    Text("Opening animation")
                } footer: {
                    if reduceMotion {
                        Text("Reduce Motion is on. The Shelf uses Fade until you turn it off.")
                    } else {
                        Text("Hold the pointer over an animation to watch it, at the speed the Shelf plays it. Click to use it for the Shelf.")
                    }
                }
                .disabled(!writable)
            }
            Section {
                HStack(spacing: CGFloat(selected.spacing)) {
                    ForEach(["moon.fill", "speaker.wave.2.fill", "wifi", "battery.75", "magnifyingglass"], id: \.self) {
                        Image(systemName: $0).frame(width: 20)
                    }
                }
                .symbolRenderingMode(.hierarchical)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(.quaternary, in: .rect(cornerRadius: 12, style: .continuous))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Spacing preview")
                .accessibilityValue("\(selected.spacing) points")
                .padding(.vertical, 8)
                Picker("Spacing", selection: Binding(get: { selected }, set: { model.selection = $0 })) {
                    ForEach(SpacingPreset.allCases, id: \.self) { preset in
                        Text("\(preset.rawValue.capitalized) (\(preset.spacing) pt)").tag(preset)
                    }
                }
                LabeledContent("Current spacing", value: "\(current.rawValue.capitalized) (\(current.spacing) pt)")
                HStack {
                    Spacer()
                    if model.applying { ProgressView().controlSize(.small).accessibilityLabel("Applying spacing") }
                    Button("Apply") { perform { try await model.apply(current: current) } }
                }
            } header: {
                Text("Menu bar item spacing")
            } footer: {
                Text("Closer spacing makes room for more items on this Mac. Changing spacing restarts BarFlow. Other apps use the new spacing the next time they open.")
            }
            .disabled(model.applying)
        }
        .sheet(isPresented: Binding(get: { model.relaunchList != nil }, set: { if !$0 { model.dismissList() } })) {
            VStack(alignment: .leading, spacing: 16) {
                Label("Spacing applied", systemImage: "checkmark.circle.fill").font(.title2.weight(.semibold))
                if let apps = model.relaunchList, !apps.isEmpty {
                    Text("These apps will use the new spacing the next time they launch.")
                    List(apps) { Text($0.name) }.frame(height: 176).accessibilityLabel("Apps to relaunch")
                    HStack {
                        Button("Later", action: model.dismissList).keyboardShortcut(.cancelAction)
                        Spacer()
                        Button("Relaunch now", action: model.relaunch)
                    }
                } else {
                    Text("No apps need to relaunch.")
                    Button("Done", action: model.dismissList).keyboardShortcut(.defaultAction)
                }
            }
            .padding(24).frame(width: 400)
        }
    }
}

private struct AnimationButton: View {
    let option: OpeningAnimationOption
    let selected: Bool
    let choose: () -> Void
    @State private var replay = 0
    @State private var closing = false
    @State private var hovering = false

    var body: some View {
        Button {
            replay += 1
            choose()
        } label: {
            VStack(spacing: 6) {
                option.preview(closing)
                    .frame(maxWidth: .infinity)
                    .background(.quaternary, in: .rect(cornerRadius: 10))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.1),
                                          lineWidth: selected ? 2 : 1)
                    }
                HStack(spacing: 4) {
                    if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor) }
                    Text(option.title).lineLimit(1).minimumScaleFactor(0.9)
                }
                .font(.callout)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { inside in
            hovering = inside
            if inside { replay += 1 }
        }
        // Loop while the pointer rests on the card: one short replay was over before it was noticed.
        .task(id: replay) {
            guard replay > 0 else { return }
            repeat {
                closing = true
                do { try await Task.sleep(for: .seconds(option.replay.closing)) } catch { return }
                closing = false
                do { try await Task.sleep(for: .seconds(option.replay.opening)) } catch { return }
            } while hovering
        }
    }
}
