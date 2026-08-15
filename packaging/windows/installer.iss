; Inno Setup template. build_installer.ps1 signs and timestamps the compiled EXE.
#ifndef AppVersion
  #error AppVersion must be supplied by build_installer.ps1
#endif
#ifndef SourceDir
  #define SourceDir "."
#endif
#ifndef OutputDir
  #define OutputDir "."
#endif

[Setup]
AppId={{B7CDA5B8-1C4E-4F89-9FD1-6DE1D2A15E75}
AppName=Cross-Platform Stitch
AppVersion={#AppVersion}
AppPublisher=Cross-Platform Stitch contributors
AppPublisherURL=https://github.com/fs10102020/stitcher
AppSupportURL=https://github.com/fs10102020/stitcher/issues
DefaultDirName={autopf}\Cross-Platform Stitch
DefaultGroupName=Cross-Platform Stitch
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequired=lowest
OutputDir={#OutputDir}
OutputBaseFilename=stitcher-{#AppVersion}-windows-x86_64-setup
Compression=lzma2/ultra64
SolidCompression=yes
WizardStyle=modern
UninstallDisplayIcon={app}\stitcher.exe
ChangesAssociations=yes

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\Cross-Platform Stitch"; Filename: "{app}\stitcher.exe"
Name: "{autodesktop}\Cross-Platform Stitch"; Filename: "{app}\stitcher.exe"; Tasks: desktopicon

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; GroupDescription: "Additional icons:"; Flags: unchecked

[Registry]
; Offer Stitcher in Windows' Open With menu without taking over the user's
; existing default image viewer.
Root: HKCU; Subkey: "Software\Classes\.png\OpenWithProgids"; ValueType: string; ValueName: "CrossPlatformStitch.Image"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.jpg\OpenWithProgids"; ValueType: string; ValueName: "CrossPlatformStitch.Image"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.jpeg\OpenWithProgids"; ValueType: string; ValueName: "CrossPlatformStitch.Image"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.webp\OpenWithProgids"; ValueType: string; ValueName: "CrossPlatformStitch.Image"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.avif\OpenWithProgids"; ValueType: string; ValueName: "CrossPlatformStitch.Image"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.heic\OpenWithProgids"; ValueType: string; ValueName: "CrossPlatformStitch.Image"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\.heif\OpenWithProgids"; ValueType: string; ValueName: "CrossPlatformStitch.Image"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\CrossPlatformStitch.Image"; ValueType: string; ValueName: ""; ValueData: "Cross-Platform Stitch image"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\CrossPlatformStitch.Image\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: "{app}\stitcher.exe,0"
Root: HKCU; Subkey: "Software\Classes\CrossPlatformStitch.Image\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\stitcher.exe"" ""%1"""
