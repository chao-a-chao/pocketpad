import SwiftUI
import AppKit

// MARK: - Frosted glass backdrop

/// NSVisualEffectView wrapper so SwiftUI panels / windows get real macOS frosted glass (vibrancy).
struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover
    var blending: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blending
        view.state = .active
        view.isEmphasized = false
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blending
        nsView.state = .active
    }
}

// MARK: - Model

final class StatusPanelModel: ObservableObject {
    @Published var active = false
    @Published var remote = "-"
    @Published var packetsPerSecond = 0
    @Published var trusted = false
    @Published var dryRun = false
    @Published var lanAddress = "未知"
    @Published var port: UInt16 = 49200
    @Published var pairingCode: Int = 0
    @Published var sensitivity: Double = 2.4
    @Published var naturalScroll = true
    @Published var momentum = true
    @Published var reverseSpace = false
    @Published var availableUpdateVersion: String?

    var onOpenAccessibility: () -> Void = {}
    var onSetSensitivity: (Double) -> Void = { _ in }
    var onSetNaturalScroll: (Bool) -> Void = { _ in }
    var onSetMomentum: (Bool) -> Void = { _ in }
    var onSetReverseSpace: (Bool) -> Void = { _ in }
    var onCheckForUpdates: () -> Void = {}
    var onShowAbout: () -> Void = {}
    var onQuit: () -> Void = {}
}

// MARK: - Panel view

struct StatusPanelView: View {
    @ObservedObject var model: StatusPanelModel
    @State private var showSensitivity = false
    @State private var hoveringRow: String?

    private let sensitivityOptions: [Double] = [1.2, 1.8, 2.4, 3.0, 4.0]

    var body: some View {
        VStack(spacing: 0) {
            header
            divider
            if !model.trusted && !model.dryRun {
                permissionRow
                divider
            }
            controls
            divider
            infoSection
            divider
            actions
        }
        .frame(width: 304)
        .background(
            VisualEffectBackground(material: .popover, blending: .behindWindow)
                .ignoresSafeArea()
        )
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            AppIconBadge(size: 34)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(model.active ? Color.green : Color.secondary.opacity(0.45))
                        .frame(width: 7, height: 7)
                    Text(model.active ? "已连接" : "等待 iPhone 连接")
                        .font(.system(size: 13, weight: .semibold))
                }
                Text(model.active ? "\(model.remote) · \(model.packetsPerSecond) 包/秒" : "UDP \(String(model.port)) · 同一 Wi‑Fi 下自动发现")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    private var divider: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor).opacity(0.5))
            .frame(height: 0.5)
            .padding(.horizontal, 10)
    }

    // MARK: Permission

    private var permissionRow: some View {
        Button {
            model.onOpenAccessibility()
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13))
                    .foregroundColor(.orange)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text("辅助功能未授权")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.primary)
                    Text("点此打开系统设置并勾选「口袋触控板」")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(Color(nsColor: .tertiaryLabelColor))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Controls

    private var controls: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) { showSensitivity.toggle() }
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "cursorarrow.motionlines")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .frame(width: 18)
                    Text("指针灵敏度")
                        .font(.system(size: 13))
                        .foregroundColor(.primary)
                    Spacer(minLength: 0)
                    Text(String(format: "%.1f×", model.sensitivity))
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(Color(nsColor: .tertiaryLabelColor))
                        .rotationEffect(.degrees(showSensitivity ? 90 : 0))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showSensitivity {
                VStack(spacing: 1) {
                    ForEach(sensitivityOptions, id: \.self) { value in
                        Button {
                            model.onSetSensitivity(value)
                            withAnimation(.easeInOut(duration: 0.16)) { showSensitivity = false }
                        } label: {
                            HStack {
                                Text(String(format: "%.1f×", value))
                                    .font(.system(size: 12))
                                    .foregroundColor(.primary)
                                Spacer()
                                if abs(model.sensitivity - value) < 0.01 {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundColor(.accentColor)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.leading, 27)
                .padding(.trailing, 12)
                .padding(.bottom, 4)
            }

            toggleRow(
                icon: "arrow.up.arrow.down",
                title: "自然滚动",
                isOn: Binding(get: { model.naturalScroll }, set: { model.onSetNaturalScroll($0) })
            )
            toggleRow(
                icon: "scroll",
                title: "滚动惯性",
                isOn: Binding(get: { model.momentum }, set: { model.onSetMomentum($0) })
            )
            toggleRow(
                icon: "arrow.left.arrow.right",
                title: "反转桌面切换方向",
                isOn: Binding(get: { model.reverseSpace }, set: { model.onSetReverseSpace($0) })
            )
        }
        .padding(.vertical, 6)
    }

    private func toggleRow(icon: String, title: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 12))
                .foregroundColor(.secondary)
                .frame(width: 18)
            Text(title)
                .font(.system(size: 13))
            Spacer(minLength: 0)
            Toggle("", isOn: isOn)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
    }

    // MARK: Info

    private var infoSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 9) {
                Image(systemName: "wifi")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .frame(width: 18)
                Text("本机地址 \(model.lanAddress) · 端口 \(String(model.port))")
                    .font(.system(size: 12))
                    .monospacedDigit()
            }
            HStack(spacing: 9) {
                Image(systemName: "key.fill")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .frame(width: 18)
                Text("配对码")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                Text(String(format: "%06d", model.pairingCode))
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .textSelection(.enabled)
            }
            Text("iPhone 首次连接时输入上面的地址与配对码，之后会自动验证")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .padding(.leading, 27)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    // MARK: Actions

    private var actions: some View {
        VStack(spacing: 0) {
            actionRow(icon: "arrow.triangle.2.circlepath", title: "检查更新…", badge: model.availableUpdateVersion.map { "v\($0) 可用" }) {
                model.onCheckForUpdates()
            }
            actionRow(icon: "info.circle", title: "关于 口袋触控板…") {
                model.onShowAbout()
            }
            actionRow(icon: "power", title: "退出 口袋触控板", shortcut: "⌘Q") {
                model.onQuit()
            }
        }
        .padding(.vertical, 5)
    }

    private func actionRow(icon: String, title: String, badge: String? = nil, shortcut: String? = nil, action: @escaping () -> Void) -> some View {
        let hovering = hoveringRow == title
        return Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 13))
                    .foregroundColor(.primary)
                Spacer(minLength: 0)
                if let badge {
                    Text(badge)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.accentColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                }
                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovering ? Color.primary.opacity(0.07) : Color.clear)
            )
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside {
                hoveringRow = title
            } else if hoveringRow == title {
                hoveringRow = nil
            }
        }
    }
}
