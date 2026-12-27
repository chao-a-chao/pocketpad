import AppKit
import ApplicationServices
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var port: UInt16 = 49200

    private var statusItem: NSStatusItem!
    /// Serial queue shared by UDP input handling and event synthesis, kept off the main thread.
    private let synthQueue = DispatchQueue(label: "pocketpad.synth", qos: .userInteractive)
    private lazy var synth = EventSynthesizer(workQueue: synthQueue)
    private var server: UDPServer!
    private var dryRun = false
    private var verbose = false

    private var trusted = false
    private var pairingCode = 0
    private let statsLock = NSLock()
    private var packetsSinceTick = 0
    private var packetsPerSecond = 0
    private var lastPacketAt: Date?
    private var lastRemote = "-"
    private var statsTimer: Timer?
    /// Set once a sender sends a non-zero button mask; keeps older senders (which
    /// leave the byte at 0) from having their clicks cancelled by reconciliation.
    private var senderSupportsButtons = false

    private let aboutController = AboutWindowController()
    private let panelModel = StatusPanelModel()
    private var popover: NSPopover?
    private var updateChecker: UpdateChecker?
    private var availableUpdate: ReleaseInfo?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        dryRun = args.contains("--dry-run")
        verbose = args.contains("--verbose")
        if let index = args.firstIndex(of: "--port"), index + 1 < args.count, let value = UInt16(args[index + 1]) {
            port = value
        }

        // Headless update check, handy for smoke tests: prints the result and exits.
        if args.contains("--check-update") {
            Task { @MainActor in
                let checker = UpdateChecker()
                await checker.check()
                print("[update] current=\(AppInfo.version) status=\(checker.statusText ?? "-")")
                if let release = checker.update {
                    print("[update] latest=\(release.tagName) download=\(release.preferredDownloadURL.absoluteString)")
                }
                await checker.loadReleases()
                print("[update] releases=\(checker.releases.count) first=\(checker.releases.first?.tagName ?? "-") error=\(checker.releasesError ?? "-")")
                exit(checker.statusIsError ? 1 : 0)
            }
            return
        }

        // Only one receiver may own the UDP port / Bonjour name at a time.
        if !dryRun && hasAnotherInstance() {
            print("[instance] PocketPad receiver is already running; exiting")
            exit(0)
        }

        let defaults = UserDefaults.standard
        synth.sensitivity = defaults.object(forKey: "sensitivity") as? Double ?? 2.4
        synth.naturalScroll = defaults.object(forKey: "naturalScroll") as? Bool ?? true
        synth.momentumEnabled = defaults.object(forKey: "momentum") as? Bool ?? true
        synth.reverseSpaceDirection = defaults.bool(forKey: "reverseSpaceDirection")
        pairingCode = loadPairingCode(args: args, defaults: defaults)

        refreshTrust()
        if !trusted && !dryRun {
            print("[hint] Accessibility permission is not granted yet. Events will be dropped until you grant it (status panel -> 辅助功能未授权).")
        }

        // Dev helper: write the Accessibility trust state of a LaunchServices-launched
        // instance to a file and exit, e.g.
        //   open -na "/Applications/口袋触控板.app" --args --dump-trust /tmp/trust.txt
        if let index = args.firstIndex(of: "--dump-trust"), index + 1 < args.count {
            let path = args[index + 1]
            let text = "trusted=\(trusted) version=\(AppInfo.version) bundle=\(Bundle.main.bundlePath)\n"
            try? text.write(toFile: path, atomically: true, encoding: .utf8)
            exit(0)
        }

        // Ad-hoc signed builds get a new code signature on every update, and macOS may
        // drop the Accessibility grant after an in-app update. Bring the Accessibility
        // pane to the front once per build so the user immediately sees why the pointer
        // stopped moving and can switch 口袋触控板 back on.
        if !trusted && !dryRun {
            promptForAccessibilityIfNeeded()
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "口袋触控板"
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopover)
        statusItem.button?.sendAction(on: [.leftMouseUp])

        configurePanelModel()

        server = UDPServer(port: port, serviceName: "口袋触控板", queue: synthQueue)
        server.pairingCode = pairingCode
        server.onState = { text in
            print("[server] \(text)")
        }
        server.onPacket = { [weak self] packet, remote in
            // Already on synthQueue: no main-thread hop for input packets.
            self?.handleInput(packet, remote: remote)
        }
        server.onAuthorized = { [weak self] remote in
            guard let self else { return }
            print("[pair] authorized \(remote)")
            self.sendStateToSender()
        }
        server.start()

        print("PocketPad receiver (口袋触控板)")
        print("  port: udp/\(port)  bonjour: _pocketpad._udp")
        print("  lan ip: \(AppDelegate.lanAddress() ?? "unknown")")
        print("  pairing code: \(String(format: "%06d", pairingCode))")
        print("  dry-run: \(dryRun)  verbose: \(verbose)")
        print("  accessibility trusted: \(trusted)")
        print("  sensitivity: \(synth.sensitivity)x  naturalScroll: \(synth.naturalScroll)  momentum: \(synth.momentumEnabled)")

        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.tick()
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        statsTimer = timer

        // Headless self-update, used by smoke tests: check, download, swap the bundle, exit.
        if args.contains("--update-now") {
            Task { @MainActor in
                let checker = UpdateChecker()
                await checker.check()
                guard let release = checker.update else {
                    print("[update] nothing to install: \(checker.statusText ?? "-")")
                    exit(0)
                }
                print("[update] installing \(release.tagName) from \(release.updateArchiveURL?.absoluteString ?? "-")")
                let installer = UpdateInstaller()
                await installer.start(release: release, relaunch: false)
                switch installer.phase {
                case .done:
                    print("[update] installed \(release.tagName) OK")
                    exit(0)
                case .failed(let message):
                    print("[update] failed: \(message)")
                    exit(1)
                default:
                    print("[update] unexpected phase: \(installer.phase)")
                    exit(1)
                }
            }
            return
        }

        if args.contains("--show-about") {
            aboutController.show(autoCheck: true)
        }

        if args.contains("--show-panel") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                self?.togglePopover()
            }
        }

        // Dev helper: render the About window off-screen to a PNG (no window, no focus steal).
        if let index = args.firstIndex(of: "--render-about"), index + 1 < args.count {
            let path = args[index + 1]
            Task { @MainActor in
                let renderer = ImageRenderer(content: AboutView(autoCheck: false, scrollable: false).frame(width: 400, height: 600))
                renderer.scale = 2
                if let image = renderer.nsImage,
                   let tiff = image.tiffRepresentation,
                   let rep = NSBitmapImageRep(data: tiff),
                   let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: path))
                    print("[render] wrote \(path)")
                } else {
                    print("[render] failed")
                }
                exit(0)
            }
            return
        }

        // Dev helper: render the status panel off-screen to a PNG.
        if let index = args.firstIndex(of: "--render-panel"), index + 1 < args.count {
            let path = args[index + 1]
            Task { @MainActor in
                let renderer = ImageRenderer(content: StatusPanelView(model: panelModel))
                renderer.scale = 2
                if let image = renderer.nsImage,
                   let tiff = image.tiffRepresentation,
                   let rep = NSBitmapImageRep(data: tiff),
                   let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: path))
                    print("[render] wrote \(path)")
                } else {
                    print("[render] failed")
                }
                exit(0)
            }
            return
        }

        // Quiet background check so the panel can show "vX 可用" without opening the About window.
        if !dryRun {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    let checker = UpdateChecker()
                    self.updateChecker = checker
                    await checker.check()
                    self.availableUpdate = checker.update
                    self.panelModel.availableUpdateVersion = checker.update?.version
                }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        synthQueue.sync { [self] in synth.reset() }
        server.stop()
    }

    // MARK: - Status panel model

    private func configurePanelModel() {
        panelModel.lanAddress = AppDelegate.lanAddress() ?? "未知"
        panelModel.port = port
        panelModel.pairingCode = pairingCode
        panelModel.dryRun = dryRun
        panelModel.trusted = trusted
        panelModel.sensitivity = synth.sensitivity
        panelModel.naturalScroll = synth.naturalScroll
        panelModel.momentum = synth.momentumEnabled
        panelModel.reverseSpace = synth.reverseSpaceDirection

        panelModel.onOpenAccessibility = { [weak self] in
            self?.closePopover()
            self?.openAccessibilitySettings()
        }
        panelModel.onSetSensitivity = { [weak self] value in
            guard let self else { return }
            self.synthQueue.async { self.synth.sensitivity = value }
            UserDefaults.standard.set(value, forKey: "sensitivity")
            self.panelModel.sensitivity = value
            print("[config] sensitivity = \(value)x")
        }
        panelModel.onSetNaturalScroll = { [weak self] on in
            guard let self else { return }
            self.synthQueue.async {
                self.synth.naturalScroll = on
                self.sendStateToSender()
            }
            UserDefaults.standard.set(on, forKey: "naturalScroll")
            self.panelModel.naturalScroll = on
            print("[config] naturalScroll = \(on)")
        }
        panelModel.onSetMomentum = { [weak self] on in
            guard let self else { return }
            self.synthQueue.async {
                self.synth.momentumEnabled = on
                self.sendStateToSender()
            }
            UserDefaults.standard.set(on, forKey: "momentum")
            self.panelModel.momentum = on
            print("[config] momentum = \(on)")
        }
        panelModel.onSetReverseSpace = { [weak self] on in
            guard let self else { return }
            self.synthQueue.async { self.synth.reverseSpaceDirection = on }
            UserDefaults.standard.set(on, forKey: "reverseSpaceDirection")
            self.panelModel.reverseSpace = on
            print("[config] reverseSpaceDirection = \(on)")
        }
        panelModel.onCheckForUpdates = { [weak self] in
            self?.closePopover()
            self?.aboutController.show(autoCheck: true)
        }
        panelModel.onShowAbout = { [weak self] in
            self?.closePopover()
            self?.aboutController.show(autoCheck: false)
        }
        panelModel.onQuit = {
            NSApp.terminate(nil)
        }
    }

    @objc private func togglePopover() {
        if let popover, popover.isShown {
            popover.performClose(nil)
            return
        }
        refreshTrust()
        panelModel.trusted = trusted
        panelModel.dryRun = dryRun
        panelModel.sensitivity = synth.sensitivity
        panelModel.naturalScroll = synth.naturalScroll
        panelModel.momentum = synth.momentumEnabled
        panelModel.reverseSpace = synth.reverseSpaceDirection
        panelModel.availableUpdateVersion = availableUpdate?.version

        if popover == nil {
            let popover = NSPopover()
            popover.behavior = .transient
            popover.animates = true
            popover.contentViewController = NSHostingController(rootView: StatusPanelView(model: panelModel))
            popover.contentViewController?.view.wantsLayer = true
            popover.contentViewController?.view.layer?.backgroundColor = NSColor.clear.cgColor
            self.popover = popover
        }
        guard let button = statusItem.button else { return }
        popover?.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover?.contentViewController?.view.window?.makeKey()
        NSApp.activate(ignoringOtherApps: true)
    }

    private func closePopover() {
        popover?.performClose(nil)
    }

    // MARK: - Permission

    private func refreshTrust() {
        trusted = AXIsProcessTrusted()
        let enabled = dryRun || trusted
        synthQueue.async { [weak self] in self?.synth.enabled = enabled }
    }

    private func promptForAccessibilityIfNeeded() {
        let build = AppInfo.build.isEmpty ? AppInfo.version : "\(AppInfo.version)(\(AppInfo.build))"
        let key = "lastAccessibilityPromptBuild"
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: key) != build else { return }
        defaults.set(build, forKey: key)
        // A menu-bar-only (LSUIElement) app is not active at launch, and the system
        // accessibility alert only appears for the active app, so open the pane directly.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self = self else { return }
            self.refreshTrust()
            if !self.trusted {
                NSApp.activate(ignoringOtherApps: true)
                self.openAccessibilitySettings()
            }
        }
    }

    // MARK: - Incoming packets (runs on synthQueue)

    private func handleInput(_ packet: Packet, remote: String) {
        statsLock.lock()
        lastPacketAt = Date()
        lastRemote = remote
        packetsSinceTick += 1
        statsLock.unlock()

        if (packet.type == .pointer || packet.type == .button), packet.buttons != 0 {
            senderSupportsButtons = true
        }

        switch packet.type {
        case .pointer:
            // The packet carries the sender's held-button mask, so a lost button-up
            // packet is corrected by the very next pointer packet.
            if senderSupportsButtons {
                synth.syncButtons(packet.buttons)
            }
            synth.move(dx: Double(packet.a), dy: Double(packet.b))
        case .button:
            synth.button(Int(packet.a.rounded()), down: packet.b != 0)
        case .scroll:
            synth.scroll(dx: Double(packet.a), dy: Double(packet.b), phase: UInt8(max(0, min(255, packet.c.rounded()))))
        case .gesture:
            synth.gesture(packet.a, value: packet.b, phase: UInt8(max(0, min(255, packet.c.rounded()))))
        case .config:
            applyConfig(key: Int(packet.a.rounded()), on: packet.b != 0)
        case .ping, .pong, .auth, .authAck, .state:
            break
        }

        if verbose {
            switch packet.type {
            case .pointer:
                print(String(format: "[pkt] pointer dx=%.2f dy=%.2f seq=%u from %@", packet.a, packet.b, packet.seq, remote))
            case .button:
                print(String(format: "[pkt] button id=%.0f down=%.0f seq=%u from %@", packet.a, packet.b, packet.seq, remote))
            case .scroll:
                print(String(format: "[pkt] scroll dx=%.2f dy=%.2f phase=%.0f seq=%u from %@", packet.a, packet.b, packet.c, packet.seq, remote))
            case .gesture:
                print(String(format: "[pkt] gesture code=%.0f value=%.3f phase=%.0f seq=%u from %@", packet.a, packet.b, packet.c, packet.seq, remote))
            case .config:
                print(String(format: "[pkt] config key=%.0f value=%.0f from %@", packet.a, packet.b, remote))
            case .ping, .pong, .auth, .authAck, .state:
                break
            }
        }
    }

    /// Settings pushed from the iPhone's trackpad settings sheet (type 7).
    private func applyConfig(key: Int, on: Bool) {
        switch key {
        case 1:
            guard synth.naturalScroll != on else { return }
            synth.naturalScroll = on
            UserDefaults.standard.set(on, forKey: "naturalScroll")
            DispatchQueue.main.async { [weak self] in self?.panelModel.naturalScroll = on }
            print("[config] naturalScroll = \(on)")
        case 2:
            guard synth.momentumEnabled != on else { return }
            synth.momentumEnabled = on
            UserDefaults.standard.set(on, forKey: "momentum")
            DispatchQueue.main.async { [weak self] in self?.panelModel.momentum = on }
            print("[config] momentum = \(on)")
        default:
            break
        }
    }

    /// Mirrors the Mac's live settings to the paired iPhone (type 10).
    private func sendStateToSender() {
        var natural = Packet(type: .state)
        natural.a = 1
        natural.b = synth.naturalScroll ? 1 : 0
        server.sendToAuthorized(natural)
        var momentum = Packet(type: .state)
        momentum.a = 2
        momentum.b = synth.momentumEnabled ? 1 : 0
        server.sendToAuthorized(momentum)
    }

    private func tick() {
        statsLock.lock()
        let sinceTick = packetsSinceTick
        packetsSinceTick = 0
        let last = lastPacketAt
        let remote = lastRemote
        statsLock.unlock()

        // Tick runs every 0.5 s, so double the count for packets/second.
        packetsPerSecond = sinceTick * 2
        let now = Date()
        let active = last.map { now.timeIntervalSince($0) < 2.5 } ?? false
        // Phone went silent mid-gesture: release anything that might be stuck.
        if let last, now.timeIntervalSince(last) > 1.0 {
            synthQueue.async { [weak self] in self?.synth.releaseStuckInput() }
        }
        statusItem.button?.title = active ? "口袋触控板 ●" : "口袋触控板"
        refreshTrust()

        panelModel.active = active
        panelModel.remote = remote
        panelModel.packetsPerSecond = packetsPerSecond
        panelModel.trusted = trusted
        panelModel.dryRun = dryRun
    }

    // MARK: - Actions

    private func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Pairing / instance helpers

    private func loadPairingCode(args: [String], defaults: UserDefaults) -> Int {
        if let index = args.firstIndex(of: "--pair-code"), index + 1 < args.count, let value = Int(args[index + 1]) {
            return value
        }
        if let stored = defaults.object(forKey: "pairingCode") as? Int, (100000...999999).contains(stored) {
            return stored
        }
        let code = Int.random(in: 100000...999999)
        defaults.set(code, forKey: "pairingCode")
        return code
    }

    private func hasAnotherInstance() -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty else { return false }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != getpid() && !$0.isTerminated }
        return !others.isEmpty
    }

    // MARK: - LAN address

    static func lanAddress() -> String? {
        var fallback: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var pointer = first
        while true {
            let interface = pointer.pointee
            if let addr = interface.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: interface.ifa_name)
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: hostname)
                    if !ip.hasPrefix("169.254.") && !ip.hasPrefix("127.") {
                        if name == "en0" || name == "en1" {
                            return ip
                        }
                        if fallback == nil {
                            fallback = ip
                        }
                    }
                }
            }
            guard let next = interface.ifa_next else { break }
            pointer = next
        }
        return fallback
    }
}
