import CoreGraphics
import Foundation
import ImageIO

/// Parsed optical EXIF metadata with accurate `DigitalZoomRatio` and sensor crop-factor resolution.
///
/// Correctly handles both:
/// - Apps that already bake digital zoom into `FocalLenIn35mmFilm` (e.g. Apple Camera)
/// - Apps that keep the base sensor equivalent in `FocalLenIn35mmFilm` and store the crop in
///   `DigitalZoomRatio` (e.g. Adobe Project Indigo 2x `48mm` DNGs where `FocalLenIn35mmFilm = 24`
///   and `DigitalZoomRatio = 2`).
public struct OpticalEXIFMetadata: Sendable, Equatable {
    /// Sensor rows run across upright columns after EXIF rotations of 90 or 270 degrees.
    public private(set) var swapsSensorAxes = false
    public let cameraMake: String
    public let cameraModel: String
    public let lensModel: String
    /// Image pixel width from EXIF / image properties, when available.
    public let pixelWidth: Int?
    /// Image pixel height from EXIF / image properties, when available.
    public let pixelHeight: Int?
    /// Physical optical lens focal length in mm (from EXIF `FocalLength`, never scaled by digital zoom).
    public let physicalFocalLengthMM: Float
    /// Raw EXIF `FocalLenIn35mmFilm` value if present.
    public let rawFocalLength35mmEquiv: Float?
    /// Raw EXIF `DigitalZoomRatio` (> 1.0 when digitally zoomed / sensor-cropped).
    public let digitalZoomRatio: Float
    /// Effective 35mm-equivalent focal length matching the actual image field of view (used by Depth Pro 2 & CoC scaling).
    public let effectiveFocalLength35mmEquiv: Float
    /// Physical lens working f-number (from EXIF `FNumber`).
    public let fNumber: Float
    /// Effective sensor crop factor relative to 35mm full-frame (`effectiveFocalLength35mmEquiv / physicalFocalLengthMM`).
    /// Includes any sensor/digital crop so `f_real * cropFactor == effectiveFocalLength35mmEquiv`.
    public let effectiveSensorCropFactor: Float
    /// True when EXIF explicitly contained a physical `FocalLength`.
    public let hasExplicitFocalLength: Bool
    /// True when EXIF explicitly contained a working `FNumber`.
    public let hasExplicitFNumber: Bool
    /// True when sensor crop / 35mm-equivalent focal length came from explicit EXIF (`FocalLenIn35mmFilm`
    /// or `FocalPlaneXResolution` + pixel dimensions) rather than a fallback guess.
    public let hasExactSensorCrop: Bool
    /// True when all optical EXIF inputs (focal length, F-number, and exact sensor crop) are present.
    public var hasCompleteOpticalEXIF: Bool {
        hasExplicitFocalLength && hasExplicitFNumber && hasExactSensorCrop
    }
    /// 35mm-equivalent f-number of the source photo (`fNumber * effectiveSensorCropFactor`).
    public var equivalent35mmFNumber: Float {
        fNumber * effectiveSensorCropFactor
    }

    public init(
        cameraModel: String,
        lensModel: String,
        physicalFocalLengthMM: Float,
        rawFocalLength35mmEquiv: Float?,
        digitalZoomRatio: Float,
        effectiveFocalLength35mmEquiv: Float,
        fNumber: Float,
        effectiveSensorCropFactor: Float,
        hasExplicitFocalLength: Bool = false,
        hasExplicitFNumber: Bool = false,
        hasExactSensorCrop: Bool = false,
        cameraMake: String = "",
        pixelWidth: Int? = nil,
        pixelHeight: Int? = nil
    ) {
        self.cameraMake = cameraMake
        self.cameraModel = cameraModel
        self.lensModel = lensModel
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.physicalFocalLengthMM = physicalFocalLengthMM
        self.rawFocalLength35mmEquiv = rawFocalLength35mmEquiv
        self.digitalZoomRatio = digitalZoomRatio
        self.effectiveFocalLength35mmEquiv = effectiveFocalLength35mmEquiv
        self.fNumber = fNumber
        self.effectiveSensorCropFactor = effectiveSensorCropFactor
        self.hasExplicitFocalLength = hasExplicitFocalLength
        self.hasExplicitFNumber = hasExplicitFNumber
        self.hasExactSensorCrop = hasExactSensorCrop
    }

    /// Unified source blur coefficient in `px * m` (pixels per diopter of defocus):
    ///   blurPxPerDiopter = (P_diag / (2 * 43.2666 * 1000)) * (f_mm * f35_eff / fNumber)
    /// Automatically accounts for sensor crops (28mm / 35mm / 48mm), remosaic 12MP, and output resampling.
    public func blurPxPerDiopter(outputWidth: Int? = nil, outputHeight: Int? = nil) -> Float {
        let w = Float(outputWidth ?? pixelWidth ?? 4032)
        let h = Float(outputHeight ?? pixelHeight ?? 3024)
        let pDiag = hypot(max(w, 1.0), max(h, 1.0))
        let n = max(fNumber, 0.5)
        return (pDiag / (2.0 * 43.2666 * 1000.0)) * (physicalFocalLengthMM * effectiveFocalLength35mmEquiv / n)
    }

    /// Physical source blur radius in output pixels at `depthMeters` when focused at `focusDistanceMeters`.
    public func sourceBlurRadiusPx(
        depthMeters: Float,
        focusDistanceMeters: Float,
        outputWidth: Int? = nil,
        outputHeight: Int? = nil
    ) -> Float {
        let d = max(depthMeters, 0.05)
        let df = max(focusDistanceMeters, 0.05)
        return blurPxPerDiopter(outputWidth: outputWidth, outputHeight: outputHeight) * abs((1.0 / d) - (1.0 / df))
    }

    /// Canonical physical camera-module identifier.
    /// On iPhone, 24mm / 28mm / 35mm / 48mm (2x remosaic) all report the same physical `lensModel`
    /// (e.g. `iPhone 17 Pro back triple camera 6.765mm f/1.78`) and therefore share one `sourceModuleKey`.
    public func sourceModuleKey() -> String {
        let normLens = lensModel
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        if !normLens.isEmpty {
            return normLens
        }
        let normCam = cameraModel
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        return "\(normCam)|f\(String(format: "%.2f", physicalFocalLengthMM))mm|F\(String(format: "%.2f", fNumber))"
    }

    /// Parses optical EXIF / DNG metadata from an image URL (`DNG`, `HEIC`, `JPEG`, `TIFF`, etc.).
    public static func extract(from url: URL) -> OpticalEXIFMetadata {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else {
            return OpticalEXIFMetadata(
                cameraModel: "Unknown Camera",
                lensModel: "",
                physicalFocalLengthMM: 6.765,
                rawFocalLength35mmEquiv: nil,
                digitalZoomRatio: 1.0,
                effectiveFocalLength35mmEquiv: 24.0,
                fNumber: 1.78,
                effectiveSensorCropFactor: 24.0 / 6.765
            )
        }
        return extract(fromImageProperties: props)
    }

    /// Parses optical metadata from a `CGImageSourceCopyPropertiesAtIndex` dictionary.
    public static func extract(fromImageProperties props: [CFString: Any]) -> OpticalEXIFMetadata {
        var make = ""
        var model = ""
        var lensModel = ""
        var focalMM: Float = 6.765
        var hasExplicitFocal = false
        var rawFocal35: Float?
        var digitalZoom: Float = 1.0
        var fNum: Float = 1.78
        var hasExplicitFNum = false
        var dngProfileName = ""
        var fpXRes: Float?
        var fpYRes: Float?
        var fpUnit: Int = 2 // EXIF default: 2 = inches
        var pixelW: Float? = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.floatValue
        var pixelH: Float? = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.floatValue

        if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            make = (tiff[kCGImagePropertyTIFFMake] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
            model = (tiff[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        }
        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            if let lm = exif[kCGImagePropertyExifLensModel] as? String {
                lensModel = lm.trimmingCharacters(in: .whitespaces)
            }
            if let f = (exif[kCGImagePropertyExifFocalLength] as? NSNumber)?.floatValue, f > 0.5 {
                focalMM = f
                hasExplicitFocal = true
            }
            if let f35 = (exif[kCGImagePropertyExifFocalLenIn35mmFilm] as? NSNumber)?.floatValue, f35 > 5.0 {
                rawFocal35 = f35
            }
            if let dz = (exif[kCGImagePropertyExifDigitalZoomRatio] as? NSNumber)?.floatValue, dz > 1.001 {
                digitalZoom = dz
            }
            if let fn = (exif[kCGImagePropertyExifFNumber] as? NSNumber)?.floatValue, fn > 0.5 {
                fNum = fn
                hasExplicitFNum = true
            }
            if let fx = (exif[kCGImagePropertyExifFocalPlaneXResolution] as? NSNumber)?.floatValue, fx > 1.0 {
                fpXRes = fx
            }
            if let fy = (exif[kCGImagePropertyExifFocalPlaneYResolution] as? NSNumber)?.floatValue, fy > 1.0 {
                fpYRes = fy
            }
            if let unit = (exif[kCGImagePropertyExifFocalPlaneResolutionUnit] as? NSNumber)?.intValue {
                fpUnit = unit
            }
            if let px = (exif[kCGImagePropertyExifPixelXDimension] as? NSNumber)?.floatValue, px > 100 {
                pixelW = px
            }
            if let py = (exif[kCGImagePropertyExifPixelYDimension] as? NSNumber)?.floatValue, py > 100 {
                pixelH = py
            }
        }
        if let dng = props[kCGImagePropertyDNGDictionary] as? [CFString: Any] {
            let p1 = (dng["ProfileName" as CFString] as? String) ?? ""
            let p2 = (dng["AsShotProfileName" as CFString] as? String) ?? ""
            dngProfileName = "\(p1) \(p2)"
        }

        let cameraModel: String
        if model.isEmpty {
            cameraModel = make.isEmpty ? "Unknown Camera" : make
        } else if make.isEmpty || model.localizedCaseInsensitiveContains(make) {
            cameraModel = model
        } else {
            cameraModel = "\(make) \(model)"
        }

        let isSmartphone =
            cameraModel.localizedCaseInsensitiveContains("iPhone") ||
            cameraModel.localizedCaseInsensitiveContains("Pixel") ||
            cameraModel.localizedCaseInsensitiveContains("Galaxy") ||
            cameraModel.localizedCaseInsensitiveContains("Xiaomi") ||
            cameraModel.localizedCaseInsensitiveContains("Xperia") ||
            lensModel.localizedCaseInsensitiveContains("iPhone") ||
            focalMM < 10.0

        // Project Indigo ("Bonsai Embedded Color Profile") always stores unzoomed base equivalent
        // in FocalLenIn35mmFilm (e.g. 24) and stores the actual crop factor in DigitalZoomRatio (e.g. 2).
        let isProjectIndigo =
            dngProfileName.localizedCaseInsensitiveContains("Bonsai") ||
            dngProfileName.localizedCaseInsensitiveContains("Indigo")

        // Compute exact sensor crop factor from FocalPlaneResolution + pixel dimensions when available
        // (supports Canon / Nikon / Sony / Fuji bodies that omit FocalLenIn35mmFilm).
        let focalPlaneCropFactor: Float? = {
            guard let fx = fpXRes, let pw = pixelW, let ph = pixelH, pw > 100, ph > 100 else {
                return nil
            }
            let fy = fpYRes ?? fx
            let unitMM: Float
            switch fpUnit {
            case 2: unitMM = 25.4    // inches
            case 3: unitMM = 10.0    // centimeters
            case 4: unitMM = 1.0     // millimeters
            case 5: unitMM = 0.001   // micrometers
            default: return nil
            }
            let sensorWMM = (pw / fx) * unitMM
            let sensorHMM = (ph / fy) * unitMM
            let diagMM = hypot(sensorWMM, sensorHMM)
            guard diagMM >= 3.0 && diagMM <= 75.0 else { return nil }
            // Full-frame 35mm sensor diagonal = sqrt(36^2 + 24^2) = 43.2666 mm
            return 43.2666 / diagMM
        }()

        let effectiveFocal35: Float
        let hasExactCrop: Bool
        if let f35 = rawFocal35 {
            hasExactCrop = true
            if digitalZoom > 1.001 {
                let rawCrop = f35 / max(focalMM, 0.5)
                let unzoomedCandidateCrop = rawCrop / digitalZoom
                let minPlausibleNativeCrop: Float = isSmartphone ? 2.55 : 0.95
                if isProjectIndigo || unzoomedCandidateCrop < minPlausibleNativeCrop {
                    // FocalLenIn35mmFilm does NOT yet include DigitalZoomRatio -> apply it!
                    effectiveFocal35 = f35 * digitalZoom
                } else {
                    // FocalLenIn35mmFilm already reflects the zoomed field of view
                    effectiveFocal35 = f35
                }
            } else {
                effectiveFocal35 = f35
            }
        } else if let fpCrop = focalPlaneCropFactor, hasExplicitFocal {
            hasExactCrop = true
            effectiveFocal35 = focalMM * fpCrop * digitalZoom
        } else {
            hasExactCrop = false
            let base35 = (focalMM >= 16.0 && !isSmartphone) ? focalMM : (focalMM * 3.548)
            effectiveFocal35 = base35 * digitalZoom
        }

        let cropFactor = max(effectiveFocal35 / max(focalMM, 0.5), 0.55)

        var metadata = OpticalEXIFMetadata(
            cameraModel: cameraModel,
            lensModel: lensModel,
            physicalFocalLengthMM: focalMM,
            rawFocalLength35mmEquiv: rawFocal35,
            digitalZoomRatio: digitalZoom,
            effectiveFocalLength35mmEquiv: effectiveFocal35,
            fNumber: fNum,
            effectiveSensorCropFactor: cropFactor,
            hasExplicitFocalLength: hasExplicitFocal,
            hasExplicitFNumber: hasExplicitFNum,
            hasExactSensorCrop: hasExactCrop,
            cameraMake: make,
            pixelWidth: pixelW.map { Int($0.rounded()) },
            pixelHeight: pixelH.map { Int($0.rounded()) }
        )
        metadata.swapsSensorAxes = (5...8).contains((props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1)
        return metadata
    }
}
