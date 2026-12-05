import UIKit
import Vision

public struct MushroomOcrResult {
    public var mushroomName: String
    public var days: Int
    public var hours: Int
    public var minutes: Int
    public var seconds: Int
    public var totalMillis: Int64
    public var landmark: String
    public var rawText: String
    public var didSucceed: Bool
    public var errorMessage: String?

    public init(
        mushroomName: String = "活動蘑菇",
        days: Int = 0,
        hours: Int = 0,
        minutes: Int = 0,
        seconds: Int = 0,
        totalMillis: Int64 = 0,
        landmark: String = "",
        rawText: String = "",
        didSucceed: Bool = false,
        errorMessage: String? = nil
    ) {
        self.mushroomName = mushroomName
        self.days = days
        self.hours = hours
        self.minutes = minutes
        self.seconds = seconds
        self.totalMillis = totalMillis
        self.landmark = landmark
        self.rawText = rawText
        self.didSucceed = didSucceed
        self.errorMessage = errorMessage
    }
}

public struct OcrRecognizedLine {
    public let text: String
    public let boundingBox: CGRect // normalized [0, 1], lower-left origin in Vision
}

public enum MushroomOcrEngine {
    private static let nonAlphaNumRegex = try? NSRegularExpression(pattern: "[^\\u4e00-\\u9fa5a-zA-Z0-9]")
    private static let dayRegex = try? NSRegularExpression(pattern: "(\\d+)\\s*[日天]")
    private static let hourRegex = try? NSRegularExpression(pattern: "(\\d+)\\s*(?:小時|時)")
    private static let minRegex = try? NSRegularExpression(pattern: "(\\d+)\\s*分(?:鐘)?")
    private static let secRegex = try? NSRegularExpression(pattern: "(\\d+)\\s*秒")

    /// 使用 Apple Vision 框架對圖片進行繁體中文高精度 OCR 辨識
    public static func recognize(image: UIImage, completion: @escaping (MushroomOcrResult) -> Void) {
        guard let cgImage = extractCGImage(from: image) else {
            completion(MushroomOcrResult(didSucceed: false, errorMessage: "無法讀取圖片影像資料"))
            return
        }

        let request = VNRecognizeTextRequest { request, error in
            if let error {
                completion(MushroomOcrResult(didSucceed: false, errorMessage: error.localizedDescription))
                return
            }
            guard let observations = request.results as? [VNRecognizedTextObservation] else {
                completion(MushroomOcrResult(didSucceed: false, errorMessage: "無法取得 OCR 辨識結果"))
                return
            }

            var recognizedLines: [OcrRecognizedLine] = []
            var fullTextList: [String] = []

            for obs in observations {
                guard let candidate = obs.topCandidates(1).first else { continue }
                recognizedLines.append(OcrRecognizedLine(text: candidate.string, boundingBox: obs.boundingBox))
                fullTextList.append(candidate.string)
            }

            let rawText = fullTextList.joined(separator: "\n")
            let landmark = parseLandmark(lines: recognizedLines)
            let mushroomName = parseMushroomName(lines: recognizedLines, rawText: rawText)
            let timeRes = parseRemainingTime(lines: recognizedLines, rawText: rawText)

            let hasMeaningfulContent = !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let result = MushroomOcrResult(
                mushroomName: mushroomName,
                days: timeRes.days,
                hours: timeRes.hours,
                minutes: timeRes.minutes,
                seconds: timeRes.seconds,
                totalMillis: timeRes.totalMillis,
                landmark: landmark,
                rawText: rawText,
                didSucceed: hasMeaningfulContent,
                errorMessage: hasMeaningfulContent ? nil : "圖片中未偵測到可辨識的蘑菇或倒數文字"
            )

            completion(result)
        }

        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hant", "zh-Hans", "en-US"]
        request.usesLanguageCorrection = true

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try handler.perform([request])
            } catch {
                completion(MushroomOcrResult(didSucceed: false, errorMessage: error.localizedDescription))
            }
        }
    }

    private static func extractCGImage(from image: UIImage) -> CGImage? {
        if let cg = image.cgImage { return cg }
        if let ci = image.ciImage {
            let ctx = CIContext()
            return ctx.createCGImage(ci, from: ci.extent)
        }
        return nil
    }

    // MARK: - 蘑菇種類解析
    private static func parseMushroomName(lines: [OcrRecognizedLine], rawText: String) -> String {
        // 優先找「整行長度適中且明確出現蘑菇名」的行，避免誤把「某某菇園地標」抓進來
        for line in lines {
            let t = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.contains("蘑菇") && t.count <= 20 {
                let normalized = normalizeMushroomText(t)
                if !normalized.isEmpty {
                    return normalized
                }
            }
        }

        // 先行比對多字元活動詞彙與「大小+元素」組合，避免單字「大」「小」「火」「藍」誤中地標
        if rawText.contains("萬聖節") { return normalizeMushroomText("萬聖節") }
        if rawText.contains("活動蘑菇") || rawText.contains("神秘蘑菇") { return normalizeMushroomText("活動蘑菇") }

        let knownElements = ["水晶", "火", "水", "電", "毒", "冰", "藍", "紅", "黃", "灰", "白", "粉", "紫"]
        let knownSizes = ["巨大", "一般", "大", "小"]
        let presentSizes = knownSizes.filter { rawText.contains($0) }

        for size in presentSizes {
            for elem in knownElements {
                if rawText.contains("\(size)\(elem)") || rawText.contains("\(size)的\(elem)") {
                    return normalizeMushroomText("\(size)\(elem)")
                }
            }
        }

        for elem in knownElements {
            if rawText.contains("\(elem)色蘑菇") || rawText.contains("\(elem)蘑菇") || rawText.contains("\(elem)菇") {
                return normalizeMushroomText(elem)
            }
        }

        return "活動蘑菇"
    }

    private static func normalizeMushroomText(_ text: String) -> String {
        var clean: String
        if let regex = nonAlphaNumRegex {
            let ns = text as NSString
            clean = regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        } else {
            clean = text
        }
        if clean.hasSuffix("的") {
            clean = String(clean.dropLast())
        }

        let isHalloween = clean.contains("萬聖節")
        let isGiant = clean.contains("巨大")
        let isLarge = !isGiant && clean.contains("大")
        let isNormal = clean.contains("一般")
        let isSmall = clean.contains("小")

        if isHalloween || clean.contains("活動") {
            let sizePrefix: String
            if isGiant { sizePrefix = "巨大" }
            else if isLarge { sizePrefix = "大" }
            else if isSmall { sizePrefix = "小" }
            else if isNormal { sizePrefix = "一般" }
            else { sizePrefix = "" }

            return isHalloween ? "\(sizePrefix)活動蘑菇 (萬聖節)" : "\(sizePrefix)活動蘑菇"
        }

        if !clean.hasSuffix("蘑菇") {
            if clean.hasSuffix("菇") {
                clean = String(clean.dropLast()) + "蘑菇"
            } else {
                clean += "蘑菇"
            }
        }
        return clean
    }

    // MARK: - 剩餘時間解析
    private struct RemainingTimeResult {
        var days: Int = 0
        var hours: Int = 0
        var minutes: Int = 0
        var seconds: Int = 0
        var totalMillis: Int64 = 0
    }

    private static func parseRemainingTime(lines: [OcrRecognizedLine], rawText: String) -> RemainingTimeResult {
        var candidates: [String] = []
        var seen = Set<String>()

        func appendCandidate(_ s: String) {
            if seen.insert(s).inserted {
                candidates.append(s)
            }
        }

        for line in lines {
            let t = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.contains("剩下") || t.contains("剩餘") {
                appendCandidate(t)
            }
        }

        for line in lines {
            let t = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.contains("小時") || t.contains("日") || t.contains("天") || t.contains("分") || t.contains("秒") {
                appendCandidate(t)
            }
        }

        appendCandidate(rawText)

        for candidate in candidates {
            let parsed = extractTimeFromText(candidate)
            if parsed.totalMillis > 0 {
                return parsed
            }
        }

        return RemainingTimeResult()
    }

    private static func extractTimeFromText(_ text: String) -> RemainingTimeResult {
        let days = Int(firstMatch(regex: dayRegex, in: text) ?? "") ?? 0
        let hours = Int(firstMatch(regex: hourRegex, in: text) ?? "") ?? 0
        let minutes = Int(firstMatch(regex: minRegex, in: text) ?? "") ?? 0
        let seconds = Int(firstMatch(regex: secRegex, in: text) ?? "") ?? 0

        let totalSec = Int64(days) * 86400 + Int64(hours) * 3600 + Int64(minutes) * 60 + Int64(seconds)
        return RemainingTimeResult(
            days: days,
            hours: hours,
            minutes: minutes,
            seconds: seconds,
            totalMillis: totalSec * 1000
        )
    }

    private static func firstMatch(regex: NSRegularExpression?, in text: String) -> String? {
        guard let regex else { return nil }
        let ns = text as NSString
        guard let m = regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 2 else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    // MARK: - 頂部地標解析 (畫面高度 8% ~ 32% 處)
    private static func parseLandmark(lines: [OcrRecognizedLine]) -> String {
        let topLines = lines.filter { line in
            let centerY = line.boundingBox.midY
            return centerY >= 0.65 && centerY <= 0.95
        }

        let ignoreWords = [
            "蘑菇", "剩下", "剩餘", "挑戰", "戰鬥", "加入", "邀請", "隊伍",
            "等級", "力量", "返回", "關閉", "時間", "總分", "戰力"
        ]

        for line in topLines {
            let t = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.count >= 2 && !ignoreWords.contains(where: { t.contains($0) }) {
                if !t.allSatisfy({ $0.isNumber || $0 == ":" || $0.isWhitespace }) {
                    return t
                }
            }
        }

        return ""
    }
}
