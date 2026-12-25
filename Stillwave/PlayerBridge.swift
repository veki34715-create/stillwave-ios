import Foundation
import UIKit
import WebKit
import MediaPlayer
import AVFoundation

final class PlayerBridge: NSObject {
    static let shared = PlayerBridge()

    private weak var webView: WKWebView?
    private var playing = false
    private var title = ""
    private var artist = ""
    private var artworkUrl = ""
    private var artwork: UIImage?
    private var artCache: [String: UIImage] = [:]
    private var artOrder: [String] = []
    private var durationMs: Double = 0
    private var positionMs: Double = 0
    private var positionAt: TimeInterval = Date().timeIntervalSince1970
    private var commandsReady = false
    private var sessionReady = false
    private var resumeAfterInterruption = false
    private var loadingArt: String = ""

    private override init() {
        super.init()
    }

    func attach(_ webView: WKWebView) {
        self.webView = webView
    }

    func activate() {
        setupSession()
        setupCommands()
    }

    private func setupSession() {
        guard !sessionReady else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
            sessionReady = true
            NotificationCenter.default.addObserver(self, selector: #selector(onInterruption(_:)), name: AVAudioSession.interruptionNotification, object: nil)
        } catch {
            sessionReady = false
        }
    }

    private func reactivateSession() {
        do {
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            // retry on next playback start
        }
    }

    private func setupCommands() {
        guard !commandsReady else { return }
        commandsReady = true
        let c = MPRemoteCommandCenter.shared()

        c.playCommand.isEnabled = true
        c.playCommand.addTarget { [weak self] _ in
            self?.send("play")
            return .success
        }
        c.pauseCommand.isEnabled = true
        c.pauseCommand.addTarget { [weak self] _ in
            self?.send("pause")
            return .success
        }
        c.togglePlayPauseCommand.isEnabled = true
        c.togglePlayPauseCommand.addTarget { [weak self] _ in
            self?.send("toggle")
            return .success
        }
        c.stopCommand.isEnabled = false
        c.nextTrackCommand.isEnabled = true
        c.nextTrackCommand.addTarget { [weak self] _ in
            self?.send("next")
            return .success
        }
        c.previousTrackCommand.isEnabled = true
        c.previousTrackCommand.addTarget { [weak self] _ in
            self?.send("prev")
            return .success
        }
        c.changePlaybackPositionCommand.isEnabled = true
        c.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self?.send("seek", e.positionTime)
            return .success
        }
        c.skipForwardCommand.isEnabled = true
        c.skipForwardCommand.preferredIntervals = [15]
        c.skipForwardCommand.addTarget { [weak self] _ in
            self?.send("forward")
            return .success
        }
        c.skipBackwardCommand.isEnabled = true
        c.skipBackwardCommand.preferredIntervals = [15]
        c.skipBackwardCommand.addTarget { [weak self] _ in
            self?.send("back")
            return .success
        }
        c.seekForwardCommand.isEnabled = false
        c.seekBackwardCommand.isEnabled = false
        c.ratingCommand.isEnabled = false
        c.likeCommand.isEnabled = false
        c.dislikeCommand.isEnabled = false
        c.bookmarkCommand.isEnabled = false
    }

    private func send(_ cmd: String, _ arg: Double? = nil) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let wv = self.webView else { return }
            let js: String
            if let a = arg {
                js = "window.__stillwaveRemote&&window.__stillwaveRemote(\(J.jsonQuote(cmd)),\(a));"
            } else {
                js = "window.__stillwaveRemote&&window.__stillwaveRemote(\(J.jsonQuote(cmd)));"
            }
            wv.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    // MARK: - Messages from the web app

    func handle(_ body: Any) {
        guard let m = body as? [String: Any], let type = m["type"] as? String else { return }
        if type == "setPlaying" {
            let now = Date().timeIntervalSince1970
            let wasPlaying = playing
            playing = (m["playing"] as? Bool) ?? J.bool(m["playing"])
            title = (m["title"] as? String) ?? ""
            artist = (m["artist"] as? String) ?? ""
            let art = (m["artwork"] as? String) ?? ""
            let dur = max(0, J.num(m["durationMs"]))
            let pos = max(0, J.num(m["positionMs"]))
            if playing && !wasPlaying { reactivateSession() }
            durationMs = dur
            positionMs = pos
            positionAt = now
            if art != artworkUrl {
                artworkUrl = art
                artwork = artCache[art]
                if artwork == nil && !art.isEmpty { loadArt(art) }
            }
            updateNowPlaying()
        } else if type == "setPosition" {
            let pos = max(0, J.num(m["positionMs"]))
            let dur = J.num(m["durationMs"])
            positionMs = pos
            if dur > 0 { durationMs = dur }
            positionAt = Date().timeIntervalSince1970
            updateNowPlaying()
        } else if type == "retry" {
            DispatchQueue.main.async { [weak self] in
                self?.webView?.reload()
            }
        }
    }

    private func currentPosition() -> Double {
        let dur = durationMs / 1000.0
        var pos = positionMs / 1000.0
        if playing {
            pos += max(0, Date().timeIntervalSince1970 - positionAt)
            if dur > 0 { pos = min(pos, dur) }
        }
        return max(0, pos)
    }

    private func updateNowPlaying() {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: artist,
            MPMediaItemPropertyPlaybackDuration: durationMs / 1000.0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentPosition(),
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
        if let img = artwork {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        if #available(iOS 13.0, *) {
            MPNowPlayingInfoCenter.default().playbackState = playing ? .playing : .paused
        }
    }

    private func loadArt(_ url: String) {
        if loadingArt == url { return }
        loadingArt = url
        guard let u = URL(string: url), let scheme = u.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return }
        var req = URLRequest(url: u)
        req.timeoutInterval = 10
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        let task = URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let self = self else { return }
            var img: UIImage?
            if let d = data, d.count <= 8_000_000, let decoded = UIImage(data: d) {
                img = PlayerBridge.shrink(decoded, maxSide: 768)
            }
            DispatchQueue.main.async {
                if self.loadingArt == url { self.loadingArt = "" }
                guard let image = img else { return }
                self.cacheArt(url, image)
                if self.artworkUrl == url {
                    self.artwork = image
                    self.updateNowPlaying()
                }
            }
        }
        task.resume()
    }

    private func cacheArt(_ url: String, _ image: UIImage) {
        if artCache[url] != nil { return }
        artCache[url] = image
        artOrder.append(url)
        while artOrder.count > 16 {
            let old = artOrder.removeFirst()
            artCache.removeValue(forKey: old)
        }
    }

    private static func shrink(_ image: UIImage, maxSide: CGFloat) -> UIImage {
        let w = image.size.width
        let h = image.size.height
        let big = max(w, h)
        if big <= maxSide || big <= 0 { return image }
        let scale = maxSide / big
        let target = CGSize(width: max(1, (w * scale).rounded()), height: max(1, (h * scale).rounded()))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    @objc private func onInterruption(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if type == .began {
                self.resumeAfterInterruption = self.playing
            } else if type == .ended {
                self.reactivateSession()
                let optsRaw = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt) ?? 0
                let opts = AVAudioSession.InterruptionOptions(rawValue: optsRaw)
                if opts.contains(.shouldResume) && self.resumeAfterInterruption {
                    self.send("play")
                }
                self.resumeAfterInterruption = false
            }
        }
    }
}
