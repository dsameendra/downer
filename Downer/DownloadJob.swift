//
//  DownloadJob.swift
//  Downer
//
//  One entry in the download queue: a link to a single video or to a whole
//  playlist, with the settings it was added with.
//

import Foundation

/// The settings a job runs with, captured when it is added, so changing the
/// selectors later never alters what is already queued.
struct JobOptions: Equatable {
    var type: DownloadType
    var resolution: String
    /// "best": no height limit (Resolution → Best available).
    static let bestResolution = "best"
    var container: String
    var audioQuality: String
    var audioFormat: String
    var folder: URL
    /// nil = don't borrow a browser's login.
    var cookiesBrowser: CookieBrowser? = nil
    /// Prefer H.264 video so files play everywhere.
    var compatibilityH264 = false
    var extraArguments: [String] = []
    /// A playlist's videos go into a folder named after the playlist (Settings → Downloads).
    var playlistFolders = true
    /// deno (or another JS runtime) for YouTube's signature challenges; nil = none, or the yt-dlp is too old.
    /// Not captured when a link is added: it depends on the yt-dlp that actually runs, so the look-up and
    /// the download fill it in just before they start (`DependencyManager.jsRuntimePath(forYtDlpAt:)`).
    var jsRuntimePath: String? = nil
    /// `--no-playlist` / `--yes-playlist`, from the job's choice; filled in just before yt-dlp runs.
    var playlistScope: PlaylistScope? = nil

    static func current(_ defaults: UserDefaults = .standard) -> JobOptions {
        let downloads =
            FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.path
            ?? NSHomeDirectory()
        return JobOptions(
            type: DownloadType(rawValue: defaults.string(forKey: "downloadType") ?? "") ?? .both,
            resolution: defaults.string(forKey: "selectedResolution") ?? "1080",
            container: defaults.string(forKey: "selectedVideoFormat") ?? "mp4",
            audioQuality: defaults.string(forKey: "selectedAudioQuality") ?? "source",
            audioFormat: defaults.string(forKey: "selectedAudioFormat") ?? "opus",
            folder: URL(fileURLWithPath: defaults.string(forKey: "destinationFolder") ?? downloads),
            cookiesBrowser: CookieBrowser.current(defaults),
            compatibilityH264: defaults.bool(forKey: "compatibilityH264"),
            extraArguments: ExtraArguments.parse(defaults.string(forKey: "extraArguments") ?? ""),
            playlistFolders: defaults.object(forKey: "playlistFolders") as? Bool ?? true
        )
    }
}

struct DownloadJob: Identifiable, Equatable {
    /// `needsChoice`: waiting for the person (see `question`). It is not looked up, run or counted as
    /// active until they answer, and it never holds up the links behind it.
    enum State: Equatable { case needsChoice, queued, running, done, failed, cancelled }

    let id = UUID()
    let url: String
    let options: JobOptions
    var state: State = .queued
    /// What the link is, read from the address when it was added.
    var kind: LinkKind = .other
    /// Just the video or the whole list; nil until chosen, or when yt-dlp decides.
    var scope: PlaylistScope?
    /// Set while `state == .needsChoice`.
    var question: JobQuestion?
    /// The person said yes to a large playlist, so a retry never asks again.
    var sizeConfirmed = false
    /// How many videos the look-up listed, and whether it ran out of time first (so there may be more).
    var listedSize: ListedSize?

    struct ListedSize: Equatable {
        var count: Int
        var partial: Bool
    }
    /// A video's title, or a playlist's name.
    var title: String?
    /// The playlist's name, when the look-up found one (not for a single video).
    var playlistTitle: String?
    /// 0…1 for a single video.
    var fraction: Double = 0
    var speed: String?
    /// Why it failed, in one line.
    var detail: String?
    /// yt-dlp's own last error, when `detail` is a hint written in its place (shown in the row's tooltip and
    /// copied by Copy Error). In memory only: never stored or logged.
    var errorLine: String?
    /// Set when the link is a playlist.
    var playlist: PlaylistProgress?
    /// True until the link has been looked up; a job waits for this before it starts.
    var isResolving = true
    var files: [URL] = []
    /// When retrying, the playlist positions to fetch again.
    var only: [Int]?
    /// Set once a network hiccup has been retried automatically.
    var autoRetried = false
    /// Set once a site has asked for a sign-in; from then on this job uses the chosen
    /// browser's cookies (only ever true when the person turned Sign-in on).
    var needsCookies = false
    /// The failure is fixed by turning on Sign-in in Settings (never turned on automatically).
    var suggestsSignInSetting = false
    /// The failure is fixed by giving Downer Full Disk Access (Safari's cookies).
    var suggestsFullDiskAccess = false

    var isPlaylist: Bool { playlist != nil }
    var isFinished: Bool { state == .done || state == .failed || state == .cancelled }

    /// How many downloads this job stands for (a playlist counts every video).
    var units: Int { max(1, playlist?.total ?? 1) }

    var doneUnits: Int {
        if let playlist { return playlist.doneCount }
        return state == .done ? 1 : 0
    }

    var failedUnits: Int {
        if let playlist { return playlist.failed.count }
        return state == .failed ? 1 : 0
    }

    /// 0…1 across this job.
    var progress: Double {
        if let playlist { return state == .done ? 1 : playlist.overall }
        return state == .done ? 1 : fraction
    }

    var displayTitle: String {
        if let title { return title }
        if case .scope(let isMix) = question { return isMix ? "Video in a Mix" : "Video in a playlist" }
        if question == .wholeMix { return "A YouTube Mix" }
        return isResolving && state != .needsChoice ? "Checking link…" : Self.shortName(of: url)
    }

    /// The link handed to yt-dlp (see `LinkScope.urlForYtDlp`); `url` stays the one that was pasted.
    var ytDlpURL: String { LinkScope.urlForYtDlp(url, scope: scope) }

    /// "a Mix" or "a playlist" when only the video of a video-in-a-list link is downloaded.
    var fromList: String? {
        guard scope == .video, kind.isVideoInList else { return nil }
        return kind.isMix ? "a Mix" : "a playlist"
    }

    static func shortName(of url: String) -> String {
        guard let parsed = URL(string: url), let host = parsed.host else { return url }
        let trimmed = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        var name = trimmed + parsed.path
        if let query = parsed.query, !query.isEmpty { name += "?" + query }
        return name
    }

    /// Network-level failures are worth one more try; "unavailable" or "private" are not.
    static func isTransient(_ reason: String?) -> Bool {
        guard let reason = reason?.lowercased()
            .replacingOccurrences(of: "service unavailable", with: "")  // a 503 is a hiccup, not "unavailable"
        else { return false }
        let permanent = ["unavailable", "private", "copyright", "sign in", "age-restricted", "age restricted", "confirm your age", "age verification", "members", "removed", "not available", "geo"]
        if permanent.contains(where: reason.contains) { return false }
        let transient = ["http error 4", "http error 5", "timed out", "connection", "reset by peer", "temporary failure", "unable to download", "incomplete", "stopped before"]
        return transient.contains(where: reason.contains)
    }
}

/// Queue-wide numbers, derived from the jobs.
struct QueueSummary: Equatable {
    var jobs: [DownloadJob]

    var units: Int { jobs.reduce(0) { $0 + $1.units } }
    var doneUnits: Int { jobs.reduce(0) { $0 + $1.doneUnits } }
    var failedUnits: Int { jobs.reduce(0) { $0 + $1.failedUnits } }
    var isActive: Bool { jobs.contains { $0.state == .running || $0.state == .queued } }

    /// 0…1 across everything in the queue; finished-but-failed videos count as handled.
    var overall: Double {
        let total = Double(units)
        guard total > 0 else { return 0 }
        let handled = jobs.reduce(0.0) { sum, job in
            switch job.state {
            case .done: return sum + Double(job.units)
            case .queued, .needsChoice: return sum
            case .running, .failed, .cancelled:
                if let playlist = job.playlist {
                    return sum + Double(playlist.doneCount + playlist.failed.count)
                        + (job.state == .running ? (playlist.items.first { $0.state == .running }?.fraction ?? 0) : 0)
                }
                return sum + (job.state == .running ? job.fraction : (job.state == .failed ? 1 : 0))
            }
        }
        return min(1, handled / total)
    }

    /// Position of the video being downloaded among all videos, 1-based.
    var currentPosition: Int? {
        guard let running = jobs.first(where: { $0.state == .running }) else { return nil }
        var before = 0
        for job in jobs {
            if job.id == running.id { break }
            before += job.units
        }
        if let current = running.playlist?.current { return before + current }
        return before + 1
    }
}
