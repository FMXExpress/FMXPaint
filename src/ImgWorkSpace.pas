unit ImgWorkSpace;

(*
  FMXPaint - the document's working colour space for compositing: RGB,
  Lab or CMYK (TImgDocument.LabBlend / CmykBlend; a Lab or CMYK PSD opens
  with its own space, Image > Mode > Working Space switches it).

  The pixels stay RGB (sRGB, converted through the file's profile when it
  was read). Where a layer is blended onto the pixels below it, both
  colours are converted to the working space, mixed there with the blend
  mode, and the result is converted back to RGB, as Photoshop composites
  a Lab or CMYK document. Only documents with the flag pay for it, and
  only pixels that really mix: an opaque Normal pixel is copied.
  lab12: a Lab document's compositor buffers now hold Lab (ImgLabStore);
  the RGB mixing here remains for what is drawn on an RGB copy.

  CMYK (worked out from Photoshop's own merged images in the psd-tools test
  files, e.g. blend-modes/cmyk-blend-modes.psd, to within 1 level of 255):
    - the channels are taken as Photoshop stores them, 1 = no ink (the
      "inverted" values), and every separable mode applies its RGB
      formula to each of C, M, Y and K;
    - Hue, Saturation and Color apply the RGB formulas to C, M, Y and keep
      the backdrop's K; Luminosity does the same and takes the source's K;
    - Darker / Lighter Color pick the whole colour by 0.3 C + 0.59 M +
      0.11 Y times K (stored values);
    - semi-transparent pixels, opacity and masks mix the four channels
      linearly (straight alpha, Photoshop's formula).
    RGB -> CMYK goes through a 33^3 table that inverts the profile's own
    CMYK -> RGB (the file's profile, else FMXPaint's generic CMYK profile)
    with the least black that reaches the colour ("minimum K"); CMYK ->
    RGB through a 17^4 table of the profile. The separation of a colour
    therefore need not be the one the file stored (Photoshop's GCR is not
    in the file); for the psd-tools files this costs well under one level.

  Lab (Photoshop's encoding: L 0..100 -> 0..1, a and b with 0 at 0.5):
    - Normal mixing: ImgPsdLayers.PsdLabMixPixel (as before);
    - Multiply and Screen: the formula on L; a and b mix as Overlay, which
      is what Photoshop does with them (D. Margulis, "Photoshop LAB Color",
      2005: "Setting the A or B channel to Multiply actually is the same as
      setting it to Overlay mode");
    - Overlay, Soft Light, Hard Light, Vivid Light, Linear Light, Pin
      Light, Hard Mix, Linear Burn and Linear Dodge: the formula on each
      of L, a, b;
    - Luminosity takes the source's L, Color its a and b, Hue its hue angle
      (backdrop chroma), Saturation its chroma (backdrop hue);
    - Photoshop does not offer Darken, Lighten, Color Dodge, Color Burn,
      Difference, Exclusion, Subtract, Divide, Darker Color and Lighter
      Color in Lab documents (Adobe's help; Margulis): such layers keep
      blending in RGB here (WsModeAvailable tells the UI).
    No Photoshop Lab file with blend modes was available to compare
    against, so the Lab rules above follow the published descriptions.

  16 bits: the same rules in floating point (CMYK tables are float).

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore;

type
  TWorkSpace = (wsRGB, wsLab, wsCmyk,
    wsLinear); (* compose32: linear light (32-bit documents, ImgLinear32) *)
  TWsVec = array[0..3] of Double;

const
  WorkSpaceNames: array[TWorkSpace] of string = ('RGB', 'Lab', 'CMYK', 'Linear');
  (* stable ids for files and macros (never renumber) *)
  WorkSpaceIds: array[TWorkSpace] of Byte = (0, 1, 2, 3);

function DocWorkSpace(Doc: TImgDocument): TWorkSpace;
(* sets the flags (no undo, no Changed); Icc: the CMYK profile (empty =
   FMXPaint's generic CMYK profile), ignored for RGB / Lab *)
procedure SetDocWorkSpace(Doc: TImgDocument; WS: TWorkSpace; const Icc: TBytes);
function WorkSpaceFromId(Id: Integer; out WS: TWorkSpace): Boolean;
function WorkSpaceFromName(const S: string; out WS: TWorkSpace): Boolean;
(* the blend mode is one Photoshop offers in a document of that space *)
function WsModeAvailable(WS: TWorkSpace; Mode: TBlendMode): Boolean;

(* ---- compositor hooks (ImgLayers / ImgLayersHi) ---- *)
type
  (* 8-bit conversion caches (direct-mapped; a check word guards against
     a slot written by another thread while it is read) *)
  TWsToEntry = record
    Check: Cardinal;
    (* hifx16: Double, so that a hit gives what the miss gave (with
       Single, the result depended on the order pixels were met in) *)
    V: array[0..3] of Double;
  end;
  TWsToCache = array of TWsToEntry;
  TWsFromEntry = record
    Check: Cardinal;
    Rgb: Cardinal;
  end;
  TWsFromCache = array of TWsFromEntry;

  TWsBlender = class
  private
    FToC: TWsToCache;
    FFromC: TWsFromCache;
    procedure BlendX(var DR, DG, DB, DA: Double; SR, SG, SB, SA: Double; Mode: TBlendMode;
      Cov: Double; Q8: Boolean);
  public
    Space: TWorkSpace;
    constructor Create;
    (* 8-bit documents: ToSpace of an 8-bit colour, and FromSpace through
       8 bits a channel (as Photoshop keeps an 8-bit Lab or CMYK file), both
       cached *)
    (* what ToSpace8 / FromSpace8 compute on a cache miss: ToSpace /
       FromSpace, or a faster version good to well under an 8-bit level *)
    procedure ToSpaceQ(R, G, B: Double; out V: TWsVec); virtual;
    procedure FromSpaceQ(const V: TWsVec; out R, G, B: Double); virtual;
    procedure ToSpace8(R, G, B: Byte; out V: TWsVec);
    procedure FromSpace8(const V: TWsVec; out R, G, B: Byte);
    procedure ToSpace(R, G, B: Double; out V: TWsVec); virtual; abstract;
    procedure FromSpace(const V: TWsVec; out R, G, B: Double); virtual; abstract;
    function Channels: Integer; virtual; abstract;
    (* Dst := Src over Dst by Mode with coverage Cov (0..1, times Src's
       alpha), straight alpha; colours and alpha 0..1 *)
    procedure BlendF(var DR, DG, DB, DA: Double; SR, SG, SB, SA: Double; Mode: TBlendMode; Cov: Double);
    (* the result colour of Mode for opaque colours, in the space *)
    procedure BlendVec(const D, S: TWsVec; Mode: TBlendMode; out Res: TWsVec); virtual; abstract;
    procedure Blend8(var Dst: TPixel; const Src: TPixel; Mode: TBlendMode; Cov: Integer);
    procedure Blend16(var DR, DG, DB, DA: Word; SR, SG, SB, SA: Word; Mode: TBlendMode; Cov: Integer);
    (* Pass Through groups: Buf := Buf mixed with T, weight K (0..1) *)
    procedure Mix8(var B: TPixel; const T: TPixel; K: Double);
    procedure Mix16(var BR, BG, BB, BA: Word; TR, TG, TB, TA: Word; K: Double);
  end;

(* the blender that composites Mode in Doc's working space, or nil (plain
   RGB compositing). Normal in a Lab document answers nil: ImgLayers
   keeps its Lab path for it. The object is cached; do not free. *)
function WsBlenderFor(Doc: TImgDocument; Mode: TBlendMode): TWsBlender;
(* the blender for Pass Through mixing (group opacity / mask), or nil *)
function WsMixerFor(Doc: TImgDocument): TWsBlender;
(* the blender of a space (CMYK: Icc's tables) - tests and adjustments *)
function WsBlenderOf(WS: TWorkSpace; const Icc: TBytes): TWsBlender;
(* ---- cmyk14 ---- the CMYK profile a CMYK blender converts with (the
   file's, or the default one); empty for other blenders *)
function WsCmykProfile(Ws: TWsBlender): TBytes;
(* ---- end cmyk14 ---- *)

(* ---- conversions (tests, adjustments) ---- *)
(* CMYK as stored by Photoshop (1 = no ink), through Icc (empty = generic) *)
procedure WsCmykToRgb(const Icc: TBytes; const V: TWsVec; out R, G, B: Double);
procedure WsRgbToCmyk(const Icc: TBytes; R, G, B: Double; out V: TWsVec);
(* Lab in Photoshop's 0..1 encoding (L / 100, a / 256 + 0.5, b / 256 + 0.5) *)
procedure WsRgbToLabEnc(R, G, B: Double; out V: TWsVec);
procedure WsLabEncToRgb(const V: TWsVec; out R, G, B: Double);

implementation

uses
  ImgBlend, ImgIcc, ImgCmyk, ImgPsdLayers,
  ImgHiPar, (* hifx16: the CMYK inverse built on several threads *)
  ImgLinear32; (* compose32 *)

type
  TSingles = array of Single;

  TLabTable = array of Double;

  TLabBlender = class(TWsBlender)
  private
    FDec: TLabTable;            (* 256: sRGB 8-bit -> linear *)
    FEnc: TLabTable;            (* LutN + 1: linear 0..1 -> sRGB *)
    FCbrt: TLabTable;           (* LutN + 1: Lab f(t), t 0..1 *)
    FToXyz, FToRgb: array[0..2, 0..2] of Double;
    function FastF(T: Double): Double;
    function FastEnc(V: Double): Double;
  public
    constructor Create;
    procedure ToSpaceQ(R, G, B: Double; out V: TWsVec); override;
    procedure FromSpaceQ(const V: TWsVec; out R, G, B: Double); override;
    procedure ToSpace(R, G, B: Double; out V: TWsVec); override;
    procedure FromSpace(const V: TWsVec; out R, G, B: Double); override;
    function Channels: Integer; override;
    procedure BlendVec(const D, S: TWsVec; Mode: TBlendMode; out Res: TWsVec); override;
  end;

  TCmykBlender = class(TWsBlender)
  private
    FFwd: TSingles;   (* FwdN^4 x 3: stored C, M, Y, K (C slowest) -> sRGB *)
    FInv: TSingles;   (* InvN^3 x 4: R, G, B (R slowest) -> stored C, M, Y, K *)
    FBad: TBytes;     (* InvN^3: 1 = the node's colour is out of reach *)
    procedure Build(const UseIcc: TBytes);
    function BuildFromB2A(const UseIcc: TBytes): Boolean;
    procedure FwdEval(const V: TWsVec; out R, G, B: Double);
    function Solve(R, G, B, K: Double; var C, M, Y: Double; MaxIt: Integer = 14): Double;
    procedure BuildInvRow(RG: Integer); (* hifx16 *)
  public
    (* the inverse came from the numeric search (no B2A table): ToSpace
       polishes colours the table interpolates poorly (gamut edges) *)
    Refine: Boolean;
    Icc: TBytes;      (* as given (empty = generic) *)
    Sig: Cardinal;
    constructor Create(const AIcc: TBytes; ASig: Cardinal);
    procedure ToSpace(R, G, B: Double; out V: TWsVec); override;
    procedure FromSpace(const V: TWsVec; out R, G, B: Double); override;
    function Channels: Integer; override;
    procedure BlendVec(const D, S: TWsVec; Mode: TBlendMode; out Res: TWsVec); override;
  end;

const
  FwdN = 17;
  InvN = 33;

var
  GLock: TMultiReadExclusiveWriteSynchronizer;
  GLab: TLabBlender = nil;
  GCmyk: TList = nil;           (* TCmykBlender, one per profile *)
  (* the last lookup: profile data pointer + length -> blender *)
  GLastPtr: Pointer = nil;
  GLastLen: Integer = -1;
  GLastBlender: TCmykBlender = nil;

(* ====================================================================== *)
(* document flags                                                          *)
(* ====================================================================== *)

function DocWorkSpace(Doc: TImgDocument): TWorkSpace;
begin
  if Doc = nil then Result := wsRGB
  else if Doc.LabBlend then Result := wsLab
  else if Doc.CmykBlend then Result := wsCmyk
  else if Doc.LinearBlend then Result := wsLinear (* compose32 *)
  else Result := wsRGB;
end;

procedure SetDocWorkSpace(Doc: TImgDocument; WS: TWorkSpace; const Icc: TBytes);
begin
  Doc.LabBlend := WS = wsLab;
  Doc.CmykBlend := WS = wsCmyk;
  Doc.LinearBlend := WS = wsLinear; (* compose32 *)
  if WS = wsCmyk then Doc.CmykBlendIcc := Copy(Icc, 0, Length(Icc))
  else Doc.CmykBlendIcc := nil;
end;

function WorkSpaceFromId(Id: Integer; out WS: TWorkSpace): Boolean;
var
  W: TWorkSpace;
begin
  Result := False;
  WS := wsRGB;
  for W := Low(TWorkSpace) to High(TWorkSpace) do
    if WorkSpaceIds[W] = Id then
    begin
      WS := W;
      Result := True;
    end;
end;

function WorkSpaceFromName(const S: string; out WS: TWorkSpace): Boolean;
var
  W: TWorkSpace;
begin
  Result := False;
  WS := wsRGB;
  for W := Low(TWorkSpace) to High(TWorkSpace) do
    if SameText(Trim(S), WorkSpaceNames[W]) then
    begin
      WS := W;
      Result := True;
    end;
end;

function WsModeAvailable(WS: TWorkSpace; Mode: TBlendMode): Boolean;
begin
  Result := True;
  if WS = wsLab then
    case Mode of
      bmDarken, bmLighten, bmColorDodge, bmColorBurn, bmDifference, bmExclusion,
      bmSubtract, bmDivide, bmDarkerColor, bmLighterColor:
        Result := False;
    end;
end;

(* ====================================================================== *)
(* generic mixing                                                          *)
(* ====================================================================== *)

function C01(V: Double): Double;
begin
  if V < 0 then Result := 0 else if V > 1 then Result := 1 else Result := V;
end;

function To8(V: Double): Byte;
begin
  if V <= 0 then Result := 0 else if V >= 1 then Result := 255 else Result := Round(V * 255);
end;

function To16(V: Double): Word;
begin
  if V <= 0 then Result := 0 else if V >= 1 then Result := 65535 else Result := Round(V * 65535);
end;

const
  WsCacheBits = 16;
  WsCacheSize = 1 shl WsCacheBits;

constructor TWsBlender.Create;
var
  I: Integer;
begin
  inherited Create;
  SetLength(FToC, WsCacheSize);
  SetLength(FFromC, WsCacheSize);
  (* a check that no key gives with these contents *)
  for I := 0 to WsCacheSize - 1 do
  begin
    FToC[I].Check := 0;
    FFromC[I].Check := 0;
  end;
end;

function WsSlot(Key: Cardinal): Cardinal;
var
  H: Cardinal;
begin
  H := Key * Cardinal(2654435761);
  Result := H shr (32 - WsCacheBits);
end;

(* ---- hifx16 ---- the check of an entry: its key and the bits of its
   four values (read in place: no copy of the entry) *)
type
  TWsVBits = array[0..7] of Cardinal;
  PWsVBits = ^TWsVBits;

function ToCheck(Key: Cardinal; const V: TWsVec): Cardinal;
var
  Q: PWsVBits;
begin
  Q := PWsVBits(@V[0]);
  Result := ((Key + 1) * 2654435761) xor ((Q^[0] xor (Q^[1] * 2654435761)) * 2246822519) xor
    ((Q^[2] xor (Q^[3] * 2654435761)) * 3266489917) xor
    ((Q^[4] xor (Q^[5] * 2654435761)) * 668265263) xor
    ((Q^[6] xor (Q^[7] * 2654435761)) * 374761393);
  if Result = 0 then Result := 1;
end;
(* ---- end hifx16 ---- *)

function FromCheck(Key, Rgb: Cardinal): Cardinal;
begin
  Result := (Key * 2654435761) xor ((Rgb + 1) * 2246822519) xor $5BD1E995;
  if Result = 0 then Result := 1;
end;

procedure TWsBlender.ToSpaceQ(R, G, B: Double; out V: TWsVec);
begin
  ToSpace(R, G, B, V);
end;

procedure TWsBlender.FromSpaceQ(const V: TWsVec; out R, G, B: Double);
begin
  FromSpace(V, R, G, B);
end;

procedure TWsBlender.ToSpace8(R, G, B: Byte; out V: TWsVec);
var
  Key, Slot, Ck: Cardinal;
  E: ^TWsToEntry; (* hifx16: read in place *)
  I: Integer;
begin
  Key := (Cardinal(R) shl 16) or (Cardinal(G) shl 8) or B;
  Slot := WsSlot(Key);
  E := @FToC[Slot];
  (* the check first, then the values it must match (another thread may be
     writing the slot) *)
  Ck := E^.Check;
  for I := 0 to 3 do V[I] := E^.V[I];
  if Ck = ToCheck(Key, V) then Exit;
  ToSpaceQ(R / 255, G / 255, B / 255, V);
  E^.Check := 0;
  for I := 0 to 3 do E^.V[I] := V[I];
  E^.Check := ToCheck(Key, V);
end;

procedure TWsBlender.FromSpace8(const V: TWsVec; out R, G, B: Byte);
var
  Key, Slot, Rgb: Cardinal;
  E: TWsFromEntry;
  Q: TWsVec;
  I: Integer;
  RR, GG, BB: Double;
  B8: Byte; (* hifx16 *)
begin
  Key := 0;
  for I := 0 to 3 do
  begin
    B8 := To8(V[I]); (* hifx16: once *)
    Q[I] := B8 / 255;
    Key := (Key shl 8) or Cardinal(B8);
  end;
  Slot := WsSlot(Key);
  E := FFromC[Slot];
  if (E.Rgb < $1000000) and (E.Check = FromCheck(Key, E.Rgb)) then
    Rgb := E.Rgb
  else
  begin
    FromSpaceQ(Q, RR, GG, BB);
    Rgb := (Cardinal(To8(RR)) shl 16) or (Cardinal(To8(GG)) shl 8) or To8(BB);
    E.Rgb := Rgb;
    E.Check := FromCheck(Key, Rgb);
    FFromC[Slot] := E;
  end;
  R := (Rgb shr 16) and $FF;
  G := (Rgb shr 8) and $FF;
  B := Rgb and $FF;
end;

procedure TWsBlender.BlendF(var DR, DG, DB, DA: Double; SR, SG, SB, SA: Double; Mode: TBlendMode; Cov: Double);
begin
  BlendX(DR, DG, DB, DA, SR, SG, SB, SA, Mode, Cov, False);
end;

procedure TWsBlender.BlendX(var DR, DG, DB, DA: Double; SR, SG, SB, SA: Double; Mode: TBlendMode;
  Cov: Double; Q8: Boolean);
var
  Sw, Dw, Ow: Double;
  D, S, Bl, Res: TWsVec;
  I, N: Integer;
  R8, G8, B8: Byte;
begin
  Sw := SA * Cov;
  if Sw <= 0 then Exit;
  Dw := DA;
  if (Mode = bmNormal) or (Mode = bmPassThrough) or (Mode = bmDissolve) then
  begin
    if (Sw >= 1) or (Dw <= 0) then
    begin
      (* nothing of the backdrop shows *)
      DR := SR;
      DG := SG;
      DB := SB;
      if Dw <= 0 then DA := Sw else DA := 1;
      Exit;
    end;
  end
  else if Dw <= 0 then
  begin
    DR := SR;
    DG := SG;
    DB := SB;
    DA := Sw;
    Exit;
  end;
  N := Channels;
  if Q8 then
  begin
    ToSpace8(To8(DR), To8(DG), To8(DB), D);
    ToSpace8(To8(SR), To8(SG), To8(SB), S);
  end
  else
  begin
    ToSpace(DR, DG, DB, D);
    ToSpace(SR, SG, SB, S);
  end;
  if (Mode = bmNormal) or (Mode = bmPassThrough) or (Mode = bmDissolve) then Bl := S
  else
  begin
    BlendVec(D, S, Mode, Bl);
    (* the blended colour is only used where there is a backdrop *)
    for I := 0 to N - 1 do Bl[I] := S[I] + (Bl[I] - S[I]) * Dw;
  end;
  if Dw >= 1 then
  begin
    for I := 0 to N - 1 do Res[I] := D[I] + (Bl[I] - D[I]) * Sw;
    Ow := 1;
  end
  else
  begin
    Ow := Sw + Dw * (1 - Sw);
    for I := 0 to N - 1 do Res[I] := (Bl[I] * Sw + D[I] * Dw * (1 - Sw)) / Ow;
  end;
  for I := N to 3 do Res[I] := 0;
  if Q8 then
  begin
    FromSpace8(Res, R8, G8, B8);
    DR := R8 / 255;
    DG := G8 / 255;
    DB := B8 / 255;
  end
  else
    FromSpace(Res, DR, DG, DB);
  DA := Ow;
end;

procedure TWsBlender.Blend8(var Dst: TPixel; const Src: TPixel; Mode: TBlendMode; Cov: Integer);
var
  DR, DG, DB, DA: Double;
begin
  if (Src.A = 0) or (Cov <= 0) then Exit;
  (* opaque Normal: a copy *)
  if ((Mode = bmNormal) or (Mode = bmPassThrough)) and (Src.A = 255) and (Cov >= 255) then
  begin
    Dst := Src;
    Exit;
  end;
  DR := Dst.R / 255;
  DG := Dst.G / 255;
  DB := Dst.B / 255;
  DA := Dst.A / 255;
  BlendX(DR, DG, DB, DA, Src.R / 255, Src.G / 255, Src.B / 255, Src.A / 255, Mode, Cov / 255, True);
  Dst.R := To8(DR);
  Dst.G := To8(DG);
  Dst.B := To8(DB);
  Dst.A := To8(DA);
end;

procedure TWsBlender.Blend16(var DR, DG, DB, DA: Word; SR, SG, SB, SA: Word; Mode: TBlendMode; Cov: Integer);
var
  R, G, B, A: Double;
begin
  if (SA = 0) or (Cov <= 0) then Exit;
  if ((Mode = bmNormal) or (Mode = bmPassThrough)) and (SA = 65535) and (Cov >= 65535) then
  begin
    DR := SR;
    DG := SG;
    DB := SB;
    DA := 65535;
    Exit;
  end;
  R := DR / 65535;
  G := DG / 65535;
  B := DB / 65535;
  A := DA / 65535;
  BlendF(R, G, B, A, SR / 65535, SG / 65535, SB / 65535, SA / 65535, Mode, Cov / 65535);
  DR := To16(R);
  DG := To16(G);
  DB := To16(B);
  DA := To16(A);
end;

(* premultiplied mixing of B (weight 1 - K) and T (weight K), in the space *)
procedure MixF(W: TWsBlender; var BR, BG, BB, BA: Double; TR, TG, TB, TA, K: Double; Q8: Boolean);
var
  Wb, Wt: Double;
  VB, VT, Res: TWsVec;
  I: Integer;
  R8, G8, B8: Byte;
begin
  Wb := BA * (1 - K);
  Wt := TA * K;
  if Wb + Wt <= 0 then
  begin
    BA := 0;
    Exit;
  end;
  if Wt <= 0 then
  begin
    BA := Wb;
    Exit;
  end;
  if Wb <= 0 then
  begin
    BR := TR;
    BG := TG;
    BB := TB;
    BA := Wt;
    Exit;
  end;
  if Q8 then
  begin
    W.ToSpace8(To8(BR), To8(BG), To8(BB), VB);
    W.ToSpace8(To8(TR), To8(TG), To8(TB), VT);
  end
  else
  begin
    W.ToSpace(BR, BG, BB, VB);
    W.ToSpace(TR, TG, TB, VT);
  end;
  for I := 0 to 3 do Res[I] := (VB[I] * Wb + VT[I] * Wt) / (Wb + Wt);
  if Q8 then
  begin
    W.FromSpace8(Res, R8, G8, B8);
    BR := R8 / 255;
    BG := G8 / 255;
    BB := B8 / 255;
  end
  else
    W.FromSpace(Res, BR, BG, BB);
  BA := Wb + Wt;
end;

procedure TWsBlender.Mix8(var B: TPixel; const T: TPixel; K: Double);
var
  R, G, Bl, A: Double;
begin
  if K >= 1 then
  begin
    B := T;
    Exit;
  end;
  if K <= 0 then Exit;
  (* hifx16: the same colour mixed is itself (not its round trip through
     the working space: a group's pixels then do not depend on its area) *)
  if (B.R = T.R) and (B.G = T.G) and (B.B = T.B) and (B.A = T.A) then Exit;
  R := B.R / 255;
  G := B.G / 255;
  Bl := B.B / 255;
  A := B.A / 255;
  MixF(Self, R, G, Bl, A, T.R / 255, T.G / 255, T.B / 255, T.A / 255, K, True);
  B.R := To8(R);
  B.G := To8(G);
  B.B := To8(Bl);
  B.A := To8(A);
end;

procedure TWsBlender.Mix16(var BR, BG, BB, BA: Word; TR, TG, TB, TA: Word; K: Double);
var
  R, G, B, A: Double;
begin
  if K >= 1 then
  begin
    BR := TR;
    BG := TG;
    BB := TB;
    BA := TA;
    Exit;
  end;
  if K <= 0 then Exit;
  if (BR = TR) and (BG = TG) and (BB = TB) and (BA = TA) then Exit; (* hifx16: as Mix8 *)
  R := BR / 65535;
  G := BG / 65535;
  B := BB / 65535;
  A := BA / 65535;
  MixF(Self, R, G, B, A, TR / 65535, TG / 65535, TB / 65535, TA / 65535, K, False);
  BR := To16(R);
  BG := To16(G);
  BB := To16(B);
  BA := To16(A);
end;

(* ====================================================================== *)
(* Lab                                                                     *)
(* ====================================================================== *)

procedure WsRgbToLabEnc(R, G, B: Double; out V: TWsVec);
var
  L, A, Bb: Double;
begin
  PsdRgbToLab(C01(R), C01(G), C01(B), L, A, Bb);
  V[0] := L / 100;
  V[1] := A / 256 + 0.5;
  V[2] := Bb / 256 + 0.5;
  V[3] := 0;
end;

procedure WsLabEncToRgb(const V: TWsVec; out R, G, B: Double);
begin
  PsdLabToRgb(C01(V[0]) * 100, EnsureRange((V[1] - 0.5) * 256, -128, 127),
    EnsureRange((V[2] - 0.5) * 256, -128, 127), R, G, B);
  R := C01(R);
  G := C01(G);
  B := C01(B);
end;

const
  LutN = 4096;
  LabD = 6 / 29;

function SrgbDec(V: Double): Double;
begin
  if V <= 0 then Result := 0
  else if V >= 1 then Result := 1
  else if V <= 0.04045 then Result := V / 12.92
  else Result := Power((V + 0.055) / 1.055, 2.4);
end;

function SrgbEnc(V: Double): Double;
begin
  if V <= 0 then Result := 0
  else if V >= 1 then Result := 1
  else if V <= 0.0031308 then Result := V * 12.92
  else Result := 1.055 * Power(V, 1 / 2.4) - 0.055;
end;

function LabFx(T: Double): Double;
begin
  if T > LabD * LabD * LabD then Result := Power(T, 1 / 3)
  else Result := T / (3 * LabD * LabD) + 4 / 29;
end;

function LabFInvx(T: Double): Double;
begin
  if T > LabD then Result := T * T * T
  else Result := 3 * LabD * LabD * (T - 4 / 29);
end;

constructor TLabBlender.Create;
var
  I, J: Integer;
  L, A, B, FY, Det: Double;
  M: array[0..2, 0..2] of Double;
begin
  inherited Create;
  Space := wsLab;
  SetLength(FDec, 256);
  for I := 0 to 255 do FDec[I] := SrgbDec(I / 255);
  SetLength(FEnc, LutN + 1);
  SetLength(FCbrt, LutN + 1);
  for I := 0 to LutN do
  begin
    FEnc[I] := SrgbEnc(I / LutN);
    FCbrt[I] := LabFx(I / LutN);
  end;
  (* linear sRGB -> XYZ (D50), read back from ImgPsdLayers' own
     conversion so both agree *)
  for J := 0 to 2 do
  begin
    PsdRgbToLab(Ord(J = 0), Ord(J = 1), Ord(J = 2), L, A, B);
    FY := (L + 16) / 116;
    M[0, J] := 0.9642 * LabFInvx(FY + A / 500);
    M[1, J] := LabFInvx(FY);
    M[2, J] := 0.8249 * LabFInvx(FY - B / 200);
  end;
  for I := 0 to 2 do
    for J := 0 to 2 do FToXyz[I, J] := M[I, J];
  Det := M[0, 0] * (M[1, 1] * M[2, 2] - M[1, 2] * M[2, 1]) -
    M[0, 1] * (M[1, 0] * M[2, 2] - M[1, 2] * M[2, 0]) +
    M[0, 2] * (M[1, 0] * M[2, 1] - M[1, 1] * M[2, 0]);
  FToRgb[0, 0] := (M[1, 1] * M[2, 2] - M[1, 2] * M[2, 1]) / Det;
  FToRgb[0, 1] := (M[0, 2] * M[2, 1] - M[0, 1] * M[2, 2]) / Det;
  FToRgb[0, 2] := (M[0, 1] * M[1, 2] - M[0, 2] * M[1, 1]) / Det;
  FToRgb[1, 0] := (M[1, 2] * M[2, 0] - M[1, 0] * M[2, 2]) / Det;
  FToRgb[1, 1] := (M[0, 0] * M[2, 2] - M[0, 2] * M[2, 0]) / Det;
  FToRgb[1, 2] := (M[0, 2] * M[1, 0] - M[0, 0] * M[1, 2]) / Det;
  FToRgb[2, 0] := (M[1, 0] * M[2, 1] - M[1, 1] * M[2, 0]) / Det;
  FToRgb[2, 1] := (M[0, 1] * M[2, 0] - M[0, 0] * M[2, 1]) / Det;
  FToRgb[2, 2] := (M[0, 0] * M[1, 1] - M[0, 1] * M[1, 0]) / Det;
end;

function TLabBlender.FastF(T: Double): Double;
var
  X: Double;
  I: Integer;
begin
  if (T <= LabD * LabD * LabD) or (T >= 1) then
  begin
    Result := LabFx(T);
    Exit;
  end;
  X := T * LutN;
  I := Trunc(X);
  Result := FCbrt[I] + (FCbrt[I + 1] - FCbrt[I]) * (X - I);
end;

function TLabBlender.FastEnc(V: Double): Double;
var
  X: Double;
  I: Integer;
begin
  if (V <= 0.0031308) or (V >= 1) then
  begin
    Result := SrgbEnc(V);
    Exit;
  end;
  X := V * LutN;
  I := Trunc(X);
  Result := FEnc[I] + (FEnc[I + 1] - FEnc[I]) * (X - I);
end;

procedure TLabBlender.ToSpaceQ(R, G, B: Double; out V: TWsVec);
var
  RL, GL, BL, FX, FY, FZ: Double;
begin
  RL := FDec[To8(R)];
  GL := FDec[To8(G)];
  BL := FDec[To8(B)];
  FX := FastF((FToXyz[0, 0] * RL + FToXyz[0, 1] * GL + FToXyz[0, 2] * BL) / 0.9642);
  FY := FastF(FToXyz[1, 0] * RL + FToXyz[1, 1] * GL + FToXyz[1, 2] * BL);
  FZ := FastF((FToXyz[2, 0] * RL + FToXyz[2, 1] * GL + FToXyz[2, 2] * BL) / 0.8249);
  V[0] := (116 * FY - 16) / 100;
  V[1] := 500 * (FX - FY) / 256 + 0.5;
  V[2] := 200 * (FY - FZ) / 256 + 0.5;
  V[3] := 0;
end;

procedure TLabBlender.FromSpaceQ(const V: TWsVec; out R, G, B: Double);
var
  FY, X, Y, Z: Double;
begin
  FY := (C01(V[0]) * 100 + 16) / 116;
  X := 0.9642 * LabFInvx(FY + EnsureRange((V[1] - 0.5) * 256, -128, 127) / 500);
  Y := LabFInvx(FY);
  Z := 0.8249 * LabFInvx(FY - EnsureRange((V[2] - 0.5) * 256, -128, 127) / 200);
  R := FastEnc(FToRgb[0, 0] * X + FToRgb[0, 1] * Y + FToRgb[0, 2] * Z);
  G := FastEnc(FToRgb[1, 0] * X + FToRgb[1, 1] * Y + FToRgb[1, 2] * Z);
  B := FastEnc(FToRgb[2, 0] * X + FToRgb[2, 1] * Y + FToRgb[2, 2] * Z);
end;

procedure TLabBlender.ToSpace(R, G, B: Double; out V: TWsVec);
begin
  WsRgbToLabEnc(R, G, B, V);
end;

procedure TLabBlender.FromSpace(const V: TWsVec; out R, G, B: Double);
begin
  WsLabEncToRgb(V, R, G, B);
end;

function TLabBlender.Channels: Integer;
begin
  Result := 3;
end;

procedure TLabBlender.BlendVec(const D, S: TWsVec; Mode: TBlendMode; out Res: TWsVec);
var
  I: Integer;
  CA, CB, CU, HA, HS, Cd, Cs: Double;
  ChromaMode: TBlendMode;
begin
  Res := S;
  case Mode of
    bmLuminosity:
      begin
        Res[0] := S[0];
        Res[1] := D[1];
        Res[2] := D[2];
      end;
    bmColor:
      begin
        Res[0] := D[0];
        Res[1] := S[1];
        Res[2] := S[2];
      end;
    bmHue, bmSaturation:
      begin
        CA := D[1] - 0.5;
        CB := D[2] - 0.5;
        Cd := Sqrt(CA * CA + CB * CB);
        HA := ArcTan2(CB, CA);
        CA := S[1] - 0.5;
        CB := S[2] - 0.5;
        Cs := Sqrt(CA * CA + CB * CB);
        HS := ArcTan2(CB, CA);
        Res[0] := D[0];
        if Mode = bmHue then
        begin
          CU := Cd;
          if Cs < 1e-9 then HS := HA; (* a grey source has no hue *)
        end
        else
        begin
          CU := Cs;
          HS := HA;
        end;
        Res[1] := 0.5 + CU * Cos(HS);
        Res[2] := 0.5 + CU * Sin(HS);
      end;
  else
    begin
      Res[0] := BlendSepF(Mode, D[0], S[0]);
      (* a and b: Photoshop mixes Multiply and Screen as Overlay *)
      if (Mode = bmMultiply) or (Mode = bmScreen) then ChromaMode := bmOverlay
      else ChromaMode := Mode;
      for I := 1 to 2 do Res[I] := BlendSepF(ChromaMode, D[I], S[I]);
    end;
  end;
  Res[3] := 0;
end;

(* ====================================================================== *)
(* CMYK                                                                    *)
(* ====================================================================== *)

function ProfileSig(const B: TBytes): Cardinal;
var
  I, N, Step: Integer;
  H: Cardinal;
begin
  (* FNV-1a over a sample of the bytes (every byte of a small profile) *)
  H := 2166136261;
  N := Length(B);
  Step := 1;
  if N > 65536 then Step := N div 16384;
  I := 0;
  while I < N do
  begin
    H := (H xor B[I]) * 16777619;
    Inc(I, Step);
  end;
  H := (H xor Cardinal(N)) * 16777619;
  if N > 0 then H := (H xor B[N - 1]) * 16777619;
  Result := H;
end;

constructor TCmykBlender.Create(const AIcc: TBytes; ASig: Cardinal);
var
  Use: TBytes;
begin
  inherited Create;
  Space := wsCmyk;
  Icc := Copy(AIcc, 0, Length(AIcc));
  Sig := ASig;
  if CmykProfileUsable(AIcc) then Use := AIcc else Use := CmykDefaultProfile;
  Build(Use);
end;

function TCmykBlender.Channels: Integer;
begin
  Result := 4;
end;

procedure TCmykBlender.FwdEval(const V: TWsVec; out R, G, B: Double);
const
  S3 = 3;
  S2 = 3 * FwdN;
  S1 = 3 * FwdN * FwdN;
  S0 = 3 * FwdN * FwdN * FwdN;
var
  Idx: array[0..3] of Integer;
  Fr: array[0..3] of Double;
  I, A0, A1, A2, Ofs, Base: Integer;
  W0, W1, W2, W: Double;
  Acc: array[0..2] of Double;
  P: PSingle;
begin
  for I := 0 to 3 do
  begin
    W := C01(V[I]) * (FwdN - 1);
    Idx[I] := Trunc(W);
    if Idx[I] >= FwdN - 1 then Idx[I] := FwdN - 2;
    Fr[I] := W - Idx[I];
  end;
  Base := Idx[0] * S0 + Idx[1] * S1 + Idx[2] * S2 + Idx[3] * S3;
  Acc[0] := 0;
  Acc[1] := 0;
  Acc[2] := 0;
  for A0 := 0 to 1 do
  begin
    if A0 = 1 then W0 := Fr[0] else W0 := 1 - Fr[0];
    if W0 = 0 then Continue;
    for A1 := 0 to 1 do
    begin
      if A1 = 1 then W1 := W0 * Fr[1] else W1 := W0 * (1 - Fr[1]);
      if W1 = 0 then Continue;
      for A2 := 0 to 1 do
      begin
        if A2 = 1 then W2 := W1 * Fr[2] else W2 := W1 * (1 - Fr[2]);
        if W2 = 0 then Continue;
        Ofs := Base + A0 * S0 + A1 * S1 + A2 * S2;
        (* the two K corners *)
        W := W2 * (1 - Fr[3]);
        P := @FFwd[Ofs];
        Acc[0] := Acc[0] + W * P^;
        Inc(P);
        Acc[1] := Acc[1] + W * P^;
        Inc(P);
        Acc[2] := Acc[2] + W * P^;
        W := W2 * Fr[3];
        if W <> 0 then
        begin
          Inc(P);
          Acc[0] := Acc[0] + W * P^;
          Inc(P);
          Acc[1] := Acc[1] + W * P^;
          Inc(P);
          Acc[2] := Acc[2] + W * P^;
        end;
      end;
    end;
  end;
  R := C01(Acc[0]);
  G := C01(Acc[1]);
  B := C01(Acc[2]);
end;

(* C, M, Y (stored) for target R, G, B at black K; returns the error left *)
function TCmykBlender.Solve(R, G, B, K: Double; var C, M, Y: Double; MaxIt: Integer): Double;
const
  H = 1 / 64;
var
  It, I, J: Integer;
  V, V2: TWsVec;
  F0, Fp, Fm: array[0..2] of Double;
  Jm: array[0..2, 0..2] of Double;
  E, Dx: array[0..2] of Double;
  Det, Step, Err, NewErr: Double;
  Inv: array[0..2, 0..2] of Double;
begin
  V[0] := C;
  V[1] := M;
  V[2] := Y;
  V[3] := K;
  FwdEval(V, F0[0], F0[1], F0[2]);
  Err := Abs(F0[0] - R) + Abs(F0[1] - G) + Abs(F0[2] - B);
  for It := 1 to MaxIt do
  begin
    if Err < 0.0002 then Break;
    for J := 0 to 2 do
    begin
      V2 := V;
      V2[J] := C01(V[J] + H);
      FwdEval(V2, Fp[0], Fp[1], Fp[2]);
      Step := V2[J];
      V2[J] := C01(V[J] - H);
      FwdEval(V2, Fm[0], Fm[1], Fm[2]);
      Step := Step - V2[J];
      if Step <= 0 then Step := 1e-9;
      for I := 0 to 2 do Jm[I, J] := (Fp[I] - Fm[I]) / Step;
    end;
    for I := 0 to 2 do Jm[I, I] := Jm[I, I] + 1e-6;
    Det := Jm[0, 0] * (Jm[1, 1] * Jm[2, 2] - Jm[1, 2] * Jm[2, 1]) -
      Jm[0, 1] * (Jm[1, 0] * Jm[2, 2] - Jm[1, 2] * Jm[2, 0]) +
      Jm[0, 2] * (Jm[1, 0] * Jm[2, 1] - Jm[1, 1] * Jm[2, 0]);
    if Abs(Det) < 1e-12 then Break;
    Inv[0, 0] := (Jm[1, 1] * Jm[2, 2] - Jm[1, 2] * Jm[2, 1]) / Det;
    Inv[0, 1] := (Jm[0, 2] * Jm[2, 1] - Jm[0, 1] * Jm[2, 2]) / Det;
    Inv[0, 2] := (Jm[0, 1] * Jm[1, 2] - Jm[0, 2] * Jm[1, 1]) / Det;
    Inv[1, 0] := (Jm[1, 2] * Jm[2, 0] - Jm[1, 0] * Jm[2, 2]) / Det;
    Inv[1, 1] := (Jm[0, 0] * Jm[2, 2] - Jm[0, 2] * Jm[2, 0]) / Det;
    Inv[1, 2] := (Jm[0, 2] * Jm[1, 0] - Jm[0, 0] * Jm[1, 2]) / Det;
    Inv[2, 0] := (Jm[1, 0] * Jm[2, 1] - Jm[1, 1] * Jm[2, 0]) / Det;
    Inv[2, 1] := (Jm[0, 1] * Jm[2, 0] - Jm[0, 0] * Jm[2, 1]) / Det;
    Inv[2, 2] := (Jm[0, 0] * Jm[1, 1] - Jm[0, 1] * Jm[1, 0]) / Det;
    E[0] := R - F0[0];
    E[1] := G - F0[1];
    E[2] := B - F0[2];
    for I := 0 to 2 do Dx[I] := Inv[I, 0] * E[0] + Inv[I, 1] * E[1] + Inv[I, 2] * E[2];
    (* damped: halve the step until the error drops *)
    Step := 1;
    repeat
      V2 := V;
      for I := 0 to 2 do V2[I] := C01(V[I] + Dx[I] * Step);
      FwdEval(V2, Fp[0], Fp[1], Fp[2]);
      NewErr := Abs(Fp[0] - R) + Abs(Fp[1] - G) + Abs(Fp[2] - B);
      Step := Step / 2;
    until (NewErr < Err) or (Step < 1 / 32);
    if NewErr >= Err then Break;
    V := V2;
    F0[0] := Fp[0];
    F0[1] := Fp[1];
    F0[2] := Fp[2];
    Err := NewErr;
  end;
  C := V[0];
  M := V[1];
  Y := V[2];
  Result := Err;
end;

function TCmykBlender.BuildFromB2A(const UseIcc: TBytes): Boolean;
var
  Src, Dst: TIccProfile;
  X: TIccTransform;
  Inp, Outp: TIccChanVec;
  Ri, Gi, Bi, I, Ofs: Integer;
begin
  Result := False;
  X := nil;
  Src := TIccProfile.FromBuiltin(ibSRGB);
  Dst := TIccProfile.FromBytes(UseIcc);
  try
    if (Src = nil) or (Dst = nil) or not Dst.HasLut(False, CmykIntent) then Exit;
    try
      X := TIccTransform.Create(Src, Dst, CmykIntent, CmykBPC);
    except
      X := nil;
    end;
    if (X = nil) or (X.OutputChannels <> 4) then Exit;
    for I := 0 to High(Inp) do Inp[I] := 0;
    Ofs := 0;
    for Ri := 0 to InvN - 1 do
      for Gi := 0 to InvN - 1 do
        for Bi := 0 to InvN - 1 do
        begin
          Inp[0] := Ri / (InvN - 1);
          Inp[1] := Gi / (InvN - 1);
          Inp[2] := Bi / (InvN - 1);
          X.EvalFloat(Inp, Outp);
          for I := 0 to 3 do FInv[Ofs + I] := 1 - C01(Outp[I]);
          Inc(Ofs, 4);
        end;
    Result := True;
  finally
    X.Free;
    Src.Free;
    Dst.Free;
  end;
end;

procedure InvRowJob(Ctx: Pointer; I: Integer); forward; (* hifx16 *)

procedure TCmykBlender.Build(const UseIcc: TBytes);
var
  Src, Dst: TIccProfile;
  X: TIccTransform;
  Inp, Outp: TIccChanVec;
  C, M, Y, K, I, Ofs: Integer;
begin
  SetLength(FFwd, FwdN * FwdN * FwdN * FwdN * 3);
  Src := TIccProfile.FromBytes(UseIcc);
  Dst := TIccProfile.FromBuiltin(ibSRGB);
  X := nil;
  try
    if (Src <> nil) and (Dst <> nil) then
    try
      X := TIccTransform.Create(Src, Dst, CmykIntent, CmykBPC);
    except
      X := nil;
    end;
    for I := 0 to High(Inp) do Inp[I] := 0;
    Ofs := 0;
    for C := 0 to FwdN - 1 do
      for M := 0 to FwdN - 1 do
        for Y := 0 to FwdN - 1 do
          for K := 0 to FwdN - 1 do
          begin
            (* ink = 1 - stored *)
            Inp[0] := 1 - C / (FwdN - 1);
            Inp[1] := 1 - M / (FwdN - 1);
            Inp[2] := 1 - Y / (FwdN - 1);
            Inp[3] := 1 - K / (FwdN - 1);
            if X <> nil then
            begin
              X.EvalFloat(Inp, Outp);
              FFwd[Ofs] := C01(Outp[0]);
              FFwd[Ofs + 1] := C01(Outp[1]);
              FFwd[Ofs + 2] := C01(Outp[2]);
            end
            else
            begin
              (* the plain formula *)
              FFwd[Ofs] := (C / (FwdN - 1)) * (K / (FwdN - 1));
              FFwd[Ofs + 1] := (M / (FwdN - 1)) * (K / (FwdN - 1));
              FFwd[Ofs + 2] := (Y / (FwdN - 1)) * (K / (FwdN - 1));
            end;
            Inc(Ofs, 3);
          end;
  finally
    X.Free;
    Src.Free;
    Dst.Free;
  end;
  SetLength(FInv, InvN * InvN * InvN * 4);
  (* the inverse: the profile's own separation (B2A) when it has one, as
     Photoshop separates with it *)
  if BuildFromB2A(UseIcc) then Exit;
  Refine := True;
  SetLength(FBad, InvN * InvN * InvN);
  (* hifx16: the rows along B are independent (each warm-starts from its
     own start): at once on the threads of ImgHiPar *)
  HiRunBands(InvRowJob, Self, InvN * InvN);
end;

(* ---- hifx16 ---- one row of the inverse (R, G fixed, B rising): the
   least K that reaches the colour (or comes as close as any K does),
   warm-started from the neighbour along B *)
procedure InvRowJob(Ctx: Pointer; I: Integer);
begin
  TCmykBlender(Ctx).BuildInvRow(I);
end;

procedure TCmykBlender.BuildInvRow(RG: Integer);
var
  I, Ofs: Integer;
  Ri, Gi, Bi: Integer;
  R, G, B, Cc, Mm, Yy, Kk, Err, Err0, BestErr, Lo, Hi, Mid: Double;
  SC, SM, SY: Double;
  PrevC, PrevM, PrevY: Double;
  Tol: Double;
  Errs: array[0..8] of Double;

  function TryK(KV: Double; out EC, EM, EY: Double): Double;
  var
    Rv, E2, TC, TM, TY: Double;
  begin
    EC := PrevC;
    EM := PrevM;
    EY := PrevY;
    Rv := Solve(R, G, B, KV, EC, EM, EY);
    if Rv > Tol then
    begin
      (* a cold start from the grey guess *)
      TC := R;
      TM := G;
      TY := B;
      E2 := Solve(R, G, B, KV, TC, TM, TY);
      if E2 < Rv then
      begin
        Rv := E2;
        EC := TC;
        EM := TM;
        EY := TY;
      end;
    end;
    TryK := Rv;
  end;

begin
  Tol := 0.5 / 255;
  Ri := RG div InvN;
  Gi := RG mod InvN;
  Ofs := RG * InvN * 4;
  PrevC := Ri / (InvN - 1);
  PrevM := Gi / (InvN - 1);
  PrevY := 0;
  for Bi := 0 to InvN - 1 do
  begin
    R := Ri / (InvN - 1);
    G := Gi / (InvN - 1);
    B := Bi / (InvN - 1);
    Kk := 1; (* stored: no black *)
    Err0 := TryK(1, Cc, Mm, Yy);
    if Err0 > Tol then
    begin
      (* the best any black can do *)
      BestErr := Err0;
      for I := 1 to 8 do
      begin
        Errs[I] := TryK(1 - I / 8, SC, SM, SY);
        if Errs[I] < BestErr then BestErr := Errs[I];
      end;
      (* the least black within tolerance of that *)
      Lo := 0;          (* ink amount known not enough (or 0) *)
      Hi := 1;
      for I := 1 to 8 do
      begin
        Err := Errs[I];
        if Err <= BestErr + Tol then
        begin
          Hi := I / 8;
          Break;
        end;
        Lo := I / 8;
      end;
      if Err0 <= BestErr + Tol then Hi := 0;
      if Hi > 0 then
        for I := 1 to 6 do
        begin
          Mid := (Lo + Hi) / 2;
          Err := TryK(1 - Mid, SC, SM, SY);
          if Err <= BestErr + Tol then Hi := Mid else Lo := Mid;
        end;
      Kk := 1 - Hi;
      Err0 := TryK(Kk, Cc, Mm, Yy);
    end;
    FBad[Ofs div 4] := Ord(Err0 > 1.5 / 255);
    FInv[Ofs] := Cc;
    FInv[Ofs + 1] := Mm;
    FInv[Ofs + 2] := Yy;
    FInv[Ofs + 3] := Kk;
    Inc(Ofs, 4);
    PrevC := Cc;
    PrevM := Mm;
    PrevY := Yy;
  end;
end;
(* ---- end hifx16 ---- *)

procedure TCmykBlender.ToSpace(R, G, B: Double; out V: TWsVec);
var
  Idx: array[0..2] of Integer;
  Fr: array[0..2] of Double;
  T, W: Double;
  I, Corner, Ofs, Bit, Ch, NBad: Integer;
  Strides: array[0..2] of Integer;
  In3: array[0..2] of Double;
begin
  In3[0] := R;
  In3[1] := G;
  In3[2] := B;
  for I := 0 to 2 do
  begin
    T := C01(In3[I]) * (InvN - 1);
    Idx[I] := Trunc(T);
    if Idx[I] >= InvN - 1 then Idx[I] := InvN - 2;
    Fr[I] := T - Idx[I];
  end;
  Strides[2] := 4;
  Strides[1] := 4 * InvN;
  Strides[0] := 4 * InvN * InvN;
  for Ch := 0 to 3 do V[Ch] := 0;
  NBad := 0;
  for Corner := 0 to 7 do
  begin
    W := 1;
    Ofs := 0;
    for I := 0 to 2 do
    begin
      Bit := (Corner shr I) and 1;
      if Bit = 1 then W := W * Fr[I] else W := W * (1 - Fr[I]);
      Ofs := Ofs + (Idx[I] + Bit) * Strides[I];
    end;
    if Refine then Inc(NBad, FBad[Ofs div 4]);
    if W <> 0 then
      for Ch := 0 to 3 do V[Ch] := V[Ch] + W * FInv[Ofs + Ch];
  end;
  (* only cells where the gamut's edge passes: in reach at some corners,
     out of it at others *)
  if Refine and (NBad > 0) and (NBad < 8) then
  begin
    (* more than a level off: a few Newton steps at the table's black *)
    FwdEval(V, In3[0], In3[1], In3[2]);
    if Abs(In3[0] - R) + Abs(In3[1] - G) + Abs(In3[2] - B) > 1.5 / 255 then
    begin
      In3[0] := V[0];
      In3[1] := V[1];
      In3[2] := V[2];
      Solve(R, G, B, V[3], In3[0], In3[1], In3[2], 4);
      V[0] := In3[0];
      V[1] := In3[1];
      V[2] := In3[2];
    end;
  end;
end;

procedure TCmykBlender.FromSpace(const V: TWsVec; out R, G, B: Double);
begin
  FwdEval(V, R, G, B);
end;

function CmykLum(const V: TWsVec): Double;
begin
  Result := (0.3 * V[0] + 0.59 * V[1] + 0.11 * V[2]) * V[3];
end;

procedure TCmykBlender.BlendVec(const D, S: TWsVec; Mode: TBlendMode; out Res: TWsVec);
var
  I: Integer;
  Cb, Cs, Cr: TBlendRGB;
begin
  Res := S;
  case Mode of
    bmHue, bmSaturation, bmColor, bmLuminosity:
      begin
        Cb.R := D[0];
        Cb.G := D[1];
        Cb.B := D[2];
        Cs.R := S[0];
        Cs.G := S[1];
        Cs.B := S[2];
        BlendRGBF(Mode, Cb, Cs, Cr);
        Res[0] := Cr.R;
        Res[1] := Cr.G;
        Res[2] := Cr.B;
        if Mode = bmLuminosity then Res[3] := S[3] else Res[3] := D[3];
      end;
    bmDarkerColor:
      if CmykLum(S) < CmykLum(D) then Res := S else Res := D;
    bmLighterColor:
      if CmykLum(S) > CmykLum(D) then Res := S else Res := D;
  else
    for I := 0 to 3 do Res[I] := BlendSepF(Mode, D[I], S[I]);
  end;
end;

(* ====================================================================== *)
(* lookup                                                                  *)
(* ====================================================================== *)

function CmykBlenderOf(const Icc: TBytes): TCmykBlender;
var
  S: Cardinal;
  I: Integer;
  B: TCmykBlender;
begin
  GLock.BeginWrite;
  try
    if (GLastBlender <> nil) and (GLastLen = Length(Icc)) and (GLastPtr = Pointer(Icc)) then
    begin
      Result := GLastBlender;
      Exit;
    end;
    S := ProfileSig(Icc);
    Result := nil;
    for I := 0 to GCmyk.Count - 1 do
    begin
      B := TCmykBlender(GCmyk[I]);
      if (B.Sig = S) and (Length(B.Icc) = Length(Icc)) then
      begin
        Result := B;
        Break;
      end;
    end;
    if Result = nil then
    begin
      Result := TCmykBlender.Create(Icc, S);
      GCmyk.Add(Result);
    end;
    GLastBlender := Result;
    GLastPtr := Pointer(Icc);
    GLastLen := Length(Icc);
  finally
    GLock.EndWrite;
  end;
end;

function LabBlender: TLabBlender;
begin
  GLock.BeginWrite;
  try
    if GLab = nil then GLab := TLabBlender.Create;
    Result := GLab;
  finally
    GLock.EndWrite;
  end;
end;

function WsBlenderOf(WS: TWorkSpace; const Icc: TBytes): TWsBlender;
begin
  case WS of
    wsLab: Result := LabBlender;
    wsCmyk: Result := CmykBlenderOf(Icc);
    wsLinear: Result := Lin32Blender; (* compose32 *)
  else
    Result := nil;
  end;
end;

(* ---- cmyk14 ---- *)
function WsCmykProfile(Ws: TWsBlender): TBytes;
begin
  Result := nil;
  if not (Ws is TCmykBlender) then Exit;
  if CmykProfileUsable(TCmykBlender(Ws).Icc) then Result := TCmykBlender(Ws).Icc
  else Result := CmykDefaultProfile;
end;
(* ---- end cmyk14 ---- *)

function WsBlenderFor(Doc: TImgDocument; Mode: TBlendMode): TWsBlender;
var
  WS: TWorkSpace;
begin
  Result := nil;
  WS := DocWorkSpace(Doc);
  if WS = wsRGB then Exit;
  if Mode = bmDissolve then Exit; (* all or nothing: no mixing *)
  if not WsModeAvailable(WS, Mode) then Exit;
  if (WS = wsLab) and ((Mode = bmNormal) or (Mode = bmPassThrough)) then Exit;
  if WS = wsLinear then Result := Lin32BlenderFor(Doc) else (* compose2: HDR scale *)
  Result := WsBlenderOf(WS, Doc.CmykBlendIcc);
end;

function WsMixerFor(Doc: TImgDocument): TWsBlender;
var
  WS: TWorkSpace;
begin
  WS := DocWorkSpace(Doc);
  if WS = wsRGB then Result := nil
  else Result := WsBlenderOf(WS, Doc.CmykBlendIcc);
end;

procedure WsCmykToRgb(const Icc: TBytes; const V: TWsVec; out R, G, B: Double);
begin
  CmykBlenderOf(Icc).FromSpace(V, R, G, B);
end;

procedure WsRgbToCmyk(const Icc: TBytes; R, G, B: Double; out V: TWsVec);
begin
  CmykBlenderOf(Icc).ToSpace(R, G, B, V);
end;

procedure FreeAll;
var
  I: Integer;
begin
  FreeAndNil(GLab);
  if GCmyk <> nil then
    for I := 0 to GCmyk.Count - 1 do TObject(GCmyk[I]).Free;
  FreeAndNil(GCmyk);
end;

initialization
  GLock := TMultiReadExclusiveWriteSynchronizer.Create;
  GCmyk := TList.Create;

finalization
  FreeAll;
  FreeAndNil(GLock);

end.
