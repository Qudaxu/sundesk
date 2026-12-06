; SunDeck Windows Companion Installer (Inno Setup 6)
; Strictly packages ONLY SunDeck commercial companion artifacts:
;   - SunDeckWinCompanion.exe
;   - WebView2Loader.dll and the linked runtime DLLs, with their license notices
;   - ui\* (React frontend static assets)
; NEVER bundles Sunshine, Moonlight, Tailscale, or any GPL-3.0 upstream binary.

#ifndef MyAppVersion
  #define MyAppVersion "1.0.0-beta.1"
#endif

#ifndef BuildDir
  #define BuildDir "..\..\apps\win-companion\build"
#endif

#ifndef OutputDir
  #define OutputDir "..\..\dist"
#endif

#ifndef UiDir
  #define UiDir "..\..\apps\win-companion\frontend\dist"
#endif

#define VcpkgShare BuildDir + "\vcpkg_installed\x64-windows\share"

[Setup]
AppId={{8E92D6D1-7A4A-4B5A-A52C-18C0A259E7F1}
AppName=SunDeck
AppVersion={#MyAppVersion}
AppPublisher=SunDeck
AppPublisherURL=https://sundeck.app
DefaultDirName={localappdata}\Programs\SunDeck
DefaultGroupName=SunDeck
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
DisableProgramGroupPage=yes
OutputDir={#OutputDir}
#ifdef StrictLicense
OutputBaseFilename=SunDeck-Strict-Free-Setup-{#MyAppVersion}-x64
#else
OutputBaseFilename=SunDeck-Setup-{#MyAppVersion}-x64
#endif
Compression=lzma2/ultra64
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes
RestartApplications=no
UninstallDisplayIcon={app}\SunDeckWinCompanion.exe

[Languages]
Name: "chinesesimplified"; MessagesFile: "compiler:Languages\ChineseSimplified.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "创建桌面快捷方式"; GroupDescription: "附加任务:"; Flags: unchecked
Name: "autostart"; Description: "登录 Windows 时自动启动 SunDeck"; GroupDescription: "附加任务:"

[Files]
Source: "{#BuildDir}\SunDeckWinCompanion.exe"; DestDir: "{app}"; Flags: ignoreversion
#ifdef StrictLicense
Source: "strict-license.enforced"; DestDir: "{app}"; Flags: ignoreversion
#endif
Source: "{#BuildDir}\WebView2Loader.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#BuildDir}\fmt.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#BuildDir}\libcrypto-3-x64.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#BuildDir}\libsodium.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#BuildDir}\libssl-3-x64.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#BuildDir}\spdlog.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#UiDir}\*"; DestDir: "{app}\ui"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#VcpkgShare}\fmt\copyright"; DestDir: "{app}\licenses"; DestName: "fmt.txt"
Source: "{#VcpkgShare}\libsodium\copyright"; DestDir: "{app}\licenses"; DestName: "libsodium.txt"
Source: "{#VcpkgShare}\openssl\copyright"; DestDir: "{app}\licenses"; DestName: "openssl.txt"
Source: "{#VcpkgShare}\spdlog\copyright"; DestDir: "{app}\licenses"; DestName: "spdlog.txt"
Source: "{#VcpkgShare}\webview2\copyright"; DestDir: "{app}\licenses"; DestName: "webview2.txt"

#ifndef StrictLicense
[InstallDelete]
Type: files; Name: "{app}\strict-license.enforced"
#endif

[Icons]
Name: "{autoprograms}\SunDeck"; Filename: "{app}\SunDeckWinCompanion.exe"
Name: "{autodesktop}\SunDeck"; Filename: "{app}\SunDeckWinCompanion.exe"; Tasks: desktopicon

[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "SunDeck"; ValueData: """{app}\SunDeckWinCompanion.exe"""; Flags: uninsdeletevalue; Tasks: autostart

[Run]
Filename: "{app}\SunDeckWinCompanion.exe"; Parameters: "--settings"; Description: "立即启动 SunDeck"; Flags: nowait postinstall skipifsilent

[Code]
function IsWebView2Installed: Boolean;
var
  Ver: String;
begin
  Result :=
    RegQueryStringValue(HKLM64, 'SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}', 'pv', Ver) or
    RegQueryStringValue(HKLM32, 'SOFTWARE\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}', 'pv', Ver) or
    RegQueryStringValue(HKCU, 'Software\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}', 'pv', Ver);
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if (CurStep = ssPostInstall) and (not IsWebView2Installed) then
  begin
    MsgBox('未检测到 Microsoft Edge WebView2 运行时。Windows 11 默认内置该组件；如界面无法显示，请前往微软官网安装 Evergreen WebView2 Runtime。', mbInformation, MB_OK);
  end;
end;
