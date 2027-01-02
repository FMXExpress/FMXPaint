; FMXPaint installer (Inno Setup 6.3 or later; built with 7.1.1).
;
; Build:  ISCC.exe /DSourceExe=<path to the Win64 Release FMXPaint.exe> installer\FMXPaint.iss
; The version comes from the exe's version resource; the output goes to
; installer\Output\FMXPaint-<version>-win64-setup.exe.
; The release zips are made by installer/make-release.sh.

#ifndef SourceExe
  #define SourceExe "..\app\Win64\Release\FMXPaint.exe"
#endif
; AppVersion is the exe's ProductVersion string (e.g. 1.0.0), FileVersion its
; four-part number for the setup's own version resource
#define FileVersion GetVersionNumbersString(SourceExe)
#if FileVersion == ""
  #error "SourceExe has no version resource: " + SourceExe
#endif
#define AppVersion GetStringFileInfo(SourceExe, "ProductVersion")

[Setup]
AppId={{6CCCDE5C-428F-4810-915C-BB5F44107EFA}
AppName=FMXPaint
AppVersion={#AppVersion}
AppVerName=FMXPaint {#AppVersion}
AppPublisher=FMXExpress
AppPublisherURL=https://github.com/FMXExpress/FMXPaint
AppSupportURL=https://github.com/FMXExpress/FMXPaint/issues
AppUpdatesURL=https://github.com/FMXExpress/FMXPaint/releases
VersionInfoVersion={#FileVersion}
VersionInfoProductName=FMXPaint
VersionInfoDescription=FMXPaint Setup
DefaultDirName={autopf}\FMXPaint
DefaultGroupName=FMXPaint
DisableProgramGroupPage=yes
LicenseFile=..\LICENSE
; per-user install without admin rights unless the user picks "all users"
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
UninstallDisplayIcon={app}\FMXPaint.exe
UninstallDisplayName=FMXPaint
OutputDir=Output
OutputBaseFilename=FMXPaint-{#AppVersion}-win64-setup
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#SourceExe}"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\LICENSE"; DestDir: "{app}"; DestName: "LICENSE.txt"; Flags: ignoreversion
Source: "..\README.md"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{group}\FMXPaint"; Filename: "{app}\FMXPaint.exe"
Name: "{group}\{cm:UninstallProgram,FMXPaint}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\FMXPaint"; Filename: "{app}\FMXPaint.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\FMXPaint.exe"; Description: "{cm:LaunchProgram,FMXPaint}"; Flags: nowait postinstall skipifsilent
