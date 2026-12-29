unit FPMixing;

(*
  FMXPaint - how a document mixes colours: commands and settings.

  - Image > Mode > Mix Colours in Lab / Mix Colours in RGB: semi-
    transparent pixels (Normal mode) mix in CIE Lab, as Photoshop does in a
    Lab file (TImgDocument.LabBlend; a Lab PSD opens with it on). Undoable.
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
  ImgCore, ImgUndo, ImgPsd, FPPlugins, FPDialogs;

(* reads the settings (the PSD text gamma preference); called once by the
   main form *)
procedure MixingAttach(Host: TFPHost);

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

procedure SetLab(Host: TFPHost; Value: Boolean);
var
  D: TImgDocument;
begin
  D := Host.Doc;
  if D = nil then Exit;
  if D.LabBlend = Value then
  begin
    if Value then Host.SetStatus('The image already mixes colours in Lab')
    else Host.SetStatus('The image already mixes colours in RGB');
    Exit;
  end;
  if Value then Host.Undo.Push('Mix Colours in Lab')
  else Host.Undo.Push('Mix Colours in RGB');
  D.LabBlend := Value;
  D.Modified := True;
  D.Changed;
  Host.DocChanged;
  if Value then Host.SetStatus('Semi-transparent pixels mix in Lab')
  else Host.SetStatus('Semi-transparent pixels mix in RGB');
end;

procedure CmdMixLab(Host: TFPHost);
begin
  SetLab(Host, True);
end;

procedure CmdMixRgb(Host: TFPHost);
begin
  SetLab(Host, False);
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
  RegisterCommand('Image', 'Mode', 'Mix Colours in Lab', 0, fnDoc, CmdMixLab);
  RegisterCommand('Image', 'Mode', 'Mix Colours in RGB', 0, fnDoc, CmdMixRgb);
  RegisterCommand('Image', 'Mode', 'Text Gamma...', 0, fnNone, CmdTextGamma);
end.
