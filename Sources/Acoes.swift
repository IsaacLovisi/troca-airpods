import AppIntents

/// Chamada pela automação "AirPods desconectou" do Atalhos. É do tipo que pode
/// começar áudio em segundo plano, então roda sem abrir o app.
struct VigiarIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Vigiar áudio do iPhone"
    static var description = IntentDescription(
        "Enquanto o AirPods está no notebook, puxa o fone para o iPhone assim que algo começar a tocar aqui.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        await Vigia.shared.armar()
        return .result()
    }
}

struct PararIntent: AppIntent {
    static var title: LocalizedStringResource = "Parar de vigiar o áudio"
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        Vigia.shared.desarmar()
        return .result()
    }
}

/// Puxar o fone na hora, sem esperar tocar nada (Toque nas Costas, botão de Ação…).
struct PuxarIntent: AppIntent {
    static var title: LocalizedStringResource = "Puxar o AirPods para o iPhone"
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        await Vigia.shared.soltar()
        return .result()
    }
}

struct AtalhosDoApp: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PuxarIntent(),
                    phrases: ["Puxar o AirPods com \(.applicationName)"],
                    shortTitle: "Puxar o AirPods",
                    systemImageName: "airpods.pro")
        AppShortcut(intent: VigiarIntent(),
                    phrases: ["Vigiar o áudio com \(.applicationName)"],
                    shortTitle: "Vigiar áudio",
                    systemImageName: "waveform")
    }
}
