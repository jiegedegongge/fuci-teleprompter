//
//  TeleprompterApp.swift
//  浮词提词器 · App 入口
//

import SwiftUI

@main
struct TeleprompterApp: App {
    @StateObject private var scripts: ScriptStore
    @StateObject private var settings: SettingsStore
    @StateObject private var speech: SpeechManager

    init() {
        let scripts = ScriptStore()
        let settings = SettingsStore()
        let speech = SpeechManager()
        _scripts = StateObject(wrappedValue: scripts)
        _settings = StateObject(wrappedValue: settings)
        _speech = StateObject(wrappedValue: speech)
    }

    var body: some Scene {
        WindowGroup {
            ScriptListView()
                .environmentObject(scripts)
                .environmentObject(settings)
                .environmentObject(speech)
        }
    }
}
