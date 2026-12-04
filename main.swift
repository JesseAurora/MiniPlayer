// MiniPlayer: a simple offline music player for macOS.
// Frosted-glass window: song details on the left, song list on the right,
// global key hints on top. Remembers your last song. In-order or shuffle.
//
// Build:  swiftc -O main.swift -o MiniPlayer
// Run:    ./MiniPlayer
//
// Global keys (work from any app; need the Accessibility permission, granted once):
//   fn + Up       play / pause (delivered as Page Up)
//   fn + Left     previous song (delivered as Home)
//   fn + Right    next song (delivered as End)
//   fn + Down     show / bring MiniPlayer to front (delivered as Page Down)
//   (Also supports legacy fn + Space and double-tap fn if not intercepted by macOS Dictation/Globe)
// The keyboard media keys (F7 / F8 / F9) work too.
//
// NOTE: on a Mac keyboard, fn + Left / Right / Up / Down are delivered by hardware
// as Home / End / Page Up / Page Down, so those four navigation keys are used while
// MiniPlayer runs. Plain arrow keys are never touched.

import AppKit
import ApplicationServices
import AVFoundation
import MediaPlayer
import SwiftUI

let accent = Color(red: 0.93, green: 0.35, blue: 0.55)       // pink from the icon
let accentSoft = Color(red: 0.96, green: 0.66, blue: 0.58)   // peach end of the gradient

enum PlayMode: String {
    case sequential  // play the list in order, loop at the end
    case shuffle     // random next song
}

struct TrackInfo {
    var title: String
    var artist: String? = nil
    var album: String? = nil
    var artwork: NSImage? = nil
}

// MARK: - Player

final class Player: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var tracks: [URL] = []
    @Published var currentIndex: Int? = nil
    @Published var info = TrackInfo(title: "Nothing playing")
    @Published var isPlaying = false
    @Published var position: Double = 0
    @Published var duration: Double = 0
    @Published var keysActive = false      // global keys are on
    @Published var lastFnKey = ""          // last fn+key seen (handy for debugging)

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
    private var history: [Int] = []  // played songs, so "previous" works in shuffle mode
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

    var currentTitle: String { info.title }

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
            loadInfo(for: tracks[index])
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

    // Auto-advance when a song ends (respects in-order / shuffle).
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { self.next() }
    }

    // MARK: Song details (title / artist / album / cover art from the file's tags)

    private func loadInfo(for url: URL) {
        let fallback = url.deletingPathExtension().lastPathComponent
        info = TrackInfo(title: fallback)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let asset = AVURLAsset(url: url)
            let meta = asset.commonMetadata
            func item(_ id: AVMetadataIdentifier) -> AVMetadataItem? {
                AVMetadataItem.metadataItems(from: meta, filteredByIdentifier: id).first
            }
            let title = item(.commonIdentifierTitle)?.stringValue
            let artist = item(.commonIdentifierArtist)?.stringValue
            let album = item(.commonIdentifierAlbumName)?.stringValue
            var art: NSImage? = nil
            if let data = item(.commonIdentifierArtwork)?.dataValue { art = NSImage(data: data) }

            DispatchQueue.main.async {
                guard let self = self,
                      let i = self.currentIndex, self.tracks.indices.contains(i),
                      self.tracks[i] == url else { return }  // user already skipped on
                let t = (title?.isEmpty == false) ? title! : fallback
                self.info = TrackInfo(title: t, artist: artist, album: album, artwork: art)
                self.updateNowPlaying()
            }
        }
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

    // Fallback for media keys when the global key tap below isn't enabled yet.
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
            MPMediaItemPropertyTitle: info.title,
            MPMediaItemPropertyArtist: info.artist ?? "",
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: audio?.currentTime ?? 0,
        ]
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }
}

// MARK: - Global keys: fn+Up / fn+Down / fn+Left / fn+Right, plus F7-F9 media keys
//
// One event tap handles all of them. It needs the Accessibility permission.
//
// How fn works on a Mac keyboard:
//  - fn + Left   -> hardware translates to Home      (key code 115)
//  - fn + Right  -> hardware translates to End       (key code 119)
//  - fn + Up     -> hardware translates to Page Up   (key code 116)
//  - fn + Down   -> hardware translates to Page Down (key code 121)
//  - Because macOS hijacks fn+Space (Input Source / Emoji) and double-fn (Dictation)
//    at the WindowServer level before CGEventTap sees them, mapping all 4 controls
//    to fn + Arrow keys bypasses OS interception completely.

final class GlobalKeys {
    static let shared = GlobalKeys()

    enum Action { case playPause, next, previous, showApp }

    var onAction: ((Action) -> Void)?
    var onFnKey: ((Int) -> Void)?
    fileprivate var tap: CFMachPort?

    // State for optional double-tap fn (works if Dictation shortcut is disabled in System Settings)
    private var fnIsDown = false
    private var fnUsedWithOtherKey = false
    private var lastFnTapTime: TimeInterval = 0

    /// Returns false while macOS refuses (permission not granted yet).
    func start() -> Bool {
        if tap != nil { return true }
        // keyDown (10) | keyUp (11) | flagsChanged (12) | NX_SYSDEFINED (14, carries the media keys)
        let mask = CGEventMask((1 << 10) | (1 << 11) | (1 << 12) | (1 << 14))
        guard let t = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, _ in
                GlobalKeys.shared.handle(type: type, event: event)
            },
            userInfo: nil)
        else { return false }

        tap = t
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        return true
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)

        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
            return pass

        case .flagsChanged:
            let flags = event.flags
            let others: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
            let hasFn = flags.contains(.maskSecondaryFn)
            let hasOthers = !flags.intersection(others).isEmpty

            if hasOthers {
                fnUsedWithOtherKey = true
                lastFnTapTime = 0
            }

            if hasFn && !fnIsDown {
                // fn pressed down
                fnIsDown = true
                fnUsedWithOtherKey = hasOthers
            } else if !hasFn && fnIsDown {
                // fn released
                fnIsDown = false
                if !fnUsedWithOtherKey {
                    let now = ProcessInfo.processInfo.systemUptime
                    if now - lastFnTapTime < 0.45 {
                        lastFnTapTime = 0
                        DispatchQueue.main.async {
                            GlobalKeys.shared.onFnKey?(-1)
                            GlobalKeys.shared.onAction?(.showApp)
                        }
                    } else {
                        lastFnTapTime = now
                    }
                }
            }
            return pass

        case .keyDown, .keyUp:
            let flags = event.flags
            let code = Int(event.getIntegerValueField(.keyboardEventKeycode))

            // Hardware-translated fn+Arrow keys (Home=115, PageUp=116, End=119, PageDown=121)
            // Note: External keyboards or certain macOS versions may omit maskSecondaryFn on Home/End/PgUp/PgDn.
            let isTranslatedFnArrow = [115, 116, 119, 121].contains(code)

            guard flags.contains(.maskSecondaryFn) || isTranslatedFnArrow else { return pass }

            // Ignore plain arrow keys (123...126) because macOS sets maskSecondaryFn on plain arrow presses
            if !(123...126).contains(code) {
                fnUsedWithOtherKey = true
                lastFnTapTime = 0
            }

            let others: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
            guard flags.intersection(others).isEmpty else { return pass }  // no Cmd/Ctrl/Opt/Shift

            let isDown = (type == .keyDown)
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

            if isDown && !isRepeat {
                DispatchQueue.main.async { GlobalKeys.shared.onFnKey?(code) }
            }

            let action: Action?
            switch code {
            case 49, 116: action = .playPause   // Space (if not intercepted) OR Page Up (fn + Up)
            case 115:     action = .previous    // Home (fn + Left)
            case 119:     action = .next        // End (fn + Right)
            case 121:     action = .showApp     // Page Down (fn + Down)
            default:      action = nil
            }
            guard let a = action else { return pass }

            if isDown && !isRepeat {
                DispatchQueue.main.async { GlobalKeys.shared.onAction?(a) }
            }
            return nil  // swallow it so the app in front doesn't scroll or jump to Home/End/PgUp/PgDn

        default:
            // Media keys: F7 / F8 / F9 (16 = play/pause, 17 = next, 18 = previous)
            guard type.rawValue == 14,
                  let ns = NSEvent(cgEvent: event),
                  ns.subtype.rawValue == 8 else { return pass }

            let keyCode = (ns.data1 & 0xFFFF_0000) >> 16
            let keyDown = ((ns.data1 & 0xFF00) >> 8) == 0xA
            let action: Action?
            switch keyCode {
            case 16: action = .playPause
            case 17: action = .next
            case 18: action = .previous
            default: action = nil
            }
            guard let a = action else { return pass }
            if keyDown { DispatchQueue.main.async { GlobalKeys.shared.onAction?(a) } }
            return nil  // swallow it so Music.app doesn't launch
        }
    }
}

// MARK: - UI

func formatTime(_ t: Double) -> String {
    let s = Int(t.isFinite ? t : 0)
    return String(format: "%d:%02d", s / 60, s % 60)
}

func fnKeyName(_ code: Int) -> String {
    switch code {
    case -1:  return "fn ×2"
    case 49:  return "Space"
    case 115: return "Home (fn+←)"
    case 116: return "PgUp (fn+↑)"
    case 119: return "End (fn+→)"
    case 121: return "PgDn (fn+↓)"
    default:  return "key \(code)"
    }
}

struct KeyCap: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.16)))
    }
}

struct Hint: View {
    let keys: [String]
    let label: String
    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(keys.enumerated()), id: \.offset) { i, k in
                if i > 0 { Text("+").font(.system(size: 10)).foregroundColor(.secondary) }
                KeyCap(text: k)
            }
            Text(label)
                .font(.system(size: 12))
                .foregroundColor(.secondary)
                .padding(.leading, 3)
        }
    }
}

/// Top bar: the global key instructions.
struct KeyHintBar: View {
    @ObservedObject var player: Player
    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 16) {
                Text("Global keys")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
                Hint(keys: ["fn", "↑"], label: "Play / Pause")
                Hint(keys: ["fn", "←"], label: "Previous")
                Hint(keys: ["fn", "→"], label: "Next")
                Hint(keys: ["fn", "↓"], label: "Show")
                Spacer()
                if !player.lastFnKey.isEmpty {
                    Text("last fn: \(player.lastFnKey)")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary.opacity(0.7))
                }
            }
            if !player.keysActive {
                Text("Not active yet: allow MiniPlayer in System Settings › Privacy & Security › Accessibility")
                    .font(.system(size: 11))
                    .foregroundColor(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.leading, 78)   // clear the window buttons
        .padding(.trailing, 16)
        .padding(.vertical, 8)
        .frame(minHeight: 38)
    }
}

struct Artwork: View {
    let image: NSImage?
    var body: some View {
        ZStack {
            if let image = image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                LinearGradient(colors: [accentSoft, accent], startPoint: .leading, endPoint: .trailing)
                Image(systemName: "music.note")
                    .font(.system(size: 84, weight: .semibold))
                    .foregroundColor(Color.white.opacity(0.95))
            }
        }
        .frame(width: 210, height: 210)
        .clipShape(RoundedRectangle(cornerRadius: 24))
        .shadow(color: Color.black.opacity(0.35), radius: 14, y: 8)
    }
}

/// Left side: details of the current song + controls.
struct DetailPane: View {
    @ObservedObject var player: Player

    var trackLine: String {
        guard let i = player.currentIndex, player.tracks.indices.contains(i) else { return "" }
        return "Song \(i + 1) of \(player.tracks.count) · \(player.tracks[i].pathExtension.uppercased())"
    }

    var body: some View {
        VStack(spacing: 14) {
            Artwork(image: player.info.artwork)
                .padding(.top, 6)

            VStack(spacing: 3) {
                Text(player.info.title)
                    .font(.system(size: 18, weight: .bold))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                if let artist = player.info.artist, !artist.isEmpty {
                    Text(artist).font(.system(size: 13)).foregroundColor(.secondary).lineLimit(1)
                }
                if let album = player.info.album, !album.isEmpty {
                    Text(album).font(.system(size: 12)).foregroundColor(.secondary.opacity(0.8)).lineLimit(1)
                }
                Text(trackLine)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary.opacity(0.7))
                    .padding(.top, 2)
            }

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
            HStack(spacing: 26) {
                Button(action: player.toggleMode) {
                    Image(systemName: player.playMode == .shuffle ? "shuffle" : "repeat")
                        .font(.system(size: 17))
                        .foregroundColor(player.playMode == .shuffle ? accent : Color.white.opacity(0.6))
                }
                .help(player.playMode == .shuffle ? "Shuffle (click for in-order)" : "In order (click for shuffle)")

                Button(action: player.previous) { Image(systemName: "backward.fill").font(.system(size: 22)) }
                Button(action: player.togglePlayPause) {
                    Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 50))
                        .foregroundColor(accent)
                }
                Button(action: player.next) { Image(systemName: "forward.fill").font(.system(size: 22)) }

                Color.clear.frame(width: 17, height: 1)  // balances the mode button on the left
            }
            .buttonStyle(.plain)

            // Volume
            HStack(spacing: 8) {
                Image(systemName: "speaker.fill").font(.caption)
                Slider(value: $player.volume, in: 0...1)
                Image(systemName: "speaker.wave.3.fill").font(.caption)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 16)
        .frame(width: 310)
    }
}

/// Right side: the song list.
struct ListPane: View {
    @ObservedObject var player: Player

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Songs").font(.system(size: 15, weight: .semibold))
                Text("\(player.tracks.count) · \(player.playMode == .shuffle ? "Shuffle" : "In order")")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Button("Open Folder…") { player.pickFolder() }
            }

            if player.tracks.isEmpty {
                Spacer()
                Text("Choose a folder with your music to get started")
                    .foregroundColor(.secondary)
                Button("Open Folder…") { player.pickFolder() }
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(player.tracks.enumerated()), id: \.offset) { i, url in
                                row(i, url).id(i)
                            }
                        }
                    }
                    .onAppear {
                        DispatchQueue.main.async {
                            if let i = player.currentIndex { proxy.scrollTo(i, anchor: .center) }
                        }
                    }
                    .onChange(of: player.currentIndex) { i in
                        if let i = i { withAnimation { proxy.scrollTo(i, anchor: .center) } }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 14)
    }

    private func row(_ i: Int, _ url: URL) -> some View {
        let isCurrent = player.currentIndex == i
        return HStack(spacing: 10) {
            ZStack {
                if isCurrent && player.isPlaying {
                    Image(systemName: "speaker.wave.2.fill").foregroundColor(accent)
                } else if isCurrent {
                    Image(systemName: "pause.fill").foregroundColor(accent)
                } else {
                    Text("\(i + 1)").foregroundColor(.secondary.opacity(0.7))
                }
            }
            .font(.system(size: 11))
            .frame(width: 26)

            Text(url.deletingPathExtension().lastPathComponent)
                .font(.system(size: 13, weight: isCurrent ? .semibold : .regular))
                .foregroundColor(isCurrent ? accent : .primary)
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.white.opacity(isCurrent ? 0.12 : 0)))
        .contentShape(Rectangle())
        .onTapGesture { player.play(i) }
    }
}

struct ContentView: View {
    @ObservedObject var player: Player

    var body: some View {
        VStack(spacing: 0) {
            KeyHintBar(player: player)
            Divider().opacity(0.3)
            HStack(spacing: 0) {
                DetailPane(player: player)
                Divider().opacity(0.3)
                ListPane(player: player)
            }
        }
        .accentColor(accent)
        .frame(minWidth: 800, minHeight: 520)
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
            contentRect: NSRect(x: 0, y: 0, width: 880, height: 560),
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

        setupGlobalKeys()
    }

    func applicationWillTerminate(_ notification: Notification) {
        player.saveSession()  // remember the song and position
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func setupGlobalKeys() {
        GlobalKeys.shared.onAction = { [weak self, player] action in
            switch action {
            case .playPause: player.togglePlayPause()
            case .next: player.next()
            case .previous: player.previous()
            case .showApp:
                if let w = self?.window {
                    if w.isMiniaturized { w.deminiaturize(nil) }
                    w.makeKeyAndOrderFront(nil)
                }
                NSApp.activate(ignoringOtherApps: true)
            }
        }
        GlobalKeys.shared.onFnKey = { [player] code in
            player.lastFnKey = fnKeyName(code)
        }

        // Shows the system "allow Accessibility" prompt if it hasn't been granted yet.
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)

        if GlobalKeys.shared.start() {
            player.keysActive = true
            return
        }
        // Keep trying, so the keys start working right after you tick the box (no relaunch).
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] t in
            if GlobalKeys.shared.start() {
                self?.player.keysActive = true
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
