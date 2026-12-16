import KasumiMarkdown
import SwiftUI

@MainActor @Observable
private final class ExportPreferences {
    static let shared = ExportPreferences()
    var library = MacExportLibrary.load() {
        didSet { library.store() }
    }
}

struct MacExportSheet: View {
    let job: MacExportJob
    @State private var format: ReaderExportFormat
    @State private var drafts: [String: MacExportDraft]
    private let preferences = ExportPreferences.shared
    private var saved: [MacExportPreset] {
        get { preferences.library.saved }
        nonmutating set { preferences.library.saved = newValue }
    }
    @State private var editorID = UUID()
    @State private var invalid = false
    @State private var naming = false
    @State private var renaming = false
    @State private var deleting = false
    @State private var name = ""

    init(job: MacExportJob) {
        self.job = job
        let library = ExportPreferences.shared.library
        _format = State(initialValue: library.format)
        _drafts = State(initialValue: library.recent)
    }

    private var draft: MacExportDraft {
        get { drafts[format.rawValue] ?? MacExportDraft(configuration: MacExportConfiguration(format: format)) }
        nonmutating set { drafts[format.rawValue] = newValue }
    }

    private var builtin: [MacExportPreset] { MacExportPreset.builtins(for: format) }
    private var custom: [MacExportPreset] { saved.filter { $0.configuration.format == format } }
    private var selected: MacExportPreset? { (builtin + custom).first { $0.id == draft.presetID } }
    private var modified: Bool { selected?.configuration != draft.configuration }
    private var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var validName: Bool {
        !cleanName.isEmpty
            && !(builtin + custom).contains {
                (!renaming || $0.id != draft.presetID)
                    && $0.name.localizedCaseInsensitiveCompare(cleanName) == .orderedSame
            }
    }

    var body: some View {
        let request = job.request(for: draft.configuration)
        let ready = job.preview?.request == request && !invalid ? job.preview : nil
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ZStack {
                    Color(nsColor: .underPageBackgroundColor)
                    if let preview = job.preview {
                        MacExportCanvas(preview: preview, delegate: job)
                            .opacity(ready == nil ? 0.45 : 1)
                            .allowsHitTesting(ready != nil)
                    }
                    if invalid || job.previewError != nil {
                        Text(invalid ? "Enter a value in the allowed range." : job.previewError ?? "")
                            .multilineTextAlignment(.center).padding()
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)).padding()
                    } else if ready == nil {
                        ProgressView(request == nil ? "Updating Document…" : "Preparing Preview…")
                            .padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
                Divider()
                VStack(spacing: 0) {
                    selectors.padding(16)
                    Divider()
                    MacExportSettings(
                        config: settingsBinding,
                        reader: job.session.style
                    )
                    .id(editorID)
                    .onPreferenceChange(InvalidExportField.self) { invalid = $0 }
                }
                .frame(width: 365)
                .disabled(job.busy)
            }
            Divider()
            HStack {
                if job.rendering {
                    progressView
                } else if let error = job.error {
                    Text(error).foregroundStyle(.red)
                } else if let ready {
                    Text(ready.summary).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
                if format == .pdf {
                    Button("Print…") { if let ready { job.printPreview(ready) } }
                        .disabled(ready == nil || job.busy)
                }
                Button("Cancel") { job.cancelOrDismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(job.cancelling || job.choosingDestination || job.printing)
                Button("Export…") {
                    if let ready {
                        let current = draft
                        job.chooseDestination(ready) {
                            var library = preferences.library
                            library.format = current.configuration.format
                            library.recent[library.format.rawValue] = current
                            preferences.library = library
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(job.busy || ready == nil)
            }
            .controlSize(.large).padding(16)
        }
        .frame(minWidth: 750, minHeight: 480)
        .task(id: request) { await job.refresh(request) }
        .alert(renaming ? "Rename Preset" : "Save Preset", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                if renaming, let index = saved.firstIndex(where: { $0.id == draft.presetID }) {
                    saved[index].name = cleanName
                } else {
                    let preset = MacExportPreset(
                        id: UUID().uuidString, name: cleanName, configuration: draft.configuration)
                    saved.append(preset)
                    apply(preset)
                }
            }.disabled(!validName).keyboardShortcut(.defaultAction)
        }
        .alert("Delete “\(selected?.name ?? "")”?", isPresented: $deleting) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                let id = draft.presetID
                saved.removeAll { $0.id == id }
                draft.presetID = "reader"
            }
        }
    }

    private var selectors: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
            GridRow {
                Text("Format")
                Picker(
                    "Format",
                    selection: Binding(
                        get: { format },
                        set: {
                            format = $0
                            editorID = UUID()
                        })
                ) {
                    ForEach(ReaderExportFormat.allCases) { Text($0.label).tag($0) }
                }.pickerStyle(.segmented).labelsHidden()
            }
            GridRow {
                Text("Preset")
                HStack {
                    Menu {
                        ForEach(builtin) { preset in Button(preset.name) { apply(preset) } }
                        if !custom.isEmpty {
                            Divider()
                            ForEach(custom) { preset in Button(preset.name) { apply(preset) } }
                        }
                    } label: {
                        Text((selected?.name ?? "Custom") + (modified && selected != nil ? " (Modified)" : ""))
                            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Menu {
                        Button("Save as Preset…") { beginName("") }.disabled(invalid)
                        if let preset = custom.first(where: { $0.id == draft.presetID }) {
                            Button("Update Preset") {
                                guard let index = saved.firstIndex(where: { $0.id == preset.id }) else { return }
                                saved[index].configuration = draft.configuration
                            }
                            .disabled(!modified || invalid)
                            Button("Rename…") { beginName(preset.name, rename: true) }
                            Button("Duplicate…") { beginName(preset.name + " Copy") }
                            Button("Delete…", role: .destructive) { deleting = true }
                        }
                        Divider()
                        Button("Restore Preset Defaults") { if let selected { apply(selected) } }.disabled(
                            !modified || selected == nil)
                        Button("Reset to Reader") { apply(builtin[0]) }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("Manage Presets").help("Manage Presets")
                }
            }
        }
    }

    private func beginName(_ value: String, rename: Bool = false) {
        renaming = rename
        name = value
        naming = true
    }

    private func apply(_ preset: MacExportPreset) {
        editorID = UUID()
        draft = MacExportDraft(presetID: preset.id, configuration: preset.configuration)
    }

    // A focused field may finish editing as a preset replaces its form.
    private var settingsBinding: Binding<MacExportConfiguration> {
        let identity = editorID
        let original = draft.configuration
        return Binding(
            get: { editorID == identity ? draft.configuration : original },
            set: { if editorID == identity { draft.configuration = $0 } })
    }

    @ViewBuilder private var progressView: some View {
        if job.cancelling {
            ProgressView("Cancelling…")
        } else {
            switch job.progress {
            case nil, .layingOut: ProgressView("Laying Out…")
            case .rendering(let completed, let total):
                ProgressView(value: Double(completed), total: Double(total)) {
                    Text("Rendering \(completed) of \(total)…")
                }
            case .encoding: ProgressView("Writing File…")
            }
        }
    }
}
