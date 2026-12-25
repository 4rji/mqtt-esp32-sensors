import SwiftUI
import PresenceCore

@main
struct ESPresensePhoneApp: App {
    @StateObject private var session = PresenceSession()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            PhoneHomeView(session: session)
                .onChange(of: phase, initial: true) { _, value in
                    switch value {
                    case .active: session.activate()
                    case .background: session.suspend()
                    default: break // Permission prompts and sheets must not interrupt MQTT.
                    }
                }
        }
    }
}
