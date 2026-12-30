unit FPMixing;

(*
  FMXPaint - how a document mixes colours: commands and settings.

  - Image > Mode > Working Space > RGB / Lab / CMYK / CMYK with Profile...:
    the colour space layers composite in (ImgWorkSpace: blend modes,
    semi-transparent pixels, group opacity and adjustment layers), as
    Photoshop composites a Lab or CMYK file (TImgDocument.LabBlend /
    CmykBlend; a Lab or CMYK PSD opens with its own). The current one is
    checked. Each runs the macro command mode.working-space
    (ImgWorkSpaceCmd) through the host: undoable, recordable.
  - Image > Mode > Text Gamma...: the gamma that text objects' anti-aliased
    edges mix with (TImgDocument.TextGamma, Photoshop's colour setting
    "Blend Text Colors Using Gamma"), and the preference for Photoshop
    files: take the value from the file (the one its flattened image was
    drawn with) or always use a fixed one (ImgPsd.PsdTextGamma; stored in
    mixing.ini in the feature settings).

  FPMain calls MixingAttach once from a marked block.
*)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

interface

uses
  System.SysUtils, System.Classes, System.UITypes, System.Math,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.StdCtrls, FMX.ListBox, FMX.SpinBox,
  FMX.Menus, FMX.Dialogs,
  ImgCore, ImgUndo, ImgPsd, ImgMacro, ImgWorkSpace, ImgWorkSpaceCmd, FPPlugins, FPDialogs;

(* reads the settings (the PSD text gamma preference); called once by the
   main form *)
procedure MixingAttach(Host: TFPHost);
(* FPMain's command-state update: checks the Working Space item of the
   document's space (other items are left alone) *)
procedure MixingCheckItem(Host: TFPHost; Item: TMenuItem; const Cmd: TFPCommand);

implementation

const
  SettingsFile = 'mixing.ini';
  KeyPsdGamma = 'PsdTextGamma';

type
  TGammaDlg = class(TFPDialog)
  public
    Spin: TSpinBox;
    Combo: TComboBox;
    FixedSpin: TSpinBox;
    constructor CreateGamma(DocGamma, PsdGamma: Single; HasDoc: Boolean);
  end;

var
  GHost: TFPHost;

function SettingsPath: string;
begin
  Result := '';
  if GHost <> nil then
    Result := IncludeTrailingPathDelimiter(GHost.SettingsDir) + SettingsFile;
end;

procedure ReadSettings;
var
  L: TStringList;
  V: Double;
begin
  if (SettingsPath = '') or not FileExists(SettingsPath) then Exit;
  L := TStringList.Create;
  try
    try
      L.LoadFromFile(SettingsPath);
      V := StrToFloatDef(L.Values[KeyPsdGamma], 0, TFormatSettings.Invariant);
      if (V >= 1) and (V <= 2.2) then PsdTextGamma := V else PsdTextGamma := 0;
    except
      on Exception do ;
    end;
  finally
    L.Free;
  end;
end;

procedure WriteSettings;
var
  L: TStringList;
begin
  if SettingsPath = '' then Exit;
  L := TStringList.Create;
  try
    L.Values[KeyPsdGamma] := FloatToStr(PsdTextGamma, TFormatSettings.Invariant);
    try
      ForceDirectories(ExtractFilePath(SettingsPath));
      L.SaveToFile(SettingsPath);
    except
      on Exception do ;
    end;
  finally
    L.Free;
  end;
end;

constructor TGammaDlg.CreateGamma(DocGamma, PsdGamma: Single; HasDoc: Boolean);
var
  L: TLabel;
begin
  inherited CreateDlg('Text Gamma', 420, 230);
  L := AddLabel('Anti-aliased text edges mix with this gamma (1 = plain mixing; ' +
    'Photoshop''s default is 1.45).', 16, 12, 388);
  L.WordWrap := True;
  L.Height := 34;
  AddLabel('This image', 16, 56, 150);
  Spin := AddSpin(180, 54, 90, 1, 2.2, DocGamma);
  Spin.DecimalDigits := 2;
  Spin.Increment := 0.05;
  Spin.Enabled := HasDoc;
  AddLabel('Photoshop files I open', 16, 96, 160);
  if PsdGamma > 0 then
    Combo := AddCombo(180, 94, 224, ['The value the file was drawn with', 'Always this value:'], 1)
  else
    Combo := AddCombo(180, 94, 224, ['The value the file was drawn with', 'Always this value:'], 0);
  if PsdGamma > 0 then
    FixedSpin := AddSpin(180, 130, 90, 1, 2.2, PsdGamma)
  else
    FixedSpin := AddSpin(180, 130, 90, 1, 2.2, PsdDefaultTextGamma);
  FixedSpin.DecimalDigits := 2;
  FixedSpin.Increment := 0.05;
  AddOkCancel;
end;

(* ---------- commands ---------- *)

const
  WsSubMenu = 'Mode|Working Space';
  WsCaptions: array[TWorkSpace] of string = ('RGB', 'Lab', 'CMYK', 'RGB in Linear Light'); (* compose32 *)

procedure SetWorkSpace(Host: TFPHost; const W: TWorkSpaceParams);
var
  D: TImgDocument;
  P: TMacroParams;
begin
  D := Host.Doc;
  if D = nil then Exit;
  if (DocWorkSpace(D) = W.Space) and (W.ProfileFile = '') then
  begin
    Host.SetStatus('The image already composites in ' + WorkSpaceNames[W.Space]);
    Exit;
  end;
  P := WorkSpaceParamsToMacro(W);
  try
    if Host.RunCommand(WorkSpaceCommandId, P, 'Working Space: ' + WorkSpaceNames[W.Space]) then
    begin
      Host.Doc.Modified := True;
      case W.Space of
        wsLab: Host.SetStatus('Layers composite in Lab (blend modes, semi-transparent pixels, adjustments)');
        wsCmyk: Host.SetStatus('Layers composite in CMYK (blend modes, semi-transparent pixels, adjustments)');
        wsLinear: Host.SetStatus('Layers composite in linear light (blend modes, opacity, masks, soft edges), as Photoshop does 32-bit images'); (* compose32 *)
      else
        Host.SetStatus('Layers composite in RGB');
      end;
    end;
  finally
    P.Free;
  end;
end;

procedure CmdWsRgb(Host: TFPHost);
var
  W: TWorkSpaceParams;
begin
  W.Space := wsRGB;
  W.ProfileFile := '';
  SetWorkSpace(Host, W);
end;

procedure CmdWsLab(Host: TFPHost);
var
  W: TWorkSpaceParams;
begin
  W.Space := wsLab;
  W.ProfileFile := '';
  SetWorkSpace(Host, W);
end;

procedure CmdWsCmyk(Host: TFPHost);
var
  W: TWorkSpaceParams;
begin
  W.Space := wsCmyk;
  W.ProfileFile := '';
  SetWorkSpace(Host, W);
end;

(* ---- compose32 ---- *)
procedure CmdWsLinear(Host: TFPHost);
var
  W: TWorkSpaceParams;
begin
  W.Space := wsLinear;
  W.ProfileFile := '';
  SetWorkSpace(Host, W);
end;
(* ---- end compose32 ---- *)

procedure CmdWsCmykProfile(Host: TFPHost);
var
  Dlg: TOpenDialog;
  W: TWorkSpaceParams;
begin
  Dlg := TOpenDialog.Create(nil);
  try
    Dlg.Title := 'CMYK Profile for the Working Space';
    Dlg.Filter := 'ICC profiles (*.icc;*.icm)|*.icc;*.icm|All files (*.*)|*.*';
    if not Dlg.Execute then Exit;
    W.Space := wsCmyk;
    W.ProfileFile := Dlg.FileName;
    try
      SetWorkSpace(Host, W);
    except
      on E: Exception do ShowMessage(E.Message);
    end;
  finally
    Dlg.Free;
  end;
end;

procedure MixingCheckItem(Host: TFPHost; Item: TMenuItem; const Cmd: TFPCommand);
var
  W: TWorkSpace;
  On_: Boolean;
begin
  if (Item = nil) or (Cmd.SubMenu <> WsSubMenu) then Exit;
  for W := Low(TWorkSpace) to High(TWorkSpace) do
    if Cmd.Caption = WsCaptions[W] then
    begin
      On_ := (Host.Doc <> nil) and (DocWorkSpace(Host.Doc) = W);
      if Item.IsChecked <> On_ then Item.IsChecked := On_;
    end;
end;

procedure CmdTextGamma(Host: TFPHost);
var
  Dlg: TGammaDlg;
  D: TImgDocument;
  G: Single;
  DocGamma: Single;
begin
  D := Host.Doc;
  if D <> nil then DocGamma := D.TextGamma else DocGamma := 1;
  Dlg := TGammaDlg.CreateGamma(DocGamma, PsdTextGamma, D <> nil);
  try
    if not Dlg.Execute then Exit;
    if Dlg.Combo.ItemIndex = 1 then PsdTextGamma := EnsureRange(Dlg.FixedSpin.Value, 1, 2.2)
    else PsdTextGamma := 0;
    WriteSettings;
    if D = nil then Exit;
    G := EnsureRange(Dlg.Spin.Value, 1, 2.2);
    if Abs(G - D.TextGamma) < 0.001 then Exit;
    Host.Undo.Push('Text Gamma');
    D.TextGamma := G;
    D.Modified := True;
    D.Changed;
    Host.DocChanged;
    Host.SetStatus(Format('Text gamma %.2f', [G]));
  finally
    Dlg.Free;
  end;
end;

procedure MixingAttach(Host: TFPHost);
begin
  GHost := Host;
  ReadSettings;
end;

initialization
  RegisterCommand('Image', WsSubMenu, WsCaptions[wsRGB], 0, fnDoc, CmdWsRgb);
  RegisterCommand('Image', WsSubMenu, WsCaptions[wsLab], 0, fnDoc, CmdWsLab);
  RegisterCommand('Image', WsSubMenu, WsCaptions[wsCmyk], 0, fnDoc, CmdWsCmyk);
  RegisterCommand('Image', WsSubMenu, 'CMYK with Profile...', 0, fnDoc, CmdWsCmykProfile);
  RegisterCommand('Image', WsSubMenu, WsCaptions[wsLinear], 0, fnDoc, CmdWsLinear); (* compose32 *)
  RegisterCommand('Image', 'Mode', 'Text Gamma...', 0, fnNone, CmdTextGamma);
end.
