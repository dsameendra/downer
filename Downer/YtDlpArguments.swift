//
//  YtDlpArguments.swift
//  Downer
//
//  The one place yt-dlp's command line is assembled, for both the quick
//  title look-up and the real download.
//

import Foundation

enum YtDlpArguments {
    enum Purpose: Equatable {
        case probe(only: [Int]?)
        case download(
            pathFile: String, ffmpegDirectory: String, outputFolder: String, only: [Int]?,
            startedFile: String? = nil, playlistFolder: Bool = false)
    }

    /// Order: format args (download only), extra args, cookie flags, the video-or-playlist flag, Downer's
    /// own flags (downloads also
    /// cancel info-json writing), the link. The look-up only gets the extra args that change how a site
    /// is reached (see `ExtraArguments.forLookup`); filters, waits and format choices are for the download.
    ///
    /// yt-dlp also reads config files (~/.config/yt-dlp/config, ~/yt-dlp.conf, ...) that could turn
    /// cookies on whatever Sign-in says. Downer's flags come last, so they win: with Sign-in off,
    /// `--no-cookies --no-cookies-from-browser` cancel any cookie setting from a config; with it on,
    /// `--no-cookies` first stops a config's `--cookies FILE` (which yt-dlp would also write back to).
    nonisolated static func build(
        for options: JobOptions, purpose: Purpose, useCookies: Bool, url: String
    ) -> [String] {
        var args: [String] = []
        if case .download = purpose {
            args += formatArguments(for: options)
            args += options.extraArguments
        } else {
            args += ExtraArguments.forLookup(options.extraArguments)
        }
        args.append("--no-cookies")
        if useCookies, let browser = options.cookiesBrowser {
            args += ["--cookies-from-browser", browser.ytDlpName]
        } else {
            args.append("--no-cookies-from-browser")
        }
        if let runtime = options.jsRuntimePath { args += ["--js-runtimes", "deno:" + runtime] }
        // After the extra arguments and any config file, so the person's choice always wins. (Extra
        // arguments refuse both flags anyway: Settings → Downloads is the one place to decide.)
        if let scope = options.playlistScope { args.append(scope.flag) }
        switch purpose {
        case .probe(let only):
            // --lazy-playlist prints each entry as it arrives, so a long list stopped by the time limit
            // still has the titles listed so far (by default yt-dlp collects the whole list first)
            args += ["--flat-playlist", "--lazy-playlist", "--no-warnings", "--print", "%(playlist_title|)s\t%(title)s"]
            args += items(only)
        case .download(let pathFile, let ffmpegDirectory, let outputFolder, let only, let startedFile, let playlistFolder):
            // A config file's --write-info-json / --embed-info-json would write the `cookies` field of the
            // info dict to disk when Sign-in is on, so cancel them for every download.
            args += ["--no-write-info-json", "--no-embed-info-json"]
            // yt-dlp runs in a private empty folder (see RunDirectory), so every output template is an
            // absolute path in the destination: a relative one would land in the folder that is deleted.
            // Thumbnails, subtitles and playlist files follow the default template; only chapters
            // (--split-chapters) have a template of their own. The names are yt-dlp's own defaults.
            // (Not `-P`: yt-dlp trims spaces from it, which would change a folder like "Videos ".)
            let inFolder = playlistFolder ? playlistFolderPrefix : ""
            args += ["-o", outputTemplate(folder: outputFolder, file: inFolder + defaultFileTemplate)]
            args += ["-o", "chapter:" + outputTemplate(folder: outputFolder, file: inFolder + chapterFileTemplate)]
            args += ["--print-to-file", "after_move:filepath", pathFile]
            // the names each video is about to be written under: what a cancel has to clean up after
            if let startedFile { args += ["--print-to-file", "before_dl:filename", startedFile] }
            args += ["--newline", "--ffmpeg-location", ffmpegDirectory]
            args += items(only)
        }
        args.append(url)
        return args
    }

    /// `file` (an output template) inside the destination folder. A `%` in the folder's path would start
    /// a template field, so it is doubled.
    nonisolated static func outputTemplate(folder: String, file: String = defaultFileTemplate) -> String {
        let base = folder.hasSuffix("/") ? String(folder.dropLast()) : folder
        return base.replacingOccurrences(of: "%", with: "%%") + "/" + file
    }

    /// The playlist's name and a slash, for a job whose look-up found a playlist name. The slash must be
    /// literal text in the template: one that comes out of a field's value would be replaced by yt-dlp
    /// (`⧸`) and end up inside a file name instead of separating a folder. yt-dlp makes the name itself safe.
    nonisolated static let playlistFolderPrefix = "%(playlist_title)s/"

    /// yt-dlp's default names (`DEFAULT_OUTTMPL` in yt-dlp's utils).
    nonisolated static let defaultFileTemplate = "%(title)s [%(id)s].%(ext)s"
    nonisolated static let chapterFileTemplate = "%(title)s - %(section_number)03d %(section_title)s [%(id)s].%(ext)s"

    nonisolated private static func items(_ only: [Int]?) -> [String] {
        only.map { ["--playlist-items", $0.map(String.init).joined(separator: ",")] } ?? []
    }

    /// The `-f` choice and the options that go with it. Every selector ends in fallbacks, because many sites
    /// offer no separate video and audio streams, or leave a format's height, codecs or bitrate unknown:
    /// - `<=?` also accepts a format whose height or bitrate is unknown (`<=` alone would rule it out).
    /// - Video + Audio: the best video-only stream within the height limit plus audio (as before); else the
    ///   best combined file within the limit; else the smallest one above it (#22).
    /// - Video Only: video-only streams only, never a combined file (that would bring sound with it); the
    ///   smallest one above the limit if nothing fits.
    /// - Audio Only: audio-only streams; with an audio format chosen (so `--extract-audio` runs), else the
    ///   sound of a combined file. Source never extracts, so it takes audio-only streams only.
    nonisolated static func formatArguments(for o: JobOptions) -> [String] {
        func abr(_ quality: String) -> Int? { Int(quality.replacingOccurrences(of: "k", with: "")) }
        let audioCap = abr(o.audioQuality)
        // the best audio within the bitrate limit, else the best audio
        let audio = audioCap.map { "ba[abr<=?\($0)]/ba" } ?? "ba"

        switch o.type {
        case .audio:
            // Source: the audio-only stream saved as it came, with no ffmpeg step (as before 2.2.2). A site
            // that only offers files with video in them fails here, and the hint says to pick an audio
            // format: extracting with `-x` and no format would re-encode some codecs to MP3, rename the file
            // (so a second run downloads it again) and leave a half-written file if cancelled mid-way.
            if o.audioFormat == "source" { return ["-f", audio] }
            // A format is chosen, so `-x` runs anyway: it can take the sound out of a combined file too,
            // but not out of a silent one (an unknown audio codec is let through).
            var args = ["-f", audio + "/b[acodec!=?none]", "--extract-audio", "--audio-format", o.audioFormat]
            if let rate = audioCap, rate <= 160 {
                args += ["--audio-quality", o.audioQuality]
            }
            return args
        case .video, .both:
            // Best Compatibility forces MP4. MOV can't hold the AV1/VP9 + Opus that yt-dlp's
            // default sort picks on YouTube (merge or remux fails), so it needs H.264 + AAC too.
            let container = o.compatibilityH264 ? "mp4" : o.container
            let wantsH264 = o.compatibilityH264 || container == "mov"
            let limit = maxHeight(o.resolution).map { "[height<=?\($0)]" }
            // Above the limit, the H.264 sort ranks H.264 first, so "worst" would pick another codec:
            // try the smallest H.264 one first.
            let h264 = wantsH264 ? "[vcodec~='^(avc|h264)']" : nil
            if o.type == .video {
                var selector = "bv" + (limit ?? "")
                if limit != nil { selector += (h264.map { "/wv" + $0 } ?? "") + "/wv" }
                var args = ["-f", selector, "--remux-video", container]
                if wantsH264 { args += ["-S", "vcodec:h264,lang,quality,res,fps,hdr:12"] }
                return args
            }
            let withAudio = audioCap == nil ? "+ba" : "+(\(audio))"
            let selector: String
            if let limit {
                selector = "bv\(limit)\(withAudio)/b\(limit)"
                    + (h264.map { "/wv*\($0)\(withAudio)" } ?? "") + "/wv*\(withAudio)/w"
            } else {
                selector = "bv*\(withAudio)/b"  // yt-dlp's own default
            }
            // WebM only holds VP8/VP9/AV1 + Opus/Vorbis; "webm/mkv" lets yt-dlp fall back to
            // MKV instead of failing when a site only offers H.264/AAC.
            var args = ["-f", selector, "--merge-output-format", container == "webm" ? "webm/mkv" : container]
            // A combined file is not merged, so it keeps the site's container. Only MKV holds every codec,
            // so only MKV is remuxed: remuxing to MP4, MOV or WebM fails for some codecs, which would turn a
            // working download into an error.
            if container == "mkv" { args += ["--remux-video", "mkv"] }
            // yt-dlp's `-t mp4` sort, but keeping our height cap.
            if wantsH264 { args += ["-S", "vcodec:h264,lang,quality,res,fps,hdr:12,acodec:aac"] }
            return args
        }
    }

    /// The height limit for a Resolution value: nil for Best available. Anything else that is not a
    /// positive number (an odd value left in the settings) means the default, 1080.
    nonisolated static func maxHeight(_ resolution: String) -> Int? {
        if resolution == JobOptions.bestResolution { return nil }
        if let h = Int(resolution), h > 0 { return h }
        return 1080
    }
}

/// yt-dlp reads `yt-dlp.conf` from its working directory as its "Home" config, which would let a stray
/// file in the download folder run commands (`--exec`) behind the extra-arguments allowlist. So every
/// yt-dlp process runs in a private, empty folder that only Downer can write to, and is removed afterwards.
enum RunDirectory {
    nonisolated static func make() -> URL? {
        let url = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("Downer-run-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            return url
        } catch { return nil }
    }

    nonisolated static func remove(_ url: URL?) {
        if let url { try? FileManager.default.removeItem(at: url) }
    }
}
