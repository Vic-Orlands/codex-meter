import Foundation

struct ClaudeSnapshot: Equatable {
    let fiveHourPercent: Double?
    let weeklyPercent: Double?
    let sonnetPercent: Double?
    let opusPercent: Double?
    let recordedAt: Date
    let fetchedAt: Date
}

enum ClaudeProviderError: LocalizedError {
    case noHistory
    case unreadableHistory

    var errorDescription: String? {
        switch self {
        case .noHistory:
            "No Claude usage has been recorded yet. Sign in to Claude and open its usage panel, then refresh here."
        case .unreadableHistory:
            "Claude’s local usage history could not be read. Open Claude and refresh its usage, then try again."
        }
    }
}

enum ClaudeUsageClient {
    static func snapshot(historyURL: URL? = nil) throws -> ClaudeSnapshot {
        let url =
            historyURL
            ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude/plan-usage-history.json")
        guard FileManager.default.fileExists(atPath: url.path) else { throw ClaudeProviderError.noHistory }
        do {
            return try decode(Data(contentsOf: url))
        } catch let error as ClaudeProviderError {
            throw error
        } catch {
            throw ClaudeProviderError.unreadableHistory
        }
    }

    static func decode(_ data: Data) throws -> ClaudeSnapshot {
        let history: History
        do { history = try JSONDecoder().decode(History.self, from: data) } catch {
            throw ClaudeProviderError.unreadableHistory
        }
        guard history.version == 1 || history.version == 2 else { throw ClaudeProviderError.unreadableHistory }
        guard let sample = history.samples.max(by: { $0.t < $1.t }) else { throw ClaudeProviderError.noHistory }
        guard sample.t.isFinite, sample.t > 0 else { throw ClaudeProviderError.unreadableHistory }
        let usage = history.version == 2 ? sample.u ?? [:] : ["fh": sample.fh, "sd": sample.sd].compactMapValues { $0 }
        func percent(_ key: String) -> Double? {
            guard let value = usage[key], value.isFinite, (0...100).contains(value) else { return nil }
            return value
        }
        guard !usage.isEmpty else { throw ClaudeProviderError.noHistory }
        return ClaudeSnapshot(
            fiveHourPercent: percent("fh"), weeklyPercent: percent("sd"),
            sonnetPercent: percent("sn"), opusPercent: percent("so"),
            recordedAt: Date(timeIntervalSince1970: sample.t / 1000), fetchedAt: Date()
        )
    }

    private struct History: Decodable {
        let version: Int
        let samples: [Sample]
    }

    private struct Sample: Decodable {
        let t: Double
        let u: [String: Double]?
        let fh: Double?
        let sd: Double?
    }
}
