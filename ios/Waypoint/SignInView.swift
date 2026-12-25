import SwiftUI

/// Signed out: the intro tour (Intro.swift), and from it Join with an invite code or Sign in (Dec 2026). Joining goes
/// invite code → name → personal email → 6-digit code, ending on a "You're cleared" boarding pass; signing in is email →
/// code. The invite code is checked on its own first (POST /api/auth/invite, nothing used up), so a wrong one is
/// caught before any email is sent. Tap the Waypoint mark 7 times within 4 seconds for the admin password.
struct SignInView: View {
    @AppStorage("wp.hadAccount") private var hadAccount = false
    @State private var position: Int?
    @State private var scroll: TourScroll
    @State private var flow: AuthFlowView.Start?
    @State private var preset: AuthFlowView.Preset?
    @State private var autoplay = false
    @State private var showHelp = false
    @State private var taps: [Date] = []

    init() {
        // Back after signing out (or after seeing the tour once): straight to the last page, Join or Sign in.
        var page = UserDefaults.standard.bool(forKey: "wp.introSeen") ? IntroPages.last : 0
        var flow: AuthFlowView.Start?
        var preset: AuthFlowView.Preset?
        var autoplay = false
        #if DEBUG
        if let name = UserDefaults.standard.string(forKey: "wpShot") {
            (page, flow, preset, autoplay) = Self.shot(name)
            UserDefaults.standard.set(["join-code", "cleared"].contains(name) ? "alex@gmail.com" : "", forKey: "wp.email")
        }
        #endif
        _position = State(initialValue: page)
        _scroll = State(initialValue: TourScroll(start: page))
        _flow = State(initialValue: flow)
        _preset = State(initialValue: preset)
        _autoplay = State(initialValue: autoplay)
    }

    var body: some View {
        ZStack {
            IntroBackdrop(scroll: scroll)
            if let flow {
                AuthFlowView(start: flow, preset: preset, onClose: close, onMark: secretTap, onHelp: { showHelp = true })
                    .id(flow)
                    .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                            removal: .move(edge: .trailing).combined(with: .opacity)))
            } else {
                IntroTour(position: $position, scroll: scroll, hadAccount: hadAccount, autoplay: autoplay,
                          onJoin: { open(.join) }, onSignIn: { open(.signIn) },
                          onMark: secretTap, onHelp: { showHelp = true })
                    .transition(.asymmetric(insertion: .move(edge: .leading).combined(with: .opacity),
                                            removal: .move(edge: .leading).combined(with: .opacity)))
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showHelp) { SignInHelp() }
    }

    private func open(_ start: AuthFlowView.Start) {
        preset = nil
        withAnimation(.wpSpring) { flow = start }
    }

    private func close() {
        withAnimation(.wpSpring) { flow = nil }
    }

    private func secretTap() {
        let now = Date()
        taps = taps.filter { now.timeIntervalSince($0) < 4 } + [now]
        if taps.count >= 7 {
            taps = []
            open(.admin)
        }
    }

    #if DEBUG
    /// Screens for the simulator screenshots (.github/workflows/ios-shots.yml): the app is launched with -wpShot <name>.
    private static func shot(_ name: String) -> (Int, AuthFlowView.Start?, AuthFlowView.Preset?, Bool) {
        let last = IntroPages.last
        switch name {
        case "tour0", "tour1", "tour2", "tour3", "tour4": return (Int(name.dropFirst(4)) ?? 0, nil, nil, false)
        case "auto": return (0, nil, nil, true)
        case "join": return (last, .join, nil, false)
        case "join-typing": return (last, .join, AuthFlowView.Preset(step: .invite, invite: "K7QM"), false)
        case "join-ok": return (last, .join, AuthFlowView.Preset(step: .invite, invite: "K7QMX4PZ", inviteMark: .good), false)
        case "join-bad":
            return (last, .join, AuthFlowView.Preset(step: .invite, invite: "K7QMX4PA", inviteMark: .bad,
                                       message: "That invite code isn't right, has been used, or has expired. Ask the admin for a new one."), false)
        case "join-name": return (last, .join, AuthFlowView.Preset(step: .name, invite: "K7QMX4PZ", inviteMark: .good, name: "Alex"), false)
        case "join-email": return (last, .join, AuthFlowView.Preset(step: .email, invite: "K7QMX4PZ", inviteMark: .good, name: "Alex"), false)
        case "join-code":
            return (last, .join, AuthFlowView.Preset(step: .code, invite: "K7QMX4PZ", inviteMark: .good, name: "Alex", code: "4821", isNew: true), false)
        case "signin": return (last, .signIn, nil, false)
        case "cleared":
            return (last, .join, AuthFlowView.Preset(step: .code, invite: "K7QMX4PZ", inviteMark: .good, name: "Alex Morgan", isNew: true,
                                       welcome: User(id: "shot", email: nil, name: "Alex Morgan")), false)
        default: return (0, nil, nil, false)
        }
    }
    #endif
}

// MARK: - Join and sign in

struct AuthFlowView: View {
    enum Start: Hashable { case join, signIn, admin }
    enum Step: Hashable { case invite, name, email, code, admin }
    enum Mark: Equatable { case none, good, bad }

    /// A step filled in ahead (simulator screenshots only).
    struct Preset {
        var step: Step
        var invite = ""
        var inviteMark: Mark = .none
        var name = ""
        var code = ""
        var isNew = false
        var message: String?
        var welcome: User?
    }

    private let onClose: () -> Void
    private let onMark: () -> Void
    private let onHelp: () -> Void

    @EnvironmentObject private var app: AppState
    @AppStorage("wp.email") private var email = ""
    @AppStorage("wp.introSeen") private var introSeen = false
    @State private var joining: Bool
    @State private var step: Step
    @State private var forward = true
    @State private var invite: String
    @State private var inviteMark: Mark
    /// The code last sent to the server, so the same wrong one isn't checked again and again.
    @State private var checkedInvite = ""
    @State private var name: String
    @State private var code: String
    @State private var codeMark: Mark = .none
    @State private var triedCode = ""
    @State private var shake = 0
    /// The server said this email has no account yet: the code makes one (and ends on the welcome).
    @State private var isNew: Bool
    @State private var password = ""
    @State private var busy = false
    @State private var message: String?
    @State private var note: String?
    @State private var sentAt: Date?
    @State private var welcome: User?
    @FocusState private var focus: Step?

    init(start: Start, preset: Preset? = nil, onClose: @escaping () -> Void, onMark: @escaping () -> Void,
         onHelp: @escaping () -> Void) {
        self.onClose = onClose
        self.onMark = onMark
        self.onHelp = onHelp
        _joining = State(initialValue: start == .join)
        _step = State(initialValue: preset?.step ?? (start == .join ? .invite : start == .admin ? .admin : .email))
        _invite = State(initialValue: preset?.invite ?? "")
        _inviteMark = State(initialValue: preset?.inviteMark ?? .none)
        _checkedInvite = State(initialValue: preset?.invite ?? "")
        _name = State(initialValue: preset?.name ?? "")
        _code = State(initialValue: preset?.code ?? "")
        _isNew = State(initialValue: preset?.isNew ?? false)
        _message = State(initialValue: preset?.message)
        _welcome = State(initialValue: preset?.welcome)
    }

    /// The steps of this way in, in order (the bar at the top shows where you are).
    private var steps: [Step] {
        if step == .admin { return [.admin] }
        if joining { return [.invite, .name, .email, .code] }
        return isNew ? [.email, .name, .code] : [.email, .code]
    }

    private var cleanEmail: String { email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    private var emailReady: Bool { cleanEmail.contains("@") && cleanEmail.contains(".") && !cleanEmail.contains(" ") }
    private var nameReady: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                topBar
                ScrollView {
                    ZStack(alignment: .topLeading) {
                        stepView
                            .id(step)
                            .transition(.asymmetric(
                                insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
                                removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity)))
                    }
                    .frame(maxWidth: 520, alignment: .topLeading)
                    .padding(.horizontal, 24)
                    .padding(.top, 14)
                    .padding(.bottom, 30)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .scrollBounceBehavior(.basedOnSize)
            }
            .opacity(welcome == nil ? 1 : 0)
            if let welcome {
                ClearedMoment(user: welcome) { app.signedIn(welcome) }
                    .transition(.opacity)
            }
        }
        .onAppear { focusSoon(step) }
        .onChange(of: invite) { _, v in
            let c = Self.cleanInvite(v)
            if c != v { invite = c; return }
            if inviteMark != .none, c != checkedInvite {
                withAnimation(.wpQuick) { inviteMark = .none }
                message = nil
            }
            if c.count == 8, c != checkedInvite, !busy { Task { await checkInvite() } }
        }
        .onChange(of: code) { _, v in
            let d = String(v.filter { $0.isASCII && $0.isNumber }.prefix(6))
            if d != v { code = d; return }
            if codeMark != .none, d != triedCode {
                withAnimation(.wpQuick) { codeMark = .none }
                message = nil
            }
            if d.count == 6, d != triedCode, !busy { Task { await verify() } }
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 6) {
            Button(action: back) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(IntroInk.ink)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back")
            StepBar(count: steps.count, index: steps.firstIndex(of: step) ?? 0)
                .frame(maxWidth: .infinity)
                .opacity(steps.count > 1 ? 1 : 0)
            // The mark again, for the admin's 7 taps.
            Button(action: onMark) {
                WaypointMark(size: 22)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 8)
        .frame(height: 52)
    }

    // MARK: Steps

    @ViewBuilder private var stepView: some View {
        switch step {
        case .invite: inviteStep
        case .name: nameStep
        case .email: emailStep
        case .code: codeStep
        case .admin: adminStep
        }
    }

    private var inviteStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            heading("Join Waypoint", "Enter the invite code you were sent. It has 8 letters and numbers, like ABCD-EFGH.")
            if let note { noteBox(note) }
            CodeTiles(text: $invite, length: 8, split: 4, dash: true, mark: inviteMark, shake: shake, numeric: false,
                      focus: $focus, field: .invite, label: "Invite code")
            if busy {
                status("Checking the code…", icon: nil, color: IntroInk.dim)
            } else if inviteMark == .good {
                status("Code accepted", icon: "checkmark.circle.fill", color: IntroInk.ok)
            }
            if let message { messageBox(message) }
            Button(inviteMark == .good ? "Continue" : busy ? "Checking…" : "Check code") {
                if inviteMark == .good { go(.name) } else { Task { await checkInvite() } }
            }
            .buttonStyle(IntroButtonStyle(.primary))
            .disabled(busy || (inviteMark != .good && invite.count < 8))
            Text("You can paste the whole invite message: the code is picked out of it. No code? Ask the person who invited you.")
                .font(.footnote).foregroundStyle(IntroInk.faint)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                Button("I already have an account") { switchMode(join: false, to: .email) }
                    .buttonStyle(IntroButtonStyle(.plain))
                helpLink
            }
        }
    }

    private var nameStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            heading("What should we call you?", "Your name shows on the requests you post and the loads you share.")
            TextField("", text: $name, prompt: Text("Your name").foregroundStyle(IntroInk.faint))
                .textContentType(.name)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.continue)
                .focused($focus, equals: .name)
                .onSubmit { if nameReady { nameDone() } }
                .introField(focused: focus == .name)
            if let message { messageBox(message) }
            Button("Continue") { nameDone() }
                .buttonStyle(IntroButtonStyle(.primary))
                .disabled(!nameReady)
        }
    }

    private var emailStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            if joining {
                heading("Your personal email",
                        "Use one you'll keep, like Gmail or iCloud, not a work email. We'll send a 6-digit code to sign in. No password needed.")
            } else {
                heading("Welcome back", "Enter the personal email you joined with. We'll send a 6-digit code. No password needed.")
            }
            TextField("", text: $email, prompt: Text("you@gmail.com").foregroundStyle(IntroInk.faint))
                .keyboardType(.emailAddress)
                .textContentType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.send)
                .focused($focus, equals: .email)
                .onSubmit { if emailReady { Task { await start() } } }
                .introField(focused: focus == .email)
            if let message { messageBox(message) }
            Button(busy ? "Sending…" : "Send code") { Task { await start() } }
                .buttonStyle(IntroButtonStyle(.primary))
                .disabled(busy || !emailReady)
            VStack(spacing: 0) {
                if !joining {
                    Button("New here? Join with an invite code") { switchMode(join: true, to: .invite) }
                        .buttonStyle(IntroButtonStyle(.plain))
                }
                helpLink
            }
        }
    }

    private var codeStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Check your email").font(.title.weight(.bold)).foregroundStyle(IntroInk.ink)
                Group {
                    if cleanEmail.isEmpty {
                        Text("We sent a 6-digit code to your email. It works for 15 minutes. Check junk if you don't see it.")
                    } else {
                        Text("We sent a 6-digit code to **\(cleanEmail)**. It works for 15 minutes. Check junk if you don't see it.")
                    }
                }
                .font(.body).foregroundStyle(IntroInk.dim)
                .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            CodeTiles(text: $code, length: 6, split: 3, dash: false, mark: codeMark, shake: shake, numeric: true,
                      focus: $focus, field: .code, label: "6-digit code")
            if busy { status("Checking…", icon: nil, color: IntroInk.dim) }
            if let message { messageBox(message) }
            Button(busy ? "Checking…" : isNew ? "Create my account" : "Sign in") { Task { await verify() } }
                .buttonStyle(IntroButtonStyle(.primary))
                .disabled(busy || code.count != 6)
            VStack(spacing: 0) {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    let left = sentAt.map { 30 - Int(ctx.date.timeIntervalSince($0)) } ?? 0
                    Button(left > 0 ? "Send a new code in \(left) s" : "Send a new code") { Task { await start(again: true) } }
                        .buttonStyle(IntroButtonStyle(.plain))
                        .disabled(left > 0 || busy)
                }
                Button("Use a different email") { go(.email) }
                    .buttonStyle(IntroButtonStyle(.plain))
                helpLink
            }
        }
    }

    private var adminStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            heading("Admin", "Enter the admin password.")
            SecureField("", text: $password, prompt: Text("Password").foregroundStyle(IntroInk.faint))
                .textContentType(.password)
                .submitLabel(.go)
                .focused($focus, equals: .admin)
                .onSubmit { if !password.isEmpty { Task { await adminIn() } } }
                .introField(focused: focus == .admin)
                .modifier(Shake(amount: CGFloat(shake)))
            if let message { messageBox(message) }
            Button(busy ? "Checking…" : "Sign in") { Task { await adminIn() } }
                .buttonStyle(IntroButtonStyle(.primary))
                .disabled(busy || password.isEmpty)
        }
    }

    // MARK: Pieces

    private func heading(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title.weight(.bold)).foregroundStyle(IntroInk.ink)
            Text(text).font(.body).foregroundStyle(IntroInk.dim)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func status(_ text: String, icon: String?, color: Color) -> some View {
        HStack(spacing: 7) {
            if let icon { Image(systemName: icon) } else { ProgressView().controlSize(.small).tint(IntroInk.dim) }
            Text(text)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(color)
        .transition(.opacity)
    }

    private func messageBox(_ text: String) -> some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.circle.fill")
        }
        .font(.subheadline)
        .foregroundStyle(IntroInk.warn)
        .padding(.horizontal, 14).padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(IntroInk.warn.opacity(0.13), in: .rect(cornerRadius: 12, style: .continuous))
    }

    private func noteBox(_ text: String) -> some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "info.circle.fill")
        }
        .font(.subheadline)
        .foregroundStyle(IntroInk.ink)
        .padding(.horizontal, 14).padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(IntroInk.sunken, in: .rect(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(IntroInk.edge))
    }

    private var helpLink: some View {
        Button("Need help?", action: onHelp)
            .buttonStyle(IntroButtonStyle(.plain))
    }

    // MARK: Moving between steps

    private func next(after s: Step) -> Step {
        let order = steps
        if let i = order.firstIndex(of: s), i + 1 < order.count { return order[i + 1] }
        return s
    }

    private func go(_ s: Step) {
        let order = steps
        forward = (order.firstIndex(of: s) ?? 0) >= (order.firstIndex(of: step) ?? 0)
        message = nil
        // The direction first, so the step that leaves slides the right way; then the change.
        DispatchQueue.main.async {
            withAnimation(.wpSpring) {
                note = nil
                step = s
            }
            focusSoon(s)
        }
    }

    /// Join ↔ Sign in, keeping the email typed so far.
    private func switchMode(join: Bool, to s: Step, note text: String? = nil) {
        forward = true
        focus = nil
        message = nil
        DispatchQueue.main.async {
            withAnimation(.wpSpring) {
                joining = join
                step = s
                note = text
            }
            focusSoon(s)
        }
    }

    private func back() {
        focus = nil
        let order = steps
        guard step != .admin, let i = order.firstIndex(of: step), i > 0 else {
            onClose()
            return
        }
        go(order[i - 1])
    }

    private func focusSoon(_ s: Step) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(420))
            if step == s, welcome == nil { focus = s }
        }
    }

    private func nameDone() {
        focus = nil
        go(next(after: .name))
    }

    /// An invite code from whatever was typed or pasted: the code itself, "abcd efgh", the invite link
    /// (…/?invite=ABCD-EFGH) or the whole invite message. Capitals and numbers only, 8 at most.
    /// The website's inviteFrom does the same steps.
    static func cleanInvite(_ raw: String) -> String {
        var s = raw
        if let r = s.range(of: "invite=", options: .caseInsensitive) {
            s = String(s[r.upperBound...].prefix { !$0.isWhitespace && $0 != "&" && $0 != "#" })
            s = s.removingPercentEncoding ?? s // "ABCD%2DEFGH" read as ABCD2DEF
        } else if s.count > 9 {
            // A message: the word that looks like a code: ABCD-EFGH, or 8 of the letters and numbers codes are made
            // of (no I, L, O, 0 or 1, so WAYPOINT isn't one; a code with no number in it was missed before).
            let plain = { (c: Character) in c.isASCII && (c.isLetter || c.isNumber) }
            let words = s.split { $0.isWhitespace || ",;:()\"'.!?<>".contains($0) }
            let code = words.first { w in
                let parts = w.split(separator: "-", omittingEmptySubsequences: false)
                return parts.count == 2 && parts.allSatisfy { $0.count == 4 && $0.allSatisfy(plain) }
            } ?? words.first { w in w.count == 8 && w.allSatisfy { "ABCDEFGHJKMNPQRSTUVWXYZ23456789".contains($0) } }
            if let code { s = String(code) }
        }
        return String(s.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(8))
    }

    // MARK: Talking to the server

    private func checkInvite() async {
        let c = invite
        guard c.count == 8, !busy else { return }
        checkedInvite = c
        busy = true
        message = nil
        do {
            struct Reply: Decodable { let ok: Bool? }
            let _: Reply = try await API.shared.send("api/auth/invite", body: ["invite": c])
            busy = false
            guard invite == c else { return }
            withAnimation(.wpSpring) { inviteMark = .good }
            Haptic.success()
            focus = nil
            try? await Task.sleep(for: .milliseconds(900))
            if step == .invite, inviteMark == .good, invite == c { go(.name) }
        } catch {
            busy = false
            guard invite == c else { return }
            // A wrong code turns the tiles red; "too many tries" or no signal is only said in words.
            if let e = error as? APIError, e.status == 400 || e.status == 403 {
                withAnimation(.wpSpring) { inviteMark = .bad }
                withAnimation(.linear(duration: 0.4)) { shake += 1 }
            }
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            message = error.localizedDescription
        }
    }

    private func start(again: Bool = false) async {
        guard emailReady, !busy else { return }
        busy = true
        message = nil
        do {
            var body: [String: Any] = ["email": cleanEmail]
            if joining, invite.count == 8 { body["invite"] = invite }
            let r: StartReply = try await API.shared.send("api/auth/start", body: body)
            busy = false
            if r.needsInvite == true {
                // A new address and no invite code yet: join instead.
                invite = ""
                inviteMark = .none
                checkedInvite = ""
                switchMode(join: true, to: .invite,
                           note: "There's no Waypoint account for \(cleanEmail) yet. Enter your invite code to join.")
                return
            }
            isNew = r.needsName ?? false
            sentAt = Date()
            code = ""
            codeMark = .none
            triedCode = ""
            if again {
                Haptic.success()
                focus = .code
            } else {
                go(next(after: .email))
            }
        } catch {
            busy = false
            message = error.localizedDescription
        }
    }

    private func verify() async {
        let c = code
        guard c.count == 6, !busy else { return }
        triedCode = c
        busy = true
        message = nil
        do {
            let r: VerifyReply = try await API.shared.send("api/auth/verify", body: [
                "email": cleanEmail, "code": c, "name": name.trimmingCharacters(in: .whitespaces), "invite": invite,
            ])
            busy = false
            if r.needsPersonal == true {
                message = "This account still uses a work email. Open Waypoint in Safari once to switch it to your personal email, then sign in here."
                return
            }
            introSeen = true
            guard let u = r.user else {
                await app.check()
                return
            }
            if isNew {
                focus = nil
                withAnimation(.easeOut(duration: 0.35)) { welcome = u }
            } else {
                app.signedIn(u)
            }
        } catch {
            busy = false
            withAnimation(.wpSpring) { codeMark = .bad }
            withAnimation(.linear(duration: 0.4)) { shake += 1 }
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            message = error.localizedDescription
        }
    }

    private func adminIn() async {
        guard !password.isEmpty, !busy else { return }
        busy = true
        message = nil
        do {
            let _: Me = try await API.shared.send("api/auth/admin", body: ["password": password])
            password = ""
            busy = false
            await app.check()
        } catch {
            busy = false
            withAnimation(.linear(duration: 0.4)) { shake += 1 }
            message = error.localizedDescription
        }
    }
}

/// Where you are in Join or Sign in: one short bar per step.
private struct StepBar: View {
    let count: Int
    let index: Int

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(i <= index ? IntroInk.ink : Color.white.opacity(0.14))
                    .frame(height: 4)
            }
        }
        .frame(maxWidth: 220)
        .animation(.wpSpring, value: index)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(index + 1) of \(count)")
    }
}

// MARK: - Code tiles

/// Letter tiles over a hidden text box, so typing, pasting (press and hold) and iPhone's code suggestion from Mail or
/// Messages all work: one tile per character, a blue edge on the next one, letters that flip in as they're typed,
/// green when the code is right and red, with a shake, when it isn't.
private struct CodeTiles: View {
    @Binding var text: String
    let length: Int
    /// A gap after this many tiles (with a dash when `dash`).
    let split: Int
    var dash = false
    var mark: AuthFlowView.Mark = .none
    var shake = 0
    var numeric = false
    let focus: FocusState<AuthFlowView.Step?>.Binding
    let field: AuthFlowView.Step
    let label: String
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let chars = Array(text)
        let focused = focus.wrappedValue == field
        ZStack {
            // Tiny letters, so a tap anywhere puts the cursor at the end.
            TextField("", text: $text)
                .font(.system(size: 1))
                .keyboardType(numeric ? .numberPad : .asciiCapable)
                .textContentType(numeric ? .oneTimeCode : nil)
                .textInputAutocapitalization(numeric ? .never : .characters)
                .autocorrectionDisabled()
                .focused(focus, equals: field)
                .foregroundStyle(.clear)
                .tint(.clear)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel(label)
            HStack(spacing: numeric ? 8 : 6) {
                ForEach(0..<length, id: \.self) { i in
                    if i == split && split > 0 {
                        if dash {
                            Capsule().fill(IntroInk.faint).frame(width: 10, height: 2.5)
                        } else {
                            Color.clear.frame(width: 4, height: 1)
                        }
                    }
                    tile(i < chars.count ? chars[i] : nil, index: i,
                         current: focused && mark == .none && chars.count < length && i == chars.count)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .modifier(Shake(amount: CGFloat(shake)))
        }
        .frame(height: numeric ? 64 : 54)
    }

    private func tile(_ ch: Character?, index i: Int, current: Bool) -> some View {
        let ink: Color = mark == .good ? IntroInk.ok : mark == .bad ? IntroInk.bad : IntroInk.ink
        let fill: Color = mark == .good ? IntroInk.ok.opacity(0.14) : mark == .bad ? IntroInk.bad.opacity(0.12)
            : ch == nil ? IntroInk.sunken : IntroInk.raised
        let edge: Color = mark == .good ? IntroInk.ok : mark == .bad ? IntroInk.bad
            : current ? IntroInk.blue : ch == nil ? IntroInk.edge : Color.white.opacity(0.16)
        return ZStack {
            if let ch {
                Text(String(ch))
                    .id(ch)
                    .transition(still ? .opacity : .flap)
            } else if current {
                RoundedRectangle(cornerRadius: 1).fill(IntroInk.blue).frame(width: 2, height: numeric ? 26 : 22)
            }
        }
        .font(.system(size: numeric ? 28 : 22, weight: .semibold, design: .monospaced))
        .foregroundStyle(ink)
        .frame(maxWidth: numeric ? 50 : 40)
        .frame(height: numeric ? 64 : 54)
        .background(fill, in: .rect(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(edge, lineWidth: current || mark != .none ? 1.5 : 1))
        .animation(still ? .easeOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 0.78), value: ch)
        .animation(.easeOut(duration: 0.25).delay(mark == .good ? Double(i) * 0.045 : 0), value: mark)
    }
}

/// Side to side twice, for a wrong code or password.
private struct Shake: GeometryEffect {
    var amount: CGFloat
    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 8 * sin(amount * .pi * 4), y: 0))
    }
}

// MARK: - You're cleared

/// The welcome for a new account: a boarding pass with your name whose status turns over from STANDBY to CLEARED.
private struct ClearedMoment: View {
    let user: User
    let done: () -> Void
    @State private var step = 0
    @State private var top: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var still

    private var first: String? {
        user.name?.split(separator: " ").first.map(String.init)
    }

    var body: some View {
        let cleared = step >= 2
        ZStack {
            RadialGradient(colors: [IntroInk.ok.opacity(cleared ? 0.20 : 0), .clear],
                           center: UnitPoint(x: 0.5, y: 0.35), startRadius: 0, endRadius: 420)
                .ignoresSafeArea()
            VStack(spacing: 28) {
                Spacer(minLength: 0)
                pass(cleared: cleared)
                VStack(spacing: 8) {
                    Text("You're cleared").font(.largeTitle.weight(.bold)).foregroundStyle(IntroInk.ink)
                    Text("Welcome to Waypoint\(first.map { ", \($0)" } ?? ""). Add your first trip and its backups, and Waypoint keeps an eye on them for you.")
                        .font(.body).foregroundStyle(IntroInk.dim)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .opacity(cleared ? 1 : 0)
                .offset(y: cleared ? 0 : 10)
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                Button("Let's go", action: done)
                    .buttonStyle(IntroButtonStyle(.primary, shine: cleared))
                    .opacity(cleared ? 1 : 0)
                    .disabled(!cleared)
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, 24)
            .padding(.bottom, 10)
        }
        .task {
            if still {
                step = 2
                return
            }
            try? await Task.sleep(for: .milliseconds(80))
            withAnimation(.spring(duration: 0.7, bounce: 0.22)) { step = 1 }
            try? await Task.sleep(for: .milliseconds(1100))
            withAnimation(.wpSpring) { step = 2 }
            Haptic.success()
        }
    }

    private func pass(cleared: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    HStack(spacing: 6) {
                        WaypointMark(size: 18)
                        Text("WAYPOINT").font(.system(size: 13, weight: .bold)).kerning(2.6).foregroundStyle(IntroInk.ink)
                    }
                    Spacer()
                    Text("Boarding pass").font(.system(size: 13, weight: .medium)).foregroundStyle(IntroInk.dim)
                }
                item("Passenger", (user.name ?? "New member").uppercased(), size: 20)
                HStack(alignment: .bottom) {
                    item("From", "HERE", size: 24)
                    Spacer()
                    Image(systemName: "airplane").font(.system(size: 16, weight: .semibold)).foregroundStyle(IntroInk.faint)
                        .padding(.bottom, 6)
                    Spacer()
                    item("To", "ANYWHERE", size: 24, trailing: true)
                }
            }
            .padding(20)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { top = $0 }
            Line()
                .stroke(Color.white.opacity(0.16), style: StrokeStyle(lineWidth: 1.5, dash: [5, 5]))
                .frame(height: 1)
                .padding(.horizontal, 22)
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Status").font(.system(size: 13, weight: .medium)).foregroundStyle(IntroInk.dim)
                    HStack(spacing: 7) {
                        Circle().fill(cleared ? IntroInk.ok : IntroInk.gold).frame(width: 8, height: 8)
                            .pulseRing(cleared ? 1 : 0, color: IntroInk.ok)
                        FlapText(cleared ? "CLEARED" : "STANDBY")
                            .font(.system(size: 22, weight: .bold, design: .monospaced))
                            .foregroundStyle(cleared ? IntroInk.ok : IntroInk.gold)
                    }
                }
                Spacer()
                item("Seat", cleared ? "1A" : "--", size: 22, trailing: true)
            }
            .padding(20)
        }
        .frame(maxWidth: 360)
        .background(IntroInk.card, in: PassShape(notch: top))
        .overlay(PassShape(notch: top).stroke(cleared ? IntroInk.ok.opacity(0.45) : Color.white.opacity(0.10), lineWidth: 1))
        .shadow(color: cleared ? IntroInk.ok.opacity(0.22) : .black.opacity(0.4), radius: 30, y: 16)
        .scaleEffect(step >= 1 ? 1 : 0.9)
        .rotation3DEffect(.degrees(step >= 1 ? 0 : 16), axis: (x: 1, y: 0, z: 0))
        .opacity(step >= 1 ? 1 : 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(cleared ? "Boarding pass: status cleared" : "Boarding pass: status standby")
    }

    private func item(_ label: String, _ value: String, size: CGFloat, trailing: Bool = false) -> some View {
        VStack(alignment: trailing ? .trailing : .leading, spacing: 4) {
            Text(label).font(.system(size: 13, weight: .medium)).foregroundStyle(IntroInk.dim)
            FlapText(value)
                .font(.system(size: size, weight: .bold, design: .monospaced))
                .foregroundStyle(IntroInk.ink)
        }
    }
}

/// The boarding pass: a rounded card with a half-circle cut out of each side where the tear-off part starts.
private struct PassShape: Shape {
    var notch: CGFloat

    func path(in r: CGRect) -> Path {
        let card = Path(roundedRect: r, cornerRadius: 24, style: .continuous)
        guard notch > 0 else { return card }
        var cuts = Path()
        cuts.addEllipse(in: CGRect(x: r.minX - 12, y: r.minY + notch - 12, width: 24, height: 24))
        cuts.addEllipse(in: CGRect(x: r.maxX - 12, y: r.minY + notch - 12, width: 24, height: 24))
        return card.subtracting(cuts)
    }
}

private struct Line: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.midY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
        return p
    }
}

// MARK: - Help before signing in

/// Help from the intro or a sign-in step: what Waypoint is in three lines, the public questions and a message form
/// (answered by email).
private struct SignInHelp: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Invitation only: new accounts need an invite code.", systemImage: "envelope")
                        Label("No passwords: a 6-digit code to your personal email.", systemImage: "key")
                        Label("Waypoint never logs in to your employee travel site. It only links to it.", systemImage: "hand.raised")
                    }
                    .font(.subheadline)
                    PublicHelpSection()
                    Text("Standby estimates are estimates, not load data. Waypoint is an independent tool and isn't affiliated with any airline.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding(20)
            }
            .navigationTitle("Help")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                    .sharedBackgroundVisibility(.hidden)
            }
        }
    }
}

// MARK: - The split-flap departures board (a copy of the website's DepartureBoard)

private let boardCities = ["LONDON", "PARIS", "TOKYO", "ROME", "ATHENS", "LISBON", "SEOUL", "HONOLULU", "CANCUN", "SYDNEY",
                           "AMSTERDAM", "BARCELONA", "DUBLIN", "REYKJAVIK", "NAPLES", "NICE", "CAPE TOWN", "LIMA", "SAN JUAN", "MADRID",
                           "MUNICH", "ZURICH", "OSLO", "SANTIAGO", "ARUBA", "NASSAU", "BOGOTA", "COPENHAGN", "ISTANBUL", "VENICE"]
private let boardTimes = ["07:15", "09:40", "12:05", "15:30", "18:50"]
private let flapChars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")

private struct BoardRow: Equatable {
    var time: String
    var city: String
    var flight: String
    var status: String // STANDBY, BOARDING, CLEARED
    var seat: String
}

struct DepartureBoard: View {
    /// Rows move along only while this is true (the intro's first page is on screen).
    private let running: Bool
    @State private var rows: [BoardRow] = DepartureBoard.firstRows()
    @State private var step = 0
    @Environment(\.accessibilityReduceMotion) private var still
    private let gold = Color(red: 1, green: 0.79, blue: 0.30)

    init(running: Bool = true) { self.running = running }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("DEPARTURES", systemImage: "airplane.departure")
                    .font(.system(size: 12, weight: .semibold)).kerning(2).foregroundStyle(gold)
                Spacer()
                TimelineView(.periodic(from: .now, by: running ? 1 : 3600)) { ctx in
                    let c = Calendar.current.dateComponents([.hour, .minute, .second], from: ctx.date)
                    HStack(spacing: 0) {
                        Text(String(format: "%02d", c.hour ?? 0))
                        Text(":").opacity((c.second ?? 0) % 2 == 0 ? 1 : 0.25)
                        Text(String(format: "%02d", c.minute ?? 0))
                    }
                    .font(.system(size: 15, weight: .semibold).monospacedDigit())
                    .foregroundStyle(IntroInk.ink)
                }
            }
            .padding(.horizontal, 4).padding(.bottom, 10)
            HStack(spacing: 8) {
                Text("TIME").frame(width: 78, alignment: .leading)
                Text("DESTINATION").frame(maxWidth: .infinity, alignment: .leading)
                Text("STATUS")
            }
            .font(.system(size: 10, weight: .semibold)).kerning(1.4)
            .foregroundStyle(Color(red: 0.498, green: 0.518, blue: 0.557))   // #7F848E
            .padding(.horizontal, 3).padding(.bottom, 6)
            ForEach(rows.indices, id: \.self) { i in
                let r = rows[i]
                HStack(spacing: 8) {
                    HStack(spacing: 2) {
                        FlapWord(text: String(r.time.prefix(2)), length: 2)
                        Text(":").font(.system(size: 15, weight: .bold)).foregroundStyle(IntroInk.faint)
                        FlapWord(text: String(r.time.suffix(2)), length: 2)
                    }
                    .frame(width: 78, alignment: .leading)
                    VStack(alignment: .leading, spacing: 3) {
                        FlapWord(text: r.city, length: 9)
                        Text(r.flight).font(.system(size: 10, weight: .medium)).kerning(0.8)
                            .foregroundStyle(IntroInk.faint)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    statusBadge(r)
                }
                .padding(.vertical, 6).padding(.horizontal, 3)
                .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1) }
            }
        }
        .padding(.horizontal, 8).padding(.top, 12).padding(.bottom, 6)
        .frame(maxWidth: 400)
        .background(LinearGradient(colors: [Color(red: 0.090, green: 0.098, blue: 0.118), Color(red: 0.067, green: 0.075, blue: 0.094)],
                                   startPoint: .top, endPoint: .bottom), in: .rect(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(Color.white.opacity(0.08), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 30, y: 24)
        .accessibilityHidden(true)
        .task(id: running) {
            guard running, !still else { return }
            // Every 1.6 s move one row along: STANDBY → BOARDING → CLEARED → a new flight. 15 steps (24 s: each row
            // goes round once), then the board rests, so nothing moves on and on; coming back to the page plays it again.
            for _ in 0..<15 {
                try? await Task.sleep(for: .milliseconds(1600))
                guard !Task.isCancelled else { return }
                let i = step % rows.count
                step += 1
                var r = rows[i]
                switch r.status {
                case "STANDBY": r.status = "BOARDING"
                case "BOARDING": r.status = "CLEARED"; r.seat = DepartureBoard.seat()
                default:
                    r.city = DepartureBoard.city(avoiding: rows.map(\.city))
                    r.flight = DepartureBoard.flight()
                    r.status = "STANDBY"
                }
                withAnimation(.easeInOut(duration: 0.35)) { rows[i] = r }
            }
        }
    }

    private func statusBadge(_ r: BoardRow) -> some View {
        let color: Color = r.status == "CLEARED" ? Color(red: 0.44, green: 0.83, blue: 0.60)
            : r.status == "BOARDING" ? Color(red: 0.44, green: 0.71, blue: 1) : gold
        return VStack(alignment: .trailing, spacing: 2) {
            Text(r.status == "CLEARED" ? "CLEARED" : r.status == "BOARDING" ? "BOARDING" : "STANDBY")
                .font(.system(size: 11, weight: .bold)).kerning(0.9)
                .fixedSize()
                .padding(.horizontal, 7).padding(.vertical, 4)
                .foregroundStyle(color)
                .background(color.opacity(0.13), in: .capsule)
            if r.status == "CLEARED" {
                Text("Seat \(r.seat)").font(.system(size: 10, weight: .semibold)).foregroundStyle(color)
            }
        }
        .frame(minWidth: 76, alignment: .trailing)
    }

    fileprivate static func firstRows() -> [BoardRow] {
        var used: [String] = []
        return boardTimes.enumerated().map { i, t in
            let c = city(avoiding: used); used.append(c)
            return BoardRow(time: t, city: c, flight: flight(), status: ["CLEARED", "BOARDING", "STANDBY", "STANDBY", "STANDBY"][i], seat: seat())
        }
    }
    static func city(avoiding used: [String]) -> String { boardCities.filter { !used.contains($0) }.randomElement() ?? "LONDON" }
    static func flight() -> String { "DL\(Int.random(in: 100...2899))" }
    static func seat() -> String { "\(Int.random(in: 8...37))\("ABCDEF".randomElement()!)" }
}

/// A word on the board: one tile per letter.
private struct FlapWord: View {
    let text: String
    let length: Int
    var body: some View {
        let chars = Array(text.padding(toLength: length, withPad: " ", startingAt: 0).prefix(length))
        HStack(spacing: 2) {
            ForEach(0..<length, id: \.self) { i in FlapTile(ch: chars[i], delay: Double(i) * 0.035) }
        }
    }
}

/// One tile. When its letter changes it riffles through a few others first, like a real board.
private struct FlapTile: View {
    let ch: Character
    let delay: Double
    @State private var shown: Character = " "
    @State private var flips = 0
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ZStack {
            // Neutral grey halves on the board black (the website's .flap; they were navy).
            VStack(spacing: 0) {
                Color(red: 0.153, green: 0.165, blue: 0.192)   // #272A31
                Color(red: 0.125, green: 0.137, blue: 0.161)   // #202329
            }
            Text(String(shown))
                .font(.system(size: 15, weight: .bold, design: .monospaced))
                .foregroundStyle(Color(red: 0.957, green: 0.961, blue: 0.969))   // #F4F5F7
                .id(flips)
                .transition(.asymmetric(insertion: .modifier(active: FlipIn(angle: 80), identity: FlipIn(angle: 0)), removal: .identity))
            Rectangle().fill(.black.opacity(0.55)).frame(height: 1)
        }
        .frame(width: 16, height: 23)
        .clipShape(.rect(cornerRadius: 3))
        .onAppear { shown = ch }
        .onChange(of: ch) { _, new in
            guard !still else { shown = new; return }
            Task {
                try? await Task.sleep(for: .seconds(delay))
                let steps = Int.random(in: 3...6)
                for k in 0..<steps {
                    withAnimation(.easeOut(duration: 0.12)) {
                        shown = k == steps - 1 ? new : flapChars.randomElement()!
                        flips += 1
                    }
                    try? await Task.sleep(for: .milliseconds(70))
                }
            }
        }
    }
}

private struct FlipIn: ViewModifier {
    let angle: Double
    func body(content: Content) -> some View {
        content.rotation3DEffect(.degrees(angle), axis: (x: 1, y: 0, z: 0)).opacity(angle > 0 ? 0.4 : 1)
    }
}
