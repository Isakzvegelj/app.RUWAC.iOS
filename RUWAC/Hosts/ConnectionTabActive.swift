import SwiftUI

private struct ConnectionTabActiveKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var connectionTabActive: Bool {
        get { self[ConnectionTabActiveKey.self] }
        set { self[ConnectionTabActiveKey.self] = newValue }
    }
}
