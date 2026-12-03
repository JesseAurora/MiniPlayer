// MiniPlayer: a simple offline mp3 player for macOS.
// Frosted-glass window + global hotkeys that work from any app.
//
// Build:  swiftc -O main.swift -o MiniPlayer
// Run:    ./MiniPlayer
//
// Global hotkeys (no special permissions needed):
//   Ctrl+Opt+P      play / pause
//   Ctrl+Opt+Right  next track
//   Ctrl+Opt+Left   previous track
//   Ctrl+Opt+Up     volume up
//   Ctrl+Opt+Down   volume down

import AppKit
import AVFoundation
import Carbon
import MediaPlayer
import SwiftUI

// MARK: - Player

final class Player: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var tracks: [URL] = []
    @Published var currentIndex: Int? = nil
    @Published var isPlaying = false
    @Published var position: Double = 0
    @Published var duration: Double = 0
    @Published var volume: Double = 0.8 {
        didSet { audio?.volume = Float(volume) }
    }

    var isSeeking = false  // true while the user drags the slider

    private var audio: AVAudioPlayer?
    private var timer: Timer?
    private let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "wav", "aiff", "flac"]

    override init() {
        super.init()
        setupMediaKeys()
        // Reopen the last folder automatically.
        if let path = UserDefaults.standard.string(forKey: "lastFolder") {
            loadFolder(URL(fileURLWithPath: path))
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
            UserDefaults.standard.set(url.path, forKey: "lastFolder")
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
    }

    // MARK: Transport

    func play(_ index: Int) {
        guard tracks.indices.contains(index) else { return }
        do {
            let p = try AVAudioPlayer(contentsOf: tracks[index])
            p.delegate = self
            p.volume = Float(volume)
            p.prepareToPlay()
            p.play()
            audio = p
            currentIndex = index
            duration = p.duration
            position = 0
            isPlaying = true
            startTimer()
            updateNowPlaying()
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
        } else if !tracks.isEmpty {
            play(currentIndex ?? 0)
        }
    }

    func next() {
        guard !tracks.isEmpty else { return }
        play(((currentIndex ?? -1) + 1) % tracks.count)
    }

    func previous() {
        guard !tracks.isEmpty else { return }
        // Like most players: restart the song if it's already past 3 seconds.
        if position > 3, let a = audio {
            a.currentTime = 0
            position = 0
            return
        }
        let i = ((currentIndex ?? 0) - 1 + tracks.count) % tracks.count
        play(i)
    }

    func seek(to time: Double) {
        audio?.currentTime = time
        position = time
    }

    func changeVolume(by delta: Double) {
        volume = min(1, max(0, volume + delta))
    }

    // Auto-advance when a song ends.
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { self.next() }
    }

    // MARK: Helpers

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self = self, let a = self.audio, !self.isSeeking else { return }
            self.position = a.currentTime
        }
    }

    // Keyboard media keys (F7/F8/F9) also work, via the system "Now Playing" center.
    private func setupMediaKeys() {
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

// MARK: - Global hotkeys (Carbon; works without Accessibility permission)

final class HotKeys {
    static let shared = HotKeys()
    fileprivate var handlers: [UInt32: () -> Void] = [:]
    private var refs: [EventHotKeyRef?] = []
    private var installed = false

    func register(keyCode: Int, modifiers: Int, action: @escaping () -> Void) {
        installHandlerIfNeeded()
        let id = UInt32(handlers.count + 1)
        handlers[id] = action
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x4D50_3350), id: id)  // 'MP3P'
        RegisterEventHotKey(
            UInt32(keyCode), UInt32(modifiers), hotKeyID, GetApplicationEventTarget(), 0, &ref)
        refs.append(ref)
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
            HStack(spacing: 30) {
                Button(action: player.previous) { Image(systemName: "backward.fill").font(.system(size: 22)) }
                Button(action: player.togglePlayPause) {
                    Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 48))
                }
                Button(action: player.next) { Image(systemName: "forward.fill").font(.system(size: 22)) }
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
                Text("\(player.tracks.count) tracks").font(.caption).foregroundColor(.secondary)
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
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 14)
        .frame(minWidth: 360, minHeight: 520)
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
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 620),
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

        // Global hotkeys: Ctrl+Opt + key
        let mods = controlKey | optionKey
        HotKeys.shared.register(keyCode: kVK_ANSI_P, modifiers: mods) { [player] in player.togglePlayPause() }
        HotKeys.shared.register(keyCode: kVK_RightArrow, modifiers: mods) { [player] in player.next() }
        HotKeys.shared.register(keyCode: kVK_LeftArrow, modifiers: mods) { [player] in player.previous() }
        HotKeys.shared.register(keyCode: kVK_UpArrow, modifiers: mods) { [player] in player.changeVolume(by: 0.1) }
        HotKeys.shared.register(keyCode: kVK_DownArrow, modifiers: mods) { [player] in player.changeVolume(by: -0.1) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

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
