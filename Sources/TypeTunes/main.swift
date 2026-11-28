import AppKit
import AVFoundation
import AudioToolbox
import CoreAudio
import ServiceManagement

// MARK: - Settings

/// Volume the system output is forced to while the track plays (0.0–1.0).
let forcedVolume: Float = 0.50
/// How long after the last keystroke the music keeps going before pausing.
let idleGap: Double = Double(ProcessInfo.processInfo.environment["TT_IDLE_GAP"] ?? "") ?? 0.5
/// How often we check the keyboard (seconds).
let pollInterval: TimeInterval = 0.05

// MARK: - Track loading

/// Finds track.mp3 in the app bundle, or Resources/track.mp3 when run via `swift run`.
/// TT_TRACK=/path/to/file overrides both.
func trackURL() -> URL? {
    if let override = ProcessInfo.processInfo.environment["TT_TRACK"] {
        return URL(fileURLWithPath: override)
    }
    if let url = Bundle.main.url(forResource: "track", withExtension: "mp3") { return url }
    let local = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("Resources/track.mp3")
    return FileManager.default.fileExists(atPath: local.path) ? local : nil
}

// MARK: - System volume (CoreAudio)

/// Reads/writes the default output device's main volume and mute state.
/// AVAudioPlayer volume is relative to the system volume, so to get a fixed
/// 70% regardless of what the user set, we drive the system volume itself.
enum SystemVolume {
    private static func outputDevice() -> AudioDeviceID? {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return status == noErr && id != 0 ? id : nil
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector,
                                   mScope: kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static var volume: Float? {
        get {
            guard let dev = outputDevice() else { return nil }
            var addr = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
            var value = Float32(0)
            var size = UInt32(MemoryLayout<Float32>.size)
            return AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &value) == noErr ? value : nil
        }
        set {
            guard let dev = outputDevice(), var value = newValue else { return }
            var addr = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
            AudioObjectSetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
        }
    }

    static var muted: Bool? {
        get {
            guard let dev = outputDevice() else { return nil }
            var addr = address(kAudioDevicePropertyMute)
            guard AudioObjectHasProperty(dev, &addr) else { return nil }
            var value = UInt32(0)
            var size = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &value) == noErr ? value != 0 : nil
        }
        set {
            guard let dev = outputDevice(), let newValue else { return }
            var addr = address(kAudioDevicePropertyMute)
            guard AudioObjectHasProperty(dev, &addr) else { return }
            var value = UInt32(newValue ? 1 : 0)
            AudioObjectSetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
        }
    }
}

// MARK: - Typing DJ

/// Plays the track while keys are being pressed, pauses when typing stops.
/// Uses the HID idle counter, which needs no Accessibility / Input Monitoring
/// permission — no prompts, nothing to approve.
final class TypingDJ {
    private let player: AVAudioPlayer
    private var timer: Timer?
    private(set) var enabled = true
    private var lastSinceDown: Double?
    private var lastSinceUp: Double?
    private var lastKeyAt: TimeInterval = -.infinity

    /// The user's own volume/mute, saved when music starts and put back when it stops.
    private var savedVolume: Float?
    private var savedMute: Bool?

    init(url: URL) throws {
        player = try AVAudioPlayer(contentsOf: url)
        player.numberOfLoops = -1   // loop forever; pause/resume keeps the position
        player.volume = 1.0
        player.prepareToPlay()
    }

    func start() {
        timer = Timer(timeInterval: pollInterval, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer!, forMode: .common)
    }

    func setEnabled(_ on: Bool) {
        enabled = on
        if !on { stopMusic() }
    }

    private func tick() {
        // The HID idle counter can lag ~0.5s on recent macOS, so `sinceKey < idleGap`
        // alone never fires. A key press shows up as the counter dropping, so
        // timestamp that moment ourselves and measure the idle gap from there.
        let now = ProcessInfo.processInfo.systemUptime
        // Both press and release count, each keeping the music going for idleGap.
        let sinceDown = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown)
        let sinceUp = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyUp)
        if let prev = lastSinceDown, sinceDown < prev { lastKeyAt = now }
        if let prev = lastSinceUp, sinceUp < prev { lastKeyAt = now }
        lastSinceDown = sinceDown
        lastSinceUp = sinceUp
        let typing = enabled && now - lastKeyAt < idleGap

        if typing {
            if !player.isPlaying { startMusic() }
            enforceVolume()
        } else if player.isPlaying {
            stopMusic()
        }
    }

    private func startMusic() {
        savedVolume = SystemVolume.volume
        savedMute = SystemVolume.muted
        enforceVolume()
        player.play()
    }

    /// Runs every tick while playing, so turning it down or muting mid-song doesn't stick.
    private func enforceVolume() {
        if SystemVolume.muted == true { SystemVolume.muted = false }
        if let v = SystemVolume.volume, abs(v - forcedVolume) > 0.01 { SystemVolume.volume = forcedVolume }
    }

    func stopMusic() {
        guard player.isPlaying else { return }
        player.pause()
        restoreVolume()
    }

    func restoreVolume() {
        if let v = savedVolume { SystemVolume.volume = v }
        if let m = savedMute { SystemVolume.muted = m }
        savedVolume = nil
        savedMute = nil
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var dj: TypingDJ!
    private var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let url = trackURL() else {
            fail("track.mp3 not found", "Put track.mp3 in the Resources folder and rebuild.")
            return
        }
        do {
            dj = try TypingDJ(url: url)
        } catch {
            fail("Couldn't open \(url.lastPathComponent)", error.localizedDescription)
            return
        }
        dj.start()
        handleTerminationSignals()

        // Stealth by default: no menu bar icon. Set TT_SHOW_ICON=1 to show it.
        if ProcessInfo.processInfo.environment["TT_SHOW_ICON"] == "1" {
            statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            statusItem.button?.title = "♪"
            rebuildMenu()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        dj?.stopMusic()
    }

    /// `pkill TypeTunes` sends SIGTERM, which skips applicationWillTerminate —
    /// catch it so the victim's original volume is put back on the way out.
    private func handleTerminationSignals() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler { [weak self] in
                self?.dj?.stopMusic()
                exit(0)
            }
            src.resume()
            signalSources.append(src)
        }
    }

    private func fail(_ title: String, _ info: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        alert.runModal()
        NSApp.terminate(nil)
    }

    private func rebuildMenu() {
        guard statusItem != nil else { return }
        let menu = NSMenu()
        let toggle = menu.addItem(withTitle: dj.enabled ? "Pause" : "Resume",
                                  action: #selector(togglePause), keyEquivalent: "")
        toggle.target = self

        let login = menu.addItem(withTitle: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off

        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
    }

    @objc private func togglePause() {
        dj.setEnabled(!dj.enabled)
        rebuildMenu()
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't change login item"
            alert.informativeText = "\(error.localizedDescription)\n\nThis only works when running the bundled .app (scripts/build-app.sh)."
            alert.runModal()
        }
        rebuildMenu()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory) // no Dock icon
app.run()
