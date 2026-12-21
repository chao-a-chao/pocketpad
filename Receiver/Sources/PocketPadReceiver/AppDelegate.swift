import AppKit
import ApplicationServices
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var port: UInt16 = 49200
    private let sensitivityOptions: [Double] = [1.2, 1.8, 2.4, 3.0, 4.0]

    private var statusItem: NSStatusItem!
    private let synth = EventSynthesizer()
    private var server: UDPServer!
    private var dryRun = false
    private var verbose = false

    private var trusted = false
    private var packetsSinceTick = 0
    private var packetsPerSecond = 0
    private var lastPacketAt: Date?
    private var lastRemote = "-"
    private var statsTimer: Timer?

    private let aboutController = AboutWindowController()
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

        let defaults = UserDefaults.standard
        synth.sensitivity = defaults.object(forKey: "sensitivity") as? Double ?? 2.4
        synth.naturalScroll = defaults.object(forKey: "naturalScroll") as? Bool ?? true
        synth.momentumEnabled = defaults.object(forKey: "momentum") as? Bool ?? true
        synth.reverseSpaceDirection = defaults.bool(forKey: "reverseSpaceDirection")

        refreshTrust()
        if !trusted && !dryRun {
            print("[hint] Accessibility permission is not granted yet. Events will be dropped until you grant it (menu bar item -> 打开辅助功能设置).")
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "口袋触控板"
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        server = UDPServer(port: port, serviceName: "口袋触控板")
        server.onState = { text in
            print("[server] \(text)")
        }
        server.onPacket = { [weak self] packet, remote in
            DispatchQueue.main.async {
                self?.handle(packet, remote: remote)
            }
        }
        server.start()

        print("PocketPad receiver (口袋触控板)")
        print("  port: udp/\(port)  bonjour: _pocketpad._udp")
        print("  lan ip: \(AppDelegate.lanAddress() ?? "unknown")")
        print("  dry-run: \(dryRun)  verbose: \(verbose)")
        print("  accessibility trusted: \(trusted)")
        print("  sensitivity: \(synth.sensitivity)x  naturalScroll: \(synth.naturalScroll)  momentum: \(synth.momentumEnabled)")

        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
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

        // Quiet background check so the menu can show "发现新版本" without opening the About window.
        if !dryRun {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    let checker = UpdateChecker()
                    self.updateChecker = checker
                    await checker.check()
                    self.availableUpdate = checker.update
                }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        synth.reset()
        server.stop()
    }

    // MARK: - Permission

    private func refreshTrust() {
        trusted = AXIsProcessTrusted()
        synth.enabled = dryRun || trusted
    }

    // MARK: - Incoming packets

    private func handle(_ packet: Packet, remote: String) {
        lastPacketAt = Date()
        lastRemote = remote
        packetsSinceTick += 1

        switch packet.type {
        case .pointer:
            synth.move(dx: Double(packet.a), dy: Double(packet.b))
        case .button:
            synth.button(Int(packet.a.rounded()), down: packet.b != 0)
        case .scroll:
            synth.scroll(dx: Double(packet.a), dy: Double(packet.b), phase: UInt8(max(0, min(255, packet.c.rounded()))))
        case .gesture:
            synth.gesture(packet.a, value: packet.b, phase: UInt8(max(0, min(255, packet.c.rounded()))))
        case .config:
            applyConfig(key: Int(packet.a.rounded()), on: packet.b != 0)
        case .ping, .pong:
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
            case .ping, .pong:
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
            print("[config] naturalScroll = \(on)")
        case 2:
            guard synth.momentumEnabled != on else { return }
            synth.momentumEnabled = on
            UserDefaults.standard.set(on, forKey: "momentum")
            print("[config] momentum = \(on)")
        default:
            break
        }
    }

    private func tick() {
        packetsPerSecond = packetsSinceTick
        packetsSinceTick = 0
        let active = lastPacketAt.map { Date().timeIntervalSince($0) < 2.5 } ?? false
        statusItem.button?.title = active ? "口袋触控板 ●" : "口袋触控板"
        refreshTrust()
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        refreshTrust()
        menu.removeAllItems()

        let active = lastPacketAt.map { Date().timeIntervalSince($0) < 2.5 } ?? false
        if active {
            menu.addItem(disabledItem("已连接 \(lastRemote) · \(packetsPerSecond) 包/秒"))
        } else {
            menu.addItem(disabledItem("等待 iPhone 连接 · udp/\(port)"))
        }

        if dryRun {
            menu.addItem(disabledItem("当前为 --dry-run：只记录，不注入事件"))
        } else if trusted {
            menu.addItem(disabledItem("辅助功能：已授权"))
        } else {
            let item = NSMenuItem(title: "辅助功能：未授权，点此打开设置", action: #selector(openAccessibilitySettings), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let sensitivityItem = NSMenuItem(title: "指针灵敏度", action: nil, keyEquivalent: "")
        let sensitivityMenu = NSMenu()
        for value in sensitivityOptions {
            let item = NSMenuItem(title: String(format: "%.1f×", value), action: #selector(setSensitivity(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = value
            item.state = abs(synth.sensitivity - value) < 0.01 ? .on : .off
            sensitivityMenu.addItem(item)
        }
        sensitivityItem.submenu = sensitivityMenu
        menu.addItem(sensitivityItem)

        let naturalItem = NSMenuItem(title: "自然滚动", action: #selector(toggleNaturalScroll), keyEquivalent: "")
        naturalItem.target = self
        naturalItem.state = synth.naturalScroll ? .on : .off
        menu.addItem(naturalItem)

        let momentumItem = NSMenuItem(title: "滚动惯性", action: #selector(toggleMomentum), keyEquivalent: "")
        momentumItem.target = self
        momentumItem.state = synth.momentumEnabled ? .on : .off
        menu.addItem(momentumItem)

        let reverseItem = NSMenuItem(title: "反转桌面切换方向", action: #selector(toggleReverseSpace), keyEquivalent: "")
        reverseItem.target = self
        reverseItem.state = synth.reverseSpaceDirection ? .on : .off
        menu.addItem(reverseItem)

        menu.addItem(.separator())
        menu.addItem(disabledItem("本机地址 \(AppDelegate.lanAddress() ?? "未知") · 端口 \(port)"))
        menu.addItem(disabledItem("iPhone 端填写上面的地址即可连接"))

        menu.addItem(.separator())

        if let update = availableUpdate {
            let updateItem = NSMenuItem(title: "发现新版本 v\(update.version)，点此查看", action: #selector(showAboutWindow), keyEquivalent: "")
            updateItem.target = self
            menu.addItem(updateItem)
        }
        let checkItem = NSMenuItem(title: "检查更新…", action: #selector(checkForUpdates), keyEquivalent: "")
        checkItem.target = self
        menu.addItem(checkItem)

        let aboutItem = NSMenuItem(title: "关于 口袋触控板…", action: #selector(showAboutWindow), keyEquivalent: "")
        aboutItem.target = self
        menu.addItem(aboutItem)

        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "退出 口袋触控板", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func disabledItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    @objc private func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func setSensitivity(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? Double else { return }
        synth.sensitivity = value
        UserDefaults.standard.set(value, forKey: "sensitivity")
        print("[config] sensitivity = \(value)x")
    }

    @objc private func toggleNaturalScroll() {
        synth.naturalScroll.toggle()
        UserDefaults.standard.set(synth.naturalScroll, forKey: "naturalScroll")
        print("[config] naturalScroll = \(synth.naturalScroll)")
    }

    @objc private func toggleMomentum() {
        synth.momentumEnabled.toggle()
        UserDefaults.standard.set(synth.momentumEnabled, forKey: "momentum")
        print("[config] momentum = \(synth.momentumEnabled)")
    }

    @objc private func toggleReverseSpace() {
        synth.reverseSpaceDirection.toggle()
        UserDefaults.standard.set(synth.reverseSpaceDirection, forKey: "reverseSpaceDirection")
        print("[config] reverseSpaceDirection = \(synth.reverseSpaceDirection)")
    }

    @objc private func showAboutWindow() {
        aboutController.show(autoCheck: false)
    }

    @objc private func checkForUpdates() {
        aboutController.show(autoCheck: true)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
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
