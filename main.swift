// MiniPlayer: a simple offline mp3 player for macOS.
// Frosted-glass window, remembers your last song, in-order or shuffle,
// and global keys that work from any app.
//
// Build:  swiftc -O main.swift -o MiniPlayer
// Run:    ./MiniPlayer
//
// Global hotkeys (Ctrl+Opt + key):
//   P  play/pause   Right  next   Left  previous   Up/Down  volume
// Keyboard media keys (F7 / F8 / F9) also work once you allow
// MiniPlayer in System Settings > Privacy & Security > Accessibility.

import AppKit
import AVFoundation
import Carbon
import MediaPlayer
import SwiftUI

enum PlayMode: String {
    case sequential  // play the list in order, loop at the end
    case shuffle     // random next track
}

// MARK: - Player

final class Player: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var tracks: [URL] = []
    @Published var currentIndex: Int? = nil
    @Published var isPlaying = false
    @Published var position: Double = 0
    @Published var duration: Double = 0
    @Published var hotkeyStatus = ""
    @Published var mediaKeyStatus = ""

    @Published var volume: Double = 0.8 {
        didSet {
            audio?.volume = Float(volume)
            UserDefaults.standard.set(volume, forKey: "volume")
        }
    }
    @Published var playMode: PlayMode = .sequential {
        didSet { UserDefaults.standard.set(playMode.rawValue, forKey: "playMode") }
    }

    var isSeeking = false  // true while the user drags the slider

    private var audio: AVAudioPlayer?
    private var timer: Timer?
    private var tickCount = 0
    private var history: [Int] = []  // played tracks, so "previous" works in shuffle mode
    private let defaults = UserDefaults.standard
    private let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "wav", "aiff", "flac"]

    override init() {
        super.init()
        if let v = defaults.object(forKey: "volume") as? Double { volume = v }
        if let m = defaults.string(forKey: "playMode"), let mode = PlayMode(rawValue: m) { playMode = mode }
        setupMediaCommands()

        // Reopen the last folder and get ready on the last song (paused).
        if let path = defaults.string(forKey: "lastFolder") {
            loadFolder(URL(fileURLWithPath: path))
            restoreLastSession()
        }
    }

    var currentTitle: String {
        guard let i = currentIndex, tracks.indices.contains(i) else { return "Nothing playing" }
        return tracks[i].deletingPathExtension().lastPathComponent
    }

    // MARK: Library

    func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose a folder with your music"
        if panel.runModal() == .OK, let url = panel.url {
            defaults.set(url.path, forKey: "lastFolder")
            loadFolder(url)
        }
    }

    func loadFolder(_ folder: URL) {
        var found: [URL] = []
        if let e = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        {
            for case let url as URL in e where audioExtensions.contains(url.pathExtension.lowercased()) {
                found.append(url)
            }
        }
        found.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        tracks = found
        history.removeAll()
    }

    // MARK: Remember last song

    func saveSession() {
        guard let i = currentIndex, tracks.indices.contains(i) else { return }
        defaults.set(tracks[i].path, forKey: "lastTrack")
        defaults.set(audio?.currentTime ?? 0, forKey: "lastPosition")
    }

    /// Loads the last song at the last position, paused (so it doesn't blast
    /// music the moment you launch the app). Press play to resume.
    private func restoreLastSession() {
        guard let path = defaults.string(forKey: "lastTrack"),
              let index = tracks.firstIndex(where: { $0.path == path }) else { return }
        load(index, autoplay: false, startAt: defaults.double(forKey: "lastPosition"))
    }

    // MARK: Transport

    func play(_ index: Int) {
        load(index, autoplay: true, startAt: 0)
    }

    private func load(_ index: Int, autoplay: Bool, startAt: Double) {
        guard tracks.indices.contains(index) else { return }
        do {
            let p = try AVAudioPlayer(contentsOf: tracks[index])
            audio?.stop()
            p.delegate = self
            p.volume = Float(volume)
            p.prepareToPlay()
            if startAt > 0, startAt < p.duration - 2 { p.currentTime = startAt }
            if autoplay { p.play() }
            audio = p
            currentIndex = index
            duration = p.duration
            position = p.currentTime
            isPlaying = autoplay
            startTimer()
            updateNowPlaying()
            saveSession()
        } catch {
            NSLog("Cannot play \(tracks[index].lastPathComponent): \(error)")
            isPlaying = false
        }
    }

    func togglePlayPause() {
        if let a = audio {
            if a.isPlaying {
                a.pause()
                isPlaying = false
            } else {
                a.play()
                isPlaying = true
            }
            updateNowPlaying()
            saveSession()
        } else if !tracks.isEmpty {
            play(currentIndex ?? 0)
        }
    }

    func next() {
        guard !tracks.isEmpty else { return }
        let current = currentIndex
        let target: Int
        switch playMode {
        case .sequential:
            target = ((current ?? -1) + 1) % tracks.count
        case .shuffle:
            if tracks.count == 1 {
                target = 0
            } else {
                var r = Int.random(in: 0..<tracks.count)
                while r == current { r = Int.random(in: 0..<tracks.count) }  // never repeat the same song
                target = r
            }
            if let c = current {
                history.append(c)
                if history.count > 200 { history.removeFirst() }
            }
        }
        play(target)
    }

    func previous() {
        guard !tracks.isEmpty else { return }
        // Like most players: restart the song if it's already past 3 seconds.
        if position > 3, let a = audio {
            a.currentTime = 0
            position = 0
            return
        }
        if playMode == .shuffle, let last = history.popLast() {
            play(last)
            return
        }
        play(((currentIndex ?? 0) - 1 + tracks.count) % tracks.count)
    }

    func toggleMode() {
        playMode = (playMode == .sequential) ? .shuffle : .sequential
    }

    func seek(to time: Double) {
        audio?.currentTime = time
        position = time
    }

    func changeVolume(by delta: Double) {
        volume = min(1, max(0, volume + delta))
    }

    // Auto-advance when a song ends (respects in-order / shuffle).
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { self.next() }
    }

    // MARK: Helpers

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self = self, let a = self.audio, !self.isSeeking else { return }
            self.position = a.currentTime
            self.tickCount += 1
            if self.tickCount % 20 == 0 { self.saveSession() }  // every ~5 s
        }
    }

    // Fallback for media keys when the Accessibility tap below isn't enabled.
    private func setupMediaCommands() {
        let cc = MPRemoteCommandCenter.shared()
        _ = cc.togglePlayPauseCommand.addTarget { [weak self] _ in self?.togglePlayPause(); return .success }
        _ = cc.playCommand.addTarget { [weak self] _ in
            if self?.isPlaying == false { self?.togglePlayPause() }
            return .success
        }
        _ = cc.pauseCommand.addTarget { [weak self] _ in
            if self?.isPlaying == true { self?.togglePlayPause() }
            return .success
        }
        _ = cc.nextTrackCommand.addTarget { [weak self] _ in self?.next(); return .success }
        _ = cc.previousTrackCommand.addTarget { [weak self] _ in self?.previous(); return .success }
    }

    private func updateNowPlaying() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: currentTitle,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: audio?.currentTime ?? 0,
        ]
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }
}

// MARK: - Global hotkeys (Carbon; no permission needed)

final class HotKeys {
    static let shared = HotKeys()
    fileprivate var handlers: [UInt32: () -> Void] = [:]
    private var refs: [EventHotKeyRef?] = []
    private var installed = false

    /// Returns false if macOS refused, usually because another app already
    /// owns that key combination (e.g. Rectangle uses Ctrl+Opt+Arrows).
    func register(keyCode: Int, modifiers: Int, action: @escaping () -> Void) -> Bool {
        installHandlerIfNeeded()
        let id = UInt32(handlers.count + 1)
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x4D50_3350), id: id)  // 'MP3P'
        let status = RegisterEventHotKey(
            UInt32(keyCode), UInt32(modifiers), hotKeyID, GetApplicationEventTarget(), 0, &ref)
        if status != noErr {
            NSLog("RegisterEventHotKey failed for keyCode \(keyCode): OSStatus \(status)")
            return false
        }
        handlers[id] = action
        refs.append(ref)
        return true
    }

    private func installHandlerIfNeeded() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ -> OSStatus in
                var hotKeyID = EventHotKeyID()
                GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                    nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
                DispatchQueue.main.async { HotKeys.shared.handlers[hotKeyID.id]?() }
                return noErr
            }, 1, &spec, nil, nil)
    }
}

// MARK: - Keyboard media keys (F7 / F8 / F9)
// macOS only delivers these to apps that ask for them through an event tap,
// which needs the Accessibility permission. Without it, the keys go to
// Music.app (or do nothing), which is why they seem "dead" in other players.

final class MediaKeyTap {
    static let shared = MediaKeyTap()
    var onKey: ((Int) -> Void)?  // 16 = play/pause, 17 = next, 18 = previous
    fileprivate var tap: CFMachPort?

    /// Returns false while macOS refuses (permission not granted yet).
    func start() -> Bool {
        if tap != nil { return true }
        let mask = CGEventMask(1 << 14)  // NX_SYSDEFINED events carry media keys
        guard let t = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, _ in
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let t = MediaKeyTap.shared.tap { CGEvent.tapEnable(tap: t, enable: true) }
                    return Unmanaged.passUnretained(event)
                }
                guard type.rawValue == 14,
                      let ns = NSEvent(cgEvent: event),
                      ns.subtype.rawValue == 8
                else { return Unmanaged.passUnretained(event) }

                let keyCode = (ns.data1 & 0xFFFF_0000) >> 16
                let keyDown = ((ns.data1 & 0xFF00) >> 8) == 0xA
                guard keyCode == 16 || keyCode == 17 || keyCode == 18 else {
                    return Unmanaged.passUnretained(event)
                }
                if keyDown { DispatchQueue.main.async { MediaKeyTap.shared.onKey?(keyCode) } }
                return nil  // swallow it so Music.app doesn't launch
            },
            userInfo: nil)
        else { return false }

        tap = t
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        return true
    }
}

// MARK: - UI

func formatTime(_ t: Double) -> String {
    let s = Int(t.isFinite ? t : 0)
    return String(format: "%d:%02d", s / 60, s % 60)
}

struct ContentView: View {
    @ObservedObject var player: Player

    var body: some View {
        VStack(spacing: 14) {
            // Now playing
            VStack(spacing: 4) {
                Image(systemName: "music.note")
                    .font(.system(size: 34, weight: .light))
                    .opacity(0.8)
                Text(player.currentTitle)
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .padding(.top, 18)

            // Seek bar
            VStack(spacing: 2) {
                Slider(
                    value: Binding(get: { player.position }, set: { player.position = $0 }),
                    in: 0...max(player.duration, 1),
                    onEditingChanged: { editing in
                        player.isSeeking = editing
                        if !editing { player.seek(to: player.position) }
                    })
                HStack {
                    Text(formatTime(player.position))
                    Spacer()
                    Text(formatTime(player.duration))
                }
                .font(.caption)
                .foregroundColor(.secondary)
            }

            // Controls
            HStack(spacing: 28) {
                Button(action: player.toggleMode) {
                    Image(systemName: player.playMode == .shuffle ? "shuffle" : "repeat")
                        .font(.system(size: 18))
                        .opacity(player.playMode == .shuffle ? 1 : 0.6)
                }
                .help(player.playMode == .shuffle ? "Shuffle (click for in-order)" : "In order (click for shuffle)")

                Button(action: player.previous) { Image(systemName: "backward.fill").font(.system(size: 22)) }
                Button(action: player.togglePlayPause) {
                    Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 48))
                }
                Button(action: player.next) { Image(systemName: "forward.fill").font(.system(size: 22)) }

                Color.clear.frame(width: 18, height: 1)  // balances the mode button on the left
            }
            .buttonStyle(.plain)

            // Volume
            HStack(spacing: 8) {
                Image(systemName: "speaker.fill").font(.caption)
                Slider(value: $player.volume, in: 0...1)
                Image(systemName: "speaker.wave.3.fill").font(.caption)
            }

            Divider().opacity(0.4)

            // Playlist
            HStack {
                Text("\(player.tracks.count) tracks · \(player.playMode == .shuffle ? "Shuffle" : "In order")")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Button("Open Folder…") { player.pickFolder() }
            }

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(Array(player.tracks.enumerated()), id: \.offset) { i, url in
                        HStack {
                            Image(systemName: player.currentIndex == i && player.isPlaying ? "speaker.wave.2.fill" : "music.note")
                                .frame(width: 18)
                                .opacity(player.currentIndex == i ? 1 : 0.4)
                            Text(url.deletingPathExtension().lastPathComponent)
                                .lineLimit(1)
                            Spacer()
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.white.opacity(player.currentIndex == i ? 0.18 : 0)))
                        .contentShape(Rectangle())
                        .onTapGesture { player.play(i) }
                    }
                }
            }

            // Key status: tells you exactly what is and isn't working.
            VStack(spacing: 2) {
                Text(player.hotkeyStatus)
                Text(player.mediaKeyStatus)
            }
            .font(.system(size: 10))
            .foregroundColor(.secondary)
            .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 12)
        .frame(minWidth: 360, minHeight: 560)
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    let player = Player()

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()

        // Frosted glass: a visual-effect view behind a transparent SwiftUI view.
        let glass = NSVisualEffectView()
        glass.material = .hudWindow
        glass.blendingMode = .behindWindow
        glass.state = .active

        let host = NSHostingView(rootView: ContentView(player: player))

        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 660),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.contentView = glass
        host.frame = glass.bounds
        host.autoresizingMask = [.width, .height]
        glass.addSubview(host)

        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: .vibrantDark)  // light text on glass
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        setupHotKeys()
        setupMediaKeys()
    }

    func applicationWillTerminate(_ notification: Notification) {
        player.saveSession()  // remember the song and position
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    // Ctrl+Opt + P / arrows
    private func setupHotKeys() {
        let mods = controlKey | optionKey
        var failed: [String] = []
        func reg(_ name: String, _ key: Int, _ action: @escaping () -> Void) {
            if !HotKeys.shared.register(keyCode: key, modifiers: mods, action: action) { failed.append(name) }
        }
        reg("P", kVK_ANSI_P) { [player] in player.togglePlayPause() }
        reg("→", kVK_RightArrow) { [player] in player.next() }
        reg("←", kVK_LeftArrow) { [player] in player.previous() }
        reg("↑", kVK_UpArrow) { [player] in player.changeVolume(by: 0.1) }
        reg("↓", kVK_DownArrow) { [player] in player.changeVolume(by: -0.1) }

        player.hotkeyStatus = failed.isEmpty
            ? "Global keys ready: ⌃⌥P play/pause · ⌃⌥←/→ prev/next · ⌃⌥↑/↓ volume"
            : "⌃⌥ + \(failed.joined(separator: " ")) is taken by another app (Rectangle? Raycast?)"
    }

    // F7 / F8 / F9 (needs the Accessibility permission, granted once)
    private func setupMediaKeys() {
        MediaKeyTap.shared.onKey = { [player] code in
            switch code {
            case 16: player.togglePlayPause()
            case 17: player.next()
            case 18: player.previous()
            default: break
            }
        }

        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)  // shows the system prompt if not allowed yet

        if MediaKeyTap.shared.start() {
            player.mediaKeyStatus = "Media keys F7/F8/F9: on"
            return
        }
        player.mediaKeyStatus = "Media keys F7/F8/F9: allow MiniPlayer in Settings > Privacy & Security > Accessibility"
        // Keep trying, so they start working right after you tick the box (no relaunch).
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] t in
            if MediaKeyTap.shared.start() {
                self?.player.mediaKeyStatus = "Media keys F7/F8/F9: on"
                t.invalidate()
            }
        }
    }

    private func buildMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appItem.submenu = appMenu
        appMenu.addItem(withTitle: "Quit MiniPlayer", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let fileItem = NSMenuItem()
        main.addItem(fileItem)
        let fileMenu = NSMenu(title: "File")
        fileItem.submenu = fileMenu
        let open = NSMenuItem(title: "Open Folder…", action: #selector(openFolder), keyEquivalent: "o")
        open.target = self
        fileMenu.addItem(open)

        let playItem = NSMenuItem()
        main.addItem(playItem)
        let playMenu = NSMenu(title: "Playback")
        playItem.submenu = playMenu
        let toggle = NSMenuItem(title: "Play / Pause", action: #selector(togglePlay), keyEquivalent: " ")
        toggle.keyEquivalentModifierMask = []
        toggle.target = self
        playMenu.addItem(toggle)

        NSApp.mainMenu = main
    }

    @objc func openFolder() { player.pickFolder() }
    @objc func togglePlay() { player.togglePlayPause() }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
