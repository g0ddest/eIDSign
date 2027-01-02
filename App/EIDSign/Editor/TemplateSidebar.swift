import EIDSignAppModel
import EIDSignStamp
import SwiftUI

/// The editor's left column: the templates on top, the selected template's layers below.
struct TemplateSidebar: View {
    let model: TemplateEditorModel
    let library: TemplateLibrary
    /// "Export Template…" and "Import Template…" (the window's panels), and `.eidstamp` files dropped on the list.
    let exportTemplate: () -> Void
    let importTemplates: () -> Void
    let importFiles: ([URL]) -> Void
    /// A list operation failed (shown like a failed save).
    let failed: (TemplateStoreError) -> Void

    var body: some View {
        VStack(spacing: 0) {
            TemplateList(model: model, library: library, exportTemplate: exportTemplate,
                         importTemplates: importTemplates, importFiles: importFiles, failed: failed)
            Divider()
            LayersList(model: model)
                .frame(minHeight: 170, idealHeight: 230)
        }
    }
}

/// The templates with the "default" mark, then the library's files that could not be loaded (inactive rows with
/// why); under the list "+", "−", "⧉" and "…" ("Make Default Template", "Restore Default Templates", "Export
/// Template…", "Import Template…"). These operations are not undoable and deleting asks first (it clears the editor's
/// undo stack); a double click on a row renames the template, one undo step. `.eidstamp` files dropped on the list
/// are imported.
private struct TemplateList: View {
    /// What "−" asks about.
    private struct Deletion {
        let id: UUID
        let name: String
    }

    @Environment(\.undoManager) private var undoManager
    let model: TemplateEditorModel
    let library: TemplateLibrary
    let exportTemplate: () -> Void
    let importTemplates: () -> Void
    let importFiles: ([URL]) -> Void
    let failed: (TemplateStoreError) -> Void
    /// The template whose row shows the name field, and what is typed there. Kept here, not in the field: every
    /// action of the list takes a pending rename first, even one (a borderless button) that leaves the field focused.
    @State private var renaming: UUID?
    @State private var renameText = ""
    @State private var deletion: Deletion?

    var body: some View {
        VStack(spacing: 0) {
            List(selection: Binding(get: { model.selectedTemplateID }, set: select)) {
                Section("Templates") {
                    ForEach(Array(library.templates.enumerated()), id: \.element.template.id) { index, loaded in
                        let id = loaded.template.id
                        Group {
                            if renaming == id {
                                RenameField(text: $renameText, commit: commitRename) { renaming = nil }
                            } else {
                                TemplateRow(name: loaded.template.name, isDefault: id == library.defaultID,
                                            isSelected: id == model.selectedTemplateID, index: index)
                            }
                        }
                        .tag(id)
                    }
                    ForEach(Array(libraryWarnings.enumerated()), id: \.offset) { index, warning in
                        LibraryWarningRow(warning: warning, index: index, restore: restoreDefaults)
                            .selectionDisabled()
                    }
                }
            }
            // A double click is the list's primary action; no context menu of its own.
            .contextMenu(forSelectionType: UUID.self) { _ in } primaryAction: { ids in
                if ids.count == 1, let id = ids.first { startRenaming(id) }
            }
            .accessibilityIdentifier(AXID.Editor.templateList)
            .dropDestination(for: URL.self) { urls, _ in dropped(urls) }
            Divider()
            toolbar
        }
        .onChange(of: model.selectedTemplateID) { _, id in
            // A switch from outside the list (undo, "Edit Template…"): the rename no longer applies.
            if renaming != id { renaming = nil }
        }
        .confirmationDialog(Text(verbatim: Messages.deleteTemplateQuestion(deletion?.name ?? "")),
                            isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }),
                            titleVisibility: .visible, presenting: deletion) { deletion in
            Button(String(localized: "Delete"), role: .destructive) { delete(deletion.id) }
            Button(String(localized: "Cancel"), role: .cancel) {}
        }
    }

    private var toolbar: some View {
        HStack(spacing: 2) {
            Button(action: newTemplate) { Label(Messages.newTemplateName, systemImage: "plus") }
                .help(Messages.newTemplateName)
                .accessibilityIdentifier(AXID.Editor.newTemplate)
            Button(action: askToDelete) { Label("Delete Template", systemImage: "minus") }
                .help(String(localized: "Delete Template"))
                .disabled(model.loaded == nil)
                .accessibilityIdentifier(AXID.Editor.deleteTemplate)
            Button(action: duplicate) { Label("Duplicate Template", systemImage: "plus.square.on.square") }
                .help(String(localized: "Duplicate Template"))
                .disabled(model.loaded == nil)
                .accessibilityIdentifier(AXID.Editor.duplicateTemplate)
            Spacer()
            Menu {
                Button("Make Default Template") { makeDefault() }
                    .disabled(model.loaded == nil || model.selectedTemplateID == library.defaultID)
                    .accessibilityIdentifier(AXID.Editor.makeDefault)
                Button("Restore Default Templates", action: restoreDefaults)
                    .accessibilityIdentifier(AXID.Editor.restoreDefaults)
                Divider()
                Button("Export Template…") {
                    commitRename()
                    exportTemplate()
                }
                .disabled(model.loaded == nil)
                .accessibilityIdentifier(AXID.Editor.exportTemplate)
                Button("Import Template…") {
                    commitRename()
                    importTemplates()
                }
                .accessibilityIdentifier(AXID.Editor.importTemplate)
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(String(localized: "More"))
            .accessibilityIdentifier(AXID.Editor.templateMenu)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
    }

    /// The library-wide warnings: skipped folders and an unreadable `library.json`.
    private var libraryWarnings: [EditorWarning] {
        model.warnings.filter { warning in
            switch warning {
            case .skippedTemplate, .indexUnreadable: true
            default: false
            }
        }
    }

    // MARK: Actions

    private func select(_ id: UUID?) {
        guard let id else { return }
        commitRename()
        model.selectTemplate(id, undoManager: undoManager)
    }

    private func startRenaming(_ id: UUID) {
        select(id)
        guard let template = model.loaded?.template, template.id == id else { return }
        renameText = template.name
        renaming = id
    }

    /// Takes the typed name as one step, while its template is still the selected one; an empty name or the same one
    /// changes nothing. Return, leaving the field and every action of the list call it first.
    private func commitRename() {
        guard let id = renaming else { return }
        renaming = nil
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, model.selectedTemplateID == id else { return }
        model.commit(.editProperty, undoManager: undoManager) { $0.name = name }
    }

    private func newTemplate() {
        commitRename()
        perform { try model.newTemplate(named: Messages.newTemplateName, undoManager: undoManager) }
    }

    private func duplicate() {
        commitRename()
        guard let name = model.loaded?.template.name else { return }
        perform { try model.duplicateSelectedTemplate(named: Messages.copyName(name), undoManager: undoManager) }
    }

    private func askToDelete() {
        commitRename()
        guard let template = model.loaded?.template else { return }
        deletion = Deletion(id: template.id, name: template.name)
    }

    private func delete(_ id: UUID) {
        guard model.selectedTemplateID == id else { return }
        perform { try model.deleteSelectedTemplate(undoManager: undoManager) }
    }

    private func makeDefault() {
        commitRename()
        guard let id = model.selectedTemplateID else { return }
        perform { try model.setDefault(id, undoManager: undoManager) }
    }

    private func restoreDefaults() {
        commitRename()
        perform { try model.restoreDefaults(undoManager: undoManager) }
    }

    /// Imports the dropped `.eidstamp` files; a drop without any is refused.
    private func dropped(_ urls: [URL]) -> Bool {
        let files = urls.filter { $0.isFileURL && $0.pathExtension.lowercased() == TemplateStore.archiveExtension }
        guard !files.isEmpty else { return false }
        commitRename()
        importFiles(files)
        return true
    }

    private func perform(_ operation: () throws -> Void) {
        do {
            try operation()
        } catch {
            failed(error as? TemplateStoreError ?? .io(error.localizedDescription))
        }
    }
}

private struct TemplateRow: View {
    let name: String
    let isDefault: Bool
    let isSelected: Bool
    let index: Int

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: name).lineLimit(1)
            if isDefault {
                Text(Messages.defaultMark)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().strokeBorder(Color.secondary.opacity(0.6)))
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: isDefault ? "\(name), \(Messages.defaultMark)" : name))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(AXID.Editor.template(index))
    }
}

/// The name of the template being renamed: Return or leaving the field takes it (`commit`), Esc gives up.
private struct RenameField: View {
    @Binding var text: String
    let commit: () -> Void
    let cancel: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        TextField(String(localized: "Name"), text: $text)
            .labelsHidden()
            .textFieldStyle(.plain)
            .focused($focused)
            .onSubmit(commit)
            .onExitCommand(perform: cancel)
            .onChange(of: focused) { _, isFocused in
                if !isFocused { commit() }
            }
            .onAppear {
                Task { @MainActor in focused = true }
            }
            .accessibilityIdentifier(AXID.Editor.templateRename)
    }
}

/// A folder that could not be loaded, or the unreadable template list with "Restore Default Templates":
/// greyed, with a warning sign; it cannot be selected.
private struct LibraryWarningRow: View {
    let warning: EditorWarning
    let index: Int
    let restore: () -> Void

    var body: some View {
        switch warning {
        case .skippedTemplate(let folder, let reason):
            row {
                Text(verbatim: Messages.skippedReason(reason))
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: folder)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "\(Messages.skippedReason(reason)), \(folder)"))
            .accessibilityIdentifier(AXID.Editor.skippedTemplate(index))
        case .indexUnreadable:
            row {
                Text(verbatim: Messages.storeErrorDetail(.unreadableIndex))
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Restore Default Templates", action: restore)
                    .controlSize(.small)
                    .accessibilityIdentifier(AXID.Editor.repairIndex)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(verbatim: Messages.storeErrorDetail(.unreadableIndex)))
            .accessibilityIdentifier(AXID.Editor.indexUnreadable)
        default:
            EmptyView()
        }
    }

    private func row<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                content()
            }
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}
