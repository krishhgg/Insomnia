import SwiftUI

/// One of the Days / Hours / Minutes fields in the menu bar. Flat rounded
/// rectangle tinted with the label colour (so it reads on a light or a dark
/// menu bar), numeric placeholder, persistent unit, a crisp ring when focused, snappy
/// bounce on focus and on a rejected key.
///
/// Each pill reserves two monospaced digits beside its unit. Typing never
/// changes the layout, which is what keeps the status item's width still.
///
/// Nothing here blurs or uses a material: every frame of this view is
/// composited inside the menu bar, so the cheap drawing is the point.
struct PillView: View {
    let field: DurationInput.Field
    let text: String?
    let focused: Bool
    let valid: Bool
    let glowVisible: Bool
    let focusBounce: Int
    let rejectBounce: Int
    let reduceMotion: Bool
    let onTap: () -> Void

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 7, style: .continuous) }
    private var isPlaceholder: Bool { text == nil }
    /// The ring only appears once the pills have landed.
    private var ringVisible: Bool { focused && glowVisible }

    var body: some View {
        HStack(spacing: 3) {
            ZStack {
                Text("00").hidden()
                Text(text ?? "00")
                    .foregroundStyle(isPlaceholder ? Color.primary.opacity(0.45) : Color.primary)
                    .contentTransition(.numericText())
                    .animation(Motion.base(reduceMotion: reduceMotion), value: text)
            }
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .monospacedDigit()
            Text(field.unit)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(Color.primary.opacity(0.65))
        }
        .padding(.horizontal, 10)
        .frame(minWidth: 28)
        .frame(height: 19)
        .background(shape.fill(Color.primary.opacity(0.12)))
        .overlay {
            shape.strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5)
        }
        .overlay {
            shape
                .strokeBorder(Color.primary.opacity(ringVisible ? 0.75 : 0), lineWidth: 1.5)
                .animation(Motion.base(reduceMotion: reduceMotion), value: ringVisible)
        }
        .overlay {
            shape.strokeBorder(Color.red.opacity(valid ? 0 : 0.8), lineWidth: 1)
        }
        .contentShape(Rectangle())
        .help(field.help)
        .onTapGesture(perform: onTap)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(field.placeholder)
        .accessibilityValue(text ?? "Empty")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onTap() }
        .phaseAnimator([CGFloat(1), Motion.bounceScale(reduceMotion: reduceMotion), 1], trigger: focused ? focusBounce : 0) { content, scale in
            content.scaleEffect(scale)
        } animation: { _ in
            Motion.snappy(reduceMotion: reduceMotion)
        }
        .phaseAnimator([CGFloat(0), reduceMotion ? 0 : -3, reduceMotion ? 0 : 3, 0], trigger: focused ? rejectBounce : 0) { content, dx in
            content.offset(x: dx)
        } animation: { _ in
            Motion.snappy(reduceMotion: reduceMotion)
        }
    }
}
