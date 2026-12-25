import SwiftUI

/// Help in the app: the same articles as the website (GET /api/help, server lib/help.js), searchable, plus support
/// conversations with the admin (GET/POST /api/support). People who aren't signed in see the short public help
/// and a contact form on "What is Waypoint?" (PublicHelpSection).

struct HelpSection: Decodable, Identifiable, Hashable {
    let id: String
    let title: String
}

struct HelpArticle: Decodable, Identifiable, Hashable {
    let id: String
    let section: String
    let title: String
    let keywords: String
    let body: String
    let go: [[String]]
    let related: [String]
    let web: Bool?
}

/// Where Help opens (from the profile menu, Settings, or a notification's link).
enum HelpStart: Identifiable, Hashable {
    case home, support, compose, thread(String), article(String)
    var id: String {
        switch self {
        case .home: return "home"
        case .support: return "support"
        case .compose: return "compose"
        case .thread(let t): return "t-\(t)"
        case .article(let a): return "a-\(a)"
        }
    }
}

enum HelpRoute: Hashable {
    case article(String), support, compose, thread(String)
}

@MainActor
final class HelpStore: ObservableObject {
    static let shared = HelpStore()
    @Published var sections: [HelpSection] = []
    @Published var articles: [HelpArticle] = []
    @Published var failed = false
    private var loadedAt = Date.distantPast

    /// The articles, read again at most once an hour (they change with app updates).
    func load(force: Bool = false) async {
        guard force || articles.isEmpty || Date().timeIntervalSince(loadedAt) > 3600 else { return }
        struct Reply: Decodable { let sections: [HelpSection]; let articles: [HelpArticle] }
        do {
            let r: Reply = try await API.shared.get("api/help")
            // Articles only about the website (adding it to the Home Screen) aren't for the app.
            articles = r.articles.filter { $0.web != true }
            sections = r.sections.filter { s in articles.contains { $0.section == s.id } }
            loadedAt = Date()
            failed = false
        } catch {
            if articles.isEmpty { failed = true }
        }
    }

    func article(_ id: String) -> HelpArticle? { articles.first { $0.id == id } }
    func sectionTitle(_ id: String) -> String { sections.first { $0.id == id }?.title ?? "" }

    // MARK: search (the same rules as the website's searchHelp)

    private static let stop: Set<String> = ["the", "a", "an", "to", "of", "and", "or", "in", "on", "for", "is", "it", "my", "i", "how", "do",
        "does", "can", "what", "where", "why", "when", "with", "you", "your", "me", "at", "be", "are", "there", "get", "use", "from", "this", "that"]

    static func norm(_ s: String) -> String {
        s.replacingOccurrences(of: "**", with: "").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current).lowercased()
    }

    static func words(_ q: String) -> [String] {
        norm(q).components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 1 && !stop.contains($0) }
    }

    /// Words in the title count most, then the keywords, the section and the text. Every word has to match
    /// somewhere; when no article has them all, the ones matching some come back instead.
    func search(_ q: String) -> [HelpArticle] {
        let ws = Self.words(q)
        guard !ws.isEmpty else { return [] }
        let phrase = Self.phrase(q)
        var scored: [(article: HelpArticle, score: Int, all: Bool)] = []
        for a in articles {
            let fields: [(String, Int, Int)] = [(Self.norm(a.title), 8, 5), (Self.norm(a.keywords), 5, 3),
                                                (Self.norm(sectionTitle(a.section)), 2, 2), (Self.norm(a.body), 2, 1)]
            var score = 0
            var hits = 0
            for w in ws {
                let forms = w.count > 3 && w.hasSuffix("s") ? [w, String(w.dropLast())] : [w]
                var s = 0
                for (text, start, inside) in fields {
                    if forms.contains(where: { Self.startsWord(text, $0) }) { s += start }
                    else if forms.contains(where: { text.contains($0) }) { s += inside }
                }
                if s > 0 { hits += 1 }
                score += s
            }
            if score > 0 { scored.append((article: a, score: score + Self.titleBonus(a.title, ws, phrase), all: hits == ws.count)) }
        }
        let full = scored.filter { $0.all }
        return Array((full.isEmpty ? scored : full).sorted { $0.score > $1.score }.prefix(25).map { $0.article })
    }

    /// The words of a text, lower case, joined by single spaces (the website's helpPhrase).
    static func phrase(_ s: String) -> String {
        norm(s).components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// A question that is an article's title finds it first: "my flights", "get me home" and "at the airport" lose
    /// their small words in words(_:). The same rule as the website's helpTitleBonus.
    static func titleBonus(_ title: String, _ ws: [String], _ phrase: String) -> Int {
        let t = Self.phrase(title.replacingOccurrences(of: "\\([^)]*\\)", with: " ", options: .regularExpression))
        if t.split(separator: " ").map(String.init).filter({ $0.count > 1 && !stop.contains($0) }).joined(separator: " ") == ws.joined(separator: " ") { return 15 }
        guard phrase.contains(" "), " \(t) ".contains(" \(phrase) ") else { return 0 }
        return t == phrase || t.hasPrefix(phrase + " ") ? 12 : 6
    }

    private static func startsWord(_ text: String, _ w: String) -> Bool {
        if text.hasPrefix(w) { return true }
        var from = text.startIndex
        while let r = text.range(of: w, range: from..<text.endIndex) {
            if r.lowerBound > text.startIndex {
                let before = text[text.index(before: r.lowerBound)]
                if !(before.isLetter || before.isNumber) { return true }
            }
            from = r.upperBound
        }
        return false
    }

    /// A short bit of the text around the first word searched for.
    static func snippet(_ body: String, _ q: String) -> String {
        let plain = body.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "\n- ", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        let low = norm(plain)
        let hit = words(q).filter { $0.count > 2 }.compactMap { low.range(of: $0)?.lowerBound }.min()
        guard let hit else { return String(plain.prefix(130)) + (plain.count > 130 ? "…" : "") }
        let offset = max(0, low.distance(from: low.startIndex, to: hit) - 50)
        let start = plain.index(plain.startIndex, offsetBy: min(offset, plain.count))
        let piece = plain[start...].prefix(140)
        let head = offset > 0 ? "…" : ""
        let tail = piece.count == 140 ? "…" : ""
        return head + String(piece) + tail
    }

    /// Links the app can open itself (a tab, the survey, feedback, support).
    static func appCanOpen(_ go: [String]) -> Bool {
        guard go.count >= 2 else { return false }
        let l = go[1]
        return ["tab=plan", "tab=routes", "tab=flight", "tab=map", "tab=requests", "tab=settings", "tab=help", "survey=", "feedback=", "support="]
            .contains { l.contains($0) }
    }
}

/// Article text: paragraphs, "- " lists and **bold**.
struct HelpText: View {
    let text: String

    private struct Block { let bullet: Bool; let text: String }

    private var blocks: [Block] {
        text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .map { line in line.hasPrefix("- ") ? Block(bullet: true, text: String(line.dropFirst(2))) : Block(bullet: false, text: line) }
    }

    private func styled(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in
                if b.bullet {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").foregroundStyle(.secondary)
                        Text(styled(b.text)).fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text(styled(b.text)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// Help: search, every article by section, and Contact support.
struct HelpView: View {
    var start: HelpStart = .home
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = HelpStore.shared
    @State private var query = ""
    @State private var path: [HelpRoute] = []
    @State private var started = false

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    WPSearchField(prompt: "Search help", text: $query)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                        .listRowBackground(Color.clear)
                }
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    Section {
                        NavigationLink(value: HelpRoute.support) {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Contact support").font(.headline)
                                    Text("Can't find it here? Write to the admin and get an answer in Waypoint.")
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }
                            } icon: { RowIcon(symbol: "envelope") }
                        }
                    }
                    if store.failed {
                        Text("Couldn't load help. Check your connection and pull to try again.").foregroundStyle(.secondary)
                    } else if store.articles.isEmpty {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                    ForEach(store.sections) { s in
                        Section(s.title) {
                            ForEach(store.articles.filter { $0.section == s.id }) { a in
                                NavigationLink(a.title, value: HelpRoute.article(a.id))
                            }
                        }
                    }
                } else {
                    let found = store.search(query)
                    Section(found.isEmpty ? "Nothing found" : "\(found.count) result\(found.count == 1 ? "" : "s")") {
                        if found.isEmpty {
                            Text("Try other words, or ask the admin: Contact support.").foregroundStyle(.secondary)
                            NavigationLink("Contact support", value: HelpRoute.compose)
                        }
                        ForEach(found) { a in
                            NavigationLink(value: HelpRoute.article(a.id)) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(a.title).font(.headline)
                                    Text(HelpStore.snippet(a.body, query)).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                                }
                            }
                        }
                    }
                }
            }
            .wpForm()
            .refreshable { await store.load(force: true) }
            .navigationTitle("Help")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }.sharedBackgroundVisibility(.hidden) }
            .navigationDestination(for: HelpRoute.self) { route in
                switch route {
                case .article(let id):
                    if let a = store.article(id) {
                        HelpArticleView(article: a, path: $path, onGo: go)
                    } else {
                        Text("That article isn't available.").foregroundStyle(.secondary)
                    }
                case .support: SupportListView(path: $path)
                case .compose: SupportComposeView(path: $path)
                case .thread(let id): SupportThreadView(id: id)
                }
            }
        }
        .task { await store.load() }
        .onAppear {
            Usage.track("tab:help")
            guard !started else { return }
            started = true
            switch start {
            case .home: break
            case .support: path = [.support]
            case .compose: path = [.support, .compose]
            case .thread(let id): path = [.support, .thread(id)]
            case .article(let id): path = [.article(id)]
            }
        }
        .onChange(of: query) { _, q in
            if q.count >= 3 { Usage.track("help:search") }
        }
    }

    /// An article's button: close Help and open that screen.
    private func go(_ link: String) {
        dismiss()
        app.open(link)
    }
}

struct HelpArticleView: View {
    let article: HelpArticle
    @Binding var path: [HelpRoute]
    let onGo: (String) -> Void
    @ObservedObject private var store = HelpStore.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(store.sectionTitle(article.section).uppercased()).font(.caption.weight(.bold)).foregroundStyle(.secondary)
                Text(article.title).font(.title2.weight(.bold))
                HelpText(text: article.body)
                let links = article.go.filter { HelpStore.appCanOpen($0) }
                if !links.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(links, id: \.self) { g in
                            Button { onGo(g[1]) } label: {
                                HStack(spacing: 8) {
                                    Text(g[0]).multilineTextAlignment(.leading)
                                    Spacer(minLength: 8)
                                    Image(systemName: "arrow.up.right")
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.wp)
                        }
                    }
                    .padding(.top, 4)
                }
                let related = article.related.compactMap { store.article($0) }
                if !related.isEmpty {
                    Text("RELATED").font(.caption.weight(.bold)).foregroundStyle(.secondary).padding(.top, 10)
                    VStack(spacing: 0) {
                        ForEach(related) { r in
                            Button { path.append(.article(r.id)) } label: {
                                HStack {
                                    Text(r.title).multilineTextAlignment(.leading)
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                                }
                                .padding(.vertical, 12)
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            Divider()
                        }
                    }
                }
                Button { path.append(.compose) } label: { Label("Still stuck? Contact support", systemImage: "envelope") }
                    .padding(.top, 10)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle(article.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { Usage.track("help:article") }
    }
}

/* MARK: - support conversations */

struct SupportMessage: Decodable, Hashable {
    let from: String
    let text: String
    let at: Double
}

struct SupportThread: Decodable, Identifiable, Hashable {
    let id: String
    let status: String
    let created: Double
    let updated: Double
    let unread: Bool
    let messages: [SupportMessage]

    var statusText: String { status == "answered" ? "Answered" : status == "done" ? "Done" : "Waiting for an answer" }
    var updatedDate: Date { Date(timeIntervalSince1970: updated / 1000) }
}

private struct ThreadsReply: Decodable { let threads: [SupportThread] }
private struct ThreadReply: Decodable { let thread: SupportThread }

/// Your conversations with the admin, newest first, and a new message.
struct SupportListView: View {
    @Binding var path: [HelpRoute]
    @State private var threads: [SupportThread] = []
    @State private var loaded = false

    var body: some View {
        List {
            Section {
                Button { path.append(.compose) } label: { Label("New message", systemImage: "square.and.pencil") }
            } footer: {
                Text("Questions, problems or something you can't find? The admin answers here, and you get a notification.")
            }
            if loaded && threads.isEmpty {
                Text("No messages yet.").foregroundStyle(.secondary)
            }
            if !threads.isEmpty {
                Section("Your conversations") {
                    ForEach(threads) { t in
                        NavigationLink(value: HelpRoute.thread(t.id)) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(t.messages.first?.text ?? "").font(.subheadline.weight(.semibold)).lineLimit(1)
                                    if t.unread { Circle().fill(Color.accentColor).frame(width: 8, height: 8) }
                                }
                                Text("\(t.statusText) · \(t.updatedDate.formatted(.relative(presentation: .named)))\(t.unread ? " · New answer" : "")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .wpForm()
        .navigationTitle("Contact support")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        if let r: ThreadsReply = try? await API.shared.get("api/support") { threads = r.threads }
        loaded = true
    }
}

/// One conversation: the messages as bubbles, and a reply box.
struct SupportThreadView: View {
    let id: String
    @State private var thread: SupportThread?
    @State private var missing = false
    @State private var reply = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 10) {
                    if missing {
                        Text("This conversation isn't available any more.").foregroundStyle(.secondary).padding(.top, 40)
                    } else if thread == nil {
                        ProgressView().padding(.top, 40)
                    }
                    ForEach(Array((thread?.messages ?? []).enumerated()), id: \.offset) { i, m in
                        bubble(m).id(i)
                    }
                }
                .padding(16)
            }
            .onChange(of: thread?.messages.count) { _, n in
                if let n, n > 0 { withAnimation(.wpSpring) { proxy.scrollTo(n - 1, anchor: .bottom) } }
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                if let error { Text(error).font(.footnote).foregroundStyle(Theme.bad) }
                HStack(alignment: .bottom, spacing: 10) {
                    TextField("Write a reply…", text: $reply, axis: .vertical)
                        .lineLimit(1...6)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(Theme.card, in: .rect(cornerRadius: 20))
                    Button { Task { await send() } } label: {
                        Image(systemName: "arrow.up").font(.headline).frame(width: 40, height: 40)
                            .background(Color.accentColor, in: .circle).foregroundStyle(.white)
                    }
                    .disabled(busy || reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Send")
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.bar)
        }
        .navigationTitle(thread?.statusText ?? "Support")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await load()
            if thread?.unread == true {
                let _: Empty? = try? await API.shared.send("api/support/\(id)/read")
            }
            // An answer can arrive while this is open.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                await load()
            }
        }
    }

    private func bubble(_ m: SupportMessage) -> some View {
        let mine = m.from == "user"
        let when = Date(timeIntervalSince1970: m.at / 1000)
        return HStack {
            if mine { Spacer(minLength: 40) }
            VStack(alignment: .leading, spacing: 3) {
                Text("\(mine ? "You" : "Waypoint support") · \(when.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption2).opacity(0.75)
                Text(m.text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 13).padding(.vertical, 10)
            .foregroundStyle(mine ? Color.white : Color.primary)
            .background(mine ? Color.accentColor : Theme.card, in: .rect(cornerRadius: 18))
            if !mine { Spacer(minLength: 40) }
        }
    }

    private func load() async {
        if let r: ThreadsReply = try? await API.shared.get("api/support") {
            thread = r.threads.first { $0.id == id }
            missing = thread == nil
        }
    }

    private func send() async {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy else { return }
        busy = true; error = nil
        defer { busy = false }
        do {
            let r: ThreadReply = try await API.shared.send("api/support/\(id)", body: ["text": text])
            thread = r.thread
            reply = ""
            Haptic.success()
        } catch { self.error = error.localizedDescription }
    }
}

/// A new message to the admin.
struct SupportComposeView: View {
    @Binding var path: [HelpRoute]
    @AppStorage("wp.supportDraft") private var text = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                TextField("What do you need help with?", text: $text, axis: .vertical).lineLimit(5...14)
            } footer: {
                Text("Sent with your name and email, the app version and your iPhone model, so the admin can answer and find problems. You'll get a notification when they answer.")
            }
            if let error { Section { Text(error).foregroundStyle(Theme.bad) } }
            Section {
                Button { Task { await send() } } label: {
                    Text(busy ? "Sending…" : "Send").font(.headline).frame(maxWidth: .infinity)
                }
                .disabled(busy || text.trimmingCharacters(in: .whitespacesAndNewlines).count < 3)
            }
        }
        .wpForm()
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("New message")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func send() async {
        busy = true; error = nil
        defer { busy = false }
        do {
            let r: ThreadReply = try await API.shared.send("api/support", body: [
                "text": text, "page": "Help", "version": Beta.appVersion, "device": Beta.device, "src": "app",
            ])
            text = ""
            Haptic.success()
            path = [.support, .thread(r.thread.id)]
        } catch { self.error = error.localizedDescription }
    }
}

/* MARK: - not signed in: "What is Waypoint?" */

/// The common questions and a message to support (answered by email), for people who aren't signed in.
struct PublicHelpSection: View {
    @State private var articles: [HelpArticle] = []
    @State private var open: String?
    @State private var name = ""
    @State private var email = ""
    @State private var text = ""
    @State private var busy = false
    @State private var sentTo: String?
    @State private var error: String?

    private var ready: Bool {
        email.contains("@") && email.contains(".") && text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Questions?").font(.title2.weight(.bold))
            VStack(spacing: 0) {
                ForEach(articles) { a in
                    VStack(alignment: .leading, spacing: 8) {
                        Button { withAnimation(.wpSpring) { open = open == a.id ? nil : a.id } } label: {
                            HStack {
                                Text(a.title).font(.headline).multilineTextAlignment(.leading)
                                Spacer()
                                Image(systemName: "plus").foregroundStyle(Color.accentColor)
                                    .rotationEffect(.degrees(open == a.id ? 45 : 0))
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        if open == a.id {
                            HelpText(text: a.body).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 12)
                    Divider()
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Contact us").font(.headline)
                if let sentTo {
                    Text("Thanks, your message is in. We'll answer by email at \(sentTo). Check your spam folder if you don't see it.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button("Send another message") { self.sentTo = nil }.font(.subheadline)
                } else {
                    Text("Can't find the answer? Write to us and we'll reply by email.").font(.subheadline).foregroundStyle(.secondary)
                    TextField("Your name", text: $name)
                        .textContentType(.name)
                        .padding(12).background(Color.secondary.opacity(0.1), in: .rect(cornerRadius: 12))
                    TextField("Your email", text: $email)
                        .textContentType(.emailAddress).keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .padding(12).background(Color.secondary.opacity(0.1), in: .rect(cornerRadius: 12))
                    TextField("How can we help?", text: $text, axis: .vertical).lineLimit(3...8)
                        .padding(12).background(Color.secondary.opacity(0.1), in: .rect(cornerRadius: 12))
                    if let error { Text(error).font(.footnote).foregroundStyle(Theme.bad) }
                    Button { Task { await send() } } label: {
                        Text(busy ? "Sending…" : "Send message").font(.headline).frame(maxWidth: .infinity).frame(height: 30)
                    }
                    .buttonStyle(.wpProminent)
                    .disabled(busy || !ready)
                    Text("Your email is only used to answer you.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .background(Theme.card, in: .rect(cornerRadius: 20))
        }
        .task {
            struct Reply: Decodable { let articles: [HelpArticle] }
            if let r: Reply = try? await API.shared.get("api/help", ["public": "1"]) { articles = r.articles }
        }
    }

    private func send() async {
        busy = true; error = nil
        defer { busy = false }
        do {
            let _: Empty = try await API.shared.send("api/support/public", body: [
                "name": name, "email": email, "text": text, "src": "app", "device": Beta.device,
            ])
            sentTo = email
            text = ""
            Haptic.success()
        } catch { self.error = error.localizedDescription }
    }
}
