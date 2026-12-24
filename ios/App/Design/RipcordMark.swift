import SwiftUI

/// Ripcord's mark is the app icon: a twisted-rope cord falling from the top edge into a pull handle, drawn as three
/// filled layers on a 1024 square. The geometry is the path data of `ios/Tools/logo/app-icon.svg`, verbatim and in
/// document order; `scripts/logo.test.mjs` checks that they match, and `Tools/make-icon.swift` renders the same file
/// to the icon's PNGs. Change the SVG, not these strings.
struct RipcordMark: Shape {
    /// One filled layer of the mark, all with the even-odd rule.
    enum Layer: CaseIterable {
        /// The handle, the cord's body and the ferrule.
        case body
        /// The grooves between the rope's strands.
        case grooves
        /// The light along each strand.
        case highlights

        var pathData: String {
            switch self {
            case .body: return Self.bodyData
            case .grooves: return Self.groovesData
            case .highlights: return Self.highlightsData
            }
        }

        /// The layer's colour on the plate, as the icon fills it.
        var tone: Color {
            switch self {
            case .body: return Palette.signature
            case .grooves: return Palette.ropeGroove
            case .highlights: return Palette.ropeHighlight
            }
        }

        private static let bodyData = "M450,0L450,385L430,385C417.85,385 408,394.85 408,407L408,465L369,465C232.59,465 122,575.59 122,712C122,848.41 232.59,959 369,959L655,959C791.41,959 902,848.41 902,712C902,575.59 791.41,465 655,465L616,465L616,407C616,394.85 606.15,385 594,385L574,385L574,0ZM369,611L655,611C710.78,611 756,656.22 756,712C756,767.78 710.78,813 655,813L369,813C313.22,813 268,767.78 268,712C268,656.22 313.22,611 369,611Z"
        private static let groovesData = "M468.68,0C462.45,9.71 456.23,21.19 450,35.2L450,44.2C458.27,25.6 466.54,11.46 474.8,0ZM530.61,0C503.74,27.45 476.87,40.74 450,101.2L450,110.2C479.63,43.52 509.27,34.21 538.91,0ZM573.91,0C532.61,92.77 491.3,74.27 450,167.2L450,176.2C491.33,83.2 532.67,101.8 574,8.8L574,0ZM574,65.8C532.67,158.8 491.33,140.2 450,233.2L450,242.2C491.33,149.2 532.67,167.8 574,74.8ZM574,131.8C532.67,224.8 491.33,206.2 450,299.2L450,308.2C491.33,215.2 532.67,233.8 574,140.8ZM574,197.8C532.67,290.8 491.33,272.2 450,365.2L450,374.2C491.33,281.2 532.67,299.8 574,206.8ZM574,263.8C541.42,337.1 508.85,341.07 476.27,385L483.38,385C513.59,349.13 543.8,340.76 574,272.8ZM574,329.8C562.87,354.84 551.75,371.78 540.62,385L547.73,385C556.49,373.19 565.24,358.5 574,338.8Z"
        private static let highlightsData = "M484.12,0C475.84,11.15 467.57,25.37 459.3,44.44C472.82,24.9 486.35,12.69 499.87,0ZM543,14.49C515.1,37.02 487.2,46.12 459.3,110.44C487.2,70.12 515.1,61.02 543,14.49ZM543,80.49C515.1,103.02 487.2,112.12 459.3,176.44C487.2,136.12 515.1,127.02 543,80.49ZM543,146.49C515.1,169.02 487.2,178.12 459.3,242.44C487.2,202.12 515.1,193.02 543,146.49ZM543,212.49C515.1,235.02 487.2,244.12 459.3,308.44C487.2,268.12 515.1,259.02 543,212.49ZM543,278.49C515.1,301.02 487.2,310.12 459.3,374.44C487.2,334.12 515.1,325.02 543,278.49ZM543,344.49C526.37,357.92 509.74,366.58 493.11,385L511.28,385C521.85,374.38 532.43,362.12 543,344.49Z"
    }

    var layer: Layer = .body

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 1024
        // The data is fixed and tested, so a failure here is a programming error.
        guard let path = try? SVGPathData.path(layer.pathData) else { return Path() }
        return path
            .applying(CGAffineTransform(scaleX: scale, y: scale))
            .offsetBy(dx: rect.midX - 512 * scale, dy: rect.midY - 512 * scale)
    }
}

/// SVG path data in absolute `M`, `L`, `C` and `Z` commands, the only ones the logo's pipeline writes. Anything else
/// is an error, as it is in `Tools/make-icon.swift`.
enum SVGPathData {
    struct Failure: Error, Equatable { let reason: String }

    static func path(_ data: String) throws -> Path {
        var tokens: [String] = []
        var number = ""
        func flush() {
            if !number.isEmpty { tokens.append(number); number = "" }
        }
        for ch in data {
            if "MLCZ".contains(ch) {
                flush(); tokens.append(String(ch))
            } else if ch.isLetter {
                throw Failure(reason: "unsupported path command \(ch)")
            } else if ch == "," || ch.isWhitespace {
                flush()
            } else if ch == "-" {
                flush(); number = "-"
            } else {
                number.append(ch)
            }
        }
        flush()

        var path = Path()
        var i = 0
        func take(_ count: Int) throws -> [CGFloat] {
            guard i + count <= tokens.count else { throw Failure(reason: "path data ends inside a command") }
            let values = try tokens[i..<(i + count)].map { token -> CGFloat in
                guard let value = Double(token) else { throw Failure(reason: "bad number \(token)") }
                return CGFloat(value)
            }
            i += count
            return values
        }
        while i < tokens.count {
            let command = tokens[i]
            i += 1
            switch command {
            case "M": let v = try take(2); path.move(to: CGPoint(x: v[0], y: v[1]))
            case "L": let v = try take(2); path.addLine(to: CGPoint(x: v[0], y: v[1]))
            case "C":
                let v = try take(6)
                path.addCurve(
                    to: CGPoint(x: v[4], y: v[5]), control1: CGPoint(x: v[0], y: v[1]),
                    control2: CGPoint(x: v[2], y: v[3]))
            case "Z": path.closeSubpath()
            default: throw Failure(reason: "stray number \(command)")
            }
        }
        return path
    }
}

/// The mark on the plate, drawn exactly as the app icon draws it: the three layers in order on `Palette.plate`.
struct MarkPlate: View {
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme

    init(size: CGFloat) { self.size = size }

    var body: some View {
        ZStack {
            ForEach(RipcordMark.Layer.allCases, id: \.self) { layer in
                RipcordMark(layer: layer).fill(layer.tone, style: FillStyle(eoFill: true))
            }
        }
        .frame(width: size, height: size)
        .background(Palette.plate)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        // A hairline in dark mode, so the near-black plate does not vanish on the dark background.
        .overlay {
            if scheme == .dark {
                RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            }
        }
        .accessibilityHidden(true)
    }
}
