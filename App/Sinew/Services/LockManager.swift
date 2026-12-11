import Foundation
import LocalAuthentication
import SwiftUI

/// Face ID, Touch ID or the phone passcode guards the app. It locks whenever the app leaves the screen.
@MainActor
final class LockManager: ObservableObject {
    @Published private(set) var isLocked = true
    @Published var lastError: String?
    @AppStorage("lockEnabled") var lockEnabled = true

    var biometryName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "your passcode"
        }
    }

    func lock() { if lockEnabled { isLocked = true } }

    func unlock() async {
        guard lockEnabled else { isLocked = false; return }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // No passcode on this phone: the record stays readable, and Settings explains why a passcode matters.
            isLocked = false
            return
        }
        do {
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock your family record")
            isLocked = !ok
            lastError = nil
        } catch {
            lastError = "Not unlocked. Try again."
        }
    }
}
