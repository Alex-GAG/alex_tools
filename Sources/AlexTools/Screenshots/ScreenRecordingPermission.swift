enum ScreenRecordingPermission {
    case unconfirmed
    case granted
    case captureDenied

    mutating func refresh(preflightGranted: Bool) {
        if !preflightGranted {
            self = .unconfirmed
        } else if self != .captureDenied {
            self = .granted
        }
    }

    mutating func recordCaptureDenied(preflightGranted: Bool) {
        self = preflightGranted ? .captureDenied : .unconfirmed
    }
}
