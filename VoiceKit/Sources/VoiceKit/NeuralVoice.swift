import Foundation

/// Only identifiers in this list can request a voice asset. Decks and
/// imported files can't choose a model, a path, or a download location.
public enum NeuralVoice: String, CaseIterable, Sendable, Identifiable {
    case heart = "af_heart"
    case michael = "am_michael"
    case dora = "ef_dora"
    case alex = "em_alex"
    case siwis = "ff_siwis"

    public var id: String { "kokoro." + rawValue }
    public var name: String {
        switch self {
        case .heart: "Heart"
        case .michael: "Michael"
        case .dora: "Dora"
        case .alex: "Alex"
        case .siwis: "Siwis"
        }
    }
    public var pack: VoicePack {
        switch self {
        case .heart, .michael: .english
        case .dora, .alex: .spanish
        case .siwis: .french
        }
    }
    public static func selected(_ identifier: String?, language: String) -> Self? {
        allCases.first { $0.id == identifier && $0.pack.rawValue == language }
    }
}

public enum VoicePack: String, CaseIterable, Sendable {
    case english = "en"
    case spanish = "es"
    case french = "fr"

    public var voices: [NeuralVoice] { NeuralVoice.allCases.filter { $0.pack == self } }
    public var primary: NeuralVoice {
        switch self {
        case .english: .heart
        case .spanish: .dora
        case .french: .siwis
        }
    }

    /// The compiled English acoustic model is shared across all three
    /// languages. Actual sizes vary slightly with the Core ML compiler.
    public func estimatedMegabytes(sharingModel: Bool) -> Int {
        let extra =
            switch self {
            case .english: 16
            case .spanish: 5
            case .french: 100
            }
        return extra + (sharingModel ? 0 : 236)
    }
}
