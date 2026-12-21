import SwiftUI
import AppKit

// MARK: - App metadata

enum AppInfo {
    static let displayName = "口袋触控板"
    static let englishName = "PocketPad"
    static let tagline = "把 iPhone 变成 Mac 触控板"
    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    static let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
    static let author = "chao2949717794-arch"
    static let repo = "chao2949717794-arch/pocketpad"
    static let repoURL = URL(string: "https://github.com/chao2949717794-arch/pocketpad")!
    static let releasesPageURL = URL(string: "https://github.com/chao2949717794-arch/pocketpad/releases")!
    static let issuesURL = URL(string: "https://github.com/chao2949717794-arch/pocketpad/issues")!
    static let authorURL = URL(string: "https://github.com/chao2949717794-arch")!
    static let latestReleaseAPI = URL(string: "https://api.github.com/repos/chao2949717794-arch/pocketpad/releases/latest")!
    static let releasesAPI = URL(string: "https://api.github.com/repos/chao2949717794-arch/pocketpad/releases?per_page=15")!
}

extension Notification.Name {
    static let aboutCheckUpdate = Notification.Name("PocketPadAboutCheckUpdate")
}

// MARK: - GitHub release model

struct ReleaseInfo: Identifiable, Decodable {
    struct Asset: Decodable {
        let name: String
        let browserDownloadURL: URL

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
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
            statusText = "检查更新失败：\(error.localizedDescription)"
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
            releasesError = error.localizedDescription
        }
    }
}

// MARK: - Shared small views

struct AppIconBadge: View {
    var size: CGFloat = 68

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
        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
    }
}

struct InfoPill: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .monospacedDigit()
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule().fill(Color.primary.opacity(0.07))
            )
    }
}

struct InfoCard: View {
    let icon: String
    let title: String
    let subtitle: String
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundColor(.accentColor)
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .padding(.horizontal, 8)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(hovering ? 0.09 : 0.05))
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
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
            ("微信", ["sponsor_wechat", "SponsorWechat"]),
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
        VStack(spacing: 14) {
            HStack {
                Text("赞助支持").font(.headline)
                Spacer()
                Button("关闭") { dismiss() }
            }

            Text("如果「口袋触控板」帮到了你，欢迎请作者喝杯咖啡，支持项目持续开发。")
                .font(.footnote)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            if items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 30))
                        .foregroundColor(.pink)
                    Text("打赏方式即将上线")
                        .font(.subheadline.weight(.medium))
                    Text("可以先给仓库点个 Star ⭐，这也是对作者最大的支持。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(16)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
            } else {
                HStack(alignment: .top, spacing: 18) {
                    ForEach(items) { item in
                        VStack(spacing: 6) {
                            Image(nsImage: item.image)
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 150, height: 150)
                                .background(Color.white)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            Text(item.title)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }

            Button {
                openURL(AppInfo.repoURL)
            } label: {
                Label("去 GitHub 点 Star", systemImage: "star")
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Changelog

struct ChangelogView: View {
    @ObservedObject var updater: UpdateChecker
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("更新记录").font(.headline)
                Spacer()
                Button("关闭") { dismiss() }
            }
            .padding(16)
            Divider()

            if updater.isLoadingReleases && updater.releases.isEmpty {
                ProgressView("正在加载…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = updater.releasesError, updater.releases.isEmpty {
                VStack(spacing: 10) {
                    Text("加载失败：\(error)")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    Button("打开 Releases 页面") { openURL(AppInfo.releasesPageURL) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(updater.releases) { release in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Text(release.tagName)
                                        .font(.system(size: 14, weight: .semibold))
                                    if release.version == AppInfo.version {
                                        Text("当前版本")
                                            .font(.caption2)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                                            .foregroundColor(.accentColor)
                                    }
                                    Spacer()
                                    Text(release.dateText)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Text(release.notesText)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .textSelection(.enabled)
                                Button("查看发布页") { openURL(release.htmlURL) }
                                    .buttonStyle(.link)
                                    .font(.caption)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
                        }
                    }
                    .padding(16)
                }
            }
        }
        .task {
            if updater.releases.isEmpty { await updater.loadReleases() }
        }
    }
}

// MARK: - About view

struct AboutView: View {
    var autoCheck: Bool = false

    @StateObject private var updater = UpdateChecker()
    @State private var showChangelog = false
    @State private var showSponsor = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                AppIconBadge(size: 68)
                    .padding(.top, 6)
                Text(AppInfo.displayName)
                    .font(.system(size: 22, weight: .bold))
                HStack(spacing: 8) {
                    InfoPill(text: "v\(AppInfo.version)")
                    Button {
                        Task { await updater.check() }
                    } label: {
                        HStack(spacing: 4) {
                            if updater.isChecking {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                            }
                            Text("检查更新")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(updater.isChecking)

                    Button {
                        showChangelog = true
                        Task { await updater.loadReleases() }
                    } label: {
                        Label("更新记录", systemImage: "doc.text")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Text(AppInfo.tagline)
                    .font(.footnote)
                    .foregroundColor(.secondary)

                updateStatus

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    InfoCard(icon: "person", title: "作者", subtitle: AppInfo.author) {
                        openURL(AppInfo.authorURL)
                    }
                    InfoCard(icon: "chevron.left.forwardslash.chevron.right", title: "开源仓库", subtitle: "pocketpad") {
                        openURL(AppInfo.repoURL)
                    }
                    InfoCard(icon: "heart", title: "赞助支持", subtitle: "支持项目持续开发") {
                        showSponsor = true
                    }
                    InfoCard(icon: "bubble.left", title: "意见反馈", subtitle: "报告问题或提交建议") {
                        openURL(AppInfo.issuesURL)
                    }
                }
                .padding(.top, 4)

                Text("© \(Calendar.current.component(.year, from: Date())) \(AppInfo.author) · PolyForm Noncommercial 1.0.0")
                    .font(.caption2)
                    .foregroundColor(.secondary.opacity(0.7))
                    .padding(.top, 6)
            }
            .padding(20)
        }
        .frame(width: 460, height: 560)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $showChangelog) {
            ChangelogView(updater: updater)
                .frame(width: 460, height: 520)
        }
        .sheet(isPresented: $showSponsor) {
            SponsorView()
                .frame(width: 380, height: 400)
        }
        .task {
            if autoCheck { await updater.check() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .aboutCheckUpdate)) { _ in
            Task { await updater.check() }
        }
    }

    @ViewBuilder
    private var updateStatus: some View {
        if let text = updater.statusText {
            VStack(spacing: 8) {
                Text(text)
                    .font(.footnote)
                    .foregroundColor(updater.statusIsError ? .orange : .secondary)
                if let release = updater.update {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(release.notesText)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        HStack(spacing: 8) {
                            Button("下载更新 v\(release.version)") {
                                openURL(release.preferredDownloadURL)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            Button("查看发布页") {
                                openURL(release.htmlURL)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
                } else if updater.statusIsError {
                    Button("打开 Releases 页面") {
                        openURL(AppInfo.releasesPageURL)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(.top, 2)
        }
    }
}

// MARK: - About window

final class AboutWindowController {
    private var window: NSWindow?

    func show(autoCheck: Bool) {
        if window == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 460, height: 560),
                styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            window.title = "关于 口袋触控板"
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
