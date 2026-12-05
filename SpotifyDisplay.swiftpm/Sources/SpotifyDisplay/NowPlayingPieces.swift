import SwiftUI

// Small pieces of the Figma "Now" screen used by `NowPlayingScreen` (NowPlayingView.swift).

/// "Looking for your box" strip at the top while the box is not connected (Figma "Now · not connected").
struct LookingBanner: View {
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
                .tint(theme.ink)
            VStack(alignment: .leading, spacing: 2) {
                Text("Looking for your box")
                    .themeText(.row)
                    .foregroundStyle(theme.ink)
                Text("Keep it close and switched on")
                    .themeText(.footnote)
                    .foregroundStyle(theme.inkSoft)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.artSurface))
        .accessibilityElement(children: .combine)
    }
}

/// The mono status line under the box: a small coloured square (status colour), the text, an optional
/// figure on the right.
struct NowStatusLine: View {
    let text: String
    let color: Color
    let trailing: String?
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 8) {
            Rectangle()
                .fill(color)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(text.uppercased())
                .themeText(.mono)
                .foregroundStyle(theme.inkSoft)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            if let trailing {
                Text(trailing.uppercased())
                    .themeText(.mono)
                    .foregroundStyle(theme.inkFaint)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A square chip: "✦ Pixel dissolve ›".
struct NowChip: View {
    let symbol: String
    let text: String
    let hint: String
    let action: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                Text(text)
                    .themeText(.row)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(theme.inkFaint)
            }
            .foregroundStyle(theme.ink)
            .padding(.horizontal, 10)
            .frame(minHeight: 36)
            .overlay(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).stroke(theme.rule, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(ThemedPressStyle())
        .accessibilityHint(hint)
    }
}

/// The small brightness control the "☼ 70%" chip opens.
struct BrightnessSheet: View {
    @ObservedObject var bleManager: BLEManager
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var value: Double = 200

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Brightness")
                    .themeText(.sheetTitle)
                    .foregroundStyle(theme.ink)
                Spacer()
                Text("\(Int((value / 255 * 100).rounded()))%")
                    .themeText(.rowValue)
                    .foregroundStyle(theme.inkSoft)
                    .monospacedDigit()
            }
            HStack(spacing: 12) {
                Image(systemName: "sun.min")
                    .foregroundStyle(theme.inkFaint)
                Slider(value: $value, in: 10...255, step: 1)
                    .tint(theme.sliderTint)
                    .accessibilityLabel("Brightness")
                    .accessibilityValue("\(Int((value / 255 * 100).rounded())) percent")
                Image(systemName: "sun.max")
                    .foregroundStyle(theme.inkFaint)
            }
            Button { dismiss() } label: {
                Text("Done")
                    .themeText(.button)
                    .foregroundStyle(theme.onPrimary)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(RoundedRectangle(cornerRadius: theme.buttonCornerRadius).fill(theme.primaryFill))
            }
            .buttonStyle(ThemedPressStyle())
        }
        .padding(.horizontal, theme.margin)
        .padding(.top, 24)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(theme.background.ignoresSafeArea())
        .onAppear { value = max(10, Double(bleManager.brightness)) }
        .onChange(of: value) { newValue in
            bleManager.setBrightness(UInt8(min(255, max(0, newValue))))
        }
    }
}

/// Nothing playing: a dashed empty square where the box would be, with two quiet lines in it.
struct EmptyCover: View {
    let side: CGFloat
    let title: String
    let subtitle: String
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 6) {
            Text(title)
                .themeText(.row)
                .foregroundStyle(theme.ink)
            Text(subtitle)
                .themeText(.footnote)
                .foregroundStyle(theme.inkSoft)
                .multilineTextAlignment(.center)
        }
        .padding(16)
        .frame(width: side, height: side)
        .overlay(
            RoundedRectangle(cornerRadius: theme.artCornerRadius)
                .strokeBorder(theme.rule, style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
        )
        .accessibilityElement(children: .combine)
    }
}
