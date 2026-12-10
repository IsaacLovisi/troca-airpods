#!/usr/bin/env bash
# Renova o app Troca AirPods no iPhone antes de a assinatura vencer.
#
# Com Apple ID gratuito, o app assinado pelo xtool vale 7 dias. Este serviço guarda
# quando o app foi instalado; a partir do 5º dia avisa no computador e, assim que o
# iPhone estiver no cabo (e confiado), baixa a última versão e reinstala sozinho.
#
# Precisa de: xtool (já logado com `xtool auth login`), idevice_id (libimobiledevice),
# curl e notify-send. XTOOL pode apontar para outro comando (ex.: um ambiente FHS).
set -u

URL="${TROCA_AIRPODS_IPA_URL:-https://github.com/IsaacLovisi/troca-airpods/releases/latest/download/TrocaAirPods.ipa}"
XTOOL="${XTOOL:-xtool}"
VALIDADE_DIAS=7
RENOVAR_COM_DIAS=5

ESTADO="${XDG_STATE_HOME:-$HOME/.local/state}/troca-airpods"
mkdir -p "$ESTADO"
INSTALADO="$ESTADO/instalado-em"  # data da última instalação (segundos desde 1970)
AVISADO="$ESTADO/avisado-em"      # dia do último aviso, para avisar uma vez por dia

avisar() { notify-send -a "Troca AirPods" -i phone "$@" 2>/dev/null || echo "$*"; }

dias_desde_instalacao() {
    local quando
    quando=$(cat "$INSTALADO" 2>/dev/null || echo 0)
    echo $(( ($(date +%s) - quando) / 86400 ))
}

renovar() {
    avisar "Renovando o Troca AirPods…" "Não desconecte o iPhone."
    local ipa="$ESTADO/TrocaAirPods.ipa"
    if curl -fsSL -o "$ipa" "$URL" && $XTOOL install --usb "$ipa"; then
        date +%s > "$INSTALADO"
        avisar "Troca AirPods renovado" "Vale por mais $VALIDADE_DIAS dias. Pode desconectar o iPhone."
        return 0
    fi
    avisar -u critical "Não consegui renovar o Troca AirPods" \
        "Confira se o iPhone está desbloqueado e confiou no computador. Tento de novo em 10 minutos."
    return 1
}

while true; do
    dias=$(dias_desde_instalacao)
    if [ "$dias" -ge "$RENOVAR_COM_DIAS" ]; then
        if idevice_id -l 2>/dev/null | grep -q .; then
            renovar || sleep 600
        elif [ "$(cat "$AVISADO" 2>/dev/null)" != "$(date +%F)" ]; then
            restam=$(( VALIDADE_DIAS - dias ))
            if [ "$restam" -gt 0 ]; then
                avisar -u critical "Troca AirPods vence em $restam dia(s)" \
                    "Plugue o iPhone no cabo e desbloqueie: a renovação é automática."
            else
                avisar -u critical "Troca AirPods venceu" \
                    "Plugue o iPhone no cabo e desbloqueie para reinstalar (a configuração não se perde)."
            fi
            date +%F > "$AVISADO"
        fi
    fi
    sleep 30
done
