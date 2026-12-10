import AVFoundation
import Foundation
import Observation
import UserNotifications

/// Puxa o AirPods do notebook para o iPhone quando algo começa a tocar aqui.
///
/// Para gastar o mínimo de bateria, só fica ligada enquanto o fone está no notebook:
/// uma automação do Atalhos ("AirPods desconectou") chama `armar()`, e ela se desliga
/// sozinha quando o fone chega no iPhone ou o notebook diz que não está mais com ele.
/// Enquanto ligada, mantém uma sessão de áudio mínima (silêncio misturado aos outros
/// sons, que é o que o iOS exige para o app continuar rodando) e lê uma vez por
/// segundo se outro app começou a tocar. Rede só no momento da troca.
@MainActor @Observable
final class Vigia {
    static let shared = Vigia()

    enum Estado: Equatable {
        case desligada
        case verificando
        case vigiando
    }

    private(set) var estado: Estado = .desligada
    private(set) var ultimaTroca: Date?
    private(set) var ultimaVigia: Date?
    private(set) var aviso: String?

    var endereco: String { didSet { defaults.set(endereco, forKey: "endereco") } }
    var chave: String { didSet { defaults.set(chave, forKey: "chave") } }
    var ativa: Bool {
        didSet {
            defaults.set(ativa, forKey: "ativa")
            if !ativa { desarmar() }
        }
    }

    private let defaults = UserDefaults.standard
    private var player: AVAudioPlayer?
    private var leitura: Timer?
    private var conferencia: Timer?
    private var tocavaAntes = false
    private var observadores: [NSObjectProtocol] = []

    private init() {
        endereco = defaults.string(forKey: "endereco") ?? ""
        chave = defaults.string(forKey: "chave") ?? ""
        ativa = defaults.object(forKey: "ativa") as? Bool ?? true
        let central = NotificationCenter.default
        observadores.append(central.addObserver(forName: AVAudioSession.routeChangeNotification,
                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rotaMudou() }
        })
        observadores.append(central.addObserver(forName: AVAudioSession.interruptionNotification,
                                                object: nil, queue: .main) { [weak self] nota in
            let tipo = (nota.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            MainActor.assumeIsolated {
                // depois de uma ligação, por exemplo, retoma o silêncio se ainda estiver vigiando
                if tipo == .ended, self?.estado == .vigiando { self?.player?.play() }
            }
        })
    }

    /// O fone está tocando no iPhone agora?
    var foneNoIPhone: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains {
            [.bluetoothA2DP, .bluetoothHFP, .bluetoothLE].contains($0.portType)
        }
    }

    // MARK: - Liga e desliga

    func armar() async {
        guard ativa, !chave.isEmpty, estado == .desligada, !foneNoIPhone else { return }
        estado = .verificando
        ultimaVigia = Date()
        // o iOS só deixa começar áudio em segundo plano logo no início da ação do
        // Atalhos: liga já e só depois confere com o notebook
        guard ligarAudio() else { return }
        // o notebook pode levar vários segundos para terminar de conectar o fone
        for tentativa in 0..<15 {
            if estado != .verificando { return }  // desarmada no meio do caminho
            if await foneNoNotebook() == true {
                comecarLeitura()
                return
            }
            if tentativa < 14 { try? await Task.sleep(for: .seconds(2)) }
        }
        desarmar()
    }

    func desarmar() {
        leitura?.invalidate()
        conferencia?.invalidate()
        leitura = nil
        conferencia = nil
        player?.stop()
        player = nil
        if estado != .desligada {
            try? AVAudioSession.sharedInstance().setActive(false)
        }
        estado = .desligada
    }

    /// Sessão de áudio mínima que mantém o app rodando em segundo plano.
    private func ligarAudio() -> Bool {
        let sessao = AVAudioSession.sharedInstance()
        do {
            // misturado: nunca interrompe nem abaixa o que estiver tocando
            try sessao.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            // pede o mínimo de trabalho ao hardware de áudio (o iOS ajusta ao que der)
            try? sessao.setPreferredSampleRate(8000)
            try? sessao.setPreferredIOBufferDuration(0.5)
            try sessao.setActive(true)
            let silencio = try AVAudioPlayer(data: Self.silencio)
            silencio.numberOfLoops = -1
            silencio.volume = 0
            silencio.play()
            player = silencio
            return true
        } catch {
            aviso = "Não consegui ligar o áudio: \(error.localizedDescription)"
            estado = .desligada
            return false
        }
    }

    private func comecarLeitura() {
        let sessao = AVAudioSession.sharedInstance()
        tocavaAntes = sessao.secondaryAudioShouldBeSilencedHint
        estado = .vigiando
        aviso = nil

        // uma leitura por segundo, com folga para o iOS agrupar com outras tarefas
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.ler() }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        leitura = timer

        // se o fone foi guardado na caixinha, o notebook avisa e a vigia se desliga
        let confere = Timer(timeInterval: 300, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.conferir() }
        }
        confere.tolerance = 60
        RunLoop.main.add(confere, forMode: .common)
        conferencia = confere
    }

    private func conferir() {
        Task {
            if await foneNoNotebook() == false { desarmar() }
        }
    }

    private func ler() {
        // verdadeiro quando outro app toca áudio "principal" (música, vídeo, áudio do WhatsApp)
        let tocando = AVAudioSession.sharedInstance().secondaryAudioShouldBeSilencedHint
        if tocando && !tocavaAntes && !foneNoIPhone {
            Task { await soltar() }
        }
        tocavaAntes = tocando
    }

    private func rotaMudou() {
        if foneNoIPhone && estado != .desligada {
            desarmar()  // o fone chegou: nada mais a fazer
        }
    }

    // MARK: - Notebook

    /// Pede ao notebook para soltar o fone; o iPhone pega em seguida.
    func soltar() async {
        guard let resposta = await pedir("soltar", metodo: "POST") else { return }
        if resposta["ok"] as? Bool == true {
            ultimaTroca = Date()
            avisarTroca()
        }
    }

    /// Notificação silenciosa que dispara a automação "Definir Destino da Reprodução"
    /// do Atalhos: é ela que faz o iPhone pegar o fone na hora (o iOS não deixa um app
    /// escolher a saída de áudio sozinho). Some depois de alguns segundos.
    private func avisarTroca() {
        let conteudo = UNMutableNotificationContent()
        conteudo.title = "Trazendo o AirPods"
        conteudo.body = "O notebook soltou o fone."
        conteudo.interruptionLevel = .passive
        let id = "troca-airpods"
        let central = UNUserNotificationCenter.current()
        central.add(UNNotificationRequest(identifier: id, content: conteudo, trigger: nil))
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
            central.removeDeliveredNotifications(withIdentifiers: [id])
        }
    }

    static func pedirPermissaoDeNotificacao() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
    }

    /// nil quando o notebook não respondeu.
    func foneNoNotebook() async -> Bool? {
        guard let resposta = await pedir("estado", metodo: "GET") else { return nil }
        return resposta["conectado_no_notebook"] as? Bool
    }

    private func pedir(_ caminho: String, metodo: String) async -> [String: Any]? {
        let base = endereco.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "/soltar", with: "")
        guard let url = URL(string: base)?.appendingPathComponent(caminho) else {
            aviso = "Endereço inválido"
            return nil
        }
        var pedido = URLRequest(url: url, timeoutInterval: 5)
        pedido.httpMethod = metodo
        let token = chave.hasPrefix("Bearer ") ? chave : "Bearer \(chave)"
        pedido.setValue(token, forHTTPHeaderField: "Authorization")
        do {
            let (dados, http) = try await URLSession.shared.data(for: pedido)
            if (http as? HTTPURLResponse)?.statusCode == 401 {
                aviso = "Chave errada"
                return nil
            }
            aviso = nil
            return try JSONSerialization.jsonObject(with: dados) as? [String: Any]
        } catch {
            aviso = "Notebook fora de alcance (Tailscale ligado?)"
            return nil
        }
    }

    // MARK: - Silêncio

    /// 1 s de silêncio em WAV, 8 kHz mono: o menor arquivo que o player aceita tocar em loop.
    private static let silencio: Data = {
        let taxa: UInt32 = 8000
        let amostras = Data(count: Int(taxa) * 2)
        var wav = Data()
        func le<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { wav.append(contentsOf: $0) } }
        wav.append(contentsOf: Array("RIFF".utf8)); le(UInt32(36 + amostras.count))
        wav.append(contentsOf: Array("WAVEfmt ".utf8)); le(UInt32(16)); le(UInt16(1)); le(UInt16(1))
        le(taxa); le(taxa * 2); le(UInt16(2)); le(UInt16(16))
        wav.append(contentsOf: Array("data".utf8)); le(UInt32(amostras.count))
        wav.append(amostras)
        return wav
    }()
}
