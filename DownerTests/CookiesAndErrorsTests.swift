//
//  CookiesAndErrorsTests.swift
//  DownerTests
//

import Foundation
import Testing
@testable import Downer

struct ErrorHintTests {
    func hint(_ text: String, _ browser: CookieBrowser? = nil, used: Bool = false) -> ErrorHint? {
        ErrorHint.classify(text, cookiesBrowser: browser, usedCookies: used)
    }

    @Test func signInPhrases() {
        for text in [
            "ERROR: [youtube] abc: Sign in to confirm you’re not a bot. Use --cookies-from-browser or --cookies",
            "ERROR: Sign in to confirm your age. This video may be inappropriate",
            "This video is age-restricted",
            "Use --cookies-from-browser for authentication",
        ] {
            #expect(hint(text)?.isSignIn == true, "\(text)")
        }
    }

    @Test func signInMessages() {
        let off = hint("ERROR: [youtube] x: Sign in to confirm you're not a bot")
        #expect(off?.message == "YouTube wants you signed in. Turn on Sign-in in Settings.")
        #expect(hint("Sign in to confirm you're not a bot")?.message == "This site wants you signed in. Turn on Sign-in in Settings.")
        #expect(off?.needsSignInSetting == true)
        let used = hint("[youtube] Sign in to confirm you're not a bot", .chrome, used: true)
        #expect(used?.message == "Still blocked. Sign in to YouTube in Chrome, then retry.")
        #expect(used?.needsSignInSetting == false)
    }

    @Test func safariAccess() {
        #expect(hint("PermissionError: Operation not permitted: '/x/Cookies.binarycookies'", .safari) == .safariAccess)
        #expect(hint("[Errno 13] Permission denied: Cookies.binarycookies") == .safariAccess)
        #expect(hint("Operation not permitted: '/tmp/file'") == nil)
        #expect(hint("Cookies.binarycookies") == nil)
        #expect(ErrorHint.safariAccess.message == "Downer needs Full Disk Access to use Safari's sign-in.")
        #expect(ErrorHint.safariAccess.needsFullDiskAccess)
        #expect(!ErrorHint.keychain(browser: .safari).needsFullDiskAccess)
    }

    @Test func keychain() {
        for text in ["find-generic-password failed", "Cannot decrypt v10 cookies", "failed to decrypt cookie"] {
            #expect(hint(text, .brave) == .keychain(browser: .brave))
        }
        #expect(hint("failed to decrypt cookie", .brave)?.message
            == "Allow Keychain access to use Brave's sign-in.")
    }

    @Test func browserNotFound() {
        let h = hint("ERROR: could not find firefox cookies database in /x", .firefox)
        #expect(h == .browserNotFound(browser: .firefox))
        #expect(h?.message == "Couldn't find Firefox's cookies. Open Firefox, sign in, then retry.")
        #expect(hint("could not find the video") == nil)
    }

    @Test func outdated() {
        for text in ["HTTP Error 403: Forbidden", "n challenge solving failed", "Signature solving failed"] {
            #expect(hint(text) == .outdated, "\(text)")
        }
        #expect(ErrorHint.outdated.message == "yt-dlp may be out of date. Update it in Settings.")
    }

    /// #22: a site without the streams the settings ask for is not an outdated yt-dlp.
    @Test func formatUnavailable() {
        let text = "ERROR: [generic] x: Requested format is not available. Use --list-formats for a list of available formats"
        #expect(hint(text) == .formatUnavailable(.settings))
        #expect(hint(text.uppercased()) == .formatUnavailable(.settings))
        // next to a failed challenge (or a 403) it is yt-dlp after all
        #expect(hint(text + "\nWARNING: [youtube] x: n challenge solving failed") == .outdated)
        #expect(hint(text + "\nWARNING: [youtube] x: Signature solving failed") == .outdated)
        #expect(hint(text + "\nERROR: HTTP Error 403: Forbidden") == .outdated)
    }

    @Test func formatMessages() {
        #expect(ErrorHint.formatUnavailable(.settings).message == "No format matches these settings.")
        #expect(ErrorHint.formatUnavailable(.videoOnly).message == "This site has no video-only stream. Use Video + Audio.")
        #expect(ErrorHint.formatUnavailable(.noAudio).message == "This video has no sound, so there's no audio to save.")
        #expect(ErrorHint.formatUnavailable(.noAudioStream).message
            == "No audio-only stream here. Choose MP3, AAC or Opus to extract it.")
        #expect(ErrorHint.formatUnavailable(.customFormat).message
            == "The format in your Extra arguments isn't offered. Check Settings.")
        for problem in [ErrorHint.FormatProblem.settings, .videoOnly, .noAudio, .noAudioStream, .customFormat] {
            let h = ErrorHint.formatUnavailable(problem)
            #expect(h.message.count <= 70, "\(h.message)")
            #expect(!h.isSignIn && !h.needsSignInSetting && !h.needsFullDiskAccess)
        }
    }

    @Test func formatHintFollowsTheJob() {
        let h = ErrorHint.formatUnavailable(.settings)
        #expect(h.resolvingFormat(type: .both, extraArguments: []) == .formatUnavailable(.settings))
        #expect(h.resolvingFormat(type: .audio, extraArguments: []) == .formatUnavailable(.noAudio))
        // Source never extracts: the site has no audio-only stream, and a chosen format would extract one
        #expect(h.resolvingFormat(type: .audio, extraArguments: [], extractsAudio: false)
            == .formatUnavailable(.noAudioStream))
        #expect(h.resolvingFormat(type: .both, extraArguments: [], extractsAudio: false) == .formatUnavailable(.settings))
        #expect(h.resolvingFormat(type: .video, extraArguments: []) == .formatUnavailable(.videoOnly))
        // the person's own -f comes after Downer's and wins, so it is named first, even for Video Only
        for type in DownloadType.allCases {
            #expect(h.resolvingFormat(type: type, extraArguments: ["-f", "bv*+ba"]) == .formatUnavailable(.customFormat))
        }
        // options that don't select a format change nothing
        #expect(h.resolvingFormat(type: .both, extraArguments: ["-S", "res:720", "--format-sort-force"])
            == .formatUnavailable(.settings))
        // other hints are left alone
        #expect(ErrorHint.outdated.resolvingFormat(type: .video, extraArguments: ["-f", "b"]) == .outdated)
        #expect(ErrorHint.unavailable.resolvingFormat(type: .video, extraArguments: []) == .unavailable)
    }

    @Test func choosesFormat() {
        for tokens in [
            ["-f", "b"], ["--format", "bv*+ba/b"], ["-fbestvideo[height<=720]"], ["--format=b"],
            ["-t", "mp3"], ["--preset-alias", "AAC"], ["--preset-alias=mp3"], ["--embed-subs", "-f", "b"],
            // bundles, as ExtraArguments.check accepts them
            ["-4f", "b"], ["-xf", "ba"], ["-4fb"], ["-tmp3"], ["-4t", "aac"],
        ] {
            #expect(ErrorHint.choosesFormat(tokens), "\(tokens)")
        }
        for tokens in [
            [], ["-S", "res"], ["--format-sort", "res"], ["--format-sort-force"], ["-t", "mp4"],
            ["--preset-alias=mkv"], ["--merge-output-format", "mkv"], ["-F"],
            // a value that looks like an option is still a value
            ["--sub-langs", "-fr"], ["-4t", "mp4"],
        ] {
            #expect(!ErrorHint.choosesFormat(tokens), "\(tokens)")
        }
    }

    @Test func rateLimitedAndUnavailable() {
        #expect(hint("This content isn't available, try again later") == .rateLimited)
        #expect(hint("rate-limited by YouTube") == .rateLimited)
        #expect(ErrorHint.rateLimited.message == "The site is limiting requests. Try again later.")
        for text in ["Video unavailable", "Private video", "This video is not available"] {
            #expect(hint(text) == .unavailable, "\(text)")
        }
        #expect(ErrorHint.unavailable.message == "This video is unavailable.")
    }

    @Test func caseInsensitive() {
        #expect(hint("SIGN IN TO CONFIRM YOU'RE NOT A BOT")?.isSignIn == true)
        #expect(hint("video UNAVAILABLE") == .unavailable)
        #expect(hint("HTTP error 403") == .outdated)
    }

    @Test func cookieAccessWinsOverSignIn() {
        let both = "ERROR: Operation not permitted: Cookies.binarycookies\nSign in to confirm you're not a bot"
        #expect(hint(both, .safari, used: true) == .safariAccess)
        #expect(hint("failed to decrypt cookie\nnot a bot", .chrome, used: true) == .keychain(browser: .chrome))
        #expect(hint("could not find chrome cookies database\nnot a bot", .chrome) == .browserNotFound(browser: .chrome))
    }

    @Test func signInWinsOverUnavailableAndOutdated() {
        #expect(hint("Video unavailable. Sign in to confirm your age")?.isSignIn == true)
        #expect(hint("HTTP Error 403\nnot a bot")?.isSignIn == true)
    }

    @Test func unknownTextIsNil() {
        #expect(hint("") == nil)
        #expect(hint("ERROR: something strange happened") == nil)
        #expect(hint("[download] 42% of 10MiB") == nil)
    }

    @Test func messagesAreShort() {
        let all: [ErrorHint] = [
            .signIn(browser: nil, usedCookies: false), .signIn(browser: .brave, usedCookies: true),
            .safariAccess, .keychain(browser: .brave), .browserNotFound(browser: .chromium),
            .outdated, .rateLimited, .unavailable, .signInBrowserMissing,
            .formatUnavailable(.settings), .formatUnavailable(.videoOnly), .formatUnavailable(.noAudio),
            .formatUnavailable(.noAudioStream), .formatUnavailable(.customFormat),
        ]
        for hint in all { #expect(hint.message.count <= 80, "\(hint.message)") }
    }

    @Test func signInWithUninstalledBrowserSaysSo() {
        let plain = ErrorHint.signIn(browser: nil, usedCookies: false)
        // Sign-in off: the old advice stands
        #expect(plain.resolvingMissingBrowser(cookiesEnabled: false) == plain)
        #expect(plain.message.contains("Turn on Sign-in"))
        // Sign-in on but no installed browser: don't tell them to turn it on
        let missing = plain.resolvingMissingBrowser(cookiesEnabled: true)
        #expect(missing == .signInBrowserMissing)
        #expect(missing.message == "Your sign-in browser isn't installed. Choose another in Settings.")
        #expect(missing.message.count <= 70)
        #expect(missing.needsSignInSetting)  // still offers Open Settings
        // a browser was used: unchanged
        let used = ErrorHint.signIn(browser: .brave, usedCookies: true)
        #expect(used.resolvingMissingBrowser(cookiesEnabled: true) == used)
        #expect(ErrorHint.rateLimited.resolvingMissingBrowser(cookiesEnabled: true) == .rateLimited)
    }

    @Test func missingBrowserFallsBackToGenericName() {
        #expect(ErrorHint.keychain(browser: nil).message.contains("your browser"))
    }
}

struct CookieBrowserTests {
    @Test func bundleIdentifiers() {
        let expected: [CookieBrowser: String] = [
            .safari: "com.apple.Safari", .chrome: "com.google.Chrome", .firefox: "org.mozilla.firefox",
            .brave: "com.brave.Browser", .edge: "com.microsoft.edgemac", .chromium: "org.chromium.Chromium",
            .vivaldi: "com.vivaldi.Vivaldi", .opera: "com.operasoftware.Opera",
        ]
        for browser in CookieBrowser.allCases { #expect(browser.bundleIdentifier == expected[browser]) }
    }

    @Test func permissionNotes() {
        #expect(CookieBrowser.firefox.permissionNote == "No extra permission needed.")
        #expect(CookieBrowser.safari.permissionNote.contains("Full Disk Access"))
        #expect(CookieBrowser.chrome.permissionNote.contains("“Chrome Safe Storage”"))
    }

    @Test func cookiesOnlyWhenAskedFor() {
        let o = JobOptions(
            type: .both, resolution: "1080", container: "mp4", audioQuality: "source",
            audioFormat: "opus", folder: URL(fileURLWithPath: "/tmp"), cookiesBrowser: .chrome)
        let off = YtDlpArguments.build(for: o, purpose: .probe(only: nil), useCookies: false, url: "https://e.com")
        let on = YtDlpArguments.build(for: o, purpose: .probe(only: nil), useCookies: true, url: "https://e.com")
        #expect(!off.contains("--cookies-from-browser"))
        #expect(on.contains("--cookies-from-browser"))
        #expect(off.contains("--no-cookies") && off.contains("--no-cookies-from-browser"))
        #expect(on.contains("--no-cookies") && !on.contains("--no-cookies-from-browser"))
        for arg in off + on {
            #expect(arg != "--cookies" && arg != "-v" && arg != "--verbose" && arg != "--print-traffic")
        }
    }

    @Test func offByDefaultInJobOptions() {
        let suite = UserDefaults(suiteName: "downer-cookie-test-\(UUID().uuidString)")!
        #expect(JobOptions.current(suite).cookiesBrowser == nil)
        suite.set("safari", forKey: "cookiesBrowser")  // always installed on macOS
        #expect(JobOptions.current(suite).cookiesBrowser == nil)  // browser alone does not enable it
        suite.set(true, forKey: "cookiesEnabled")
        #expect(JobOptions.current(suite).cookiesBrowser == CookieBrowser.current(suite))
    }

    @Test func currentBrowserFollowsTheLiveSetting() {
        let suite = UserDefaults(suiteName: "downer-cookie-test-\(UUID().uuidString)")!
        let installed: (CookieBrowser) -> Bool = { _ in true }
        #expect(CookieBrowser.current(suite, isInstalled: installed) == nil)
        suite.set("safari", forKey: "cookiesBrowser")
        #expect(CookieBrowser.current(suite, isInstalled: installed) == nil)  // browser alone does not enable it
        suite.set(true, forKey: "cookiesEnabled")
        #expect(CookieBrowser.current(suite, isInstalled: installed) == .safari)
        suite.set("firefox", forKey: "cookiesBrowser")  // changed after a link was queued
        #expect(CookieBrowser.current(suite, isInstalled: installed) == .firefox)
        suite.set(false, forKey: "cookiesEnabled")  // switched off: queued links must not use cookies
        #expect(CookieBrowser.current(suite, isInstalled: installed) == nil)
        suite.set(true, forKey: "cookiesEnabled")
        suite.set("not-a-browser", forKey: "cookiesBrowser")
        #expect(CookieBrowser.current(suite, isInstalled: installed) == nil)
    }

    @Test func anUninstalledBrowserIsNeverSubstituted() {
        let suite = UserDefaults(suiteName: "downer-cookie-test-\(UUID().uuidString)")!
        suite.set(true, forKey: "cookiesEnabled")
        suite.set("chrome", forKey: "cookiesBrowser")
        #expect(CookieBrowser.current(suite, isInstalled: { $0 == .chrome }) == .chrome)
        // Chrome was uninstalled; Firefox is still there, but is not used instead
        #expect(CookieBrowser.current(suite, isInstalled: { $0 == .firefox }) == nil)
        suite.set("chrome", forKey: "cookiesBrowser")
        #expect(JobOptions.current(suite).cookiesBrowser == CookieBrowser.current(suite))
    }
}

struct FullDiskAccessTests {
    @Test func candidatePathsTryLegacyThenContainer() {
        let paths = FullDiskAccess.candidatePaths(home: "/Users/x")
        #expect(paths == [
            "/Users/x/Library/Cookies/Cookies.binarycookies",
            "/Users/x/Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies",
        ])
    }

    @Test func statusFromAttempts() {
        #expect(FullDiskAccess.status(fromAttempts: [ENOENT, nil]) == .granted)
        #expect(FullDiskAccess.status(fromAttempts: [nil, nil]) == .granted)
        #expect(FullDiskAccess.status(fromAttempts: [ENOENT, EPERM]) == .denied)
        #expect(FullDiskAccess.status(fromAttempts: [EACCES, ENOENT]) == .denied)
        #expect(FullDiskAccess.status(fromAttempts: [ENOENT, ENOENT]) == .noCookieFile)
        #expect(FullDiskAccess.status(fromAttempts: []) == .noCookieFile)
    }

    @Test func settingsLinksTargetFullDiskAccess() {
        #expect(FullDiskAccess.settingsURLs.count == 2)
        for url in FullDiskAccess.settingsURLs {
            #expect(url.scheme == "x-apple.systempreferences")
            #expect(url.absoluteString.hasSuffix("?Privacy_AllFiles"))
        }
    }
}

struct YtDlpEnvironmentTests {
    @Test func homeIsForcedAndUserSettingsKept() {
        let base = [
            "HOME": "/private/tmp/fake", "XDG_CONFIG_HOME": "/x/config", "XDG_DATA_HOME": "/y",
            "PATH": "/usr/bin", "LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8", "TMPDIR": "/var/folders/t/",
        ]
        let env = YtDlpEnvironment.make(base: base, ffmpegDirectory: "/opt/homebrew/bin", home: "/Users/x")
        #expect(env["HOME"] == "/Users/x")
        #expect(env["XDG_CONFIG_HOME"] == "/x/config")  // where yt-dlp finds the user's config
        #expect(env["XDG_DATA_HOME"] == "/y")
        #expect(env["PATH"] == "/opt/homebrew/bin:/usr/bin")
        #expect(env["LANG"] == "en_US.UTF-8")
        #expect(env["LC_ALL"] == "en_US.UTF-8")
        #expect(env["TMPDIR"] == "/var/folders/t/")
    }

    @Test func proxiesArePreserved() {
        let proxies = [
            "HTTP_PROXY": "http://p:1", "HTTPS_PROXY": "http://p:2", "ALL_PROXY": "socks5://p:3", "NO_PROXY": "localhost",
            "http_proxy": "http://p:1", "https_proxy": "http://p:2", "all_proxy": "socks5://p:3", "no_proxy": "localhost",
        ]
        let env = YtDlpEnvironment.make(base: proxies, ffmpegDirectory: nil, home: "/Users/x")
        for (key, value) in proxies { #expect(env[key] == value, "\(key)") }
    }

    @Test func pythonAndLoaderInjectionIsDropped() {
        let base = [
            "PYTHONPATH": "/evil", "PYTHONHOME": "/evil", "PYTHONSTARTUP": "/evil.py", "PYTHONUSERBASE": "/evil",
            "PYTHONBREAKPOINT": "os.system", "DYLD_INSERT_LIBRARIES": "/evil.dylib", "PATH": "/usr/bin",
        ]
        let env = YtDlpEnvironment.make(base: base, ffmpegDirectory: nil, home: "/Users/x")
        #expect(env.keys.allSatisfy { !$0.hasPrefix("PYTHON") && !$0.hasPrefix("DYLD_") })
        #expect(env["PATH"] == "/usr/bin")
    }

    @Test func pathUntouchedWithoutFfmpegDirectory() {
        let env = YtDlpEnvironment.make(base: ["PATH": "/usr/bin"], ffmpegDirectory: nil, home: "/Users/x")
        #expect(env["PATH"] == "/usr/bin")
    }

    @Test func missingPathGetsNoEmptyEntry() {
        let env = YtDlpEnvironment.make(base: [:], ffmpegDirectory: "/opt/homebrew/bin", home: "/Users/x")
        #expect(env["PATH"] == "/opt/homebrew/bin")
        #expect(YtDlpEnvironment.make(base: [:], ffmpegDirectory: nil, home: "/Users/x")["PATH"] == nil)
    }
}

struct FailureReasonTests {
    @Test func prefixIsStripped() {
        #expect(PlaylistTracker.reason(from: "ERROR: [youtube] abc123: Video unavailable") == "Video unavailable")
    }

    @Test func longReasonsAreCapped() {
        let long = "ERROR: [youtube] abc123: " + String(repeating: "x", count: 400)
        #expect(PlaylistTracker.reason(from: long).count == 140)
    }
}

struct AutoRetryTests {
    @Test func webpageErrorsAreTransient() {
        #expect(DownloadJob.isTransient("Unable to download webpage: HTTP Error 503"))
        #expect(DownloadJob.isTransient("Unable to download webpage: HTTP Error 503: Service Unavailable"))
        #expect(DownloadJob.isTransient("Unable to download webpage: <urlopen error timed out>"))
        #expect(DownloadJob.isTransient("Unable to download video data: HTTP Error 502: Bad Gateway message"))
    }

    @Test func permanentErrorsAreNotRetried() {
        #expect(!DownloadJob.isTransient("Sign in to confirm your age. This video may be inappropriate"))
        #expect(!DownloadJob.isTransient("This video is age-restricted"))
        #expect(!DownloadJob.isTransient("Age verification is required"))
        #expect(!DownloadJob.isTransient("Video unavailable"))
        #expect(!DownloadJob.isTransient("Private video"))
        #expect(!DownloadJob.isTransient(nil))
    }
}
