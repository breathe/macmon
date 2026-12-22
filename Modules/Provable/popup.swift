import Cocoa
import SwiftUI
import Kit

// MARK: - Model

@Observable
final class ProvablePopupModel {
    var status: ProvableStatus?

    // Changes in these change the popup's height.
    var layoutSignature: [AnyHashable] {
        guard let status else { return [] }
        return [status.level, status.machine?.held?.count ?? 0, status.machine?.waiting?.count ?? 0,
                (status.machine?.root_pending ?? []).map { "\($0.id)|\($0.command)|\($0.expires ?? "")" },
                status.listedReasons, status.noticeLogs.map { $0.text }] +
            (status.repositories ?? []).map { repository -> AnyHashable in
                [repository.folder, repository.unread ?? "",
                 ProvablePopupView.shown(repository).map { "\($0.check)|\($0.level ?? "")|\($0.summary ?? "")|\($0.why ?? "")" },
                 (repository.takes ?? []).filter { $0.level != "ok" }.map { "\($0.input)|\($0.said ?? "")" },
                 (repository.running ?? []).map { $0.run ?? "" },
                 (repository.targets ?? []).map { "\($0.target)|\($0.level ?? "")|\(($0.behind ?? []).count)|\($0.why ?? "")|\(($0.waiting ?? []).map { "\($0.deployment)\($0.outcome ?? "")\($0.why ?? "")" })" }] as [AnyHashable]
            }
    }
}

// MARK: - Host

internal class Popup: SwiftUIPopup {
    private let model = ProvablePopupModel()

    override func makeView() -> AnyView {
        AnyView(ProvablePopupView(model: self.model))
    }

    internal func callback(_ status: ProvableStatus) {
        let before = self.model.layoutSignature
        self.model.status = status
        if before != self.model.layoutSignature { self.contentSizeChanged() }
    }
}

// MARK: - View

// Everything here is what provable wrote; the popup only arranges it. Times are absolute (when
// provable last published, when a check is next due), so nothing redraws on a clock.
struct ProvablePopupView: View {
    let model: ProvablePopupModel

    var body: some View {
        PopupContainer {
            if let status = self.model.status {
                Header(status: status)
                if let pending = status.machine?.root_pending, !pending.isEmpty {
                    PopupSection(localizedString("Waiting for your approval")) {
                        ForEach(pending, id: \.id) { request in
                            RootRequestRow(request: request)
                        }
                    }
                }
                ForEach(status.repositories ?? [], id: \.folder) { repository in
                    RepositorySection(repository: repository, at: ProvableStatus.date(status.at))
                }
                if let machine = status.machine, !(machine.held ?? []).isEmpty || !(machine.waiting ?? []).isEmpty {
                    PopupSection(localizedString("Machine")) {
                        ForEach(Array((machine.held ?? []).prefix(3).enumerated()), id: \.offset) { _, holder in
                            Line(text: localizedString("Held by") + " " + holder)
                        }
                        if (machine.held?.count ?? 0) > 3 {
                            Line(text: "+ \((machine.held?.count ?? 0) - 3) " + localizedString("more"))
                        }
                        ForEach(Array((machine.waiting ?? []).enumerated()), id: \.offset) { _, waiter in
                            Line(text: localizedString("Waiting for the machine to itself:") + " " + waiter)
                        }
                    }
                }
                // Worth knowing, wanting nobody: never a colour or a badge.
                let notices = status.noticeLogs
                if !notices.isEmpty {
                    PopupSection(localizedString("Notices")) {
                        ForEach(Array(notices.enumerated()), id: \.offset) { _, notice in
                            NoticeRow(text: notice.text, log: notice.log)
                        }
                    }
                }
            } else {
                PopupSubtitle(localizedString("Waiting for provable's status"))
            }
        }
    }

    // A repository's checks worth a line: those not ok, and those that run of themselves (when they
    // last passed and are next due is what there is to know of them).
    static func shown(_ repository: ProvableStatus.Repository) -> [ProvableStatus.Check] {
        (repository.checks ?? []).filter { $0.level != "ok" || $0.every != nil }
    }
}

private struct Header: View {
    let status: ProvableStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Dot(level: self.status.level)
                Text(Header.title(self.status.level)).font(.system(size: 13, weight: .semibold))
                Spacer()
                if let at = ProvableStatus.date(self.status.at) {
                    Text(localizedString("as of") + " " + Format.time(at))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            ForEach(Array(self.status.listedReasons.enumerated()), id: \.offset) { _, reason in
                Line(text: reason)
            }
        }
    }

    static func title(_ level: String) -> String {
        switch level {
        case "ok": return localizedString("All ok")
        case "attention": return localizedString("Needs attention")
        case "failing": return localizedString("Failing")
        default: return localizedString("Unknown")
        }
    }
}

private struct RepositorySection: View {
    let repository: ProvableStatus.Repository
    let at: Date?

    var body: some View {
        PopupSection(self.repository.name) {
            if let unread = self.repository.unread {
                Line(text: unread)
            }
            ForEach(self.repository.targets ?? [], id: \.target) { target in
                TargetRow(target: target)
            }
            ForEach(ProvablePopupView.shown(self.repository), id: \.check) { check in
                CheckRow(check: check, at: self.at)
            }
            ForEach((self.repository.takes ?? []).filter { $0.level != "ok" }, id: \.input) { take in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Dot(level: take.level)
                    Text(localizedString("Take of") + " " + take.input).font(.system(size: 11, weight: .medium))
                }
                if let said = take.said { Line(text: said).padding(.leading, 14) }
            }
            ForEach(self.repository.running ?? [], id: \.self.run) { running in
                let checks = (running.checks ?? []).joined(separator: ", ")
                let since = ProvableStatus.date(running.started).map { " " + localizedString("since") + " " + Format.time($0) } ?? ""
                Line(text: localizedString("Running") + " \(running.command ?? "")" + (checks.isEmpty ? "" : ": \(checks)") + since)
            }
            if ProvablePopupView.shown(self.repository).isEmpty && (self.repository.running ?? []).isEmpty
                && !(self.repository.takes ?? []).contains(where: { $0.level != "ok" }) && self.repository.unread == nil {
                Line(text: localizedString("All checks ok"))
            }
        }
    }
}

// "main a1b2c3d admitted 22:09 · installed here", or the deployment still waiting and why: what
// was admitted and whether this Mac has put it in place.
struct TargetRow: View {
    let target: ProvableStatus.Target

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Dot(level: self.target.level)
                Text(self.text).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(self.target.waiting ?? [], id: \.deployment) { waiting in
                Line(text: TargetRow.waiting(waiting)).padding(.leading, 14)
            }
        }
    }

    private var text: String {
        var parts = [self.target.target + (self.target.commit.map { " " + String($0.prefix(7)) } ?? "")
                     + (ProvableStatus.date(self.target.at).map { " " + localizedString("admitted") + " " + Format.time($0) } ?? "")]
        if let deployed = self.target.deployed_by, !deployed.isEmpty {
            parts.append(localizedString("installed here"))
        }
        if let behind = self.target.behind, !behind.isEmpty {
            parts.append(localizedString("behind here:") + " " + behind.joined(separator: ", "))
        }
        if self.target.level != "ok", let why = self.target.why { parts.append(why) }
        return parts.joined(separator: " · ")
    }

    // "macmon not installed yet (since 22:18): macmon is keeping the Mac awake"
    static func waiting(_ waiting: ProvableStatus.Waiting) -> String {
        let state: String
        switch waiting.outcome {
        case "held": state = localizedString("held")
        case "failed": state = localizedString("failed to install")
        case nil: state = localizedString("not tried yet")
        default: state = localizedString("not installed yet")
        }
        let since = ProvableStatus.date(waiting.since).map { " (" + localizedString("since") + " " + Format.time($0) + ")" } ?? ""
        return "\(waiting.deployment) \(state)\(since)" + (waiting.why.map { ": " + TargetRow.short($0) } ?? "")
    }

    // A command's last line can carry provable's own prefix ("provable: ... so nothing was
    // replaced: <reason>"); the reason after the last ": " is what a person needs.
    static func short(_ why: String) -> String {
        guard why.hasPrefix("provable:"), let range = why.range(of: ": ", options: .backwards) else { return why }
        return String(why[range.upperBound...])
    }
}

// A request for root on another machine that waits for this one: what it runs, who asked, until
// when, and the command that approves it, copied on a click (it is run in a terminal, by the person).
private struct RootRequestRow: View {
    let request: ProvableStatus.RootPending

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Dot(level: "attention")
                Text(self.request.host + ": " + self.request.command).font(.system(size: 11, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                CopyLink(label: localizedString("Copy approve command"), value: self.request.approve)
            }
            Line(text: self.details).padding(.leading, 14)
        }
    }

    private var details: String {
        var parts: [String] = []
        if let who = self.request.asked_by { parts.append(localizedString("asked by") + " " + who) }
        if let expires = ProvableStatus.date(self.request.expires) {
            parts.append(localizedString("until") + " " + Format.time(expires))
        }
        return parts.joined(separator: " · ")
    }
}

// A notice: its line, and a click that copies the path of the log that holds it all.
private struct NoticeRow: View {
    let text: String
    let log: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Line(text: self.text)
            if let log = self.log {
                Spacer(minLength: 4)
                CopyLink(label: localizedString("Copy log path"), value: log)
            }
        }
    }
}

// A link-styled word that copies a value to the clipboard when clicked (only then).
private struct CopyLink: View {
    let label: String
    let value: String

    var body: some View {
        Text(localizedString("Copy"))
            .font(.system(size: 10))
            .foregroundStyle(.link)
            .help(self.label + ": " + self.value)
            .accessibilityLabel(self.label)
            .onTapGesture {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(self.value, forType: .string)
            }
    }
}

private struct CheckRow: View {
    let check: ProvableStatus.Check
    let at: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Dot(level: self.check.level)
                Text(self.check.check).font(.system(size: 11, weight: .medium))
                Spacer(minLength: 4)
                if let record = self.check.record {
                    // Shows the step's record in the Finder.
                    Text(localizedString("Record"))
                        .font(.system(size: 10))
                        .foregroundStyle(.link)
                        .onTapGesture { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: record)]) }
                }
            }
            ForEach(Array(self.details.enumerated()), id: \.offset) { _, detail in
                Line(text: detail).padding(.leading, 14)
            }
        }
    }

    private var details: [String] {
        var lines: [String] = []
        if let summary = self.check.summary { lines.append(summary) }
        if self.check.level != "ok", let why = self.check.why ?? self.check.cause?.summary {
            lines.append(why)
        } else if self.check.cause?.code == "not_now" {
            lines.append(localizedString("not measured now (it could not observe)"))
        }
        if let since = ProvableStatus.date(self.check.failing_since) {
            lines.append(localizedString("Failing since") + " " + Format.time(since))
        }
        if self.check.every != nil {
            var schedule: [String] = []
            if let passed = ProvableStatus.date(self.check.last_passed) {
                schedule.append(localizedString("passed") + " " + Format.time(passed))
            } else {
                schedule.append(localizedString("not passed here yet"))
            }
            if let due = self.check.due_in_seconds, let at = self.at {
                schedule.append(due <= 0 ? localizedString("due at the next look")
                                : localizedString("next") + " " + Format.time(at.addingTimeInterval(due)))
            }
            lines.append(schedule.joined(separator: " · "))
        }
        return lines
    }
}

private struct Dot: View {
    let level: String?

    var body: some View {
        Circle().fill(Color(nsColor: Provable.color(self.level))).frame(width: 7, height: 7)
    }
}

private struct Line: View {
    let text: String

    var body: some View {
        Text(self.text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private enum Format {
    // The time alone today, with the day otherwise.
    static func time(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = Calendar.current.isDateInToday(date) ? .none : .short
        formatter.doesRelativeDateFormatting = true
        return formatter.string(from: date)
    }
}
