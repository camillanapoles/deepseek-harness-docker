# DeepSeek Harness (`dsh`) no Termux/Android com `chroot-distro` + `cdocker`

> Fork mantido por **[camillanapoles](https://github.com/camillanapoles/deepseek-harness-docker)** com suporte nativo e otimizado para **Termux / Android (`aarch64`)** e Linux usando **[`cdocker`](https://github.com/camillanapoles/cdocker)** sobre **`chroot-distro 3.3.0`** — preservando 100% da compatibilidade upstream (Docker, Podman e Helm).

Este guia explica como construir, operar, personalizar (portas, workspaces, múltiplas instâncias, plugins, modo headless, variante completa com Chromium/noVNC, Super Agent e SSH Runtime), fazer backup e diagnosticar a distro otimizada do **DeepSeek Harness (`dsh`)** rodando via `cdocker` / `cdocker-compose` sobre `chroot-distro 3.3.0` no Termux.

---

## 1. Visão Geral da Distro Otimizada

- **Imagem local padrão**: `localhost/deepseek-harness:0.2.3-alpha.2-r1-cdocker` (`linux/arm64`)
- **Base**: `node:24.22.3-trixie-slim` (Debian 13 Trixie + `glibc 2.41` + Node.js `v24.22.3`)
- **Binários incluídos**: `dsh` (`0.2.3-alpha.2`), `pnpm` (`10.15.1`), `node-pty` nativo ARM64, `tini`, `git`, `ripgrep` (`rg`), `jq`, `curl`, `wget`, `python3`, `rsync`, `ssh`, `zip`/`unzip`, `xz`, `less`, `file`, `procps`
- **Usuário dentro do container**: `node` (`UID 1000`, não-root)
- **Isolamento Android ativo**:
  - `CD_USE_NS=1` (namespaces `mnt`, `pid`, `uts`, `ipc`, `user`, `cgroup`)
  - Shields somente-leitura vazios em `/system`, `/data`, `/vendor`, `/product`, `/apex`, `/sdcard`, `/storage` etc.
  - `DSH_WEB_RELAY_DISABLED=1`: mantém a Web UI estritamente em `127.0.0.1` (nunca exposta na Wi-Fi/rede móvel)
  - `TINI_SUBREAPER=1`: coleta automática de processos zumbis sem warnings

---

## 2. Comandos do Dia a Dia (`Makefile`)

A partir de `~/deepseek-harness-docker`:

```bash
cd ~/deepseek-harness-docker

# Subir em segundo plano (usa a imagem já construída)
make cdocker-up

# Ver status dos containers
make cdocker-ps

# Ver logs e copiar a URL com token (http://127.0.0.1:3080/?token=...)
make cdocker-logs

# Abrir um shell bash interativo dentro do container rodando
make cdocker-shell

# Parar e remover o container (os volumes dsh-home e dsh-workspace são preservados!)
make cdocker-down

# Reiniciar rápido sem remover o container
cdocker restart deepseek-harness-docker-deepseek-harness-1
```

> **Dica**: Para obter **apenas** a URL atual com token em uma linha:
> ```bash
> cdocker logs deepseek-harness-docker-deepseek-harness-1 | grep 'dsh web:' | tail -n 1
> ```

---

## 3. Como Mudar Portas

No `chroot-distro`, os containers compartilham a pilha de rede do host Android. O [`compose.cdocker.yaml`](compose.cdocker.yaml) repassa `DSH_PORT` diretamente para `--port` do `dsh`, sem proxy extra e sem ocupar a porta `3080`.

### Opção A — Via variável na linha de comando (recomendado)

```bash
# Mudar para a porta 4080 (recria o container preservando volumes)
DSH_PORT=4080 cdocker-compose -f compose.yaml -f compose.cdocker.yaml up -d --no-build --force-recreate

# Conferir a nova URL (http://127.0.0.1:4080/?token=...)
cdocker logs deepseek-harness-docker-deepseek-harness-1 | grep 'dsh web:' | tail -n 1
```

### Opção B — Persistir no arquivo `.env`

Crie ou edite `~/deepseek-harness-docker/.env` (já está no `.gitignore`):

```dotenv
DSH_PORT=4080
DSH_WORKSPACE=/data/data/com.termux/files/home/meu-projeto
```

Depois basta rodar:

```bash
make cdocker-down && make cdocker-up
make cdocker-logs
```

### Opção C — Via `cdocker run` direto (com mapeamento ou porta direta)

```bash
# Porta direta (recomendado no Android — sem proxy TCP intermediário)
cdocker run -d --name meu-dsh \
  -p 127.0.0.1:4080:4080 \
  -v meu-dsh-home:/home/node/.dsh \
  -v ~/meu-projeto:/workspace \
  localhost/deepseek-harness:0.2.3-alpha.2-r1-cdocker \
  web --patch /opt/deepseek-harness/web.cordis.patch.yml --no-open --port 4080

# Ou usando o TCP forwarder automático do cdocker (host 8080 -> container 3080)
cdocker run -d --name meu-dsh-fwd \
  -p 127.0.0.1:8080:3080 \
  -v meu-dsh-home:/home/node/.dsh \
  -v ~/meu-projeto:/workspace \
  localhost/deepseek-harness:0.2.3-alpha.2-r1-cdocker
```

> **Segurança**: mantenha sempre o prefixo `127.0.0.1:` nas portas. A Web UI do `dsh` pode executar código no container; nunca exponha `0.0.0.0:3080` diretamente em Wi-Fi público.

---

## 4. Montar Seu Próprio Projeto (`/workspace`) — Projeto Único vs Multi-Projetos

Por padrão, o `compose.cdocker.yaml` usa o volume nomeado isolado `dsh-workspace`. Você pode apontar `DSH_WORKSPACE` para uma pasta real do Termux em dois modelos:

- **Multi-projetos (mais prático para uso diário em 1 instância)**:
  Ex.: `DSH_WORKSPACE=/data/data/com.termux/files/home/dsh-projects`
  - Como `HOME=/workspace`, o seletor de diretórios da Web UI do `dsh` abre em `/workspace` e permite abrir sessões independentes em subpastas (`/workspace/projeto-a`, `/workspace/projeto-b`) sem recriar o container.
- **Projeto único (mais seguro / menor raio de impacto)**:
  Ex.: `DSH_WORKSPACE=/data/data/com.termux/files/home/dsh-projects/meu-app`
  - Mantém o agente confinado exclusivamente àquele repositório.

```bash
# Crie a pasta e garanta permissão de escrita para o UID 1000 (node) se necessário
mkdir -p ~/dsh-projects/meu-app
chmod 777 ~/dsh-projects/meu-app   # ou clone/crie os repos diretamente de dentro de `make cdocker-shell`

DSH_WORKSPACE=/data/data/com.termux/files/home/dsh-projects \
  cdocker-compose -f compose.yaml -f compose.cdocker.yaml up -d --no-build --force-recreate
```

> **Guardrail do `cdocker`**: **nunca** monte o `$HOME` inteiro (`/data/data/com.termux/files/home`), pois expõe `~/.ssh`, `.env`, credenciais e configs pessoais. Além disso, por segurança no Android root, o `cdocker` bloqueia bind mounts de `/`, `/system`, `/vendor`, `/data`, `/data/adb`, `/sdcard/Android/data` e dados de outros apps. Monte sempre uma pasta dedicada dentro de `$HOME` ou em `/sdcard/<sua-pasta>`.

---

## 5. Rodar Múltiplas Instâncias Simultâneas

Use `-p <nome-do-projeto>` + portas diferentes + workspaces distintos:

```bash
# Instância 1 (porta 3080 — projeto padrão)
make cdocker-up

# Instância 2 (porta 3081 — projeto isolado com seu próprio volume dsh-home)
DSH_PORT=3081 DSH_WORKSPACE=~/projetos/app2 \
  cdocker-compose -p dsh-app2 -f compose.yaml -f compose.cdocker.yaml up -d --no-build

# Ver logs / parar apenas a Instância 2
cdocker-compose -p dsh-app2 -f compose.yaml -f compose.cdocker.yaml logs -f
cdocker-compose -p dsh-app2 -f compose.yaml -f compose.cdocker.yaml down
```

---

## 6. Modo CLI / Headless e Comandos Avulsos

### Executar comandos dentro da instância já em execução (instantâneo)

```bash
# Abrir shell interativo como usuário node (UID 1000)
cdocker exec -u node deepseek-harness-docker-deepseek-harness-1 bash

# Conferir versões
cdocker exec -u node deepseek-harness-docker-deepseek-harness-1 dsh --version
cdocker exec -u node deepseek-harness-docker-deepseek-harness-1 pnpm --version

# Rodar uma tarefa headless aproveitando o mesmo container e volumes
cdocker exec -u node \
  -e DEEPSEEK_API_KEY="sk-..." \
  deepseek-harness-docker-deepseek-harness-1 \
  dsh --profile headless --help
```

### Container one-off descartável (`--rm`)

```bash
cdocker run --rm \
  -v ~/projetos/meu-app:/workspace \
  -e DEEPSEEK_API_KEY="sk-..." \
  localhost/deepseek-harness:0.2.3-alpha.2-r1-cdocker \
  --profile headless --help
```

---

## 7. Rebuild, Variantes e Customizações de Build

Todos os builds usam `CD_USE_ISOLATION=1`, `CD_DOWNLOAD_WORKERS=8`, cache mounts `apt`/`npm` e cache persistente local em `.cdocker-cache/`.

| Objetivo | Comando |
| :--- | :--- |
| **Rebuild padrão (`runtime-slim`)** | `make cdocker-build` |
| **Incluir `gcc`/`make` (`build-essential`) no runtime slim** | `make cdocker-build INCLUDE_BUILD_TOOLS=1` |
| **Variante completa com Chromium + noVNC + Browser Use** | `make cdocker-build-full` |
| **Variante completa incluindo fontes CJK (~350 MB extras)** | `make cdocker-build-full INSTALL_CJK_FONTS=1` |
| **Super Agent + Market + Chromium/noVNC + `gh` + `tmux` + `git-lfs` + SSH Runtime** | `make cdocker-build-superagent` |
| **Atualizar versão do `@deepseek-ai/dsh`** | `make cdocker-build DSH_VERSION=0.2.3-alpha.3 CDOCKER_IMAGE_VERSION=0.2.3-alpha.3-r1-cdocker` |
| **Rodar smoke test completo (7 etapas)** | `make cdocker-smoke` |

### Subindo o Super Agent + Market + SSH Runtime (pilha mais completa)

Constrói sobre `cdocker-full` adicionando `dshmarket` (`1.66.9`), `dsh-superagent` (`6337fc8`), `tmux`, `git-lfs`, `gh` CLI (`2.103.3`) e um servidor **SSH non-root (`UID 1000`) em loopback** (`127.0.0.1:2222`, somente chave pública):

```bash
cd ~/deepseek-harness-docker

# 1. Build (usa cache local .cdocker-cache)
make cdocker-build-superagent

# 2. Subir em projeto isolado (-p dsh-superagent, volumes próprios)
#    (se a porta 3080 estiver ocupada pelo slim, rode `make cdocker-down` antes ou mude DSH_SUPERAGENT_PORT)
make cdocker-superagent-up

# 3. Ver URL com token e porta SSH ativa
make cdocker-superagent-logs

# 4. Conectar via SSH direto do Termux (usa ~/.ssh/id_ed25519 automaticamente)
make cdocker-superagent-ssh
# ou diretamente:
ssh -p 2222 node@127.0.0.1

# 5. Parar / remover preservando volumes (dsh-superagent-home e workspace)
make cdocker-superagent-down
```

#### Customizar portas e workspace do Super Agent

```bash
DSH_SUPERAGENT_PORT=3090 DSH_DESKTOP_PORT=6090 DSH_SSH_PORT=2223 \
DSH_SUPERAGENT_WORKSPACE=/data/data/com.termux/files/home/dsh-projects/dsh-superagent--workspace \
  cdocker-compose -p dsh-superagent -f compose.yaml -f compose.cdocker-superagent.yaml up -d --no-build --force-recreate
```

#### Trabalhando via SSH Runtime (entrada e saída)

- **Entrada (Termux / VS Code Remote-SSH / `scp` / `rsync` / `tmux`)**:
  - O `sshd` roda sem root (`USER node`, `UID 1000`) estritamente em `127.0.0.1:${DSH_SSH_PORT:-2222}`, com `PasswordAuthentication no`, `PermitRootLogin no` e host key persistida em `/home/node/.dsh/ssh/ssh_host_ed25519_key`.
  - A chave pública `~/.ssh/id_ed25519.pub` do Termux é montada somente-leitura em `/run/dsh-ssh/id_ed25519.pub` e adicionada automaticamente a `/home/node/.dsh/ssh/authorized_keys` (mantenha `~/.ssh/id_ed25519.pub` em `0644` e a chave privada `~/.ssh/id_ed25519` em `0600`).
  - Você também pode adicionar chaves extras direto em `/home/node/.dsh/ssh/authorized_keys` ou via variável `DSH_SSH_AUTHORIZED_KEYS`.
  - Para desabilitar o `sshd`, defina `DSH_SSH_ENABLED=0`.
  - Exemplo de sessão persistente com `tmux` via SSH:
    ```bash
    ssh -t -p 2222 node@127.0.0.1 'tmux new-session -A -s dev'
    ```
- **Saída (GitHub / GitLab / servidores remotos a partir do container)**:
  - O cliente SSH dentro do container já lê automaticamente `/home/node/.dsh/ssh/id_ed25519` e `/home/node/.dsh/ssh/known_hosts` (nunca grava chaves privadas dentro de `/workspace`).
  - Para gerar uma chave persistente do container para o GitHub/GitLab:
    ```bash
    ssh -p 2222 node@127.0.0.1 dsh-ssh-keygen
    ```
  - Para autenticar o `gh` CLI (persistido em `/home/node/.dsh/gh-superagent`):
    ```bash
    ssh -t -p 2222 node@127.0.0.1 gh auth login
    ```

### Subindo a variante `runtime-full` (sem Super Agent/Market)

O `make cdocker-build-full` apenas constrói a imagem `localhost/deepseek-harness:0.2.3-alpha.2-r1-cdocker-full`. Depois do build, escolha uma das opções:

**Opção 1 — Substituir a instância da porta `3080` (reaproveitando os volumes `dsh-home` e `dsh-workspace`):**

```bash
cd ~/deepseek-harness-docker
make cdocker-down

cdocker run -d --name deepseek-harness-full \
  -p 127.0.0.1:3080:3080 \
  -p 127.0.0.1:6080:6080 \
  -v deepseek-harness-docker_dsh-home:/home/node/.dsh \
  -v deepseek-harness-docker_dsh-workspace:/workspace \
  -e DSH_WEB_RELAY_DISABLED=1 \
  -e DSH_DESKTOP_ENABLED=1 \
  -e DSH_BROWSER_USE_ENABLED=1 \
  -e TINI_SUBREAPER=1 \
  -e npm_config_store_dir=/home/node/.dsh/pnpm-store \
  localhost/deepseek-harness:0.2.3-alpha.2-r1-cdocker-full

cdocker logs deepseek-harness-full | grep 'dsh web:' | tail -n 1
```

**Opção 2 — Rodar em paralelo com o `slim` (ex.: Web UI na `3082` + noVNC na `6080`):**

```bash
cdocker run -d --name deepseek-harness-full \
  -p 127.0.0.1:3082:3082 \
  -p 127.0.0.1:6080:6080 \
  -v dsh-full-home:/home/node/.dsh \
  -v dsh-full-workspace:/workspace \
  -e DSH_WEB_RELAY_DISABLED=1 \
  -e DSH_DESKTOP_ENABLED=1 \
  -e DSH_BROWSER_USE_ENABLED=1 \
  -e TINI_SUBREAPER=1 \
  -e npm_config_store_dir=/home/node/.dsh/pnpm-store \
  localhost/deepseek-harness:0.2.3-alpha.2-r1-cdocker-full \
  web --patch /opt/deepseek-harness/web.cordis.patch.yml --no-open --port 3082
```

---

## 8. Instalar e Gerenciar Plugins (`dsh plugin`)

O `dsh plugin --profile web ...` encaminha comandos diretamente ao `pnpm` no diretório do perfil (`/home/node/.dsh/profiles/web`). Sempre use `DSH_HOME=/home/node/.dsh` e `npm_config_store_dir=/home/node/.dsh/pnpm-store` para manter os plugins e o store do `pnpm` persistidos no mesmo filesystem do volume `dsh-home`.

> Nos comandos abaixo, troque `deepseek-harness-docker-deepseek-harness-1` pelo nome do seu container (ex.: `deepseek-harness-full`) caso esteja usando outra instância.

### Via Git (URL + commit fixo)

```bash
cdocker exec -u node \
  -e DSH_HOME=/home/node/.dsh \
  -e npm_config_store_dir=/home/node/.dsh/pnpm-store \
  deepseek-harness-docker-deepseek-harness-1 \
  dsh plugin --profile web add --ignore-scripts --config.auto-install-peers=false \
  'git+https://github.com/AI-Scarlett/DSH-Store.git#2c77452d245eccfb909205d7b520d7f39a30775e'
```

### Via pasta local (no dispositivo)

O diretório precisa estar acessível dentro do container — copie para `/home/node/.dsh/local-plugins/` (persistente) ou use uma pasta já montada em `/workspace/`:

```bash
# Copiar pasta local do Termux para dentro do volume persistente dsh-home
cdocker exec -u node deepseek-harness-docker-deepseek-harness-1 mkdir -p /home/node/.dsh/local-plugins
cdocker cp ~/meu-plugin deepseek-harness-docker-deepseek-harness-1:/home/node/.dsh/local-plugins/meu-plugin

# Instalar com `file:` (cópia) ou `link:` (desenvolvimento vivo)
cdocker exec -u node \
  -e DSH_HOME=/home/node/.dsh \
  -e npm_config_store_dir=/home/node/.dsh/pnpm-store \
  deepseek-harness-docker-deepseek-harness-1 \
  dsh plugin --profile web add --ignore-scripts --config.auto-install-peers=false \
  file:/home/node/.dsh/local-plugins/meu-plugin
```

### Via arquivo `.tgz` local

```bash
cdocker cp ./meu-plugin-1.0.0.tgz deepseek-harness-docker-deepseek-harness-1:/tmp/meu-plugin-1.0.0.tgz

cdocker exec -u node \
  -e DSH_HOME=/home/node/.dsh \
  -e npm_config_store_dir=/home/node/.dsh/pnpm-store \
  deepseek-harness-docker-deepseek-harness-1 \
  dsh plugin --profile web add --ignore-scripts --config.auto-install-peers=false \
  /tmp/meu-plugin-1.0.0.tgz
```

### Recarregar, listar e remover plugins

Após instalar ou atualizar um plugin, reinicie o container para o `dsh web` carregá-lo:

```bash
# Reiniciar e obter a nova URL com token
cdocker restart deepseek-harness-docker-deepseek-harness-1
cdocker logs deepseek-harness-docker-deepseek-harness-1 | grep 'dsh web:' | tail -n 1

# Listar plugins instalados no perfil web
cdocker exec -u node -e DSH_HOME=/home/node/.dsh \
  deepseek-harness-docker-deepseek-harness-1 dsh plugin --profile web list

# Remover um plugin
cdocker exec -u node -e DSH_HOME=/home/node/.dsh -e npm_config_store_dir=/home/node/.dsh/pnpm-store \
  deepseek-harness-docker-deepseek-harness-1 dsh plugin --profile web remove <nome-do-pacote>
```

---

## 9. Persistência, Backup e Limpeza

### Onde ficam os dados persistentes no host Termux

- **Estado do `dsh` (`dsh-home`)** — perfis, credenciais, sessões, plugins:
  `$PREFIX/var/lib/cdocker/volumes/deepseek-harness-docker_dsh-home/_data`
- **Workspace padrão (`dsh-workspace`)**:
  `$PREFIX/var/lib/cdocker/volumes/deepseek-harness-docker_dsh-workspace/_data`
- **Cache local de build**:
  `~/deepseek-harness-docker/.cdocker-cache`

### Backup do `dsh-home` antes de upgrades

```bash
tar -czf ~/dsh-home-backup-$(date +%Y%m%d).tar.gz \
  -C "$PREFIX/var/lib/cdocker/volumes/deepseek-harness-docker_dsh-home" _data
```

### Limpeza de recursos

```bash
# Remover container preservando volumes (padrão seguro)
make cdocker-down

# Remover container E apagar volumes (CUIDADO: apaga sessões e credenciais salvas!)
cdocker-compose -f compose.yaml -f compose.cdocker.yaml down -v

# Limpar cache de build do cdocker/chroot-distro
cdocker buildx prune
rm -rf ~/deepseek-harness-docker/.cdocker-cache

# Limpar containers parados do cdocker (nunca mexe em distros standalone do chroot-distro)
cdocker system prune
```

---

## 10. Verificação de Segurança e Troubleshooting

### Confirmar isolamento Android e porta loopback

```bash
# 1. /system e /data devem retornar totalmente vazios dentro do container
cdocker exec deepseek-harness-docker-deepseek-harness-1 sh -c 'echo SYS=$(ls -A /system) DATA=$(ls -A /data)'

# 2. Confirmar que o processo escuta apenas em 127.0.0.1
su -c 'ss -tlnp | grep 3080'
```

### Problemas comuns

| Sintoma | Causa provável | Solução |
| :--- | :--- | :--- |
| `port 3080 is already in use` | Outra instância ou app já usando `3080` | Suba com `DSH_PORT=4080` ou pare a instância anterior (`make cdocker-down`) |
| `EACCES: permission denied` em `/workspace` (bind host) | Pasta host criada com `0700` pelo `u0_a430` do Termux | Rode `chmod 777 <pasta-do-projeto>` ou use volume nomeado `dsh-workspace` |
| `HTTP 401` ao abrir `http://127.0.0.1:3080/` | Acesso sem o `?token=...` inicial | Copie a URL completa com `?token=...` de `make cdocker-logs` |
| Container preso após reboot do celular | Mounts/sessões órfãs | Rode `cdocker rm -f deepseek-harness-docker-deepseek-harness-1 && make cdocker-up` (volumes continuam intactos) |
| Logs antigos misturados no `run.log` | `chroot-distro` faz append em `run.log` entre reinícios | Recrie o container limpo com `make cdocker-down && make cdocker-up` |
