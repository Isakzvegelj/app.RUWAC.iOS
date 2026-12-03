import Foundation
import MetricKit
import Observation

struct SupportIncident: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Hashable, Sendable {
        case crash = "Crash"
        case hang = "Hang"
        case memory = "Memory pressure"
    }

    let kind: Kind
    let reportDate: Date
    let applicationVersion: String

    init(kind: Kind, reportDate: Date, applicationVersion: String) {
        self.kind = kind
        self.reportDate = reportDate
        self.applicationVersion = Self.versionLabel(applicationVersion)
    }

    private static func versionLabel(_ raw: String) -> String {
        guard raw.count <= 30, raw.wholeMatch(of: /[0-9]+(?:\.[0-9]+)*/) != nil else { return "Unknown" }
        return raw
    }
}

@MainActor
@Observable
final class SupportIncidents {
    static let shared = SupportIncidents(
        file: URL.applicationSupportDirectory.appending(path: "RUWAC/SupportIncidents.json"))

    private static let limit = 12
    private let file: URL
    private(set) var recent: [SupportIncident]
    @ObservationIgnored private var started = false
    @ObservationIgnored private var receiver: LegacySupportIncidentReceiver?

    init(file: URL) {
        self.file = file
        if let stored = try? Data(contentsOf: file), stored.count <= 8_192,
           let decoded = try? JSONDecoder().decode([SupportIncident].self, from: stored) {
            recent = Self.newest(decoded.map { SupportIncident(kind: $0.kind, reportDate: $0.reportDate,
                                                                applicationVersion: $0.applicationVersion) })
        } else {
            recent = []
        }
    }

    func start() {
        guard !started else { return }
        started = true
        if #available(iOS 27, *) {
            Task { [weak self] in
                let manager = MetricManager()
                for await report in manager.diagnosticReports {
                    guard let self else { return }
                    let kind: SupportIncident.Kind
                    switch report.result {
                    case .crash: kind = .crash
                    case .hang: kind = .hang
                    case .memoryException: kind = .memory
                    default: continue
                    }
                    self.record([SupportIncident(kind: kind, reportDate: report.timeRange.end,
                                                 applicationVersion: report.environment.applicationVersion)])
                }
            }
        } else {
            let receiver = LegacySupportIncidentReceiver(history: self)
            self.receiver = receiver
            MXMetricManager.shared.add(receiver)
        }
    }

    func record(_ entries: [SupportIncident]) {
        let updated = Self.newest(recent + entries)
        guard updated != recent else { return }
        recent = updated
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(updated).write(to: file, options: [.atomic, .completeFileProtection])
        } catch {
            // The reports remain available during this app run.
        }
    }

    private static func newest(_ entries: [SupportIncident]) -> [SupportIncident] {
        let sorted = Set(entries).sorted {
            if $0.reportDate != $1.reportDate { return $0.reportDate > $1.reportDate }
            if $0.kind != $1.kind { return $0.kind.rawValue < $1.kind.rawValue }
            return $0.applicationVersion < $1.applicationVersion
        }
        return Array(sorted.prefix(limit))
    }
}

private final class LegacySupportIncidentReceiver: NSObject, MXMetricManagerSubscriber {
    private weak var history: SupportIncidents?

    init(history: SupportIncidents) {
        self.history = history
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let entries = payloads.flatMap { payload -> [SupportIncident] in
            let crashes = Set((payload.crashDiagnostics ?? []).map(\.applicationVersion))
            let hangs = Set((payload.hangDiagnostics ?? []).map(\.applicationVersion))
            return crashes.map { .init(kind: .crash, reportDate: payload.timeStampEnd, applicationVersion: $0) }
                + hangs.map { .init(kind: .hang, reportDate: payload.timeStampEnd, applicationVersion: $0) }
        }
        Task { @MainActor [weak history] in history?.record(entries) }
    }
}
