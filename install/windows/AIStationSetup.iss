#ifndef RepoRoot
  #error Use Build-AIStationSetup.ps1 to compile this installer
#endif

[Setup]
AppId={{5DF4D0F8-66CB-464E-BE51-948CA5E48731}
AppName=AI Station
SetupMutex=AIStation.Workstation.Setup
AppVersion={#SetupVersion}
VersionInfoVersion={#SetupVersion}
VersionInfoProductVersion={#SetupVersion}
AppPublisher=AI Station
DefaultDirName={localappdata}\AIStation
DefaultGroupName=AI Station
DisableDirPage=no
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64os
ArchitecturesInstallIn64BitMode=x64os
MinVersion=10.0.19041
WizardStyle=modern
WizardSizePercent=110,115
Compression=lzma2
SolidCompression=yes
OutputBaseFilename=AIStation-Setup
SetupLogging=yes
UninstallDisplayName=AI Station
SetupIconFile={#RepoRoot}\install\windows\AIStation.ico
UninstallDisplayIcon={app}\install\windows\AIStation.ico

[Types]
Name: "daily"; Description: "Everyday use"
Name: "development"; Description: "AI development and programming"
Name: "custom"; Description: "Custom selection"; Flags: iscustom

[Components]
#include ComponentInclude

[Files]
Source: "{#RepoRoot}\install\workstation-ports.json"; DestDir: "{app}\install"; Flags: ignoreversion
Source: "{#VersionManifest}"; DestDir: "{app}"; DestName: "VERSION"; Flags: ignoreversion
Source: "{#RepoRoot}\install\windows\setup\ServiceTransition.ps1"; DestDir: "{tmp}"; Flags: dontcopy
Source: "{#RepoRoot}\install\windows\setup\ServiceTransition.ps1"; DestDir: "{app}\install\windows\setup"; Flags: ignoreversion
Source: "{#RepoRoot}\install\windows\Update-AIStationWindows.ps1"; DestDir: "{tmp}"; Flags: dontcopy
Source: "{#RepoRoot}\install\windows\*.ps1"; DestDir: "{app}\install\windows"; Flags: ignoreversion
Source: "{#RepoRoot}\install\windows\AIStationControlCenter.cmd"; DestDir: "{app}\install\windows"; Flags: ignoreversion
Source: "{#RepoRoot}\install\windows\AIStation.ico"; DestDir: "{app}\install\windows"; Flags: ignoreversion
Source: "{#LauncherPath}"; DestDir: "{app}\install\windows"; DestName: "AIStationLauncher.exe"; Flags: ignoreversion
Source: "{#ComfyHostPath}"; DestDir: "{app}\install\windows"; DestName: "AIStationComfyHost.exe"; Flags: ignoreversion
Source: "{#RepoRoot}\install\windows\AIStation.png"; DestDir: "{app}\install\windows"; Flags: ignoreversion
Source: "{#RepoRoot}\install\windows\native\*"; DestDir: "{app}\install\windows\native"; Excludes: "__pycache__,*.pyc,*.ttf"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#RepoRoot}\install\windows\native\fonts\*.ttf"; DestDir: "{app}\install\windows\native\fonts"; Flags: onlyifdoesntexist
Source: "{#RepoRoot}\config\clients\comfyui\workflows\*.json"; DestDir: "{app}\config\clients\comfyui\workflows"; Flags: ignoreversion; Check: WantsProvisioning
Source: "{#RepoRoot}\config\clients\comfyui\manifest.json"; DestDir: "{app}\config\clients\comfyui"; Flags: ignoreversion; Check: WantsProvisioning
Source: "{#RepoRoot}\install\windows\native\MediaModelDefaults.json"; DestDir: "{app}\config"; DestName: "model-manifest.json"; Flags: onlyifdoesntexist; Check: WantsProvisioning
Source: "{#RepoRoot}\scripts\windows_native_voice.py"; DestDir: "{app}\scripts"; Flags: ignoreversion
Source: "{#RepoRoot}\docs\windows\WORKSTATION_GUIDES.md"; DestDir: "{app}\docs\windows"; Flags: ignoreversion
Source: "{#RepoRoot}\LICENSE"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#RepoRoot}\NOTICE.md"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#RepoRoot}\THIRD_PARTY_NOTICES.md"; DestDir: "{app}"; Flags: ignoreversion

[InstallDelete]
Type: files; Name: "{app}\install\windows\native\N8nJob.cs"
Type: files; Name: "{app}\install\windows\Launch-AIStationControlCenter.vbs"
Type: files; Name: "{app}\install\windows\native\FeatureWorkspaces.ps1"
Type: files; Name: "{app}\install\windows\native\DocumentPackages.ps1"
Type: files; Name: "{app}\install\windows\native\StationDocuments.ps1"
Type: files; Name: "{app}\install\windows\native\StationQuality.ps1"
Type: files; Name: "{app}\install\windows\native\LocalQuality.ps1"
Type: files; Name: "{app}\scripts\windows_native_documents.py"
Type: files; Name: "{app}\scripts\quality_eval.py"
Type: files; Name: "{app}\quality\fixtures.json"

[Icons]
Name: "{group}\AI Station"; Filename: "{app}\install\windows\AIStationLauncher.exe"; Parameters: "-InstallRoot ""{app}"""; WorkingDir: "{app}"; IconFilename: "{app}\install\windows\AIStation.ico"; AppUserModelID: "AIStation.ControlCenter"
Name: "{userdesktop}\AI Station"; Filename: "{app}\install\windows\AIStationLauncher.exe"; Parameters: "-InstallRoot ""{app}"""; WorkingDir: "{app}"; IconFilename: "{app}\install\windows\AIStation.ico"; AppUserModelID: "AIStation.ControlCenter"; Check: WantsDesktopShortcut

[Run]
Filename: "{app}\install\windows\AIStationLauncher.exe"; Parameters: "-InstallRoot ""{app}"""; WorkingDir: "{app}"; Description: "Open AI Station"; Flags: nowait postinstall skipifsilent

[Code]
var
  DesktopShortcut: TNewCheckBox;
  StarterModel: TNewCheckBox;
  PendingTools: TNewStaticText;
  CustomSetupExitCode: Integer;
  ServiceResumeRoot: String;
  ManualUpdateTransaction: Boolean;

function GetCustomSetupExitCode: Integer;
begin
  Result := CustomSetupExitCode;
end;

function WantsProvisioning: Boolean;
begin
  Result := ExpandConstant('{param:AISTATIONUPDATE|0}') <> '1';
end;

function NextProgressField(var Value: String): String;
var
  Separator: Integer;
begin
  Separator := Pos('|', Value);
  if Separator = 0 then
  begin
    Result := Value;
    Value := '';
  end
  else
  begin
    Result := Copy(Value, 1, Separator - 1);
    Delete(Value, 1, Separator);
  end;
end;

procedure SetProvisioningStatus(const Caption: String);
begin
  if Caption <> '' then
    WizardForm.StatusLabel.Caption := Caption;
  WizardForm.Update;
end;

function TransferSize(const Bytes: Int64): String;
var
  UnitBytes: Int64;
  UnitLabel: String;
begin
  if Bytes >= 1073741824 then
  begin
    UnitBytes := 1073741824;
    UnitLabel := 'GiB';
  end
  else if Bytes >= 1048576 then
  begin
    UnitBytes := 1048576;
    UnitLabel := 'MiB';
  end
  else if Bytes >= 1024 then
  begin
    UnitBytes := 1024;
    UnitLabel := 'KiB';
  end
  else
  begin
    Result := IntToStr(Bytes) + ' B';
    Exit;
  end;
  Result := IntToStr(Bytes div UnitBytes) + '.' +
    IntToStr(((Bytes mod UnitBytes) * 10) div UnitBytes) + ' ' + UnitLabel;
end;

procedure ProvisioningLog(const S: String; const Error, FirstLine: Boolean);
var
  Line, Phase, LabelText, ReceivedText, TotalText, RateText, LowerLine, StatusText: String;
  Received, Total, Rate, RemainingSeconds: Int64;
  Percent: Integer;
begin
  if Error then
  begin
    SetProvisioningStatus('Provisioning output could not be read; setup is still checking the result...');
    Exit;
  end;
  Line := Trim(S);
  if Pos('AISTATION_PROGRESS|', Line) = 1 then
  begin
    Delete(Line, 1, Length('AISTATION_PROGRESS|'));
    Phase := NextProgressField(Line);
    LabelText := NextProgressField(Line);
    ReceivedText := NextProgressField(Line);
    TotalText := NextProgressField(Line);
    RateText := NextProgressField(Line);
    Received := StrToInt64Def(ReceivedText, -1);
    Total := StrToInt64Def(TotalText, -1);
    Rate := StrToInt64Def(RateText, -1);
    if Phase = 'download' then
    begin
      StatusText := TransferSize(Received);
      if Total > 0 then
      begin
        Percent := (Received * 100) div Total;
        if Percent < 0 then Percent := 0;
        if Percent > 100 then Percent := 100;
        WizardForm.ProgressGauge.Style := npbstNormal;
        WizardForm.ProgressGauge.Max := 100;
        WizardForm.ProgressGauge.Position := Percent;
        StatusText := StatusText + ' of ' + TransferSize(Total) + ' (' + IntToStr(Percent) + '%)';
      end
      else
        WizardForm.ProgressGauge.Style := npbstMarquee;
      if Rate > 0 then
      begin
        StatusText := StatusText + '  |  ' + TransferSize(Rate) + '/s';
        if Total > Received then
        begin
          RemainingSeconds := (Total - Received) div Rate;
          if RemainingSeconds >= 60 then
            StatusText := StatusText + '  |  about ' + IntToStr((RemainingSeconds + 59) div 60) + ' min remaining'
          else
            StatusText := StatusText + '  |  about ' + IntToStr(RemainingSeconds) + ' s remaining';
        end;
      end;
      WizardForm.FilenameLabel.Caption := StatusText;
      SetProvisioningStatus('Downloading ' + LabelText);
    end
    else
    begin
      WizardForm.ProgressGauge.Style := npbstMarquee;
      WizardForm.FilenameLabel.Caption := '';
      if Phase = 'retry' then
        SetProvisioningStatus('Retrying ' + LabelText)
      else
        SetProvisioningStatus(LabelText);
    end;
    Log(S);
    Exit;
  end;
  LowerLine := Lowercase(Line);
  if Pos('download', LowerLine) > 0 then
    SetProvisioningStatus('Downloading selected components...')
  else if (Pos('install', LowerLine) > 0) or (Pos('provision', LowerLine) > 0) then
    SetProvisioningStatus('Installing selected components...')
  else if (Pos('configur', LowerLine) > 0) or (Pos('service', LowerLine) > 0) then
    SetProvisioningStatus('Configuring local services...')
  else if Pos('starter', LowerLine) > 0 then
    SetProvisioningStatus('Preparing the starter model...');
end;

function SetSetupEnvironmentVariable(const Name, Value: String): Integer;
  external 'SetEnvironmentVariableW@kernel32.dll stdcall';

function RunProvisioning(const Executable, Args, Directory: String; var ExitCode: Integer): Boolean;
var
  ModulePath: String;
begin
  { Setup runs Windows PowerShell, which cannot load PowerShell 7's modules. }
  ModulePath := GetEnv('PSModulePath');
  if SetSetupEnvironmentVariable('PSModulePath', ExtractFileDir(Executable) + '\Modules') = 0 then
  begin
    Log('Could not initialize the Windows PowerShell module path.');
    ExitCode := 1;
    Result := False;
    Exit;
  end;
  try
    try
      Result := ExecAndLogOutput(Executable, Args, Directory, SW_SHOWNORMAL, ewWaitUntilTerminated, ExitCode, @ProvisioningLog);
    except
      Log(GetExceptionMessage);
      ExitCode := 1;
      Result := False;
    end;
  finally
    if SetSetupEnvironmentVariable('PSModulePath', ModulePath) = 0 then
      Log('Could not restore the original PowerShell module path.');
  end;
end;

function TransitionServices(const Root, Action: String): Boolean;
var
  Executable, Args: String;
  ExitCode: Integer;
begin
  Executable := ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe');
  Args := '-NoProfile -WindowStyle Hidden -NonInteractive -ExecutionPolicy RemoteSigned -File "' +
    ExpandConstant('{tmp}\ServiceTransition.ps1') + '" -Action ' + Action + ' -InstallRoot "' + Root +
    '" -ReceiptPath "' + ExpandConstant('{tmp}\AIStationResume.json') + '"';
  Result := RunProvisioning(Executable, Args, Root, ExitCode) and (ExitCode = 0);
end;

function ResumeServices: Boolean;
begin
  Result := True;
  if (ServiceResumeRoot <> '') and FileExists(ExpandConstant('{tmp}\AIStationResume.json')) then
    Result := TransitionServices(ServiceResumeRoot, 'Resume');
end;

function RunUpdatePhase(const Action: String): Boolean;
var
  Executable, Args: String;
  ExitCode: Integer;
begin
  if not FileExists(ExpandConstant('{tmp}\Update-AIStationWindows.ps1')) then
    ExtractTemporaryFile('Update-AIStationWindows.ps1');
  if not FileExists(ExpandConstant('{tmp}\ServiceTransition.ps1')) then
    ExtractTemporaryFile('ServiceTransition.ps1');
  Executable := ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe');
  Args := '-NoProfile -WindowStyle Hidden -NonInteractive -ExecutionPolicy RemoteSigned -File "' +
    ExpandConstant('{tmp}\Update-AIStationWindows.ps1') + '" -Action ' + Action +
    ' -InstallRoot "' + ExpandConstant('{app}') + '" -ReleaseVersion "{#SetupVersion}"';
  Result := RunProvisioning(Executable, Args, ExpandConstant('{app}'), ExitCode) and (ExitCode = 0);
end;

procedure DeinitializeSetup;
begin
  if ManualUpdateTransaction then
    if not RunUpdatePhase('RollbackSetup') then
      Log('Could not complete automatic recovery. Run Setup again to retry recovery.');
  if not ResumeServices then
    Log('Could not resume all previously running AI Station services.');
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := '';
  if not WantsProvisioning then
  begin
    if not FileExists(ExpandConstant('{app}\install\windows\AIStationControlCenter.ps1')) then
    begin
      Result := 'Update mode requires an existing AI Station installation in the selected directory.';
      Exit;
    end;
    if ExpandConstant('{param:AISTATIONMANAGEDUPDATE|0}') = '1' then
    begin
      if not FileExists(ExpandConstant('{app}\state\windows\updates\pending.json')) then
        Result := 'The managed update is missing its recovery journal.';
    end
    else
    begin
      ManualUpdateTransaction := RunUpdatePhase('BeginSetup');
      if not ManualUpdateTransaction then
        Result := 'Setup could not prepare recovery and stop AI Station. See the Setup log.';
    end;
    Exit;
  end;
  if not FileExists(ExpandConstant('{app}\install\windows\native\StationPower.ps1')) then Exit;
  if not FileExists(ExpandConstant('{tmp}\ServiceTransition.ps1')) then
    ExtractTemporaryFile('ServiceTransition.ps1');
  ServiceResumeRoot := ExpandConstant('{app}');
  if not FileExists(ExpandConstant('{tmp}\AIStationResume.json')) then
    if not TransitionServices(ServiceResumeRoot, 'Suspend') then
    begin
      if not ResumeServices then Log('Could not restore the previous service state.');
      Result := 'AI Station background services could not be paused. Close AI Station and retry.';
    end;
end;

procedure InitializeWizard;
begin
  DesktopShortcut := TNewCheckBox.Create(WizardForm);
  DesktopShortcut.Parent := WizardForm.SelectDirPage;
  DesktopShortcut.Left := WizardForm.DirEdit.Left;
  DesktopShortcut.Top := WizardForm.DirEdit.Top + WizardForm.DirEdit.Height + ScaleY(20);
  DesktopShortcut.Width := WizardForm.SelectDirPage.Width - DesktopShortcut.Left;
  DesktopShortcut.Height := ScaleY(22);
  DesktopShortcut.Caption := 'Create an AI Station shortcut on the desktop';
  DesktopShortcut.Checked := ExpandConstant('{param:DESKTOPSHORTCUT|0}') = '1';

  StarterModel := TNewCheckBox.Create(WizardForm);
  StarterModel.Parent := WizardForm.SelectDirPage;
  StarterModel.Left := WizardForm.DirEdit.Left;
  StarterModel.Top := DesktopShortcut.Top + DesktopShortcut.Height + ScaleY(4);
  StarterModel.Width := WizardForm.SelectDirPage.Width - StarterModel.Left;
  StarterModel.Height := ScaleY(34);
  StarterModel.Caption := 'Download a starter local chat model (Qwen2.5 1.5B Instruct, about 1.1 GB)';
  StarterModel.Checked := not FileExists(AddBackslash(WizardForm.DirEdit.Text) + 'state\windows\profile.json');

  if '{#UnavailableTools}' <> '' then
  begin
    WizardForm.ComponentsList.Height := WizardForm.ComponentsList.Height - ScaleY(44);
    PendingTools := TNewStaticText.Create(WizardForm);
    PendingTools.Parent := WizardForm.SelectComponentsPage;
    PendingTools.Left := WizardForm.ComponentsList.Left;
    PendingTools.Top := WizardForm.ComponentsList.Top + WizardForm.ComponentsList.Height + ScaleY(4);
    PendingTools.Width := WizardForm.ComponentsList.Width;
    PendingTools.Height := ScaleY(40);
    PendingTools.AutoSize := False;
    PendingTools.WordWrap := True;
    PendingTools.Caption := 'Unavailable on this installer: {#UnavailableTools}';
  end;
end;

function WantsDesktopShortcut: Boolean;
begin
  Result := Assigned(DesktopShortcut) and DesktopShortcut.Checked;
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  PowerShell, Backend, Profile, Selected, Args: String;
  ExitCode: Integer;
begin
  if CurStep <> ssPostInstall then Exit;

  PowerShell := ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe');
  if not WantsProvisioning then
  begin
    { App updates replace managed files. Tools apply their settings when launched. }
    if ManualUpdateTransaction then
    begin
      WizardForm.StatusLabel.Caption := 'Verifying the installed version and resuming services...';
      if not RunUpdatePhase('CompleteSetup') then
      begin
        CustomSetupExitCode := 1;
        RaiseException('The installation failed its startup or service check. Setup will restore the previous installation.');
      end;
      ManualUpdateTransaction := False;
    end;
    Exit;
  end;

  Backend := ExpandConstant('{app}\install\windows\Install-AIStationWorkstation.ps1');
  Profile := WizardSetupType(False);
  Selected := WizardSelectedComponents(False);
  StringChangeEx(Selected, '_', '-', True);
  Args := '-NoProfile -WindowStyle Hidden -ExecutionPolicy RemoteSigned -NonInteractive -File "' + Backend +
    '" -InstallRoot "' + ExpandConstant('{app}') + '" -DownloadDirectory "' + ExpandConstant('{app}\downloads') +
    '" -Profile ' + Profile + ' -ComponentCsv "' + Selected + '" -SetupProgress';
  if Assigned(StarterModel) and StarterModel.Checked and
     not FileExists(ExpandConstant('{app}\state\windows\profile.json')) then
    Args := Args + ' -StarterModel';

  WizardForm.StatusLabel.Caption := 'Downloading and configuring the selected tools...';
  if not RunProvisioning(PowerShell, Args, ExpandConstant('{app}'), ExitCode) then
  begin
    CustomSetupExitCode := 1;
    RaiseException('Windows could not start the AI Station provisioning script.');
  end;
  if ExitCode <> 0 then
  begin
    CustomSetupExitCode := 1;
    RaiseException(ExpandConstant('A selected tool failed to install. Review {app}\state\windows\installed-components.json and run Setup again to resume.'));
  end;
  if not ResumeServices then
  begin
    CustomSetupExitCode := 1;
    RaiseException('Setup could not restart the previously running AI Station services.');
  end;
  WizardForm.StatusLabel.Caption := 'Setup completed. AI Station will show service readiness and any deferred actions.';
  WizardForm.FilenameLabel.Caption := '';
  WizardForm.ProgressGauge.Style := npbstNormal;
  WizardForm.ProgressGauge.Position := WizardForm.ProgressGauge.Max;
end;
