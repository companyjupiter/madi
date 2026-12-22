import Foundation

// Label helpers need this type; summary policy never reads the UI language.
enum UILanguage {
    case en, ko, ja
    func callAsFunction(_ ko: String, _ en: String) -> String { self == .ko ? ko : en }
}

@main struct SummaryOracle {
    static func main() throws {
        let inputs = try JSONDecoder().decode([String].self, from: FileHandle.standardInput.readDataToEndOfFile())
        let modes: [MeetingMode] = [.general, .oneOnOne, .standup, .interview, .lecture]
        let templates: [SummaryTemplate] = [.meeting, .lecture, .interview]
        let result: [String: Any] = [
            "modes": modes.map { [$0.defaultSummaryTemplate.rawValue, $0.config.summaryPromptSuffix] },
            "prompts": templates.map { [$0.finalPrompt(transcript: "{t}", styleSuffix: "{s}"), $0.condensePrompt(chunk: "{t}")] },
            "replies": inputs.map { [SummaryReplySanitizer.sanitize($0), SummaryReplySanitizer.sanitize($0, headMarker: "■")] },
        ]
        FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]))
    }
}
