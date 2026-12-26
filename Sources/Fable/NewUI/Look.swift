import SwiftUI

enum Look: String, CaseIterable, Codable {
    case dark = "Dark", midnight = "Midnight", deep = "Deep blue", light = "Light"
    private func c(_ v: [UInt32]) -> Color { Color(hex: v[Self.allCases.firstIndex(of: self)!]) }
    var page: Color { c([0x1d1f24, 0x08090b, 0x0d1a30, 0xfbfbfc]) }
    var list: Color { c([0x24262c, 0x0e0f12, 0x11203a, 0xf0f1f4]) }
    var ink: Color { c([0xe6e7ea, 0xd9dbdf, 0xe0e8f5, 0x2a2d34]) }
    var dim: Color { c([0xa4a8b1, 0x92969f, 0x9badc9, 0x646975]) }
    var rule: Color { c([0x383b43, 0x24262b, 0x253a5c, 0xdcdfe5]) }
    var sel: Color { c([0x33363e, 0x1d1f24, 0x1f355a, 0xffffff]) }
    var field: Color { c([0x1b1d21, 0x141519, 0x0b1629, 0xffffff]) }
    var bad: Color { c([0xf0a097, 0xe8968d, 0xf3a59f, 0xa8473d]) }
    var go: Color { c([0xebcb78, 0xd9bb6c, 0xedd08a, 0xf3d27a]) }
    var goInk: Color { Color(hex: 0x221d10) }
    var scheme: ColorScheme { self == .light ? .light : .dark }
}
extension Color {
    init(hex: UInt32) { self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255) }
}
extension EnvironmentValues {
    @Entry var look = Look.dark
    /// Draws closed parts open, for pictures.
    @Entry var opened = false
}

/// The only two corner sizes. Anything that runs edge to edge is square.
enum Corner { static let control: CGFloat = 8, picture: CGFloat = 3 }
/// Every page's text and rows share this width, so nothing shifts between states.
let columnWidth: CGFloat = 640

struct Title: View {
    let text: String; var size: CGFloat = 38
    var body: some View { Text(text).font(.system(size: size, weight: .medium)).fontWidth(Font.Width(0.12)).tracking(-size * 0.012).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader) }
}
/// The one main action on a page.
struct GoButton: View {
    @Environment(\.look) private var look
    let title: String; var key: String?; var wide = true; var busy = false; let action: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: action) {
            HStack { Text(title).font(.system(size: wide ? 17 : 14, weight: .semibold)).lineLimit(1).fixedSize(); if wide { Spacer() }; if let key { Text(key).font(.system(size: 12, weight: .medium)).opacity(0.75) } }
                .padding(.horizontal, wide ? 20 : 16).frame(width: wide ? 290 : nil, height: wide ? 48 : 34)
                .foregroundStyle(busy ? look.ink : look.goInk)
                .background(busy ? look.ink.opacity(0.1) : over ? look.go.blend(.white, by: 0.18) : look.go, in: .rect(cornerRadius: Corner.control))
                .contentShape(.rect)
        }
        .buttonStyle(Press()).disabled(busy).onHover { over = $0 }
    }
}
struct Press: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var still
    func makeBody(configuration c: Configuration) -> some View {
        c.label.scaleEffect(c.isPressed && !still ? 0.985 : 1).opacity(c.isPressed ? 0.85 : 1).animation(.easeOut(duration: 0.1), value: c.isPressed)
    }
}
/// Quiet text that answers the mouse.
struct Quiet: ButtonStyle {
    var on = false
    func makeBody(configuration c: Configuration) -> some View { Body_(label: c.label, on: on) }
    private struct Body_<L: View>: View {
        @Environment(\.look) private var look
        let label: L; let on: Bool
        @State private var over = false
        var body: some View { label.foregroundStyle(on || over ? look.ink : look.dim).onHover { over = $0 } }
    }
}
/// A line in a sidebar.
struct SideRow: View {
    @Environment(\.look) private var look
    let title: String; let here: Bool; let action: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: action) {
            Text(title).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).frame(height: 32)
                .background(here ? look.sel : over ? look.ink.opacity(0.06) : .clear, in: .rect(cornerRadius: Corner.control)).contentShape(.rect)
        }.buttonStyle(.plain).onHover { over = $0 }.accessibilityAddTraits(here ? .isSelected : [])
    }
}
struct Link_: View {
    @Environment(\.look) private var look
    let title: String; var bad = false; let action: () -> Void
    @State private var over = false
    init(_ title: String, bad: Bool = false, action: @escaping () -> Void) { self.title = title; self.bad = bad; self.action = action }
    var body: some View {
        Button(action: action) {
            Text(title).foregroundStyle(bad ? look.bad : look.ink).padding(.bottom, 2)
                .overlay(alignment: .bottom) { Rectangle().fill(bad ? look.bad : look.ink).opacity(over ? 1 : 0.4).frame(height: 1) }
                .padding(.vertical, 3).contentShape(.rect)
        }.buttonStyle(Press()).onHover { over = $0 }
    }
}
struct Leader: View {
    @Environment(\.look) private var look
    var body: some View {
        Line().stroke(look.dim.opacity(0.45), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, dash: [0.1, 4])).frame(height: 1).frame(minWidth: 12, maxWidth: .infinity).accessibilityHidden(true)
    }
    struct Line: Shape { func path(in r: CGRect) -> Path { Path { $0.move(to: .init(x: r.minX, y: r.midY)); $0.addLine(to: .init(x: r.maxX, y: r.midY)) } } }
}
struct Row<V: View>: View {
    @Environment(\.look) private var look
    let title: String; var note: String?; var bad = false; @ViewBuilder let value: V
    init(_ title: String, note: String? = nil, bad: Bool = false, @ViewBuilder value: () -> V) { self.title = title; self.note = note; self.bad = bad; self.value = value() }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Text(title).foregroundStyle(bad ? look.bad : look.ink).layoutPriority(1)
            if let note { Text(note).font(.system(size: 13)).foregroundStyle(look.dim) }
            Leader(); value.layoutPriority(1)
        }.frame(minHeight: 30)
    }
}
extension Row where V == Text {
    init(_ title: String, _ value: String, bad: Bool = false) { self.init(title, bad: bad) { Text(value) } }
}
struct Choice: View {
    @Environment(\.look) private var look
    let title: String; let options: [String]; @Binding var value: String
    @State private var over = false
    var body: some View {
        // A menu's own label sits lower than the text beside it, so the menu
        // lies invisibly over plain text that lines up.
        HStack(alignment: .firstTextBaseline, spacing: 6) { Text(value); Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(over ? look.ink : look.dim).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 } }
            .foregroundStyle(look.ink).fixedSize().accessibilityHidden(true)
            .overlay {
                Menu {
                    Picker(title, selection: $value) { ForEach(options, id: \.self) { Text($0) } }.pickerStyle(.inline).labelsHidden()
                } label: { Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(.rect) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).accessibilityLabel(title).accessibilityValue(value)
            }
            .onHover { over = $0 }
    }
}
struct Switch: View {
    @Environment(\.look) private var look
    let title: String; @Binding var on: Bool
    var body: some View { Toggle(title, isOn: $on).labelsHidden().toggleStyle(.switch).tint(look.go).controlSize(.small) }
}
struct Part<C: View>: View {
    @Environment(\.look) private var look
    let title: String; @ViewBuilder let content: C
    init(_ title: String, @ViewBuilder content: () -> C) { self.title = title; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Rectangle().fill(look.rule).frame(height: 1).padding(.bottom, 14)
            Text(title).font(.system(size: 15, weight: .semibold)).fontWidth(Font.Width(0.08)).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
            content
        }.padding(.top, 28)
    }
}
struct More<C: View>: View {
    @Environment(\.look) private var look
    @Environment(\.opened) private var opened
    let title: String, note: String?, first: Bool; @ViewBuilder let content: C
    @State private var open: Bool
    init(_ title: String, note: String? = nil, open: Bool = false, @ViewBuilder content: () -> C) { self.title = title; self.note = note; first = open; _open = State(initialValue: open); self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button { open.toggle() } label: {
                HStack(spacing: 6) { Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).rotationEffect(.degrees(open ? 90 : 0)); Text(title); if let note { Text(note).font(.system(size: 13)).foregroundStyle(look.dim).padding(.leading, 4) } }
                    .frame(minHeight: 30).contentShape(.rect)
            }.buttonStyle(Quiet()).accessibilityValue(open ? "open" : "closed")
            if open { content }
        }.onAppear { if opened { open = true } }.onChange(of: first) { open = first }
    }
}
/// A page that scrolls, with the same margins everywhere.
struct PageBody<C: View>: View {
    @ViewBuilder let content: C
    var body: some View {
        ScrollView { VStack(alignment: .leading, spacing: 0) { content }.padding(.horizontal, 48).padding(.top, 52).padding(.bottom, 56).frame(maxWidth: columnWidth + 96, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading) }
    }
}
extension Color {
    /// `mix(with:by:)` needs macOS 15; Fable supports 14.
    func blend(_ other: Color, by f: Double) -> Color {
        guard let a = NSColor(self).usingColorSpace(.sRGB), let b = NSColor(other).usingColorSpace(.sRGB) else { return self }
        return Color(nsColor: a.blended(withFraction: f, of: b) ?? a)
    }
}
