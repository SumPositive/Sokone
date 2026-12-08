//
//  入力欄とヘルプ
//  Nenrin のテンキーと Packlin のプルダウン・ヘルプシートの操作を揃える
//

import SwiftUI

struct NumberField: View {
    let title: String
    @Binding var value: String
    var unit = "円"
    var decimal = false
    var minimum: Decimal = 0
    var maximum: Decimal? = nil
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
            NumberEntrySheet(title: title, value: value, unit: unit, decimal: decimal, minimum: minimum, maximum: maximum) { text in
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
    let minimum: Decimal
    let maximum: Decimal?
    let onConfirm: (String) -> Void
    @State private var input: String
    @State private var replace = true

    init(title: String, value: String, unit: String, decimal: Bool, minimum: Decimal, maximum: Decimal?,
         onConfirm: @escaping (String) -> Void) {
        self.title = title
        self.unit = unit
        self.decimal = decimal
        self.minimum = minimum
        self.maximum = maximum
        self.onConfirm = onConfirm
        _input = State(initialValue: value)
    }

    private var canConfirm: Bool {
        // 空欄は消去として扱い、数値を確定するときだけ下限も確認する
        guard !input.isEmpty, let maximum else { return true }
        return PriceEntryLimits.allowsInput(input, minimum: minimum, maximum: maximum, decimal: decimal)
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
                    if !canConfirm, let maximum {
                        Text("\(minimum.formatted())〜\(maximum.formatted())\(unit)で入力してください")
                            .font(.caption)
                            .foregroundStyle(.red)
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
                    .disabled(!canConfirm)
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
        case .next, .toggleSign: break
        }
    }

    private func append(_ value: String) {
        let base = replace || (input == "0" && value != ".") ? "" : input
        let next: String
        if value == "." {
            guard decimal, !base.contains(".") else { return }
            next = base.isEmpty ? "0." : base + "."
        } else {
            next = base.isEmpty && value == "00" ? "0" : base + value
        }
        // 上限を指定した価格関連の欄は、1キーごとに入力値を確認する
        if let maximum {
            guard PriceEntryLimits.allowsInput(next, maximum: maximum, decimal: decimal) else { return }
        } else {
            guard next.filter(\.isNumber).count <= (decimal ? 12 : 9) else { return }
        }
        replace = false
        input = next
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

struct HelpTextSheet: View {
    let text: LocalizedStringKey
    @Environment(\.dismiss) private var dismiss
    @State private var contentHeight: CGFloat = 0
    @State private var selectedDetent = PresentationDetent.medium

    private var fittedDetent: PresentationDetent {
        guard 0 < contentHeight else { return .medium }
        let screenHeight = UIScreen.main.bounds.height
        return .height(min(contentHeight, screenHeight * 0.9))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.down")
                        .imageScale(.large)
                        .symbolRenderingMode(.hierarchical)
                        .frame(width: 44, height: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .padding(.vertical, -8)
                .accessibilityLabel("閉じる")

                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
            .padding(.top, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            // 外枠を除いた説明の高さを測り、Packlin と同じように短いシートで開く
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                guard 0 < height else { return }
                contentHeight = height + 24
                if selectedDetent != .large { selectedDetent = fittedDetent }
            }
        }
        .presentationDetents([fittedDetent, .large], selection: $selectedDetent)
        .presentationBackground(Color(uiColor: .systemBackground))
    }
}

