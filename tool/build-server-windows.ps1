# Gera o servidor para Windows: o instalador e a versão portátil (zip com o
# executável, as DLLs nativas, o dashboard compilado e o .bat).
#
# Uso (na raiz do repositório):
#   powershell -ExecutionPolicy Bypass -File tool\build-server-windows.ps1
#
# Resultado em dist\:
#   beyond-tv-<versão>-setup.exe                instalador (precisa do Inno Setup 6)
#   beyond-tv-server-<versão>-windows-x64\      versão portátil, pronta para uso
#   beyond-tv-server-<versão>-windows-x64.zip   o mesmo, compactado
#
# Sem o Inno Setup (winget install JRSoftware.InnoSetup), gera só o zip.

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot

# O dart build e o Gradle se perdem em caminhos com acento ou espaço.
if ($root -match '[^\x21-\x7E]') {
  throw "Caminho com acento ou espaço: $root`nUse uma unidade virtual (subst X: `"$root`") e rode a partir de X:\. Veja o README."
}

$pubspec = Get-Content (Join-Path $root 'apps\server\pubspec.yaml')
$version = ($pubspec | Select-String '^version:\s*(\S+)').Matches[0].Groups[1].Value
$name = "beyond-tv-server-$version-windows-x64"
$dist = Join-Path $root 'dist'
$out = Join-Path $dist $name

# Quem roda o .bat direto do dist\ tem os dados (TVs, mídias, login) em
# data\. Remontar a pasta apagaria tudo, então para antes de compilar.
if (Test-Path (Join-Path $out 'data')) {
  throw "$out\data tem dados de um servidor em uso. Mova a pasta data para fora de dist\ (ou instale pelo setup.exe e importe os dados) antes de gerar o pacote."
}

function Invoke-Step([string]$title, [string]$dir, [scriptblock]$cmd) {
  Write-Host "==> $title" -ForegroundColor Cyan
  Push-Location $dir
  try {
    & $cmd
    if ($LASTEXITCODE -ne 0) { throw "Falhou: $title (código $LASTEXITCODE)" }
  } finally {
    Pop-Location
  }
}

# Sem CDN: o dashboard precisa abrir em redes sem internet.
Invoke-Step 'Dashboard (flutter build web)' (Join-Path $root 'apps\dashboard') {
  flutter build web --release --no-web-resources-cdn --no-wasm-dry-run
}

$cliOut = Join-Path $root 'apps\server\build\release-cli'
Invoke-Step 'Servidor (dart build cli)' (Join-Path $root 'apps\server') {
  dart build cli --output $cliOut
}

Write-Host "==> Montando $name" -ForegroundColor Cyan
if (Test-Path $out) { Remove-Item -Recurse -Force $out }
New-Item -ItemType Directory -Force $out | Out-Null

# bin\ e lib\ ficam lado a lado: o executável acha as DLLs em ..\lib.
Copy-Item -Recurse (Join-Path $cliOut 'bundle\bin') (Join-Path $out 'bin')
Copy-Item -Recurse (Join-Path $cliOut 'bundle\lib') (Join-Path $out 'lib')
Rename-Item (Join-Path $out 'bin\server.exe') 'beyond-tv-server.exe'
Copy-Item -Recurse (Join-Path $root 'apps\dashboard\build\web') (Join-Path $out 'web')
Copy-Item (Join-Path $root 'LICENSE') $out

# O .bat fica em ASCII: o cmd.exe não lê UTF-8 por padrão.
$bat = @'
@echo off
rem Inicia o servidor Beyond TV. Os dados ficam na pasta "data" ao lado.
cd /d "%~dp0"
bin\beyond-tv-server.exe --web-dir web --data-dir data %*
pause
'@
[IO.File]::WriteAllText((Join-Path $out 'Iniciar Beyond TV.bat'), $bat.Replace("`n", "`r`n"), [Text.Encoding]::ASCII)

$readme = @"
Beyond TV - servidor $version para Windows
==========================================

Esta é a versão portátil. Para instalar de vez (o servidor sobe junto com
o PC e o painel ganha um atalho), prefira o beyond-tv-$version-setup.exe.

1. Dê dois cliques em "Iniciar Beyond TV.bat".
   Na primeira vez, o Windows pergunta sobre o firewall: permita o acesso
   em redes PRIVADAS (porta 8787/TCP e 8788/UDP).
2. Abra http://localhost:8787 no navegador e crie o administrador.
3. Instale o APK nas TVs e clique em "Adicionar TV" no painel.

Os dados (banco e mídias) ficam na pasta "data". Para atualizar o
servidor, troque os outros arquivos e mantenha a pasta "data".

Para ver as opções (porta, pasta de dados, nível de log):
  bin\beyond-tv-server.exe --help

Documentação: https://github.com/abiass/beyond-TV
"@
[IO.File]::WriteAllText((Join-Path $out 'LEIA-ME.txt'), $readme.Replace("`n", "`r`n"), (New-Object Text.UTF8Encoding $true))

$zip = "$out.zip"
if (Test-Path $zip) { Remove-Item -Force $zip }
Compress-Archive -Path $out -DestinationPath $zip
Write-Host "==> Pronto: $zip" -ForegroundColor Green

# ---------- Instalador ----------

$iscc = @(
  (Get-Command iscc.exe -ErrorAction SilentlyContinue).Source,
  "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
  "$env:ProgramFiles\Inno Setup 6\ISCC.exe",
  "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe"
) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1

if (-not $iscc) {
  Write-Warning 'Inno Setup 6 não encontrado: o instalador não foi gerado. Instale com "winget install JRSoftware.InnoSetup" e rode de novo.'
  return
}

# WinSW: transforma o servidor num serviço do Windows. Versão e hash fixos;
# a variante .NET 4.6.1 usa o .NET que já vem no Windows 10 e 11.
$winswVersion = '2.12.0'
$winswSha256 = 'B5066B7BBDFBA1293E5D15CDA3CAAEA88FBEAB35BD5B38C41C913D492AADFC4F'
$winsw = Join-Path $root "apps\server\build\winsw-$winswVersion\WinSW.NET461.exe"
if (-not (Test-Path $winsw) -or (Get-FileHash $winsw -Algorithm SHA256).Hash -ne $winswSha256) {
  Write-Host "==> Baixando WinSW $winswVersion" -ForegroundColor Cyan
  New-Item -ItemType Directory -Force (Split-Path $winsw) | Out-Null
  [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
  Invoke-WebRequest -UseBasicParsing -OutFile $winsw `
    "https://github.com/winsw/winsw/releases/download/v$winswVersion/WinSW.NET461.exe"
  $hash = (Get-FileHash $winsw -Algorithm SHA256).Hash
  if ($hash -ne $winswSha256) {
    Remove-Item -Force $winsw
    throw "WinSW baixado com hash inesperado ($hash). Download corrompido ou adulterado."
  }
}

Invoke-Step 'Instalador (Inno Setup)' (Join-Path $root 'tool\installer') {
  & $iscc /Q "/DAppVersion=$version" "/DBundleDir=$out" "/DWinSW=$winsw" "/DOutputDir=$dist" beyond-tv.iss
}

Write-Host "==> Pronto: $(Join-Path $dist "beyond-tv-$version-setup.exe")" -ForegroundColor Green
