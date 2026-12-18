# Build com Docker no Windows

O build precisa de loop devices e chroot ARM64. No Docker Desktop, use um
volume nomeado para o build (fica em ext4 dentro da VM Linux) e rode o
container com `--privileged`.

## 1. Criar o volume e copiar o codigo

No PowerShell, na pasta do repositorio:

```powershell
docker volume create pwnbuild
docker run --rm -v "${PWD}:/src:ro" -v pwnbuild:/build debian:bookworm `
  bash -c "rm -rf /build/* /build/.[!.]* 2>/dev/null || true; cp -a /src/. /build/"
```

## 2. Rodar o build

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

Use `debian:trixie` como container host: o `qemu-user-static` 10.x do
Trixie e mais estavel que o 7.2 do Bookworm. Com o qemu 7.2 o
`apt-get purge` do Kali abortou com `Segmentation fault` no prerm de
`python3-pyqtgraph`.

O primeiro build baixa a imagem Kali ARM64 2026.1 (~3,3 GB), provisiona o
sistema em chroot com QEMU e compila o kernel: cerca de 1 hora. O resultado
fica no volume em `/build/dist/pwnagotchi64-0.0.1.2.img`; o base cacheado
`base_pwnagotchi.img` acelera os proximos builds.

## 3. Copiar a imagem para o Windows

```powershell
docker cp pwnbuild:/build/dist/pwnagotchi64-0.0.1.2.img E:\Aleshell\Wifi\
```

Se o container ja terminou, crie um temporario para copiar:

```powershell
docker create --name pwncopy -v pwnbuild:/build debian:bookworm true
docker cp pwncopy:/build/dist/pwnagotchi64-0.0.1.2.img E:\Aleshell\Wifi\
docker rm pwncopy
```

## Observacao sobre Docker sem udev

O `builder/pwnagotchi.sh` deste fork cria manualmente os nos
`/dev/loopXpY` a partir de `/sys/class/block` depois do `losetup -P`, porque
containers sem udev nao os criam sozinhos.
