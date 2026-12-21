import SwiftUI

/// Liquid Glass 适配：iOS 26 起使用系统玻璃材质，更早的系统退回原来的毛玻璃 / bordered 样式。
extension View {
    /// 非按钮的悬浮元素（看图时的提示条、iOS 26 之前的自绘 Tab 栏）的玻璃底。
    @ViewBuilder
    func glassSurface(in shape: some Shape, interactive: Bool = true) -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            background(.regularMaterial, in: shape)
                .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
        }
    }

    /// 系统按钮样式：iOS 26 为 `.glass` / `.glassProminent`，之前为 `.bordered` / `.borderedProminent`。
    @ViewBuilder
    func glassButton(prominent: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            if prominent { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
        } else {
            if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
        }
    }
}
