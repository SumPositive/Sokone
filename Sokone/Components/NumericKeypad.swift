// Packlinと同じ操作感のテンキー部品を提供する

import SwiftUI

enum NumericKeypadKey: Hashable {
    case digit(Int)
    case delete
    case next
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
    /// 次の入力欄へ進む
    case next(disabled: Bool)
}

/// 3×3 + 最終行のテンキー。最終行は用途に応じて差し替える
struct NumericKeypad: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private let explicitCompact: Bool?
    /// 指定時は最終行の中央に補助キーを置き、0を左端に移す
    private let centerAuxiliary: (title: String, disabled: Bool)?
    /// 最終行の右端に置くキー（nilなら空ける）
    let trailingKey: NumericKeypadTrailingKey?
    private let onClear: (() -> Void)?
    private let maximumKeyHeight: CGFloat?
    private let keySpacing: CGFloat?
    let onKey: (NumericKeypadKey) -> Void

    init(
        compact: Bool? = nil,
        centerAuxiliary: (title: String, disabled: Bool)? = nil,
        trailingKey: NumericKeypadTrailingKey? = nil,
        onClear: (() -> Void)? = nil,
        maximumKeyHeight: CGFloat? = nil,
        keySpacing: CGFloat? = nil,
        onKey: @escaping (NumericKeypadKey) -> Void
    ) {
        self.explicitCompact = compact
        self.centerAuxiliary = centerAuxiliary
        self.trailingKey = trailingKey
        self.onClear = onClear
        self.maximumKeyHeight = maximumKeyHeight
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

    /// 低い画面ではキー1つあたりの高さをさらに削って4段を収める。
    /// 文字サイズ設定には引き続き追従させたいので、上限だけを与える
    private var keyHeightLimit: CGFloat? {
        // シートの実寸から上限が渡された場合は、その高さを優先する
        if let maximumKeyHeight { return maximumKeyHeight }
        return Self.isShortScreen ? 44 : nil
    }

    /// 実際に使うキーの高さ
    private var keyHeight: CGFloat {
        let base = compact ? scaledCompactHeight : scaledHeight
        guard let limit = keyHeightLimit else { return base }
        return min(base, limit)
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
                    KeypadAuxiliarySymbolButton(systemImage: "minus.circle", compact: compact, heightLimit: keyHeightLimit, action: onClear)
                        .accessibilityLabel("消去")
                    Color.clear
                        .frame(maxWidth: .infinity)
                        .frame(height: 0)
                        .accessibilityHidden(true)
                    KeypadDeleteButton(compact: compact, heightLimit: keyHeightLimit) { onKey(.delete) }
                        .accessibilityLabel("1桁削除")
                }
            }
            ForEach(rows, id: \.self) { row in
                HStack(spacing: spacing) {
                    ForEach(row, id: \.self) { digit in
                        KeypadDigitButton(label: "\(digit)", compact: compact, heightLimit: keyHeightLimit) { onKey(.digit(digit)) }
                    }
                }
            }

            // 価格シートでは左から0、補助キー、「次へ」の順に並べる
            HStack(spacing: spacing) {
                if centerAuxiliary == nil {
                    KeypadDeleteButton(compact: compact, heightLimit: keyHeightLimit) { onKey(.delete) }
                }

                KeypadDigitButton(label: "0", compact: compact, heightLimit: keyHeightLimit) { onKey(.digit(0)) }

                if let centerAuxiliary {
                    KeypadAuxiliaryButton(label: centerAuxiliary.title, compact: compact, heightLimit: keyHeightLimit) {
                        onKey(.auxiliary(centerAuxiliary.title))
                    }
                    .disabled(centerAuxiliary.disabled)
                }

                switch trailingKey {
                case .auxiliary(let title, let disabled):
                    KeypadAuxiliaryButton(label: title, compact: compact, heightLimit: keyHeightLimit) {
                        onKey(.auxiliary(title))
                    }
                    .disabled(disabled)
                case .sign:
                    KeypadAuxiliarySymbolButton(systemImage: "plus.forwardslash.minus", compact: compact, heightLimit: keyHeightLimit) {
                        onKey(.toggleSign)
                    }
                    .accessibilityLabel("符号を反転")
                case .next(let disabled):
                    KeypadAuxiliaryButton(label: "次へ", compact: compact, heightLimit: keyHeightLimit) { onKey(.next) }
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

    // 高さが限られるキーでも、文字を収めて押せる範囲を揃える
    func keypadFrame(minHeight: CGFloat, heightLimit: CGFloat?) -> some View {
        lineLimit(1)
            .minimumScaleFactor(0.65)
            .frame(maxWidth: .infinity, minHeight: min(minHeight, heightLimit ?? minHeight), maxHeight: heightLimit)
    }
}

private struct KeypadDigitButton: View {
    let label: String
    let compact: Bool
    let heightLimit: CGFloat?
    let action: () -> Void

    @ScaledMetric(relativeTo: .title) private var scaledHeight: CGFloat = 56
    @ScaledMetric(relativeTo: .title2) private var scaledCompactHeight: CGFloat = 52

    private var minHeight: CGFloat { compact ? scaledCompactHeight : scaledHeight }
    private var font: Font { compact ? .title2.weight(.medium) : .title.weight(.medium) }

    var body: some View {
        Text(label)
            .font(font)
            .monospacedDigit()
            .keypadFrame(minHeight: minHeight, heightLimit: heightLimit)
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
    let heightLimit: CGFloat?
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
            .keypadFrame(minHeight: minHeight, heightLimit: heightLimit)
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
    let heightLimit: CGFloat?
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
            .keypadFrame(minHeight: minHeight, heightLimit: heightLimit)
            .background(Color(.quaternarySystemFill))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .keypadPress(action: action)
            .accessibilityAddTraits(.isButton)
    }
}

private struct KeypadDeleteButton: View {
    let compact: Bool
    let heightLimit: CGFloat?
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
            .keypadFrame(minHeight: minHeight, heightLimit: heightLimit)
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
