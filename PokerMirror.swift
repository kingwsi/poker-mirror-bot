import AppKit
import CoreGraphics
import ImageIO
import ScreenCaptureKit
import Vision

let mirrorID = "com.apple.ScreenContinuity"
let width = 670
let height = 1478

struct Failure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

struct Frame {
    let image: CGImage
    let pixels: [UInt8]

    init(_ source: CGImage) throws {
        let ratio = Double(source.height) / Double(source.width)
        guard (2.05...2.35).contains(ratio) else {
            throw Failure("镜像窗口比例异常（\(source.width)×\(source.height)）")
        }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let scaled: CGImage? = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            context.interpolationQuality = .high
            context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
            return context.makeImage()
        }
        guard let scaled else { throw Failure("无法缩放镜像画面") }
        image = scaled
        pixels = bytes
    }

    func rgb(_ x: Int, _ y: Int) -> (Int, Int, Int) {
        let offset = (y * width + x) * 4
        return (Int(pixels[offset]), Int(pixels[offset + 1]), Int(pixels[offset + 2]))
    }

    func paper(_ x: Int, _ y: Int) -> Bool {
        let (r, g, b) = rgb(x, y)
        return min(r, g, b) > 170 && max(r, g, b) - min(r, g, b) < 44
    }
}

struct OCRLine {
    let text: String
    let x: Double
    let y: Double
}

func recognize(_ image: CGImage, chinese: Bool = true, accurate: Bool = false) throws -> [OCRLine] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = accurate ? .accurate : .fast
    if chinese, !(try request.supportedRecognitionLanguages()).contains("zh-Hans") {
        request.recognitionLevel = .accurate
    }
    request.recognitionLanguages = chinese ? ["zh-Hans", "en-US"] : ["en-US"]
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: image).perform([request])
    return (request.results ?? []).compactMap { result in
        guard let candidate = result.topCandidates(1).first else { return nil }
        return OCRLine(text: candidate.string, x: result.boundingBox.midX,
                       y: 1 - result.boundingBox.midY)
    }
}

struct CardSlot {
    var showdown = false
    let rank: CGRect
    let suit: CGRect
    let paperX: Int
    let paperY: Int
}

struct Layout {
    let banner: Bool
    var boardY: Int { banner ? 616 : 654 }
    var handY: Int { banner ? 870 : 947 }
    var actionY: Int { banner ? 1277 : 1353 }
    var potY: Int { banner ? 577 : 615 }
    var stackY: Int { banner ? 1077 : 1153 }

    var board: [CardSlot] {
        [88, 189, 290, 391, 492].map { x in
            CardSlot(rank: CGRect(x: x + 2, y: boardY + 2, width: 51, height: 36),
                     suit: CGRect(x: x + 9, y: boardY + 39, width: 72, height: 65),
                     paperX: x + 72, paperY: boardY + 17)
        }
    }

    var player: [CardSlot] { hands(at: handY) }
    var opponent: [CardSlot] { hands(at: 317, small: true) }

    private func hands(at y: Int, small: Bool = false) -> [CardSlot] {
        if small {
            return [250, 332].map { x in
                CardSlot(showdown: true, rank: CGRect(x: x + 3, y: y + 10, width: 53, height: 39),
                         suit: CGRect(x: x + 1, y: y + 52, width: 77, height: 34),
                         paperX: x + 55, paperY: y + 30)
            }
        }
        return [201, 329].map { x in
            CardSlot(rank: CGRect(x: x + 5, y: y + 7, width: 77, height: x == 329 ? 56 : 61),
                     suit: CGRect(x: x + 12, y: y + 77, width: 113, height: 80),
                     paperX: x + 90, paperY: y + 36)
        }
    }
}

struct Mask {
    let values: [Bool]
    let red: Bool
    static let side = 24

    init?(points: [(Int, Int)], red: Bool) {
        guard let minX = points.map({ $0.0 }).min(), let maxX = points.map({ $0.0 }).max(),
              let minY = points.map({ $0.1 }).min(), let maxY = points.map({ $0.1 }).max(),
              maxX - minX > 10, maxY - minY > 10 else { return nil }
        let sourceWidth = maxX - minX + 1
        let sourceHeight = maxY - minY + 1
        var source = [Bool](repeating: false, count: sourceWidth * sourceHeight)
        for (x, y) in points {
            source[(y - minY) * sourceWidth + x - minX] = true
        }
        self.values = (0..<Self.side * Self.side).map { index in
            let x = (2 * (index % Self.side) + 1) * sourceWidth / (2 * Self.side)
            let y = (2 * (index / Self.side) + 1) * sourceHeight / (2 * Self.side)
            return source[y * sourceWidth + x]
        }
        self.red = red
    }

    init?(rows: String, red: Bool) {
        let bitRows = rows.split(separator: " ").compactMap { UInt32($0, radix: 16) }
        guard bitRows.count == Self.side else { return nil }
        self.values = bitRows.flatMap { row in
            (0..<Self.side).map { row & (1 << $0) != 0 }
        }
        self.red = red
    }

    func difference(from other: Mask) -> Double {
        Double(zip(values, other.values).filter { $0 != $1 }.count) / Double(values.count)
    }
}

func suitMask(_ frame: Frame, _ rect: CGRect, highlighted: Bool = false) -> Mask? {
    let points = (Int(rect.minY)..<Int(rect.maxY)).flatMap { y in
        (Int(rect.minX)..<Int(rect.maxX)).map { x in (x, y) }
    }
    let reds = points.filter { x, y in
        let (r, g, b) = frame.rgb(x, y)
        return r > 108 && r > g + 67 && r > b + 67
    }
    if reds.count > 100 { return Mask(points: reds, red: true) }

    // Flood-fill inside the crop. A black suit is the largest dark component that
    // does not touch either side of the crop, where the table may be visible.
    let w = Int(rect.width), h = Int(rect.height)
    var dark = Set<Int>()
    for (x, y) in points {
        let (r, g, b) = frame.rgb(x, y)
        if max(r, g, b) < 74 && (highlighted || max(r, g, b) - min(r, g, b) < 25) { dark.insert((y - Int(rect.minY)) * w + x - Int(rect.minX)) }
    }
    var best: [Int] = []
    while let first = dark.popFirst() {
        var component = [first]
        var cursor = 0
        var touchesSide = false
        while cursor < component.count {
            let i = component[cursor]
            cursor += 1
            let x = i % w
            if x == 0 || x == w - 1 { touchesSide = true }
            let neighbors = [x > 0 ? i - 1 : -1, x < w - 1 ? i + 1 : -1,
                             i >= w ? i - w : -1, i + w < w * h ? i + w : -1]
            for j in neighbors where dark.remove(j) != nil { component.append(j) }
        }
        if !touchesSide && component.count > best.count { best = component }
    }
    return Mask(points: best.map { ($0 % w, $0 / w) }, red: false)
}

func rankMask(_ frame: Frame, _ rect: CGRect) -> Mask? {
    var points: [(Int, Int)] = []
    for y in Int(rect.minY)..<Int(rect.maxY) {
        for x in Int(rect.minX)..<Int(rect.maxX) {
            let (r, g, b) = frame.rgb(x, y)
            if (max(r, g, b) < 74 && max(r, g, b) - min(r, g, b) < 25) || (r > 105 && r > g + 66 && r > b + 66) {
                points.append((x, y))
            }
        }
    }
    return Mask(points: points, red: false)
}

let ranks = ["2", "3", "4", "5", "6", "7", "8", "9", "10", "J", "Q", "K", "A"]

func rankTemplates() throws -> [(String, Mask)] {
    try ranks.flatMap { rank in
        try [NSFont.boldSystemFont(ofSize: 52),
             NSFont(name: "HelveticaNeue-Bold", size: 52) ?? NSFont.boldSystemFont(ofSize: 52)]
          .compactMap { font in
            let surface = NSImage(size: NSSize(width: width, height: height))
            surface.lockFocus()
            NSColor.white.setFill()
            NSBezierPath(rect: CGRect(x: 0, y: 0, width: width, height: height)).fill()
            (rank as NSString).draw(at: CGPoint(x: 20, y: height - 120),
                                    withAttributes: [.font: font, .foregroundColor: NSColor.black])
            surface.unlockFocus()
            var bounds = CGRect(x: 0, y: 0, width: width, height: height)
            guard let cg = surface.cgImage(forProposedRect: &bounds, context: nil, hints: nil),
                  let mask = try rankMask(Frame(cg), CGRect(x: 10, y: 48, width: 96, height: 74))
            else { return nil }
            return (rank, mask)
        }
    }
}

func suitTemplates() throws -> [(String, Mask)] {
    try ["♠", "♣", "♥", "♦"].compactMap { suit in
        let isRed = suit == "♥" || suit == "♦"
        let image = NSImage(size: NSSize(width: width, height: height))
        image.lockFocus()
        NSColor.white.setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: width, height: height)).fill()
        (suit as NSString).draw(at: NSPoint(x: 20, y: height - 140),
                                withAttributes: [.font: NSFont(name: "Apple Symbols", size: 110)
                                                  ?? NSFont.systemFont(ofSize: 110),
                                                 .foregroundColor: isRed ? NSColor.red : NSColor.black])
        image.unlockFocus()
        var rect = CGRect(x: 0, y: 0, width: width, height: height)
        guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let mask = try suitMask(Frame(cgImage), CGRect(x: 8, y: 12, width: 159, height: 145))
        else { throw Failure("无法创建花色模板 \(suit)") }
        return (suit, mask)
    }
}

// Monochrome glyph silhouettes from the real iPhone mirror, plus macOS
// font templates for ranks and visual variants absent from the sample.
enum AppCardTemplates {
    static let ranks: [(String, String)] = [
        ("3", "03ffc0 1ffff0 3ffff0 7ffff0 fff3e0 ff0000 ff0000 ff0000 ffc000 3fff80 3fff80 07ffc0 1fffc0 3fe000 7fc000 7f8000 ff0000 ff0000 ffc03c 7ffffe 3fffff 3fffff 0ffffc 007f00"),
        ("5", "003f80 ffffc0 ffffc0 ffffe0 ffffe0 f80fe0 0007e0 0007e0 007ff0 07fff0 0ffff0 3ffff8 3ff800 7fc000 7f8000 7f8000 7f8000 7f8000 7fc01c 3ffffe 1ffffe 0fffff 07fffc 003f80"),
        ("2", "003fc0 00fff8 03ffff 07ffff 0ff81f 0fe007 0fc000 0fc000 0fc000 0fc000 07e000 07f800 03f800 03fc00 00fe00 007f00 003fc0 001fe0 7ffff0 7ffff8 fffffe fffffe 003ffe 000006"),
        ("J", "00c000 ffc000 ffc000 7fe000 7fe000 7fe000 7fe000 7fe000 3fe000 3ff000 3ff000 3ff000 3ff000 3ff000 1ff000 1ff000 1ff000 1ff800 0ffc01 07ffff 07ffff 03ffff 007fff 000ff0"),
        ("2", "007f00 07fff0 0ffffe 1ffffe 7ff9f8 7f8018 7f0000 7f0000 7f0000 7f0000 7f8000 1fc000 1fc000 0fe000 07f800 07fc00 00fe00 007f00 001ff0 001ff8 fffffe ffffff ffffff ffffff"),
        ("7", "ffffff ffffff ffffff ffffff 7f0000 7f0000 1f8000 1f8000 0fe000 0fe000 07f000 07f800 01fe00 00fe00 00ff00 007f00 007f80 001f80 001fe0 000fe0 000ff0 0007f8 0007f8 0001fe"),
        ("A", "007f00 00ff00 00ff00 00ff80 01ff80 01f780 03e7c0 03e3c0 03e3c0 07c3e0 07c3e0 07c1e0 0fc1f0 0fc1f0 1ffff0 1ffff8 1ffff8 3ffff8 3f00fc 7f007c 7e007e 7e007e fe003e fc003f"),
        ("8", "00ff00 07ffe0 0ffff0 3ffffc 7f007e 7f007e 7f007e 3f00fe 3f00fe 0fe7fc 07fff0 03ffe0 3ffff0 7fe3fe 7f00fe ff007f fe007f fe007f fe007f 7f00ff 3ffffe 0ffffc 07ffe0 00ff80"),
        ("8", "007c00 0fffc0 3ffff0 7ffff0 fe03f8 fc03fc fc03fc fc03fc 7e07f8 3fffe0 3fffc0 07ffc0 1ffffc 3fc3fc 7f81fe ff00ff fe007f fe007f fe00ff 7f83fe 3ffffc 3ffffc 0fffe0 007c00"),
        ("6", "078000 1ffc00 1fff00 1fff80 001fe0 0003f8 0001fc 0000fc 00e0fe 07fefe 1ffffe 3ffffe 7f00ff 7f007f fe007f fe007f fe007e 7e00fe 7f00fe 7f01fc 3ffff8 1fffe0 03ffc0 00fe00"),
        ("9", "001000 07ffc0 0ffff0 3ffffc 3fe3fe 7fc1fe 7f00fe ff00ff ff00ff ff00fe ff01fe ffe3fe fffffc fffff8 fffff0 7f1f80 7f0000 3fc000 3ff000 1ffc00 07ffe0 01ffe0 007fe0 0001c0"),
        ("10", "07c000 0fe000 1ff0f0 3ff8fe 7ef8ff 7c7cff 7c7cff 7c3cff 783cf3 f83cf0 f83cf0 f83cf0 f83cf0 f83cf0 f87cf0 f879f0 78f9e0 7cf9e0 7cf9e0 7ff9e0 3ff1e0 0fc1e0 0301e0 0000c0"),
        ("10", "000070 0101fc 0fe1fe 3ff1ff 7ff9ff 7ff9ff 7c7cf0 7c7cf0 787ef0 f83ef0 f83ef0 f83ef0 f83ef0 783ef8 783ef8 7c3e78 7c3e78 7c3e78 7e3e78 7e7e78 3ffc78 0ff878 0ff000 07e000"),
    ]
    static let suits: [(String, String)] = [
        ("♣", "007e00 01ff00 03ff80 03ffc0 03ffc0 03ffc0 03ffc0 01ff98 19ff7c 7fffff ffffff ffffff ffffff ffffff ffffff ffe3ff ffe3ff 7fc1fe 3f88fc 1f0800 001800 003c00 003c00 007e00"),
        ("♣", "007c00 03fe00 03ff00 07ff80 07ff80 07ff80 07ff00 07ff30 03fefc 03fffe 3dfffe 7ffffe 7ffffe fffffe fffffe fffffe fffffe ffe3fe 7febfc 7fc9fc 7fc870 3f8800 1e0c00 001fff"),
        ("♠", "000000 001800 003c00 007e00 01ff80 01ffc0 0ffff0 1ffff8 3ffffc 7ffffe ffffff ffffff ffffff ffffff ffffff ffffff ffffff 7fe7fe 3fdbfc 1f19f8 001800 003c00 003c00 007e00"),
        ("♥", "0f0000 1fc000 3fc1f8 7fe3fc 7ff7fe 7ffffe fffffe ffffff ffffff 7fffff 7fffff 7fffff 7ffffe 3ffffe 3ffffe 0ffffc 07fff0 03ffe0 01ff80 00fe00 00fc00 007800 ffcf80 ffdfe0"),
        ("♥", "0000f0 0003f8 0f03fc 1f83fc 3fc7fe 3fe7fe 7fefff 7fffff 7fffff ffffff ffffff ffffff ffffff ffffff ffffff ffffff ffffff ffffff 7ffffe 7ffffe 7ffffc 3ffffc 1ffff8 1ffff8"),
        ("♦", "000c00 001e00 001e00 003f00 007f00 00ff80 01ffc0 03ffc0 03ffe0 07ffe0 0ffff0 1ffff0 3ffff8 7ffff8 7ffffc fffffe fffffe ffffff ffffff 7fffff 3fffff 3ffffe 1ffffe 1ffffc"),
    ]
}

struct Templates {
    let rank: [(String, Mask)]
    let suit: [(String, Mask)]

    // Only the upper portion of a showdown suit is visible above the chip label.
    let playerUpperSuits: [(String, Mask)] = [
        ("♣", "01ff80 01ffc0 03ffc0 03ffc0 03ffe0 03ffe0 01ffc0 01ffc0 7dff80 7fff98 ffff7e fffffe fffffe ffffff ffffff ffffff ffffff ffffff 7ff7ff 7fd7ff 7f97fe 7f93fe 7f11fc 1c31f8"),
        ("♠", "003000 003000 007800 00fc00 00ff00 01ff80 03ffe0 07fff0 0ffff8 1ffffc 3ffffe 7ffffe 7fffff 7fffff ffffff ffffff ffffff ffffff ffffff fffffe 7ffffe 7ffbfe 7febfc 3fc9f8")
    ].compactMap { label, rows in Mask(rows: rows, red: false).map { (label, $0) } }

    let showdownSuits: [(String, Mask)] = [
        ("♠", "000000 003000 003000 007800 007c00 00fe00 00ff00 01ffc0 03ffc0 03ffe0 07fff8 0ffffc 1ffffc 3ffffe 3ffffe 7fffff 7fffff ffffff ffffff ffffff ffffff ffffff ffffff ffffff"),
        ("♣", "00fe00 01ff00 01ff80 01ffc0 03ffc0 03ffc0 03fc00 03ffc0 03ffc0 01ffc0 01ffc0 11ffc0 7dff80 feff3c feff7e fffffe ffffff ffffff ffffff ffffff ffffff ffffff ffffff ffffff"),
        ("♣", "03f800 1ffe00 1fff00 1fff80 3fff80 3fff80 3fff80 3fff80 3fff80 1fff80 1fff80 1fff80 cffe00 cffc78 6ffcfc 7ffffe 3ffffe 3ffffe 1fffff 1fffff 07ffff 03ffff 01ffff 000ffe"),
        ("♠", "000000 006000 00f000 01f000 01f000 03f800 0ffc00 1ffe00 3ffe00 7fff00 ffffc0 ffffc0 7fffe0 7ffff0 3ffffc 3ffffc 3ffffe 3ffffe 0ffffe 0fffff 0fffff 03ffff 003fff 00001c"),
        ("♣", "007c00 03ff00 03ff00 03ff80 07ff80 07ff80 07ff80 07ff80 07ff80 07ff80 03ff38 03ff3c 03fefe 03fffe 01ffff 7dffff 7fffff ffffff ffffff ffffff ffffff ffffff ffffff fff3ff")
    ].compactMap { label, rows in Mask(rows: rows, red: false).map { (label, $0) } }

    init() throws {
        rank = try rankTemplates() + AppCardTemplates.ranks.compactMap { label, rows in
            Mask(rows: rows, red: false).map { (label, $0) }
        }
        suit = try suitTemplates() + AppCardTemplates.suits.compactMap { label, rows in
            Mask(rows: rows, red: label == "♥" || label == "♦").map { (label, $0) }
        }
        guard Set(rank.map { $0.0 }).count == ranks.count else {
            throw Failure("无法创建完整的点数模板。")
        }
    }
}

func readRank(_ frame: Frame, _ rect: CGRect, _ templates: Templates) throws -> String {
    if let mask = rankMask(frame, rect) {
        let byRank = Dictionary(grouping: templates.rank, by: { $0.0 })
        let scores = byRank.compactMap { rank, variants in
            variants.map { mask.difference(from: $0.1) }.min().map { (rank, $0) }
        }.sorted { $0.1 < $1.1 }
        if scores.count >= 2, scores[0].1 < 0.27, scores[1].1 - scores[0].1 > 0.028 {
            return scores[0].0
        }
    }
    guard let crop = frame.image.cropping(to: rect),
          let raw = try? recognize(crop, chinese: false).first?.text.uppercased() else { return "?" }
    let rank = ["I0": "10", "IO": "10"][raw] ?? raw
    return ranks.contains(rank) ? rank : "?"
}

func card(_ frame: Frame, _ slot: CardSlot, _ templates: Templates) throws -> String? {
    guard frame.paper(slot.paperX, slot.paperY) else { return nil }
    let rank = try readRank(frame, slot.rank, templates)
    guard rank != "?" else { return "?" }
    func match(_ rect: CGRect, _ suits: [(String, Mask)]) -> String? {
        guard let mask = suitMask(frame, rect, highlighted: slot.showdown) else { return nil }
        let variants = Dictionary(grouping: suits.filter { $0.1.red == mask.red }, by: { $0.0 })
        let matches = variants.compactMap { label, group in
            group.map { mask.difference(from: $0.1) }.min().map { (label, $0) }
        }.sorted { $0.1 < $1.1 }
        guard matches.count == 2, matches[0].1 < 0.30,
              matches[1].1 - matches[0].1 > 0.04 else { return nil }
        return rank + matches[0].0
    }
    let suits = slot.showdown ? templates.suit + templates.showdownSuits : templates.suit
    if let card = match(slot.suit, suits) { return card }
    if slot.suit.height == 80 {
        var upper = slot.suit
        upper.size.height = 65
        if let card = match(upper, templates.suit + templates.playerUpperSuits) { return card }
    }
    return "?"
}

struct State: Codable, Equatable {
    var street: String
    var hand: [String]
    var board: [String]
    var opponentCards: [String]?
    var pot: Int?
    var stack: Int?
    var opponentAction: String?
    var opponentAmount: Int?
    var toCall: Int?
    var myTurn: Bool
    var needsReview: Bool
}

func amount(_ text: String) -> Int? {
    let clean = text.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "，", with: "")
    guard let range = clean.range(of: "[0-9]+", options: .regularExpression) else { return nil }
    return Int(clean[range])
}

func pokerTitle(_ lines: [OCRLine]) -> Bool {
    let top = lines.filter { (0.24...0.76).contains($0.x) && (0.09...0.21).contains($0.y) }
        .sorted { $0.x < $1.x }.map(\.text).joined()
    let compact = String(top.filter { !$0.isWhitespace })
    return compact.contains("德州扑克") || compact.contains("德州撲克") ||
           compact.contains("德洲扑克")
}

func readTableText(_ frame: Frame) throws -> [OCRLine] {
    let lines = try recognize(frame.image)
    if pokerTitle(lines) || isAd(lines) { return lines }
    return try recognize(frame.image, accurate: true)
}

enum TableAction: String {
    case deal, fold, check, call, bet, raise

    var isWager: Bool { self == .bet || self == .raise }

    var buttonText: String {
        switch self {
        case .deal: return "发牌"
        case .fold: return "弃牌"
        case .check: return "过牌"
        case .call: return "跟注"
        case .bet: return "下注"
        case .raise: return "加注"
        }
    }

    func target(in lines: [OCRLine], state: State?, expected: State?) -> CGPoint? {
        guard pokerTitle(lines) else { return nil }
        if self == .deal {
            guard state == nil || state?.street == "结算" else { return nil }
        } else {
            guard let state, state == expected, state.myTurn,
                  !state.needsReview || self == .check else { return nil }
            if self == .bet && (state.street == "翻前" || state.toCall != nil) { return nil }
            if self == .raise && state.street != "翻前" && state.toCall == nil { return nil }
        }
        let column: ClosedRange<Double>
        switch self {
        case .deal: column = 0.60...0.85
        case .fold: column = 0.10...0.28
        case .check, .call: column = 0.40...0.60
        case .bet, .raise: column = 0.71...0.90
        }
        let matches = lines.filter {
            let y = Int($0.y * Double(height))
            return column.contains($0.x) && (abs(y - Layout(banner: true).actionY) <= 26 ||
                    abs(y - Layout(banner: false).actionY) <= 26) &&
                (String($0.text.filter { !$0.isWhitespace }).hasPrefix(buttonText) ||
                    (self == .bet && $0.text == "加注"))
        }
        guard matches.count == 1, let label = matches.first else { return nil }
        return CGPoint(x: label.x * Double(width), y: label.y * Double(height))
    }
}

func activateMirror() async throws {
    if NSWorkspace.shared.frontmostApplication?.bundleIdentifier != mirrorID {
        await MainActor.run {
            _ = NSRunningApplication.runningApplications(withBundleIdentifier: mirrorID)
                .first?.activate()
        }
        try await Task.sleep(for: .milliseconds(350))
    }
}

func act(_ action: TableAction, expected: State?, templates: Templates, icon: Icon?,
         wager: WagerSize? = nil, output: URL) async throws {
    try await activateMirror()
    let capture = try await MirrorCapture.connect()
    var frame = try await capture.frame()
    var lines = try readTableText(frame)
    if let icon, !pokerTitle(lines) {
        if !isAd(lines) {
            frame = try await capture.frame()
            lines = try readTableText(frame)
        }
        if !pokerTitle(lines) {
            say("画面被遮挡，正在重开扑克。")
            (frame, lines) = try await recover(capture, icon: icon)
            if action == .deal {
                (frame, lines) = try await waitForDealButton(capture, startingWith: (frame, lines))
            }
        }
    }
    let before = try parse(frame, lines, templates, prior: expected)
    let point = try action.target(in: lines, state: before, expected: expected) ??
        action.target(in: recognize(frame.image, accurate: true), state: before, expected: expected)
    guard let point else {
        throw Failure("实时牌面与指定状态不符，或未找到「\(action.buttonText)」按钮。")
    }
    let history = History(folder: output)
    let attempt = UUID().uuidString
    try history.append("intent", state: before, move: action.rawValue, attempt: attempt,
                       button: actionButtonText(lines, state: before))
    try await capture.click(point)
    let committed: Int?
    if let wager {
        committed = try await submitWager(wager, capture: capture, output: output, attempt: attempt)
    } else {
        committed = nil
    }
    try history.append("sent", state: before, move: action.rawValue, chips: committed, attempt: attempt)
    var lastObserved = before
    var wagerStates: [State] = []
    func report(_ result: State?) throws {
        try history.append("result", state: result, move: action.rawValue, attempt: attempt)
        if let committed, let before {
            try recordWager(action, amount: committed, before: before, after: result,
                            observations: wagerStates, folder: output)
        }
        if let result { try emit(result, folder: nil) }
    }
    var debounce = Debouncer()
    var missingTable = 0
    var changedAfterWager: State?
    var deadline = Date().addingTimeInterval(6)
    var retriedDeal = false
    while Date() < deadline {
        try await Task.sleep(for: .milliseconds(250))
        let updated = try await capture.frame()
        let updatedLines = try readTableText(updated)
        missingTable = pokerTitle(updatedLines) ? 0 : missingTable + 1
        if let icon, isAd(updatedLines) || missingTable >= 2 {
            guard !retriedDeal else {
                throw Failure("恢复发牌后再次遇到遮挡，请先确认当前牌桌。")
            }
            say("操作后牌桌被遮挡，正在重开扑克。")
            let (reopened, reopenedLines) = try await recover(capture, icon: icon)
            let result = try parse(reopened, reopenedLines, templates, prior: before)
            if let result, result != before, action != .deal || result.street != "结算" {
                try report(result)
                return
            }
            if action == .deal {
                let (readyFrame, readyLines) = try await waitForDealButton(
                    capture, startingWith: (reopened, reopenedLines)
                )
                let readyState = try parse(readyFrame, readyLines, templates, prior: before)
                guard let dealPoint = action.target(in: readyLines, state: readyState, expected: nil) else {
                    throw Failure("扑克已重开，但牌桌已变化，未再次发牌。")
                }
                try await capture.click(dealPoint)
                retriedDeal = true
                missingTable = 0
                debounce = Debouncer()
                deadline = Date().addingTimeInterval(6)
                continue
            }
            try report(nil)
            throw Failure("扑克已重开。请读取当前牌局，确认此前操作结果。")
        }
        let result = try parse(updated, updatedLines, templates, prior: before)
        if let result, result != lastObserved {
            try history.append("frame", state: result, attempt: attempt, button: actionButtonText(updatedLines, state: result))
            lastObserved = result
        }
        if committed != nil, let result, result != before, wagerStates.last != result {
            wagerStates.append(result)
        }
        if let changed = debounce.accept(result), changed != before,
           !changed.needsReview || changed.myTurn || changed.street == "结算" {
            if committed != nil, changed.street == before?.street, !changed.myTurn {
                changedAfterWager = changed
                continue
            }
            try report(changed)
            return
        }
    }
    try report(changedAfterWager)
    if changedAfterWager != nil { return }
    throw Failure("已发送「\(action.buttonText)」点击，未确认新牌面。请先重新读取实时状态。")
}

func waitForDealButton(_ capture: MirrorCapture, startingWith initial: (Frame, [OCRLine])) async throws
    -> (Frame, [OCRLine]) {
    var (frame, lines) = initial
    let deadline = Date().addingTimeInterval(2)
    while TableAction.deal.target(in: lines, state: nil, expected: nil) == nil {
        guard Date() < deadline else { throw Failure("扑克已重开，但未看到「发牌」按钮。") }
        try await Task.sleep(for: .milliseconds(120))
        frame = try await capture.frame()
        lines = try readTableText(frame)
    }
    return (frame, lines)
}

enum WagerSize {
    case minimum, halfPot, pot, exact(Int)

    init?(_ argument: String) {
        switch argument {
        case "min": self = .minimum
        case "half": self = .halfPot
        case "pot": self = .pot
        default:
            guard let chips = Int(argument), chips > 0 else { return nil }
            self = .exact(chips)
        }
    }
}

struct WagerPanel {
    let confirm: CGPoint
    let sliderY: Int
    let amount: Int
    let allIn: Bool

    static func cancelButton(in lines: [OCRLine]) -> OCRLine? {
        guard pokerTitle(lines) else { return nil }
        return lines.first {
            $0.text.filter { !$0.isWhitespace } == "取消" &&
                (0.12...0.40).contains($0.x) && (0.78...0.95).contains($0.y)
        }
    }

    init?(_ lines: [OCRLine], frame: Frame? = nil) {
        guard let cancel = Self.cancelButton(in: lines) else { return nil }
        let sliderRegion = CGRect(x: 0.08 * Double(width), y: (cancel.y - 0.071) * Double(height),
                                  width: 0.13 * Double(width), height: 0.034 * Double(height))
        let buttonRegion = CGRect(x: 0.60 * Double(width), y: (cancel.y - 0.031) * Double(height),
                                  width: 0.28 * Double(width), height: 0.062 * Double(height))

        func read(_ region: CGRect) -> [OCRLine] {
            guard let image = frame?.image.cropping(to: region.integral),
                  let cropped = try? recognize(image) else { return [] }
            return cropped.map {
                OCRLine(text: $0.text,
                        x: (region.integral.minX + $0.x * region.integral.width) / Double(width),
                        y: (region.integral.minY + $0.y * region.integral.height) / Double(height))
            }
        }

        let sliderLines = lines.filter {
            (0.08...0.21).contains($0.x) && (0.037...0.071).contains(cancel.y - $0.y)
        }
        let buttonLines = lines.filter {
            (0.60...0.88).contains($0.x) && abs($0.y - cancel.y) < 0.031
        }
        func sliderValue(_ candidates: [OCRLine]) -> (OCRLine, Int)? {
            guard candidates.count == 1, let line = candidates.first,
                  let chips = wagerChips(line.text) else { return nil }
            return (line, chips)
        }
        func confirmationValue(_ candidates: [OCRLine]) -> (OCRLine, Int)? {
            let labels = candidates.filter { line in
                ["加注", "下注", "全下"].contains(where: line.text.hasPrefix)
            }
            let values = Set(candidates.compactMap { wagerChips($0.text) })
            guard labels.count == 1, let label = labels.first, values.count == 1,
                  let value = values.first else { return nil }
            return (label, value)
        }

        let wholeSlider = sliderValue(sliderLines)
        let wholeButton = confirmationValue(buttonLines)
        let acceptedSlider: (OCRLine, Int)
        let acceptedButton: (OCRLine, Int)
        if let wholeSlider, let wholeButton, wholeSlider.1 == wholeButton.1 {
            acceptedSlider = wholeSlider
            acceptedButton = wholeButton
        } else {
            guard let croppedSlider = sliderValue(read(sliderRegion)),
                  let croppedButton = confirmationValue(read(buttonRegion)),
                  croppedSlider.1 == croppedButton.1 else { return nil }
            acceptedSlider = croppedSlider
            acceptedButton = croppedButton
        }
        let (confirm, chips) = acceptedButton
        self.confirm = CGPoint(x: confirm.x * Double(width), y: confirm.y * Double(height))
        sliderY = Int((acceptedSlider.0.y * Double(height)).rounded())
        amount = chips
        allIn = confirm.text.hasPrefix("全下")
    }

    func preset(x: Int) -> CGPoint {
        CGPoint(x: x, y: sliderY - 62)
    }
}

func sliderThumb(in frame: Frame, y: Int) -> CGPoint? {
    for row in [y, y - 4, y + 4] {
        var start: Int?
        for x in 175...650 {
            let (r, g, b) = frame.rgb(x, row)
            if min(r, g, b) > 225 {
                if start == nil { start = x }
            } else if let first = start {
                if (36...65).contains(x - first) {
                    return CGPoint(x: (first + x - 1) / 2, y: row)
                }
                start = nil
            }
        }
    }
    return nil
}

func wagerChips(_ text: String) -> Int? {
    let normalized = text.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "，", with: "")
    let parts = normalized.split(whereSeparator: { !$0.isASCII || !$0.isNumber })
    guard parts.count == 1 else { return nil }
    return Int(parts[0])
}

func submitWager(_ size: WagerSize, capture: MirrorCapture, output: URL,
                 attempt: String) async throws -> Int {
    var lastFrame: Frame?
    var lastLines: [OCRLine] = []

    func readPanel() async throws -> WagerPanel {
        for _ in 0..<6 {
            try await Task.sleep(for: .milliseconds(110))
            let frame = try await capture.frame()
            lastFrame = frame
            lastLines = []
            lastLines = try recognize(frame.image, accurate: true)
            if let panel = WagerPanel(lastLines, frame: frame) {
                return panel
            }
        }
        throw Failure("无法同时确认滑块金额和提交按钮金额，未提交。")
    }

    func selectPreset(_ x: Int, panel: inout WagerPanel) async throws {
        try await capture.click(panel.preset(x: x))
        panel = try await readPanel()
    }

    do {
        var panel = try await readPanel()
        switch size {
        case .minimum: try await selectPreset(104, panel: &panel)
        case .halfPot: try await selectPreset(258, panel: &panel)
        case .pot: try await selectPreset(412, panel: &panel)
        case .exact(let target):
            if panel.amount != target {
                try await selectPreset(104, panel: &panel)
                let minimum = panel.amount
                guard target >= minimum else { throw Failure("金额低于游戏允许的最小值 \(minimum)。") }
                if target != minimum {
                    guard let frame = lastFrame,
                          let thumb = sliderThumb(in: frame, y: panel.sliderY) else {
                        throw Failure("无法定位滑块圆点，未提交。")
                    }
                    var observed: [Int] = []
                    try await capture.withDrag(from: thumb) { move in
                        // Start the native drag near the handle before measuring its response.
                        try move(CGPoint(x: thumb.x + 12, y: thumb.y))
                        try await Task.sleep(for: .milliseconds(180))
                        try move(CGPoint(x: thumb.x + 24, y: thumb.y))
                        _ = try await readPanel()
                        var left = 180
                        var right = 629
                        for _ in 0..<10 {
                            let x = (left + right) / 2
                            try move(CGPoint(x: CGFloat(x), y: thumb.y))
                            try await Task.sleep(for: .milliseconds(240))
                            panel = try await readPanel()
                            observed.append(panel.amount)
                            if panel.amount == target { return }
                            if panel.amount < target { left = x + 1 } else { right = x - 1 }
                            guard left <= right else { return }
                        }
                    }
                    guard panel.amount == target else {
                        throw Failure("滑块无法精确选到 \(target)（读到 \(observed)），未提交。")
                    }
                }
            }
        }
        let confirmed = try await readPanel()
        guard confirmed.amount == panel.amount else {
            throw Failure("提交前金额发生变化，未提交。")
        }
        guard !panel.allIn, !confirmed.allIn else {
            throw Failure("所选档位会全下，未提交。")
        }
        if ProcessInfo.processInfo.environment["POKER_WAGER_PREVIEW"] == "1" {
            throw Failure("预览已核对金额 \(confirmed.amount)，将取消面板。")
        }
        try await capture.click(confirmed.confirm)
        return confirmed.amount
    } catch {
        if let lastFrame {
            let name = "wager-failure-\(attempt)"
            if let screenshot = try? saveSnapshot(lastFrame, folder: output, filename: name + ".png") {
                say("下注面板截图：\(screenshot.path)")
            }
            let evidence = lastLines.map { "\($0.x) \($0.y) \($0.text)" }.joined(separator: "\n")
            try? evidence.write(to: output.appendingPathComponent(name + ".txt"),
                                atomically: true, encoding: .utf8)
        }
        if let frame = try? await capture.frame(),
           let lines = try? recognize(frame.image, accurate: true),
           let cancel = WagerPanel.cancelButton(in: lines) {
            try? await capture.click(CGPoint(x: cancel.x * Double(width), y: cancel.y * Double(height)))
        }
        throw error
    }
}

func recordWager(_ action: TableAction, amount: Int, before: State, after: State?,
                 observations: [State], folder: URL) throws {
    struct WagerRecord: Encodable {
        let time: Date
        let action: String
        let displayedAmount: Int
        let before: State
        let after: State?
        let observations: [State]
        let betFraction: Double?
    }
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys]
    let fraction = before.pot.flatMap { action == .bet && $0 > 0 ? Double(amount) / Double($0) : nil }
    let row = try encoder.encode(WagerRecord(time: Date(), action: action.rawValue, displayedAmount: amount,
                                             before: before, after: after, observations: observations,
                                             betFraction: fraction))
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appendingPathComponent("wagers.jsonl")
    let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
    guard fd >= 0 else { throw Failure("无法打开下注记录。") }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try handle.write(contentsOf: row + Data([10]))
}

func actionButtonText(_ lines: [OCRLine], state: State?) -> String? {
    guard state?.myTurn == true else { return nil }
    return lines.filter { line in
        (0.39...0.62).contains(line.x) && [true, false].contains { banner in
            abs(Int(line.y * Double(height)) - Layout(banner: banner).actionY) <= 26
        }
    }.map(\.text).joined(separator: " ")
}

func parse(_ frame: Frame, _ lines: [OCRLine], _ templates: Templates, prior: State? = nil) throws -> State? {
    guard pokerTitle(lines) else { return nil }

    let candidates = [Layout(banner: true), Layout(banner: false)]
    let dealLayout = candidates.first { candidate in
        lines.contains { line in
            (0.58...0.88).contains(line.x) &&
                line.text.filter { !$0.isWhitespace }.contains("发牌") &&
                abs(line.y * Double(height) - Double(candidate.actionY)) <= 28
        }
    }
    let endText = dealLayout != nil || lines.contains {
        $0.text.contains("获胜") || $0.text.contains("平局") || $0.text.contains("平分底池") ||
            $0.text.contains("你赢了") || $0.text.contains("电脑已弃牌")
    }
    let detectedLayout = candidates.first {
        $0.player.allSatisfy { frame.paper($0.paperX, $0.paperY) }
    }
    let hasBanner = lines.contains {
        $0.y > 0.89 && ($0.text.lowercased().contains("app store") ||
                        $0.text.contains("获取") || $0.text.contains("獲取"))
    }
    // Folded cards are dimmed. The deal button stays aligned with the
    // action row even when the ad banner contains no recognizable text.
    guard let layout = dealLayout ?? detectedLayout ?? (endText ? Layout(banner: hasBanner) : nil)
    else { return nil }

    func region(x: ClosedRange<Double>, y: Int, tolerance: Int) -> String {
        lines.filter { x.contains($0.x) && abs(Int($0.y * Double(height)) - y) <= tolerance }
            .sorted { lhs, rhs in
                abs(lhs.y - rhs.y) < 0.013 ? lhs.x < rhs.x : lhs.y < rhs.y
            }.map(\.text).joined(separator: " ")
    }

    let hand = endText && detectedLayout == nil
        ? (prior?.hand ?? ["?", "?"])
        : try layout.player.map { try card(frame, $0, templates) ?? "?" }
    let boardSlots = try layout.board.map { try card(frame, $0, templates) }
    let board = boardSlots.compactMap { $0 }
    guard [0, 3, 4, 5].contains(board.count),
          boardSlots.prefix(board.count).allSatisfy({ $0 != nil }) else { return nil }
    let street = endText ? "结算" : [0: "翻前", 3: "翻牌", 4: "转牌", 5: "河牌"][board.count]!
    let opponent = endText ? try layout.opponent.map { try card(frame, $0, templates) ?? "?" } : nil
    let opponentText = region(x: 0.65...0.9, y: 446, tolerance: 48)
    let opponentAction = ["加注", "下注", "跟注", "过牌", "全下", "弃牌", "大盲注", "小盲注"]
        .first(where: { opponentText.contains($0) })
    let potText = region(x: 0.39...0.62, y: layout.potY, tolerance: 18)
    let pot = endText && !potText.contains("底池") ? nil : amount(potText)
    // Crop out the dealer marker and read only the balance on the chip label (wide enough for 5-digit stacks).
    let stackRegion = CGRect(x: 294, y: layout.stackY - 28, width: 132, height: 39)
    let stackLines = try frame.image.cropping(to: stackRegion).map {
        try recognize($0, chinese: false)
    } ?? []
    let stack = stackLines.count == 1 &&
        stackLines[0].text.range(of: #"^(?:[0-9]+|[0-9]{1,3}(?:[,，][0-9]{3})+)$"#,
                                 options: .regularExpression) != nil
        ? amount(stackLines[0].text) : nil
    let button = region(x: 0.39...0.62, y: layout.actionY, tolerance: 26)
    let (r, g, b) = frame.rgb(278, layout.actionY - 28)
    let myTurn = !endText && g > 95 && g > r + 18 && g > b + 10
    let opponentAmount = opponentAction == nil ? nil : amount(opponentText)
    let toCall: Int? = !myTurn ? nil : (button.contains("跟") ? amount(button) : nil)
    let knownCards = (hand + board + (opponent ?? [])).filter { $0 != "?" }
    let hasDuplicateCard = Set(knownCards).count != knownCards.count
    return State(street: street, hand: hand, board: board, opponentCards: opponent, pot: pot,
                 stack: stack, opponentAction: opponentAction, opponentAmount: opponentAmount,
                 toCall: toCall, myTurn: myTurn,
                 needsReview: stack == nil || hasDuplicateCard || hand.contains("?") || board.contains("?") ||
                 (opponent?.contains("?") ?? false) || (!endText && pot == nil) ||
                 (myTurn && (!button.contains("过") && (!button.contains("跟") || toCall == nil))))
}

func imageFile(_ url: URL) throws -> CGImage {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw Failure("无法读取图片 \(url.path)")
    }
    return image
}

final class CaptureDeadline<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: CheckedContinuation<Value, Error>?

    init(_ pending: CheckedContinuation<Value, Error>) { self.pending = pending }

    func complete(_ result: Result<Value, Error>) {
        lock.lock()
        let continuation = pending
        pending = nil
        lock.unlock()
        continuation?.resume(with: result)
    }
}

func beforeCaptureDeadline<Value>(_ label: String,
                                  _ operation: @escaping () async throws -> Value) async throws -> Value {
    try await withCheckedThrowingContinuation { continuation in
        let deadline = CaptureDeadline(continuation)
        DispatchQueue.global().asyncAfter(deadline: .now() + 8) {
            deadline.complete(.failure(Failure("\(label)超时。请确认镜像正在显示 iPhone 画面。")))
        }
        Task {
            do { deadline.complete(.success(try await operation())) }
            catch { deadline.complete(.failure(error)) }
        }
    }
}

struct MirrorCapture {
    let window: SCWindow
    var bounds: CGRect { window.frame }

    static func connect() async throws -> MirrorCapture {
        let content: SCShareableContent
        do {
            content = try await beforeCaptureDeadline("读取镜像窗口") {
                try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            }
        } catch let deadline as Failure {
            throw deadline
        } catch {
            let detail = error as NSError
            if !CGPreflightScreenCaptureAccess() {
                throw Failure("macOS 未允许当前终端读取屏幕。运行 ./run.sh --request-screen。"
                              + "（\(detail.domain) \(detail.code)）")
            }
            throw Failure("无法枚举屏幕窗口：\(detail.localizedDescription)"
                          + "（\(detail.domain) \(detail.code)）")
        }
        guard let window = content.windows.filter({
            $0.owningApplication?.bundleIdentifier == mirrorID && $0.windowLayer == 0 &&
            $0.frame.width > 150 && $0.frame.height > $0.frame.width * 1.7
        }).max(by: { $0.frame.width < $1.frame.width }) else {
            throw Failure("找不到可见的 iPhone 镜像窗口。请保持镜像已连接且窗口未最小化。")
        }
        return MirrorCapture(window: window)
    }

    func frame() async throws -> Frame {
        let configuration = SCStreamConfiguration()
        configuration.width = width
        configuration.height = Int(CGFloat(width) * bounds.height / bounds.width)
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let image = try await beforeCaptureDeadline("截取镜像画面") {
            try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        }
        return try Frame(image)
    }

    func requireFrontmost() throws {
        guard CGPreflightPostEventAccess() else {
            throw Failure("操作镜像需要给运行脚本的终端开启辅助功能权限。")
        }
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == mirrorID else {
            throw Failure("iPhone 镜像不在前台，已停止点击。")
        }
        guard let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], window.windowID)
                    as? [[String: Any]],
              let boundsDict = info.first?[kCGWindowBounds as String] as? [String: Any],
              let current = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
              abs(current.minX - bounds.minX) < 3, abs(current.minY - bounds.minY) < 3,
              abs(current.width - bounds.width) < 3, abs(current.height - bounds.height) < 3 else {
            throw Failure("无法确认镜像窗口仍在原位，已停止点击。")
        }
    }

    func desktopPoint(_ local: CGPoint) -> CGPoint {
        CGPoint(x: bounds.minX + local.x * bounds.width / CGFloat(width),
                y: bounds.minY + local.y * bounds.height / CGFloat(height))
    }

    func shortcut(_ key: CGKeyCode) throws {
        try requireFrontmost()
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down)
            event?.flags = .maskCommand
            event?.post(tap: .cghidEventTap)
        }
    }

    func mouse(_ type: CGEventType, _ point: CGPoint) {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: desktopPoint(point),
                mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    func click(_ point: CGPoint) async throws {
        try requireFrontmost()
        mouse(.leftMouseDown, point)
        try await Task.sleep(for: .milliseconds(100))
        mouse(.leftMouseUp, point)
    }

    func withDrag(from start: CGPoint, body: ((CGPoint) throws -> Void) async throws -> Void) async throws {
        try requireFrontmost()
        var last = start
        mouse(.leftMouseDown, start)
        defer { mouse(.leftMouseUp, last) }
        try await body { point in
            try requireFrontmost()
            last = point
            mouse(.leftMouseDragged, point)
        }
    }

    func slide(from start: CGPoint, to end: CGPoint) async throws {
        try requireFrontmost()
        mouse(.leftMouseDown, start)
        var last = start
        defer { mouse(.leftMouseUp, last) }
        for step in 1...12 {
            try await Task.sleep(for: .milliseconds(12))
            last = CGPoint(x: start.x + (end.x - start.x) * CGFloat(step) / 12, y: start.y)
            mouse(.leftMouseDragged, last)
        }
    }

    func dismissCard(at point: CGPoint) async throws {
        try requireFrontmost()
        mouse(.leftMouseDown, point)
        for step in 1...16 {
            let target = CGPoint(x: point.x, y: point.y - CGFloat(step) * 35)
            mouse(.leftMouseDragged, target)
            try await Task.sleep(for: .milliseconds(15))
        }
        mouse(.leftMouseUp, CGPoint(x: point.x, y: point.y - 560))
    }
}

struct Icon: Codable {
    let x: Int
    let y: Int
    let size: Int
    let colors: [Int]
    let spotlight: Bool?
    var switcherColors: [Int]? = nil

    init(frame: Frame, x: Int, y: Int, size: Int, spotlight: Bool) {
        self.spotlight = spotlight
        self.x = x
        self.y = y
        self.size = size
        self.colors = Self.sample(frame, x, y, size)
    }

    static func sample(_ frame: Frame, _ x: Int, _ y: Int, _ size: Int) -> [Int] {
        (-4...4).flatMap { row in
            (-4...4).flatMap { column in
                let (r, g, b) = frame.rgb(x + size * column / 12, y + size * row / 12)
                return [r, g, b]
            }
        }
    }

    func score(_ frame: Frame, _ x: Int, _ y: Int, _ size: Int) -> Double {
        let candidate = Self.sample(frame, x, y, size)
        return Double(zip(colors, candidate).reduce(0) { $0 + abs($1.0 - $1.1) }) / Double(colors.count)
    }

    func homeMatch(_ frame: Frame) -> CGPoint? {
        score(frame, x, y, size) < 26 ? CGPoint(x: x, y: y) : nil
    }

    func switcherMatch(_ frame: Frame) -> CGPoint? {
        var best = (score: 255.0, point: CGPoint.zero)
        for y in stride(from: 208, through: 272, by: 2) {
            for x in stride(from: 515, through: 625, by: 2) {
                for s in [36, 40, 44] {
                    let colors = switcherColors ?? self.colors
                    let candidate = Self.sample(frame, x, y, s)
                    let difference = Double(zip(colors, candidate).reduce(0) {
                        $0 + abs($1.0 - $1.1)
                    }) / Double(colors.count)
                    if difference < best.score { best = (difference, CGPoint(x: x, y: y)) }
                }
            }
        }
        return best.score < 25 ? best.point : nil
    }
}

func isAd(_ lines: [OCRLine]) -> Bool {
    guard !pokerTitle(lines) else { return false }
    let installs = lines.filter {
        ["获取", "獲取", "install", "get"].contains($0.text.lowercased())
    }
    let store = lines.filter { $0.text.lowercased().contains("app store") }
    if installs.contains(where: { (0.13...0.35).contains($0.y) && $0.x > 0.55 }) {
        return true
    }
    if !store.isEmpty && installs.contains(where: { $0.y < 0.80 }) {
        return true
    }
    return store.contains { $0.y > 0.83 } && installs.contains { $0.y > 0.83 } &&
        lines.contains { $0.text.lowercased().contains("kingshot") || $0.text.contains("评分") || $0.text.contains("評分") }
}

@discardableResult
func recover(_ capture: MirrorCapture, icon: Icon) async throws -> (Frame, [OCRLine]) {
    var switcherIcon = icon.switcherMatch(try await capture.frame())
    if switcherIcon == nil {
        try capture.shortcut(19) // ⌘2
        for _ in 0..<7 {
            try await Task.sleep(for: .milliseconds(180))
            switcherIcon = icon.switcherMatch(try await capture.frame())
            if switcherIcon != nil { break }
        }
    }
    guard switcherIcon != nil else {
        throw Failure("没在切换器右侧认出扑克图标，未划掉任何 App。")
    }
    for _ in 0..<2 {
        guard let position = switcherIcon else { break }
        try await capture.dismissCard(at: CGPoint(x: max(position.x, 548), y: 720))
        try await Task.sleep(for: .milliseconds(450))
        switcherIcon = icon.switcherMatch(try await capture.frame())
    }
    guard switcherIcon == nil else {
        throw Failure("扑克卡片仍在切换器，未继续操作。")
    }
    try capture.shortcut(icon.spotlight == true ? 20 : 18) // ⌘3 or ⌘1
    var homeIcon: CGPoint?
    for _ in 0..<8 {
        try await Task.sleep(for: .milliseconds(180))
        homeIcon = icon.homeMatch(try await capture.frame())
        if homeIcon != nil { break }
    }
    guard let homeIcon else { throw Failure("主屏幕当前页没有识别到已校准的扑克图标。") }
    try await capture.click(homeIcon)
    for attempt in 0..<14 {
        try await Task.sleep(for: .milliseconds(220))
        let frame = try await capture.frame()
        let lines = try readTableText(frame)
        if pokerTitle(lines) { return (frame, lines) }
        if attempt == 4, icon.homeMatch(frame) != nil { try await capture.click(homeIcon) }
    }
    throw Failure("重开后未识别到德州扑克牌桌。")
}

func say(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

func emit(_ value: State, folder: URL?) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let row = try encoder.encode(value) + Data([10])
    if let folder {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try row.write(to: folder.appendingPathComponent("latest.json"), options: .atomic)
        let log = folder.appendingPathComponent("events.jsonl")
        if !FileManager.default.fileExists(atPath: log.path) { try Data().write(to: log) }
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: row)
    }
    FileHandle.standardOutput.write(row)
}

struct Debouncer {
    var previous: State?
    var emitted: State?
    mutating func accept(_ observation: State?) -> State? {
        defer { previous = observation }
        guard let observation, observation == previous, observation != emitted else { return nil }
        emitted = observation
        return observation
    }
}

struct WatchStatus {
    let folder: URL
    var last: String?

    mutating func set(_ message: String) {
        guard message != last else { return }
        last = message
        say(message)
        let path = folder.appendingPathComponent("status.txt")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data((message + "\n").utf8).write(to: path, options: .atomic)
        } catch {
            say("无法写入状态文件：\(error.localizedDescription)")
        }
    }
}

func saveSnapshot(_ frame: Frame, folder: URL, filename: String = "mirror.png") throws -> URL {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let path = folder.appendingPathComponent(filename)
    let png = NSMutableData()
    guard let writer = CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil)
    else { throw Failure("无法创建镜像截图。") }
    CGImageDestinationAddImage(writer, frame.image, nil)
    guard CGImageDestinationFinalize(writer) else { throw Failure("无法编码镜像截图。") }
    try (png as Data).write(to: path, options: .atomic)
    return path
}

func loadIcon(_ iconURL: URL) throws -> Icon {
    guard FileManager.default.fileExists(atPath: iconURL.path) else {
        throw Failure("请先用 --learn-icon 校准扑克图标。")
    }
    let learned = try JSONDecoder().decode(Icon.self, from: Data(contentsOf: iconURL))
    guard learned.colors.count == 243, (learned.switcherColors?.count ?? 243) == 243,
          (85...585).contains(learned.x),
          (85...1393).contains(learned.y), (70...160).contains(learned.size) else {
        throw Failure("图标校准数据无效，请重新校准。")
    }
    return learned
}

func run() async throws {
    let args = Array(CommandLine.arguments.dropFirst())
    let current = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let output = current.appendingPathComponent("poker-output", isDirectory: true)
    let iconURL = output.appendingPathComponent("poker-icon.json")

    if args == ["--help"] {
        print("run.sh [--watch [--skip-ads] [--save-snapshot] | --once | --image PNG | --probe | --request-screen | --snapshot | --self-test | --learn-icon X Y [SIZE] [--spotlight]]")
        print("run.sh --act deal | --act {fold|check|call} 'STATE_JSON'")
        print("run.sh --act {bet|raise} {min|half|pot|CHIPS} 'STATE_JSON'")
        print("run.sh --recover | --learn-switcher X Y")
        print("run.sh --strategy  刷新 SQLite 逐手汇总并输出电脑行动统计")
        return
    }
    if args == ["--self-test"] {
        let templates = try Templates()
        let expected = State(street: "转牌", hand: ["9♥", "8♣"], board: ["2♣", "7♣", "A♣", "8♠"],
                             opponentCards: nil, pot: 60, stack: 880, opponentAction: "下注",
                             opponentAmount: 20, toCall: 20, myTurn: true, needsReview: false)
        var debounce = Debouncer()
        let ad = [OCRLine(text: "App Store", x: 0.4, y: 0.92),
                  OCRLine(text: "获取", x: 0.8, y: 0.91),
                  OCRLine(text: "Kingshot", x: 0.4, y: 0.89)]
        let title = OCRLine(text: "德州扑克", x: 0.5, y: 0.14)
        let fold = OCRLine(text: "弃牌", x: 0.19, y: 1277.0 / Double(height))
        let deal = OCRLine(text: "发牌", x: 0.73, y: 1353.0 / Double(height))
        let panel = [title, OCRLine(text: "取消", x: 0.27, y: 0.855),
                     OCRLine(text: "加注至", x: 0.73, y: 0.846),
                     OCRLine(text: "40", x: 0.73, y: 0.865),
                     OCRLine(text: "40", x: 0.15, y: 0.800)]
        guard debounce.accept(expected) == nil, debounce.accept(expected) == expected,
              debounce.accept(expected) == nil, isAd(ad),
              !isAd(ad + [OCRLine(text: "德州扑克", x: 0.5, y: 0.14)]),
              pokerTitle([OCRLine(text: "德州", x: 0.45, y: 0.14),
                          OCRLine(text: "扑克", x: 0.55, y: 0.14)]),
              amount("底池 9,060") == 9060,
              TableAction.fold.target(in: [title, fold], state: expected, expected: expected) != nil,
              TableAction.fold.target(in: [title, fold], state: expected, expected: nil) == nil,
              TableAction.deal.target(in: [title, deal], state: nil, expected: nil) != nil,
              TableAction.deal.target(in: [title, deal], state: expected, expected: nil) == nil,
              WagerPanel(panel)?.amount == 40,
              WagerPanel.cancelButton(in: Array(panel.prefix(2))) != nil,
              WagerPanel(Array(panel.dropLast()) + [OCRLine(text: "60", x: 0.15, y: 0.800)]) == nil,
              Set(templates.suit.map { $0.0 }).count == 4
        else { throw Failure("自检失败。") }
        print("通过：点数和花色模板、状态去重、横幅和插屏区分、金额解析。")
        return
    }
    if args == ["--request-screen"] {
        if CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() {
            say("macOS 已报告屏幕录制权限可用。请打开镜像，再运行 ./run.sh --watch。")
        } else {
            say("请在系统提示或「隐私与安全性 → 屏幕与系统录音」中打开刚列出的终端权限。"
                + "授权后完全退出并重新打开该终端，再运行 ./run.sh --probe。")
        }
        return
    }
    if args == ["--probe"] {
        print("screen=\(CGPreflightScreenCaptureAccess()) input=\(CGPreflightPostEventAccess()) mirror=\(NSRunningApplication.runningApplications(withBundleIdentifier: mirrorID).count)")
        return
    }
    if args == ["--snapshot"] || args.first == "--learn-icon" {
        // The capture-only commands never build the AppKit templates used by
        // watch. Initialize the desktop connection on the main thread first.
        await MainActor.run { _ = NSApplication.shared }
    }
    if args == ["--snapshot"] {
        let capture = try await MirrorCapture.connect()
        print(try await saveSnapshot(capture.frame(), folder: output).path)
        return
    }
    if args.first == "--learn-switcher" {
        guard args.count == 3, let x = Int(args[1]), let y = Int(args[2]),
              (515...625).contains(x), (208...272).contains(y) else {
            throw Failure("用法：--learn-switcher X Y，坐标基于 670×1478。")
        }
        await MainActor.run { _ = NSApplication.shared }
        let capture = try await MirrorCapture.connect()
        var icon = try loadIcon(iconURL)
        icon.switcherColors = Icon.sample(try await capture.frame(), x, y, 40)
        try JSONEncoder().encode(icon).write(to: iconURL, options: .atomic)
        say("已记录切换器内的扑克图标。")
        return
    }
    if args.first == "--learn-icon" {
        let spotlight = args.last == "--spotlight"
        let args = spotlight ? Array(args.dropLast()) : args
        guard args.count == 3 || args.count == 4, let x = Int(args[1]), let y = Int(args[2]),
              (85...585).contains(x), (85...1393).contains(y),
              let size = args.count == 4 ? Int(args[3]) : 116, (70...160).contains(size)
        else { throw Failure("用法：--learn-icon X Y [SIZE]，坐标基于 670×1478。") }
        let capture = try await MirrorCapture.connect()
        let frame = try await capture.frame()
        let icon = Icon(frame: frame, x: x, y: y, size: size, spotlight: spotlight)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try JSONEncoder().encode(icon).write(to: iconURL, options: .atomic)
        say(spotlight ? "已记录聚焦建议中的扑克图标。" : "已记录主屏幕上的扑克图标。")
        return
    }

    let templates = try Templates()
    if args == ["--recover"] {
        try await activateMirror()
        let capture = try await MirrorCapture.connect()
        try await recover(capture, icon: loadIcon(iconURL))
        say("已重开扑克并确认牌桌。")
        return
    }
    if args.first == "--act" {
        guard args.count >= 2, let action = TableAction(rawValue: args[1]),
              args.count == (action == .deal ? 2 : action.isWager ? 4 : 3) else {
            throw Failure("动作参数有误，请运行 ./run.sh --help。")
        }
        let wager = action.isWager ? WagerSize(args[2]) : nil
        if action.isWager && wager == nil { throw Failure("下注金额须为 min、half、pot 或正整数。") }
        let expected = action == .deal ? nil : try JSONDecoder().decode(State.self, from: Data(args[args.count - 1].utf8))
        let icon = FileManager.default.fileExists(atPath: iconURL.path) ? try loadIcon(iconURL) : nil
        try await act(action, expected: expected, templates: templates, icon: icon, wager: wager, output: output)
        return
    }
    if args.count == 2 && args[0] == "--image" {
        let frame = try Frame(imageFile(URL(fileURLWithPath: args[1])))
        guard let state = try parse(frame, readTableText(frame), templates) else {
            throw Failure("图片中没有识别到稳定牌桌。")
        }
        try emit(state, folder: nil)
        return
    }
    let watchOptions = Set(args.dropFirst())
    let watch = args.first == "--watch" && watchOptions.isSubset(of: ["--skip-ads", "--save-snapshot"]) &&
                watchOptions.count == args.count - 1
    let skip = watch && watchOptions.contains("--skip-ads")
    var pendingSnapshot = watch && watchOptions.contains("--save-snapshot")
    guard args.isEmpty || args == ["--once"] || watch else {
        throw Failure("参数有误，运行 run.sh --help。")
    }
    let icon = skip ? try loadIcon(iconURL) : nil

    var status = WatchStatus(folder: output)
    var capture: MirrorCapture
    status.set("正在查找 iPhone 镜像窗口。")
    do { capture = try await MirrorCapture.connect() }
    catch {
        status.set(error.localizedDescription)
        throw error
    }
    status.set("已连接镜像窗口，正在读取画面。")
    var debounce = Debouncer()
    var consecutiveAds = 0
    var attemptedCurrentAd = false
    var lastRefresh = Date()
    while !Task.isCancelled {
        do {
            if Date().timeIntervalSince(lastRefresh) > 3 {
                capture = try await MirrorCapture.connect()
                lastRefresh = Date()
            }
            let frame = try await capture.frame()
            let lines = try readTableText(frame)
            if isAd(lines) {
                status.set("识别到插屏广告，正在等待牌桌。")
                consecutiveAds += 1
                _ = debounce.accept(nil)
                if let icon, consecutiveAds >= 2, !attemptedCurrentAd {
                    attemptedCurrentAd = true
                    do {
                        try await recover(capture, icon: icon)
                        say("广告已退出，已回到牌桌。")
                        try await Task.sleep(for: .seconds(1))
                    } catch { say(error.localizedDescription) }
                }
            } else {
                consecutiveAds = 0
                if pokerTitle(lines) {
                    attemptedCurrentAd = false
                }
                let state = try parse(frame, lines, templates, prior: debounce.emitted)
                if pendingSnapshot && state != nil {
                    let path = try saveSnapshot(frame, folder: output)
                    pendingSnapshot = false
                    say("已保存用于校准的牌桌截图：\(path.path)")
                }
                if args == ["--once"] {
                    guard let state else { throw Failure("当前没有识别到稳定牌桌。") }
                    try History(folder: output).append("once", state: state, button: actionButtonText(lines, state: state))
                    try emit(state, folder: output)
                    return
                }
                if let changed = debounce.accept(state) {
                    try History(folder: output).append("watch", state: changed, button: actionButtonText(lines, state: changed))
                    try emit(changed, folder: output)
                    status.set(changed.needsReview ? "已输出牌局，部分牌面或金额待确认。" : "正在输出牌局变化。")
                } else if state == nil {
                    if pokerTitle(lines) {
                        status.set("已识别牌桌，等待发牌或动画结束。")
                    } else {
                        status.set("已取得镜像画面，但没认出牌桌。请保持游戏打开。需要诊断时运行 ./run.sh --snapshot。")
                    }
                }
            }
            if args == ["--once"] { throw Failure("当前是插屏广告。") }
            try await Task.sleep(for: .milliseconds(220))
        } catch {
            if args == ["--once"] { throw error }
            status.set(error.localizedDescription)
            _ = debounce.accept(nil)
            try await Task.sleep(for: .seconds(2))
        }
    }
}

do {
    try await run()
} catch {
    say(error.localizedDescription)
    exit(1)
}
