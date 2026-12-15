import Foundation
import MenuBarControlCore

/// A lock file in the temporary directory, so tests never touch ~/Library/Application Support.
let testLock = MechanismLock.at(URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mbc-tests-\(getpid()).lock"))
