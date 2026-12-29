import SwiftUI

extension EnvironmentValues {
    /// ガラスは画像への書き出しに写らないので、テストでは無効にする。
    @Entry var usesLiquidGlass = true
}

/// ウインドウ標準の影は角丸のガラスに合わず四隅に枠が出るため、影は SwiftUI 側で描く。
/// この値は、影が切れないようウインドウの周囲に設ける透明な余白。
let shadowMargin: CGFloat = 40

/// ウインドウの背景。macOS 26 以降は Liquid Glass、それより前はすりガラスで表示する。
struct GlassBackground<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.usesLiquidGlass) private var usesLiquidGlass

    /// 背景に加える黒の濃さ。ライトモードでは文字が読みにくくならないよう控えめにする。
    private var dimming: Double { colorScheme == .dark ? 0.25 : 0.06 }
    /// ガラスは背後の明るさを通しやすいので、すりガラスより濃くする。
    private var glassDimming: Double { colorScheme == .dark ? 0.45 : 0.08 }

    func body(content: Content) -> some View {
        if #available(macOS 26, *), usesLiquidGlass {
            // 縁の光や屈折はガラス自体が描くので、枠線は重ねない
            // glassEffect の tint は非アクティブなウインドウで効かないため、黒は別の層として重ねる
            content
                .background(.black.opacity(glassDimming))
                .clipShape(shape)
                .background {
                    Color.clear.glassEffect(.regular, in: shape)
                        .shadow(color: .black.opacity(0.3), radius: 16, y: 8)
                }
        } else {
            content
                .background(.black.opacity(dimming))
                .background(.regularMaterial)
                .clipShape(shape)
                .overlay { shape.strokeBorder(.primary.opacity(0.12)) }
                .shadow(color: .black.opacity(0.3), radius: 16, y: 8)
        }
    }
}
