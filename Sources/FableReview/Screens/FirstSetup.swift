import SwiftUI

struct FirstSetup: View {
    @Environment(AppModel.self) private var app
    @Environment(\.look) private var look
    var footnote: String?
    @State private var step: Int
    init(footnote: String? = nil, step: Int = 0, query: String = "") { self.footnote = footnote; _query = State(initialValue: query); _step = State(initialValue: step) }
    @State private var source = "Steam"
    @State private var done = 0
    @State private var download = 0.0
    @State private var problem: String?
    @State private var run = 0
    private var steps: [String] { ["This Mac is fast enough", "There’s enough room", "Everything from Apple is in place", "Adding Windows support", "Trying it with a small Windows program"] + (source == "Steam" ? ["Installing Steam"] : []) }
    /// What's typed. The answer shown is for its best match, or the cover picked.
    @State private var query = ""
    @FocusState private var typing: Bool
    private var matches: [Game] {
        app.engine.known.map { (AppModel.match($0.name, query), $0) }.filter { $0.0 > 0 }.sorted { $0.0 > $1.0 }.map(\.1)
    }
    private var shown: Game? { query.isEmpty ? app.engine.known.first { $0.id == app.s.selected } : matches.first }

    /// Games fill the window from the first second, and stay while the left
    /// side moves through the steps.
    var body: some View {
        GeometryReader { window in
            let left = min(500, window.size.width * 0.46)
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    switch step {
                    case 0: welcome
                    case 1: ready
                    default: look_
                    }
                }
                .padding(.horizontal, 48).padding(.top, max(64, window.size.height * 0.14 - 14)).padding(.bottom, 60)
                .frame(width: left, height: window.size.height, alignment: .topLeading)
                .overlay(alignment: .bottomLeading) { if let footnote { Text(footnote).font(.system(size: 12)).foregroundStyle(look.dim).padding(.horizontal, 48).padding(.bottom, 20) } }
                wall
            }
        }
    }
    private var welcome: some View {
        Group {
            Title(text: "Play your Windows games on this Mac", size: 36)
            TextField("Find a game", text: $query, prompt: Text("Find a game").foregroundStyle(look.dim)).textFieldStyle(.plain).font(.system(size: 17)).focused($typing)
                .padding(.horizontal, 14).frame(height: 44).background(look.field, in: .rect(cornerRadius: Corner.control))
                .overlay { RoundedRectangle(cornerRadius: Corner.control).stroke(typing ? look.dim : look.rule) }
                .onSubmit { if let g = shown { pick(g) } }
                .padding(.top, 26)
            answer.padding(.top, 18)
            Spacer(minLength: 16)
            GoButton(title: "Set up Fable with Steam") { start("Steam") }
            Text("Takes a few minutes, once.").foregroundStyle(look.dim).padding(.top, 10)
            Link_("My games aren’t on Steam") { start("Files") }.padding(.top, 14)
        }.onAppear { typing = true }
    }
    @ViewBuilder private var answer: some View {
        if let g = shown {
            VStack(alignment: .leading, spacing: 4) {
                Text(g.name).font(.system(size: 19, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                (Text(g.runs.rawValue + ". ").fontWeight(.semibold).foregroundStyle(g.runs == .no ? look.bad : look.ink) + Text(g.why).foregroundStyle(look.dim)).fixedSize(horizontal: false, vertical: true)
            }.accessibilityElement(children: .combine)
        } else {
            Text(query.isEmpty ? "Type a name or click a cover to see whether it runs." : "Fable has no answer for that one yet. You can still try it once Fable is set up.").foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true)
        }
    }
    /// Edge to edge. Typing brings what fits to the front and dims the rest.
    private var wall: some View {
        let found = query.isEmpty ? [] : matches, ids = Set(found.map(\.id))
        let games = found + app.engine.known.filter { !ids.contains($0.id) }
        return ScrollViewReader { p in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 158), spacing: 4)], spacing: 4) {
                    ForEach(games) { g in
                        Button { pick(g) } label: {
                            Cover(game: g, name: true).opacity(query.isEmpty || ids.contains(g.id) ? 1 : 0.2)
                                .overlay { if shown?.id == g.id { Rectangle().strokeBorder(look.go, lineWidth: 4) } }.contentShape(.rect)
                        }.buttonStyle(Press()).id(g.id).accessibilityLabel("\(g.name), \(g.runs.rawValue)").accessibilityAddTraits(shown?.id == g.id ? .isSelected : [])
                    }
                }
            }.scrollIndicators(.never).background(look.list)
                .onChange(of: query) { if let first = games.first { p.scrollTo(first.id, anchor: .top) } }
        }
    }
    private func pick(_ g: Game) { query = ""; app.s.selected = g.id; app.note("Setup: looked at \(g.name)") }
    private func start(_ from: String) {
        if let g = shown { app.s.selected = g.id }
        query = ""; source = from; step = 1; run += 1; app.note("Setup: chose \(from == "Steam" ? "Steam" : "games that aren’t on Steam")")
    }
    private var ready: some View {
        Group {
            Title(text: problem == nil ? "Getting ready" : "That didn’t work", size: 36)
            Text(problem ?? "Click a cover meanwhile to see whether it runs.").foregroundStyle(problem == nil ? look.dim : look.bad).fixedSize(horizontal: false, vertical: true).padding(.top, 8).padding(.bottom, 16)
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
            if shown != nil, problem == nil { answer.padding(.top, 28) }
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
            Title(text: "Ready", size: 36)
            Text(source == "Steam" ? "Next, sign in to Steam in the window that opens. Fable never sees your password." : "Drop an installer on Fable’s window whenever you like.").foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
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
        LazyVGrid(columns: [GridItem(.flexible(maximum: 200), spacing: 18), GridItem(.flexible(maximum: 200))], alignment: .leading, spacing: 16) {
            ForEach(Look.allCases, id: \.self) { l in
                Button { withAnimation(.easeInOut(duration: 0.3)) { app.s.look = l }; app.note("Chose the look \(l.rawValue)") } label: {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 0) {
                            l.list.frame(width: 62)
                            ZStack(alignment: .bottomLeading) {
                                LinearGradient(stops: [.init(color: Color(hex: 0x5a6aa0).blend(l.page, by: l == .light ? 0.45 : 0.25), location: 0.35), .init(color: l.page, location: 0.65)], startPoint: .top, endPoint: .bottom)
                                VStack(alignment: .leading, spacing: 7) { Rectangle().fill(l.ink).frame(width: 56, height: 5); RoundedRectangle(cornerRadius: Corner.picture).fill(l.go).frame(width: 58, height: 11) }.padding(14)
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
