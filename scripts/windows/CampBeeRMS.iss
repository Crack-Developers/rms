; CampBee RMS Inno Setup 6 Installer Script
; Packages the Flutter Windows desktop app + bundled Node.js backend + SQLite migrations
; into a single downloadable Windows installer: dist\CampBeeRMS-Setup-1.0.0.exe

#ifndef AppVersion
  #define AppVersion "1.0.3"
#endif

#ifndef StageDir
  #define StageDir "..\..\dist\CampBeeRMS"
#endif

#ifndef OutputDir
  #define OutputDir "..\..\dist"
#endif

[Setup]
AppId={{7E8B63A1-9A24-4B7E-92C6-4C94D4E9C001}
AppName=CampBee RMS
AppVersion={#AppVersion}
AppPublisher=CampBee RMS
DefaultDirName={localappdata}\Programs\CampBeeRMS
DefaultGroupName=CampBee RMS
PrivilegesRequired=admin
OutputDir={#OutputDir}
OutputBaseFilename=CampBeeRMS-Setup-{#AppVersion}
SetupIconFile=..\..\frontend\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\CampBeeRMS.exe
Compression=lzma2/normal
SolidCompression=yes
WizardStyle=modern
ArchitecturesInstallIn64BitMode=x64compatible
DisableProgramGroupPage=yes

[Tasks]
Name: "desktopicon"; Description: "Create a &desktop shortcut"; GroupDescription: "Additional icons:"

[Files]
Source: "{#StageDir}\CampBeeRMS.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#StageDir}\app\*"; DestDir: "{app}\app"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#StageDir}\runtime\*"; DestDir: "{app}\runtime"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#StageDir}\database\*"; DestDir: "{app}\database"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#StageDir}\backend\dist\*"; DestDir: "{app}\backend\dist"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#StageDir}\backend\node_modules\*"; DestDir: "{app}\backend\node_modules"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#StageDir}\backend\package.json"; DestDir: "{app}\backend"; Flags: ignoreversion
Source: "{#StageDir}\backend\.env.example"; DestDir: "{app}\backend"; Flags: ignoreversion
Source: "{#StageDir}\backend\.env.example"; DestDir: "{app}\backend"; DestName: ".env"; Flags: onlyifdoesntexist uninsneveruninstall

[Dirs]
Name: "{app}\backend\data"; Flags: uninsneveruninstall

[Icons]
Name: "{group}\CampBee RMS"; Filename: "{app}\CampBeeRMS.exe"; WorkingDir: "{app}"
Name: "{group}\Uninstall CampBee RMS"; Filename: "{uninstallexe}"
Name: "{autodesktop}\CampBee RMS"; Filename: "{app}\CampBeeRMS.exe"; WorkingDir: "{app}"; Tasks: desktopicon

[Run]
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=""CampBee RMS Backend"""; Flags: runhidden waituntilterminated
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall add rule name=""CampBee RMS Backend"" dir=in action=allow protocol=TCP localport=3001,3011-3020 profile=any"; Flags: runhidden waituntilterminated
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=""CampBee RMS Node Runtime"""; Flags: runhidden waituntilterminated
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall add rule name=""CampBee RMS Node Runtime"" dir=in action=allow program=""{app}\runtime\node.exe"" profile=any"; Flags: runhidden waituntilterminated
Filename: "{app}\CampBeeRMS.exe"; Description: "Launch CampBee RMS"; Flags: nowait postinstall skipifsilent

[UninstallRun]
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=""CampBee RMS Backend"""; Flags: runhidden waituntilterminated; RunOnceId: "RemoveCampBeeFirewallPort"
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=""CampBee RMS Node Runtime"""; Flags: runhidden waituntilterminated; RunOnceId: "RemoveCampBeeFirewallNode"
