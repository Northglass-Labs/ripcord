// Renders one of the SVGs in Tools/logo/ to a PNG with Core Graphics: the optional `rect` background, then every
// filled `path` in document order, each with its own `fill` and `fill-rule`. Path data is absolute M, L, C and Z only;
// anything else is an error (the app's RipcordMark parser takes the same four). Apple frameworks only.
//
// Usage: swift Tools/make-icon.swift <svg> <output.png> [<size>]      (size defaults to 1024)
//
// An SVG with a background rect is written with no alpha channel (the App Store rejects an Any icon that has one); one
// without keeps its transparency (the Dark appearance). The PNG carries no metadata: ImageIO's eXIf chunk is removed.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("make-icon: \(message)\n".utf8))
    exit(1)
}

let arguments = CommandLine.arguments
guard arguments.count == 3 || arguments.count == 4 else {
    FileHandle.standardError.write(Data("usage: make-icon.swift <svg> <output.png> [<size>]\n".utf8))
    exit(2)
}
guard let source = try? String(contentsOfFile: arguments[1], encoding: .utf8) else { fail("cannot read \(arguments[1])") }
let size = arguments.count == 4 ? (Int(arguments[3]) ?? 0) : 1024
guard size > 0 else { fail("size must be a positive number") }

func attribute(_ name: String, in tag: String) -> String? {
    guard let match = tag.range(of: "\\s\(name)=\"([^\"]*)\"", options: .regularExpression) else { return nil }
    let text = String(tag[match])
    guard let open = text.firstIndex(of: "\""), let close = text.lastIndex(of: "\""), open < close else { return nil }
    return String(text[text.index(after: open)..<close])
}

func color(_ hex: String?) -> CGColor {
    guard let hex, hex.count == 7, hex.hasPrefix("#"), let value = UInt32(hex.dropFirst(), radix: 16) else {
        fail("fill must be #RRGGBB, not \(hex ?? "missing")")
    }
    // Explicitly sRGB: CGColor(red:green:blue:alpha:) is Generic RGB, which comes out lighter in an sRGB bitmap.
    return CGColor(
        colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
        components: [
            CGFloat((value >> 16) & 0xFF) / 255, CGFloat((value >> 8) & 0xFF) / 255, CGFloat(value & 0xFF) / 255, 1,
        ])!
}

/// Absolute M, L, C and Z only.
func cgPath(_ data: String) -> CGPath {
    let path = CGMutablePath()
    var tokens: [String] = []
    var number = ""
    func flush() { if !number.isEmpty { tokens.append(number); number = "" } }
    for ch in data {
        if "MLCZ".contains(ch) {
            flush(); tokens.append(String(ch))
        } else if ch.isLetter {
            fail("unsupported path command '\(ch)' (only absolute M, L, C and Z)")
        } else if ch == "," || ch == " " || ch == "\n" || ch == "\t" {
            flush()
        } else if ch == "-" {
            flush(); number = "-"
        } else {
            number.append(ch)
        }
    }
    flush()
    var i = 0
    func take(_ count: Int) -> [CGFloat] {
        guard i + count <= tokens.count else { fail("path data ends inside a command") }
        let values = tokens[i..<(i + count)].map { Double($0) }
        i += count
        guard values.allSatisfy({ $0 != nil }) else { fail("path data has a bad number") }
        return values.map { CGFloat($0!) }
    }
    while i < tokens.count {
        let command = tokens[i]; i += 1
        switch command {
        case "M": let v = take(2); path.move(to: CGPoint(x: v[0], y: v[1]))
        case "L": let v = take(2); path.addLine(to: CGPoint(x: v[0], y: v[1]))
        case "C":
            let v = take(6)
            path.addCurve(
                to: CGPoint(x: v[4], y: v[5]), control1: CGPoint(x: v[0], y: v[1]), control2: CGPoint(x: v[2], y: v[3]))
        case "Z": path.closeSubpath()
        default: fail("path data has a stray number '\(command)'")
        }
    }
    return path
}

// The elements, in document order.
enum Element { case rect(CGRect, CGColor), path(CGPath, CGColor, CGPathFillRule) }
var elements: [Element] = []
func matches(_ pattern: String, in text: String) -> [[String]] {
    let expression = try! NSRegularExpression(pattern: pattern)
    let whole = NSRange(text.startIndex..., in: text)
    return expression.matches(in: text, range: whole).map { match in
        (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
    }
}
let tags = matches("<(?:rect|path)\\b[^>]*>", in: source).map { $0[0] }
for tag in tags {
    if tag.hasPrefix("<rect") {
        if attribute("rx", in: tag) != nil || attribute("ry", in: tag) != nil { fail("a rect with rounded corners is not supported") }
        func number(_ name: String, _ fallback: Double) -> CGFloat { CGFloat(attribute(name, in: tag).flatMap { Double($0) } ?? fallback) }
        elements.append(.rect(CGRect(x: number("x", 0), y: number("y", 0), width: number("width", 0), height: number("height", 0)), color(attribute("fill", in: tag))))
    } else {
        guard let d = attribute("d", in: tag) else { fail("a path has no d attribute") }
        let rule = attribute("fill-rule", in: tag)
        guard rule == nil || rule == "evenodd" || rule == "nonzero" else { fail("unknown fill-rule \(rule!)") }
        elements.append(.path(cgPath(d), color(attribute("fill", in: tag)), rule == "evenodd" ? .evenOdd : .winding))
    }
}
guard elements.contains(where: { if case .path = $0 { return true } else { return false } }) else { fail("the SVG has no path") }

// The viewBox sets the scale (every asset is 1024 square, or the symbol's own box).
let box = (matches("viewBox=\"([^\"]*)\"", in: source).first?[1] ?? "")
    .split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }
guard box.count == 4, box[2] > 0 else { fail("the SVG needs a viewBox") }
let scale = CGFloat(size) / CGFloat(box[2])

let hasBackground = elements.contains { if case .rect = $0 { return true } else { return false } }
let space = CGColorSpace(name: CGColorSpace.sRGB)!
guard
    let context = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: (hasBackground ? CGImageAlphaInfo.noneSkipLast : CGImageAlphaInfo.premultipliedLast).rawValue)
else { fail("cannot make a bitmap") }
context.interpolationQuality = .high
context.setShouldAntialias(true)
// SVG's y axis points down.
context.translateBy(x: 0, y: CGFloat(size))
context.scaleBy(x: scale, y: -scale)
for element in elements {
    switch element {
    case .rect(let rect, let fill):
        context.setFillColor(fill)
        context.fill(rect)
    case .path(let path, let fill, let rule):
        context.setFillColor(fill)
        context.addPath(path)
        context.fillPath(using: rule)
    }
}

let encoded = NSMutableData()
guard let image = context.makeImage(),
    let destination = CGImageDestinationCreateWithData(encoded, UTType.png.identifier as CFString, 1, nil)
else { fail("cannot encode") }
CGImageDestinationAddImage(destination, image, nil)
guard CGImageDestinationFinalize(destination) else { fail("cannot encode") }

// Keep only the chunks the picture needs: drop the text, EXIF and time chunks ImageIO may add.
let bytes = [UInt8](encoded as Data)
var kept = Array(bytes[0..<8])
var at = 8
while at + 12 <= bytes.count {
    let length = Int(bytes[at]) << 24 | Int(bytes[at + 1]) << 16 | Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
    let type = String(decoding: bytes[(at + 4)..<(at + 8)], as: UTF8.self)
    if !["tEXt", "zTXt", "iTXt", "eXIf", "tIME"].contains(type) { kept += bytes[at..<(at + 12 + length)] }
    at += 12 + length
}
do { try Data(kept).write(to: URL(fileURLWithPath: arguments[2])) } catch { fail("cannot write \(arguments[2])") }
