# Beyond TV

Sistema de *digital signage* **auto-hospedado** para redes locais. Com ele você
controla várias TVs Android a partir de um painel web que roda no seu próprio PC.

![Lista de TVs no dashboard](docs/img/dashboard-tvs.png)

## Guia rápido

Você precisa de um PC com Windows e de TVs (ou TV boxes) Android 7 ou mais
novo, todos na mesma rede.

1. Baixe em [Releases](https://github.com/abiass/beyond-TV/releases/latest)
   o `beyond-tv-…-setup.exe` e o `beyond-tv-….apk`.
2. **No PC:** rode o `beyond-tv-…-setup.exe`. Ele instala o servidor como
   serviço do Windows, que liga junto com o PC (mesmo sem ninguém logado),
   e libera o firewall em redes privadas.
3. Abra o atalho **Beyond TV** (na área de trabalho ou no Menu Iniciar) e
   crie o administrador. O painel abre numa janela própria.
4. **Na TV:** instale o APK por pen drive ou `adb`
   ([passo a passo](docs/instalacao-tv.md)) e abra o app.
5. A TV acha o servidor sozinha (se não achar, use **Digitar IP** com o IP
   do PC) e aparece no painel em **Aguardando aprovação**. Confira o código
   de 4 dígitos que está na tela da TV e clique em **Aprovar**. Também dá
   para parear digitando um código gerado em **Adicionar TV**.
6. Cadastre sites, imagens e vídeos em **Mídia**, monte playlists e escolha
   o que cada TV (ou grupo de TVs) exibe. Em **Agenda** você troca o
   conteúdo por dia e horário.

Só um PC da rede precisa do instalador: é ele que guarda os dados e fala com
as TVs. Os outros PCs acessam o painel pelo navegador, em
`http://<IP-desse-PC>:8787`.

### Instalação no PC

- **Atualizar:** rode o instalador da versão nova por cima. TVs, mídias e
  login continuam lá.
- **Já usava o `Iniciar Beyond TV.bat`?** Feche a janela dele e rode o
  instalador. Ele pergunta se você quer importar os dados: escolha a pasta
  do `.bat` e as TVs continuam pareadas, sem refazer nada.
- **Onde ficam os dados:** `C:\ProgramData\BeyondTV\data` (banco e mídias).
  Os registros do servidor ficam em `C:\ProgramData\BeyondTV\logs`. Para
  fazer backup, pare o serviço *Beyond TV* (em `services.msc`) e copie a
  pasta `data`.
- **"O Windows protegeu o computador":** o instalador não tem assinatura
  digital paga, então o Windows avisa na primeira vez. Clique em **Mais
  informações** e depois em **Executar assim mesmo**.
- **As TVs não acham o PC:** o firewall é liberado só em redes privadas e
  de domínio. Se o Windows marcou a rede como pública, mude em
  *Configurações → Rede e Internet → Propriedades*.
- **Desinstalar:** pelo *Adicionar ou remover programas*. O desinstalador
  pergunta se apaga os dados também.
- **Sem instalar:** o `beyond-tv-server-…-windows-x64.zip` é a versão
  portátil. Descompacte, dê dois cliques em `Iniciar Beyond TV.bat` e abra
  `http://localhost:8787`. Os dados ficam na pasta `data`, ao lado do `.bat`.

| Mídia | Playlist | Agenda |
|-------|----------|--------|
| ![Biblioteca de mídia](docs/img/dashboard-midia.png) | ![Editor de playlist](docs/img/dashboard-playlist.png) | ![Agenda semanal de um grupo](docs/img/dashboard-agenda.png) |

## Como funciona

1. Você roda o **servidor Beyond TV** no PC e abre o **dashboard** no navegador.
2. Instala o **app Beyond TV** (APK) em cada TV Android.
3. No dashboard, clica em **Adicionar TV** e recebe um código.
4. Digita esse código na TV. Pronto, ela está pareada.
5. Agora você escolhe o que cada TV exibe: sites e dashboards, imagens, vídeos e
   playlists. Também dá para agendar conteúdos por horário.

## Componentes

| Pasta | O que é | Tecnologia |
|-------|---------|------------|
| `apps/server` | API, tempo real, descoberta na rede | Dart (shelf) + SQLite |
| `apps/dashboard` | Painel de administração | Flutter Web |
| `apps/tv` | Player para Android TV | Flutter (Android) |
| `packages/beyond_protocol` | Modelos compartilhados | Dart |

## Rodando localmente

Pré-requisitos: Flutter SDK (stable, Dart ≥ 3.6) e, para o app da TV, Android
SDK com o emulador Android TV. Detalhes na
[seção 14 do plano](docs/PLANO_DE_DESENVOLVIMENTO.md#14-ambiente-de-desenvolvimento).

```sh
flutter pub get        # na raiz: resolve todo o workspace de uma vez
```

| O quê | Comando | Resultado |
|-------|---------|-----------|
| Servidor | `dart run apps/server/bin/server.dart` | `http://localhost:8787/health` |
| Dashboard pelo servidor | `cd apps/dashboard && flutter build web`, depois rode o servidor | `http://localhost:8787/` |
| Dashboard (só a interface) | `cd apps/dashboard && flutter run -d chrome` | Abre o painel no Chrome, mas sem falar com a API |
| App da TV | `cd apps/tv && flutter run` | Instala no emulador/TV conectada |
| APK de debug | `cd apps/tv && flutter build apk --debug` | `apps/tv/build/app/outputs/flutter-apk/` |
| Análise | `flutter analyze` (na raiz) | Analisa todos os pacotes |
| Testes | `dart test` ou `flutter test` dentro de cada pacote | |

O dashboard chama a API na mesma origem em que foi aberto, e o servidor recusa
requisições de outra origem (proteção contra CSRF). Para testar login e as
telas que usam dados, compile com `flutter build web` e abra pelo servidor.

O servidor aceita `--port`, `--discovery-port`, `--data-dir`, `--web-dir` e
`--log-level` (ou as variáveis `BEYOND_PORT`, `BEYOND_DISCOVERY_PORT`,
`BEYOND_DATA_DIR`, `BEYOND_WEB_DIR` e `BEYOND_LOG_LEVEL`, veja o
[.env.example](.env.example)). Os caminhos padrão consideram que o servidor
roda a partir da raiz do repositório. Use
`dart run apps/server/bin/server.dart --help` para ver todas as opções.

### Pareando uma TV em desenvolvimento

1. Rode o servidor e abra `http://localhost:8787/` (com o dashboard
   compilado). Na primeira vez, crie o administrador.
2. Clique em **Adicionar TV** e anote o código.
3. Abra o app na TV. Ele procura o servidor na rede; escolha-o e digite o
   código. No **emulador** a descoberta não alcança o PC: use **Digitar IP**
   com `10.0.2.2` (o endereço do PC visto de dentro do emulador).

Detalhes do fluxo em [docs/protocolo.md](docs/protocolo.md). Para instalar numa
TV de verdade (adb, pen drive, abrir ao ligar e modo quiosque), veja
[docs/instalacao-tv.md](docs/instalacao-tv.md).

### Gerando a release

| O quê | Comando | Resultado |
|-------|---------|-----------|
| Servidor para Windows | `powershell -ExecutionPolicy Bypass -File tool\build-server-windows.ps1` | `dist\beyond-tv-<versão>-setup.exe` e `dist\beyond-tv-server-<versão>-windows-x64.zip` |
| APK assinado | `cd apps/tv && flutter build apk --release` | `apps/tv/build/app/outputs/flutter-apk/app-release.apk` |

O instalador precisa do [Inno Setup 6](https://jrsoftware.org/isinfo.php)
(`winget install JRSoftware.InnoSetup`). Sem ele, o script gera só o zip. O
script baixa o [WinSW](https://github.com/winsw/winsw), que roda o servidor
como serviço do Windows, e confere o hash do arquivo. Os arquivos do
instalador ficam em `tool/installer/`.

O APK de release precisa do `apps/tv/android/key.properties` (veja a seção
de assinatura em [docs/instalacao-tv.md](docs/instalacao-tv.md)). Guarde a
keystore com cuidado: sem ela, as próximas versões não instalam por cima.

### Problemas conhecidos no Windows

- **Caminho com acento ou espaço** (ex.: `Área de Trabalho`): o `dart test`
  falha com *"package_config.json did not contain its own root package"* e o
  Gradle também costuma se perder. Clone o projeto num caminho simples, como
  `C:\dev\beyond-TV`, ou crie uma unidade virtual:

  ```powershell
  subst X: "C:\caminho\com\acento"   # depois trabalhe a partir de X:\
  subst X: /D                         # remove a unidade
  ```

- **NDK ausente** (*"sdkmanager did not install NDK …"*): instale a versão
  pedida no erro pelo Android Studio (*SDK Manager → SDK Tools → NDK*) ou por
  linha de comando, com aspas por causa do `;`:

  ```powershell
  sdkmanager --sdk_root=<pasta-do-sdk> "ndk;<versão>"
  ```

- **Kotlin "Could not close incremental caches"** no `flutter build apk`:
  acontece quando o projeto e o cache do pub estão em discos diferentes
  (ex.: `C:` e `D:`). Desligue a compilação incremental do Kotlin nesse
  build:

  ```powershell
  flutter build apk --debug --android-project-arg=kotlin.incremental=false
  ```

## Privacidade

Tudo roda **na sua rede local**. O projeto não usa nuvem nem telemetria e não
envia dados a terceiros.

## Contribuindo

Veja o [CONTRIBUTING.md](CONTRIBUTING.md). Para relatar uma falha de
segurança, siga o [SECURITY.md](SECURITY.md).

## Licença

Distribuído sob a licença [MIT](LICENSE).
