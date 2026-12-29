; Sketch installer for Windows (Inno Setup 6.3 or newer). Build notes: README.md.

#ifndef AppVersion
  #define AppVersion "1.0.0"
#endif
#define ReleaseDir "..\build\windows\x64\runner\Release"

; The Flutter build does not bundle the VC++ runtime, it is copied in by hand.
#if !FileExists(AddBackslash(SourcePath) + ReleaseDir + "\msvcp140.dll") || \
    !FileExists(AddBackslash(SourcePath) + ReleaseDir + "\vcruntime140.dll") || \
    !FileExists(AddBackslash(SourcePath) + ReleaseDir + "\vcruntime140_1.dll")
  #error Copy msvcp140.dll, vcruntime140.dll and vcruntime140_1.dll into the Release folder first
#endif

[Setup]
; Never change AppId: upgrades and uninstall rely on it.
AppId={{0ED781AD-3811-4211-8A0B-765376CFA09F}
AppName=Sketch
AppVersion={#AppVersion}
AppPublisher=auren0
DefaultDirName={localappdata}\Programs\Sketch
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\Sketch.exe
OutputDir=..\build_release
OutputBaseFilename=Sketch-{#AppVersion}-windows-setup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "russian"; MessagesFile: "compiler:Languages\Russian.isl"
Name: "german"; MessagesFile: "compiler:Languages\German.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#ReleaseDir}\*"; DestDir: "{app}"; Excludes: "\native_assets.json"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\Sketch"; Filename: "{app}\Sketch.exe"
Name: "{autodesktop}\Sketch"; Filename: "{app}\Sketch.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\Sketch.exe"; Description: "{cm:LaunchProgram,Sketch}"; Flags: nowait postinstall skipifsilent

; User data in %APPDATA%\auren0\Sketch is deliberately left alone on uninstall.
