import SwiftUI

/// Same sign-in as the website: personal email → (invite code for new people) → 6-digit code.
/// Tap the logo 7 times for the admin password.
struct SignInView: View {
    @EnvironmentObject private var app: AppState

    enum Step { case email, invite, code, admin }
    @State private var step: Step = .email
    @AppStorage("wp.email") private var email = ""
    @State private var invite = ""
    @State private var code = ""
    @State private var name = ""
    @State private var needsName = false
    @State private var password = ""
    @State private var busy = false
    @State private var message: String?
    @State private var taps: [Date] = []

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.03, green: 0.05, blue: 0.10), Color(red: 0.06, green: 0.12, blue: 0.26)],
                           startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            ScrollView {
                VStack(spacing: 28) {
                    hero
                    form
                        .padding(22)
                        .glassEffect(.regular, in: .rect(cornerRadius: 28))
                }
                .padding(.horizontal, 20)
                .padding(.top, 60)
                .padding(.bottom, 40)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .preferredColorScheme(.dark)
    }

    private var hero: some View {
        VStack(spacing: 10) {
            Button { secretTap() } label: {
                Image(systemName: "airplane.departure")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 76, height: 76)
                    .glassEffect(.regular.tint(.accentColor.opacity(0.5)), in: .circle)
            }
            .buttonStyle(.plain)
            Text("WAYPOINT").font(.system(size: 30, weight: .heavy)).kerning(6).foregroundStyle(.white)
            Text("Your seat is out there.").font(.title3.weight(.semibold)).foregroundStyle(.white.opacity(0.9))
            Text("Plan trips, track flights, share loads with crew.").font(.subheadline).foregroundStyle(.white.opacity(0.6))
        }
    }

    @ViewBuilder private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch step {
            case .email:
                title("Welcome", "Use your personal email (like Gmail or iCloud). We'll send a 6-digit code.")
                field("you@gmail.com", text: $email, keyboard: .emailAddress)
                    .textContentType(.emailAddress)
                primary(busy ? "Sending…" : "Continue", disabled: email.trimmingCharacters(in: .whitespaces).isEmpty) { await start() }
                Text("New here? You'll need an invite code from the admin.").font(.footnote).foregroundStyle(.secondary)
            case .invite:
                title("Enter your invite code", "Waypoint is invite-only. Enter the code the admin gave you (like ABCD-EFGH). You only need it once.")
                field("ABCD-EFGH", text: $invite, keyboard: .asciiCapable)
                    .textInputAutocapitalization(.characters)
                    .font(.title2.monospaced())
                primary(busy ? "Sending…" : "Continue", disabled: invite.filter(\.isLetter).count + invite.filter(\.isNumber).count < 8) { await start() }
                secondary("Use a different email") { step = .email }
            case .code:
                title("Check your email", "We sent a code to \(email). It works for 15 minutes. Check junk if you don't see it.")
                field("••••••", text: $code, keyboard: .numberPad)
                    .textContentType(.oneTimeCode)
                    .font(.title.monospaced())
                if needsName { field("Your name (shown on requests)", text: $name, keyboard: .default) }
                primary(busy ? "Checking…" : "Sign in", disabled: code.count != 6 || (needsName && name.trimmingCharacters(in: .whitespaces).isEmpty)) { await verify() }
                secondary("Use a different email") { step = .email }
            case .admin:
                title("Admin", "Enter the admin password.")
                SecureField("Password", text: $password)
                    .padding(.horizontal, 16).frame(height: 52)
                    .background(.white.opacity(0.08), in: .rect(cornerRadius: 14))
                primary(busy ? "Checking…" : "Sign in", disabled: password.isEmpty) { await adminIn() }
                secondary("Back") { step = .email; password = "" }
            }
            if let message {
                Text(message).font(.callout).foregroundStyle(Theme.bad)
            }
        }
        .onChange(of: code) { _, v in code = String(v.filter(\.isNumber).prefix(6)) }
    }

    private func title(_ t: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(t).font(.title2.weight(.bold))
            Text(sub).font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private func field(_ placeholder: String, text: Binding<String>, keyboard: UIKeyboardType) -> some View {
        TextField(placeholder, text: text)
            .keyboardType(keyboard)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .padding(.horizontal, 16).frame(height: 52)
            .background(.white.opacity(0.08), in: .rect(cornerRadius: 14))
    }

    private func primary(_ label: String, disabled: Bool, action: @escaping () async -> Void) -> some View {
        Button {
            Task { busy = true; message = nil; await action(); busy = false }
        } label: {
            Text(label).font(.headline).frame(maxWidth: .infinity).frame(height: 30)
        }
        .buttonStyle(.glassProminent)
        .disabled(disabled || busy)
    }

    private func secondary(_ label: String, action: @escaping () -> Void) -> some View {
        Button(label) { message = nil; action() }.frame(maxWidth: .infinity).font(.subheadline)
    }

    private func secretTap() {
        let now = Date()
        taps = taps.filter { now.timeIntervalSince($0) < 4 } + [now]
        if taps.count >= 7 { taps = []; message = nil; step = .admin }
    }

    private func start() async {
        do {
            var body: [String: Any] = ["email": email.trimmingCharacters(in: .whitespaces).lowercased()]
            if step == .invite || !invite.isEmpty { body["invite"] = invite }
            let r: StartReply = try await API.shared.send("api/auth/start", body: body)
            if r.needsInvite == true { step = .invite; return }
            needsName = r.needsName ?? false
            code = ""
            step = .code
        } catch { message = error.localizedDescription }
    }

    private func verify() async {
        do {
            let r: VerifyReply = try await API.shared.send("api/auth/verify", body: [
                "email": email.trimmingCharacters(in: .whitespaces).lowercased(), "code": code, "name": name, "invite": invite,
            ])
            if r.needsPersonal == true {
                message = "This account still uses a work email. Open Waypoint in Safari once to switch it to your personal email, then sign in here."
                return
            }
            if let u = r.user { app.signedIn(u) } else { await app.check() }
        } catch { message = error.localizedDescription }
    }

    private func adminIn() async {
        do {
            let _: Me = try await API.shared.send("api/auth/admin", body: ["password": password])
            password = ""
            await app.check()
        } catch { message = error.localizedDescription }
    }
}
