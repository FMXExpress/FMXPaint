unit ImgHiPaint;

(*
  FMXPaint - painting in 16 bits per channel.

  In a 16-bit document (Doc.BitDepth = 16) the painting tools of ImgPaint
  write 16-bit values into Obj.Hi and round only the pixels they touched
  into the 8-bit proxy (Obj.Raster), so the display stays fast and the
  idle Doc.SyncHi finds nothing to rebuild (no precision warning).

  How it plugs in: ImgPaint has a small target interface (TPaintTarget,
  PaintTargetFactory) and three hooks for its stand-alone fills; this unit
  installs them in its initialization. Programs that do not use this unit
  paint exactly as before (16-bit documents then go through SyncHi).

  - TBrushEngine strokes: paint, airbrush, eraser, clone, smudge, blur and
    sharpen brushes, lighten / darken (dodge / burn), tint and colour
    replace. The engine keeps doing the dab placement, spacing and clipping;
    TPaintTarget16 computes the dab coverage as a float (shape, hardness,
    selection) and does the opacity, flow and build-up maths in 16 bits,
    so soft edges and low-opacity build-up do not band.
  - Lines, rectangles, ellipses, polygons: the antialiased 8-bit coverage
    of ImgPaint is composited in 16 bits.
  - Flood fill: the region is found on the proxy (tolerance in 8-bit
    levels, as before), the fill is composited in 16 bits.
  - Gradients: the ramp is computed at 16 bits (no dither needed).
  - Brush and fill colours stay 8-bit TPixels, widened exactly (v * 257).

  Before the first write, the object's Hi is brought in step with its
  proxy (a missing Hi is created exactly; samples an 8-bit operation
  changed are rebuilt and counted in Doc.HiPrecisionLost, as SyncHi does).

  Extending (e.g. a healing brush): add the tool to Supports16 and a branch
  to TPaintTarget16.ApplyPixel16, using OrigAt / EnsureTile for the
  stroke-start snapshot and the protected TPaintTarget accessors for the
  frozen stroke state. Tools that are not supported get no target and use
  the engine's 8-bit code; SyncHi then rebuilds and warns as before.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgPaint, ImgHiBit, ImgHiHeal;

type
  TWordDynArray = THiWordArray;
  TPixel16Tiles = array of TPixel16DynArray;
  TWordTiles = array of TWordDynArray;

  { TPaintTarget16 - TBrushEngine dabs into a TRaster16 }

  TPaintTarget16 = class(TPaintTarget)
  private
    FHi: TRaster16;
    FRas: TRaster;
    FHiP: PPixel16Array;
    FRasP: PPixelArray;
    FW, FH, FOX, FOY: Integer;
    FTool: TToolKind;
    FS: TBrushSettings;
    FColor16, FErase16: TPixel16;
    FO16: Integer;                 (* opacity, 0..65535 *)
    FR, FT, FHard: Single;
    FHasSel: Boolean;
    FMask: TMask;
    FIsBackground: Boolean;
    FCloneDX, FCloneDY: Integer;
    FTintRead: Boolean;
    FTintH, FTintS: Single;
    FReplaceSet: Boolean;
    FReplaceTarget: TPixel16;
    FReplaceTol: Integer;          (* 0..65535 *)
    (* stroke-start snapshot and per-stroke coverage, in 64 x 64 tiles
       allocated on first touch *)
    FNTX, FNTY: Integer;
    FTileOrig: TPixel16Tiles;
    FTileCov: TWordTiles;
    (* smudge carry buffer *)
    FSmudge: TPixel16DynArray;
    FSmValid: TByteDynArray;
    FSmW, FSmX0, FSmY0: Integer;
    (* blur / sharpen scratch *)
    FTmp: TPixel16DynArray;
    FTmpX0, FTmpY0, FTmpW, FTmpH: Integer;
    procedure PrepareTemp(X0, Y0, X1, Y1: Integer);
  protected
    function CoverageF(DX, DY: Single): Single;
    procedure EnsureTile(T: Integer);
    function OrigAt(X, Y: Integer): TPixel16;
    procedure ApplyPixel16(Idx, X, Y: Integer; Cf: Single); virtual;
  public
    constructor Create(AEngine: TBrushEngine); override;
    procedure Dab(RX, RY: Single; X0, Y0, X1, Y1: Integer); override;
    procedure StrokeFinished; override;
    property Hi: TRaster16 read FHi;
  end;

var
  (* False: no 16-bit painting (everything goes through the 8-bit code and
     SyncHi, as without this unit); for comparisons and tests *)
  HiPaintEnabled: Boolean = True;

(* True when TBrushEngine tool K paints in 16 bits in a 16-bit document *)
function HiPaintSupportsTool(K: TToolKind): Boolean;
(* The TRaster16 a 16-bit edit of Obj should write, made to match the proxy
   first; nil for an 8-bit document (or while a dialog previews, HiSyncHold) *)
function HiPaintTargetRaster(Doc: TImgDocument; Obj: TImgObject): TRaster16;
(* writes the 8-bit rounding of Hi into the proxy inside R (raster coords) *)
procedure HiPaintUpdateProxy(Obj: TImgObject; const R: TIntRect);

(* 16-bit pixel helpers (alpha-correct mixes, as ImgPaint's 8-bit ones) *)
function MixPixelPremul16(const A, B: TPixel16; T: Integer): TPixel16;
function LerpPixel16(const A, B: TPixel16; T: Integer): TPixel16;
function PixelDistance16(const A, B: TPixel16): Integer;

implementation

const
  TileShift = 6;
  TileSize = 1 shl TileShift;
  TileMask = TileSize - 1;

type
  TByteArr = array[0..MaxInt - 1] of Byte;
  PByteArr = ^TByteArr;

var
  GTo8: array[0..65535] of Byte;   (* ImgHiBit.To8 as a table *)

function To8Px(const P: TPixel16): TPixel; inline;
begin
  Result.B := GTo8[P.B];
  Result.G := GTo8[P.G];
  Result.R := GTo8[P.R];
  Result.A := GTo8[P.A];
end;

procedure InitTables;
var
  I: Integer;
begin
  for I := 0 to 65535 do GTo8[I] := To8(I);
end;

(* ---------- helpers ---------- *)

function ClampI16(V: Int64): Integer; inline;
begin
  if V < 0 then Result := 0
  else if V > 65535 then Result := 65535
  else Result := V;
end;

function DivRound(N, D: Int64): Int64; inline;
begin
  if N >= 0 then Result := (N + D div 2) div D
  else Result := -((-N + D div 2) div D);
end;

function MixPixelPremul16(const A, B: TPixel16; T: Integer): TPixel16;
var
  WA, WB, Den: Int64;
begin
  if T <= 0 then Exit(A);
  if T >= 65535 then Exit(B);
  WA := Int64(A.A) * (65535 - T);
  WB := Int64(B.A) * T;
  Den := WA + WB;
  if Den = 0 then
  begin
    Result := LerpPixel16(A, B, T);
    Result.A := 0;
    Exit;
  end;
  Result.R := (A.R * WA + B.R * WB + Den div 2) div Den;
  Result.G := (A.G * WA + B.G * WB + Den div 2) div Den;
  Result.B := (A.B * WA + B.B * WB + Den div 2) div Den;
  Result.A := (Den + 32767) div 65535;
end;

function LerpPixel16(const A, B: TPixel16; T: Integer): TPixel16;
begin
  Result.R := A.R + DivRound((Int64(B.R) - A.R) * T, 65535);
  Result.G := A.G + DivRound((Int64(B.G) - A.G) * T, 65535);
  Result.B := A.B + DivRound((Int64(B.B) - A.B) * T, 65535);
  Result.A := A.A + DivRound((Int64(B.A) - A.A) * T, 65535);
end;

function PixelDistance16(const A, B: TPixel16): Integer;
var
  D, MA: Int64;
begin
  Result := Abs(Integer(A.A) - B.A);
  MA := Min(A.A, B.A);
  if MA = 0 then Exit;
  D := Max(Abs(Integer(A.R) - B.R), Max(Abs(Integer(A.G) - B.G), Abs(Integer(A.B) - B.B)));
  D := (D * MA + 32767) div 65535;
  if D > Result then Result := D;
end;

(* round(X / 65535) for 0 <= X <= 65535 * 65535, in 32-bit arithmetic *)
function Div65535(X: Cardinal): Cardinal; inline;
begin
  X := X + 32768;
  Result := (X + (X shr 16)) shr 16;
end;

function MixChan16(D, S: Cardinal; K: Cardinal): Word; inline;
begin
  if S >= D then Result := D + Div65535((S - D) * K)
  else Result := D - Div65535((D - S) * K);
end;

(* BlendPixel16(Dst, Src, bmNormal, K) for an opaque Src over an opaque Dst
   (the same result, without 64-bit division) *)
procedure BlendOpaque16(var Dst: TPixel16; const Src: TPixel16; K: Cardinal);
begin
  if (Dst.A = 65535) and (Src.A = 65535) then
  begin
    Dst.R := MixChan16(Dst.R, Src.R, K);
    Dst.G := MixChan16(Dst.G, Src.G, K);
    Dst.B := MixChan16(Dst.B, Src.B, K);
  end
  else
    BlendPixel16(Dst, Src, bmNormal, K);
end;

function Lum16(const P: TPixel16): Integer; inline;
begin
  Result := (Integer(P.R) * 77 + Integer(P.G) * 150 + Integer(P.B) * 29) shr 8;
end;

function HueToRGBF(P, Q, T: Single): Single;
begin
  if T < 0 then T := T + 1;
  if T > 1 then T := T - 1;
  if T < 1 / 6 then Exit(P + (Q - P) * 6 * T);
  if T < 1 / 2 then Exit(Q);
  if T < 2 / 3 then Exit(P + (Q - P) * (2 / 3 - T) * 6);
  Result := P;
end;

(* ImgCore.HSLToRGB with 16-bit output *)
procedure HSLToRGB16(H, S, L: Single; out R, G, B: Word);
var
  P, Q, HN: Single;
begin
  if S <= 0 then
  begin
    R := ClampF65535(L * 65535); G := R; B := R;
    Exit;
  end;
  HN := H / 360;
  HN := HN - Floor(HN);
  if L < 0.5 then Q := L * (1 + S) else Q := L + S - L * S;
  P := 2 * L - Q;
  R := ClampF65535(HueToRGBF(P, Q, HN + 1 / 3) * 65535);
  G := ClampF65535(HueToRGBF(P, Q, HN) * 65535);
  B := ClampF65535(HueToRGBF(P, Q, HN - 1 / 3) * 65535);
end;

function HiPaintSupportsTool(K: TToolKind): Boolean;
begin
  Result := K in [tkPaint, tkAirbrush, tkEraser, tkClone, tkSmudge, tkBlurBrush, tkSharpenBrush,
    tkLighten, tkDarken, tkTint, tkColorReplace, tkHeal, tkSpotHeal];
end;

function HiPaintTargetRaster(Doc: TImgDocument; Obj: TImgObject): TRaster16;
begin
  Result := nil;
  if not HiPaintEnabled or (Doc = nil) or (Obj = nil) or not Doc.IsHiBit then Exit;
  if HiRasterClass <> TRaster16 then Exit;
  if HiSyncHold > 0 then Exit;
  if Obj.Hi = nil then
  begin
    Obj.Hi := TRaster16.Create(Obj.Raster.Width, Obj.Raster.Height);
    Obj.Hi.FromRaster(Obj.Raster);
  end
  else
    Inc(Doc.HiPrecisionLost, Obj.Hi.SyncFrom(Obj.Raster));
  if not (Obj.Hi is TRaster16) then Exit;
  Result := TRaster16(Obj.Hi);
  if (Result.Width <> Obj.Raster.Width) or (Result.Height <> Obj.Raster.Height) then Result := nil;
end;

procedure HiPaintUpdateProxy(Obj: TImgObject; const R: TIntRect);
var
  Hi: TRaster16;
  X, Y: Integer;
  S: PPixel16Array;
  D: PPixelArray;
  Q: TIntRect;
begin
  if (Obj = nil) or not (Obj.Hi is TRaster16) then Exit;
  Hi := TRaster16(Obj.Hi);
  Q := IntersectIntRect(R, Obj.Raster.BoundsRect);
  if RectIsEmpty(Q) then Exit;
  for Y := Q.Top to Q.Bottom - 1 do
  begin
    S := Hi.Scanline(Y);
    D := Obj.Raster.Scanline(Y);
    for X := Q.Left to Q.Right - 1 do D^[X] := Px16To8(S^[X]);
  end;
end;

(* ---------- TPaintTarget16 ---------- *)

constructor TPaintTarget16.Create(AEngine: TBrushEngine);
var
  L: Integer;
begin
  inherited Create(AEngine);
  FHi := TRaster16(Obj.Hi);
  FRas := Obj.Raster;
  FW := FRas.Width; FH := FRas.Height;
  FHiP := FHi.Scanline(0);
  FRasP := FRas.Scanline(0);
  FOX := Obj.Left; FOY := Obj.Top;
  FTool := Tool;
  FS := Settings;
  FColor16 := Px8To16(FS.Color);
  FErase16 := Px8To16(EraseColor);
  FO16 := FS.Opacity * 257;
  FR := Radius;
  FT := SlashHalfWidth;
  FHard := Hardness;
  FHasSel := HasSel;
  FMask := SelMask;
  FIsBackground := IsBackground;
  CloneOffset(FCloneDX, FCloneDY);
  FReplaceTol := ReplaceTolerance * 257;
  if FTool in [tkPaint, tkEraser, tkAirbrush, tkClone, tkColorReplace, tkHeal, tkSpotHeal] then
  begin
    FNTX := (FW + TileMask) shr TileShift;
    FNTY := (FH + TileMask) shr TileShift;
    SetLength(FTileOrig, FNTX * FNTY);
    SetLength(FTileCov, FNTX * FNTY);
  end;
  if FTool = tkSmudge then
  begin
    FSmW := Ceil(FS.Size) + 5;
    L := FSmW * FSmW;
    SetLength(FSmudge, L);
    SetLength(FSmValid, L);
  end;
end;

procedure TPaintTarget16.EnsureTile(T: Integer);
var
  TX, TY, X0, Y0, W, H, Y: Integer;
begin
  if FTileOrig[T] <> nil then Exit;
  TY := T div FNTX; TX := T - TY * FNTX;
  X0 := TX shl TileShift; Y0 := TY shl TileShift;
  W := Min(TileSize, FW - X0); H := Min(TileSize, FH - Y0);
  SetLength(FTileOrig[T], TileSize * TileSize);
  SetLength(FTileCov[T], TileSize * TileSize);
  for Y := 0 to H - 1 do
    Move(FHiP^[(Y0 + Y) * FW + X0], FTileOrig[T][Y shl TileShift], W * SizeOf(TPixel16));
end;

function TPaintTarget16.OrigAt(X, Y: Integer): TPixel16;
var
  T: Integer;
begin
  T := (Y shr TileShift) * FNTX + (X shr TileShift);
  if FTileOrig[T] <> nil then
    Result := FTileOrig[T][((Y and TileMask) shl TileShift) + (X and TileMask)]
  else
    Result := FHiP^[Y * FW + X];
end;

(* TBrushEngine.DabCoverage as a fraction, without the rounding to 1/255 *)
function TPaintTarget16.CoverageF(DX, DY: Single): Single;
var
  D, U, V, AU, AV, E1, E2, Edge, DN, F, T: Single;
begin
  case FS.Shape of
    bsRound:
      begin
        D := Sqrt(DX * DX + DY * DY);
        Edge := FR - D + 0.5;
        if Edge <= 0 then Exit(0);
        if Edge > 1 then Edge := 1;
        DN := D / FR;
      end;
    bsSquare:
      begin
        AU := Abs(DX); AV := Abs(DY);
        E1 := FR - AU + 0.5; E2 := FR - AV + 0.5;
        if (E1 <= 0) or (E2 <= 0) then Exit(0);
        if E1 > 1 then E1 := 1;
        if E2 > 1 then E2 := 1;
        Edge := E1 * E2;
        DN := Max(AU, AV) / FR;
      end;
  else
    begin
      case FS.Shape of
        bsHorzSlash: begin U := DX; V := DY; end;
        bsVertSlash: begin U := DY; V := DX; end;
      else
        begin
          U := (DX - DY) * 0.70710678;
          V := (DX + DY) * 0.70710678;
        end;
      end;
      AU := Abs(U); AV := Abs(V);
      E1 := FR - AU + 0.5; E2 := FT - AV + 0.5;
      if (E1 <= 0) or (E2 <= 0) then Exit(0);
      if E1 > 1 then E1 := 1;
      if E2 > 1 then E2 := 1;
      Edge := E1 * E2;
      DN := Max(AU / FR, AV / FT);
    end;
  end;
  if (FHard >= 0.999) or (DN <= FHard) then F := 1
  else if DN >= 1 then F := 0
  else
  begin
    T := (DN - FHard) / (1 - FHard);
    F := 1 - T * T * (3 - 2 * T);
  end;
  Result := Edge * F;
end;

procedure TPaintTarget16.PrepareTemp(X0, Y0, X1, Y1: Integer);
var
  Y: Integer;
begin
  FTmpX0 := Max(0, X0 - 1);
  FTmpY0 := Max(0, Y0 - 1);
  FTmpW := Min(FW - 1, X1 + 1) - FTmpX0 + 1;
  FTmpH := Min(FH - 1, Y1 + 1) - FTmpY0 + 1;
  if Length(FTmp) < FTmpW * FTmpH then SetLength(FTmp, FTmpW * FTmpH);
  for Y := 0 to FTmpH - 1 do
    Move(FHiP^[(FTmpY0 + Y) * FW + FTmpX0], FTmp[Y * FTmpW], FTmpW * SizeOf(TPixel16));
end;

procedure TPaintTarget16.ApplyPixel16(Idx, X, Y: Integer; Cf: Single);
var
  P, Q: TPixel16;
  T, LI, NC, S, TX, TY, SI, I, J, N, Dist, Wt, Delta, Mx, Mn: Integer;
  SA, SR, SG, SB: Int64;
  Amt, A, L: Single;
  R, G, B: Word;
begin
  case FTool of
    tkPaint, tkEraser, tkAirbrush, tkClone, tkColorReplace, tkHeal, tkSpotHeal:
      begin
        T := (Y shr TileShift) * FNTX + (X shr TileShift);
        EnsureTile(T);
        LI := ((Y and TileMask) shl TileShift) + (X and TileMask);
        if FTool = tkAirbrush then
        begin
          Amt := Cf * FS.Flow * (1 / 255);
          NC := FTileCov[T][LI];
          if NC >= FO16 then Exit;
          S := NC + Round((FO16 - NC) * Amt);
          if (S = NC) and (Amt > 0) then S := NC + 1;
          if S > FO16 then S := FO16;
          NC := S;
        end
        else
        begin
          NC := Round(Cf * FO16);
          if NC <= FTileCov[T][LI] then Exit;
        end;
        FTileCov[T][LI] := NC;
        P := FTileOrig[T][LI];
        case FTool of
          tkPaint, tkAirbrush:
            BlendOpaque16(P, FColor16, NC);
          tkEraser:
            if FIsBackground then
              BlendOpaque16(P, FErase16, NC)
            else
              P.A := (Int64(P.A) * (65535 - NC) + 32767) div 65535;
          tkClone, tkHeal:
            begin
              TX := X + FCloneDX; TY := Y + FCloneDY;
              if (TX < 0) or (TY < 0) or (TX >= FW) or (TY >= FH) then
              begin
                FTileCov[T][LI] := 0;
                Exit;
              end;
              P := MixPixelPremul16(P, OrigAt(TX, TY), NC);
            end;
          tkSpotHeal:   (* grey tint while dragging; healed at StrokeFinished *)
            P := MixPixelPremul16(P, MakePixel16(96 * 257, 96 * 257, 96 * 257), NC div 2);
          tkColorReplace:
            begin
              Dist := PixelDistance16(P, FReplaceTarget);
              if Dist > FReplaceTol then Exit;
              if Dist * 2 <= FReplaceTol then Wt := NC
              else Wt := (Int64(NC) * (FReplaceTol - Dist) * 2 + FReplaceTol div 2) div Max(1, FReplaceTol);
              Delta := Lum16(P) - Lum16(FReplaceTarget);
              Q.R := ClampI16(Integer(FColor16.R) + Delta);
              Q.G := ClampI16(Integer(FColor16.G) + Delta);
              Q.B := ClampI16(Integer(FColor16.B) + Delta);
              Q.A := P.A;
              P := LerpPixel16(P, Q, Min(65535, Wt));
            end;
        end;
        FHiP^[Idx] := P;
      end;
    tkSmudge:
      begin
        TX := X - FSmX0; TY := Y - FSmY0;
        if (TX < 0) or (TY < 0) or (TX >= FSmW) or (TY >= FSmW) then Exit;
        SI := TY * FSmW + TX;
        P := FHiP^[Idx];
        if FSmValid[SI] = 0 then
        begin
          FSmudge[SI] := P;
          FSmValid[SI] := 1;
          Exit;
        end;
        Q := MixPixelPremul16(P, FSmudge[SI], FS.Flow * 257);
        S := Round(Cf * FO16);
        FHiP^[Idx] := MixPixelPremul16(P, Q, S);
        FSmudge[SI] := Q;
      end;
    tkBlurBrush, tkSharpenBrush:
      begin
        SA := 0; SR := 0; SG := 0; SB := 0; N := 0;
        for J := Y - 1 to Y + 1 do
        begin
          if (J < FTmpY0) or (J >= FTmpY0 + FTmpH) then Continue;
          for I := X - 1 to X + 1 do
          begin
            if (I < FTmpX0) or (I >= FTmpX0 + FTmpW) then Continue;
            Q := FTmp[(J - FTmpY0) * FTmpW + (I - FTmpX0)];
            Inc(SA, Q.A);
            Inc(SR, Int64(Q.R) * Q.A); Inc(SG, Int64(Q.G) * Q.A); Inc(SB, Int64(Q.B) * Q.A);
            Inc(N);
          end;
        end;
        P := FTmp[(Y - FTmpY0) * FTmpW + (X - FTmpX0)];
        if N = 0 then Exit;
        if SA > 0 then
        begin
          Q.R := (SR + SA div 2) div SA;
          Q.G := (SG + SA div 2) div SA;
          Q.B := (SB + SA div 2) div SA;
        end
        else
        begin
          Q.R := P.R; Q.G := P.G; Q.B := P.B;
        end;
        Q.A := (SA + N div 2) div N;
        S := Round(Cf * FS.Flow * (1 / 255) * FO16);
        if FTool = tkBlurBrush then
          FHiP^[Idx] := MixPixelPremul16(P, Q, S)
        else
        begin
          Q.R := ClampI16(2 * Integer(P.R) - Q.R);
          Q.G := ClampI16(2 * Integer(P.G) - Q.G);
          Q.B := ClampI16(2 * Integer(P.B) - Q.B);
          Q.A := P.A;
          FHiP^[Idx] := LerpPixel16(P, Q, S div 2);
        end;
      end;
    tkLighten, tkDarken, tkTint:
      begin
        (* the 8-bit step is max(1, round(S / 4)) / 255 for strength S (0..255);
           here the same curve without the quantisation, fading the 1/255
           minimum out over the faintest edge so the dab has no hard rim *)
        A := Cf * FS.Flow * FS.Opacity * (1 / 255);    (* S on the 0..255 scale *)
        A := Max(A * 0.25, Min(1, Cf * 255)) * (1 / 255);
        P := FHiP^[Idx];
        case FTool of
          tkLighten:
            begin
              P.R := P.R + Round((65535 - P.R) * A);
              P.G := P.G + Round((65535 - P.G) * A);
              P.B := P.B + Round((65535 - P.B) * A);
            end;
          tkDarken:
            begin
              P.R := P.R - Round(P.R * A);
              P.G := P.G - Round(P.G * A);
              P.B := P.B - Round(P.B * A);
            end;
        else
          begin
            if not FTintRead then
            begin
              TintHS(FTintH, FTintS);
              FTintRead := True;
            end;
            Mx := Max(P.R, Max(P.G, P.B));
            Mn := Min(P.R, Min(P.G, P.B));
            L := (Mx + Mn) * (0.5 / 65535);
            HSLToRGB16(FTintH, FTintS, L, R, G, B);
            Q.R := R; Q.G := G; Q.B := B; Q.A := P.A;
            P := LerpPixel16(P, Q, Round(A * 65535));
          end;
        end;
        FHiP^[Idx] := P;
      end;
  end;
end;

procedure TPaintTarget16.Dab(RX, RY: Single; X0, Y0, X1, Y1: Integer);
var
  X, Y, M, Half, I: Integer;
  Cf: Single;
  MRow: PByteArr;
begin
  if FTool = tkSmudge then
  begin
    Half := FSmW div 2;
    FSmX0 := Round(RX) - Half;
    FSmY0 := Round(RY) - Half;
  end;
  if (X0 > X1) or (Y0 > Y1) then Exit;
  if (FTool = tkColorReplace) and not FReplaceSet then
  begin
    X := Round(RX); Y := Round(RY);
    if (X < 0) or (Y < 0) or (X >= FW) or (Y >= FH) then Exit;
    FReplaceTarget := OrigAt(X, Y);
    FReplaceSet := True;
  end;
  AddDirtyRaster(X0, Y0, X1, Y1);
  if FTool in [tkBlurBrush, tkSharpenBrush] then PrepareTemp(X0, Y0, X1, Y1);
  MRow := nil;
  for Y := Y0 to Y1 do
  begin
    if FHasSel then MRow := PByteArr(FMask.RowPtr(Y + FOY));
    for X := X0 to X1 do
    begin
      Cf := CoverageF(X - RX, Y - RY);
      if Cf <= 0 then Continue;
      if FHasSel then
      begin
        M := MRow^[X + FOX];
        if M = 0 then Continue;
        Cf := Cf * M * (1 / 255);
      end;
      I := Y * FW + X;
      ApplyPixel16(I, X, Y, Cf);
      FRasP^[I] := To8Px(FHiP^[I]); (* the proxy of the touched pixel *)
    end;
  end;
end;

(* healing brushes: the stroke is solved as a whole (ImgHiHeal) over a crop
   holding the coverage and everything the solver may sample *)
procedure TPaintTarget16.StrokeFinished;
var
  T, TX, TY, X, Y, LI, CW, CH, M: Integer;
  B, C, R: TIntRect;
  Orig: TPixel16DynArray;
  Cov: TWordDynArray;
begin
  if not (FTool in [tkHeal, tkSpotHeal]) then Exit;
  (* bounds of the coverage *)
  B := IntRect(FW, FH, -1, -1);
  for T := 0 to High(FTileCov) do
  begin
    if FTileCov[T] = nil then Continue;
    TY := T div FNTX; TX := T - TY * FNTX;
    for Y := 0 to TileSize - 1 do
      for X := 0 to TileSize - 1 do
        if FTileCov[T][(Y shl TileShift) + X] <> 0 then
        begin
          B.Left := Min(B.Left, (TX shl TileShift) + X);
          B.Top := Min(B.Top, (TY shl TileShift) + Y);
          B.Right := Max(B.Right, (TX shl TileShift) + X + 1);
          B.Bottom := Max(B.Bottom, (TY shl TileShift) + Y + 1);
        end;
  end;
  if B.Right < 0 then Exit;
  if FTool = tkHeal then
  begin
    C := UnionIntRect(B, IntRect(B.Left + FCloneDX, B.Top + FCloneDY, B.Right + FCloneDX, B.Bottom + FCloneDY));
    C := IntRect(C.Left - 1, C.Top - 1, C.Right + 1, C.Bottom + 1);
  end
  else
  begin
    M := 4 * Max(10, Round(FS.Size)) + 2 * 3 + 8;   (* PatchMatch rings / tile offsets *)
    C := IntRect(B.Left - M, B.Top - M, B.Right + M, B.Bottom + M);
  end;
  C := IntersectIntRect(C, IntRect(0, 0, FW, FH));
  CW := RectWidth(C); CH := RectHeight(C);
  SetLength(Orig, CW * CH);
  SetLength(Cov, CW * CH);
  for Y := 0 to CH - 1 do
    for X := 0 to CW - 1 do
    begin
      Orig[Y * CW + X] := OrigAt(X + C.Left, Y + C.Top);
      T := ((Y + C.Top) shr TileShift) * FNTX + ((X + C.Left) shr TileShift);
      if FTileCov[T] <> nil then
      begin
        LI := (((Y + C.Top) and TileMask) shl TileShift) + ((X + C.Left) and TileMask);
        (* coverage under half an 8-bit level is not part of the healed
           area (as in 8 bits, so the area to solve has the same shape) *)
        if FTileCov[T][LI] >= 129 then Cov[Y * CW + X] := FTileCov[T][LI];
      end;
    end;
  if FTool = tkHeal then
    R := HiHealCrop(FHi, C.Left, C.Top, CW, CH, Orig, Cov, FCloneDX, FCloneDY)
  else
    R := HiSpotHealCrop(FHi, C.Left, C.Top, CW, CH, Orig, Cov, FS.Size, 1);
  if RectIsEmpty(R) then Exit;
  HiPaintUpdateProxy(Obj, R);
  AddDirtyRaster(R.Left, R.Top, R.Right - 1, R.Bottom - 1);
end;

(* ---------- factory and hooks ---------- *)

function MakeTarget16(Engine: TBrushEngine): TPaintTarget;
var
  Doc: TImgDocument;
begin
  Result := nil;
  if not HiPaintSupportsTool(Engine.Tool) then Exit;
  Doc := Engine.Document;
  if (Doc = nil) or (Doc.Active = nil) then Exit;
  if HiPaintTargetRaster(Doc, Doc.Active) = nil then Exit;
  Result := TPaintTarget16.Create(Engine);
end;

(* 0..255 coverage * 0..255 mask * 0..255 opacity -> 0..65535 *)
function Cov16(C, M, O: Integer): Integer; inline;
begin
  Result := (Int64(C) * M * O * 65535 + 8290687) div 16581375;
end;

function HookCoverage(Doc: TImgDocument; X0, Y0, W, H: Integer;
  const Data: TByteDynArray; const Color: TPixel; Opacity: Byte): Boolean;
var
  Obj: TImgObject;
  Hi: TRaster16;
  HasSel, Any: Boolean;
  X, Y, DX, DY, C, M, K: Integer;
  MRow: PByteArr;
  C16: TPixel16;
  P: PPixel16;
begin
  Result := False;
  Obj := Doc.Active;
  Hi := HiPaintTargetRaster(Doc, Obj);
  if Hi = nil then Exit;
  Result := True;
  C16 := Px8To16(Color);
  HasSel := Doc.HasSelection;
  Any := False;
  MRow := nil;
  for Y := 0 to H - 1 do
  begin
    DY := Y0 + Y;
    if HasSel then
    begin
      if (DY < 0) or (DY >= Doc.Height) then Continue;
      MRow := PByteArr(Doc.Mask.RowPtr(DY));
    end;
    for X := 0 to W - 1 do
    begin
      C := Data[Y * W + X];
      if C = 0 then Continue;
      DX := X0 + X;
      M := 255;
      if HasSel then
      begin
        if (DX < 0) or (DX >= Doc.Width) then Continue;
        M := MRow^[DX];
        if M = 0 then Continue;
      end;
      K := Cov16(C, M, Opacity);
      if K = 0 then Continue;
      P := Hi.PixelPtr(DX - Obj.Left, DY - Obj.Top);
      BlendOpaque16(P^, C16, K);
      Obj.Raster.PixelPtr(DX - Obj.Left, DY - Obj.Top)^ := Px16To8(P^);
      Any := True;
    end;
  end;
  if Any then Doc.Changed;
end;

function HookFlood(Doc: TImgDocument; const Region: TIntRect;
  const Filled: TByteDynArray; const Color: TPixel; Opacity: Byte): Boolean;
var
  Obj: TImgObject;
  Hi: TRaster16;
  HasSel, Any: Boolean;
  RW, RH, I, J, M, K, RX, RY: Integer;
  C16: TPixel16;
  P: PPixel16;
begin
  Result := False;
  Obj := Doc.Active;
  Hi := HiPaintTargetRaster(Doc, Obj);
  if Hi = nil then Exit;
  Result := True;
  C16 := Px8To16(Color);
  HasSel := Doc.HasSelection;
  RW := RectWidth(Region); RH := RectHeight(Region);
  Any := False;
  for J := 0 to RH - 1 do
    for I := 0 to RW - 1 do
    begin
      if Filled[J * RW + I] = 0 then Continue;
      RX := I + Region.Left; RY := J + Region.Top;
      M := 255;
      if HasSel then
      begin
        M := PByteArr(Doc.Mask.RowPtr(RY + Obj.Top))^[RX + Obj.Left];
        if M = 0 then Continue;
      end;
      K := Cov16(255, M, Opacity);
      if K = 0 then Continue;
      P := Hi.PixelPtr(RX, RY);
      BlendOpaque16(P^, C16, K);
      Obj.Raster.PixelPtr(RX, RY)^ := Px16To8(P^);
      Any := True;
    end;
  if Any then Doc.Changed;
end;

function HookGradient(Doc: TImgDocument; X1, Y1, X2, Y2: Single; const C1, C2: TPixel;
  Kind: TGradientKind; Opacity: Byte; Repeats: Integer): Boolean;
var
  Obj: TImgObject;
  Hi: TRaster16;
  HasSel, Any: Boolean;
  Area: TIntRect;
  X, Y, M, K: Integer;
  DX, DY, Len, Len2, UX, UY, PX, PY, U, V, T, S, Th, Base: Single;
  P: TPixel16;
  Row: PPixel16Array;
  MRow: PByteArr;

  function Chan(A, B: Byte): Word;
  begin
    Result := ClampF65535((A + (Integer(B) - A) * T) * 257);
  end;

begin
  Result := False;
  Obj := Doc.Active;
  Hi := HiPaintTargetRaster(Doc, Obj);
  if Hi = nil then Exit;
  Result := True;
  HasSel := Doc.HasSelection;
  Area := Obj.DocRect;
  if HasSel then
  begin
    Area := IntersectIntRect(Area, Doc.Mask.Bounds);
    if RectIsEmpty(Area) then Exit;
  end;
  (* the same geometry as ImgPaint.GradientFill *)
  DX := X2 - X1; DY := Y2 - Y1;
  Len2 := DX * DX + DY * DY;
  if Len2 < 1E-6 then begin Len2 := 1E-6; DX := 1E-3; DY := 0; end;
  Len := Sqrt(Len2);
  UX := DX / Len; UY := DY / Len;
  Base := ArcTan2(DY, DX);
  Any := False;
  MRow := nil;
  for Y := Area.Top to Area.Bottom - 1 do
  begin
    Row := Hi.Scanline(Y - Obj.Top);
    if HasSel then MRow := PByteArr(Doc.Mask.RowPtr(Y));
    for X := Area.Left to Area.Right - 1 do
    begin
      M := 255;
      if HasSel then
      begin
        M := MRow^[X];
        if M = 0 then Continue;
      end;
      K := Cov16(255, M, Opacity);
      if K = 0 then Continue;
      PX := X - X1; PY := Y - Y1;
      U := (PX * UX + PY * UY) / Len;
      V := (PY * UX - PX * UY) / Len;
      case Kind of
        gkLinear: T := U;
        gkMirrorLinear: T := Abs(U);
        gkRadial: T := Sqrt(U * U + V * V);
        gkSquare: T := Max(Abs(U), Abs(V));
        gkDiamond: T := Abs(U) + Abs(V);
        gkConical:
          begin
            if (PX = 0) and (PY = 0) then T := 0
            else
            begin
              Th := ArcTan2(PY, PX) - Base;
              while Th < 0 do Th := Th + 2 * Pi;
              while Th >= 2 * Pi do Th := Th - 2 * Pi;
              T := Th / (2 * Pi);
            end;
          end;
      else
        T := U;
      end;
      if T < 0 then T := 0;
      if T > 1 then T := 1;
      if Repeats > 1 then
      begin
        S := T * Repeats;
        if S >= Repeats then T := 1 else T := S - Floor(S);
      end;
      P.R := Chan(C1.R, C2.R);
      P.G := Chan(C1.G, C2.G);
      P.B := Chan(C1.B, C2.B);
      P.A := Chan(C1.A, C2.A);
      if P.A = 0 then Continue;
      BlendPixel16(Row^[X - Obj.Left], P, bmNormal, K);
      Obj.Raster.PixelPtr(X - Obj.Left, Y - Obj.Top)^ := Px16To8(Row^[X - Obj.Left]);
      Any := True;
    end;
  end;
  if Any then Doc.Changed;
end;

initialization
  InitTables;
  PaintTargetFactory := MakeTarget16;
  PaintCoverageHook := HookCoverage;
  PaintFloodHook := HookFlood;
  PaintGradientHook := HookGradient;
end.
