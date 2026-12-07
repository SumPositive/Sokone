//
//  商品・店舗のカプセル選択
//  Packlin のタグ欄と同じ配置で検索、追加、編集を扱う
//

import SwiftUI

struct CatalogChoice: Identifiable {
    let id: UUID
    let name: String
    let detail: String
    let archived: Bool

    func label(in choices: [Self]) -> String {
        let shared = choices.contains { $0.id != id && searchKey($0.name) == searchKey(name) }
        return shared && !detail.isEmpty ? "\(name) \(detail)" : name
    }
}

struct CatalogEditRequest: Identifiable {
    let id = UUID()
    var choice: CatalogChoice?
    var name = ""
    var onSave: (UUID) -> Void = { _ in }
}

struct CatalogPicker<Editor: View>: View {
    private enum Destination: Identifiable {
        case add(String)
        case manage

        var id: Int {
            switch self {
            case .add: 0
            case .manage: 1
            }
        }
    }

    let title: String
    let choices: [CatalogChoice]
    var selected: UUID?
    let onSearchFocus: () -> Void
    var onAdded: ((UUID) -> Void)?
    let onSelect: (UUID) -> Void
    let editor: (CatalogEditRequest) -> Editor

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searchFocused: Bool
    @ScaledMetric(relativeTo: .subheadline) private var capsuleHeight: CGFloat = 32
    @State private var search = ""
    @State private var showHelp = false
    @State private var destination: Destination?
    @State private var addedID: UUID?

    init(title: String, choices: [CatalogChoice], selected: UUID? = nil,
         onSearchFocus: @escaping () -> Void = {}, onAdded: ((UUID) -> Void)? = nil,
         onSelect: @escaping (UUID) -> Void, @ViewBuilder editor: @escaping (CatalogEditRequest) -> Editor) {
        self.title = title
        self.choices = choices
        self.selected = selected
        self.onSearchFocus = onSearchFocus
        self.onAdded = onAdded
        self.onSelect = onSelect
        self.editor = editor
    }

    private var available: [CatalogChoice] { choices.filter { !$0.archived || $0.id == selected } }
    private var keyword: String { searchKey(search) }
    private var canAdd: Bool { !keyword.isEmpty && !available.contains { searchKey($0.name) == keyword } }

    var body: some View {
        let available = available
        let visible = available.filter { choice in
            keyword.isEmpty || searchKey(choice.name).contains(keyword) || searchKey(choice.detail).contains(keyword)
        }
        Section {
            VStack(alignment: .leading, spacing: 4) {
                heading
                VStack(alignment: .leading, spacing: 10) {
                    searchBar
                    candidates(visible, in: available)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 14))
            }
            .id(title)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
        .alert("\(title)の選び方", isPresented: $showHelp) {
            Button("閉じる", role: .cancel) {}
        } message: {
            Text("検索欄に入力すると候補が絞られます。一致する名前がなければ「追加」を押します。登録した情報は「編集」から変更できます")
        }
        .sheet(item: $destination, onDismiss: finishAdding) { screen in
            switch screen {
            case .add(let name):
                editor(CatalogEditRequest(name: name, onSave: { addedID = $0 }))
            case .manage:
                CatalogManagement(title: title, choices: choices, editor: editor)
            }
        }
        .task(id: searchFocused) {
            guard searchFocused else { return }
            // キーボードの表示に合わせて検索欄と候補を画面内に収める
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            if searchFocused {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.23)) { onSearchFocus() }
            }
        }
    }

    private var heading: some View {
        HStack(spacing: 7) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            Button {
                showHelp = true
            } label: {
                Image(systemName: "questionmark.circle").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title)の選び方")
            Spacer()
            Button {
                searchFocused = false
                destination = .manage
            } label: {
                Label("編集", systemImage: "square.and.pencil").font(.footnote)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("\(title)を編集")
        }
        .frame(minHeight: 34)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("探して無ければ追加", text: $search)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                .focused($searchFocused)
                .onSubmit { searchFocused = false }
                .accessibilityLabel("\(title)を探して無ければ追加")
            if canAdd {
                Button {
                    searchFocused = false
                    destination = .add(clean(search))
                } label: {
                    Label("追加", systemImage: "plus.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .fixedSize()
                }
                .buttonStyle(.borderless)
            }
            if !search.isEmpty {
                Button { search = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("検索を消去")
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private func candidates(_ visible: [CatalogChoice], in available: [CatalogChoice]) -> some View {
        Group {
            if visible.isEmpty {
                if !canAdd {
                    Text("名前を入力すると\(title)を追加できます")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                AZFlowLayout(spacing: 8, rowSpacing: 8, alignment: .leading, packToFill: true) {
                    ForEach(visible) { choice in
                        CatalogCapsule(title: choice.label(in: available), selected: choice.id == selected) {
                            searchFocused = false
                            onSelect(choice.id)
                        }
                    }
                }
            }
        }
        // 絞り込みで候補が減っても、入力中は2行分の高さを確保する
        .frame(maxWidth: .infinity, minHeight: searchFocused ? 2 * max(44, capsuleHeight) + 8 : nil, alignment: .topLeading)
    }

    private func finishAdding() {
        guard let addedID else { return }
        self.addedID = nil
        search = ""
        (onAdded ?? onSelect)(addedID)
    }
}

private struct CatalogCapsule: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    private var lavender: Color {
        colorScheme == .dark ? Color(red: 0.72, green: 0.62, blue: 1) : Color(red: 0.56, green: 0.46, blue: 0.86)
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline)
                .lineLimit(1)
                .foregroundStyle(selected ? (colorScheme == .dark ? Color.black : .white) : Color.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(selected ? lavender : Color(uiColor: .systemBackground), in: Capsule())
                .overlay { Capsule().strokeBorder(lavender.opacity(selected ? 0.85 : 0.42), lineWidth: selected ? 1.5 : 1) }
                // 文字の幅は変えず、描画の外側までタップできるようにする
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct CatalogManagement<Editor: View>: View {
    let title: String
    let choices: [CatalogChoice]
    let editor: (CatalogEditRequest) -> Editor
    @Environment(\.dismiss) private var dismiss
    @State private var request: CatalogEditRequest?

    var body: some View {
        NavigationStack {
            List {
                if choices.isEmpty {
                    Text("登録済みの\(title)がありません").foregroundStyle(.secondary)
                }
                ForEach(choices) { choice in
                    Button {
                        request = CatalogEditRequest(choice: choice)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(choice.name).foregroundStyle(.primary)
                                if !choice.detail.isEmpty { Text(choice.detail).font(.footnote).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            if choice.archived { Image(systemName: "archivebox").accessibilityLabel("アーカイブ済み") }
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle("\(title)の編集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("追加", systemImage: "plus") { request = CatalogEditRequest() }
                }
            }
            .sheet(item: $request) { editor($0) }
        }
    }
}
