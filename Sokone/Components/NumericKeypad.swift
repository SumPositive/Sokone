// Packlinと同じ操作感のテンキー部品を提供する

import SwiftUI

enum NumericKeypadKey: Hashable {
    case digit(Int)
    case delete
    /// 桁移動などの補助キー
    case auxiliary(String)
    /// 符号の反転
    case toggleSign
}

/// 最終行の右端に置くキー
enum NumericKeypadTrailingKey {
    /// 桁移動などの補助キー
    case auxiliary(title: String, disabled: Bool)
    /// 符号の反転
    case sign
    // どの入力欄からも価格シートを閉じられるようにする
    case done(disabled: Bool, action: () -> Void)
}

/// 3×3 + 最終行のテンキー。最終行は用途に応じて差し替える
struct NumericKeypad: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private let explicitCompact: Bool?
    // 価格入力では小数点と00のキーを表示し、小数点は入力先に応じて有効にする
    private let decimalKeyEnabled: Bool?
    /// 最終行の右端に置くキー（nilなら空ける）
    let trailingKey: NumericKeypadTrailingKey?
    private let onClear: (() -> Void)?
    private let fixedKeyHeight: CGFloat?
    private let keySpacing: CGFloat?
    let onKey: (NumericKeypadKey) -> Void

    init(
        compact: Bool? = nil,
        decimalKeyEnabled: Bool? = nil,
        trailingKey: NumericKeypadTrailingKey? = nil,
        onClear: (() -> Void)? = nil,
        fixedKeyHeight: CGFloat? = nil,
        keySpacing: CGFloat? = nil,
        onKey: @escaping (NumericKeypadKey) -> Void
    ) {
        self.explicitCompact = compact
        self.decimalKeyEnabled = decimalKeyEnabled
        self.trailingKey = trailingKey
        self.onClear = onClear
        self.fixedKeyHeight = fixedKeyHeight
        self.keySpacing = keySpacing
        self.onKey = onKey
    }

    private let rows = [[7, 8, 9], [4, 5, 6], [1, 2, 3]]

    /// 特大などのアクセシビリティサイズ、または画面が低い端末では
    /// キーが画面に収まるよう詰めて配置する。
    /// iPhone SE のような 4.7 インチ級ではシートに全段が入りきらない
    private var compact: Bool {
        explicitCompact ?? (dynamicTypeSize.isAccessibilitySize || Self.isShortScreen)
    }

    /// キーの文字と間隔を調整するための小画面の判定
    private static var isShortScreen: Bool {
        UIScreen.main.bounds.height <= 700
    }

    // 価格シートから共通の行高が渡されたら、全キーを入力セルと同じ高さにする
    private var assignedKeyHeight: CGFloat? {
        fixedKeyHeight ?? (Self.isShortScreen ? 44 : nil)
    }

    private var keyHeight: CGFloat {
        assignedKeyHeight ?? (compact ? scaledCompactHeight : scaledHeight)
    }

    @ScaledMetric(relativeTo: .title) private var scaledHeight: CGFloat = 56
    @ScaledMetric(relativeTo: .title2) private var scaledCompactHeight: CGFloat = 52

    private var spacing: CGFloat {
        if let keySpacing { return keySpacing }
        if Self.isShortScreen { return 6 }
        return compact ? 8 : 10
    }

    var body: some View {
        VStack(spacing: spacing) {
            // 価格入力の編集キーを数字と同じ列に揃える
            if let onClear {
                HStack(spacing: spacing) {
                    KeypadAuxiliaryButton(label: "C", compact: compact, height: assignedKeyHeight, action: onClear)
                        .accessibilityLabel("消去")
                    if let decimalKeyEnabled {
                        KeypadDigitButton(label: ".", compact: compact, height: assignedKeyHeight) { onKey(.auxiliary(".")) }
                            .disabled(!decimalKeyEnabled)
                            .accessibilityLabel("小数点")
                    } else {
                        Color.clear
                            .frame(maxWidth: .infinity)
                            .frame(height: 0)
                            .accessibilityHidden(true)
                    }
                    KeypadDeleteButton(compact: compact, height: assignedKeyHeight) { onKey(.delete) }
                        .accessibilityLabel("1桁削除")
                }
            }
            ForEach(rows, id: \.self) { row in
                HStack(spacing: spacing) {
                    ForEach(row, id: \.self) { digit in
                        KeypadDigitButton(label: "\(digit)", compact: compact, height: assignedKeyHeight) { onKey(.digit(digit)) }
                    }
                }
            }

            // 価格シートでは左から0、補助キー、「完了」の順に並べる
            HStack(spacing: spacing) {
                if decimalKeyEnabled == nil {
                    KeypadDeleteButton(compact: compact, height: assignedKeyHeight) { onKey(.delete) }
                }

                KeypadDigitButton(label: "0", compact: compact, height: assignedKeyHeight) { onKey(.digit(0)) }

                if decimalKeyEnabled != nil {
                    KeypadDigitButton(label: "00", compact: compact, height: assignedKeyHeight) { onKey(.auxiliary("00")) }
                }

                switch trailingKey {
                case .auxiliary(let title, let disabled):
                    KeypadAuxiliaryButton(label: title, compact: compact, height: assignedKeyHeight) {
                        onKey(.auxiliary(title))
                    }
                    .disabled(disabled)
                case .sign:
                    KeypadAuxiliarySymbolButton(systemImage: "plus.forwardslash.minus", compact: compact, height: assignedKeyHeight) {
                        onKey(.toggleSign)
                    }
                    .accessibilityLabel("符号を反転")
                case .done(let disabled, let action):
                    // 確定だけは指を離したときに実行し、押し間違いを取り消せるようにする
                    Button(action: action) {
                        Text("完了")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .keypadFrame(minHeight: keyHeight, height: assignedKeyHeight)
                            // 記録追加と同じ青で確定操作を示す
                            .background(SokonePalette.actionBlue,
                                        in: RoundedRectangle(cornerRadius: 12))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .opacity(disabled ? 0.45 : 1)
                    .disabled(disabled)
                case nil:
                    Color.clear
                        .frame(maxWidth: .infinity, minHeight: keyHeight)
                }
            }
        }
        // 囲っているScrollViewのタッチ保留を解除して反応を即時にする
        .disablesScrollTouchDelay()
    }
}

/// 指が僅かに動いてもキャンセルされないよう、タップダウンで即発火する。
/// SwiftUIのButtonは押下後のわずかなドラッグで取りこぼすため、
/// ScrollView内でも確実に反応するよう自前のジェスチャーで処理する
private struct KeypadPressBehavior: ViewModifier {
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @State private var isPressed = false

    func body(content: Content) -> some View {
        content
            .opacity(isPressed ? 0.55 : 1)
            // 背景を含む矩形全体をタップ判定にする
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard isEnabled, !isPressed else { return }
                        isPressed = true
                        action()
                    }
                    .onEnded { _ in
                        isPressed = false
                    },
                // ScrollViewのスクロールより先にキー入力を受け取る
                including: .gesture
            )
            // VoiceOverのアクティベートでも同じ入力を実行する
            .accessibilityAction {
                guard isEnabled else { return }
                action()
            }
        // 押下の表示はアニメーションさせない。
        // 速く連打するとフェードが追いつかず、押せた手応えが分かりにくくなる
    }
}

private extension View {
    func keypadPress(action: @escaping () -> Void) -> some View {
        modifier(KeypadPressBehavior(action: action))
    }

    // 高さの指定がある場合はキーのタップ範囲も同じ高さにする
    func keypadFrame(minHeight: CGFloat, height: CGFloat?) -> some View {
        lineLimit(1)
            .minimumScaleFactor(0.65)
            .frame(maxWidth: .infinity, minHeight: height ?? minHeight, maxHeight: height)
    }
}

private struct KeypadDigitButton: View {
    let label: String
    let compact: Bool
    let height: CGFloat?
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @ScaledMetric(relativeTo: .title) private var scaledHeight: CGFloat = 56
    @ScaledMetric(relativeTo: .title2) private var scaledCompactHeight: CGFloat = 52

    private var minHeight: CGFloat { compact ? scaledCompactHeight : scaledHeight }
    // キーの高さに収まる範囲で数字を大きく表示する
    private var font: Font { compact ? .title.weight(.medium) : .largeTitle.weight(.medium) }

    var body: some View {
        Text(label)
            .font(font)
            .monospacedDigit()
            .foregroundStyle(isEnabled ? Color.primary : Color(uiColor: .tertiaryLabel))
            .keypadFrame(minHeight: minHeight, height: height)
            .background(Color(.tertiarySystemFill))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .keypadPress(action: action)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(label)
    }
}

private struct KeypadAuxiliaryButton: View {
    let label: String
    let compact: Bool
    let height: CGFloat?
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    @ScaledMetric(relativeTo: .title2) private var scaledHeight: CGFloat = 56
    @ScaledMetric(relativeTo: .title3) private var scaledCompactHeight: CGFloat = 52

    private var minHeight: CGFloat { compact ? scaledCompactHeight : scaledHeight }
    private var font: Font { compact ? .title3.weight(.medium) : .title2.weight(.medium) }

    var body: some View {
        Text(label)
            .font(font)
            .foregroundStyle(isEnabled ? Color.accentColor : Color(.tertiaryLabel))
            .keypadFrame(minHeight: minHeight, height: height)
            .background(Color(.quaternarySystemFill))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .keypadPress(action: action)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(label)
    }
}

/// 補助キーのSF Symbol版。文字版と見た目を揃える
private struct KeypadAuxiliarySymbolButton: View {
    let systemImage: String
    let compact: Bool
    let height: CGFloat?
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    @ScaledMetric(relativeTo: .title2) private var scaledHeight: CGFloat = 56
    @ScaledMetric(relativeTo: .title3) private var scaledCompactHeight: CGFloat = 52

    private var minHeight: CGFloat { compact ? scaledCompactHeight : scaledHeight }
    private var font: Font { compact ? .title3.weight(.medium) : .title2.weight(.medium) }

    var body: some View {
        Image(systemName: systemImage)
            .font(font)
            .foregroundStyle(isEnabled ? Color.accentColor : Color(.tertiaryLabel))
            .keypadFrame(minHeight: minHeight, height: height)
            .background(Color(.quaternarySystemFill))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .keypadPress(action: action)
            .accessibilityAddTraits(.isButton)
    }
}

private struct KeypadDeleteButton: View {
    let compact: Bool
    let height: CGFloat?
    let action: () -> Void

    @ScaledMetric(relativeTo: .title2) private var scaledHeight: CGFloat = 56
    @ScaledMetric(relativeTo: .title3) private var scaledCompactHeight: CGFloat = 52

    private var minHeight: CGFloat { compact ? scaledCompactHeight : scaledHeight }
    private var font: Font { compact ? .title3 : .title2 }

    var body: some View {
        Image(systemName: "delete.left")
            .font(font)
            // 数字と役割が違うことを示すため、補助キーと同じアクセント色にする
            .foregroundStyle(Color.accentColor)
            .keypadFrame(minHeight: minHeight, height: height)
            .background(Color(.quaternarySystemFill))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .keypadPress(action: action)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("削除")
    }
}

// MARK: - スクロールの遅延解除

/// ScrollViewは指が触れてからスクロールか判定するまでタッチを保留するため、
/// テンキーの反応が鈍り、僅かに指が動くと取りこぼしたように感じる。
/// この保留を無効化して押下を即座に届ける
private struct DisableScrollTouchDelay: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        DispatchQueue.main.async {
            var parent = view.superview
            while let current = parent {
                if let scrollView = current as? UIScrollView {
                    scrollView.delaysContentTouches = false
                    scrollView.canCancelContentTouches = true
                    break
                }
                parent = current.superview
            }
        }
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

extension View {
    /// テンキーなど即応性が要る操作を含むスクロール領域で、タッチの保留を解除する
    func disablesScrollTouchDelay() -> some View {
        background(DisableScrollTouchDelay().frame(width: 0, height: 0))
    }
}
