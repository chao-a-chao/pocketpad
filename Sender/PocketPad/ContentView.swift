import SwiftUI

struct ContentView: View {
    @StateObject private var model = AppModel()
    @State private var showSettings = false

    var body: some View {
        GeometryReader { proxy in
            let isLandscape = proxy.size.width > proxy.size.height
            let insets = proxy.safeAreaInsets
            ZStack {
                Color.black

                TouchSurfaceRepresentable(client: model.client, haptics: model.haptics, settings: model.settings)

                VStack(spacing: 0) {
                    topBar(isLandscape: isLandscape)
                        .padding(.top, isLandscape ? 6 : 8)
                    Spacer(minLength: 0)
                    hints(isLandscape: isLandscape)
                        .padding(.bottom, isLandscape ? 10 : 30)
                }
                .padding(.top, insets.top)
                .padding(.bottom, insets.bottom)
                .padding(.leading, insets.leading)
                .padding(.trailing, insets.trailing)

                if model.state != .ready {
                    if isLandscape {
                        // Landscape leaves little vertical room: keep the card scrollable.
                        ScrollView(.vertical, showsIndicators: false) {
                            connectCard
                                .padding(.vertical, 8)
                        }
                        .padding(.top, insets.top)
                        .padding(.bottom, insets.bottom)
                        .padding(.leading, insets.leading)
                        .padding(.trailing, insets.trailing)
                    } else {
                        connectCard
                            .padding(.top, insets.top)
                            .padding(.bottom, insets.bottom)
                    }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            model.haptics.start()
            model.applyOrientation()
        }
        .sheet(isPresented: $showSettings) {
            SettingsSheet(model: model, settings: model.settings)
        }
    }

    // MARK: - Top bar

    private func topBar(isLandscape: Bool) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
            Text(statusText)
                .font(.footnote.monospacedDigit())
                .foregroundColor(.white.opacity(0.75))
            if isLandscape {
                Text("横屏")
                    .font(.caption2)
                    .foregroundColor(.white.opacity(0.55))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.08))
                    .clipShape(Capsule())
            }
            Spacer()
            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(.white.opacity(0.8))
                    .frame(width: 40, height: 40)
                    .background(Color.white.opacity(0.08))
                    .clipShape(Circle())
            }
        }
        .padding(.horizontal, 16)
    }

    // MARK: - Bottom hints

    @ViewBuilder
    private func hints(isLandscape: Bool) -> some View {
        VStack(spacing: 4) {
            if isLandscape {
                Text("单指移动/轻点/长按拖动 · 双指滚动 · 捏合缩放 · 双指轻点右键")
                Text("三指上滑 调度中心 · 下滑 应用窗口 · 左右 切桌面 · 轻点 查词 · 四指捏合/张开 启动台/显示桌面")
            } else {
                Text("单指移动 · 轻点点击 · 长按拖动 · 双指滚动 · 捏合缩放 · 双指轻点右键")
                Text("三指上滑 调度中心 · 下滑 应用窗口 · 左右 切桌面 · 轻点 查词")
                Text("四指捏合 启动台 · 四指张开 显示桌面 · 双指左右轻扫翻页")
            }
        }
        .font(.footnote)
        .foregroundColor(.white.opacity(0.35))
        .multilineTextAlignment(.center)
        .padding(.horizontal, 20)
        .allowsHitTesting(false)
    }

    private var statusColor: Color {
        switch model.state {
        case .ready:
            return .green
        case .connecting, .pairing:
            return .orange
        case .failed:
            return .red
        case .idle:
            return Color.white.opacity(0.3)
        }
    }

    private var statusText: String {
        switch model.state {
        case .idle:
            return "未连接"
        case .connecting:
            return "连接中…"
        case .pairing:
            return "等待配对"
        case .ready:
            if let rtt = model.rttMs {
                return String(format: "已连接 · RTT %.0f ms", rtt)
            }
            return "已连接"
        case .failed:
            return "连接失败"
        }
    }

    // MARK: - Connect card

    private var connectCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            if case let .pairing(message) = model.state {
                pairingSection(message: message)
            } else {
                connectForm
            }
        }
        .padding(20)
        .background(Color(white: 0.12))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(.horizontal, 24)
        .frame(maxWidth: 520)
    }

    @ViewBuilder
    private func pairingSection(message: String?) -> some View {
        Text("输入配对码")
            .font(.headline)
            .foregroundColor(.white)
        Text("在 Mac 菜单栏打开「口袋触控板」面板，查看 6 位配对码。只需输入一次，之后会自动验证连接。")
            .font(.footnote)
            .foregroundColor(.white.opacity(0.6))
            .fixedSize(horizontal: false, vertical: true)

        HStack(spacing: 8) {
            TextField("6 位配对码", text: $model.pairingCodeInput)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .frame(height: 44)
                .background(Color.white.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .onChange(of: model.pairingCodeInput) { newValue in
                    let digits = String(newValue.filter(\.isNumber).prefix(6))
                    if digits != newValue { model.pairingCodeInput = digits }
                }
            Button("配对") {
                model.submitPairingCode()
            }
            .buttonStyle(.borderedProminent)
            .frame(height: 44)
            .disabled(model.pairingCodeInput.count != 6)
        }

        if let message {
            Text(message)
                .font(.caption)
                .foregroundColor(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }

        HStack(spacing: 16) {
            Button("重试") {
                model.retryPairing()
            }
            Button("返回重新连接") {
                model.disconnect()
            }
        }
        .font(.footnote)
        .foregroundColor(.white.opacity(0.75))
    }

    private var connectForm: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("连接 Mac 端")
                .font(.headline)
                .foregroundColor(.white)
            Text("先在 Mac 上运行「口袋触控板」，并确认两台设备在同一个 Wi‑Fi。")
                .font(.footnote)
                .foregroundColor(.white.opacity(0.6))
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                TextField("Mac 的 IP，例如 192.168.1.20", text: $model.hostInput)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 44)
                    .background(Color.white.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                Button("连接") {
                    model.connectToTypedHost()
                }
                .buttonStyle(.borderedProminent)
                .frame(height: 44)
            }

            Button {
                model.startDiscovery()
            } label: {
                HStack(spacing: 8) {
                    if model.isDiscovering {
                        ProgressView()
                            .tint(.white)
                    }
                    Text(model.isDiscovering ? "正在搜索…" : "自动搜索局域网里的 Mac")
                        .font(.footnote)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 40)
            }
            .buttonStyle(.bordered)

            if !model.discovered.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.discovered) { service in
                        Button {
                            model.connect(to: service)
                        } label: {
                            HStack {
                                Image(systemName: "desktopcomputer")
                                Text(service.name)
                                Spacer()
                                Image(systemName: "arrow.right.circle")
                            }
                            .font(.footnote)
                            .padding(.horizontal, 12)
                            .frame(height: 38)
                            .frame(maxWidth: .infinity)
                            .background(Color.white.opacity(0.06))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .foregroundColor(.white)
                    }
                }
            }

            if case .failed(let message) = model.state {
                Text("连接失败：\(message)")
                    .font(.caption)
                    .foregroundColor(.orange)
            }
        }
    }
}

struct SettingsSheet: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: TrackpadSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("轻点以点按", isOn: $settings.tapToClick)
                    Picker("辅助点按", selection: $settings.secondaryClickRaw) {
                        ForEach(TrackpadSettings.SecondaryClick.allCases) { option in
                            Text(option.title).tag(option.rawValue)
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("跟踪速度")
                            Spacer()
                            Text(String(format: "%.1f×", settings.pointerSpeed))
                                .foregroundColor(.secondary)
                                .monospacedDigit()
                        }
                        Slider(value: $settings.pointerSpeed, in: 0.4...2.4, step: 0.1)
                    }
                } header: {
                    Text("光标与点按")
                } footer: {
                    Text("“辅助点按”选“右下角点按”时，在触控板右下角轻点即可右键。")
                }

                Section {
                    Toggle("自然滚动", isOn: $settings.naturalScroll)
                    Toggle("滚动惯性", isOn: $settings.momentum)
                    Toggle("双指捏合以缩放", isOn: $settings.zoomEnabled)
                    Toggle("双指旋转", isOn: $settings.rotateEnabled)
                    Toggle("双指轻点两下以智能缩放", isOn: $settings.smartZoomEnabled)
                    Toggle("双指左右轻扫以翻页", isOn: $settings.pageSwipeEnabled)
                } header: {
                    Text("滚动与缩放")
                } footer: {
                    Text("自然滚动与滚动惯性以 Mac 端为准，连接后会自动同步 Mac 的当前设置；智能缩放用 ⌘+ / ⌘0 近似，旋转按约 28° 一步执行 ⌘R / ⌘L。")
                }

                Section {
                    Picker("调度中心", selection: $settings.missionControlFingers) {
                        Text("关闭").tag(0)
                        Text("三指上滑").tag(3)
                        Text("四指上滑").tag(4)
                    }
                    Picker("应用窗口", selection: $settings.appExposeFingers) {
                        Text("关闭").tag(0)
                        Text("三指下滑").tag(3)
                        Text("四指下滑").tag(4)
                    }
                    Picker("切换桌面", selection: Binding(
                        get: { settings.spaceSwipeFingers },
                        set: { newValue in
                            // The same finger count cannot drive both desktops and apps.
                            if newValue != 0, settings.appSwipeFingers == newValue {
                                settings.appSwipeFingers = 0
                            }
                            settings.spaceSwipeFingers = newValue
                        }
                    )) {
                        Text("关闭").tag(0)
                        Text("三指左右轻扫").tag(3)
                        Text("四指左右轻扫").tag(4)
                    }
                    Picker("切换应用", selection: Binding(
                        get: { settings.appSwipeFingers },
                        set: { newValue in
                            if newValue != 0, settings.spaceSwipeFingers == newValue {
                                settings.spaceSwipeFingers = 0
                            }
                            settings.appSwipeFingers = newValue
                        }
                    )) {
                        Text("关闭").tag(0)
                        Text("三指左右轻扫").tag(3)
                        Text("四指左右轻扫").tag(4)
                    }
                    Toggle("启动台（四指捏合）", isOn: $settings.launchpadEnabled)
                    Toggle("显示桌面（四指张开）", isOn: $settings.showDesktopEnabled)
                    Toggle("查词（三指轻点）", isOn: $settings.lookUpEnabled)
                } header: {
                    Text("更多手势")
                } footer: {
                    Text("默认：三指上滑调度中心、下滑应用窗口、左右轻扫切换桌面；四指左右轻扫切换最近使用的应用（等同 ⌘Tab / ⌘⇧Tab，左滑下一个、右滑上一个），捏合启动台、张开显示桌面。同一手指数只能绑定其中一项，选另一项时会自动关闭冲突项。")
                }

                Section {
                    Picker("屏幕方向", selection: $settings.orientationMode) {
                        Text("自动旋转").tag(0)
                        Text("竖屏").tag(1)
                        Text("横屏（操作模式）").tag(2)
                    }
                } header: {
                    Text("屏幕")
                } footer: {
                    Text("选“横屏（操作模式）”会把界面锁定为横屏并立即旋转；横屏时状态栏、提示文字和连接卡片会自动避开刘海与 Home 条，触控区域铺满整块屏幕。")
                }

                Section("连接") {
                    TextField("Mac 的 IP，例如 192.168.1.20", text: $model.hostInput)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("连接") {
                        model.connectToTypedHost()
                        dismiss()
                    }
                }

                Section("已发现的 Mac") {
                    if model.discovered.isEmpty {
                        Button(model.isDiscovering ? "正在搜索…" : "搜索局域网") {
                            model.startDiscovery()
                        }
                    } else {
                        ForEach(model.discovered) { service in
                            Button(service.name) {
                                model.connect(to: service)
                                dismiss()
                            }
                        }
                    }
                }

                Section {
                    Button("断开连接", role: .destructive) {
                        model.disconnect()
                        dismiss()
                    }
                } footer: {
                    Text("亮屏已保持开启。建议在 设置 > 辅助功能 > 引导式访问 中开启，避免误触底部 Home 条和通知。")
                }

                Section {
                    NavigationLink {
                        AboutView()
                    } label: {
                        HStack {
                            Label("关于 口袋触控板", systemImage: "info.circle")
                            Spacer()
                            Text("v\(AppInfo.version)")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                                .monospacedDigit()
                        }
                    }
                } header: {
                    Text("关于")
                } footer: {
                    Text("检查更新、更新记录、作者、开源仓库、赞助支持与意见反馈。")
                }
            }
            .navigationTitle("触控板")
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
