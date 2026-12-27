import Foundation

/// Switches for test copies. They do nothing in the app people use.
enum TestEnv {
    static subscript(_ k: String) -> String? {
        #if DEBUG
        ProcessInfo.processInfo.environment[k]
        #else
        nil
        #endif
    }
}
