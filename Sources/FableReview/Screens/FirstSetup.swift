import SwiftUI

struct FirstSetup: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    var footnote: String?
    @State private var step: Int
    init(footnote: String? = nil, step: Int = 0) { self.footnote = footnote; _step = State(initialValue: step) }
    @State private var source = "Steam"
    @State private var done = 0
    @State private var download = 0.0
    @State private var problem: String?
    @State private var run = 0
    private var steps: [String] { ["This Mac is fast enough", "There’s enough room", "Everything from Apple is in place", "Downloading what runs Windows games", "Trying it with a small Windows program"] + (source == "Steam" ? ["Installing Steam"] : []) }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch step {
            case 0: whereFrom
            case 1: ready
            default: look_
            }
        }
        .frame(width: 580, alignment: .leading).frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) { if let footnote { Text(footnote).font(.system(size: 12.5)).foregroundStyle(look.dim).padding(20) } }
    }
    private var whereFrom: some View {
        Group {
            Title(text: "Play your Windows games here")
            Text("You don’t need Windows, and Fable handles the technical part. Where do you get most of your games?").foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true).padding(.top, 8).padding(.bottom, 16)
            ForEach([("Steam", "Sign in to your account and your games appear."), ("Epic or GOG", "Bring them over, or use an installer you downloaded."), ("I have the files", "Start with a game’s installer or folder.")], id: \.0) { t, d in
                Pick(t, d) { source = t; step = 1; run += 1; app.note("Setup: chose \(t)") }
            }
            Link_("Look around first") { app.note("Setup: skipped"); finish(steam: false) }.padding(.top, 22)
        }
    }
    private var ready: some View {
        Group {
            Title(text: problem == nil ? "Getting this Mac ready" : "That didn’t work")
            Text(problem ?? "You only do this once. It usually takes a few minutes, and there’s nothing to choose.").foregroundStyle(problem == nil ? look.dim : look.bad).padding(.top, 8).padding(.bottom, 16)
            ForEach(Array(steps.enumerated()), id: \.offset) { i, t in
                HStack(spacing: 10) {
                    Group { if i < done { Image(systemName: "checkmark") } else if i == done, problem != nil { Image(systemName: "xmark").foregroundStyle(look.bad) } else if i == done { ProgressView().controlSize(.small) } else { Color.clear } }.font(.system(size: 12, weight: .semibold)).frame(width: 18, height: 18)
                    Text(t).foregroundStyle(i <= done ? look.ink : look.dim)
                    if i == 3, i == done, problem == nil { Spacer(); Text("\(Int(270 * download)) of 270 MB").foregroundStyle(look.dim).monospacedDigit() }
                }.frame(height: 32).accessibilityElement(children: .combine).accessibilityValue(i < done ? "done" : i == done ? "working" : "waiting")
            }
            if done == 3, problem == nil { Bar(f: download).padding(.top, 8) }
            HStack(spacing: 22) {
                if problem != nil { GoButton(title: "Try again", wide: false) { problem = nil; run += 1; app.note("Setup: tried again") } }
                Link_("Back") { step = 0; app.note("Setup: went back") }
            }.padding(.top, 24)
        }
        .task(id: run) {
            done = 0; download = 0; problem = nil
            for await e in app.engine.setUp(steps: steps.count, download: 3) {
                if Task.isCancelled { return }
                switch e {
                case .began: break
                case .progress(let p): download = p
                case .finished(let i): done = i + 1
                case .failed(_, let why): problem = why; app.note("Setup stopped: \(why)"); return
                }
            }
            if !Task.isCancelled { step = 2; app.note("Setup: Mac is ready") }
        }
    }
    private var look_: some View {
        Group {
            Title(text: "Ready")
            Text(source == "Steam" ? "Next, sign in to Steam in the window that opens. Fable never sees your password." : "Drop an installer on Fable’s window whenever you like.").foregroundStyle(look.dim).padding(.top, 8)
            Text("Pick a look now, or later in Settings.").padding(.top, 20).padding(.bottom, 12)
            LookPicker()
            GoButton(title: source == "Steam" ? "Open Steam" : "Start") { finish(steam: source == "Steam") }.padding(.top, 28)
        }
    }
    private func finish(steam: Bool) {
        if app.s.bottles.isEmpty { app.s.bottles = [Bottle(name: "Steam Ready")] }
        app.s.setUp = true; app.note("Setup finished"); app.steamWindow = steam
    }
}
struct Pick: View {
    @Environment(\.look) private var look
    let title: String, detail: String, action: () -> Void
    @State private var over = false
    init(_ t: String, _ d: String, action: @escaping () -> Void) { title = t; detail = d; self.action = action }
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) { Text(title).fontWeight(.medium).underline(over); Text(detail).font(.system(size: 13.5)).foregroundStyle(look.dim) }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12).overlay(alignment: .bottom) { Rectangle().fill(look.rule).frame(height: 1) }.contentShape(.rect)
        }.buttonStyle(Press()).onHover { over = $0 }
    }
}
struct LookPicker: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    var body: some View {
        LazyVGrid(columns: [GridItem(.fixed(200), spacing: 18), GridItem(.fixed(200))], alignment: .leading, spacing: 16) {
            ForEach(Look.allCases, id: \.self) { l in
                Button { withAnimation(.easeInOut(duration: 0.3)) { app.s.look = l }; app.note("Chose the look \(l.rawValue)") } label: {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 0) {
                            l.list.frame(width: 62)
                            ZStack(alignment: .bottomLeading) {
                                LinearGradient(stops: [.init(color: Color(hex: 0x5a6aa0).blend(l.page, by: l == .light ? 0.45 : 0.25), location: 0.35), .init(color: l.page, location: 0.65)], startPoint: .top, endPoint: .bottom)
                                VStack(alignment: .leading, spacing: 7) { Rectangle().fill(l.ink).frame(width: 74, height: 5); RoundedRectangle(cornerRadius: Corner.picture).fill(l.go).frame(width: 58, height: 11) }.padding(14)
                            }
                        }.frame(height: 92).clipShape(.rect(cornerRadius: Corner.picture))
                            .overlay { RoundedRectangle(cornerRadius: Corner.picture).strokeBorder(app.s.look == l ? look.go : look.rule, lineWidth: app.s.look == l ? 2 : 1) }
                        Text(l.rawValue)
                    }.contentShape(.rect)
                }.buttonStyle(.plain).accessibilityAddTraits(app.s.look == l ? .isSelected : [])
            }
        }
    }
}
