unit ImgBrushPresets;

(*
  FMXPaint - brush presets.
  A preset is a named brush tool plus its TBrushSettings. TBrushPresetList
  holds the built-in presets followed (or interleaved, after Move) by the
  user's own presets, and reads/writes them as a small UTF-8 INI-like text
  file:

    ; FMXPaint brush presets
    [FMXPaint]
    Version=1

    [Preset]
    Name=Soft Round 20
    BuiltIn=1
    Tool=Paint
    Size=20
    Hardness=0
    Opacity=255
    Flow=255
    Spacing=0.08
    Shape=Round

  Presets are written in list order. For built-ins only their position is
  taken from a file (their settings are fixed in code); user presets are
  merged in: a user preset whose name matches an existing user preset
  overwrites it, any other one is added.

  RenderPresetPreview draws a sample stroke with a real TBrushEngine, for a
  preset panel.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, Contnrs, ImgCore, ImgPaint;

type
  TBrushPreset = class
  public
    Name: string;
    Tool: TToolKind;            (* which brush tool the preset selects *)
    Settings: TBrushSettings;   (* Color is ignored when applying: the UI keeps the current colour *)
    BuiltIn: Boolean;           (* built-ins cannot be deleted or renamed, but can be reset *)
    constructor Create(const AName: string; ATool: TToolKind; const ASettings: TBrushSettings);
    function Clone: TBrushPreset;
  end;

  TBrushPresetList = class
  private
    FItems: TObjectList;
    procedure AddBuiltIns;
    function UniqueName(const AName: string; Exclude: TBrushPreset): string;
    function NameTaken(const AName: string; Exclude: TBrushPreset): Boolean;
  public
    constructor Create;           (* filled with the built-ins *)
    destructor Destroy; override;
    function Count: Integer;
    function Item(Index: Integer): TBrushPreset;   (* nil when Index is out of range *)
    function Add(const AName: string; ATool: TToolKind; const ASettings: TBrushSettings): TBrushPreset; (* unique-ifies the name: 'Soft Round 2' *)
    procedure Delete(Index: Integer);          (* ignored for BuiltIn *)
    procedure Move(FromIndex, ToIndex: Integer);
    procedure Rename(Index: Integer; const NewName: string);  (* ignored for BuiltIn *)
    procedure Update(Index: Integer; ATool: TToolKind; const ASettings: TBrushSettings); (* overwrite settings, user presets only *)
    function IndexOfName(const AName: string): Integer;  (* case-insensitive, -1 *)
    procedure ResetToDefaults;                  (* removes user presets, restores built-ins *)
    procedure SaveToFile(const FileName: string);    (* UTF-8 INI-like text, human-editable, stable order *)
    procedure LoadFromFile(const FileName: string);  (* keeps built-ins, merges user presets; never raises on bad content *)
    procedure SaveToStream(S: TStream);
    procedure LoadFromStream(S: TStream);
  end;

(* Renders a sample S-curve stroke with the preset into a new W x H raster
   (transparent background unless Background.A > 0), using a real
   TBrushEngine on a temporary document. Large sizes are compressed so the
   stroke fits (bigger presets still look bigger). Color is the stroke
   colour; the tint preview falls back to an orange hue when Color is
   nearly grey. Erasers and retouch tools are shown on a striped grey
   swatch so their effect is visible. *)
function RenderPresetPreview(P: TBrushPreset; W, H: Integer; const Color, Background: TPixel): TRaster;
(* <APPDATA or HOME>/FMXPaint/brushes.ini; the folder is not created here *)
function DefaultPresetFileName: string;
(* Clamps every field to the range the brush engine accepts *)
function ClampBrushSettings(const S: TBrushSettings): TBrushSettings;

implementation

const
  MaxNameLen = 64;
  MaxSpacing = 5.0;

(* ---------- helpers ---------- *)

function InvariantFS: TFormatSettings;
begin
  Result := FormatSettings;
  Result.DecimalSeparator := '.';
  Result.ThousandSeparator := ',';
end;

function CleanName(const S: string): string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to Length(S) do
    if Ord(S[I]) >= 32 then Result := Result + S[I]
    else Result := Result + ' ';
  Result := Trim(Result);
  if Length(Result) > MaxNameLen then Result := Trim(Copy(Result, 1, MaxNameLen));
end;

function ClampBrushSettings(const S: TBrushSettings): TBrushSettings;
begin
  Result := S;
  if IsNan(Result.Size) then Result.Size := 20;
  if Result.Size < 1 then Result.Size := 1;
  if Result.Size > 500 then Result.Size := 500;
  if IsNan(Result.Hardness) then Result.Hardness := 0.8;
  if Result.Hardness < 0 then Result.Hardness := 0;
  if Result.Hardness > 1 then Result.Hardness := 1;
  if Result.Opacity < 1 then Result.Opacity := 1;
  if Result.Flow < 1 then Result.Flow := 1;
  if IsNan(Result.Spacing) then Result.Spacing := 0.15;
  if Result.Spacing < 0.01 then Result.Spacing := 0.01;
  if Result.Spacing > MaxSpacing then Result.Spacing := MaxSpacing;
  if (Ord(Result.Shape) < Ord(Low(TBrushShape))) or (Ord(Result.Shape) > Ord(High(TBrushShape))) then
    Result.Shape := bsRound;
end;

function MakeSettings(Size, Hardness: Single; Opacity, Flow: Byte; Spacing: Single;
  Shape: TBrushShape): TBrushSettings;
begin
  Result := DefaultBrushSettings;
  Result.Size := Size;
  Result.Hardness := Hardness;
  Result.Opacity := Opacity;
  Result.Flow := Flow;
  Result.Spacing := Spacing;
  Result.Shape := Shape;
end;

function FloatStr(V: Single): string;
begin
  Result := FloatToStrF(V, ffGeneral, 7, 0, InvariantFS);
end;

function ParseFloat(const S: string; Def: Single; out Ok: Boolean): Single;
var
  T: string;
  D: Double;
begin
  T := StringReplace(Trim(S), ',', '.', [rfReplaceAll]);
  Ok := TryStrToFloat(T, D, InvariantFS);
  if Ok and not (IsNan(D) or IsInfinite(D)) then
  begin
    if D > 1E6 then D := 1E6;
    if D < -1E6 then D := -1E6;
    Result := D;
  end
  else
  begin
    Ok := False;
    Result := Def;
  end;
end;

function ParseIntClamped(const S: string; Def, Lo, Hi: Integer): Integer;
var
  F: Single;
  Ok: Boolean;
begin
  F := ParseFloat(S, Def, Ok);
  if not Ok then Exit(Def);
  Result := Round(Max(Lo, Min(Hi, F)));
end;

function ParseBool(const S: string): Boolean;
var
  T: string;
begin
  T := LowerCase(Trim(S));
  Result := (T = '1') or (T = 'true') or (T = 'yes') or (T = 'on');
end;

function ParseTool(const S: string; Def: TToolKind): TToolKind;
var
  T: TToolKind;
  N: Integer;
  V: string;
begin
  V := Trim(S);
  for T := Low(TToolKind) to High(TToolKind) do
    if SameText(V, ToolKindName(T)) then Exit(T);
  if TryStrToInt(V, N) and (N >= Ord(Low(TToolKind))) and (N <= Ord(High(TToolKind))) then
    Exit(TToolKind(N));
  Result := Def;
end;

function ParseShape(const S: string; Def: TBrushShape): TBrushShape;
var
  T: TBrushShape;
  N: Integer;
  V: string;
begin
  V := Trim(S);
  for T := Low(TBrushShape) to High(TBrushShape) do
    if SameText(V, BrushShapeName(T)) then Exit(T);
  if TryStrToInt(V, N) and (N >= Ord(Low(TBrushShape))) and (N <= Ord(High(TBrushShape))) then
    Exit(TBrushShape(N));
  Result := Def;
end;

procedure WriteUTF8(S: TStream; const Text: string);
var
  U: UTF8String;
begin
  U := UTF8Encode(Text);
  if Length(U) > 0 then S.WriteBuffer(U[1], Length(U));
end;

function ReadUTF8(S: TStream): string;
var
  U: UTF8String;
  Avail: Int64;
  N, Ofs: Integer;
begin
  Result := '';
  Avail := S.Size - S.Position;
  if Avail <= 0 then Exit;
  if Avail > 16 * 1024 * 1024 then Avail := 16 * 1024 * 1024;  (* nobody has 16 MB of brushes *)
  N := Integer(Avail);
  SetLength(U, N);
  S.ReadBuffer(U[1], N);
  Ofs := 0;
  if (N >= 3) and (U[1] = #$EF) and (U[2] = #$BB) and (U[3] = #$BF) then Ofs := 3;
  if Ofs > 0 then U := Copy(U, Ofs + 1, MaxInt);
{$IFDEF FPC}
  Result := string(UTF8Decode(U));
{$ELSE}
  Result := UTF8ToString(U);
{$ENDIF}
end;

(* ---------- TBrushPreset ---------- *)

constructor TBrushPreset.Create(const AName: string; ATool: TToolKind; const ASettings: TBrushSettings);
begin
  inherited Create;
  Name := AName;
  Tool := ATool;
  Settings := ASettings;
  BuiltIn := False;
end;

function TBrushPreset.Clone: TBrushPreset;
begin
  Result := TBrushPreset.Create(Name, Tool, Settings);
  Result.BuiltIn := BuiltIn;
end;

(* ---------- TBrushPresetList ---------- *)

constructor TBrushPresetList.Create;
begin
  inherited Create;
  FItems := TObjectList.Create(True);
  AddBuiltIns;
end;

destructor TBrushPresetList.Destroy;
begin
  FItems.Free;
  inherited;
end;

procedure TBrushPresetList.AddBuiltIns;

  procedure B(const AName: string; ATool: TToolKind; Size, Hardness: Single;
    Opacity, Flow: Byte; Spacing: Single; Shape: TBrushShape);
  var
    P: TBrushPreset;
  begin
    P := TBrushPreset.Create(AName, ATool, MakeSettings(Size, Hardness, Opacity, Flow, Spacing, Shape));
    P.BuiltIn := True;
    FItems.Add(P);
  end;

begin
  (*  name                  tool            size  hard  opac flow spacing shape *)
  B('Pencil 2',             tkPaint,           2, 1.00, 255, 255, 0.25, bsRound);
  B('Hard Round 5',         tkPaint,           5, 1.00, 255, 255, 0.10, bsRound);
  B('Hard Round 20',        tkPaint,          20, 0.90, 255, 255, 0.08, bsRound);
  B('Hard Round 60',        tkPaint,          60, 0.90, 255, 255, 0.06, bsRound);
  B('Soft Round 20',        tkPaint,          20, 0.00, 255, 255, 0.08, bsRound);
  B('Soft Round 80',        tkPaint,          80, 0.00, 200, 255, 0.06, bsRound);
  B('Square 10',            tkPaint,          10, 1.00, 255, 255, 0.10, bsSquare);
  B('Calligraphy 24',       tkPaint,          24, 1.00, 255, 255, 0.03, bsDiagSlash);
  B('Flat Marker 30',       tkPaint,          30, 0.85, 170, 255, 0.03, bsHorzSlash);
  B('Airbrush Soft 40',     tkAirbrush,       40, 0.00, 255,  20, 0.06, bsRound);
  B('Airbrush Fine 10',     tkAirbrush,       10, 0.30, 255,  60, 0.08, bsRound);
  B('Eraser Hard 20',       tkEraser,         20, 1.00, 255, 255, 0.08, bsRound);
  B('Eraser Soft 60',       tkEraser,         60, 0.00, 255, 255, 0.06, bsRound);
  B('Clone Soft 40',        tkClone,          40, 0.40, 255, 255, 0.08, bsRound);
  B('Healing 30',           tkHeal,           30, 0.50, 255, 255, 0.08, bsRound);
  B('Spot Healing 20',      tkSpotHeal,       20, 0.70, 255, 255, 0.08, bsRound);
  B('Smudge 30',            tkSmudge,         30, 0.50, 255, 200, 0.08, bsRound);
  B('Blur 40',              tkBlurBrush,      40, 0.30, 255, 255, 0.05, bsRound);
  B('Sharpen 20',           tkSharpenBrush,   20, 0.50, 255, 200, 0.08, bsRound);
  B('Dodge (Lighten) 50',   tkLighten,        50, 0.00, 255,  90, 0.08, bsRound);
  B('Burn (Darken) 50',     tkDarken,         50, 0.00, 255,  90, 0.08, bsRound);
  B('Tint 40',              tkTint,           40, 0.30, 255, 160, 0.08, bsRound);
  B('Color Replace 30',     tkColorReplace,   30, 0.70, 255, 255, 0.08, bsRound);
end;

function TBrushPresetList.Count: Integer;
begin
  Result := FItems.Count;
end;

function TBrushPresetList.Item(Index: Integer): TBrushPreset;
begin
  if (Index < 0) or (Index >= FItems.Count) then Result := nil
  else Result := TBrushPreset(FItems[Index]);
end;

function TBrushPresetList.NameTaken(const AName: string; Exclude: TBrushPreset): Boolean;
var
  I: Integer;
begin
  for I := 0 to FItems.Count - 1 do
    if (FItems[I] <> Exclude) and SameText(TBrushPreset(FItems[I]).Name, AName) then
      Exit(True);
  Result := False;
end;

function TBrushPresetList.UniqueName(const AName: string; Exclude: TBrushPreset): string;
var
  Base: string;
  N: Integer;
begin
  Base := CleanName(AName);
  if Base = '' then Base := 'Preset';
  Result := Base;
  N := 2;
  while NameTaken(Result, Exclude) do
  begin
    Result := Base + ' ' + IntToStr(N);
    Inc(N);
  end;
end;

function TBrushPresetList.Add(const AName: string; ATool: TToolKind; const ASettings: TBrushSettings): TBrushPreset;
begin
  Result := TBrushPreset.Create(UniqueName(AName, nil), ATool, ClampBrushSettings(ASettings));
  FItems.Add(Result);
end;

procedure TBrushPresetList.Delete(Index: Integer);
var
  P: TBrushPreset;
begin
  P := Item(Index);
  if (P = nil) or P.BuiltIn then Exit;
  FItems.Delete(Index);
end;

procedure TBrushPresetList.Move(FromIndex, ToIndex: Integer);
begin
  if (FromIndex < 0) or (FromIndex >= FItems.Count) then Exit;
  if ToIndex < 0 then ToIndex := 0;
  if ToIndex >= FItems.Count then ToIndex := FItems.Count - 1;
  if FromIndex = ToIndex then Exit;
  FItems.Move(FromIndex, ToIndex);
end;

procedure TBrushPresetList.Rename(Index: Integer; const NewName: string);
var
  P: TBrushPreset;
begin
  P := Item(Index);
  if (P = nil) or P.BuiltIn or (CleanName(NewName) = '') then Exit;
  P.Name := UniqueName(NewName, P);
end;

procedure TBrushPresetList.Update(Index: Integer; ATool: TToolKind; const ASettings: TBrushSettings);
var
  P: TBrushPreset;
begin
  P := Item(Index);
  if (P = nil) or P.BuiltIn then Exit;
  P.Tool := ATool;
  P.Settings := ClampBrushSettings(ASettings);
end;

function TBrushPresetList.IndexOfName(const AName: string): Integer;
var
  I: Integer;
  N: string;
begin
  N := Trim(AName);
  for I := 0 to FItems.Count - 1 do
    if SameText(TBrushPreset(FItems[I]).Name, N) then Exit(I);
  Result := -1;
end;

procedure TBrushPresetList.ResetToDefaults;
begin
  FItems.Clear;
  AddBuiltIns;
end;

procedure TBrushPresetList.SaveToStream(S: TStream);
var
  SB: TStringList;
  I: Integer;
  P: TBrushPreset;
begin
  SB := TStringList.Create;
  try
    SB.Add('; FMXPaint brush presets');
    SB.Add('; Built-in presets keep their settings; only their position is read back.');
    SB.Add('; Tool: Paint, Airbrush, Eraser, Clone, Smudge, Blur, Sharpen, Lighten, Darken, Tint, Color Replace');
    SB.Add('; Shape: Round, Square, Horizontal Slash, Vertical Slash, Diagonal Slash');
    SB.Add('; Size 1..500, Hardness 0..1, Opacity/Flow 1..255, Spacing 0.01..5 (fraction of Size)');
    SB.Add('[FMXPaint]');
    SB.Add('Version=1');
    for I := 0 to FItems.Count - 1 do
    begin
      P := TBrushPreset(FItems[I]);
      SB.Add('');
      SB.Add('[Preset]');
      SB.Add('Name=' + P.Name);
      if P.BuiltIn then SB.Add('BuiltIn=1');
      SB.Add('Tool=' + ToolKindName(P.Tool));
      SB.Add('Size=' + FloatStr(P.Settings.Size));
      SB.Add('Hardness=' + FloatStr(P.Settings.Hardness));
      SB.Add('Opacity=' + IntToStr(P.Settings.Opacity));
      SB.Add('Flow=' + IntToStr(P.Settings.Flow));
      SB.Add('Spacing=' + FloatStr(P.Settings.Spacing));
      SB.Add('Shape=' + BrushShapeName(P.Settings.Shape));
    end;
    SB.LineBreak := #10;
    WriteUTF8(S, SB.Text);
  finally
    SB.Free;
  end;
end;

type
  TParsedPreset = class
  public
    Name: string;
    HasName: Boolean;
    BuiltIn: Boolean;
    Tool: TToolKind;
    Settings: TBrushSettings;
    constructor Create;
  end;

constructor TParsedPreset.Create;
begin
  inherited Create;
  Tool := tkPaint;
  Settings := DefaultBrushSettings;
end;

procedure ApplyKey(P: TParsedPreset; const Key, Value: string);
var
  K: string;
  F: Single;
  Ok: Boolean;
begin
  K := LowerCase(Key);
  if K = 'name' then
  begin
    P.Name := CleanName(Value);
    P.HasName := P.Name <> '';
  end
  else if K = 'builtin' then P.BuiltIn := ParseBool(Value)
  else if K = 'tool' then P.Tool := ParseTool(Value, P.Tool)
  else if K = 'shape' then P.Settings.Shape := ParseShape(Value, P.Settings.Shape)
  else if K = 'size' then
  begin
    F := ParseFloat(Value, P.Settings.Size, Ok);
    P.Settings.Size := Max(1, Min(500, F));
  end
  else if K = 'hardness' then
  begin
    F := ParseFloat(Value, P.Settings.Hardness, Ok);
    P.Settings.Hardness := Max(0, Min(1, F));
  end
  else if K = 'spacing' then
  begin
    F := ParseFloat(Value, P.Settings.Spacing, Ok);
    P.Settings.Spacing := Max(0.01, Min(MaxSpacing, F));
  end
  else if K = 'opacity' then P.Settings.Opacity := ParseIntClamped(Value, P.Settings.Opacity, 1, 255)
  else if K = 'flow' then P.Settings.Flow := ParseIntClamped(Value, P.Settings.Flow, 1, 255);
end;

procedure TBrushPresetList.LoadFromStream(S: TStream);
var
  Text, Line, Key, Value: string;
  Lines: TStringList;
  Parsed: TObjectList;
  Cur: TParsedPreset;
  Order: TList;
  I, J, Eq, Idx: Integer;
  PP: TParsedPreset;
  P: TBrushPreset;
  OldItems: TObjectList;
begin
  Text := ReadUTF8(S);
  Lines := TStringList.Create;
  Parsed := TObjectList.Create(True);
  Order := TList.Create;
  try
    (* split on CR, LF or CRLF; NULs and other junk are just odd characters *)
    Text := StringReplace(Text, #13#10, #10, [rfReplaceAll]);
    Text := StringReplace(Text, #13, #10, [rfReplaceAll]);
    Text := Text + #10;
    J := 1;
    for I := 1 to Length(Text) do
      if Text[I] = #10 then
      begin
        Lines.Add(Copy(Text, J, I - J));
        J := I + 1;
      end;
    Cur := nil;
    for I := 0 to Lines.Count - 1 do
    begin
      Line := Trim(Lines[I]);
      if (Line = '') or (Line[1] = ';') or (Line[1] = '#') or (Copy(Line, 1, 2) = '//') then Continue;
      if Line[1] = '[' then
      begin
        if SameText(Line, '[Preset]') then
        begin
          Cur := TParsedPreset.Create;
          Parsed.Add(Cur);
        end
        else
          Cur := nil;
        Continue;
      end;
      if Cur = nil then Continue;
      Eq := Pos('=', Line);
      if Eq < 2 then Continue;
      Key := Trim(Copy(Line, 1, Eq - 1));
      Value := Trim(Copy(Line, Eq + 1, MaxInt));
      ApplyKey(Cur, Key, Value);
    end;

    (* merge; Order collects the presets in file order *)
    for I := 0 to Parsed.Count - 1 do
    begin
      PP := TParsedPreset(Parsed[I]);
      if not PP.HasName then Continue;
      Idx := IndexOfName(PP.Name);
      P := Item(Idx);
      if PP.BuiltIn then
      begin
        (* only the position of an existing built-in is taken from the file *)
        if (P <> nil) and P.BuiltIn and (Order.IndexOf(P) < 0) then Order.Add(P);
        Continue;
      end;
      if (P <> nil) and not P.BuiltIn then
      begin
        P.Tool := PP.Tool;
        P.Settings.Size := PP.Settings.Size;
        P.Settings.Hardness := PP.Settings.Hardness;
        P.Settings.Opacity := PP.Settings.Opacity;
        P.Settings.Flow := PP.Settings.Flow;
        P.Settings.Spacing := PP.Settings.Spacing;
        P.Settings.Shape := PP.Settings.Shape;
        P.Settings := ClampBrushSettings(P.Settings);
      end
      else
        P := Add(PP.Name, PP.Tool, PP.Settings);
      if Order.IndexOf(P) < 0 then Order.Add(P);
    end;

    (* rebuild the list: file order first, then whatever the file did not
       mention, in its previous order *)
    if Order.Count > 0 then
    begin
      OldItems := FItems;
      FItems := TObjectList.Create(True);
      OldItems.OwnsObjects := False;
      try
        for J := 0 to Order.Count - 1 do FItems.Add(TObject(Order[J]));
        for J := 0 to OldItems.Count - 1 do
          if Order.IndexOf(OldItems[J]) < 0 then FItems.Add(OldItems[J]);
      finally
        OldItems.Free;
      end;
    end;
  finally
    Order.Free;
    Parsed.Free;
    Lines.Free;
  end;
end;

procedure TBrushPresetList.SaveToFile(const FileName: string);
var
  F: TFileStream;
begin
  F := TFileStream.Create(FileName, fmCreate);
  try
    SaveToStream(F);
  finally
    F.Free;
  end;
end;

procedure TBrushPresetList.LoadFromFile(const FileName: string);
var
  F: TFileStream;
begin
  F := TFileStream.Create(FileName, fmOpenRead or fmShareDenyWrite);
  try
    LoadFromStream(F);
  finally
    F.Free;
  end;
end;

(* ---------- defaults file ---------- *)

function DefaultPresetFileName: string;
var
  Base: string;
begin
  Base := GetEnvironmentVariable('APPDATA');
  if Base = '' then Base := GetEnvironmentVariable('HOME');
  if Base = '' then Base := GetCurrentDir;
  Result := IncludeTrailingPathDelimiter(Base) + 'FMXPaint' + PathDelim + 'brushes.ini';
end;

(* ---------- preview ---------- *)

const
  StripePeriod = 8;

(* striped swatch for erasers and retouch tools: a horizontal grey ramp
   with soft vertical stripes that alternate warm and cool. HueRamp turns the
   ramp into warm-to-cool colour, so a clone from the other half shows. *)
procedure FillSwatch(R: TRaster; HueRamp: Boolean; Contrast: Integer);
var
  X, Y, L, D, F: Integer;
  Row: PPixelArray;
  Ph: Single;
  Px: TPixel;
begin
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
    begin
      if R.Width > 1 then L := 95 + (X * 90) div (R.Width - 1) else L := 140;
      Ph := Sin(2 * Pi * X / StripePeriod);
      D := Round(Ph * Contrast);
      Px.R := Clamp255(L + D + 10);
      Px.G := Clamp255(L + D);
      Px.B := Clamp255(L + D - 14 + Round(-Ph * 20));
      if HueRamp then
      begin
        if R.Width > 1 then F := (X * 255) div (R.Width - 1) else F := 128;
        D := Round(Ph * 30);
        Px.R := Clamp255(225 - (F * 120) div 255 + D);
        Px.G := Clamp255(160 + D);
        Px.B := Clamp255(90 + (F * 130) div 255 + D);
      end;
      Px.A := 255;
      Row^[X] := Px;
    end;
  end;
end;

(* grey ramp with faint pixel grain and soft stripes *)
procedure FillGrain(R: TRaster);
var
  X, Y, L, D, N: Integer;
  Row: PPixelArray;
  H: Cardinal;
begin
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
    begin
      if R.Width > 1 then L := 105 + (X * 70) div (R.Width - 1) else L := 140;
      H := Cardinal(X) * 73856093 xor Cardinal(Y) * 19349663;
      H := (H xor (H shr 13)) * 1274126177;
      N := Integer((H shr 24) and 15) - 8;
      D := Round(Sin(2 * Pi * X / (StripePeriod * 2)) * 10);
      Row^[X] := MakePixel(Clamp255(L + D + N + 8), Clamp255(L + D + N), Clamp255(L + D + N - 6));
    end;
  end;
end;

function PreviewSize(Size: Single; H: Integer): Single;
var
  MaxD, Knee: Single;
begin
  MaxD := Max(1, H * 0.6);
  Knee := MaxD * 0.45;
  if Size <= Knee then Result := Size
  else Result := Knee + (MaxD - Knee) * (1 - Exp(-(Size - Knee) / (MaxD * 0.9)));
  if Result < 1 then Result := 1;
end;

function RenderPresetPreview(P: TBrushPreset; W, H: Integer; const Color, Background: TPixel): TRaster;
var
  Doc: TImgDocument;
  Eng: TBrushEngine;
  Bg, C: TPixel;
  S: TBrushSettings;
  D, Margin, X0, X1, CY, Amp, T, X, Y, HH, SS, LL: Single;
  I, N, Half: Integer;
  Swatch: Boolean;
  Layer: TImgObject;
begin
  if (W < 1) or (H < 1) or (P = nil) then
  begin
    Result := TRaster.Create(Max(0, W), Max(0, H));
    if (P = nil) and (W > 0) and (H > 0) and (Background.A > 0) then Result.Clear(Background);
    Exit;
  end;
  if Background.A > 0 then Bg := Background else Bg := clTransparentPx;
  S := ClampBrushSettings(P.Settings);
  D := PreviewSize(S.Size, H);
  S.Size := D;
  C := Color;
  if P.Tool = tkTint then
  begin
    RGBToHSL(C.R, C.G, C.B, HH, SS, LL);
    if SS < 0.15 then C := MakePixel(235, 120, 20);
  end;
  C.A := 255;
  S.Color := C;
  Swatch := P.Tool in [tkEraser, tkClone, tkHeal, tkSpotHeal, tkSmudge, tkBlurBrush, tkSharpenBrush,
    tkLighten, tkDarken, tkTint, tkColorReplace];

  Doc := TImgDocument.Create(W, H, Bg);
  Eng := TBrushEngine.Create(Doc);
  try
    if P.Tool = tkEraser then
    begin
      Layer := Doc.AddObject('Swatch');
      FillSwatch(Layer.Raster, False, 42);
      Doc.ActiveIndex := 1;
    end
    else if Swatch then
    begin
      if P.Tool = tkSharpenBrush then
        (* faint grain, which sharpening amplifies *)
        FillGrain(Doc[0].Raster)
      else
        FillSwatch(Doc[0].Raster, P.Tool in [tkClone, tkHeal, tkSpotHeal], 42);
      Doc.ActiveIndex := 0;
    end;
    Eng.Tool := P.Tool;
    (* spot healing's synthesis is too slow for a thumbnail: the healing
       brush draws the same kind of stroke *)
    if P.Tool = tkSpotHeal then Eng.Tool := tkHeal;
    Eng.Settings := S;
    Eng.EraseColor := Bg;

    if S.Shape = bsSquare then Margin := D * 0.71 + 2 else Margin := D / 2 + 2;
    X0 := Margin;
    X1 := W - 1 - Margin;
    if X1 < X0 then begin X0 := W / 2; X1 := W / 2; end;
    CY := (H - 1) / 2;
    Amp := Max(0, ((H - 1) - D) / 2 - 1) * 0.85;
    N := Max(8, W div 3);
    Half := N div 2;
    for I := 0 to N do
    begin
      T := I / N;
      X := X0 + (X1 - X0) * T;
      Y := CY - Amp * Sin(2 * Pi * T);
      if (P.Tool in [tkClone, tkHeal, tkSpotHeal]) and ((I = 0) or (I = Half)) then
      begin
        (* the left half copies from the right half and vice versa, so the
           stroke shows the swatch's other colour *)
        if I = Half then Eng.StrokeEnd;
        if I = 0 then Eng.SetCloneSource(Round(X + W / 2), Round(Y))
        else Eng.SetCloneSource(Round(X - W / 2), Round(Y));
        Eng.StrokeBegin(X, Y);
      end
      else if I = 0 then Eng.StrokeBegin(X, Y)
      else Eng.StrokeTo(X, Y);
    end;
    Eng.StrokeEnd;
    Result := TRaster.Create(W, H);
    Doc.Composite(Result);
  finally
    Eng.Free;
    Doc.Free;
  end;
end;

end.
