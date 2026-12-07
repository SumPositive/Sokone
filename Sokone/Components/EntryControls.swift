//
//  入力欄と選択ボタン
//  Nenrin のテンキーと Packlin のプルダウンの操作を揃える
//

import SwiftUI

struct NumberField: View {
    let title: String
    @Binding var value: String
    var unit = "円"
    var decimal = false
    var onConfirm: () -> Void = {}
    @State private var showing = false

    var body: some View {
        Button {
            showing = true
        } label: {
            LabeledContent(title) {
                HStack(spacing: 4) {
                    Text(value.isEmpty ? "入力" : value)
                        .monospacedDigit()
                        .foregroundStyle(value.isEmpty ? Color.secondary : Color.accentColor)
                    if !unit.isEmpty { Text(unit).foregroundStyle(.secondary) }
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showing) {
            NumberEntrySheet(title: title, value: value, unit: unit, decimal: decimal) { text in
                value = text
                showing = false
                onConfirm()
            }
            .presentationDragIndicator(.visible)
        }
    }
}

private struct NumberEntrySheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let unit: String
    let decimal: Bool
    let onConfirm: (String) -> Void
    @State private var input: String
    @State private var replace = true

    init(title: String, value: String, unit: String, decimal: Bool, onConfirm: @escaping (String) -> Void) {
        self.title = title
        self.unit = unit
        self.decimal = decimal
        self.onConfirm = onConfirm
        _input = State(initialValue: value)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    HStack {
                        Spacer()
                        Text(input.isEmpty ? "—" : input)
                            .font(.largeTitle.bold().monospacedDigit())
                            .foregroundStyle(replace ? Color.secondary : Color.primary)
                        Text(unit).foregroundStyle(.secondary)
                        Spacer()
                        Button("消去") { input = ""; replace = false }
                    }
                    NumericKeypad(trailingKey: .auxiliary(title: decimal ? "." : "00", disabled: decimal && !replace && input.contains("."))) { key in
                        handle(key)
                    }
                }
                .padding()
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") {
                        onConfirm(input.last == "." ? String(input.dropLast()) : input)
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.fraction(0.65), .large])
    }

    private func handle(_ key: NumericKeypadKey) {
        switch key {
        case .delete:
            replace = false
            if !input.isEmpty { input.removeLast() }
        case .digit(let digit): append(String(digit))
        case .auxiliary(let value): append(value)
        case .toggleSign: break
        }
    }

    private func append(_ value: String) {
        if replace { input = ""; replace = false }
        if value == "." {
            if !input.contains(".") { input += input.isEmpty ? "0." : "." }
        } else if input.filter(\.isNumber).count + value.count <= (decimal ? 12 : 9) {
            if input == "0" { input = "" }
            input += value == "00" && input.isEmpty ? "0" : value
        }
    }
}

struct Dropdown<Option: Hashable>: View {
    let title: String
    @Binding var selection: Option
    let options: [Option]
    let label: (Option) -> String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack { Text(title); Spacer(); menu }
            VStack(alignment: .leading) { Text(title); menu }
        }
    }

    private var menu: some View {
        Menu {
            ForEach(options, id: \.self) { option in
                Button { selection = option } label: {
                    if option == selection {
                        Label(label(option), systemImage: "checkmark")
                    } else {
                        Text(label(option))
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Text(label(selection)).fontWeight(.semibold)
                Image(systemName: "chevron.down").font(.caption.bold())
            }
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(.background, in: Capsule())
            .overlay { Capsule().strokeBorder(Color.accentColor.opacity(0.35)) }
        }
        .accessibilityLabel(title)
        .accessibilityValue(label(selection))
    }
}

struct Chip: View {
    let title: String
    var selected = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline)
                .lineLimit(1)
                .foregroundStyle(selected ? Color(uiColor: .systemBackground) : Color.primary)
                .padding(.horizontal, 13)
                .frame(minHeight: 44)
                .background(selected ? Color.primary : Color.accentColor.opacity(0.09), in: Capsule())
                .overlay { Capsule().strokeBorder(Color.accentColor.opacity(0.35)) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

