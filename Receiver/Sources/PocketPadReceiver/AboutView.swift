import SwiftUI
import AppKit

// MARK: - App metadata

enum AppInfo {
    static let displayName = "口袋触控板"
    static let englishName = "PocketPad"
    static let tagline = "把 iPhone 变成 Mac 触控板"
    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    static let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
    static var versionText: String {
        build.isEmpty ? "版本 \(version)" : "版本 \(version)（\(build)）"
    }
    static let author = "chao-a-chao"
    static let repo = "chao-a-chao/pocketpad"
    static let repoURL = URL(string: "https://github.com/chao-a-chao/pocketpad")!
    static let releasesPageURL = URL(string: "https://github.com/chao-a-chao/pocketpad/releases")!
    static let issuesURL = URL(string: "https://github.com/chao-a-chao/pocketpad/issues")!
    static let authorURL = URL(string: "https://github.com/chao-a-chao")!
    static let latestReleaseAPI = URL(string: "https://api.github.com/repos/chao-a-chao/pocketpad/releases/latest")!
    static let releasesAPI = URL(string: "https://api.github.com/repos/chao-a-chao/pocketpad/releases?per_page=15")!
}

extension Notification.Name {
    static let aboutCheckUpdate = Notification.Name("PocketPadAboutCheckUpdate")
}

// MARK: - GitHub release model

struct ReleaseInfo: Identifiable, Decodable {
    struct Asset: Decodable {
        let name: String
        let browserDownloadURL: URL
        /// "sha256:<hex>" provided by the GitHub releases API for uploaded assets.
        let digest: String?

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
            case digest
        }
    }

    let tagName: String
    let name: String?
    let body: String?
    let htmlURL: URL
    let publishedAt: String?
    let assets: [Asset]?

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case publishedAt = "published_at"
        case assets
    }

    var id: String { tagName }

    var version: String {
        tagName.hasPrefix("v") ? String(tagName.dropFirst()) : tagName
    }

    var dateText: String {
        String((publishedAt ?? "").prefix(10))
    }

    var notesText: String {
        let trimmed = (body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "（该版本没有填写更新说明）" : trimmed
    }

    /// Direct .dmg download for this Mac when the release has one, otherwise the release page.
    var preferredDownloadURL: URL {
        if let asset = assets?.first(where: { $0.name.contains("Mac-Computer.dmg") }) {
            return asset.browserDownloadURL
        }
        return htmlURL
    }

    /// Zip archive used by the in-app updater (ditto-extractable, keeps the ad-hoc signature).
    var updateArchive: Asset? {
        assets?.first(where: { $0.name.contains("Mac-Computer.zip") })
    }

    var updateArchiveURL: URL? {
        updateArchive?.browserDownloadURL
    }
}

func isVersionNewer(_ candidate: String, than current: String) -> Bool {
    let a = candidate.split(separator: "-").first.map(String.init) ?? candidate
    let b = current.split(separator: "-").first.map(String.init) ?? current
    let pa = a.split(separator: ".").map { Int($0) ?? 0 }
    let pb = b.split(separator: ".").map { Int($0) ?? 0 }
    for i in 0..<max(pa.count, pb.count) {
        let x = i < pa.count ? pa[i] : 0
        let y = i < pb.count ? pb[i] : 0
        if x != y { return x > y }
    }
    return false
}

/// Turns raw URLSession errors into short Chinese hints instead of a cryptic NSError string.
func friendlyUpdateError(_ error: Error) -> String {
    let ns = error as NSError
    guard ns.domain == NSURLErrorDomain else { return ns.localizedDescription }
    switch ns.code {
    case NSURLErrorSecureConnectionFailed,
         NSURLErrorServerCertificateUntrusted,
         NSURLErrorServerCertificateHasBadDate,
         NSURLErrorServerCertificateNotYetValid,
         NSURLErrorServerCertificateHasUnknownRoot:
        return "无法与 GitHub 建立安全连接（连接被中断）。请检查网络、代理或 VPN 后重试。"
    case NSURLErrorTimedOut:
        return "连接 GitHub 超时。请检查网络、代理或 VPN 后重试。"
    case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost:
        return "网络不可用，请检查 Wi‑Fi 后重试。"
    case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed, NSURLErrorCannotConnectToHost:
        return "无法连接到 GitHub。请检查网络、DNS 或代理后重试。"
    default:
        return ns.localizedDescription
    }
}

enum UpdateError: LocalizedError {
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .http(404): return "还没有发布版本"
        case .http(403): return "GitHub API 请求过于频繁，请稍后再试"
        case .http(let code): return "GitHub 返回错误 \(code)"
        }
    }
}

// MARK: - Update checker

@MainActor
final class UpdateChecker: ObservableObject {
    @Published var isChecking = false
    @Published var statusText: String?
    @Published var statusIsError = false
    @Published var update: ReleaseInfo?
    @Published var releases: [ReleaseInfo] = []
    @Published var isLoadingReleases = false
    @Published var releasesError: String?

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    private static func fetch<T: Decodable>(_ url: URL, as type: T.Type) async throws -> T {
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("PocketPad/\(AppInfo.version)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else { throw UpdateError.http(http.statusCode) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    func check() async {
        guard !isChecking else { return }
        isChecking = true
        statusText = nil
        statusIsError = false
        update = nil
        defer { isChecking = false }
        do {
            let release = try await Self.fetch(AppInfo.latestReleaseAPI, as: ReleaseInfo.self)
            if isVersionNewer(release.version, than: AppInfo.version) {
                update = release
                statusText = "发现新版本 v\(release.version)"
            } else {
                statusText = "已是最新版本（v\(AppInfo.version)）"
            }
        } catch {
            statusIsError = true
            statusText = "检查更新失败：\(friendlyUpdateError(error))"
        }
    }

    func loadReleases() async {
        guard !isLoadingReleases else { return }
        isLoadingReleases = true
        releasesError = nil
        defer { isLoadingReleases = false }
        do {
            releases = try await Self.fetch(AppInfo.releasesAPI, as: [ReleaseInfo].self)
        } catch {
            releasesError = friendlyUpdateError(error)
        }
    }
}

// MARK: - Design tokens (Apple HIG)

private enum AboutStyle {
    static let cardRadius: CGFloat = 12
    /// Frosted-glass cards: translucent fill over the vibrancy backdrop.
    static let cardFill = Color(nsColor: .controlBackgroundColor).opacity(0.58)
    static let cardStroke = Color(nsColor: .separatorColor).opacity(0.4)
    static let pageBackground = Color(nsColor: .windowBackgroundColor)
    static let rowDivider = Color(nsColor: .separatorColor).opacity(0.45)
}

/// Inset grouped card, like a section in macOS System Settings / iOS insetGrouped list.
struct AboutCard<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            content()
        }
        .background(
            RoundedRectangle(cornerRadius: AboutStyle.cardRadius, style: .continuous)
                .fill(AboutStyle.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AboutStyle.cardRadius, style: .continuous)
                .strokeBorder(AboutStyle.cardStroke, lineWidth: 0.5)
        )
    }
}

struct AppIconBadge: View {
    var size: CGFloat = 72

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.16, green: 0.47, blue: 0.98),
                            Color(red: 0.09, green: 0.78, blue: 0.86)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Image(systemName: "hand.tap.fill")
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundColor(.white)
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
    }
}

/// Settings-style row: colored rounded-square SF Symbol + title + value + chevron.
struct SettingsRow: View {
    let icon: String
    let tint: Color
    let title: String
    let subtitle: String
    let showsDivider: Bool
    let action: () -> Void

    @State private var hovering = false

    init(icon: String, tint: Color, title: String, subtitle: String, showsDivider: Bool = true, action: @escaping () -> Void) {
        self.icon = icon
        self.tint = tint
        self.title = title
        self.subtitle = subtitle
        self.showsDivider = showsDivider
        self.action = action
    }

    var body: some View {
        VStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 10) {
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 24, height: 24)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(tint))
                    Text(title)
                        .font(.body)
                        .foregroundColor(.primary)
                    Spacer(minLength: 8)
                    Text(subtitle)
                        .font(.callout)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Color(nsColor: .tertiaryLabelColor))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(hovering ? Color.primary.opacity(0.045) : Color.clear)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }

            if showsDivider {
                Rectangle()
                    .fill(AboutStyle.rowDivider)
                    .frame(height: 0.5)
                    .padding(.leading, 46)
            }
        }
    }
}

// MARK: - Sponsor

struct SponsorItem: Identifiable {
    let id = UUID()
    let title: String
    let image: NSImage
}

enum SponsorAssets {
    /// Looks for `sponsor_wechat.png` / `sponsor_alipay.png` in the app bundle's Resources.
    static func load() -> [SponsorItem] {
        var items: [SponsorItem] = []
        let candidates: [(String, [String])] = [
            ("微信支付", ["sponsor_wechat", "SponsorWechat"]),
            ("支付宝", ["sponsor_alipay", "SponsorAlipay"])
        ]
        for (title, names) in candidates {
            for name in names {
                if let url = Bundle.main.url(forResource: name, withExtension: "png"),
                   let image = NSImage(contentsOf: url) {
                    items.append(SponsorItem(title: title, image: image))
                    break
                }
            }
        }
        return items
    }
}

struct SponsorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    private var items: [SponsorItem] { SponsorAssets.load() }

    var body: some View {
        VStack(spacing: 0) {
            sheetHeader("赞助支持", dismiss: dismiss)
            Divider()

            ScrollView {
                VStack(spacing: 16) {
                    if items.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "heart.fill")
                                .font(.system(size: 32))
                                .foregroundColor(.pink)
                            Text("打赏方式即将上线")
                                .font(.headline)
                            Text("可以先给仓库点个 Star ⭐，这也是对作者最大的支持。")
                                .font(.callout)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .padding(24)
                        .frame(maxWidth: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: AboutStyle.cardRadius, style: .continuous)
                                .fill(AboutStyle.cardFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: AboutStyle.cardRadius, style: .continuous)
                                .strokeBorder(AboutStyle.cardStroke, lineWidth: 0.5)
                        )
                    } else {
                        ForEach(items) { item in
                            VStack(spacing: 10) {
                                Image(nsImage: item.image)
                                    .interpolation(.none)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 210, height: 227)
                                    .background(Color.white)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
                                    )
                                    .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
                                Text(item.title)
                                    .font(.callout.weight(.medium))
                            }
                        }
                        Text("如果「口袋触控板」帮到了你，欢迎扫码请作者喝杯咖啡，支持项目持续开发。")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Button {
                        openURL(AppInfo.repoURL)
                    } label: {
                        Label("去 GitHub 点 Star", systemImage: "star")
                            .frame(minWidth: 160)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                .padding(20)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AboutStyle.pageBackground)
    }
}

// MARK: - Changelog

struct ChangelogView: View {
    @ObservedObject var updater: UpdateChecker
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("更新记录")
                    .font(.headline)
                Spacer()
                Button("在 GitHub 查看") { openURL(AppInfo.releasesPageURL) }
                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            if updater.isLoadingReleases && updater.releases.isEmpty {
                ProgressView("正在加载…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = updater.releasesError, updater.releases.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 28))
                        .foregroundColor(.secondary)
                    Text("加载失败：\(error)")
                        .font(.callout)
                        .foregroundColor(.secondary)
                    Button("重试") { Task { await updater.loadReleases() } }
                    Button("打开 Releases 页面") { openURL(AppInfo.releasesPageURL) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(20)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(updater.releases) { release in
                            AboutCard {
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack(spacing: 6) {
                                        Text(release.tagName)
                                            .font(.callout.weight(.semibold))
                                        if release.version == AppInfo.version {
                                            Text("当前版本")
                                                .font(.caption2.weight(.medium))
                                                .foregroundColor(.accentColor)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                                        }
                                        Spacer()
                                        Text(release.dateText)
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                    Text(release.notesText)
                                        .font(.footnote)
                                        .foregroundColor(.secondary)
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Button("查看发布页") { openURL(release.htmlURL) }
                                        .buttonStyle(.link)
                                        .font(.footnote)
                                }
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .padding(16)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AboutStyle.pageBackground)
        .task {
            if updater.releases.isEmpty { await updater.loadReleases() }
        }
    }
}

private func sheetHeader(_ title: String, dismiss: DismissAction) -> some View {
    HStack {
        Text(title)
            .font(.headline)
        Spacer()
        Button("完成") { dismiss() }
            .keyboardShortcut(.defaultAction)
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 14)
}

// MARK: - About view

struct AboutView: View {
    var autoCheck: Bool = false
    /// Off-screen rendering (ImageRenderer) cannot rasterize a ScrollView, so tests can turn it off.
    var scrollable: Bool = true

    @StateObject private var updater = UpdateChecker()
    @StateObject private var installer = UpdateInstaller()
    @State private var showChangelog = false
    @State private var showSponsor = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        ZStack {
            if scrollable {
                VisualEffectBackground(material: .underWindowBackground, blending: .behindWindow)
                    .ignoresSafeArea()
            } else {
                AboutStyle.pageBackground
            }
            Group {
                if scrollable {
                    ScrollView { content }
                } else {
                    content
                }
            }
        }
        .frame(width: 400, height: 600)
        .sheet(isPresented: $showChangelog) {
            ChangelogView(updater: updater)
                .frame(width: 420, height: 520)
        }
        .sheet(isPresented: $showSponsor) {
            SponsorView()
                .frame(width: 360, height: 470)
        }
        .task {
            if autoCheck { await updater.check() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .aboutCheckUpdate)) { _ in
            Task { await updater.check() }
        }
    }

    private var content: some View {
        VStack(spacing: 14) {
            header
            if let text = updater.statusText {
                statusCard(text)
            }
            linksCard
            Text("© \(String(Calendar.current.component(.year, from: Date()))) \(AppInfo.author) · PolyForm Noncommercial 1.0.0")
                .font(.caption)
                .foregroundColor(.secondary)
                .padding(.top, 2)
        }
        .padding(.horizontal, 20)
        .padding(.top, 30)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity)
    }

    private var header: some View {
        VStack(spacing: 6) {
            AppIconBadge(size: 72)
                .padding(.bottom, 6)
            Text(AppInfo.displayName)
                .font(.title2.weight(.semibold))
            Text(AppInfo.versionText)
                .font(.footnote)
                .foregroundColor(.secondary)
                .monospacedDigit()
            Text(AppInfo.tagline)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .padding(.top, 2)
            HStack(spacing: 8) {
                Button {
                    installer.reset()
                    Task { await updater.check() }
                } label: {
                    HStack(spacing: 5) {
                        if updater.isChecking {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                        }
                        Text("检查更新")
                    }
                    .frame(minWidth: 86)
                }
                .buttonStyle(.borderedProminent)
                .disabled(updater.isChecking)

                Button {
                    showChangelog = true
                    Task { await updater.loadReleases() }
                } label: {
                    Label("更新记录", systemImage: "doc.text")
                        .frame(minWidth: 86)
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.regular)
            .padding(.top, 10)
        }
        .frame(maxWidth: .infinity)
    }

    private func statusCard(_ text: String) -> some View {
        AboutCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: statusIcon)
                        .foregroundColor(statusTint)
                    Text(text)
                        .font(.callout)
                        .foregroundColor(.primary)
                    Spacer()
                }
                if let release = updater.update {
                    Text(release.notesText)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    updateControls(for: release)
                } else if updater.statusIsError {
                    Button("打开 Releases 页面") {
                        openURL(AppInfo.releasesPageURL)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func updateControls(for release: ReleaseInfo) -> some View {
        switch installer.phase {
        case .idle:
            HStack(spacing: 8) {
                Button {
                    Task { await installer.start(release: release) }
                } label: {
                    Label("立即更新到 v\(release.version)", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.borderedProminent)
                Button("查看发布页") {
                    openURL(release.htmlURL)
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.small)

        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                    Text(message)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    Button("重试") {
                        Task { await installer.start(release: release) }
                    }
                    .buttonStyle(.borderedProminent)
                    Button("查看发布页") {
                        openURL(release.htmlURL)
                    }
                    .buttonStyle(.bordered)
                }
                .controlSize(.small)
            }

        case .downloading(let progress):
            VStack(alignment: .leading, spacing: 5) {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                Text("正在下载 v\(release.version)… \(Int((progress * 100).rounded()))%")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .monospacedDigit()
            }

        case .verifying:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在校验更新包…")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

        case .extracting:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在解压更新包…")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

        case .installing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在安装，完成后会自动重新启动…")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

        case .done:
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundColor(.green)
                Text("更新完成，正在重新启动…")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    private var linksCard: some View {
        AboutCard {
            SettingsRow(icon: "person.fill", tint: .blue, title: "作者", subtitle: AppInfo.author) {
                openURL(AppInfo.authorURL)
            }
            SettingsRow(icon: "chevron.left.forwardslash.chevron.right", tint: .indigo, title: "开源仓库", subtitle: "pocketpad") {
                openURL(AppInfo.repoURL)
            }
            SettingsRow(icon: "heart.fill", tint: .pink, title: "赞助支持", subtitle: "支持项目持续开发") {
                showSponsor = true
            }
            SettingsRow(icon: "bubble.left.and.bubble.right.fill", tint: .green, title: "意见反馈", subtitle: "报告问题或提交建议", showsDivider: false) {
                openURL(AppInfo.issuesURL)
            }
        }
    }

    private var statusIcon: String {
        if updater.statusIsError { return "exclamationmark.triangle.fill" }
        if updater.update != nil { return "arrow.down.circle.fill" }
        return "checkmark.circle.fill"
    }

    private var statusTint: Color {
        if updater.statusIsError { return .orange }
        if updater.update != nil { return .accentColor }
        return .green
    }
}

// MARK: - About window

final class AboutWindowController {
    private var window: NSWindow?

    func show(autoCheck: Bool) {
        if window == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 600),
                styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = "关于 口袋触控板"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.backgroundColor = .clear
            window.isOpaque = false
            window.hasShadow = true
            window.isReleasedWhenClosed = false
            window.center()
            window.contentView = NSHostingView(rootView: AboutView(autoCheck: autoCheck))
            self.window = window
        } else if autoCheck {
            NotificationCenter.default.post(name: .aboutCheckUpdate, object: nil)
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
