import SwiftUI

/// The tick beside the duration fields: with it on, sessions start and end
/// by themselves with the coding agents and downloads (`AgentAutopilot`),
/// and no time has to be typed.
struct AutoPill: View {
    let isOn: Bool
    let toggle: () -> Void

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 7, style: .continuous) }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: isOn ? "checkmark.square.fill" : "square")
                .font(.system(size: 12, weight: .semibold))
            Text("Auto")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
        }
        .foregroundStyle(Color.primary.opacity(isOn ? 1 : 0.55))
        .padding(.horizontal, 8)
        .frame(height: 19)
        .background(shape.fill(Color.primary.opacity(isOn ? 0.28 : 0.12)))
        .overlay { shape.strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5) }
        .fixedSize()
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
        .help(Self.help(isOn))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Automatic mode")
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, toggle)
    }

    static func help(_ isOn: Bool) -> String {
        isOn
            ? "Auto is on: the Mac stays awake while an agent works or a file downloads. Click to turn it off."
            : "Auto is off: only a time you type keeps the Mac awake. Click to turn it on."
    }
}
