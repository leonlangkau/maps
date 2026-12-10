import Foundation

/// Lines for whoever is reading the console in a debug build, such as the
/// CI screenshot job. Unbuffered, so nothing is lost when the app is killed.
enum DebugLog {
    static func write(_ text: @autoclosure () -> String) {
        #if DEBUG
        FileHandle.standardError.write(Data((text() + "\n").utf8))
        #endif
    }
}
