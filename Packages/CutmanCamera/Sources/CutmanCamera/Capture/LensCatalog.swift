#if os(iOS)
    import AVFoundation

    /// The back cameras of this phone, with the AVFoundation objects behind
    /// `CameraCapabilities`. Read once: they do not change while the app runs.
    struct LensCatalog {
        struct Entry {
            let lens: LensCapability
            let device: AVCaptureDevice
            /// Zoom of the device itself (2 for the crop of a 1x).
            let deviceZoom: CGFloat
            /// Same order as `lens.formats`.
            let formats: [AVCaptureDevice.Format]
        }

        let entries: [Entry]
        let capabilities: CameraCapabilities

        init() {
            let types: [AVCaptureDevice.DeviceType] = [
                .builtInUltraWideCamera, .builtInWideAngleCamera, .builtInTelephotoCamera,
            ]
            let devices = AVCaptureDevice.DiscoverySession(
                deviceTypes: types, mediaType: .video, position: .back
            ).devices
            let zooms = Self.zooms(devices)
            var entries: [Entry] = []
            for device in devices {
                let zoom = zooms[device.uniqueID] ?? 1
                let name: String
                switch device.deviceType {
                case .builtInUltraWideCamera: name = "ultrawide"
                case .builtInTelephotoCamera: name = "tele"
                default: name = "wide"
                }
                let usable = device.formats.compactMap { format in Self.capability(format).map { (format, $0) } }
                    // Among the formats with a rate, the slowest one: the fast
                    // ones pay with a smaller readout.
                    .sorted { Self.topRate($0.1) < Self.topRate($1.1) }
                guard !usable.isEmpty else { continue }
                let logs = Self.formats(device, .log).map(\.capability)
                let hdr = Self.formats(device, .hdr).map(\.capability)
                entries.append(
                    Entry(
                        lens: LensCapability(
                            id: name, zoom: zoom, formats: usable.map(\.1), logFormats: logs, hdrFormats: hdr),
                        device: device, deviceZoom: 1, formats: usable.map(\.0)))
                // The ultra-wide declares one too (0.89x, seen on an iPhone 16
                // Pro Max): next to the 1x it is of no use to anybody.
                guard name != "ultrawide" else { continue }
                // Every other zoom at which the sensor still has all its pixels.
                let crops = Set(usable.flatMap { $0.0.secondaryNativeResolutionZoomFactors.map { Double($0) } })
                for crop in crops.sorted() where crop > 1 {
                    let sharp = usable.filter {
                        $0.0.secondaryNativeResolutionZoomFactors.contains { abs(Double($0) - crop) < 0.01 }
                    }
                    entries.append(
                        Entry(
                            lens: LensCapability(
                                id: "\(name)@\(crop)", zoom: zoom * crop, formats: sharp.map(\.1), logFormats: logs,
                                hdrFormats: hdr),
                            device: device, deviceZoom: crop, formats: sharp.map(\.0)))
                }
            }
            self.entries = entries
            capabilities = CameraCapabilities(lenses: entries.map(\.lens), codecs: Encoders.families())
        }

        func entry(_ id: String) -> Entry? { entries.first { $0.lens.id == id } }

        /// 0.5 / 1 / 5: from the virtual camera that joins them, where iOS
        /// says at which zoom it changes lens.
        private static func zooms(_ devices: [AVCaptureDevice]) -> [String: Double] {
            let virtual = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera], mediaType: .video,
                position: .back
            ).devices.max { $0.constituentDevices.count < $1.constituentDevices.count }
            var result: [String: Double] = [:]
            if let virtual {
                let factors = [1.0] + virtual.virtualDeviceSwitchOverVideoZoomFactors.map(\.doubleValue)
                let joined = Array(zip(virtual.constituentDevices, factors))
                let one = joined.first { $0.0.deviceType == .builtInWideAngleCamera }?.1 ?? 1
                for (device, factor) in joined { result[device.uniqueID] = factor / one }
            }
            for device in devices where result[device.uniqueID] == nil {
                switch device.deviceType {
                case .builtInUltraWideCamera: result[device.uniqueID] = 0.5
                case .builtInTelephotoCamera: result[device.uniqueID] = 2
                default: result[device.uniqueID] = 1
                }
            }
            return result
        }

        private static func topRate(_ format: FormatCapability) -> Double {
            format.frameRates.map(\.upperBound).max() ?? 0
        }

        /// The format to record with in the 10 bit colours; `nil` = this lens
        /// has none.
        /// - Parameter isProRes: it takes all the colour of a 4:2:2, HEVC half.
        ///   In Log there is only the first.
        static func format(
            _ entry: Entry, _ colour: VideoColour, _ resolution: VideoResolution, fps: Int, isProRes: Bool
        ) -> (av: AVCaptureDevice.Format, capability: FormatCapability)? {
            let usable = formats(entry.device, colour).filter {
                $0.capability.resolution == resolution && $0.capability.supports(fps: fps)
            }
            guard colour == .hdr else { return usable.first }
            let wanted =
                isProRes
                ? kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            return usable.first { CMFormatDescriptionGetMediaSubType($0.av.formatDescription) == wanted } ?? usable.first
        }

        private static func formats(_ device: AVCaptureDevice, _ colour: VideoColour)
            -> [(av: AVCaptureDevice.Format, capability: FormatCapability)]
        {
            device.formats.compactMap { format in capability(format, colour).map { (format, $0) } }
                .sorted { topRate($0.capability) < topRate($1.capability) }
        }

        /// `nil` for what the app does not record in these colours.
        private static func capability(_ format: AVCaptureDevice.Format, _ colour: VideoColour = .rec709)
            -> FormatCapability?
        {
            let description = format.formatDescription
            let pixels = CMFormatDescriptionGetMediaSubType(description)
            let isRight =
                switch colour {
                case .rec709: pixels == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                case .hdr: CameraCurve.isTenBit(pixels)
                // They are 4:2:2; the output is asked for what it needs.
                case .log: true
                }
            guard isRight, format.supportedColorSpaces.contains(colour.space) else { return nil }
            let size = CMVideoFormatDescriptionGetDimensions(description)
            guard
                let resolution = VideoResolution.allCases.first(where: {
                    $0.width == Int(size.width) && $0.height == Int(size.height)
                })
            else { return nil }
            var modes: [StabilizationMode] = [.off]
            for mode in StabilizationMode.allCases where mode != .off {
                if format.isVideoStabilizationModeSupported(mode.av) { modes.append(mode) }
            }
            return FormatCapability(
                resolution: resolution,
                frameRates: format.videoSupportedFrameRateRanges.map { $0.minFrameRate...$0.maxFrameRate },
                iso: format.minISO...format.maxISO,
                exposure: format.minExposureDuration.seconds...format.maxExposureDuration.seconds,
                stabilization: modes)
        }
    }

    extension VideoColour {
        var space: AVCaptureColorSpace {
            switch self {
            case .rec709: .sRGB
            case .hdr: .HLG_BT2020
            case .log: .appleLog
            }
        }
    }

    extension StabilizationMode {
        var av: AVCaptureVideoStabilizationMode {
            switch self {
            case .off: .off
            case .standard: .standard
            case .cinematic: .cinematic
            case .cinematicExtended: .cinematicExtended
            }
        }

        init(_ mode: AVCaptureVideoStabilizationMode) {
            switch mode {
            case .standard: self = .standard
            case .cinematic: self = .cinematic
            case .cinematicExtended: self = .cinematicExtended
            default: self = .off
            }
        }
    }
#endif
