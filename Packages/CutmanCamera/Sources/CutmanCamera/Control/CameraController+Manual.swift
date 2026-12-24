import Foundation

/// The PRO panel.
extension CameraController {
    /// The format in use, as iOS declares it.
    var format: FormatCapability? {
        active.flatMap { capabilities.format(lens: $0.lensID, resolution: $0.resolution, fps: $0.fps) }
    }

    /// The sliders for the format in use; `nil` while the camera is closed.
    public var manualLimits: ManualLimits? {
        guard let active, let format else { return nil }
        return ManualLimits(settings: book.current, format: format, fps: active.fps)
    }

    /// The settings as the camera really uses them. What the operator chose
    /// stays in `book.current`, also when this lens cannot reach it.
    public var settingsInUse: CameraSettings? {
        guard let active, let format else { return nil }
        return book.current.fitted(to: format, fps: active.fps)
    }

    /// Whether a fixed value is not the one in use: a limit of the lens or of
    /// the rate, or the antiflicker.
    public func isLimited(_ control: ManualControl) -> Bool {
        guard let used = settingsInUse else { return false }
        switch control {
        case .iso: return used.iso != book.current.iso
        case .shutter: return used.shutter != book.current.shutter
        case .focus: return used.focus != book.current.focus
        case .whiteBalance: return used.whiteBalance != book.current.whiteBalance
        }
    }

    public func isFixed(_ control: ManualControl) -> Bool {
        switch control {
        case .iso: book.current.iso != .auto
        case .shutter: book.current.shutter != .auto
        case .focus: book.current.focus != .auto
        case .whiteBalance: book.current.whiteBalance != .auto
        }
    }

    /// What the button of a control says: «1600» as it is used, or «Auto».
    public func text(_ control: ManualControl) -> String {
        let used = settingsInUse ?? book.current
        switch control {
        case .iso: return CameraSettings.text(iso: used.iso)
        case .shutter: return CameraSettings.text(shutter: used.shutter)
        case .focus: return CameraSettings.text(focus: used.focus)
        case .whiteBalance: return CameraSettings.text(white: used.whiteBalance)
        }
    }

    /// «Fisso»: from the value the camera has now, so that nothing jumps.
    @discardableResult
    public func fix(_ control: ManualControl) async -> Bool {
        guard !isFixed(control) else { return true }
        // A sensor that is not ready is no refusal: not the one of before.
        refusal = nil
        guard let now = await driver.readout(), let limits = manualLimits else { return false }
        return await change {
            switch control {
            case .iso: $0.iso = .fixed(limits.iso.rounded(now.iso))
            case .shutter: $0.shutter = .fixed(limits.shutter.nearest(to: now.shutter))
            case .focus: $0.focus = .fixed(now.lensPosition.clamped(to: 0...1))
            case .whiteBalance:
                $0.whiteBalance = .fixed(
                    WhiteBalance(kelvin: limits.kelvin.rounded(now.white.kelvin), tint: limits.tint.rounded(now.white.tint)))
            }
        }
    }

    /// «Auto».
    @discardableResult
    public func release(_ control: ManualControl) async -> Bool {
        await change {
            switch control {
            case .iso: $0.iso = .auto
            case .shutter: $0.shutter = .auto
            case .focus: $0.focus = .auto
            case .whiteBalance: $0.whiteBalance = .auto
            }
        }
    }

    /// Reads the sensor five times a second into `live.readout`, while the
    /// panel is open. It rests while the camera is closed, and goes on when it
    /// opens again.
    public func watchValues(_ on: Bool) {
        wantsValues = on
        followValues()
    }

    func followValues() {
        let wanted = wantsValues && state != .off
        guard wanted != (watching != nil) else { return }
        watching?.cancel()
        watching = nil
        guard wanted else {
            live.readout = nil
            return
        }
        watching = Task { [weak self] in
            while !Task.isCancelled {
                guard let driver = self?.driver else { return }
                let now = await driver.readout()
                guard !Task.isCancelled, let self else { return }
                if self.live.readout != now { self.live.readout = now }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }
}
