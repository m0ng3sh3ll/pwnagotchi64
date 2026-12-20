# Build personalizado: Hunt3rSh3ll — Pi Zero 2 W + Waveshare 2.13 V3 + UPS Lite V1.2 + IA

Este fork parte de `ex18a/pwnagotchi64` v0.0.1.2 (Kali ARM64, PyTorch,
Stable-Baselines3) e e mantido em `m0ng3sh3ll/pwnagotchi64`. O objetivo e ter
imagem 64-bit para Pi Zero 2 W com a IA A2C funcionando de verdade, tela
Waveshare 2.13 V3 e UPS Lite V1.2.

## Por que nao usar a base original de 32 bits

- `evilsocket/pwnagotchi` esta arquivado e nao tem suporte ao Pi Zero 2 W.
- `aluminum-ice/pwnagotchi` usa Bullseye 32-bit com Python 3.9. A IA antiga
  depende de TensorFlow 1.x + stable-baselines 2; o piwheels so tem wheel do
  TensorFlow 1.14 para Python <= 3.7. Resultado: a imagem sobe sem IA.
- `jayofelony/pwnagotchi` noai (v2.9.5+) removeu a IA de proposito.
- A versao `master` do jayofelony tem IA com SB3, mas o codigo de ambiente
  ainda usa API antiga do Gym e quebra no SB3 atual.
- `ex18a/pwnagotchi64` usa Kali ARM64 com PyTorch/SB3 e ja corrige o ambiente
  para Gymnasium; foi a base com IA funcional mais direta.

## Mudancas deste fork

- `pwnagotchi/ai/featurizer.py`: `describe()` retorna shape 1D, igual ao vetor
  devolvido por `featurize()` (antes `(1, N)` quebrava no `DummyVecEnv` do SB3).
- `pwnagotchi/ai/gym.py`: `step()` nao marca `terminated=True` na inferencia.
- `pwnagotchi/ui/hw/libs/waveshare/*/epdconfig.py`: detecta `/dev/gpiomem`,
  `rpi-gpiomem` e `gpiomem-bcm2835` (kernel 6.12 usa `rpi-gpiomem`; antes caia
  no fallback Jetson e derrubava o servico).
- `pwnagotchi/ui/hw/waveshare3.py`: layout Hunt3rSh3ll (face/icone a esquerda,
  nome/status a direita, rodape limpo, pagina de status separada).
- `builder/assets/custom_plugins/hunt3r_ui.py`: segunda pagina rotativa com IP,
  `WIFI` (interface/driver ativo: `INT wlan0 (brcmfmac)` ou `EXT wlanX (driver)`),
  `BT` (`ON`/`OFF` e IP quando `bnep0` tether ativo), bateria, temperatura,
  CPU/RAM, IA/AGE, rede/PWND; splash `PWND!` por 5 s ao capturar handshake. Config: `cycle_seconds=20`, `info_seconds=8`,
  `pwnd_seconds=5`.
- `builder/assets/faces_hunt3r/`: 26 sprites PNG de caveira/hacker instalados em
  `/root/faces` (`ui.faces.png = true`).
- `builder/assets/custom_plugins/ups_lite.py`: UPS Lite v1.1/v1.2/v1.3, procura
  `0x36` primeiro (V1.2/MAX17040G) e depois `0x62` (V1.3), valida leitura,
  media movel 20 s, debounce de 3 leituras, shutdown em 8%. Sem gauge mostra
  `--%` e registra aviso, em vez de `0%` falso.
- `builder/assets/firmware/rt2870.bin`: firmware Ralink RT28xx/RT5572 instalado
  em `/usr/lib/firmware/rt2870.bin` (adaptador `148f:5572`).
- `builder/assets/custom_plugins/`: `handshakes-dl.py`, `logtail.py`,
  `session-stats.py`, `auto_backup.py` (scheduler em `/home/pwn/backups`) e
  `aircrackonly.py` (validacao segura com `hcxpcapngtool`). `webcfg` habilitado.
- Bluetooth: sem plugin `bt-tether`; usa `bt-wizard` + NetworkManager.
  `bluetooth.service` enabled, `dtparam=krnbt=on`, hci0 ativo; parear com
  `sudo bt-wizard`.
- `builder/assets/custom_plugins/pwndroid.py`: plugin do app Android PwnDroid
  (adaptado com fallback `/home/pwn/handshakes`). Recebe GPS via WebSocket em
  `bnep0` (gateway da rede Bluetooth, porta 8080), grava `.gps.json` ao lado do
  PCAP e expoe `/plugins/pwndroid/handshakes.json` para o app. Preset:
  `enabled = true`, `display = false`, `display_altitude = false`,
  `interface = "bnep0"`, `port = 8080`. `gps.py` fisico fica desligado no preset.
- `pwnagotchi/defaults.toml` e `builder/pwnagotchi.sh`: preset inicial
  - `main.name = "Hunt3rSh3ll"`, `main.lang = "pt-BR"`
  - `ui.display.type = "waveshare_3"`, `rotation = 180`
  - `ui.fps = 0.25`, `ui.cursor = false`, `full_refresh_every = 300`
  - `ui.faces.png = true`, `image_dir = "/root/faces"`
  - `ai.enabled = true`
  - `main.plugins.ups_lite.enabled = true`, `shutdown = 8`
  - `main.plugins.hunt3r_ui.enabled = true`
  - `IPDisplay`, `memtemp`, `dev-ai-trained` e `portrait-mode` desligados
    (dados secundarios foram para a pagina de status do `hunt3r_ui`)
  - `automatic-updates`: `repo = "m0ng3sh3ll/pwnagotchi64"`, `install = false`
- `builder/pwnagotchi.sh`:
  - neutraliza temporariamente `prerm`/`postrm` de pacotes Python e os helpers
    `py3compile`/`py3clean`/`runtime.d` durante purge/instalacao (contorno para
    segfault intermitente do `qemu-user` sob emulacao) e restaura depois;
  - cria manualmente `/dev/loopXpY` a partir de `/sys/class/block` quando o
    container nao tem udev;
  - atualiza `brcmfmac-nexmon-dkms` para 6.12.5 e o kernel para `6.12.119+rpt`
    (Kali rolling), com DKMS recompilado para os kernels antigo/novo;
  - remove diretorios `__pycache__` orfaos de pacotes Python purgados (ex.:
    `simplejson` fantasma que quebrava `requests`).
- `tests/test_ups_lite.py`: testes offline do plugin (I2C/GPIO simulados).

## Build

No Linux ou WSL, com Docker:

```bash
make image
```

O build completo leva cerca de 1 hora na primeira vez (download do Kali,
purge do chroot, Python/PyTorch, cross-compile do kernel). As proximas
execucoes reaproveitam `dist/base_pwnagotchi.img` e terminam em poucos
minutos. Use `make rebuild-base` se mudar `apt-requirements.txt` ou precisar
refazer a base.

No Windows com Docker Desktop, o build foi feito em volume Docker nomeado
para evitar loop device sobre volume compartilhado do Windows. O comando
usado esta em `BUILD_WINDOWS.md`.

Imagem gerada: `dist/pwnagotchi64-0.0.1.2.img`.

## Gravacao

1. Grave a imagem com Raspberry Pi Imager sem usar as opcoes de
   pre-configuracao (WiFi/SSH do Imager quebram a configuracao).
2. Conecte por USB: SSH `pwn@10.42.0.2`, senha `raspberry`.
3. Rode `sudo pwnagotchi --setup` apenas se quiser revisar a configuracao.
4. Troque a senha padrao do usuario `pwn` e, se usar a UI web em rede
   compartilhada, habilite autenticacao (`ui.web.auth = true`).

## Atualizacoes

O plugin `automatic-updates` vem habilitado, mas em modo somente aviso
(`install = false`), e acompanha os releases de `m0ng3sh3ll/pwnagotchi64`
(release inicial `v0.0.1.2`). Sua `config.toml` e os plugins customizados em
`/home/pwn/custom_plugins` sobrevivem as atualizacoes do pacote. Para
atualizar de verdade, publique um release com tag maior (por exemplo
`v0.0.1.3`) no fork e mude `install = true` em `/etc/pwnagotchi/config.toml`.

## IA

- Modelo em `/root/brain.nn`, estatisticas em `/root/brain.json`.
- `ai.enabled = true` no preset.
- O Pi Zero 2 W tem 512 MB de RAM; a imagem configura 512 MB de swap e o
  ex18a tem logica de pausa quando detecta redes de casa ou estado
  entediado/triste, para nao envenenar o treino parado.
- Validado em execucao: SB3 2.9.2, Gymnasium 1.4.0, torch 2.14.1+debian;
  `A2C.learn()`, `predict()` e `VecEnv.step()` funcionando; treinamento e
  captura de handshakes ativos.

## Validacao em hardware (estado atual)

- Boot: kernel `6.12.119+rpt-rpi-v8`, `brcmfmac-nexmon-dkms 6.12.5`, servo
  `pwnagotchi` e `bettercap` ativos.
- Display Waveshare 2.13 V3: inicializa, faz refresh completo e parcial.
- IA: carrega e treina; `brain.nn`/`brain.json` em `/root`.
- UPS Lite: o plugin suporta `0x36` (MAX17040G, V1.2) e `0x62` (CW2015, V1.3).
  O CW2015 precisa de QuickStart (`write_word_data(0x62, 0x0A, 0x30)`) antes da
  leitura e usa tensao `swapped * 0.305 / 1000`; o MAX17040G usa
  `swapped * 1.25 / 1000 / 16`. Na placa validada o gauge respondendo e o
  CW2015 em `0x62` (bateria lida em 99%, 4.16 V). Se nenhum responder, mostra
  `--%` e loga `fuel gauge not found at 0x36/0x62`.
- USB externo: `148f:5572` Ralink usa `rt2800usb` + `rt2870.bin` (incluido).
  AC1300 Realtek RTL8822BU usa `rtw88_8822bu` (kernel + firmware-realtek);
  RTL8812BU exige driver `rtl88x2bu`. Modo CD-ROM exige `usb-modeswitch` ou
  `eject /dev/sr0`. Pi Zero 2 W tem uma unica porta OTG; para adaptador USB +
  PC simultaneos use hub OTG alimentado.
