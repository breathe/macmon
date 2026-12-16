import Foundation
import Kit

// Publishes the current time once a second, on the second. Has no state of its own.
nonisolated internal final class ClockReader: Reader<Date>, @unchecked Sendable {
    public override func setup() {
        self.alignToSecondBoundary = true
    }
    
    public override func read() {
        self.callback(Date())
    }
}
