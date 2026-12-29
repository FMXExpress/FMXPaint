unit ImgGuides;

(*
  FMXPaint - guides, ruler units, grid and snapping (engine side).

  Guides
  - A guide is a horizontal or vertical line at a fractional position in
    document pixel coordinates. Each document has a TGuideList, kept in a
    small registry keyed by the TImgDocument instance (DocGuides). The
    entry is dropped automatically when the document is destroyed.
  - The list also holds the ruler origin (document pixels); rulers, the
    grid and guide positions typed in dialogs count from it.
  - Guides are saved in .fxp files as a 'GUID' chunk (see below) and are
    part of the undo history: every snapshot keeps a copy of the guide
    positions (the ruler origin is a view setting and is not undone).

  Units
  - pixels, inches, centimetres, millimetres, points (1/72 in) and picas
    (1/6 in); conversion uses the document DPI.

  Marquee
  - Normal / Fixed Ratio / Fixed Size rectangles for the rectangle and
    ellipse mask tools and the crop tool, with exact pixel rounding.

  Snapping
  - TSnapContext describes what can be snapped to (guides, grid lines,
    document edges) and the tolerance in document pixels. SnapAxis /
    SnapPoint snap single coordinates; SnapSpan snaps a set of values that
    move together (e.g. an object's left edge, centre and right edge).

  'GUID' chunk (little-endian):
    u16 version (1), f64 originX, f64 originY, u32 count,
    count x (u8 orientation (0 horizontal, 1 vertical), f64 position)

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgUndo, ImgFile;

type
  TGuideOrientation = (goHorizontal, goVertical);

  TGuide = record
    Orientation: TGuideOrientation;
    Position: Double;     (* document pixels: Y for horizontal, X for vertical *)
  end;
  TGuideArray = array of TGuide;
  TDoubleArray = array of Double;

  TGuideList = class
  private
    FItems: TGuideArray;
    FCount: Integer;
    function GetItem(Index: Integer): TGuide;
  public
    OriginX, OriginY: Double;   (* ruler origin, document pixels *)
    function Add(O: TGuideOrientation; APos: Double): Integer;
    procedure Delete(Index: Integer);
    procedure Clear;            (* guides only; the origin stays *)
    procedure SetPosition(Index: Integer; APos: Double);
    procedure Assign(Source: TGuideList);
    procedure AssignGuides(Source: TGuideList);  (* guides only *)
    function SameGuides(Other: TGuideList): Boolean;
    (* index of the guide nearest to (X, Y) within Tolerance, or -1 *)
    function HitTest(X, Y, Tolerance: Double): Integer;
    (* geometry followers: keep guides on the same image content *)
    procedure Offset(DX, DY: Double);
    procedure Scale(SX, SY: Double);
    procedure Rotate90(CW: Boolean; OldW, OldH: Integer);
    procedure Rotate180(OldW, OldH: Integer);
    procedure FlipH(W: Integer);
    procedure FlipV(H: Integer);
    procedure SaveToStream(S: TStream);
    (* False when the data is not a valid chunk; the list is unchanged then *)
    function LoadFromBytes(const Data: TBytes; Ofs, Len: Integer): Boolean;
    property Count: Integer read FCount;
    property Items[Index: Integer]: TGuide read GetItem; default;
  end;

(* registry *)
function DocGuides(Doc: TImgDocument; CreateIfMissing: Boolean = True): TGuideList;
procedure ReleaseDocGuides(Doc: TImgDocument);
function DocGuideCount(Doc: TImgDocument): Integer;

(* document geometry followers: no-ops for a document without guides *)
procedure GuidesOffset(Doc: TImgDocument; DX, DY: Double);
procedure GuidesScale(Doc: TImgDocument; SX, SY: Double);
procedure GuidesRotate90(Doc: TImgDocument; CW: Boolean; OldW, OldH: Integer);
procedure GuidesRotate180(Doc: TImgDocument; W, H: Integer);
procedure GuidesFlip(Doc: TImgDocument; Horizontal: Boolean; Extent: Integer);

(* ---------- units ---------- *)

type
  TRulerUnit = (ruPixels, ruInches, ruCentimeters, ruMillimeters, ruPoints, ruPicas);

const
  RulerUnitNames: array[TRulerUnit] of string = ('Pixels', 'Inches', 'Centimeters',
    'Millimeters', 'Points', 'Picas');
  RulerUnitAbbrev: array[TRulerUnit] of string = ('px', 'in', 'cm', 'mm', 'pt', 'pc');

(* document pixels per unit at DPI (DPI <= 0 counts as 96) *)
function PixelsPerUnit(U: TRulerUnit; DPI: Double): Double;
function PixelsToUnits(Px: Double; U: TRulerUnit; DPI: Double): Double;
function UnitsToPixels(V: Double; U: TRulerUnit; DPI: Double): Double;
(* V with at most Decimals decimals, trailing zeros removed ('2.5', '10') *)
function FormatUnitValue(V: Double; Decimals: Integer = 3): string;
function RulerUnitFromName(const S: string; Default: TRulerUnit): TRulerUnit;

(* ---------- rulers ---------- *)

(* Ruler tick spacing for a unit shown at ScreenPerUnit screen pixels per
   unit: Major (in units) is the smallest "nice" step whose screen length
   is at least MinMajor; Subdiv minor ticks per major step keep at least
   MinMinor screen pixels between ticks (1 = no minor ticks). Steps are
   1-2-5 decimal, with binary fractions (1/2, 1/4 ...) for inches. *)
procedure RulerSteps(U: TRulerUnit; ScreenPerUnit, MinMajor, MinMinor: Double;
  out Major: Double; out Subdiv: Integer);

(* ---------- snapping ---------- *)

type
  TSnapContext = record
    Tolerance: Double;               (* document pixels *)
    UseEdges: Boolean;
    DocW, DocH: Double;
    UseGuides: Boolean;
    GuideX, GuideY: TDoubleArray;    (* vertical guides give X, horizontal Y *)
    UseGrid: Boolean;
    GridStep: Double;                (* document pixels between grid lines *)
    GridOX, GridOY: Double;          (* a grid line passes through here *)
  end;

const
  snapX = 1;
  snapY = 2;

procedure InitSnapContext(out C: TSnapContext);
procedure SnapContextAddGuides(var C: TSnapContext; L: TGuideList);
(* Axis 0 snaps an X coordinate, 1 a Y coordinate. True when a target is
   within the tolerance; Snapped is then the target. *)
function SnapAxis(const C: TSnapContext; Axis: Integer; V: Double; out Snapped: Double): Boolean;
(* snaps X and Y independently; returns a combination of snapX / snapY *)
function SnapPoint(const C: TSnapContext; var X, Y: Double): Integer;
(* the smallest shift that puts one of Vals on a target (|shift| within
   tolerance); False when none of them is close to a target *)
function SnapSpan(const C: TSnapContext; Axis: Integer; const Vals: array of Double;
  out Delta: Double): Boolean;

(* ---------- view preferences ---------- *)

type
  TGuidePrefs = record
    Units: TRulerUnit;
    ShowRulers: Boolean;
    ShowGuides: Boolean;
    LockGuides: Boolean;
    SnapToGuides: Boolean;
    SnapToGrid: Boolean;
    ShowGrid: Boolean;
    GuideColor: Cardinal;      (* $AARRGGBB *)
    GridColor: Cardinal;
    GridSpacing: Double;       (* in GridUnits (the unit it was entered in) *)
    GridUnits: TRulerUnit;
    GridSubdiv: Integer;       (* lines per spacing, >= 1 *)
  end;

var
  GuidePrefs: TGuidePrefs;

procedure DefaultGuidePrefs(out P: TGuidePrefs);
(* grid line distance in document pixels (finest lines, subdivisions included) *)
function GridStepPixels(const P: TGuidePrefs; DPI: Double): Double;

(* ---------- commands (parameters kept apart from dialogs) ---------- *)

type
  TNewGuideParams = record
    Orientation: TGuideOrientation;
    Position: Double;          (* in Units, from the ruler origin *)
    Units: TRulerUnit;
  end;

(* adds the guide; returns its index. The caller pushes undo first. *)
function ApplyNewGuide(Doc: TImgDocument; const P: TNewGuideParams): Integer;

(* ---------- rectangle / ellipse mask (and crop) geometry ----------
   Normal: from the anchor A to the pointer B (Square = equal sides,
   Centre = A is the centre). Fixed Ratio: the larger pointer delta drives
   the size and the other side follows the ratio (rounded to whole pixels);
   Square is ignored, Centre works. Fixed Size: a rectangle of exactly
   SizeW x SizeH (converted to whole pixels with UnitsToPixelCount) whose
   top-left corner (or centre, with Centre) is at the pointer.
   Pixel rule: positions round half up (Floor(V + 0.5)); a size given in
   units becomes Floor(px + 0.5 + 1e-6), at least 1, so 2 in at 300 dpi is
   exactly 600 px and 1 cm at 300 dpi is 118 px (118.11). *)
type
  TMarqueeStyle = (msNormal, msFixedRatio, msFixedSize);

  TMarqueeOptions = record
    Style: TMarqueeStyle;
    RatioW, RatioH: Double;
    SizeW, SizeH: Double;      (* in SizeUnits *)
    SizeUnits: TRulerUnit;
  end;

const
  MarqueeStyleNames: array[TMarqueeStyle] of string = ('Normal', 'Fixed Ratio', 'Fixed Size');

var
  MarqueeOpts: TMarqueeOptions;

procedure DefaultMarqueeOptions(out O: TMarqueeOptions);
function RoundHalfUp(V: Double): Integer;
function UnitsToPixelCount(V: Double; U: TRulerUnit; DPI: Double): Integer;
procedure FixedSizePixels(const O: TMarqueeOptions; DPI: Double; out W, H: Integer);
(* Normal / Fixed Ratio drag rectangle *)
function MarqueeDragRect(const O: TMarqueeOptions; AX, AY, BX, BY: Double;
  Square, Centre: Boolean): TIntRect;
(* Fixed Size rectangle at the pointer *)
function MarqueeFixedRect(W, H: Integer; PX, PY: Double; Centre: Boolean): TIntRect;

const
  GuideChunkId = 'GUID';

implementation

(* ---------- TGuideList ---------- *)

function TGuideList.GetItem(Index: Integer): TGuide;
begin
  if (Index < 0) or (Index >= FCount) then
    raise EListError.CreateFmt('Guide index %d out of range', [Index]);
  Result := FItems[Index];
end;

function TGuideList.Add(O: TGuideOrientation; APos: Double): Integer;
begin
  if FCount = Length(FItems) then SetLength(FItems, FCount * 2 + 8);
  FItems[FCount].Orientation := O;
  FItems[FCount].Position := APos;
  Result := FCount;
  Inc(FCount);
end;

procedure TGuideList.Delete(Index: Integer);
var
  I: Integer;
begin
  if (Index < 0) or (Index >= FCount) then Exit;
  for I := Index to FCount - 2 do FItems[I] := FItems[I + 1];
  Dec(FCount);
end;

procedure TGuideList.Clear;
begin
  FCount := 0;
  FItems := nil;
end;

procedure TGuideList.SetPosition(Index: Integer; APos: Double);
begin
  if (Index >= 0) and (Index < FCount) then FItems[Index].Position := APos;
end;

procedure TGuideList.AssignGuides(Source: TGuideList);
var
  I: Integer;
begin
  Clear;
  if Source = nil then Exit;
  SetLength(FItems, Source.FCount);
  for I := 0 to Source.FCount - 1 do FItems[I] := Source.FItems[I];
  FCount := Source.FCount;
end;

procedure TGuideList.Assign(Source: TGuideList);
begin
  AssignGuides(Source);
  if Source <> nil then
  begin
    OriginX := Source.OriginX;
    OriginY := Source.OriginY;
  end
  else
  begin
    OriginX := 0;
    OriginY := 0;
  end;
end;

function TGuideList.SameGuides(Other: TGuideList): Boolean;
var
  I: Integer;
begin
  if Other = nil then Exit(FCount = 0);
  Result := FCount = Other.FCount;
  if not Result then Exit;
  for I := 0 to FCount - 1 do
    if (FItems[I].Orientation <> Other.FItems[I].Orientation) or
      (FItems[I].Position <> Other.FItems[I].Position) then Exit(False);
end;

function TGuideList.HitTest(X, Y, Tolerance: Double): Integer;
var
  I: Integer;
  D, Best: Double;
begin
  Result := -1;
  Best := Tolerance;
  for I := FCount - 1 downto 0 do
  begin
    if FItems[I].Orientation = goHorizontal then D := Abs(Y - FItems[I].Position)
    else D := Abs(X - FItems[I].Position);
    if D <= Best then
    begin
      (* the topmost (newest) guide wins a tie *)
      if (Result < 0) or (D < Best) then Result := I;
      Best := D;
    end;
  end;
end;

procedure TGuideList.Offset(DX, DY: Double);
var
  I: Integer;
begin
  for I := 0 to FCount - 1 do
    if FItems[I].Orientation = goHorizontal then
      FItems[I].Position := FItems[I].Position + DY
    else
      FItems[I].Position := FItems[I].Position + DX;
end;

procedure TGuideList.Scale(SX, SY: Double);
var
  I: Integer;
begin
  for I := 0 to FCount - 1 do
    if FItems[I].Orientation = goHorizontal then
      FItems[I].Position := FItems[I].Position * SY
    else
      FItems[I].Position := FItems[I].Position * SX;
end;

procedure TGuideList.Rotate90(CW: Boolean; OldW, OldH: Integer);
var
  I: Integer;
  P: Double;
begin
  (* CW: (x, y) -> (OldH - y, x); CCW: (x, y) -> (y, OldW - x) *)
  for I := 0 to FCount - 1 do
  begin
    P := FItems[I].Position;
    if FItems[I].Orientation = goHorizontal then
    begin
      FItems[I].Orientation := goVertical;
      if CW then FItems[I].Position := OldH - P else FItems[I].Position := P;
    end
    else
    begin
      FItems[I].Orientation := goHorizontal;
      if CW then FItems[I].Position := P else FItems[I].Position := OldW - P;
    end;
  end;
end;

procedure TGuideList.Rotate180(OldW, OldH: Integer);
begin
  FlipH(OldW);
  FlipV(OldH);
end;

procedure TGuideList.FlipH(W: Integer);
var
  I: Integer;
begin
  for I := 0 to FCount - 1 do
    if FItems[I].Orientation = goVertical then
      FItems[I].Position := W - FItems[I].Position;
end;

procedure TGuideList.FlipV(H: Integer);
var
  I: Integer;
begin
  for I := 0 to FCount - 1 do
    if FItems[I].Orientation = goHorizontal then
      FItems[I].Position := H - FItems[I].Position;
end;

(* little-endian helpers; doubles are IEEE 754 binary64 on every target *)

procedure PutU8(S: TStream; V: Byte);
begin
  S.WriteBuffer(V, 1);
end;

procedure PutU16(S: TStream; V: Word);
var
  B: array[0..1] of Byte;
begin
  B[0] := V and $FF;
  B[1] := V shr 8;
  S.WriteBuffer(B, 2);
end;

procedure PutU32(S: TStream; V: Cardinal);
var
  B: array[0..3] of Byte;
begin
  B[0] := V and $FF;
  B[1] := (V shr 8) and $FF;
  B[2] := (V shr 16) and $FF;
  B[3] := V shr 24;
  S.WriteBuffer(B, 4);
end;

procedure PutF64(S: TStream; V: Double);
var
  Q: UInt64;
  B: array[0..7] of Byte;
  I: Integer;
begin
  Move(V, Q, 8);
  for I := 0 to 7 do
  begin
    B[I] := Q and $FF;
    Q := Q shr 8;
  end;
  S.WriteBuffer(B, 8);
end;

function GetF64(const D: TBytes; Ofs: Integer): Double;
var
  Q: UInt64;
  I: Integer;
begin
  Q := 0;
  for I := 7 downto 0 do Q := (Q shl 8) or D[Ofs + I];
  Move(Q, Result, 8);
end;

function GetU32(const D: TBytes; Ofs: Integer): Cardinal;
begin
  Result := Cardinal(D[Ofs]) or (Cardinal(D[Ofs + 1]) shl 8) or
    (Cardinal(D[Ofs + 2]) shl 16) or (Cardinal(D[Ofs + 3]) shl 24);
end;

procedure TGuideList.SaveToStream(S: TStream);
var
  I: Integer;
begin
  PutU16(S, 1);
  PutF64(S, OriginX);
  PutF64(S, OriginY);
  PutU32(S, FCount);
  for I := 0 to FCount - 1 do
  begin
    PutU8(S, Ord(FItems[I].Orientation));
    PutF64(S, FItems[I].Position);
  end;
end;

function ValidCoord(V: Double): Boolean;
begin
  Result := not IsNan(V) and not IsInfinite(V) and (Abs(V) <= 1E7);
end;

function TGuideList.LoadFromBytes(const Data: TBytes; Ofs, Len: Integer): Boolean;
var
  N, I, P: Integer;
  Ver, O: Integer;
  OX, OY, V: Double;
  Tmp: TGuideArray;
begin
  Result := False;
  if (Ofs < 0) or (Len < 22) or (Ofs + Len > Length(Data)) then Exit;
  Ver := Data[Ofs] or (Data[Ofs + 1] shl 8);
  if Ver <> 1 then Exit;
  OX := GetF64(Data, Ofs + 2);
  OY := GetF64(Data, Ofs + 10);
  if not ValidCoord(OX) or not ValidCoord(OY) then Exit;
  if GetU32(Data, Ofs + 18) > 100000 then Exit;
  N := Integer(GetU32(Data, Ofs + 18));
  if 22 + Int64(N) * 9 > Len then Exit;
  SetLength(Tmp, N);
  P := Ofs + 22;
  for I := 0 to N - 1 do
  begin
    O := Data[P];
    V := GetF64(Data, P + 1);
    if (O > 1) or not ValidCoord(V) then Exit;
    Tmp[I].Orientation := TGuideOrientation(O);
    Tmp[I].Position := V;
    Inc(P, 9);
  end;
  FItems := Tmp;
  FCount := N;
  OriginX := OX;
  OriginY := OY;
  Result := True;
end;

(* ---------- registry ---------- *)

var
  GDocs: TList = nil;     (* TImgDocument *)
  GLists: TList = nil;    (* TGuideList, same index *)

function DocGuides(Doc: TImgDocument; CreateIfMissing: Boolean): TGuideList;
var
  I: Integer;
begin
  Result := nil;
  if (Doc = nil) or (GDocs = nil) then Exit;
  I := GDocs.IndexOf(Doc);
  if I >= 0 then Exit(TGuideList(GLists[I]));
  if not CreateIfMissing then Exit;
  Result := TGuideList.Create;
  GDocs.Add(Doc);
  GLists.Add(Result);
end;

procedure ReleaseDocGuides(Doc: TImgDocument);
var
  I: Integer;
begin
  if GDocs = nil then Exit;
  I := GDocs.IndexOf(Doc);
  if I < 0 then Exit;
  TGuideList(GLists[I]).Free;
  GDocs.Delete(I);
  GLists.Delete(I);
end;

function DocGuideCount(Doc: TImgDocument): Integer;
var
  L: TGuideList;
begin
  L := DocGuides(Doc, False);
  if L = nil then Result := 0 else Result := L.Count;
end;

procedure GuidesOffset(Doc: TImgDocument; DX, DY: Double);
var
  L: TGuideList;
begin
  L := DocGuides(Doc, False);
  if L <> nil then L.Offset(DX, DY);
end;

procedure GuidesScale(Doc: TImgDocument; SX, SY: Double);
var
  L: TGuideList;
begin
  L := DocGuides(Doc, False);
  if L <> nil then L.Scale(SX, SY);
end;

procedure GuidesRotate90(Doc: TImgDocument; CW: Boolean; OldW, OldH: Integer);
var
  L: TGuideList;
begin
  L := DocGuides(Doc, False);
  if L <> nil then L.Rotate90(CW, OldW, OldH);
end;

procedure GuidesRotate180(Doc: TImgDocument; W, H: Integer);
var
  L: TGuideList;
begin
  L := DocGuides(Doc, False);
  if L <> nil then L.Rotate180(W, H);
end;

procedure GuidesFlip(Doc: TImgDocument; Horizontal: Boolean; Extent: Integer);
var
  L: TGuideList;
begin
  L := DocGuides(Doc, False);
  if L = nil then Exit;
  if Horizontal then L.FlipH(Extent) else L.FlipV(Extent);
end;

procedure DocDestroyed(Doc: TImgDocument);
begin
  ReleaseDocGuides(Doc);
end;

(* ---------- .fxp chunk ---------- *)

procedure SaveGuideChunk(Doc: TImgDocument; Data: TStream);
var
  L: TGuideList;
begin
  L := DocGuides(Doc, False);
  if (L = nil) or ((L.Count = 0) and (L.OriginX = 0) and (L.OriginY = 0)) then Exit;
  L.SaveToStream(Data);
end;

procedure LoadGuideChunk(Doc: TImgDocument; const Data: TBytes; Ofs, Len: Integer);
var
  L: TGuideList;
begin
  L := TGuideList.Create;
  try
    if L.LoadFromBytes(Data, Ofs, Len) then DocGuides(Doc).Assign(L);
  finally
    L.Free;
  end;
end;

(* ---------- undo extension: guide positions ---------- *)

function UndoCapture(Doc: TImgDocument): TObject;
var
  L, C: TGuideList;
begin
  Result := nil;
  L := DocGuides(Doc, False);
  if (L = nil) or (L.Count = 0) then Exit;
  C := TGuideList.Create;
  C.AssignGuides(L);
  Result := C;
end;

procedure UndoRestore(Doc: TImgDocument; Data: TObject);
var
  L: TGuideList;
begin
  L := DocGuides(Doc, Data <> nil);
  if L <> nil then L.AssignGuides(TGuideList(Data));
end;

(* ---------- units ---------- *)

function PixelsPerUnit(U: TRulerUnit; DPI: Double): Double;
begin
  if DPI <= 0 then DPI := 96;
  case U of
    ruInches: Result := DPI;
    ruCentimeters: Result := DPI / 2.54;
    ruMillimeters: Result := DPI / 25.4;
    ruPoints: Result := DPI / 72;
    ruPicas: Result := DPI / 6;
  else
    Result := 1;
  end;
end;

function PixelsToUnits(Px: Double; U: TRulerUnit; DPI: Double): Double;
begin
  Result := Px / PixelsPerUnit(U, DPI);
end;

function UnitsToPixels(V: Double; U: TRulerUnit; DPI: Double): Double;
begin
  Result := V * PixelsPerUnit(U, DPI);
end;

function FormatUnitValue(V: Double; Decimals: Integer): string;
var
  I: Integer;
  F: Double;
begin
  if Decimals < 0 then Decimals := 0;
  F := Power(10, Decimals);
  V := Floor(V * F + 0.5) / F;
  if V = 0 then V := 0; (* no '-0' *)
  Result := FloatToStrF(V, ffFixed, 18, Decimals);
  if Decimals > 0 then
  begin
    I := Length(Result);
    while (I > 0) and (Result[I] = '0') do Dec(I);
    if (I > 0) and not CharInSet(Result[I], ['0'..'9']) then Dec(I);
    SetLength(Result, I);
  end;
end;

function RulerUnitFromName(const S: string; Default: TRulerUnit): TRulerUnit;
var
  U: TRulerUnit;
begin
  for U := Low(TRulerUnit) to High(TRulerUnit) do
    if SameText(S, RulerUnitNames[U]) or SameText(S, RulerUnitAbbrev[U]) then Exit(U);
  Result := Default;
end;

(* ---------- rulers ---------- *)

procedure RulerSteps(U: TRulerUnit; ScreenPerUnit, MinMajor, MinMinor: Double;
  out Major: Double; out Subdiv: Integer);
const
  Lead: array[0..2] of Integer = (1, 2, 5);
var
  E, I, K: Integer;
  Step, Base: Double;
  Found, Binary: Boolean;
  Cands: array[0..2] of Integer;
  NC: Integer;
begin
  Major := 1;
  Subdiv := 1;
  if (ScreenPerUnit <= 0) or IsNan(ScreenPerUnit) then Exit;
  Found := False;
  Binary := False;
  Step := 1;
  (* binary fractions of an inch first: 1/64 .. 1/2 *)
  if U = ruInches then
  begin
    Step := 1 / 64;
    while Step < 1 do
    begin
      if Step * ScreenPerUnit >= MinMajor then
      begin
        Found := True;
        Binary := True;
        Break;
      end;
      Step := Step * 2;
    end;
  end;
  if not Found then
  begin
    (* whole pixels / inches at least; other units go down to 1/10000 *)
    if U in [ruInches, ruPixels] then E := 0 else E := -4;
    while (E <= 12) and not Found do
    begin
      Base := Power(10, E);
      for I := 0 to 2 do
      begin
        Step := Lead[I] * Base;
        if Step * ScreenPerUnit >= MinMajor then
        begin
          Found := True;
          Break;
        end;
      end;
      Inc(E);
    end;
  end;
  Major := Step;
  (* minor ticks *)
  NC := 0;
  if Binary or ((U = ruInches) and (Abs(Step - 1) < 1E-9)) then
  begin
    Cands[0] := 8; Cands[1] := 4; Cands[2] := 2; NC := 3;
  end
  else
  begin
    K := Round(Step / Power(10, Floor(Log10(Step) + 1E-9)));
    case K of
      1: begin Cands[0] := 10; Cands[1] := 5; Cands[2] := 2; NC := 3; end;
      2: begin Cands[0] := 4; Cands[1] := 2; NC := 2; end;
      5: begin Cands[0] := 5; NC := 1; end;
    end;
  end;
  for I := 0 to NC - 1 do
    if Step * ScreenPerUnit / Cands[I] >= MinMinor then
    begin
      Subdiv := Cands[I];
      Exit;
    end;
end;

(* ---------- snapping ---------- *)

procedure InitSnapContext(out C: TSnapContext);
begin
  C.Tolerance := 0;
  C.UseEdges := False;
  C.DocW := 0;
  C.DocH := 0;
  C.UseGuides := False;
  C.GuideX := nil;
  C.GuideY := nil;
  C.UseGrid := False;
  C.GridStep := 0;
  C.GridOX := 0;
  C.GridOY := 0;
end;

procedure SnapContextAddGuides(var C: TSnapContext; L: TGuideList);
var
  I, NX, NY: Integer;
begin
  if L = nil then Exit;
  NX := Length(C.GuideX);
  NY := Length(C.GuideY);
  SetLength(C.GuideX, NX + L.Count);
  SetLength(C.GuideY, NY + L.Count);
  for I := 0 to L.Count - 1 do
    if L[I].Orientation = goVertical then
    begin
      C.GuideX[NX] := L[I].Position;
      Inc(NX);
    end
    else
    begin
      C.GuideY[NY] := L[I].Position;
      Inc(NY);
    end;
  SetLength(C.GuideX, NX);
  SetLength(C.GuideY, NY);
  C.UseGuides := True;
end;

(* nearest target to V on one axis; Dist = distance (Infinity when none) *)
procedure NearestTarget(const C: TSnapContext; Axis: Integer; V: Double;
  out Target, Dist: Double);
var
  I: Integer;
  D, T, Ext, O: Double;

  procedure Try_(Cand: Double);
  begin
    D := Abs(V - Cand);
    if D < Dist then
    begin
      Dist := D;
      Target := Cand;
    end;
  end;

begin
  Dist := Infinity;
  Target := V;
  (* guides first, so a guide on a grid line or edge wins the tie *)
  if C.UseGuides then
  begin
    if Axis = 0 then
      for I := 0 to High(C.GuideX) do Try_(C.GuideX[I])
    else
      for I := 0 to High(C.GuideY) do Try_(C.GuideY[I]);
  end;
  if C.UseEdges then
  begin
    if Axis = 0 then Ext := C.DocW else Ext := C.DocH;
    Try_(0);
    Try_(Ext);
  end;
  if C.UseGrid and (C.GridStep > 0) then
  begin
    if Axis = 0 then O := C.GridOX else O := C.GridOY;
    T := O + Floor((V - O) / C.GridStep + 0.5) * C.GridStep;
    Try_(T);
  end;
end;

function SnapAxis(const C: TSnapContext; Axis: Integer; V: Double; out Snapped: Double): Boolean;
var
  T, D: Double;
begin
  NearestTarget(C, Axis, V, T, D);
  Result := D <= C.Tolerance;
  if Result then Snapped := T else Snapped := V;
end;

function SnapPoint(const C: TSnapContext; var X, Y: Double): Integer;
var
  S: Double;
begin
  Result := 0;
  if SnapAxis(C, 0, X, S) then
  begin
    X := S;
    Result := Result or snapX;
  end;
  if SnapAxis(C, 1, Y, S) then
  begin
    Y := S;
    Result := Result or snapY;
  end;
end;

function SnapSpan(const C: TSnapContext; Axis: Integer; const Vals: array of Double;
  out Delta: Double): Boolean;
var
  I: Integer;
  T, D, Best: Double;
begin
  Result := False;
  Delta := 0;
  Best := Infinity;
  for I := 0 to High(Vals) do
  begin
    NearestTarget(C, Axis, Vals[I], T, D);
    if (D <= C.Tolerance) and (D < Best) then
    begin
      Best := D;
      Delta := T - Vals[I];
      Result := True;
    end;
  end;
end;

(* ---------- preferences ---------- *)

procedure DefaultGuidePrefs(out P: TGuidePrefs);
begin
  P.Units := ruPixels;
  P.ShowRulers := False;
  P.ShowGuides := True;
  P.LockGuides := False;
  P.SnapToGuides := True;
  P.SnapToGrid := False;
  P.ShowGrid := False;
  P.GuideColor := $FF00C8FF;     (* cyan *)
  P.GridColor := $FF808080;
  P.GridSpacing := 50;
  P.GridUnits := ruPixels;
  P.GridSubdiv := 1;
end;

function GridStepPixels(const P: TGuidePrefs; DPI: Double): Double;
begin
  Result := UnitsToPixels(P.GridSpacing, P.GridUnits, DPI) / Max(1, P.GridSubdiv);
end;

(* ---------- commands ---------- *)

function ApplyNewGuide(Doc: TImgDocument; const P: TNewGuideParams): Integer;
var
  L: TGuideList;
  Px: Double;
begin
  L := DocGuides(Doc);
  Px := UnitsToPixels(P.Position, P.Units, Doc.DPI);
  if P.Orientation = goHorizontal then Px := Px + L.OriginY
  else Px := Px + L.OriginX;
  Result := L.Add(P.Orientation, Px);
end;

(* ---------- marquee geometry ---------- *)

procedure DefaultMarqueeOptions(out O: TMarqueeOptions);
begin
  O.Style := msNormal;
  O.RatioW := 16;
  O.RatioH := 9;
  O.SizeW := 640;
  O.SizeH := 480;
  O.SizeUnits := ruPixels;
end;

function RoundHalfUp(V: Double): Integer;
begin
  Result := Floor(V + 0.5);
end;

function UnitsToPixelCount(V: Double; U: TRulerUnit; DPI: Double): Integer;
var
  Px: Double;
begin
  Px := UnitsToPixels(V, U, DPI);
  if IsNan(Px) or (Px < 1) then Exit(1);
  if Px > 1E6 then Exit(1000000);
  Result := Max(1, Floor(Px + 0.5 + 1E-6));
end;

procedure FixedSizePixels(const O: TMarqueeOptions; DPI: Double; out W, H: Integer);
begin
  W := UnitsToPixelCount(O.SizeW, O.SizeUnits, DPI);
  H := UnitsToPixelCount(O.SizeH, O.SizeUnits, DPI);
end;

function MarqueeDragRect(const O: TMarqueeOptions; AX, AY, BX, BY: Double;
  Square, Centre: Boolean): TIntRect;
var
  X1, Y1, X2, Y2, W, H, S: Integer;
  RW, RH, DX, DY: Double;
begin
  if O.Style = msFixedRatio then
  begin
    RW := O.RatioW;
    RH := O.RatioH;
    if not (RW > 0) or not (RH > 0) then
    begin
      RW := 1;
      RH := 1;
    end;
    if Centre then
    begin
      W := RoundHalfUp(2 * Abs(BX - AX));
      H := RoundHalfUp(2 * Abs(BY - AY));
    end
    else
    begin
      W := Abs(RoundHalfUp(BX) - RoundHalfUp(AX));
      H := Abs(RoundHalfUp(BY) - RoundHalfUp(AY));
    end;
    (* the larger delta (relative to the ratio) drives *)
    if W * RH >= H * RW then
      H := RoundHalfUp(W * RH / RW)
    else
      W := RoundHalfUp(H * RW / RH);
    if Centre then
    begin
      X1 := RoundHalfUp(AX - W / 2);
      Y1 := RoundHalfUp(AY - H / 2);
      Exit(IntRect(X1, Y1, X1 + W, Y1 + H));
    end;
    X1 := RoundHalfUp(AX);
    Y1 := RoundHalfUp(AY);
    if BX >= AX then X2 := X1 + W else X2 := X1 - W;
    if BY >= AY then Y2 := Y1 + H else Y2 := Y1 - H;
    Exit(IntRect(Min(X1, X2), Min(Y1, Y2), Max(X1, X2), Max(Y1, Y2)));
  end;
  (* normal *)
  if Centre then
  begin
    DX := Abs(BX - AX);
    DY := Abs(BY - AY);
    if Square then
    begin
      DX := Max(DX, DY);
      DY := DX;
    end;
    W := RoundHalfUp(2 * DX);
    H := RoundHalfUp(2 * DY);
    X1 := RoundHalfUp(AX - W / 2);
    Y1 := RoundHalfUp(AY - H / 2);
    Exit(IntRect(X1, Y1, X1 + W, Y1 + H));
  end;
  X1 := RoundHalfUp(AX); Y1 := RoundHalfUp(AY);
  X2 := RoundHalfUp(BX); Y2 := RoundHalfUp(BY);
  if Square then
  begin
    W := X2 - X1; H := Y2 - Y1;
    S := Max(Abs(W), Abs(H));
    if W < 0 then X2 := X1 - S else X2 := X1 + S;
    if H < 0 then Y2 := Y1 - S else Y2 := Y1 + S;
  end;
  Result := IntRect(Min(X1, X2), Min(Y1, Y2), Max(X1, X2), Max(Y1, Y2));
end;

function MarqueeFixedRect(W, H: Integer; PX, PY: Double; Centre: Boolean): TIntRect;
var
  L, T: Integer;
begin
  if Centre then
  begin
    L := RoundHalfUp(PX - W / 2);
    T := RoundHalfUp(PY - H / 2);
  end
  else
  begin
    L := RoundHalfUp(PX);
    T := RoundHalfUp(PY);
  end;
  Result := IntRect(L, T, L + W, T + H);
end;

procedure FreeRegistry;
var
  I: Integer;
begin
  for I := 0 to GLists.Count - 1 do TGuideList(GLists[I]).Free;
  FreeAndNil(GLists);
  FreeAndNil(GDocs);
end;

initialization
  GDocs := TList.Create;
  GLists := TList.Create;
  DefaultGuidePrefs(GuidePrefs);
  DefaultMarqueeOptions(MarqueeOpts);
  AddDocDestroyHook(DocDestroyed);
  RegisterUndoExtension(UndoCapture, UndoRestore);
  RegisterFxpChunk(GuideChunkId, SaveGuideChunk, LoadGuideChunk);

finalization
  FreeRegistry;

end.
