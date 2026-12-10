import SwiftUI

@main
struct TrocaAirPodsApp: App {
    var body: some Scene {
        WindowGroup { Tela() }
    }
}

struct Tela: View {
    @Bindable private var vigia = Vigia.shared
    @State private var teste: String?
    @State private var testando = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 14) {
                        Image(systemName: icone)
                            .font(.system(size: 30))
                            .foregroundStyle(cor)
                            .frame(width: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(titulo).font(.headline)
                            Text(detalhe).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                    if let aviso = vigia.aviso {
                        Label(aviso, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }

                Section {
                    Toggle("Troca automática", isOn: $vigia.ativa)
                } footer: {
                    Text("Quando o AirPods está no notebook e algo começa a tocar no iPhone, o fone vem para cá. A vigia só fica ligada nesse intervalo.")
                }

                Section("Notebook (Tailscale)") {
                    TextField("http://100.x.x.x:8765", text: $vigia.endereco)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Chave (Bearer …)", text: $vigia.chave)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button {
                        Task { await testar() }
                    } label: {
                        HStack {
                            Text("Testar conexão")
                            Spacer()
                            if testando { ProgressView() } else if let teste { Text(teste).foregroundStyle(.secondary) }
                        }
                    }
                    .disabled(testando)
                }

                Section {
                    Button("Puxar o AirPods agora") { Task { await vigia.soltar() } }
                    if vigia.estado == .vigiando {
                        Button("Parar de vigiar", role: .destructive) { vigia.desarmar() }
                    } else {
                        Button("Vigiar agora") { Task { await vigia.armar() } }
                    }
                }
            }
            .navigationTitle("Troca AirPods")
            .task { Vigia.pedirPermissaoDeNotificacao() }
        }
    }

    private var titulo: String {
        switch vigia.estado {
        case .desligada: return vigia.ativa ? "Em espera" : "Desligada"
        case .verificando: return "Conferindo o notebook…"
        case .vigiando: return "Vigiando o áudio"
        }
    }

    private var detalhe: String {
        if vigia.estado != .vigiando, let quando = vigia.ultimaTroca {
            return "Última troca: \(quando.formatted(.relative(presentation: .named)))"
        }
        switch vigia.estado {
        case .vigiando: return "O fone está no notebook"
        default:
            if let quando = vigia.ultimaVigia {
                return "Última vigia: \(quando.formatted(.relative(presentation: .named)))"
            }
            return "Sem gasto de bateria"
        }
    }

    private var icone: String {
        vigia.estado == .vigiando ? "waveform.badge.magnifyingglass" : "airpods.pro"
    }

    private var cor: Color {
        vigia.estado == .vigiando ? .green : .secondary
    }

    private func testar() async {
        testando = true
        defer { testando = false }
        switch await vigia.foneNoNotebook() {
        case .some(true): teste = "OK · fone no notebook"
        case .some(false): teste = "OK · fone fora do notebook"
        case .none: teste = "Sem resposta"
        }
    }
}
