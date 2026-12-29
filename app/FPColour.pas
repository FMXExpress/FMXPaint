unit FPColour;

(*
  FMXPaint - colour management in the application.

  - Settings: working space (sRGB by default), what to do with images whose
    profile differs on open (convert / keep / ask), whether sRGB documents
    get an sRGB profile on save, and whether the screen uses the monitor
    profile (Windows). Stored in settings.ini, section [Colour].
  - Opening: ColourOnOpen applies the policy (relative colorimetric).
  - Saving: ColourBeforeSave / ColourAfterSave embed the document profile
    in the files the app writes outside ImgFile (WebP with options, AVIF).
  - Assign / Convert: ColourAssign changes only the tag, ColourConvert the
    pixels; the menu handlers in FPMain push undo first.
  - Display: a FPCanvas.ViewDisplayHook converts the view's composite from
    the document profile to the monitor profile (or sRGB) for the screen
    only; document pixels are never touched. The transform is cached
    (ImgIcc: a matrix/shaper fast path, else a 3D LUT).
*)

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math, System.IniFiles,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.StdCtrls, FMX.ListBox, FMX.Dialogs, FMX.DialogService,
  ImgCore, ImgIcc, ImgIccIO, ImgAvif, FPCanvas, FPDialogs;

type
  TColourOpenPolicy = (copConvert, copKeep, copAsk);

  TColourSettings = record
    WorkingSpace: TIccBuiltin;
    OpenPolicy: TColourOpenPolicy;
    EmbedSRGB: Boolean;
    UseMonitorProfile: Boolean;   (* Windows only; elsewhere the screen is sRGB *)
  end;

  (* parameters of Image > Colour Profile > Assign / Convert, apart from the dialog *)
  TColourProfileParams = record
    Profile: TBytes;              (* target profile; empty = sRGB *)
    Name: string;
    Intent: TIccIntent;           (* Convert only *)
    BPC: Boolean;                 (* Convert only *)
  end;

var
  ColourSettings: TColourSettings;

procedure ColourLoadSettings(Ini: TCustomIniFile);
procedure ColourSaveSettings(Ini: TCustomIniFile);

function ColourWorkingProfile: TBytes;           (* empty when the working space is sRGB *)
function ColourProfileName(const Icc: TBytes): string;   (* 'sRGB' for empty *)

(* Applies the open policy to a freshly loaded document (before it is
   shown). Returns a short note for the status bar, '' when nothing
   happened. *)
function ColourOnOpen(Doc: TImgDocument): string;

(* new documents are tagged with the working space *)
procedure ColourTagNew(Doc: TImgDocument);

procedure ColourBeforeSave(Doc: TImgDocument; const Ext: string);
procedure ColourAfterSave(Doc: TImgDocument; const FileName, Ext: string);

procedure ColourAssign(Doc: TImgDocument; const P: TColourProfileParams);
function ColourConvert(Doc: TImgDocument; const P: TColourProfileParams): Boolean;

function DlgColourProfile(Doc: TImgDocument; Convert: Boolean; var P: TColourProfileParams): Boolean;
function DlgColourSettings(var S: TColourSettings): Boolean;

function ColourMonitorProfileAvailable: Boolean;
function ColourMonitorProfileName: string;
procedure ColourDisplayChanged;                   (* re-read the monitor profile, drop caches *)

implementation

{$IFDEF MSWINDOWS}
{$WARN SYMBOL_PLATFORM OFF}
uses
  Winapi.Windows;

function FPGetICMProfileW(DC: HDC; var Size: DWORD; Name: PWideChar): BOOL; stdcall;
  external 'gdi32.dll' name 'GetICMProfileW';
{$WARN SYMBOL_PLATFORM ON}
{$ENDIF}

var
  GMonitorRead: Boolean = False;
  GMonitorIcc: TBytes;
  GMonitorName: string;

const
  PolicyNames: array[TColourOpenPolicy] of string = ('convert', 'keep', 'ask');
  BuiltinKeys: array[TIccBuiltin] of string = ('srgb', 'displayp3', 'adobe', 'prophoto', 'rec2020', 'linear');

procedure ColourLoadSettings(Ini: TCustomIniFile);
var
  S: string;
  B: TIccBuiltin;
  P: TColourOpenPolicy;
begin
  S := LowerCase(Ini.ReadString('Colour', 'WorkingSpace', 'srgb'));
  for B := Low(TIccBuiltin) to High(TIccBuiltin) do
    if S = BuiltinKeys[B] then ColourSettings.WorkingSpace := B;
  S := LowerCase(Ini.ReadString('Colour', 'OnOpen', 'convert'));
  for P := Low(TColourOpenPolicy) to High(TColourOpenPolicy) do
    if S = PolicyNames[P] then ColourSettings.OpenPolicy := P;
  ColourSettings.EmbedSRGB := Ini.ReadBool('Colour', 'EmbedSRGB', False);
  ColourSettings.UseMonitorProfile := Ini.ReadBool('Colour', 'UseMonitorProfile', False);
  IccEmbedSRGB := ColourSettings.EmbedSRGB;
end;

procedure ColourSaveSettings(Ini: TCustomIniFile);
begin
  Ini.WriteString('Colour', 'WorkingSpace', BuiltinKeys[ColourSettings.WorkingSpace]);
  Ini.WriteString('Colour', 'OnOpen', PolicyNames[ColourSettings.OpenPolicy]);
  Ini.WriteBool('Colour', 'EmbedSRGB', ColourSettings.EmbedSRGB);
  Ini.WriteBool('Colour', 'UseMonitorProfile', ColourSettings.UseMonitorProfile);
end;

function ColourWorkingProfile: TBytes;
begin
  if ColourSettings.WorkingSpace = ibSRGB then Result := nil
  else Result := IccBuiltinProfile(ColourSettings.WorkingSpace);
end;

function ColourProfileName(const Icc: TBytes): string;
begin
  if Length(Icc) = 0 then Exit('sRGB');
  Result := IccDescription(Icc);
  if Result = '' then Result := 'Unnamed profile';
  if IccIsSRGB(Icc) and (Pos('sRGB', Result) = 0) then Result := Result + ' (sRGB)';
end;

function ColourConvert(Doc: TImgDocument; const P: TColourProfileParams): Boolean;
var
  I: Integer;
  Dst: TBytes;
begin
  Result := False;
  if Doc = nil then Exit;
  Dst := P.Profile;
  if IccIsSRGB(Dst) then Dst := nil;
  if not IccSameProfile(Doc.IccProfile, Dst) then
  begin
    Doc.BeginUpdate;
    try
      for I := 0 to Doc.Count - 1 do
        IccConvertRaster(Doc[I].Raster, Doc.IccProfile, Dst, P.Intent, P.BPC);
    finally
      Doc.EndUpdate;
    end;
    Result := True;
  end;
  Doc.IccProfile := Copy(Dst, 0, Length(Dst));
  Doc.Changed;
end;

procedure ColourAssign(Doc: TImgDocument; const P: TColourProfileParams);
begin
  if Doc = nil then Exit;
  if IccIsSRGB(P.Profile) then Doc.IccProfile := nil
  else Doc.IccProfile := Copy(P.Profile, 0, Length(P.Profile));
  Doc.Changed;
end;

function ColourOnOpen(Doc: TImgDocument): string;
var
  Work: TBytes;
  P: TColourProfileParams;
  Answer: TModalResult;
  Modified: Boolean;
begin
  Result := '';
  if Doc = nil then Exit;
  Work := ColourWorkingProfile;
  if IccSameProfile(Doc.IccProfile, Work) then Exit;
  case ColourSettings.OpenPolicy of
    copKeep:
      begin
        Result := 'profile kept: ' + ColourProfileName(Doc.IccProfile);
        Exit;
      end;
    copAsk:
      begin
        Answer := mrYes;
        TDialogService.MessageDialog(Format('This image uses the colour profile "%s".'#13#10 +
          'Convert it to the working space (%s)?'#13#10#13#10 +
          'Yes converts the colours. No keeps the image and its profile.',
          [ColourProfileName(Doc.IccProfile), ColourProfileName(Work)]),
          TMsgDlgType.mtConfirmation, [TMsgDlgBtn.mbYes, TMsgDlgBtn.mbNo], TMsgDlgBtn.mbYes, 0,
          procedure(const AResult: TModalResult)
          begin
            Answer := AResult;
          end);
        if Answer <> mrYes then
        begin
          Result := 'profile kept: ' + ColourProfileName(Doc.IccProfile);
          Exit;
        end;
      end;
  end;
  Result := ColourProfileName(Doc.IccProfile) + ' converted to ' + ColourProfileName(Work);
  P.Profile := Work;
  P.Name := ColourProfileName(Work);
  P.Intent := iiRelative;
  P.BPC := False;
  Modified := Doc.Modified;
  ColourConvert(Doc, P);
  Doc.Modified := Modified;
end;

procedure ColourTagNew(Doc: TImgDocument);
begin
  if Doc <> nil then Doc.IccProfile := ColourWorkingProfile;
end;

procedure ColourBeforeSave(Doc: TImgDocument; const Ext: string);
begin
  IccEmbedSRGB := ColourSettings.EmbedSRGB;
  if SameText(Ext, '.avif') then
    AvifSaveIccProfile := IccProfileToEmbed(Doc);
end;

procedure ColourAfterSave(Doc: TImgDocument; const FileName, Ext: string);
begin
  AvifSaveIccProfile := nil;
  if SameText(Ext, '.webp') then
  try
    IccEmbedInFile(Doc, FileName);
  except
    (* the file itself was written; only the profile is missing *)
  end;
end;

(* ---------------------------------------------------------------------- *)
(* monitor profile and display                                            *)
(* ---------------------------------------------------------------------- *)

procedure ReadMonitorProfile;
{$IFDEF MSWINDOWS}
var
  DC: HDC;
  Size: DWORD;
  Buf: array[0..MAX_PATH] of WideChar;
  FN: string;
  FS: TFileStream;
  B: TBytes;
{$ENDIF}
begin
  GMonitorRead := True;
  GMonitorIcc := nil;
  GMonitorName := '';
  {$IFDEF MSWINDOWS}
  DC := GetDC(0);
  if DC = 0 then Exit;
  try
    Size := MAX_PATH;
    FillChar(Buf, SizeOf(Buf), 0);
    if not FPGetICMProfileW(DC, Size, @Buf[0]) then Exit;
    FN := Buf;
  finally
    ReleaseDC(0, DC);
  end;
  if (FN = '') or not FileExists(FN) then Exit;
  try
    FS := TFileStream.Create(FN, fmOpenRead or fmShareDenyWrite);
    try
      if (FS.Size < 132) or (FS.Size > 64 * 1024 * 1024) then Exit;
      SetLength(B, FS.Size);
      FS.ReadBuffer(B[0], FS.Size);
    finally
      FS.Free;
    end;
  except
    Exit;
  end;
  if not IccIsValid(B) or (IccColorSpaceOf(B) <> IccSigRGB) then Exit;
  GMonitorName := ColourProfileName(B) + ' (' + ExtractFileName(FN) + ')';
  if IccIsSRGB(B) then B := nil;
  GMonitorIcc := B;
  {$ENDIF}
end;

function ColourMonitorProfileAvailable: Boolean;
begin
  if not GMonitorRead then ReadMonitorProfile;
  Result := GMonitorName <> '';
end;

function ColourMonitorProfileName: string;
begin
  if not GMonitorRead then ReadMonitorProfile;
  Result := GMonitorName;
end;

procedure ColourDisplayChanged;
begin
  GMonitorRead := False;
  IccClearCache;
end;

function DisplayHook(Doc: TImgDocument; Src, Dst: TRaster; const R: TIntRect): Boolean;
var
  Mon: TBytes;
  X: TIccTransform;
  Y, W: Integer;
begin
  Result := False;
  if (Doc = nil) or (Src = nil) or (Dst = nil) then Exit;
  Mon := nil;
  if ColourSettings.UseMonitorProfile then
  begin
    if not GMonitorRead then ReadMonitorProfile;
    Mon := GMonitorIcc;
  end;
  if IccSameProfile(Doc.IccProfile, Mon) then Exit;
  X := IccCachedTransform(Doc.IccProfile, Mon, iiRelative, False);
  if (X = nil) or (X.InputChannels <> 3) or (X.OutputChannels <> 3) then Exit;
  W := R.Right - R.Left;
  if W <= 0 then Exit(True);
  if (R.Left = 0) and (W = Src.Width) then
    X.TransformBGRA8(Src.PixelPtr(0, R.Top), Dst.PixelPtr(0, R.Top), Int64(W) * (R.Bottom - R.Top))
  else
    for Y := R.Top to R.Bottom - 1 do
      X.TransformBGRA8(Src.PixelPtr(R.Left, Y), Dst.PixelPtr(R.Left, Y), W);
  Result := True;
end;

(* ---------------------------------------------------------------------- *)
(* dialogs                                                                *)
(* ---------------------------------------------------------------------- *)

type
  TColourDlg = class(TFPDialog);  (* gives this unit the protected Add* helpers *)

  TProfileDlg = class(TFPDialog)
  private
    FCombo: TComboBox;
    FFileIcc: TBytes;
    FFileName: string;
    procedure LoadClick(Sender: TObject);
  public
    function Selected: TBytes;
  end;

procedure TProfileDlg.LoadClick(Sender: TObject);
var
  OD: TOpenDialog;
  FS: TFileStream;
  B: TBytes;
  Prof: TIccProfile;
begin
  OD := TOpenDialog.Create(nil);
  try
    OD.Title := 'Load Colour Profile';
    OD.Filter := 'ICC profiles (*.icc;*.icm)|*.icc;*.icm|All files (*.*)|*.*';
    if not OD.Execute then Exit;
    FS := TFileStream.Create(OD.FileName, fmOpenRead or fmShareDenyWrite);
    try
      SetLength(B, FS.Size);
      if FS.Size > 0 then FS.ReadBuffer(B[0], FS.Size);
    finally
      FS.Free;
    end;
    Prof := nil;
    if IccIsValid(B) and (IccColorSpaceOf(B) = IccSigRGB) then Prof := TIccProfile.FromBytes(B);
    if Prof = nil then
    begin
      TDialogService.ShowMessage('This file is not an RGB colour profile that FMXPaint can use.');
      Exit;
    end;
    Prof.Free;
    FFileIcc := B;
    FFileName := ColourProfileName(B);
    if FCombo.Items.Count > Ord(High(TIccBuiltin)) + 1 then
      FCombo.Items[FCombo.Items.Count - 1] := FFileName + ' (file)'
    else
      FCombo.Items.Add(FFileName + ' (file)');
    FCombo.ItemIndex := FCombo.Items.Count - 1;
  finally
    OD.Free;
  end;
end;

function TProfileDlg.Selected: TBytes;
begin
  if FCombo.ItemIndex > Ord(High(TIccBuiltin)) then Result := FFileIcc
  else if FCombo.ItemIndex <= 0 then Result := nil
  else Result := IccBuiltinProfile(TIccBuiltin(FCombo.ItemIndex));
end;

function DlgColourProfile(Doc: TImgDocument; Convert: Boolean; var P: TColourProfileParams): Boolean;
var
  D: TProfileDlg;
  Names: array of string;
  B: TIccBuiltin;
  CIntent: TComboBox;
  CBpc: TCheckBox;
  Sel, Y: Integer;
  Btn: TButton;
begin
  if Convert then
    D := TProfileDlg.CreateDlg('Convert to Profile', 460, 290)
  else
    D := TProfileDlg.CreateDlg('Assign Profile', 460, 230);
  try
    SetLength(Names, Ord(High(TIccBuiltin)) + 1);
    for B := Low(TIccBuiltin) to High(TIccBuiltin) do Names[Ord(B)] := IccBuiltinName(B);
    D.AddLabel('Current profile: ' + ColourProfileName(Doc.IccProfile), 12, 10, 430);
    if Convert then
      D.AddLabel('The colours are converted: the image looks the same, the numbers change.', 12, 34, 436)
    else
      D.AddLabel('Only the tag changes: the numbers stay, so the image looks different.', 12, 34, 436);
    D.AddLabel('Profile', 12, 70, 90);
    Sel := 0;
    for B := Low(TIccBuiltin) to High(TIccBuiltin) do
      if (B <> ibSRGB) and IccSameProfile(P.Profile, IccBuiltinProfile(B)) then Sel := Ord(B);
    D.FCombo := D.AddCombo(100, 68, 240, Names, Sel);
    if (Sel = 0) and (Length(P.Profile) > 0) and not IccIsSRGB(P.Profile) then
    begin
      D.FFileIcc := P.Profile;
      D.FFileName := ColourProfileName(P.Profile);
      D.FCombo.Items.Add(D.FFileName + ' (file)');
      D.FCombo.ItemIndex := D.FCombo.Items.Count - 1;
    end;
    Btn := D.AddButton('Load...', 350, 66, 95, mrNone);
    Btn.OnClick := D.LoadClick;
    Y := 108;
    CIntent := nil;
    CBpc := nil;
    if Convert then
    begin
      D.AddLabel('Intent', 12, Y + 2, 90);
      CIntent := D.AddCombo(100, Y, 240, ['Perceptual', 'Relative colorimetric', 'Saturation',
        'Absolute colorimetric'], Ord(P.Intent));
      CBpc := D.AddCheck('Black point compensation', 100, Y + 36, P.BPC, 260);
      Y := Y + 70;
    end;
    D.AddLabel('Profiles from files must be RGB (input, display or colour space).', 12, Y, 436);
    if Convert then D.AddOkCancel('Convert') else D.AddOkCancel('Assign');
    Result := D.Execute;
    if Result then
    begin
      P.Profile := D.Selected;
      P.Name := ColourProfileName(P.Profile);
      if Convert then
      begin
        if CIntent.ItemIndex >= 0 then P.Intent := TIccIntent(CIntent.ItemIndex);
        P.BPC := CBpc.IsChecked;
      end;
    end;
  finally
    D.Free;
  end;
end;

function DlgColourSettings(var S: TColourSettings): Boolean;
var
  D: TColourDlg;
  Names: array of string;
  B: TIccBuiltin;
  CWork, COpen: TComboBox;
  CEmbed, CMon: TCheckBox;
  MonText: string;
begin
  D := TColourDlg.CreateDlg('Colour Settings', 470, 280);
  try
    SetLength(Names, Ord(High(TIccBuiltin)) + 1);
    for B := Low(TIccBuiltin) to High(TIccBuiltin) do Names[Ord(B)] := IccBuiltinName(B);
    D.AddLabel('Working space', 12, 14, 130);
    CWork := D.AddCombo(150, 12, 300, Names, Ord(S.WorkingSpace));
    D.AddLabel('Opening an image', 12, 52, 130);
    COpen := D.AddCombo(150, 50, 300, ['Convert to the working space', 'Keep its profile',
      'Ask each time'], Ord(S.OpenPolicy));
    CEmbed := D.AddCheck('Embed a profile when saving sRGB images', 150, 90, S.EmbedSRGB, 300);
    {$IFDEF MSWINDOWS}
    MonText := ColourMonitorProfileName;
    if MonText = '' then MonText := 'none found, the screen is treated as sRGB';
    {$ELSE}
    MonText := 'not available on this system, the screen is treated as sRGB';
    {$ENDIF}
    CMon := D.AddCheck('Use the monitor profile for the display', 150, 124, S.UseMonitorProfile, 300);
    D.AddLabel('Monitor profile: ' + MonText, 150, 150, 310);
    D.AddLabel('New images use the working space.', 150, 184, 310);
    D.AddOkCancel;
    Result := D.Execute;
    if Result then
    begin
      if CWork.ItemIndex >= 0 then S.WorkingSpace := TIccBuiltin(CWork.ItemIndex);
      if COpen.ItemIndex >= 0 then S.OpenPolicy := TColourOpenPolicy(COpen.ItemIndex);
      S.EmbedSRGB := CEmbed.IsChecked;
      S.UseMonitorProfile := CMon.IsChecked;
      IccEmbedSRGB := S.EmbedSRGB;
    end;
  finally
    D.Free;
  end;
end;

initialization
  ColourSettings.WorkingSpace := ibSRGB;
  ColourSettings.OpenPolicy := copConvert;
  ColourSettings.EmbedSRGB := False;
  ColourSettings.UseMonitorProfile := False;
  ViewDisplayHook := DisplayHook;
end.
