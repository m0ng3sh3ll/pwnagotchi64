# Build personalizado: Pi Zero 2 W + Waveshare 2.13 V3 + UPS Lite V1.2 + IA

Este fork parte de `ex18a/pwnagotchi64` v0.0.1.2 (Kali ARM64, PyTorch,
Stable-Baselines3). O objetivo e ter imagem 64-bit para Pi Zero 2 W com a IA
A2C funcionando de verdade.

## Por que nao usar a base original de 32 bits

- `evilsocket/pwnagotchi` esta arquivado e nao tem suporte ao Pi Zero 2 W.
- `aluminum-ice/pwnagotchi` usa Bullseye 32-bit com Python 3.9. A IA antiga
  depende de TensorFlow 1.x + stable-baselines 2; o piwheels so tem wheel do
  TensorFlow 1.14 para Python <= 3.7. Resultado: a imagem sobe sem IA.
- `jayofelony/pwnagotchi` noai (v2.9.5+) removeu a IA de proposito.
- A versao `master` do jayofelony tem IA com SB3, mas o codigo de ambiente
  ainda usa API antiga do Gym e quebra no SB3 atual (reset sem `seed`,
  observacao 1D com shape `(1, 539)`, `step` com 4 valores).
- `ex18a/pwnagotchi64` e mantido, usa Kali ARM64 com PyTorch e SB3, e ja
  corrige o ambiente para Gymnasium. E a base com IA funcional mais direta.

## Mudancas deste fork

- `builder/assets/custom_plugins/ups_lite.py`: plugin UPS Lite v1.1/v1.2/v1.3
  (I2C 0x36/0x62, carga por GPIO4), com media movel de 20 s, deteccao de
  leituras invalidas, debounce de 3 leituras baixas e shutdown seguro.
- `builder/pwnagotchi.sh`: neutraliza temporariamente scripts `prerm`/`postrm`
  de pacotes Python durante o purge e os helpers `py3compile`/`py3clean` e
  hooks `runtime.d` durante a instalacao dos pacotes (contorno para segfault
  intermitente do qemu-user) e restaura tudo depois.
- `builder/pwnagotchi.sh`: cria manualmente nos `/dev/loopXpY` a partir de
  `/sys/class/block` quando o container nao tem udev.
- `pwnagotchi/ai/featurizer.py`: `describe()` agora retorna shape 1D, igual ao
  vetor devolvido por `featurize()` (antes era `(1, N)` e quebrava no
  `DummyVecEnv` do Stable-Baselines3 atual).
- `pwnagotchi/ai/gym.py`: `step()` nao marca mais `terminated=True` durante
  inferencia (evitava auto-reset do VecEnv e espera de epoch extra).
- `pwnagotchi/defaults.toml`: secao `[main.plugins.ups_lite]`.
- `pwnagotchi/setup_wizard.py`: pergunta sobre UPS Lite e percentual de
  shutdown.
- `builder/pwnagotchi.sh`: instala o plugin em `/home/pwn/custom_plugins`
  (sobrevive ao auto-update do pacote) e grava `/etc/pwnagotchi/config.toml`
  com o preset de hardware:
  - `ui.display.type = "waveshare_3"`
  - `ui.display.rotation = 180`
  - `ui.fps = 0.5`
  - `ui.display.full_refresh_every = 300`
  - `ai.enabled = true`
  - `main.plugins.ups_lite.enabled = true`, `shutdown = 8`
  - `main.plugins.portrait-mode.enabled = false` (mantem o layout landscape
    anterior; o plugin padrao do ex18a trocaria para portrait)
- `tests/test_ups_lite.py`: testes offline do plugin (I2C/GPIO simulados).
- Smoke test da IA (fora da imagem) com `stable-baselines3==2.9.2`,
  `gymnasium==1.4.0`, `torch==2.16.0`: `A2C.learn()`, `predict()` e
  `VecEnv.step()` passam apos os ajustes de `featurizer.py` e `gym.py`.

## Build

No Linux ou WSL, com Docker:

```bash
make image
```

O build completo leva cerca de 1 hora na primeira vez (download do Kali,
purge do chroot, Python/PyTorch, cross-compile do kernel). As proximas
execucoes reaproveitam `dist/base_pwnagotchi.img` e terminam em poucos
minutos. Use `make rebuild-base` se mudar `apt-requirements.txt`.

No Windows com Docker Desktop, o build foi feito em volume Docker nomeado
para evitar loop device sobre volume compartilhado do Windows. O comando
usado esta em `BUILD_WINDOWS.md`.

Imagem gerada: `dist/pwnagotchi64-0.0.1.2.img`.

## Gravacao

1. Grave a imagem com Raspberry Pi Imager sem usar as opcoes de
   pre-configuracao (WiFi/SSH do Imager quebram a configuracao).
2. Conecte por USB: SSH `pwn@10.42.0.2`, senha `raspberry`.
3. Rode `sudo pwnagotchi --setup` se quiser revisar a configuracao.
4. Troque a senha padrao do usuario `pwn` e, se usar a UI web em rede
   compartilhada, habilite autenticacao (`ui.web.auth = true`).

## Atualizacoes

O plugin `automatic-updates` vem habilitado, mas em modo somente aviso
(`install = false`), e acompanha os releases de `m0ng3sh3ll/pwnagotchi64`.
Sua `config.toml` e os plugins customizados em `/home/pwn/custom_plugins`
sobrevivem as atualizacoes do pacote. Para atualizar de verdade, publique um
release com tag maior (por exemplo `v0.0.1.3`) no fork
`m0ng3sh3ll/pwnagotchi64` e mude `install = true` em
`/etc/pwnagotchi/config.toml`.

## IA

- Modelo em `/root/brain.nn`, estatisticas em `/root/brain.json`.
- `ai.enabled = true` no preset.
- O Pi Zero 2 W tem 512 MB de RAM; a imagem configura 512 MB de swap e o
  ex18a tem logica de pausa quando detecta redes de casa ou estado
  entediado/triste, para nao envenenar o treino parado.
