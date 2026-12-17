; Instalador do Beyond TV para Windows (Inno Setup 6).
;
; Não compile este arquivo direto: rode tool\build-server-windows.ps1, que
; gera o servidor e o dashboard e passa as definições abaixo para o ISCC.
;
; O que o instalador faz:
;   - copia o servidor e o dashboard para Arquivos de Programas\Beyond TV;
;   - registra o servidor como serviço do Windows (WinSW), que sobe junto
;     com o PC, mesmo sem ninguém logado, e volta sozinho se cair;
;   - libera o firewall em redes privadas e de domínio (8787/TCP e 8788/UDP);
;   - cria o atalho "Beyond TV", que abre o painel numa janela própria;
;   - opcionalmente, importa os dados de quem já usava o .bat.
;
; Os dados ficam em C:\ProgramData\BeyondTV (data e logs) e sobrevivem a
; atualizações. Na desinstalação, o usuário escolhe se apaga ou não.

#ifndef AppVersion
  #error Defina AppVersion: gere o instalador com tool\build-server-windows.ps1
#endif
#ifndef BundleDir
  #error Defina BundleDir (pasta com bin, lib e web do servidor)
#endif
#ifndef WinSW
  #error Defina WinSW (caminho do WinSW.NET461.exe)
#endif
#ifndef OutputDir
  #define OutputDir "..\..\dist"
#endif

#define AppName "Beyond TV"
#define AppUrl "https://github.com/abiass/beyond-TV"
#define PanelUrl "http://localhost:8787"
#define ServerExe "beyond-tv-server.exe"
#define ServiceExe "beyond-tv-service.exe"
#define FirewallRule "Beyond TV"

[Setup]
; Não mude o AppId: é por ele que uma versão nova instala por cima da antiga.
AppId={{61E98520-03B2-4E2B-8AC0-6E9ACFE56695}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher={#AppName}
AppPublisherURL={#AppUrl}
AppSupportURL={#AppUrl}/issues
AppUpdatesURL={#AppUrl}/releases
DefaultDirName={autopf}\{#AppName}
DisableProgramGroupPage=yes
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
WizardStyle=modern
SetupIconFile=beyond-tv.ico
UninstallDisplayIcon={app}\beyond-tv.ico
UninstallDisplayName={#AppName}
OutputDir={#OutputDir}
OutputBaseFilename=beyond-tv-{#AppVersion}-setup
Compression=lzma2/max
SolidCompression=yes
; O serviço é parado pelo próprio script (PrepareToInstall).
CloseApplications=no

[Languages]
Name: "ptbr"; MessagesFile: "compiler:Languages\BrazilianPortuguese.isl"

[Tasks]
Name: "desktopicon"; Description: "Criar um atalho na área de trabalho"; GroupDescription: "Atalhos:"

[Dirs]
Name: "{commonappdata}\BeyondTV"; Flags: uninsneveruninstall
Name: "{commonappdata}\BeyondTV\data"; Flags: uninsneveruninstall
Name: "{commonappdata}\BeyondTV\logs"; Flags: uninsneveruninstall

[InstallDelete]
; Numa atualização, não deixa sobrar arquivo de versão antiga.
Type: filesandordirs; Name: "{app}\web"
Type: filesandordirs; Name: "{app}\lib"

[Files]
Source: "{#BundleDir}\bin\*"; DestDir: "{app}\bin"; Flags: ignoreversion recursesubdirs
Source: "{#BundleDir}\lib\*"; DestDir: "{app}\lib"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#BundleDir}\web\*"; DestDir: "{app}\web"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#BundleDir}\LICENSE"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#WinSW}"; DestDir: "{app}"; DestName: "{#ServiceExe}"; Flags: ignoreversion
Source: "beyond-tv-service.xml"; DestDir: "{app}"; Flags: ignoreversion
Source: "winsw-LICENSE.txt"; DestDir: "{app}"; Flags: ignoreversion
Source: "beyond-tv.ico"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
; Com o Edge (presente em todo Windows 10/11), o painel abre numa janela de
; aplicativo, sem barra de endereço. Sem ele, abre no navegador padrão.
Name: "{autoprograms}\{#AppName}"; Filename: "{code:EdgePath}"; Parameters: "--app={#PanelUrl}"; IconFilename: "{app}\beyond-tv.ico"; Comment: "Abre o painel do Beyond TV"; Check: HasEdge
Name: "{autodesktop}\{#AppName}"; Filename: "{code:EdgePath}"; Parameters: "--app={#PanelUrl}"; IconFilename: "{app}\beyond-tv.ico"; Comment: "Abre o painel do Beyond TV"; Tasks: desktopicon; Check: HasEdge
Name: "{autoprograms}\{#AppName}"; Filename: "{#PanelUrl}"; IconFilename: "{app}\beyond-tv.ico"; Check: not HasEdge
Name: "{autodesktop}\{#AppName}"; Filename: "{#PanelUrl}"; IconFilename: "{app}\beyond-tv.ico"; Tasks: desktopicon; Check: not HasEdge

[Run]
Filename: "{code:EdgePath}"; Parameters: "--app={#PanelUrl}"; Description: "Abrir o Beyond TV agora"; Flags: postinstall nowait skipifsilent runasoriginaluser; Check: HasEdge and IsServerRunning
Filename: "{#PanelUrl}"; Description: "Abrir o Beyond TV agora"; Flags: postinstall nowait skipifsilent shellexec runasoriginaluser; Check: (not HasEdge) and IsServerRunning

[UninstallRun]
Filename: "{app}\{#ServiceExe}"; Parameters: "stopwait"; Flags: runhidden waituntilterminated; RunOnceId: "StopService"
Filename: "{app}\{#ServiceExe}"; Parameters: "uninstall"; Flags: runhidden waituntilterminated; RunOnceId: "RemoveService"
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=""{#FirewallRule}"""; Flags: runhidden waituntilterminated; RunOnceId: "RemoveFirewallRule"

[Code]
var
  ImportPage: TInputOptionWizardPage;
  ImportDirPage: TInputDirWizardPage;
  ServerRunning: Boolean;

function BaseDir(): String;
begin
  Result := ExpandConstant('{commonappdata}\BeyondTV');
end;

function DataDir(): String;
begin
  Result := BaseDir() + '\data';
end;

function LogsDir(): String;
begin
  Result := BaseDir() + '\logs';
end;

function ServiceExePath(): String;
begin
  Result := ExpandConstant('{app}\{#ServiceExe}');
end;

function HasExistingData(): Boolean;
begin
  Result := FileExists(DataDir() + '\beyond.db');
end;

function IsServerRunning(): Boolean;
begin
  Result := ServerRunning;
end;

{ Caminho do msedge.exe, ou '' se o Edge não estiver instalado. }
function EdgePath(Param: String): String;
var
  Key: String;
begin
  Key := 'SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\msedge.exe';
  if not RegQueryStringValue(HKLM, Key, '', Result) then
    if not RegQueryStringValue(HKLM32, Key, '', Result) then
      if not RegQueryStringValue(HKCU, Key, '', Result) then
        Result := '';
  Result := RemoveQuotes(Result);
  if (Result <> '') and not FileExists(Result) then
    Result := '';
end;

function HasEdge(): Boolean;
begin
  Result := EdgePath('') <> '';
end;

function RunHidden(const FileName, Params: String): Integer;
var
  Code: Integer;
begin
  if Exec(FileName, Params, '', SW_HIDE, ewWaitUntilTerminated, Code) then
    Result := Code
  else
    Result := -1;
end;

{ True se há um beyond-tv-server.exe rodando fora desta instalação, como o
  aberto pelo "Iniciar Beyond TV.bat". Ele ocupa a porta 8787 e, se for
  importado com ele aberto, o banco pode vir pela metade. }
function OldServerRunning(): Boolean;
var
  Locator, Wmi, Procs, Proc: Variant;
  Path: String;
  I: Integer;
begin
  Result := False;
  try
    Locator := CreateOleObject('WbemScripting.SWbemLocator');
    Wmi := Locator.ConnectServer('.', 'root\CIMV2');
    Procs := Wmi.ExecQuery('SELECT ExecutablePath FROM Win32_Process WHERE Name = ''{#ServerExe}''');
    for I := 0 to Procs.Count - 1 do
    begin
      Proc := Procs.ItemIndex(I);
      if VarIsNull(Proc.ExecutablePath) then
        Path := ''
      else
        Path := Proc.ExecutablePath;
      if CompareText(Path, ExpandConstant('{app}\bin\{#ServerExe}')) <> 0 then
        Result := True;
    end;
  except
    { Sem WMI, segue: o pior caso é o serviço não conseguir abrir a porta. }
  end;
end;

{ Pasta "data" escolhida na página de importação. Aceita tanto a pasta do
  .bat quanto a própria pasta data. }
function ImportSource(): String;
var
  Dir: String;
begin
  Dir := RemoveBackslashUnlessRoot(ImportDirPage.Values[0]);
  if FileExists(AddBackslash(Dir) + 'beyond.db') then
    Result := Dir
  else
    Result := AddBackslash(Dir) + 'data';
end;

function WantsImport(): Boolean;
begin
  Result := (not HasExistingData()) and (ImportPage.SelectedValueIndex = 1);
end;

procedure InitializeWizard();
begin
  ImportPage := CreateInputOptionPage(wpSelectTasks,
    'Dados de uma instalação anterior',
    'Você já usa o Beyond TV pelo "Iniciar Beyond TV.bat"?',
    'Se já usa, o instalador traz as TVs pareadas, as mídias, as playlists e ' +
    'o login do administrador. A pasta antiga não é alterada.',
    True, False);
  ImportPage.Add('Não, começar do zero');
  ImportPage.Add('Sim, importar os dados da pasta do .bat');
  ImportPage.SelectedValueIndex := 0;

  ImportDirPage := CreateInputDirPage(ImportPage.ID,
    'Importar dados',
    'Onde está o "Iniciar Beyond TV.bat"?',
    'Escolha a pasta que tem o "Iniciar Beyond TV.bat" e a pasta "data".',
    False, '');
  ImportDirPage.Add('');
end;

function ShouldSkipPage(PageID: Integer): Boolean;
begin
  Result := False;
  { Numa atualização os dados já estão no lugar. }
  if PageID = ImportPage.ID then
    Result := HasExistingData()
  else if PageID = ImportDirPage.ID then
    Result := not WantsImport();
end;

function NextButtonClick(CurPageID: Integer): Boolean;
begin
  Result := True;
  if CurPageID = ImportDirPage.ID then
  begin
    if not FileExists(ImportSource() + '\beyond.db') then
    begin
      MsgBox('Não achei os dados do Beyond TV nessa pasta.' + #13#10#13#10 +
        'Escolha a pasta onde fica o "Iniciar Beyond TV.bat" (ela tem uma ' +
        'pasta "data" com o arquivo beyond.db).', mbError, MB_OK);
      Result := False;
    end;
  end
  else if CurPageID = wpReady then
  begin
    if OldServerRunning() then
    begin
      MsgBox('O Beyond TV antigo ainda está aberto.' + #13#10#13#10 +
        'Feche a janela preta do "Iniciar Beyond TV.bat" e clique em ' +
        'Instalar de novo.', mbError, MB_OK);
      Result := False;
    end;
  end;
end;

{ Numa atualização, para e remove o serviço antes de trocar os arquivos. Ele
  é registrado de novo no fim, já com a configuração da versão nova. }
function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := '';
  if FileExists(ServiceExePath()) then
  begin
    RunHidden(ServiceExePath(), 'stopwait');
    RunHidden(ServiceExePath(), 'uninstall');
  end;
end;

procedure ImportOldData();
var
  Src: String;
  Code: Integer;
begin
  Src := ImportSource();
  WizardForm.StatusLabel.Caption := 'Importando os dados da instalação anterior...';
  { robocopy: códigos abaixo de 8 indicam sucesso. }
  Code := RunHidden(ExpandConstant('{sys}\robocopy.exe'),
    '"' + Src + '" "' + DataDir() + '" /E /R:1 /W:1 /NP /NFL /NDL');
  if (Code < 0) or (Code >= 8) then
    MsgBox('Não consegui copiar os dados de:' + #13#10 + Src + #13#10#13#10 +
      'O Beyond TV vai começar vazio. Para importar depois, pare o serviço ' +
      '"Beyond TV" e copie o conteúdo da pasta data para:' + #13#10 + DataDir(),
      mbError, MB_OK);
end;

{ Espera o servidor responder em /health. }
function WaitForServer(Seconds: Integer): Boolean;
var
  Http: Variant;
  I: Integer;
begin
  Result := False;
  for I := 1 to Seconds do
  begin
    try
      Http := CreateOleObject('WinHttp.WinHttpRequest.5.1');
      Http.SetTimeouts(1000, 1000, 1000, 1000);
      Http.Open('GET', '{#PanelUrl}/health', False);
      Http.Send('');
      if Http.Status = 200 then
      begin
        Result := True;
        Exit;
      end;
    except
    end;
    Sleep(1000);
  end;
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  Netsh: String;
begin
  if CurStep <> ssPostInstall then
    Exit;

  if WantsImport() then
    ImportOldData();

  { O serviço roda como LocalService (S-1-5-19), que só escreve aqui. }
  WizardForm.StatusLabel.Caption := 'Ajustando permissões...';
  RunHidden(ExpandConstant('{sys}\icacls.exe'),
    '"' + BaseDir() + '" /grant *S-1-5-19:(OI)(CI)M /T /Q');

  { Libera a porta das TVs (8787/TCP) e a descoberta (8788/UDP). }
  WizardForm.StatusLabel.Caption := 'Liberando o firewall...';
  Netsh := ExpandConstant('{sys}\netsh.exe');
  RunHidden(Netsh, 'advfirewall firewall delete rule name="{#FirewallRule}"');
  RunHidden(Netsh, 'advfirewall firewall add rule name="{#FirewallRule}" ' +
    'dir=in action=allow enable=yes profile=private,domain ' +
    'program="' + ExpandConstant('{app}\bin\{#ServerExe}') + '"');

  WizardForm.StatusLabel.Caption := 'Iniciando o servidor...';
  RunHidden(ServiceExePath(), 'install');
  RunHidden(ServiceExePath(), 'start');
  ServerRunning := WaitForServer(20);

  if not ServerRunning then
    MsgBox('O Beyond TV foi instalado, mas o servidor não respondeu.' + #13#10#13#10 +
      'Veja os registros em:' + #13#10 + LogsDir() + #13#10#13#10 +
      'Se outro programa estiver usando a porta 8787, feche-o e reinicie o ' +
      'serviço "Beyond TV" (ou o PC).', mbError, MB_OK);
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if (CurUninstallStep = usPostUninstall) and DirExists(BaseDir()) and not UninstallSilent() then
    if MsgBox('Apagar também os dados do Beyond TV?' + #13#10#13#10 +
      'São as TVs pareadas, as mídias, as playlists e o login, em:' + #13#10 +
      BaseDir() + #13#10#13#10 +
      'Escolha Não se for instalar de novo e quiser manter tudo.',
      mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES then
      DelTree(BaseDir(), True, True, True);
end;
