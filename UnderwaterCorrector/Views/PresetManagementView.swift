//
//  PresetManagementView.swift
//  UnderwaterCorrector
//
//  Save, load, and manage filter presets
//

import SwiftUI

struct PresetManagementView: View {
    @State private var presets: [FilterPreset] = []
    @State private var selectedPreset: FilterPreset?
    @Binding var parameters: FilterParameters
    @State private var showingSaveDialog = false
    @State private var newPresetName = ""
    @Environment(\.dismiss) var dismiss
    
    var body: some View {
        NavigationStack {
            List {
                Section("Saved Presets") {
                    ForEach(presets) { preset in
                        Button(action: {
                            loadPreset(preset)
                        }) {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(preset.name)
                                        .foregroundColor(.primary)
                                    Text(preset.createdDate, style: .date)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                if selectedPreset?.id == preset.id {
                                    Image(systemName: "checkmark")
                                        .foregroundColor(.blue)
                                }
                            }
                        }
                    }
                    .onDelete(perform: deletePresets)
                }
            }
            .navigationTitle("Filter Presets")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(action: {
                        showingSaveDialog = true
                    }) {
                        Label("Save", systemImage: "plus")
                    }
                }
            }
            .alert("Save Preset", isPresented: $showingSaveDialog) {
                TextField("Preset Name", text: $newPresetName)
                Button("Save") {
                    saveCurrentPreset()
                }
                Button("Cancel", role: .cancel) {
                    newPresetName = ""
                }
            } message: {
                Text("Enter a name for this filter preset")
            }
            .onAppear {
                loadPresets()
            }
        }
    }
    
    private func loadPresets() {
        presets = PresetManager.shared.loadPresets()
    }
    
    private func loadPreset(_ preset: FilterPreset) {
        parameters = preset.parameters
        selectedPreset = preset
        dismiss()
    }
    
    private func saveCurrentPreset() {
        guard !newPresetName.isEmpty else { return }
        
        let preset = FilterPreset(name: newPresetName, parameters: parameters)
        PresetManager.shared.savePreset(preset)
        newPresetName = ""
        loadPresets()
    }
    
    private func deletePresets(at offsets: IndexSet) {
        for index in offsets {
            PresetManager.shared.deletePreset(presets[index])
        }
        loadPresets()
    }
}

