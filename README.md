# Troca AirPods

Troca automática do AirPods entre **iPhone e um computador Linux**, nos dois sentidos, parecida com a da Apple entre iPhone e Mac:

- **Deu Play no computador** → o AirPods vem para o computador.
- **Começou a tocar algo no iPhone** (Spotify, YouTube, áudio do WhatsApp, qualquer app) → o computador solta o AirPods e ele vai para o iPhone.

A troca da Apple funciona pelo iCloud, que o Linux não tem. Aqui, o iPhone e o computador conversam pelo [Tailscale](https://tailscale.com): funciona em casa, na rua, no 4G, sem abrir nada para a internet.

*English summary at the end.*

## Como funciona

```
 iPhone (app Troca AirPods)                     Computador Linux (troca-airpods.py)
 ───────────────────────────                    ───────────────────────────────────
 algo começou a tocar aqui ──── POST /soltar ──▶ pausa o que toca aqui e desconecta
 e o fone está no computador    (via Tailscale)  o AirPods; o iPhone pega em seguida

                                                 deu Play aqui (MPRIS) ─▶ conecta o
                                                 AirPods (o iPhone solta sozinho)
```

### Bateria do iPhone

O iOS não acorda nenhum app quando outro começa a tocar. Para perceber, o app precisa de uma sessão de áudio ativa, então ele **só fica ligado enquanto o AirPods está no computador**:

1. Uma automação do Atalhos ("AirPods desconectou") chama a ação **Vigiar áudio do iPhone**, que roda em segundo plano sem abrir o app. Antes de ligar, ela confirma com o computador que o fone está mesmo lá.
2. Enquanto vigia, o app mantém uma sessão de áudio **exclusiva** tocando silêncio, com a menor taxa de amostragem e o maior buffer que o iOS permite. Quando qualquer outro app começa a tocar, o iOS interrompe essa sessão e avisa o app na hora, mesmo em segundo plano. Esse aviso é o gatilho da troca, então não há nenhuma leitura periódica. A sessão só liga quando o fone acabou de sair do iPhone, momento em que o iOS já pausou o que tocava, então ela não interrompe nada seu.
3. Na troca, o app pede o fone ao computador e mostra uma notificação silenciosa, que some em 8 s. Uma automação do Atalhos ("quando receber notificação do Troca AirPods") roda **Definir Destino da Reprodução → AirPods**, e é isso que faz o iPhone pegar o fone na hora, porque o iOS não deixa um app escolher a saída de áudio sozinho. Assim que o AirPods chega no iPhone, o app desliga tudo e é suspenso. A cada 5 minutos ele também confere com o computador e desliga se o fone foi guardado na caixinha.

## O que você precisa

- iPhone com iOS 17 ou mais novo
- Computador Linux com BlueZ (Bluetooth), PipeWire ou PulseAudio, Python 3 e PyGObject
- [Tailscale](https://tailscale.com) no iPhone e no computador, na mesma conta
- Para instalar o app sem Mac: [xtool](https://github.com/xtool-org/xtool), um Apple ID (o gratuito serve) e um cabo USB

## 1. Computador (Linux)

```sh
mkdir -p ~/.local/bin ~/.config/systemd/user
curl -fsSL https://raw.githubusercontent.com/IsaacLovisi/troca-airpods/main/linux/troca-airpods.py -o ~/.local/bin/troca-airpods.py
curl -fsSL https://raw.githubusercontent.com/IsaacLovisi/troca-airpods/main/linux/troca-airpods.service -o ~/.config/systemd/user/troca-airpods.service
systemctl --user enable --now troca-airpods

python3 ~/.local/bin/troca-airpods.py --mostrar-chave   # endereço e chave para o iPhone
```

O servidor escuta **só no IP do Tailscale** (porta 8765) e exige a chave, que fica em `~/.config/troca-airpods/config.json`. Nesse arquivo também dá para escolher o AirPods pelo MAC (`"device"`), a porta e a interface.

O que ele faz:

- **Play em qualquer player com MPRIS** (Firefox, Chrome, Spotify, mpv…) → conecta o AirPods. Enquanto o fone chega (uns 3 s), a saída atual fica muda e depois volta exatamente como estava, para o som não escapar no alto-falante.
- **O AirPods saiu do computador** (o iPhone pegou, a caixinha foi fechada) → pausa o que estava tocando, como o iPhone faz.

API (todas as rotas pedem `Authorization: Bearer <chave>`):

| Rota | O que faz |
| --- | --- |
| `POST /soltar` | pausa os players e desconecta o AirPods |
| `POST /pegar` | conecta o AirPods no computador |
| `GET /estado` | `{"ok": true, "conectado_no_notebook": true/false}` |

## 2. iPhone

### Instalar o app

Cada versão do código é compilada pelo GitHub Actions num Mac, com o Xcode. O `.ipa` gerado não tem assinatura, e o xtool assina com o seu Apple ID na hora de instalar:

```sh
# baixa o .ipa da última Release
curl -fLO https://github.com/IsaacLovisi/troca-airpods/releases/latest/download/TrocaAirPods.ipa

# uma vez só: login no Apple ID (a senha vai só para a Apple)
xtool auth login

# iPhone no cabo, desbloqueado, "Confiar neste computador"
xtool install TrocaAirPods.ipa
```

Na primeira vez, o iPhone pede para confiar no desenvolvedor: **Ajustes → Geral → VPN e Gerenciamento de Dispositivos → [seu Apple ID] → Confiar**. Se o iOS pedir, ative o **Modo de Desenvolvedor** em Ajustes → Privacidade e Segurança.

> Com Apple ID gratuito, a assinatura vale **7 dias** (com a conta de desenvolvedor paga, 1 ano). Para não precisar lembrar, use o `linux/troca-airpods-renovar.sh` como serviço: ele guarda quando o app foi instalado, avisa no computador a partir do 5º dia e, assim que o iPhone é plugado e confiado, baixa a última Release e reinstala sozinho.
>
> ```sh
> curl -fsSL https://raw.githubusercontent.com/IsaacLovisi/troca-airpods/main/linux/troca-airpods-renovar.sh -o ~/.local/bin/troca-airpods-renovar.sh
> chmod +x ~/.local/bin/troca-airpods-renovar.sh
> systemd-run --user --unit troca-airpods-renovar ~/.local/bin/troca-airpods-renovar.sh   # ou crie um serviço permanente
> ```

### Configurar

1. Abra o **Troca AirPods**, cole o **endereço** e a **chave** que o `--mostrar-chave` mostrou e toque em **Testar conexão**.
2. No app **Atalhos**, crie duas automações. No iOS 27 dá para pedir à Apple Intelligence em **Novo Atalho → Descrever um Atalho**, e depois conferir:
   - *"Quando o AirPods Pro de <nome> desconectar do iPhone, execute a ação Vigiar áudio do iPhone do app Troca AirPods, sem pedir confirmação."*
   - *"Quando eu receber uma notificação do app Troca AirPods, defina o destino da reprodução para AirPods Pro de <nome>, sem pedir confirmação."*
3. Em **Ajustes → Bluetooth → (i) do AirPods → Conectar a Este iPhone**, deixe em **Automaticamente**.

Pronto. Opcional: a ação **Puxar o AirPods para o iPhone** serve para Toque nas Costas, botão de Ação ou Siri ("Puxar o AirPods com Troca AirPods").

## Compilar você mesmo

Faça um fork: o GitHub Actions compila em todo push (`.github/workflows/build.yml`), e uma tag `v*` cria uma Release com o `.ipa`. O projeto do Xcode é gerado pelo [XcodeGen](https://github.com/yonaskolb/XcodeGen) a partir do `project.yml`. Se tiver um Mac, rode `xcodegen generate` e abra no Xcode.

## English summary

**Troca AirPods** brings automatic AirPods switching between an **iPhone and a Linux PC**, in both directions. Press play on the PC and the AirPods come to the PC. Start playing anything on the iPhone and the PC releases them so the iPhone takes over. The two devices talk over Tailscale.

- `linux/troca-airpods.py`: small daemon (BlueZ + MPRIS over D-Bus) with an HTTP endpoint bound to the Tailscale interface and protected by a bearer token.
- The iOS app (SwiftUI + App Intents) holds a minimal, non-mixable silent audio session **only while the AirPods are on the PC**. It is armed by a Shortcuts automation ("AirPods disconnected"). When any other app starts playing, iOS interrupts that session, even in the background, and the app calls `POST /soltar`. There is no polling. It then posts a passive notification, and a second Shortcuts automation reacts to it with "Set Playback Destination → AirPods", so the iPhone grabs the AirPods immediately.
- The `.ipa` is built unsigned on GitHub Actions. Install it with [xtool](https://github.com/xtool-org/xtool) from Linux, signed with your own Apple ID (no Mac needed).

## Licença

MIT. Veja [LICENSE](LICENSE). AirPods, iPhone e Apple são marcas da Apple Inc.; este projeto não tem ligação com a Apple.
