import SwiftUI
import UIKit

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

    /// On iPhone the unsigned .ipa has to be re-signed, so send people to the release page.
    var downloadURL: URL { htmlURL }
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

/// Turns raw URLSession errors (mostly network / TLS failures on the phone's Wi-Fi) into
/// short Chinese hints instead of "TLS错误导致安全连接失败。" with no clue what to do.
func friendlyUpdateError(_ error: Error) -> String {
    let ns = error as NSError
    guard ns.domain == NSURLErrorDomain else { return ns.localizedDescription }
    switch ns.code {
    case NSURLErrorSecureConnectionFailed,
         NSURLErrorServerCertificateUntrusted,
         NSURLErrorServerCertificateHasBadDate,
         NSURLErrorServerCertificateNotYetValid,
         NSURLErrorServerCertificateHasUnknownRoot:
        return "无法与 GitHub 建立安全连接（连接被中断）。请检查手机网络、代理或 VPN 后重试。"
    case NSURLErrorTimedOut:
        return "连接 GitHub 超时。请检查手机网络、代理或 VPN 后重试。"
    case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost:
        return "手机网络不可用，请检查 Wi‑Fi 或蜂窝网络后重试。"
    case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed, NSURLErrorCannotConnectToHost:
        return "无法连接到 GitHub。请检查手机网络、DNS 或代理后重试。"
    default:
        return ns.localizedDescription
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
            print("[update] latest=\(release.tagName) current=\(AppInfo.version)")
            if isVersionNewer(release.version, than: AppInfo.version) {
                update = release
                statusText = "发现新版本 v\(release.version)"
            } else {
                statusText = "已是最新版本（v\(AppInfo.version)）"
            }
        } catch {
            statusIsError = true
            statusText = "检查更新失败：\(friendlyUpdateError(error))"
            let ns = error as NSError
            print("[update] check failed: domain=\(ns.domain) code=\(ns.code) desc=\(ns.localizedDescription) underlying=\(String(describing: ns.userInfo[NSUnderlyingErrorKey]))")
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
            let ns = error as NSError
            print("[update] loadReleases failed: domain=\(ns.domain) code=\(ns.code) desc=\(ns.localizedDescription)")
        }
    }
}

// MARK: - In-app update downloader (iPhone)

/// Downloads the release's unsigned .ipa inside the app with progress. iOS does not allow an
/// app to replace itself, so when the download finishes we offer AltStore / SideStore deep
/// links and the system share sheet instead of opening a web page.
@MainActor
final class UpdateDownloader: ObservableObject {
    enum Phase: Equatable {
        case idle
        case downloading(Double)
        case done(URL)
        case failed(String)
    }

    @Published var phase: Phase = .idle

    func reset() {
        phase = .idle
    }

    func start(release: ReleaseInfo) async {
        if case .downloading = phase { return }
        guard let asset = release.assets?.first(where: { $0.name.hasSuffix(".ipa") }) else {
            phase = .failed("这个版本没有提供 iPhone 安装包")
            return
        }

        phase = .downloading(0)
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let destination = directory.appendingPathComponent("PocketPad-\(release.version).ipa")

        do {
            try? FileManager.default.removeItem(at: destination)
            var request = URLRequest(url: asset.browserDownloadURL)
            request.setValue("PocketPad/\(AppInfo.version)", forHTTPHeaderField: "User-Agent")
            request.timeoutInterval = 30

            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw UpdateError.http(0)
            }
            guard (200..<300).contains(http.statusCode) else {
                throw UpdateError.http(http.statusCode)
            }

            let total = http.expectedContentLength
            guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
                throw UpdateError.http(0)
            }
            let handle = try FileHandle(forWritingTo: destination)
            defer { try? handle.close() }

            var received: Int64 = 0
            var buffer = Data()
            buffer.reserveCapacity(128 * 1024)

            for try await byte in bytes {
                buffer.append(byte)
                if buffer.count >= 128 * 1024 {
                    try handle.write(contentsOf: buffer)
                    received += Int64(buffer.count)
                    buffer.removeAll(keepingCapacity: true)
                    if total > 0 {
                        phase = .downloading(min(1.0, Double(received) / Double(total)))
                    }
                }
            }
            if !buffer.isEmpty {
                try handle.write(contentsOf: buffer)
                received += Int64(buffer.count)
            }
            phase = .done(destination)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            phase = .failed("下载失败：\(friendlyUpdateError(error))")
        }
    }
}

// MARK: - Shared components

struct AppIconBadge: View {
    var size: CGFloat = 76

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
        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
    }
}

/// iOS Settings-style row: colored rounded-square SF Symbol + title + subtitle + chevron.
struct AboutRow: View {
    let icon: String
    let tint: Color
    let title: String
    let subtitle: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 29, height: 29)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(tint))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body)
                        .foregroundColor(.primary)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color(uiColor: .tertiaryLabel))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Sponsor

struct SponsorItem: Identifiable {
    let id = UUID()
    let title: String
    let image: UIImage
}

enum SponsorAssets {
    /// Looks for image sets named `SponsorWechat` / `SponsorAlipay` in Assets.xcassets
    /// (or bundled files named sponsor_wechat.png / sponsor_alipay.png).
    static func load() -> [SponsorItem] {
        var items: [SponsorItem] = []
        let candidates: [(String, [String])] = [
            ("微信支付", ["SponsorWechat", "sponsor_wechat"]),
            ("支付宝", ["SponsorAlipay", "sponsor_alipay"])
        ]
        for (title, names) in candidates {
            for name in names {
                if let image = UIImage(named: name) {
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
        NavigationStack {
            List {
                if items.isEmpty {
                    Section {
                        VStack(spacing: 10) {
                            Image(systemName: "heart.fill")
                                .font(.system(size: 32))
                                .foregroundColor(.pink)
                            Text("打赏方式即将上线")
                                .font(.headline)
                            Text("可以先给仓库点个 Star ⭐，这也是对作者最大的支持。")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                    }
                } else {
                    ForEach(items) { item in
                        Section {
                            VStack(spacing: 10) {
                                Image(uiImage: item.image)
                                    .interpolation(.none)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 230, height: 249)
                                    .background(Color.white)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .strokeBorder(Color(uiColor: .separator), lineWidth: 0.5)
                                    )
                                Text(item.title)
                                    .font(.footnote.weight(.medium))
                                    .foregroundColor(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                        } footer: {
                            Text("如果「口袋触控板」帮到了你，欢迎扫码请作者喝杯咖啡，支持项目持续开发。")
                        }
                    }
                }

                Section {
                    Button {
                        openURL(AppInfo.repoURL)
                    } label: {
                        Label("去 GitHub 点 Star", systemImage: "star")
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("赞助支持")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - Changelog

struct ChangelogView: View {
    @ObservedObject var updater: UpdateChecker
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            Group {
                if updater.isLoadingReleases && updater.releases.isEmpty {
                    ProgressView("正在加载…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error = updater.releasesError, updater.releases.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 30))
                            .foregroundColor(.secondary)
                        Text("加载失败：\(error)")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                        Button("重试") { Task { await updater.loadReleases() } }
                            .buttonStyle(.bordered)
                        Button("打开 Releases 页面") { openURL(AppInfo.releasesPageURL) }
                            .buttonStyle(.bordered)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(updater.releases) { release in
                            Section {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(release.notesText)
                                        .font(.footnote)
                                        .foregroundColor(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Button("查看发布页") { openURL(release.htmlURL) }
                                        .font(.footnote.weight(.medium))
                                }
                                .padding(.vertical, 2)
                            } header: {
                                HStack {
                                    Text(release.tagName)
                                        .font(.subheadline.weight(.semibold))
                                    if release.version == AppInfo.version {
                                        Text("当前版本")
                                            .font(.caption2.weight(.medium))
                                            .foregroundColor(.accentColor)
                                    }
                                    Spacer()
                                    Text(release.dateText)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("更新记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                if updater.releases.isEmpty { await updater.loadReleases() }
            }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - About view

struct AboutView: View {
    @StateObject private var updater = UpdateChecker()
    @StateObject private var downloader = UpdateDownloader()
    @State private var showChangelog = false
    @State private var showSponsor = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            Section {
                VStack(spacing: 8) {
                    AppIconBadge(size: 76)
                        .padding(.bottom, 2)
                    Text(AppInfo.displayName)
                        .font(.title2.weight(.semibold))
                    Text(AppInfo.versionText)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                    Text(AppInfo.tagline)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    HStack(spacing: 10) {
                        Button {
                            downloader.reset()
                            Task { await updater.check() }
                        } label: {
                            HStack(spacing: 5) {
                                if updater.isChecking {
                                    ProgressView()
                                        .controlSize(.mini)
                                } else {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                }
                                Text("检查更新")
                            }
                            .font(.footnote.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .frame(height: 34)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(updater.isChecking)

                        Button {
                            showChangelog = true
                            Task { await updater.loadReleases() }
                        } label: {
                            Label("更新记录", systemImage: "doc.text")
                                .font(.footnote.weight(.medium))
                                .frame(maxWidth: .infinity)
                                .frame(height: 34)
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.top, 6)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
            }

            if let text = updater.statusText {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: statusIcon)
                                .foregroundColor(statusTint)
                            Text(text)
                                .font(.footnote)
                                .foregroundColor(.secondary)
                            Spacer()
                        }
                        if let release = updater.update {
                            Text(release.notesText)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(8)
                                .fixedSize(horizontal: false, vertical: true)
                            updateControls(for: release)
                        } else if updater.statusIsError {
                            HStack(spacing: 8) {
                                Button {
                                    downloader.reset()
                                    Task { await updater.check() }
                                } label: {
                                    Label("重试", systemImage: "arrow.clockwise")
                                }
                                .font(.footnote.weight(.medium))
                                .buttonStyle(.borderedProminent)
                                .disabled(updater.isChecking)

                                Button("打开 Releases 页面") {
                                    openURL(AppInfo.releasesPageURL)
                                }
                                .font(.footnote.weight(.medium))
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Section {
                AboutRow(icon: "person.fill", tint: .blue, title: "作者", subtitle: AppInfo.author) {
                    openURL(AppInfo.authorURL)
                }
                AboutRow(icon: "chevron.left.forwardslash.chevron.right", tint: .indigo, title: "开源仓库", subtitle: "pocketpad") {
                    openURL(AppInfo.repoURL)
                }
                AboutRow(icon: "heart.fill", tint: .pink, title: "赞助支持", subtitle: "支持项目持续开发") {
                    showSponsor = true
                }
                AboutRow(icon: "bubble.left.and.bubble.right.fill", tint: .green, title: "意见反馈", subtitle: "报告问题或提交建议") {
                    openURL(AppInfo.issuesURL)
                }
            } footer: {
                Text("© \(String(Calendar.current.component(.year, from: Date()))) \(AppInfo.author) · PolyForm Noncommercial 1.0.0")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showChangelog) {
            ChangelogView(updater: updater)
        }
        .sheet(isPresented: $showSponsor) {
            SponsorView()
        }
        .task {
            if updater.statusText == nil { await updater.check() }
        }
    }

    @ViewBuilder
    private func updateControls(for release: ReleaseInfo) -> some View {
        switch downloader.phase {
        case .idle:
            HStack(spacing: 8) {
                Button {
                    Task { await downloader.start(release: release) }
                } label: {
                    Label("立即更新到 v\(release.version)", systemImage: "arrow.down.circle")
                }
                .font(.footnote.weight(.medium))
                .buttonStyle(.borderedProminent)
                Button("发布页") {
                    openURL(release.htmlURL)
                }
                .font(.footnote.weight(.medium))
                .buttonStyle(.bordered)
            }

        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Text(message)
                    .font(.caption)
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("重试") {
                        Task { await downloader.start(release: release) }
                    }
                    .font(.footnote.weight(.medium))
                    .buttonStyle(.borderedProminent)
                    Button("发布页") {
                        openURL(release.htmlURL)
                    }
                    .font(.footnote.weight(.medium))
                    .buttonStyle(.bordered)
                }
            }

        case .downloading(let progress):
            VStack(alignment: .leading, spacing: 5) {
                ProgressView(value: progress)
                Text("正在下载更新包… \(Int((progress * 100).rounded()))%")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .monospacedDigit()
            }

        case .done(let fileURL):
            VStack(alignment: .leading, spacing: 8) {
                Label("更新包已下载到本机", systemImage: "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundColor(.green)
                Text("iOS 不允许应用自行覆盖安装，请用 AltStore / SideStore 或电脑上的 Sideloadly 安装刚下载的 ipa。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    if let altURL = installerURL(for: release, scheme: "altstore"),
                       UIApplication.shared.canOpenURL(altURL) {
                        Button("用 AltStore 安装") {
                            UIApplication.shared.open(altURL)
                        }
                        .font(.footnote.weight(.medium))
                        .buttonStyle(.borderedProminent)
                    }
                    if let sideURL = installerURL(for: release, scheme: "sidestore"),
                       UIApplication.shared.canOpenURL(sideURL) {
                        Button("用 SideStore 安装") {
                            UIApplication.shared.open(sideURL)
                        }
                        .font(.footnote.weight(.medium))
                        .buttonStyle(.borderedProminent)
                    }
                    ShareLink(item: fileURL) {
                        Label("存储 / 分享 ipa", systemImage: "square.and.arrow.up")
                            .font(.footnote.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    private func installerURL(for release: ReleaseInfo, scheme: String) -> URL? {
        guard let ipa = release.assets?.first(where: { $0.name.hasSuffix(".ipa") })?.browserDownloadURL else {
            return nil
        }
        var components = URLComponents()
        components.scheme = scheme
        components.host = "install"
        components.queryItems = [URLQueryItem(name: "url", value: ipa.absoluteString)]
        return components.url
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
