import SwiftUI

/// How a DualSense's triggers feel, for one game or for every game in a
/// bottle. One choice is enough; each trigger can be adjusted under it.
struct Triggers: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    @EnvironmentObject private var pad: DualSenseTriggerController
    let name: String
    /// What the game follows without a choice of its own; nil for a bottle.
    let bottle: TriggerProfile?
    let save: (TriggerProfile?) -> Void
    @State private var own: TriggerProfile?
    private let custom: Bool

    init(name: String, own: TriggerProfile?, bottle: TriggerProfile?, save: @escaping (TriggerProfile?) -> Void) {
        self.name = name; self.bottle = bottle; self.save = save
        _own = State(initialValue: own)
        custom = own.map { Feel.name($0) == Feel.yours } ?? false
    }
    private var now: TriggerProfile { own ?? bottle ?? .off }
    private var same: String { "Same as the bottle (\(Feel.name(bottle ?? .off).lowercasedFirst))" }
    private var feel: String { own == nil && bottle != nil ? same : Feel.name(now) }
    private func side(_ p: WritableKeyPath<TriggerProfile, TriggerEffect>) -> Binding<TriggerEffect> {
        Binding { now[keyPath: p] } set: { v in var n = now; n[keyPath: p] = v; own = n }
    }
    var body: some View {
        SheetTop(title: "Adaptive triggers", detail: name)
        Row("Feel") {
            Choice(title: "Feel", options: (bottle == nil ? [] : [same]) + Feel.all.map(\.name) + (feel == Feel.yours ? [Feel.yours] : []), value: Binding { feel } set: { v in
                if v == same { own = nil } else if let f = Feel.all.first(where: { $0.name == v }) { own = f.profile }
            })
        }
        // Open from the start, not a moment later: the dialog is sized once.
        More("Adjust each trigger", open: custom) {
            Side(title: "Left trigger", pull: pad.leftValue, effect: side(\.left))
            Side(title: "Right trigger", pull: pad.rightValue, effect: side(\.right)).padding(.top, 14)
        }.padding(.top, 4)
        Text(verbatim: (pad.isDualSense ? "Press a trigger to feel it." : "Connect a DualSense to feel it here.") + " It stays the same while you play: effects from the game itself don’t come through.")
            .font(.system(size: 13.5)).foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true).padding(.top, 14)
        SheetEnd(yes: "Save") { save(own) }
            .onAppear { pad.preview(now) }.onChange(of: now) { _, p in pad.preview(p) }
            // Gives a running game its own triggers back.
            .onDisappear { pad.endPreview() }
    }

    private struct Side: View {
        @Environment(\.look) private var look
        let title: String, pull: Float
        @Binding var effect: TriggerEffect
        var body: some View {
            VStack(alignment: .leading, spacing: 2) {
                Row(title) { Choice(title: title, options: Feel.modes.map(\.name), value: Binding { Feel.name(effect.mode) } set: { v in if let m = Feel.modes.first(where: { $0.name == v }) { effect.mode = m.mode } }) }
                switch effect.mode {
                case .off: EmptyView()
                case .feedback: amount("Starts at", \.start); amount("Strength", \.strength)
                case .weapon: amount("Catches at", \.start); amount("Lets go at", \.end); amount("Strength", \.strength)
                case .vibration: amount("Starts at", \.start); amount("Strength", \.amplitude); amount("Speed", \.frequency)
                }
                if pull > 0.01 { Bar(f: Double(pull)).padding(.top, 6).accessibilityLabel(Text(verbatim: "\(title), pressed")) }
            }
        }
        private func amount(_ name: String, _ p: WritableKeyPath<TriggerEffect, Float>) -> some View {
            HStack(spacing: 14) {
                Text(verbatim: name).foregroundStyle(look.dim).frame(width: 120, alignment: .leading)
                Slider(value: Binding { Double(effect[keyPath: p]) } set: { effect = Feel.setting(p, to: Float($0), in: effect) }, in: 0...1) { Text(verbatim: "\(title), \(name)") }.labelsHidden().controlSize(.small).tint(look.go)
                Text(verbatim: "\(Int((effect[keyPath: p] * 100).rounded()))%").monospacedDigit().frame(width: 46, alignment: .trailing)
            }.frame(minHeight: 28)
        }
    }
}
/// The words for what a trigger does.
enum Feel {
    static let yours = "Your own"
    static let all: [(name: String, profile: TriggerProfile)] = [("Off", .off), ("Shooter", .shooter), ("Racing", .racing), ("Heavy, like a bow", .heavy)]
    static let modes: [(name: String, mode: TriggerMode)] = [("Off", .off), ("Steady resistance", .feedback), ("Like a gun’s trigger", .weapon), ("Vibrates", .vibration)]
    static func name(_ m: TriggerMode) -> String { modes.first { $0.mode == m }?.name ?? "Off" }
    static func name(_ p: TriggerProfile) -> String { p.isActive ? all.first { $0.profile == p }?.name ?? yours : "Off" }
    /// A gun's trigger lets go after it catches, so the two push each other along.
    static func setting(_ p: WritableKeyPath<TriggerEffect, Float>, to v: Float, in e: TriggerEffect) -> TriggerEffect {
        var e = e; e[keyPath: p] = v
        guard e.mode == .weapon else { return e }
        if p == \.start { e.start = min(e.start, 0.95); e.end = max(e.end, e.start + 0.05) }
        if p == \.end { e.end = max(e.end, 0.05); e.start = min(e.start, e.end - 0.05) }
        return e
    }
}
extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
