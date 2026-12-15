import SwiftUI
import SiYeCore

struct FavoriteEditorSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let entry: LibraryEntry
    @State private var note: String
    @State private var selected: Set<String>
    @State private var showNewFolder = false
    @State private var showDiscard = false
    @State private var failure: String?

    init(entry: LibraryEntry) {
        self.entry = entry
        _note = State(initialValue: entry.note)
        _selected = State(initialValue: Set(entry.folders))
    }

    private var changed: Bool { note != entry.note || selected != Set(entry.folders) }
    private var tooLong: Bool { note.trimmingCharacters(in: .whitespacesAndNewlines).count > LibraryStore.maxNoteLength }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $note)
                        .frame(minHeight: 110)
                        .accessibilityLabel("备注")
                        .accessibilityIdentifier("favoriteNote")
                } header: {
                    Text("备注")
                } footer: {
                    Text("\(note.count) / \(LibraryStore.maxNoteLength)")
                        .foregroundStyle(tooLong ? Color.red : Color.secondary)
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }

                if entry.saved {
                    Section("收藏夹") {
                        ForEach(model.librarySnapshot.folders) { folder in
                            Button {
                                if !selected.insert(folder.name).inserted { selected.remove(folder.name) }
                            } label: {
                                HStack {
                                    Text(folder.name).foregroundStyle(.primary)
                                    Spacer()
                                    if selected.contains(folder.name) { Image(systemName: "checkmark") }
                                }
                                .contentShape(Rectangle())
                            }
                            .accessibilityAddTraits(selected.contains(folder.name) ? .isSelected : [])
                        }
                        Button("新建收藏夹", systemImage: "folder.badge.plus") { showNewFolder = true }
                            .accessibilityIdentifier("createFolderHere")
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(entry.saved ? "编辑收藏" : "编辑备注")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        if changed { showDiscard = true } else { dismiss() }
                    }
                    .confirmationDialog("放弃未保存的修改？", isPresented: $showDiscard, titleVisibility: .visible) {
                        Button("放弃修改", role: .destructive) { dismiss() }
                        Button("继续编辑", role: .cancel) {}
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save)
                        .disabled(!changed || tooLong)
                        .accessibilityIdentifier("saveFavoriteEdits")
                }
            }
            .sheet(isPresented: $showNewFolder) {
                FolderEditorSheet { name in selected.insert(name) }
            }
            .alert("未能保存", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("继续编辑", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
        }
        .interactiveDismissDisabled(changed)
    }

    private func save() {
        let saved = model.changeLibrary("已保存修改") {
            if entry.saved {
                try model.library.updateFavorite(entry.item, note: note, folders: selected)
            } else {
                try model.library.updateNote(entry.item, note: note)
            }
        }
        if saved { dismiss() }
        else { failure = model.toast?.text ?? "请稍后重试" }
    }
}

struct FolderEditorSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    private let folder: LibraryFolder?
    private let onSaved: (String) -> Void
    @State private var name: String
    @State private var summary: String
    @State private var failure: String?
    @State private var showDiscard = false

    init(folder: LibraryFolder? = nil, onSaved: @escaping (String) -> Void) {
        self.folder = folder
        self.onSaved = onSaved
        _name = State(initialValue: folder?.name ?? "")
        _summary = State(initialValue: folder?.summary ?? "")
    }

    private var changed: Bool { name != (folder?.name ?? "") || summary != (folder?.summary ?? "") }
    private var valid: Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.count <= LibraryStore.maxFolderNameLength &&
            summary.count <= LibraryStore.maxFolderSummaryLength
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称", text: $name)
                        .accessibilityIdentifier("folderName")
                    TextField("简介（可选）", text: $summary, axis: .vertical)
                        .lineLimit(2...5)
                        .accessibilityIdentifier("folderSummary")
                } footer: {
                    if let failure {
                        Text(failure).foregroundStyle(.red)
                    } else if !name.isEmpty && !valid {
                        Text("名称需 1 至 \(LibraryStore.maxFolderNameLength) 字，简介最多 \(LibraryStore.maxFolderSummaryLength) 字。")
                            .foregroundStyle(.red)
                    }
                }
            }
            .onChange(of: name) { _, _ in failure = nil }
            .onChange(of: summary) { _, _ in failure = nil }
            .navigationTitle(folder == nil ? "新建收藏夹" : "编辑收藏夹")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        if changed { showDiscard = true } else { dismiss() }
                    }
                    .confirmationDialog("放弃未保存的修改？", isPresented: $showDiscard, titleVisibility: .visible) {
                        Button("放弃修改", role: .destructive) { dismiss() }
                        Button("继续编辑", role: .cancel) {}
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(folder == nil ? "新建" : "保存", action: save)
                        .disabled(!changed || !valid)
                        .accessibilityIdentifier("saveFolder")
                }
            }
        }
        .interactiveDismissDisabled(changed)
        .presentationDetents([.medium, .large])
    }

    private func save() {
        do {
            let savedName: String
            if let folder {
                savedName = try model.library.renameFolder(from: folder.name, to: name, summary: summary)
            } else {
                savedName = try model.library.createFolder(name: name, summary: summary).name
            }
            onSaved(savedName)
            dismiss()
        } catch {
            failure = (error as? LibraryError)?.userMessage ?? "无法保存收藏夹，请稍后重试"
        }
    }
}
