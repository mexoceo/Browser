; Mexo Browser — Windows installer (Inno Setup 6)
; Created by Mexo — Developer: https://t.me/mexopro
;
; Build (on Windows, after staging the three .exe files into .\stage\):
;   iscc installer\MexoBrowser.iss
; Output: installer\Output\Mexo-Browser-Setup.exe
;
; Installs per-user (no admin rights needed), creates Start Menu and
; Desktop shortcuts, and registers an uninstaller in Windows Settings.
; The installer is unsigned, so Windows SmartScreen shows a warning on
; first run: More info -> Run anyway.

#define MyAppName "Mexo Browser"
#define MyAppVersion "1.0.0"
#define MyAppPublisher "Mexo"
#define MyAppURL "https://t.me/mexopro"
#define MyAppExeName "MexoBrowser.exe"

[Setup]
AppId={{8F3A2C41-6B7D-4E2A-9C15-MEXOBROWSER1}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher={#MyAppPublisher}
AppPublisherURL={#MyAppURL}
AppSupportURL={#MyAppURL}
DefaultDirName={autopf}\Mexo Browser
DefaultGroupName=Mexo Browser
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
OutputDir=Output
OutputBaseFilename=Mexo-Browser-Setup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
; Icon file is optional; uncomment when desktop-app\installer\MexoBrowser.ico exists.
; SetupIconFile=MexoBrowser.ico
UninstallDisplayName=Mexo Browser
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "Create a &desktop shortcut"; GroupDescription: "Additional shortcuts:"

[Files]
; Windowed app + engine + worker must stay in the same folder:
; MexoBrowser.exe spawns mexo-browser.exe from its own directory.
Source: "stage\MexoBrowser.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "stage\mexo-browser.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "stage\mexo-browser-worker.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\README-INSTALL.md"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\..\LICENSE"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\..\NOTICE"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{group}\Mexo Browser"; Filename: "{app}\{#MyAppExeName}"
Name: "{group}\Uninstall Mexo Browser"; Filename: "{uninstallexe}"
Name: "{autodesktop}\Mexo Browser"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "Launch Mexo Browser"; Flags: nowait postinstall skipifsilent
