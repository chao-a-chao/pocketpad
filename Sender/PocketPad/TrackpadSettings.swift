import Foundation
import Combine

/// User-facing trackpad behaviour, mirroring macOS System Settings > Trackpad.
/// Every change is persisted in UserDefaults immediately and picked up live by
/// TouchSurfaceView (which reads the properties on each touch event).
final class TrackpadSettings: ObservableObject {
    enum SecondaryClick: Int, CaseIterable, Identifiable {
        case twoFinger = 0
        case bottomRight = 1
        case off = 2

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .twoFinger: return "双指轻点"
            case .bottomRight: return "右下角点按"
            case .off: return "关闭"
            }
        }
    }

    private let defaults = UserDefaults.standard
    private var isApplyingRemote = false

    // MARK: - 光标与点按

    @Published var tapToClick: Bool {
        didSet { defaults.set(tapToClick, forKey: "tp.tapToClick") }
    }

    @Published var secondaryClickRaw: Int {
        didSet { defaults.set(secondaryClickRaw, forKey: "tp.secondaryClick") }
    }

    var secondaryClick: SecondaryClick {
        SecondaryClick(rawValue: secondaryClickRaw) ?? .twoFinger
    }

    /// Multiplier applied to one-finger pointer deltas (0.4x – 2.4x).
    @Published var pointerSpeed: Double {
        didSet { defaults.set(pointerSpeed, forKey: "tp.pointerSpeed") }
    }

    // MARK: - 滚动与缩放

    /// Mirrored to the Mac receiver through a config packet (key 1).
    @Published var naturalScroll: Bool {
        didSet {
            defaults.set(naturalScroll, forKey: "tp.naturalScroll")
            if oldValue != naturalScroll && !isApplyingRemote { onConfigChange?(1, naturalScroll) }
        }
    }

    /// Mirrored to the Mac receiver through a config packet (key 2).
    @Published var momentum: Bool {
        didSet {
            defaults.set(momentum, forKey: "tp.momentum")
            if oldValue != momentum && !isApplyingRemote { onConfigChange?(2, momentum) }
        }
    }

    /// Applies a setting pushed by the Mac (type 10 "state" packet) without echoing it back.
    func applyRemote(key: Int, value: Bool) {
        isApplyingRemote = true
        defer { isApplyingRemote = false }
        switch key {
        case 1: if naturalScroll != value { naturalScroll = value }
        case 2: if momentum != value { momentum = value }
        default: break
        }
    }

    @Published var zoomEnabled: Bool {
        didSet { defaults.set(zoomEnabled, forKey: "tp.zoomEnabled") }
    }

    @Published var rotateEnabled: Bool {
        didSet { defaults.set(rotateEnabled, forKey: "tp.rotateEnabled") }
    }

    @Published var smartZoomEnabled: Bool {
        didSet { defaults.set(smartZoomEnabled, forKey: "tp.smartZoomEnabled") }
    }

    @Published var pageSwipeEnabled: Bool {
        didSet { defaults.set(pageSwipeEnabled, forKey: "tp.pageSwipeEnabled") }
    }

    // MARK: - 更多手势

    /// 0 off, 3 or 4 fingers swiping up.
    @Published var missionControlFingers: Int {
        didSet { defaults.set(missionControlFingers, forKey: "tp.missionControl") }
    }

    /// 0 off, 3 or 4 fingers swiping down.
    @Published var appExposeFingers: Int {
        didSet { defaults.set(appExposeFingers, forKey: "tp.appExpose") }
    }

    /// 0 off, 3 or 4 fingers swiping left / right -> previous / next desktop.
    @Published var spaceSwipeFingers: Int {
        didSet { defaults.set(spaceSwipeFingers, forKey: "tp.spaceSwipe") }
    }

    /// 0 off, 3 or 4 fingers swiping left / right -> next / previous recently used app (Cmd-Tab / Cmd-Shift-Tab).
    @Published var appSwipeFingers: Int {
        didSet { defaults.set(appSwipeFingers, forKey: "tp.appSwipe") }
    }

    /// Four-finger pinch.
    @Published var launchpadEnabled: Bool {
        didSet { defaults.set(launchpadEnabled, forKey: "tp.launchpad") }
    }

    /// Four-finger spread.
    @Published var showDesktopEnabled: Bool {
        didSet { defaults.set(showDesktopEnabled, forKey: "tp.showDesktop") }
    }

    /// Three-finger tap.
    @Published var lookUpEnabled: Bool {
        didSet { defaults.set(lookUpEnabled, forKey: "tp.lookUp") }
    }

    // MARK: - 屏幕

    /// 0 auto rotate, 1 portrait only, 2 landscape only (landscape operating mode).
    @Published var orientationMode: Int {
        didSet {
            defaults.set(orientationMode, forKey: "tp.orientationMode")
            if oldValue != orientationMode { onOrientationChange?(orientationMode) }
        }
    }

    /// Called when a receiver-side setting changes: (config key, value).
    var onConfigChange: ((Int, Bool) -> Void)?

    /// Called when 屏幕方向 changes: (orientation mode).
    var onOrientationChange: ((Int) -> Void)?

    init() {
        tapToClick = defaults.object(forKey: "tp.tapToClick") as? Bool ?? true
        secondaryClickRaw = defaults.object(forKey: "tp.secondaryClick") as? Int ?? SecondaryClick.twoFinger.rawValue
        pointerSpeed = defaults.object(forKey: "tp.pointerSpeed") as? Double ?? 1.0
        naturalScroll = defaults.object(forKey: "tp.naturalScroll") as? Bool ?? true
        momentum = defaults.object(forKey: "tp.momentum") as? Bool ?? true
        zoomEnabled = defaults.object(forKey: "tp.zoomEnabled") as? Bool ?? true
        rotateEnabled = defaults.object(forKey: "tp.rotateEnabled") as? Bool ?? true
        smartZoomEnabled = defaults.object(forKey: "tp.smartZoomEnabled") as? Bool ?? true
        pageSwipeEnabled = defaults.object(forKey: "tp.pageSwipeEnabled") as? Bool ?? true
        missionControlFingers = defaults.object(forKey: "tp.missionControl") as? Int ?? 3
        appExposeFingers = defaults.object(forKey: "tp.appExpose") as? Int ?? 3
        let storedSpaceSwipe = defaults.object(forKey: "tp.spaceSwipe") as? Int ?? 3
        if let storedAppSwipe = defaults.object(forKey: "tp.appSwipe") as? Int {
            spaceSwipeFingers = storedSpaceSwipe
            appSwipeFingers = storedAppSwipe
        } else if let legacyTabSwipe = defaults.object(forKey: "tp.tabSwipe") as? Int {
            // v1.0.10 / v1.0.11 stored the horizontal swipe binding under tp.tabSwipe.
            spaceSwipeFingers = storedSpaceSwipe
            appSwipeFingers = legacyTabSwipe
            defaults.set(legacyTabSwipe, forKey: "tp.appSwipe")
        } else {
            // One-time migration: before app swiping existed, four-finger horizontal
            // swipes were bound to switching desktops. Now four fingers switch apps
            // and three fingers keep switching desktops.
            if storedSpaceSwipe == 4 {
                spaceSwipeFingers = 3
                defaults.set(3, forKey: "tp.spaceSwipe")
            } else {
                spaceSwipeFingers = storedSpaceSwipe
            }
            appSwipeFingers = 4
            defaults.set(4, forKey: "tp.appSwipe")
        }
        launchpadEnabled = defaults.object(forKey: "tp.launchpad") as? Bool ?? true
        showDesktopEnabled = defaults.object(forKey: "tp.showDesktop") as? Bool ?? true
        lookUpEnabled = defaults.object(forKey: "tp.lookUp") as? Bool ?? true
        orientationMode = defaults.object(forKey: "tp.orientationMode") as? Int ?? 0
    }
}
