#!/usr/bin/env python3
"""Lado Linux do Troca AirPods.

- Deu Play em algo no computador (qualquer player com MPRIS: navegador, Spotify,
  mpv…): conecta o AirPods aqui. Enquanto o fone chega, a saída atual fica muda
  e depois volta exatamente como estava.
- O app do iPhone (ou um atalho) chama POST /soltar: pausa o que toca aqui e
  desconecta o AirPods, para o iPhone pegar.
- O fone saiu daqui (iPhone pegou, caixinha fechada): pausa o que tocava.

O servidor escuta só no IP do Tailscale e exige a chave do arquivo de config.
Depende de: python3, PyGObject (gi), BlueZ e, opcionalmente, pactl.
"""
import argparse
import fcntl
import hmac
import json
import os
import secrets
import shutil
import socket
import struct
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from gi.repository import Gio, GLib

CONFIG = os.path.join(GLib.get_user_config_dir(), "troca-airpods", "config.json")
GRAB_WAIT_S = 20
# normal é o BlueZ responder em 2 a 5 s; às vezes (ex.: depois de muito tempo parado)
# o fone pega o link mas trava nos perfis de áudio e o BlueZ só desiste em 20 s.
# Aí é mais rápido derrubar e conectar de novo
GRAB_RETRY_S = 6
# players (o Firefox, por exemplo) voltam a tocar sozinhos quando a saída de áudio
# muda: logo depois do fone sair, isso não é um Play de verdade
QUIET_AFTER_RELEASE_S = 15


def log(*args):
    print(*args, file=sys.stderr, flush=True)


def interface_ipv4(name):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        packed = fcntl.ioctl(s.fileno(), 0x8915, struct.pack("256s", name.encode()[:15]))  # SIOCGIFADDR
        return socket.inet_ntoa(packed[20:24])
    except OSError:
        return None
    finally:
        s.close()


def load_config():
    try:
        with open(CONFIG) as f:
            cfg = json.load(f)
    except (OSError, ValueError):
        cfg = {}
    changed = "token" not in cfg
    cfg.setdefault("token", secrets.token_urlsafe(18))
    cfg.setdefault("port", 8765)
    cfg.setdefault("interface", "tailscale0")
    cfg.setdefault("device", "")  # MAC do AirPods; vazio = o primeiro AirPods pareado
    if changed:
        os.makedirs(os.path.dirname(CONFIG), exist_ok=True)
        fd = os.open(CONFIG, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w") as f:
            json.dump(cfg, f, indent=2)
    return cfg


class AirPods:
    """Acha o AirPods no BlueZ e conecta/desconecta."""

    def __init__(self, mac, on_change):
        self.mac = mac.upper()
        self.on_change = on_change
        self.path = None
        self.connected = False
        self.bus = Gio.bus_get_sync(Gio.BusType.SYSTEM)
        self.bus.signal_subscribe("org.bluez", "org.freedesktop.DBus.Properties", "PropertiesChanged",
                                  None, "org.bluez.Device1", Gio.DBusSignalFlags.NONE, self._changed)
        self._scan()

    def _scan(self):
        objs = self.bus.call_sync("org.bluez", "/", "org.freedesktop.DBus.ObjectManager", "GetManagedObjects",
                                  None, None, Gio.DBusCallFlags.NONE, 3000, None).unpack()[0]
        for path, ifaces in objs.items():
            dev = ifaces.get("org.bluez.Device1")
            if not dev or not dev.get("Paired"):
                continue
            apple = str(dev.get("Modalias", "")).startswith("bluetooth:v004C")
            if (self.mac and dev.get("Address", "").upper() == self.mac) or (not self.mac and apple):
                self.path = path
                self.connected = bool(dev.get("Connected"))
                log("AirPods:", dev.get("Alias"), dev.get("Address"), "conectado" if self.connected else "")
                return
        log("Nenhum AirPods pareado encontrado no BlueZ.")

    def _changed(self, _c, _s, path, _i, _sig, params):
        if path != self.path:
            return
        changed = params.unpack()[1]
        if "Connected" in changed and changed["Connected"] != self.connected:
            self.connected = changed["Connected"]
            self.on_change(self.connected)

    def _call(self, method, done=None):
        if not self.path:
            return

        def reply(conn, res):
            try:
                conn.call_finish(res)
                ok = True
            except GLib.Error as e:
                log(f"{method} falhou:", e.message)
                ok = False
            if done:
                done(ok)
        self.bus.call("org.bluez", self.path, "org.bluez.Device1", method, None, None,
                      Gio.DBusCallFlags.NONE, 20000, None, reply)

    def connect(self, done=None):
        self._call("Connect", done)

    def disconnect(self, done=None):
        self._call("Disconnect", done)


class Players:
    """Players MPRIS da sessão: avisa quando algum dá Play e pausa todos."""

    def __init__(self, on_play):
        """on_play(nome_do_player) quando algum player passa a tocar."""
        self.bus = Gio.bus_get_sync(Gio.BusType.SESSION)
        self.bus.signal_subscribe(None, "org.freedesktop.DBus.Properties", "PropertiesChanged",
                                  "/org/mpris/MediaPlayer2", "org.mpris.MediaPlayer2.Player",
                                  Gio.DBusSignalFlags.NONE,
                                  lambda *a: a[5].unpack()[1].get("PlaybackStatus") == "Playing" and on_play(a[1]))

    def pause(self, name):
        self.bus.call(name, "/org/mpris/MediaPlayer2", "org.mpris.MediaPlayer2.Player", "Pause",
                      None, None, Gio.DBusCallFlags.NONE, 2000, None, None)

    def pause_all(self):
        names = self.bus.call_sync("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                                   "ListNames", None, None, Gio.DBusCallFlags.NONE, 2000, None).unpack()[0]
        for name in names:
            if name.startswith("org.mpris.MediaPlayer2."):
                self.bus.call(name, "/org/mpris/MediaPlayer2", "org.freedesktop.DBus.Properties", "Get",
                              GLib.Variant("(ss)", ("org.mpris.MediaPlayer2.Player", "PlaybackStatus")),
                              GLib.VariantType("(v)"), Gio.DBusCallFlags.NONE, 2000, None,
                              lambda c, r, n=name: self._pause_if_playing(c, r, n))

    def _pause_if_playing(self, conn, res, name):
        try:
            if conn.call_finish(res).unpack()[0] != "Playing":
                return
        except GLib.Error:
            return
        conn.call(name, "/org/mpris/MediaPlayer2", "org.mpris.MediaPlayer2.Player", "Pause",
                  None, None, Gio.DBusCallFlags.NONE, 2000, None, None)


class Switch:
    def __init__(self, cfg):
        self.cfg = cfg
        self.airpods = AirPods(cfg["device"], self._airpods_changed)
        self.players = Players(self._played)
        self.pactl = shutil.which("pactl")
        self._grabbing = False
        self._attempt = 0  # cada Connect pedido ao BlueZ; respostas de tentativas velhas são ignoradas
        self._t0 = 0.0
        self._muted_sink = None
        self._quiet_until = 0.0
        self.server = None
        self.ip = None
        self._check_server()
        GLib.timeout_add_seconds(30, lambda: (self._check_server(), True)[1])

    # ---- computador -> fone
    def _played(self, sender):
        if time.monotonic() < self._quiet_until:
            log("Player voltou a tocar sozinho logo após o fone sair: pausando de novo")
            self.players.pause(sender)
            return
        GLib.timeout_add(300, self._grab)

    def _grab(self):
        if self.airpods.connected or self._grabbing or not self.airpods.path:
            return False
        self._grabbing = True
        self._t0 = t0 = time.monotonic()
        self._mute_output()
        log("Play aqui: conectando o AirPods")
        self._connect()
        GLib.timeout_add_seconds(GRAB_RETRY_S, self._retry, self._attempt)
        GLib.timeout_add_seconds(GRAB_WAIT_S, lambda: (self._grabbing and t0 == self._t0 and self._finish(), False)[1])
        return False

    def _connect(self):
        self._attempt += 1
        attempt = self._attempt
        self.airpods.connect(lambda ok: attempt == self._attempt and self._connect_done(ok))

    def _connect_done(self, ok):
        self._attempt += 1  # conectou ou falhou de vez: nada de nova tentativa
        if not ok:
            self._finish()

    def _retry(self, attempt):
        if self._grabbing and attempt == self._attempt:
            log("O AirPods travou no meio da conexão: tentando de novo")
            self._attempt += 1  # a resposta da tentativa travada não vale mais
            self.airpods.disconnect(lambda _ok: self._grabbing and self._connect())
        return False

    def _mute_output(self):
        if not self.pactl:
            return
        out = subprocess.run([self.pactl, "get-default-sink"], capture_output=True, text=True).stdout.strip()
        muted = subprocess.run([self.pactl, "get-sink-mute", out], capture_output=True, text=True).stdout
        if out and not out.startswith("bluez") and "yes" not in muted and "sim" not in muted:
            self._muted_sink = out
            subprocess.run([self.pactl, "set-sink-mute", out, "1"])

    def _finish(self):
        self._grabbing = False
        if self._muted_sink:
            subprocess.run([self.pactl, "set-sink-mute", self._muted_sink, "0"])
            self._muted_sink = None

    def _airpods_changed(self, connected):
        if connected and self._grabbing:
            # espera o PipeWire passar o áudio para o fone antes de devolver o alto-falante
            GLib.timeout_add(1500, lambda: (self._finish(), False)[1])
        elif not connected and not self._grabbing:
            log("AirPods saiu: pausando os players")
            self._quiet_until = time.monotonic() + QUIET_AFTER_RELEASE_S
            self.players.pause_all()

    # ---- iPhone -> fone
    def release(self):
        log("iPhone pediu o AirPods")
        self._quiet_until = time.monotonic() + QUIET_AFTER_RELEASE_S
        self.players.pause_all()
        if self.airpods.connected:
            self.airpods.disconnect()

    def take(self):
        if not self.airpods.connected:
            self.airpods.connect()

    # ---- servidor
    def _check_server(self):
        ip = interface_ipv4(self.cfg["interface"])
        if ip == self.ip and (self.server or not ip):
            return
        if self.server:
            self.server.shutdown()
            self.server.server_close()
            self.server = None
        self.ip = ip
        if not ip:
            log(f"Interface {self.cfg['interface']} sem IP; tentando de novo em 30 s")
            return
        self.server = ThreadingHTTPServer((ip, self.cfg["port"]), self._handler())
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        log(f"Escutando em http://{ip}:{self.cfg['port']}")

    def _handler(self):
        switch = self

        class Handler(BaseHTTPRequestHandler):
            def _reply(self, code, body):
                data = json.dumps(body, ensure_ascii=False).encode()
                self.send_response(code)
                self.send_header("Content-Type", "application/json; charset=utf-8")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def _route(self, routes):
                got = self.headers.get("Authorization", "").removeprefix("Bearer ").strip()
                if not hmac.compare_digest(got.encode(), switch.cfg["token"].encode()):
                    return self._reply(401, {"erro": "chave inválida"})
                action = routes.get(self.path.split("?")[0].rstrip("/"))
                if action is None:
                    return self._reply(404, {"erro": "caminho desconhecido"})
                if action:
                    GLib.idle_add(lambda: (getattr(switch, action)(), False)[1])
                self._reply(200, {"ok": True, "conectado_no_notebook": switch.airpods.connected})

            def do_POST(self):
                self._route({"/soltar": "release", "/pegar": "take", "/estado": ""})

            def do_GET(self):
                self._route({"/estado": ""})

            def log_message(self, *_):
                pass
        return Handler


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--mostrar-chave", action="store_true", help="mostra o endereço e a chave e sai")
    args = parser.parse_args()
    cfg = load_config()
    if args.mostrar_chave:
        ip = interface_ipv4(cfg["interface"]) or "<ip-do-tailscale>"
        print(f"Endereço: http://{ip}:{cfg['port']}")
        print(f"Chave:    Bearer {cfg['token']}")
        return
    Switch(cfg)
    GLib.MainLoop().run()


if __name__ == "__main__":
    main()
