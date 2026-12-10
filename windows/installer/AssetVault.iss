; Inno Setup 6 script for the Windows installer. Build the app first, then from the repo root:
;   flutter build windows --release
;   ISCC.exe /DAppVersion=1.2.3 windows\installer\AssetVault.iss
; Output: build\installer\AssetVault-<version>-windows-x64-setup.exe

#ifndef AppVersion
  #error Pass the version: ISCC.exe /DAppVersion=1.2.3 AssetVault.iss
#endif

#define AppName "Asset Vault"
#define AppExe "AssetVault.exe"
#define RepoUrl "https://github.com/ahaczewski/asset-vault"

[Setup]
; Never change AppId: Windows matches installs and upgrades by it.
AppId={{F492D257-C92B-4CAE-89BE-569A2C0062B3}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher=Andrzej Haczewski
AppPublisherURL={#RepoUrl}
AppSupportURL={#RepoUrl}/issues
AppUpdatesURL={#RepoUrl}/releases
DefaultDirName={autopf}\{#AppName}
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
LicenseFile=..\..\LICENSE
SetupIconFile=..\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#AppExe}
OutputDir=..\..\build\installer
OutputBaseFilename=AssetVault-{#AppVersion}-windows-x64-setup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
; The whole Flutter Release folder: exe, DLLs (incl. the VC++ runtime CI copies in) and data\.
Source: "..\..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\{#AppExe}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExe}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#AppExe}"; Description: "{cm:LaunchProgram,{#AppName}}"; Flags: nowait postinstall skipifsilent
