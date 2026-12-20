# Hunt3rSh3ll — Pwnagotchi 64-bit AI Edition

Fork pessoal de [`ex18a/pwnagotchi64`](https://github.com/ex18a/pwnagotchi64) v0.0.1.2, mantido em
[`m0ng3sh3ll/pwnagotchi64`](https://github.com/m0ng3sh3ll/pwnagotchi64).

Objetivo: imagem 64-bit para **Raspberry Pi Zero 2 W** com **IA A2C funcionando de verdade**
(PyTorch + Stable-Baselines3), tela **Waveshare 2.13 V3** e **UPS Lite V1.2**.

---

## Hardware alvo

| Item | Modelo |
|---|---|
| Placa | Raspberry Pi Zero 2 W (ARM64) |
| Tela | Waveshare 2.13 V3 (driver `waveshare_3`) |
| Bateria | UPS Lite V1.2 (MAX17040G `0x36`) ou V1.3/clone CW2015 (`0x62`); carga em GPIO4 |
| Base | Kali GNU/Linux Rolling ARM64 enxuto |
| Kernel | `6.12.119+rpt-rpi-v8` + `kernel8-sdiofix.img` |

Suporta tambem Waveshare 2.13 V4 e outros adaptadores USB compativeis com o kernel/Drivers
incluidos (`brcmfmac` interno, `rtw88_8822bu/cu`, `88XXau` e `firmware-realtek`).

---

## O que este fork muda em relacao ao ex18a

- **IA corrigida para o stack atual** (`stable-baselines3 2.9.2`, `gymnasium 1.4.0`,
  `torch 2.14.1+debian`):
  - `pwnagotchi/ai/featurizer.py`: observacao 1D `(428,)` igual ao observation space.
  - `pwnagotchi/ai/gym.py`: `step()` nao termina episodio falso durante inferencia.
- **Display Waveshare**:
  - `epdconfig.py`: detecta `/dev/gpiomem` e driver `rpi-gpiomem` do kernel 6.12 (antes caia no
    fallback Jetson e quebrava a inicializacao).
  - `waveshare3.py`: layout Hunt3rSh3ll com face/icone a esquerda, nome/status a direita e rodape
    limpo.
- **UI Hunt3rSh3ll** (`/home/pwn/custom_plugins/hunt3r_ui.py`):
  - Nome do dispositivo: `Hunt3rSh3ll`; idioma `pt-BR`.
  - 26 sprites PNG de caveira/hacker em `/root/faces` (dormindo, olhando, feliz, bravo, upload etc.).
  - Segunda pagina rotativa (`WIFI`, `BT` ON/OFF + IP tether `bnep0`, bateria, IP, temperatura, CPU/RAM, IA, rede).
  - Splash `PWND!` por 5 s quando captura handshake.
  - `ui.fps = 0.25`, `ui.cursor = false`, refresh completo a cada 300 frames.
- **UPS Lite** (`/home/pwn/custom_plugins/ups_lite.py`):
  - Detecta `0x36` (V1.2/MAX17040G) e `0x62` (V1.3), valida leituras, media movel de 20 s,
    debounce de 3 leituras e shutdown seguro em 8%.
  - Sem gauge respondendo mostra `--%` em vez de `0%` falso e registra aviso no log.
- **Plugins adicionais habilitados**:
  - `handshakes-dl`: baixa PCAPs pela Web UI.
  - `logtail`: acompanha `/var/log/pwnagotchi.log` pela Web UI.
  - `auto_backup`: backup periodico em `/home/pwn/backups` (config, plugins, handshakes e brain).
  - `session-stats`: estatisticas e graficos da sessao em `/home/pwn/sessions`.
  - `aircrackonly`: valida PCAP com `hcxpcapngtool` e remove capturas sem `WPA*01`/`WPA*02` (adaptado porque `aircrack-ng` nao le o pcapng do bettercap).
  - `webcfg`: editar `config.toml` pela Web UI.
  - `pwndroid`: recebe GPS do app Android PwnDroid via WebSocket sobre `bnep0`, salva `.gps.json` por handshake e reporta capturas para o app. `display = false` no preset.
- **Firmware USB**: inclui `/usr/lib/firmware/rt2870.bin` para adaptadores Ralink RT28xx/RT5572.
- **Build**: correcoes de `qemu-user` no purge/instalacao, kernel `6.12.119`, `brcmfmac-nexmon`
  6.12.5, limpeza de diretorios `__pycache__` orfaos que quebravam `requests`/`simplejson`.
- **Auto-update** aponta para `m0ng3sh3ll/pwnagotchi64` em modo somente aviso (`install = false`).

Detalhes tecnicos completos: [`CUSTOM_BUILD_PTBR.md`](CUSTOM_BUILD_PTBR.md).

---

## Acesso

- USB gadget: SSH `pwn@10.42.0.2`, senha `raspberry`; no PC use IP `10.42.0.1/24`.
- Web UI: `http://10.42.0.2:8080/`
- Configuracao do usuario: `/etc/pwnagotchi/config.toml`
- Nao edite `/etc/pwnagotchi/default.toml` (sobrescrito a cada inicio).
- Troque a senha padrao e, se usar a web em rede nao confiavel, ative `ui.web.auth = true`.

## Handshakes e quebra

- Capturas PCAPNG: `/home/pwn/handshakes/`
- Hashes `.22000` convertidos pelo plugin `hashvault`: `/home/pwn/hashes/`
- Puxar para o PC:
  ```powershell
  scp -r pwn@10.42.0.2:/home/pwn/hashes C:\pwn\hashes
  ```
- Quebrar no PC com GPU:
  ```powershell
  hashcat -m 22000 C:\pwn\hashes\*.22000 wordlist.txt
  ```

## Internet / transporte

- **USB ICS** no PC para atualizacoes/upload quando perto do PC.
- **Bluetooth PAN** (`sudo bt-wizard`) como fallback movel via celular.
- O WiFi interno nao pode fazer internet e monitor mode ao mesmo tempo.
- Zero 2 W tem uma unica porta OTG de dados; para usar adaptador USB externo junto com o PC,
  use hub OTG com alimentacao adequada.

## Build e gravacao

- Linux/WSL: `make image` (ou siga `BUILD_WINDOWS.md` no Docker Desktop).
- A primeira build baixa Kali ARM64 2026.1 (~3,3 GB), provisiona o chroot e cross-compila o kernel:
  cerca de 1 hora. Rebuilds reutilizam `dist/base_pwnagotchi.img` (minutos).
- Imagem gerada: `dist/pwnagotchi64-0.0.1.2.img`.
- Gravar com Raspberry Pi Imager (`Use custom image`), **sem** pre-configuracao WiFi/SSH do Imager.
- Documentacao completa: [`USER_GUIDE.md`](USER_GUIDE.md).

## Limitacoes conhecidas

- UPS Lite V1.2: se o MAX17040G nao responder em `0x36`, a bateria mostra `--%`; verifique conector
  da bateria, carga e contato dos pinos I2C 2/3.
- Adaptador AC1300 com modo CD-ROM precisa de `usb-modeswitch`/`eject` e do driver do chip
  (o kernel ja inclui `rtw88_8822bu`; RTL8812BU exige `rtl88x2bu`).
- `automatic-updates` esta em modo aviso; para instalar sozinho publique release maior que
  `0.0.1.2` e mude `install = true`.

## Creditos

Base original por [evilsocket](https://github.com/evilsocket). Fork 64-bit/AI por
[ex18a](https://github.com/ex18a). Contribuicoes de
[aluminum-ice](https://github.com/aluminum-ice) e [jayofelony](https://github.com/jayofelony).
Personalizacoes Hunt3rSh3ll por [m0ng3sh3ll](https://github.com/m0ng3sh3ll).

Licenca GPL-3.0, herdada do projeto original.
