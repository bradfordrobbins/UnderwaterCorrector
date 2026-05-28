//
//  FilterPreset.swift
//  UnderwaterCorrector
//
//  Save and load filter presets
//

import Foundation

struct FilterPreset: Identifiable, Codable {
    let id: UUID
    var name: String
    var parameters: FilterParameters
    let createdDate: Date
    
    init(name: String, parameters: FilterParameters) {
        self.id = UUID()
        self.name = name
        self.parameters = parameters
        self.createdDate = Date()
    }
}

class PresetManager {
    static let shared = PresetManager()
    private let userDefaults = UserDefaults.standard
    private let presetsKey = "savedFilterPresets"
    
    func savePreset(_ preset: FilterPreset) {
        var presets = loadPresets()
        if let index = presets.firstIndex(where: { $0.id == preset.id }) {
            presets[index] = preset
        } else {
            presets.append(preset)
        }
        savePresets(presets)
    }
    
    func loadPresets() -> [FilterPreset] {
        guard let data = userDefaults.data(forKey: presetsKey),
              let presets = try? JSONDecoder().decode([FilterPreset].self, from: data) else {
            return defaultPresets()
        }
        return presets
    }
    
    func deletePreset(_ preset: FilterPreset) {
        var presets = loadPresets()
        presets.removeAll { $0.id == preset.id }
        savePresets(presets)
    }
    
    private func savePresets(_ presets: [FilterPreset]) {
        if let data = try? JSONEncoder().encode(presets) {
            userDefaults.set(data, forKey: presetsKey)
        }
    }
    
    private func defaultPresets() -> [FilterPreset] {
        return [
            FilterPreset(name: "Default", parameters: FilterParameters.default),
            FilterPreset(name: "Strong Correction", parameters: FilterParameters(
                redMultiplier: 2.0,
                greenMultiplier: 1.2,
                blueMultiplier: 0.8,
                autoStrength: 75.0,
                depthStrength: 75.0
            )),
            FilterPreset(name: "Subtle Correction", parameters: FilterParameters(
                redMultiplier: 1.5,
                greenMultiplier: 1.05,
                blueMultiplier: 0.95,
                autoStrength: 30.0,
                depthStrength: 30.0
            ))
        ]
    }
}


