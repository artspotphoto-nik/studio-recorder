// Studio Recorder. Created by Nikolas Smirnov.
// Copyright © 2026 Nikolas Smirnov.
// License: GNU GPL version 3 (LICENSE), with additional terms under section 7 (NOTICE.md). No warranty.

import SwiftUI

/// The dark look: near-black indigo, thin light edges, and the chameleon's colours as light.
enum Ink {
    static let back = Color(red: 0.043, green: 0.039, blue: 0.086)
    static let card = Color(red: 0.086, green: 0.080, blue: 0.150)
    static let raised = Color(red: 0.140, green: 0.130, blue: 0.230)
    static let edge = Color.white.opacity(0.09)
    static let soft = Color(red: 0.66, green: 0.65, blue: 0.78)
    static let mint = Color(red: 0.16, green: 0.86, blue: 0.68)
    static let mintBack = Color(red: 0.09, green: 0.25, blue: 0.26)
    static let mintText = Color(red: 0.73, green: 1, blue: 0.91)
    static let picture = Color(red: 0.15, green: 0.137, blue: 0.29)
    static let screen = Color(red: 0.30, green: 0.28, blue: 0.54)
    static let screenLight = Color(red: 0.53, green: 0.49, blue: 0.86)
    static let violet = Color(red: 0.55, green: 0.46, blue: 1)
    static let coral = Color(red: 1, green: 0.27, blue: 0.38)
    static let glow = LinearGradient(colors: [mint, Color(red: 0.20, green: 0.66, blue: 0.95), violet], startPoint: .leading, endPoint: .trailing)
    static let record = LinearGradient(colors: [Color(red: 1, green: 0.42, blue: 0.36), Color(red: 0.95, green: 0.13, blue: 0.36)], startPoint: .top, endPoint: .bottom)
}

struct Backdrop: View {
    var body: some View {
        ZStack {
            Ink.back
            RadialGradient(colors: [Ink.violet.opacity(0.24), .clear], center: .topTrailing, startRadius: 0, endRadius: 700)
            RadialGradient(colors: [Ink.mint.opacity(0.11), .clear], center: .bottomLeading, startRadius: 0, endRadius: 600)
        }.ignoresSafeArea()
    }
}

struct Pill: ButtonStyle {
    enum Kind { case plain, on, record, main, danger }
    var kind = Kind.plain, big = false
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration c: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: big ? 14 : 10, style: .continuous)
        c.label.lineLimit(1).fixedSize()
            .font(.system(size: big ? 14 : 12.5, weight: kind == .plain ? .medium : .semibold))
            .padding(.horizontal, big ? 16 : 11).padding(.vertical, big ? 10 : 6.5)
            .foregroundStyle(kind == .on || kind == .main ? Color.black.opacity(0.85) : kind == .danger ? Ink.coral : .white)
            .background {
                switch kind {
                case .plain, .danger: shape.fill(Ink.raised)
                case .on, .main: shape.fill(Ink.glow)
                case .record: shape.fill(Ink.record)
                }
            }
            .overlay(shape.strokeBorder(Color.white.opacity(kind == .plain || kind == .danger ? 0.1 : 0.28), lineWidth: 1))
            .shadow(color: !enabled ? .clear : kind == .record ? Ink.coral.opacity(0.45) : kind == .on || kind == .main ? Ink.mint.opacity(0.25) : .clear, radius: 10)
            .opacity(enabled ? (c.isPressed ? 0.7 : 1) : 0.35).contentShape(shape)
    }
}

/// A category that can be folded away with its triangle. The choice is remembered.
struct Fold<Content: View>: View {
    let title: String, icon: String
    @AppStorage var open: Bool
    let content: Content
    init(_ title: String, _ icon: String, key: String, @ViewBuilder content: () -> Content) {
        self.title = title; self.icon = icon; _open = AppStorage(wrappedValue: true, "open." + key); self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.snappy(duration: 0.2)) { open.toggle() } } label: {
                HStack(spacing: 8) {
                    Image(systemName: icon).foregroundStyle(Ink.glow).frame(width: 18)
                    Text(title).font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Image(systemName: open ? "arrowtriangle.down.fill" : L("arrowtriangle.left.fill", "arrowtriangle.right.fill")).font(.system(size: 9)).foregroundStyle(Ink.soft)
                }.padding(.horizontal, 14).padding(.vertical, 11).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(title).accessibilityValue(open ? L("פתוח", "Open") : L("מקופל", "Folded"))
            if open {
                VStack(alignment: .leading, spacing: 11) { content }.padding(.horizontal, 14).padding(.top, 2).padding(.bottom, 14)
            }
        }
        .background(Ink.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Ink.edge))
    }
}

struct Row<Content: View>: View {
    let title: String, cut: Bool, content: Content
    /// `cut`: a title of any length, such as a file name, is shortened in the middle.
    init(_ title: String, cut: Bool = false, @ViewBuilder content: () -> Content) { self.title = title; self.cut = cut; self.content = content() }
    var body: some View {
        HStack(spacing: 10) { Text(title).foregroundStyle(Ink.soft).lineLimit(1).truncationMode(.middle).fixedSize(horizontal: !cut, vertical: true); Spacer(minLength: 4); content.labelsHidden() }.font(.system(size: 12.5)).frame(minHeight: 22)
    }
}
struct Choice<T: Hashable>: View {
    let title: String, value: Binding<T>, items: [(String, T)]
    init(_ title: String, _ value: Binding<T>, _ items: [(String, T)]) { self.title = title; self.value = value; self.items = items }
    var body: some View { Row(title) { Picker(title, selection: value) { ForEach(items, id: \.1) { Text($0.0).tag($0.1) } }.pickerStyle(.menu).frame(maxWidth: 200, alignment: .trailing) } }
}
struct Switch: View {
    let title: String; @Binding var on: Bool
    init(_ title: String, _ on: Binding<Bool>) { self.title = title; _on = on }
    var body: some View { Row(title) { Toggle(title, isOn: $on).toggleStyle(Lit()) } }
}
/// Keeps its colour while another app is in front, which is the normal state during a recording.
struct Lit: ToggleStyle {
    func makeBody(configuration c: Configuration) -> some View {
        Button { withAnimation(.snappy(duration: 0.15)) { c.isOn.toggle() } } label: {
            Capsule().fill(c.isOn ? AnyShapeStyle(Ink.glow) : AnyShapeStyle(Ink.raised)).frame(width: 36, height: 20)
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.14)))
                .overlay(alignment: c.isOn ? .trailing : .leading) { Circle().fill(.white).padding(2.5) }.contentShape(Capsule())
        }.buttonStyle(.plain)
    }
}
/// Text starts on the side its own language starts on.
struct Natural: ViewModifier {
    let text: String
    func body(content: Content) -> some View {
        let l = text.unicodeScalars.contains { $0.properties.isAlphabetic } ? !CaptionArt.isHebrew(text) : Lang.now == .en
        content.multilineTextAlignment(l ? .leading : .trailing).environment(\.layoutDirection, .leftToRight)
    }
}
struct Slide: View {
    let title: String; @Binding var value: Double; let range: ClosedRange<Double>, text: (Double) -> String
    init(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ text: @escaping (Double) -> String = { "\(Int(($0 * 100).rounded()))%" }) {
        self.title = title; _value = value; self.range = range; self.text = text
    }
    var body: some View {
        VStack(spacing: 3) {
            HStack { Text(title).foregroundStyle(Ink.soft); Spacer(); Text(text(value)).monospacedDigit().environment(\.layoutDirection, .leftToRight) }.font(.system(size: 12.5))
            Slider(value: $value, in: range).labelsHidden().controlSize(.small).tint(Ink.mint).accessibilityLabel(title)
        }
    }
}
struct Field: View {
    let title: String; @Binding var text: String; var many = false
    var body: some View {
        TextField(title, text: $text, axis: many ? .vertical : .horizontal).textFieldStyle(.plain).modifier(Natural(text: text)).padding(.horizontal, 9).padding(.vertical, 6)
            .background(Color.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Ink.edge)).font(.system(size: 13))
    }
}
struct Tint: View {
    let title: String; @Binding var hexValue: String
    init(_ title: String, _ h: Binding<String>) { self.title = title; _hexValue = h }
    var body: some View {
        Row(title) { ColorPicker(title, selection: Binding(get: { Color(nsColor: rgb(hexValue)) }, set: { hexValue = hex(NSColor($0)) }), supportsOpacity: false) }
    }
}
struct Dark: ViewModifier {
    var direction = Lang.now.direction       // a stored value, so that an open window turns around when it changes
    func body(content: Content) -> some View {
        content.background(Backdrop()).foregroundStyle(.white).tint(Ink.mint).preferredColorScheme(.dark).environment(\.layoutDirection, direction)
    }
}
