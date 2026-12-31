unit ImgSmartSh;

(*
  FMXPaint - Shadows/Highlights as a Photoshop smart filter (smart13
  workstream). The picture is drawn by ImgShadowHigh (FMXPaint's own local
  tone mapping, the one Effects > Adjust > Shadows/Highlights uses); this
  unit reads and writes Photoshop's descriptor.

  The descriptor (class 'adaptCorrect', named "Shadow/Highlight", filterID
  655, menu entry "Shado&ws/Highlights..."), as a Photoshop-made file
  holds it (ag-psd's test 'smart-filters-3', MIT; ag-psd's smartFilters.ts
  names the same keys):
    sdwM, hglM: 'Objc' adaptCorrectTones "Parameters" { Amnt #Prc (amount),
                Wdth #Prc (tonal width), 'Rds ' long (radius, pixels) }
    BlcC, WhtC: doub (black / white clip, %), Cntr: long (midtone
    contrast), ClrC: long (colour correction).
  Values (the slider order of this smart filter): shadows amount, tone,
  radius, highlights amount, tone, radius, colour, midtone, black clip,
  white clip.

  NOT VERIFIED against Photoshop's pixels: the only Photoshop file found
  with this filter stacks it with Variations, Lens Correction and two
  Filter Gallery entries, so its result cannot be isolated, and Adobe's
  method is not published (its family of expired patents, e.g. US
  7,853,096 "Tone selective adjustment of images", describes a Gaussian
  neighbourhood average and tone-weighted curves, not Photoshop's exact
  formula). A PSD keeps Photoshop's pixels unless the render agrees with
  them (ImgSmartObj), so this costs a "kept" verdict, never a wrong
  picture; the filter is editable and is written back with these keys.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgPsdDesc, ImgShadowHigh;

const
  SmartShClass = 'adaptCorrect';
  SmartShCount = 10;

type
  TSmartShValues = array of Single;

function SmartShDefaults: TShParams;
(* the parameters of values in this smart filter's order *)
function SmartShParams(const V: array of Single): TShParams;
procedure SmartShValues(const S: TShParams; out V: TSmartShValues);
procedure SmartShFromDesc(Fltr: TPsdDescNode; out S: TShParams);
(* writes S into Fltr (members it does not know are kept) *)
procedure SmartShToDesc(const S: TShParams; Fltr: TPsdDescNode);
procedure SmartShApply(const S: TShParams; R: TRaster);

implementation

function SmartShDefaults: TShParams;
begin
  Result := ShDefaults;
end;

function SmartShParams(const V: array of Single): TShParams;

  function G(N: Integer; Def: Single): Single;
  begin
    if N <= High(V) then G := V[N] else G := Def;
  end;

var
  D: TShParams;
begin
  D := ShDefaults;
  Result.ShAmount := G(0, D.ShAmount);
  Result.ShTone := G(1, D.ShTone);
  Result.ShRadius := G(2, D.ShRadius);
  Result.HiAmount := G(3, D.HiAmount);
  Result.HiTone := G(4, D.HiTone);
  Result.HiRadius := G(5, D.HiRadius);
  Result.Color := G(6, D.Color);
  Result.Midtone := G(7, D.Midtone);
  Result.BlackClip := G(8, D.BlackClip);
  Result.WhiteClip := G(9, D.WhiteClip);
  Result := ShClamp(Result);
end;

procedure SmartShValues(const S: TShParams; out V: TSmartShValues);
begin
  SetLength(V, SmartShCount);
  V[0] := S.ShAmount; V[1] := S.ShTone; V[2] := S.ShRadius;
  V[3] := S.HiAmount; V[4] := S.HiTone; V[5] := S.HiRadius;
  V[6] := S.Color; V[7] := S.Midtone; V[8] := S.BlackClip; V[9] := S.WhiteClip;
end;

function Num(N: TPsdDescNode; const Key: string; Def: Double): Double;
var
  C: TPsdDescNode;
begin
  Result := Def;
  if N = nil then Exit;
  C := N.Find(Key);
  if C = nil then Exit;
  if (C.Typ = 'UntF') or (C.Typ = 'doub') then Result := C.DblVal
  else if (C.Typ = 'long') or (C.Typ = 'comp') then Result := C.IntVal;
end;

procedure SmartShFromDesc(Fltr: TPsdDescNode; out S: TShParams);
var
  D: TShParams;
  T: TPsdDescNode;
begin
  D := ShDefaults;
  S := D;
  if Fltr = nil then Exit;
  T := Fltr.Find('sdwM');
  S.ShAmount := Num(T, 'Amnt', D.ShAmount);
  S.ShTone := Num(T, 'Wdth', D.ShTone);
  S.ShRadius := Num(T, 'Rds ', D.ShRadius);
  T := Fltr.Find('hglM');
  S.HiAmount := Num(T, 'Amnt', D.HiAmount);
  S.HiTone := Num(T, 'Wdth', D.HiTone);
  S.HiRadius := Num(T, 'Rds ', D.HiRadius);
  S.BlackClip := Num(Fltr, 'BlcC', D.BlackClip);
  S.WhiteClip := Num(Fltr, 'WhtC', D.WhiteClip);
  S.Midtone := Num(Fltr, 'Cntr', D.Midtone);
  S.Color := Num(Fltr, 'ClrC', D.Color);
  S := ShClamp(S);
end;

procedure SmartShToDesc(const S: TShParams; Fltr: TPsdDescNode);

  procedure Tones(const Key: string; Amount, Tone, Radius: Single);
  var
    T: TPsdDescNode;
  begin
    T := Fltr.Find(Key);
    if (T = nil) or (T.Typ <> 'Objc') then T := Fltr.AddObj(Key, 'adaptCorrectTones', 'Parameters');
    T.SetUnit('Amnt', '#Prc', Round(Amount));
    T.SetUnit('Wdth', '#Prc', Round(Tone));
    T.SetInt('Rds ', Round(Radius));
  end;

begin
  if Fltr = nil then Exit;
  Tones('sdwM', S.ShAmount, S.ShTone, S.ShRadius);
  Tones('hglM', S.HiAmount, S.HiTone, S.HiRadius);
  Fltr.SetDbl('BlcC', S.BlackClip);
  Fltr.SetDbl('WhtC', S.WhiteClip);
  Fltr.SetInt('Cntr', Round(S.Midtone));
  Fltr.SetInt('ClrC', Round(S.Color));
end;

procedure SmartShApply(const S: TShParams; R: TRaster);
begin
  if (R = nil) or ShIsIdentity(S) then Exit;
  ShApply8(R, S);
end;

end.
