import Foundation

/// Deliberately independent of the live viewfinder's quick composition estimate.
/// All suggestions come from the same presets used for capture and regrading.
extension PhotoScene {
    var suggestedFilms: [FilmPreset] {
        let identifiers: [String]
        switch self {
        case .portrait: identifiers = ["doka_portrait", "kodak_portra"]
        case .landscape: identifiers = ["fuji_chrome", "agfa_vista"]
        case .food: identifiers = ["kodak_gold", "kodak_portra"]
        case .night: identifiers = ["cinestill_800t", "ilford_hp5"]
        case .unknown: identifiers = ["kodak_portra"]
        }
        return identifiers.compactMap { id in FilmPreset.all.first { $0.id == id } }
    }
}
