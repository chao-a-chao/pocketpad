import SwiftUI

struct TouchSurfaceRepresentable: UIViewRepresentable {
    let client: UDPClient
    let haptics: Haptics
    let settings: TrackpadSettings

    func makeUIView(context: Context) -> TouchSurfaceView {
        let view = TouchSurfaceView()
        view.client = client
        view.haptics = haptics
        view.settings = settings
        return view
    }

    func updateUIView(_ uiView: TouchSurfaceView, context: Context) {
        uiView.client = client
        uiView.haptics = haptics
        uiView.settings = settings
    }
}
