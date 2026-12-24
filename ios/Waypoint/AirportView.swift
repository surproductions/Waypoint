import SwiftUI
import UIKit

// At the airport (Dec 2026, phase 3 of the design plan): Home's board as one big screen to keep open at the gate. The
// gate in large letters, what to do now, the seats, and the backup if you don't get on. The screen stays awake while
// you wait (not once you're in the air). Opened from the board's "At the airport? Keep this on screen"; DayBoard draws
// it in its airport mode, so the words are the board's own (DayRules). The website's AirportView is the same screen.

/// The backup line at the bottom: "If you don't get on · B · DL200, 8:05 PM, gate B14".
struct AirportBackup {
    let letter: String
    let line: String
    let ref: FlightRef
}

struct AirportScreen: View {
    let card: DayCard
    let words: String
    let spoken: String
    let title: String
    let clock: BoardClock?
    let seat: SeatFlight
    let got: Bool
    /// In the air, or it has left and nobody said yet: no Check loads, and the screen may sleep again.
    let flying: Bool
    /// "Gate", "Arrives at gate", "Terminal"…; nil when there's nothing to show (no plans left).
    let gateLabel: String?
    let gate: String?
    let gateWas: String?
    let backup: AirportBackup?
    let adding: Bool
    let error: String?
    let onClose: () -> Void
    let onOpen: () -> Void
    let onGot: () -> Void
    let onNot: () -> Void
    let onAdd: (DayCard.Add) -> Void
    let onFind: (DayCard.Find) -> Void
    let onBackup: () -> Void

    @Environment(\.accessibilityReduceMotion) private var still
    @ScaledMetric(relativeTo: .title) private var bigBase: CGFloat = 36
    @ScaledMetric(relativeTo: .body) private var textBase: CGFloat = 18

    var body: some View {
        GeometryReader { g in
            let short = g.size.height < 700
            ScrollView {
                VStack(alignment: .leading, spacing: short ? 16 : 26) {
                    top
                    if let gateLabel { gateBlock(gateLabel, width: g.size.width - 40, short: short) }
                    say(short)
                    if card.line != .none {
                        SeatAnswer(flight: seat, got: got, board: true, plain: card.line == .plain)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Spacer(minLength: 0)
                    foot(short)
                }
                .padding(.horizontal, 20)
                .padding(.top, short ? 8 : 12)
                .padding(.bottom, short ? 10 : 16)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
                .frame(minHeight: g.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .foregroundStyle(Theme.boardInk)
        .background(Theme.board.ignoresSafeArea())
        .overlay { ClearedOver(airport: true) }
        .preferredColorScheme(.dark)
        .animation(still ? nil : .easeOut(duration: 0.42), value: words)
        .onAppear { HomeMoments.shared.airport = true; awake(!flying) }
        .onChange(of: flying) { _, f in awake(!f) }
        .onDisappear { HomeMoments.shared.airport = false; awake(false) }
    }

    /// Keeps the screen from dimming and locking, only while this is open and you're waiting.
    private func awake(_ on: Bool) { UIApplication.shared.isIdleTimerDisabled = on }

    // MARK: the top row

    private var top: some View {
        HStack(alignment: .center, spacing: 10) {
            Button(action: onClose) {
                Image(systemName: "xmark").font(.system(size: 17, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .background(Color.white.opacity(0.09), in: .circle)
            }
            .buttonStyle(PressStyle(scale: 0.92))
            .accessibilityLabel("Close")
            .padding(.leading, -8)
            Text(title).font(.system(size: 16, weight: .semibold)).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
            Group {
                if let clock { ViewThatFits(in: .horizontal) { clock; Color.clear.frame(width: 36, height: 1) } }
                else { Color.clear.frame(width: 36, height: 1) }
            }
            .frame(minWidth: 36, alignment: .trailing)
        }
    }

    // MARK: the gate

    private func gateBlock(_ label: String, width: CGFloat, short: Bool) -> some View {
        let value = gate ?? ""
        let size: CGFloat = {
            guard !value.isEmpty else { return short ? 28 : 34 }
            let fit = min(max(96, width * 0.34), 168)
            let room = max(34, width / (0.66 * CGFloat(max(1, value.count))))
            return min(short ? min(fit, 92) : fit, room)
        }()
        return Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.boardDim)
                if value.isEmpty {
                    Text("Not posted yet").font(.system(size: size, weight: .bold))
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    FlapText(value).font(.system(size: size, weight: .bold))
                        .padding(.vertical, -size * 0.1)
                        .gateTick(value)
                }
                GateWas(was: gateWas, dim: Theme.boardDim, font: .system(size: 15, weight: .medium))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle(scale: 0.98))
        .accessibilityLabel(value.isEmpty ? "\(label) not posted yet. Opens the flight." : "\(label) \(value). Opens the flight.")
    }

    // MARK: what to do now

    private func say(_ short: Bool) -> some View {
        let big = short ? min(bigBase, 29 * bigBase / 36) : bigBase
        let text = short ? textBase * 16.5 / 18 : textBase
        let line = card.tail.isEmpty ? card.big : "\(card.big) \(card.tail)"
        let next = card.plus > 0
            ? Text(verbatim: "\u{202F}+\(card.plus)").font(.system(size: big / 2, weight: .semibold)).foregroundStyle(DayCardView.soft).baselineOffset(big * 0.36)
            : Text(verbatim: "")
        return VStack(alignment: .leading, spacing: short ? 4 : 6) {
            Text("\(Text(verbatim: line))\(next)")
                .font(.system(size: big, weight: .bold)).tracking(-big * 0.02).monospacedDigit()
                .contentTransition(still ? .identity : .numericText(countsDown: true))
                .fixedSize(horizontal: false, vertical: true)
            if !card.text.isEmpty {
                Text(card.text).font(.system(size: text)).monospacedDigit().lineSpacing(4)
                    .foregroundStyle(DayCardView.soft).fixedSize(horizontal: false, vertical: true)
            }
            status
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private var status: some View {
        let quiet = card.status.tone == .plain || card.status.tone == .muted
        let tone: Color = {
            switch card.status.tone {
            case .ok: return SeatInk.board.ok
            case .warn: return SeatInk.board.mid
            case .bad: return SeatInk.board.bad
            case .info: return NextFlightFace.sky
            case .muted, .plain: return DayCardView.soft
            }
        }()
        return HStack(spacing: 6) {
            if !quiet { Circle().fill(tone).frame(width: 7, height: 7) }
            Text(card.status.text).font(.system(size: 16, weight: .semibold)).monospacedDigit().foregroundStyle(tone)
        }
    }

    // MARK: the buttons at the bottom

    @ViewBuilder private func foot(_ short: Bool) -> some View {
        VStack(spacing: short ? 8 : 10) {
            if card.kind == .over {
                if let a = card.add {
                    AirportButtons(height: short ? 52 : 58) {
                        BoardButton(adding ? "Adding…" : "Add as Plan \(a.letter)", main: true, height: short ? 52 : 58) { onAdd(a) }.disabled(adding)
                        if let f = card.find { BoardButton("Other flights", height: short ? 52 : 58) { onFind(f) } }
                    }
                } else if let f = card.find {
                    BoardButton("Find other flights", main: true, height: short ? 52 : 58) { onFind(f) }
                }
                if let error {
                    Text(error).font(.footnote).foregroundStyle(SeatInk.board.bad).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if card.kind != .air && !got {
                if let backup, !flying { backupRow(backup, short) }
                if !flying {
                    CheckLoadsButton(flight: seat, height: short ? 46 : 52, board: true) { TravelSite.open(seat) }
                }
                AirportButtons(height: short ? 52 : 58) {
                    BoardButton("Got on", main: card.ask, height: short ? 52 : 58, size: 18, action: onGot)
                    BoardButton("Didn't get on", height: short ? 52 : 58, size: 18, action: onNot)
                }
            }
            if !flying && card.kind != .over {
                Text("Your screen stays on while this is open.")
                    .font(.system(size: short ? 13 : 14)).foregroundStyle(Theme.boardDim)
                    .multilineTextAlignment(.center).frame(maxWidth: .infinity)
            }
        }
    }

    private func backupRow(_ b: AirportBackup, _ short: Bool) -> some View {
        Button(action: onBackup) {
            HStack(spacing: 12) {
                Text(b.letter).font(.system(size: 15, weight: .bold))
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.12), in: .rect(cornerRadius: 7))
                VStack(alignment: .leading, spacing: 2) {
                    Text("If you don't get on").font(.system(size: 15)).foregroundStyle(Theme.boardDim)
                    Text(b.line).font(.system(size: 17, weight: .semibold)).monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.boardDim)
            }
            .padding(.vertical, short ? 9 : 13).padding(.horizontal, short ? 13 : 14)
            .background(Color.white.opacity(0.07), in: .rect(cornerRadius: 14))
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle(scale: 0.98))
        .accessibilityLabel("If you don't get on: Plan \(b.letter), \(b.line). Opens the flight.")
    }
}

/// Two big buttons side by side at the same width; one above the other when the words don't fit.
private struct AirportButtons<Content: View>: View {
    let height: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            FillRow(spacing: 10) { content() }
            VStack(spacing: 10) { content() }
        }
    }
}
