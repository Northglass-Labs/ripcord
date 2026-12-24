import RipcordCore
import RipcordKit
import RipcordSample
import SwiftUI
import Testing

@testable import Ripcord

@Suite struct DesignTests {
    @Test func every_final_state_has_its_own_symbol_and_word() {
        let finals: [CardState] = [.approved, .denied, .expired, .withdrawn, .answeredElsewhere, .notice, .blocked]
        let meanings = finals.compactMap(Meaning.outcome)
        #expect(meanings.count == finals.count)
        #expect(Set(meanings.map(\.symbol)).count == finals.count)
        #expect(Set(meanings.map(\.word)).count == finals.count)
        #expect(Meaning.outcome(.pending) == nil)
        #expect(Meaning.outcome(.answering) == .sending)
    }

    @Test func sample_meaning_is_quiet_and_distinct() {
        #expect(Meaning.sample.word == "Sample")
        #expect(Meaning.sample.symbol == "rectangle.dashed")
        #expect(Meaning.allCases.filter { $0.symbol == Meaning.sample.symbol } == [.sample])
    }

    /// The sample view cannot import `RipcordKit` (ADR-009), so its own text is checked here against the display rule.
    @Test func sample_text_has_no_hidden_characters() {
        let sample = SampleRequest.deploy
        #expect(VisibleText.line(sample.title) == sample.title)
        #expect(VisibleText.body(sample.body) == sample.body)
        for field in sample.fields {
            #expect(VisibleText.line(field.key) == field.key)
            #expect(VisibleText.line(field.value) == field.value)
        }
    }

    @Test func severities_map_to_meanings() {
        #expect(Meaning.severity(.critical) == .critical)
        #expect(Meaning.severity(.warning) == .warning)
        #expect(Meaning.severity(.info) == .info)
        #expect(Meaning.critical.symbol == "exclamationmark.octagon.fill")
        #expect(Meaning.answeredElsewhere.word == "Answered elsewhere")
    }

    @Test func countdown_long_form() {
        #expect(Countdown.text(remaining: -1) == "Expired")
        #expect(Countdown.text(remaining: 0) == "0:00 left")
        #expect(Countdown.text(remaining: 272) == "4:32 left")
        #expect(Countdown.text(remaining: 3_723) == "1:02:03 left")
        #expect(Countdown.text(remaining: 183_600) == "2 d 3 h left")
        #expect(Countdown.text(remaining: Int64.max) == "More than 99 days left")
    }

    @Test func countdown_short_form_and_urgency() {
        #expect(Countdown.short(remaining: 272) == "4:32")
        #expect(Countdown.short(remaining: 3_723) == "1:02")
        #expect(Countdown.short(remaining: 183_600) == "2 d")
        #expect(Countdown.short(remaining: Int64.max) == "99+ d")
        #expect(Countdown.short(remaining: -5) == "Expired")
        #expect(Countdown.isUrgent(remaining: 59))
        #expect(!Countdown.isUrgent(remaining: 60))
        #expect(!Countdown.isUrgent(remaining: -1))
    }

    /// The in-app mark is the app icon: render `MarkPlate` at 1024 and compare it with `AppIcon.png` inside the square
    /// inset 128 px from each edge (the plate's rounded corners are outside it). At most 1 % of pixels may differ by
    /// more than 16 in any channel.
    @MainActor @Test func mark_plate_matches_the_app_icon() throws {
        let icon = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("App/Assets.xcassets/AppIcon.appiconset/AppIcon.png")
        let reference = try #require(UIImage(contentsOfFile: icon.path)?.cgImage)
        let renderer = ImageRenderer(content: MarkPlate(size: 1024).environment(\.colorScheme, .light))
        renderer.scale = 1
        let rendered = try #require(renderer.uiImage?.cgImage)
        #expect(reference.width == 1024 && reference.height == 1024)
        #expect(rendered.width == 1024 && rendered.height == 1024)

        func pixels(_ image: CGImage) -> [UInt8] {
            var data = [UInt8](repeating: 0, count: 1024 * 1024 * 4)
            let context = CGContext(
                data: &data, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 1024 * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
            return data
        }
        let a = pixels(reference), b = pixels(rendered)
        var differing = 0, total = 0
        for y in 128..<(1024 - 128) {
            for x in 128..<(1024 - 128) {
                total += 1
                let i = (y * 1024 + x) * 4
                if (0..<3).contains(where: { abs(Int(a[i + $0]) - Int(b[i + $0])) > 16 }) { differing += 1 }
            }
        }
        #expect(Double(differing) / Double(total) <= 0.01, "\(differing) of \(total) pixels differ")
    }

    @Test func svg_path_data_accepts_only_absolute_m_l_c_z() throws {
        _ = try SVGPathData.path("M0,0L10,0C10,5 5,10 0,10Z")
        #expect(throws: SVGPathData.Failure.self) { try SVGPathData.path("M0,0H10Z") }
        #expect(throws: SVGPathData.Failure.self) { try SVGPathData.path("M0,0l10,0Z") }
        #expect(throws: SVGPathData.Failure.self) { try SVGPathData.path("M0,0L10Z") }
    }
}
