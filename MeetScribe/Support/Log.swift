import os

/// Unified logging. Read live with:
///   log stream --predicate 'subsystem == "com.lifetrenz.meetscribe"' --level debug
enum Log {
    static let subsystem = "com.lifetrenz.meetscribe"
    static let app = Logger(subsystem: subsystem, category: "app")
    static let audio = Logger(subsystem: subsystem, category: "audio")
    static let store = Logger(subsystem: subsystem, category: "store")
}
