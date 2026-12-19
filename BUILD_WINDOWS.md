# Build com Docker no Windows

O build precisa de loop devices e chroot ARM64. No Docker Desktop, use um
volume nomeado para o build (fica em ext4 dentro da VM Linux) e rode o
container com `--privileged`.

## 1. Criar o volume e copiar o codigo (primeira vez)

No PowerShell, na pasta do repositorio:

```powershell
docker volume create pwnbuild
docker run --rm -v "${PWD}:/src:ro" -v pwnbuild:/build debian:bookworm `
  bash -c "rm -rf /build/* /build/.[!.]* 2>/dev/null || true; cp -a /src/. /build/"
```

Nos rebuilds seguintes, **nao apague `/build/dist`** (ele guarda o cache
`base_pwnagotchi.img` e `base_kali.img`). Apenas copie o codigo atualizado:

```powershell
docker run --rm -v "${PWD}:/src:ro" -v pwnbuild:/build debian:bookworm `
  bash -c "cp -a /src/. /build/ && chmod +x /build/builder/pwnagotchi.sh"
```

## 2. Gerar o pacote Python (sdist)

O builder instala `dist/pwnagotchi64-0.0.1.2.tar.gz`; gere-o antes:

```powershell
docker run --rm -v pwnbuild:/build -w /build python:3.11-slim `
  bash -c "pip install -q setuptools && python setup.py sdist"
```

## 3. Rodar o build

Salve este conteudo como `run_build.sh` (use quebras de linha LF):

```bash
#!/bin/bash
set -e
cd /build
chmod +x builder/pwnagotchi.sh
mkdir -p /etc/apt/apt.conf.d
printf 'Acquire::ForceIPv4 "true";\n' > /etc/apt/apt.conf.d/99force-ipv4
exec ./builder/pwnagotchi.sh 0.0.1.2 pwnagotchi
```

Depois:

```powershell
docker run --privileged --rm --name pwnbuild --dns=8.8.8.8 `
  -v /dev:/dev -v /lib/modules:/lib/modules -v pwnbuild:/build `
  -v "${PWD}\run_build.sh:/run_build.sh:ro" -w /build `
  debian:trixie /bin/bash /run_build.sh
```

Use `debian:trixie` como container host: o `qemu-user-static` 10.x e mais
estavel que o 7.2 do Bookworm. O builder tambem neutraliza temporariamente os
scripts Python de purge/instalacao (`prerm`/`postrm`, `py3compile`,
`py3clean`, `runtime.d`) para evitar segfaults intermitentes do qemu-user.

O primeiro build baixa a imagem Kali ARM64 2026.1 (~3,3 GB), provisiona o
sistema em chroot com QEMU, instala/atualiza kernel `6.12.119+rpt` e
`brcmfmac-nexmon-dkms 6.12.5`, compila o kernel `kernel8-sdiofix.img` e instala
Pwnagotchi + plugins/faces/config Hunt3rSh3ll: cerca de 1 hora. O resultado
fica no volume em `/build/dist/pwnagotchi64-0.0.1.2.img`; o base cacheado
`base_pwnagotchi.img` acelera os proximos builds para poucos minutos.

## 4. Copiar a imagem para o Windows

```powershell
docker rm -f pwncopy 2>$null
docker create --name pwncopy -v pwnbuild:/build debian:bookworm true
docker cp pwncopy:/build/dist/pwnagotchi64-0.0.1.2.img E:\Aleshell\Wifi\pwnagotchi64-0.0.1.2-ai-custom.img
docker rm pwncopy
Get-FileHash E:\Aleshell\Wifi\pwnagotchi64-0.0.1.2-ai-custom.img -Algorithm SHA256
```

Atualize tambem o `.sha256` ao lado da imagem.

## Observacoes

- O `builder/pwnagotchi.sh` cria manualmente os nos `/dev/loopXpY` a partir de
  `/sys/class/block` depois do `losetup -P`, porque containers sem udev nao os
  criam sozinhos.
- `debian:trixie` fornece o qemu-user 10; `debian:bookworm` (qemu 7.2) falhou
  com segfault em `prerm` de `python3-pyqtgraph`.
- O script de build precisa de `patch`, `gcc-aarch64-linux-gnu` e demais
  ferramentas de host; ele instala automaticamente via apt.
- Depois de mudar `apt-requirements.txt` (ex.: adicionar pacote de firmware),
  use `FORCE_BASE=1` ou `make rebuild-base` para refazer a base; mudancas so
  em plugins/faces/config nao exigem rebuild da base.
