import Foundation
@testable import MacIDEA

struct TestLogDirectoryProvider: LogDirectoryProviding {
    let defaultLogDirectory = URL(fileURLWithPath: "/test/default-logs", isDirectory: true)
}

extension AppSettings {
    convenience init(store: any KeyValueStore) {
        self.init(
            store: store,
            logDirectoryProvider: TestLogDirectoryProvider()
        )
    }
}
