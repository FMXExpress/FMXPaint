unit ImgGif;

(*
  Lumina Image Studio - GIF engine.

  - TGifAnimation: frame list with GIF87a/89a decoder and GIF89a encoder
    (LZW with variable code size, clear codes, 12-bit maximum).
  - QuantizeRaster: median-cut colour quantizer refined by k-means passes,
    with optional ordered or Floyd-Steinberg dithering. Images that already
    use few enough colours are mapped exactly (no loss).
  - AnimationFromObjects: builds an animation out of the objects of a
    document, Picture-Publisher style (each object is one frame).

  Compiles with Free Pascal ({$MODE DELPHI}) and Delphi 11+.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, Math, Contnrs, ImgCore;

type
  (* Raised for corrupt or unsupported image data. ImgFile re-exports this
     very class under the same name, so "on E: EImgFormat" catches errors
     from either unit. *)
  EImgFormat = class(Exception);

  TGifFrame = class
  public
    Raster: TRaster;     (* full-colour frame, owned *)
    DelayMs: Integer;    (* default 100 *)
    Left, Top: Integer;
    Disposal: Integer;   (* extra: disposal method read from file (0..3); informational only *)
    constructor Create(ARaster: TRaster); (* takes ownership *)
    destructor Destroy; override;
  end;

  TGifDither = (gdNone, gdOrdered, gdFloydSteinberg);

  TGifAnimation = class
  private
    FFrames: TObjectList;
  public
    Width, Height: Integer;
    LoopCount: Integer;   (* 0 = forever *)
    MaxColors: Integer;   (* 2..256, default 256 *)
    Dither: TGifDither;   (* default gdFloydSteinberg *)
    Transparent: Boolean; (* alpha<128 -> transparent index *)
    constructor Create;
    destructor Destroy; override;
    function FrameCount: Integer;
    function Frame(Index: Integer): TGifFrame;
    function AddFrame(ARaster: TRaster; DelayMs: Integer = 100): TGifFrame; (* takes ownership *)
    procedure DeleteFrame(Index: Integer);
    procedure Clear;
    procedure SaveToStream(S: TStream);
    procedure SaveToFile(const FileName: string);
    (* full GIF87a/89a decoder: interlace, local/global palettes, disposal
       methods, transparency; frames composited to full-canvas rasters *)
    procedure LoadFromStream(S: TStream);
    procedure LoadFromFile(const FileName: string);
    (* extra: total play time of one loop in milliseconds *)
    function TotalDurationMs: Integer;
    (* extra: True if any frame has a pixel with alpha < 128 *)
    function HasTransparentPixels: Boolean;
  end;

(* Median-cut quantizer (optionally refined with a few k-means passes).
   Palette has at most MaxColors entries (MaxColors is clamped to 2..256).
   If ReserveTransparent is True, Palette[0] is the transparent entry
   (clTransparentPx), every pixel with alpha < 128 gets index 0, and the
   remaining pixels use Palette[1..]. Otherwise alpha is ignored.
   If the image has no more distinct colours than fit, the mapping is exact
   and no dithering is applied. Indices has Width*Height entries, row-major. *)
procedure QuantizeRaster(Src: TRaster; MaxColors: Integer; Dither: TGifDither;
  out Palette: TPixelDynArray; out Indices: TBytes; ReserveTransparent: Boolean);

(* Creates an animation where each VISIBLE object of Doc, bottom to top, becomes a frame:
   frame N = background composited with object N (if KeepBackground) else object alone.
   "Background" is Objects[0] and is only used when it is visible; its own
   frame is just the background. Frames are full document size.
   Transparent is set when any frame contains transparent pixels. *)
function AnimationFromObjects(Doc: TImgDocument; DelayMs: Integer; KeepBackground: Boolean): TGifAnimation;

implementation

const
  MaxGifDim = 30000;
  MaxTotalFramePixels = 400 * 1000 * 1000; (* ~1.6 GB of frames *)

type
  TByteBuf = record
    Data: TBytes;
    Len: Integer;
  end;

procedure BufAdd(var B: TByteBuf; V: Byte);
begin
  if B.Len >= Length(B.Data) then
    SetLength(B.Data, Max(1024, Length(B.Data) * 2));
  B.Data[B.Len] := V;
  Inc(B.Len);
end;

procedure BufAddWord(var B: TByteBuf; V: Integer);
begin
  BufAdd(B, V and $FF);
  BufAdd(B, (V shr 8) and $FF);
end;

procedure BufAddStr(var B: TByteBuf; const S: string);
var
  I: Integer;
begin
  for I := 1 to Length(S) do BufAdd(B, Byte(Ord(S[I])));
end;

procedure GifError(const Msg: string);
begin
  raise EImgFormat.Create('GIF: ' + Msg);
end;

(* ---------- small colour hash (open addressing, power-of-two size) ---------- *)

type
  TColorHash = record
    Keys: array of Integer;  (* -1 = empty *)
    Vals: array of Integer;
    Mask: Integer;
    Count: Integer;
  end;

procedure HashInit(var H: TColorHash; SizePow2: Integer);
var
  I: Integer;
begin
  SetLength(H.Keys, SizePow2);
  SetLength(H.Vals, SizePow2);
  for I := 0 to SizePow2 - 1 do H.Keys[I] := -1;
  H.Mask := SizePow2 - 1;
  H.Count := 0;
end;

function HashSlot(Key: Integer): Integer; inline;
begin
  Result := Key xor (Key shr 9) xor (Key shr 17) xor ((Key and $1FF) shl 7);
end;

(* returns slot index of Key, or of the empty slot where it would go *)
function HashFindSlot(const H: TColorHash; Key: Integer): Integer;
begin
  Result := HashSlot(Key) and H.Mask;
  while (H.Keys[Result] <> -1) and (H.Keys[Result] <> Key) do
    Result := (Result + 1) and H.Mask;
end;

function KeyOf(const P: TPixel): Integer; inline;
begin
  Result := (Integer(P.R) shl 16) or (Integer(P.G) shl 8) or P.B;
end;

(* Adds the distinct colours of R to H, stopping when H.Count > Limit.
   Returns False if the limit was exceeded. *)
function CollectColors(R: TRaster; ReserveTransparent: Boolean;
  var H: TColorHash; Limit: Integer): Boolean;
var
  I, Slot, Key: Integer;
  P: PPixel;
begin
  Result := True;
  if R.Width * R.Height = 0 then Exit;
  P := R.PixelPtr(0, 0);
  for I := 0 to R.Width * R.Height - 1 do
  begin
    if not (ReserveTransparent and (P^.A < 128)) then
    begin
      Key := KeyOf(P^);
      Slot := HashFindSlot(H, Key);
      if H.Keys[Slot] = -1 then
      begin
        if H.Count >= Limit then
        begin
          Result := False;
          Exit;
        end;
        H.Keys[Slot] := Key;
        H.Vals[Slot] := H.Count;
        Inc(H.Count);
      end;
    end;
    Inc(P);
  end;
end;

(* ---------- quantizer ---------- *)

type
  TIntArr = array of Integer; (* named so Delphi allows assignment between vars *)

  TBox = record
    R0, R1, G0, G1, B0, B1: Integer;
    Count: Int64;
  end;

  TNearestCache = record
    Keys: array of Integer;
    Vals: array of Byte;
  end;

const
  Bayer8: array[0..7, 0..7] of Byte = (
    ( 0, 32,  8, 40,  2, 34, 10, 42),
    (48, 16, 56, 24, 50, 18, 58, 26),
    (12, 44,  4, 36, 14, 46,  6, 38),
    (60, 28, 52, 20, 62, 30, 54, 22),
    ( 3, 35, 11, 43,  1, 33,  9, 41),
    (51, 19, 59, 27, 49, 17, 57, 25),
    (15, 47,  7, 39, 13, 45,  5, 37),
    (63, 31, 55, 23, 61, 29, 53, 21));

function NearestIndex(const Pal: TPixelDynArray; First, R, G, B: Integer): Integer;
var
  I, D, Best, DR, DG, DB: Integer;
begin
  Result := First;
  Best := MaxInt;
  for I := First to High(Pal) do
  begin
    DR := R - Pal[I].R; DG := G - Pal[I].G; DB := B - Pal[I].B;
    D := DR * DR * 3 + DG * DG * 4 + DB * DB * 2;
    if D < Best then
    begin
      Best := D;
      Result := I;
      if D = 0 then Exit;
    end;
  end;
end;

function CachedNearest(var C: TNearestCache; const Pal: TPixelDynArray;
  First, R, G, B: Integer): Integer;
var
  Key, Slot: Integer;
begin
  Key := (R shl 16) or (G shl 8) or B;
  Slot := HashSlot(Key) and $FFFF;
  if C.Keys[Slot] = Key then
    Result := C.Vals[Slot]
  else
  begin
    Result := NearestIndex(Pal, First, R, G, B);
    C.Keys[Slot] := Key;
    C.Vals[Slot] := Result;
  end;
end;

procedure QuantizeRaster(Src: TRaster; MaxColors: Integer; Dither: TGifDither;
  out Palette: TPixelDynArray; out Indices: TBytes; ReserveTransparent: Boolean);
var
  W, H, N, Avail, First, I, X, Y, Slot, NBoxes, Iter: Integer;
  Hash: TColorHash;
  P: PPixel;
  Hist: array of Integer;
  SumR, SumG, SumB: array of Int64;
  Boxes: array of TBox;
  Cache: TNearestCache;
  Spread, Off, Idx: Integer;
  ErrCur, ErrNext, Tmp: TIntArr; (* 3 ints per pixel, scaled by 16 *)
  CR, CG, CB, ER, EG, EB: Integer;
  KR, KG, KB, KC: array of Int64;

  function BinIndex(R5, G5, B5: Integer): Integer;
  begin
    Result := (R5 shl 10) or (G5 shl 5) or B5;
  end;

  procedure ShrinkBox(var Bx: TBox);
  var
    R, G, B, NR0, NR1, NG0, NG1, NB0, NB1, C: Integer;
    Cnt: Int64;
  begin
    NR0 := 32; NR1 := -1; NG0 := 32; NG1 := -1; NB0 := 32; NB1 := -1;
    Cnt := 0;
    for R := Bx.R0 to Bx.R1 do
      for G := Bx.G0 to Bx.G1 do
        for B := Bx.B0 to Bx.B1 do
        begin
          C := Hist[BinIndex(R, G, B)];
          if C > 0 then
          begin
            Inc(Cnt, C);
            if R < NR0 then NR0 := R; if R > NR1 then NR1 := R;
            if G < NG0 then NG0 := G; if G > NG1 then NG1 := G;
            if B < NB0 then NB0 := B; if B > NB1 then NB1 := B;
          end;
        end;
    Bx.Count := Cnt;
    if Cnt > 0 then
    begin
      Bx.R0 := NR0; Bx.R1 := NR1; Bx.G0 := NG0; Bx.G1 := NG1; Bx.B0 := NB0; Bx.B1 := NB1;
    end;
  end;

  function SplitBox(Index: Integer): Boolean;
  var
    Bx, A, B2: TBox;
    Axis, Lo, Hi, S, R, G, Bb: Integer;
    Slice: array[0..31] of Int64;
    Cum, Half: Int64;
  begin
    Result := False;
    Bx := Boxes[Index];
    (* longest side, weighted roughly by perceived importance *)
    Axis := 1; Lo := Bx.G0; Hi := Bx.G1;
    if (Bx.R1 - Bx.R0) * 3 > (Hi - Lo) * 4 then begin Axis := 0; Lo := Bx.R0; Hi := Bx.R1; end;
    if (Bx.B1 - Bx.B0) * 2 > (Hi - Lo) * 4 then
    begin
      if (Axis = 1) or ((Bx.B1 - Bx.B0) * 2 > (Bx.R1 - Bx.R0) * 3) then
      begin Axis := 2; Lo := Bx.B0; Hi := Bx.B1; end;
    end;
    if Hi <= Lo then
    begin
      (* pick any splittable axis *)
      if Bx.R1 > Bx.R0 then begin Axis := 0; Lo := Bx.R0; Hi := Bx.R1; end
      else if Bx.G1 > Bx.G0 then begin Axis := 1; Lo := Bx.G0; Hi := Bx.G1; end
      else if Bx.B1 > Bx.B0 then begin Axis := 2; Lo := Bx.B0; Hi := Bx.B1; end
      else Exit;
    end;
    for S := 0 to 31 do Slice[S] := 0;
    for R := Bx.R0 to Bx.R1 do
      for G := Bx.G0 to Bx.G1 do
        for Bb := Bx.B0 to Bx.B1 do
          case Axis of
            0: Inc(Slice[R], Hist[BinIndex(R, G, Bb)]);
            1: Inc(Slice[G], Hist[BinIndex(R, G, Bb)]);
          else
            Inc(Slice[Bb], Hist[BinIndex(R, G, Bb)]);
          end;
    Half := Bx.Count div 2;
    Cum := 0;
    S := Lo;
    while S < Hi - 1 do
    begin
      Inc(Cum, Slice[S]);
      if Cum >= Half then Break;
      Inc(S);
    end;
    A := Bx; B2 := Bx;
    case Axis of
      0: begin A.R1 := S; B2.R0 := S + 1; end;
      1: begin A.G1 := S; B2.G0 := S + 1; end;
    else
      begin A.B1 := S; B2.B0 := S + 1; end;
    end;
    ShrinkBox(A);
    ShrinkBox(B2);
    if (A.Count = 0) or (B2.Count = 0) then Exit;
    Boxes[Index] := A;
    Boxes[NBoxes] := B2;
    Inc(NBoxes);
    Result := True;
  end;

  function PickBox: Integer;
  var
    K: Integer;
    Score, BestScore: Int64;
    Side: Integer;
  begin
    Result := -1;
    BestScore := 0;
    for K := 0 to NBoxes - 1 do
    begin
      Side := Max(Boxes[K].R1 - Boxes[K].R0, Max(Boxes[K].G1 - Boxes[K].G0, Boxes[K].B1 - Boxes[K].B0));
      if Side = 0 then Continue;
      (* first half of the palette by population, the rest by population*size *)
      if NBoxes < Avail div 2 then Score := Boxes[K].Count
      else Score := Boxes[K].Count * (Side + 1);
      if Score > BestScore then
      begin
        BestScore := Score;
        Result := K;
      end;
    end;
  end;

begin
  if MaxColors < 2 then MaxColors := 2;
  if MaxColors > 256 then MaxColors := 256;
  W := Src.Width; H := Src.Height;
  N := W * H;
  SetLength(Indices, N);
  if ReserveTransparent then First := 1 else First := 0;
  Avail := MaxColors - First;

  (* 1) exact path *)
  HashInit(Hash, 1024);
  if CollectColors(Src, ReserveTransparent, Hash, Avail) then
  begin
    SetLength(Palette, First + Max(1, Hash.Count));
    if ReserveTransparent then Palette[0] := clTransparentPx;
    if Hash.Count = 0 then Palette[First] := clBlackPx;
    for I := 0 to High(Hash.Keys) do
      if Hash.Keys[I] <> -1 then
        Palette[First + Hash.Vals[I]] := MakePixel((Hash.Keys[I] shr 16) and $FF,
          (Hash.Keys[I] shr 8) and $FF, Hash.Keys[I] and $FF);
    if N = 0 then Exit;
    P := Src.PixelPtr(0, 0);
    for I := 0 to N - 1 do
    begin
      if ReserveTransparent and (P^.A < 128) then
        Indices[I] := 0
      else
      begin
        Slot := HashFindSlot(Hash, KeyOf(P^));
        Indices[I] := First + Hash.Vals[Slot];
      end;
      Inc(P);
    end;
    Exit;
  end;

  (* 2) median cut over a 5-bit histogram *)
  SetLength(Hist, 32768);
  SetLength(SumR, 32768); SetLength(SumG, 32768); SetLength(SumB, 32768);
  P := Src.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    if not (ReserveTransparent and (P^.A < 128)) then
    begin
      Slot := BinIndex(P^.R shr 3, P^.G shr 3, P^.B shr 3);
      Inc(Hist[Slot]);
      Inc(SumR[Slot], P^.R); Inc(SumG[Slot], P^.G); Inc(SumB[Slot], P^.B);
    end;
    Inc(P);
  end;
  SetLength(Boxes, Avail + 1);
  Boxes[0].R0 := 0; Boxes[0].R1 := 31;
  Boxes[0].G0 := 0; Boxes[0].G1 := 31;
  Boxes[0].B0 := 0; Boxes[0].B1 := 31;
  ShrinkBox(Boxes[0]);
  NBoxes := 1;
  while NBoxes < Avail do
  begin
    I := PickBox;
    if I < 0 then Break;
    if not SplitBox(I) then
    begin
      (* could not split this one: mark it as unsplittable by collapsing *)
      Boxes[I].R1 := Boxes[I].R0; Boxes[I].G1 := Boxes[I].G0; Boxes[I].B1 := Boxes[I].B0;
    end;
  end;
  SetLength(Palette, First + NBoxes);
  if ReserveTransparent then Palette[0] := clTransparentPx;
  for I := 0 to NBoxes - 1 do
  begin
    (* weighted mean of the real colours in the box *)
    CR := 0; CG := 0; CB := 0;
    SetLength(KR, 1); SetLength(KG, 1); SetLength(KB, 1); SetLength(KC, 1);
    KR[0] := 0; KG[0] := 0; KB[0] := 0; KC[0] := 0;
    for X := Boxes[I].R0 to Boxes[I].R1 do
      for Y := Boxes[I].G0 to Boxes[I].G1 do
        for Iter := Boxes[I].B0 to Boxes[I].B1 do
        begin
          Slot := BinIndex(X, Y, Iter);
          if Hist[Slot] > 0 then
          begin
            Inc(KR[0], SumR[Slot]); Inc(KG[0], SumG[Slot]); Inc(KB[0], SumB[Slot]);
            Inc(KC[0], Hist[Slot]);
          end;
        end;
    if KC[0] > 0 then
    begin
      CR := (KR[0] + KC[0] div 2) div KC[0];
      CG := (KG[0] + KC[0] div 2) div KC[0];
      CB := (KB[0] + KC[0] div 2) div KC[0];
    end;
    Palette[First + I] := MakePixel(CR, CG, CB);
  end;

  (* k-means refinement over the histogram bins *)
  SetLength(KR, Length(Palette)); SetLength(KG, Length(Palette));
  SetLength(KB, Length(Palette)); SetLength(KC, Length(Palette));
  for Iter := 1 to 3 do
  begin
    for I := 0 to High(Palette) do
    begin
      KR[I] := 0; KG[I] := 0; KB[I] := 0; KC[I] := 0;
    end;
    for Slot := 0 to 32767 do
      if Hist[Slot] > 0 then
      begin
        CR := SumR[Slot] div Hist[Slot];
        CG := SumG[Slot] div Hist[Slot];
        CB := SumB[Slot] div Hist[Slot];
        I := NearestIndex(Palette, First, CR, CG, CB);
        Inc(KR[I], SumR[Slot]); Inc(KG[I], SumG[Slot]); Inc(KB[I], SumB[Slot]);
        Inc(KC[I], Hist[Slot]);
      end;
    for I := First to High(Palette) do
      if KC[I] > 0 then
        Palette[I] := MakePixel((KR[I] + KC[I] div 2) div KC[I],
          (KG[I] + KC[I] div 2) div KC[I], (KB[I] + KC[I] div 2) div KC[I]);
  end;
  Hist := nil; SumR := nil; SumG := nil; SumB := nil;

  (* 3) map pixels *)
  SetLength(Cache.Keys, 65536);
  SetLength(Cache.Vals, 65536);
  for I := 0 to 65535 do Cache.Keys[I] := -1;
  Spread := Round(255 / Power(Max(2, Avail), 1 / 3));
  case Dither of
    gdNone, gdOrdered:
      for Y := 0 to H - 1 do
      begin
        P := Src.PixelPtr(0, Y);
        for X := 0 to W - 1 do
        begin
          if ReserveTransparent and (P^.A < 128) then
            Indices[Y * W + X] := 0
          else if Dither = gdNone then
            Indices[Y * W + X] := CachedNearest(Cache, Palette, First, P^.R, P^.G, P^.B)
          else
          begin
            Off := ((Bayer8[Y and 7, X and 7] * 2 - 63) * Spread) div 128;
            Indices[Y * W + X] := CachedNearest(Cache, Palette, First,
              Clamp255(P^.R + Off), Clamp255(P^.G + Off), Clamp255(P^.B + Off));
          end;
          Inc(P);
        end;
      end;
    gdFloydSteinberg:
      begin
        SetLength(ErrCur, (W + 2) * 3);
        SetLength(ErrNext, (W + 2) * 3);
        for Y := 0 to H - 1 do
        begin
          for I := 0 to High(ErrNext) do ErrNext[I] := 0;
          P := Src.PixelPtr(0, Y);
          for X := 0 to W - 1 do
          begin
            if ReserveTransparent and (P^.A < 128) then
              Indices[Y * W + X] := 0
            else
            begin
              (* index (X+1) leaves room for X-1 *)
              CR := Clamp255(P^.R + ErrCur[(X + 1) * 3] div 16);
              CG := Clamp255(P^.G + ErrCur[(X + 1) * 3 + 1] div 16);
              CB := Clamp255(P^.B + ErrCur[(X + 1) * 3 + 2] div 16);
              Idx := CachedNearest(Cache, Palette, First, CR, CG, CB);
              Indices[Y * W + X] := Idx;
              ER := CR - Palette[Idx].R;
              EG := CG - Palette[Idx].G;
              EB := CB - Palette[Idx].B;
              Inc(ErrCur[(X + 2) * 3], ER * 7); Inc(ErrCur[(X + 2) * 3 + 1], EG * 7); Inc(ErrCur[(X + 2) * 3 + 2], EB * 7);
              Inc(ErrNext[X * 3], ER * 3); Inc(ErrNext[X * 3 + 1], EG * 3); Inc(ErrNext[X * 3 + 2], EB * 3);
              Inc(ErrNext[(X + 1) * 3], ER * 5); Inc(ErrNext[(X + 1) * 3 + 1], EG * 5); Inc(ErrNext[(X + 1) * 3 + 2], EB * 5);
              Inc(ErrNext[(X + 2) * 3], ER); Inc(ErrNext[(X + 2) * 3 + 1], EG); Inc(ErrNext[(X + 2) * 3 + 2], EB);
            end;
            Inc(P);
          end;
          Tmp := ErrCur; ErrCur := ErrNext; ErrNext := Tmp;
        end;
      end;
  end;
end;

(* ---------- LZW ---------- *)

procedure LzwEncode(const Idx: TBytes; Count, MinCodeSize: Integer; var Outp: TByteBuf);
const
  HSize = 5003;
var
  HashKey, HashCode: array of Integer;
  ClearCode, EOICode, NextCode, CodeSize: Integer;
  BitBuf, BitCount: Integer;
  Block: array[0..254] of Byte;
  BlockLen: Integer;
  Prefix, I, C, Key, Hh, Disp: Integer;
  Found: Boolean;

  procedure FlushBlock;
  var
    K: Integer;
  begin
    if BlockLen = 0 then Exit;
    BufAdd(Outp, BlockLen);
    for K := 0 to BlockLen - 1 do BufAdd(Outp, Block[K]);
    BlockLen := 0;
  end;

  procedure EmitByte(B: Integer);
  begin
    Block[BlockLen] := B;
    Inc(BlockLen);
    if BlockLen = 255 then FlushBlock;
  end;

  procedure Emit(Code: Integer);
  begin
    BitBuf := BitBuf or (Code shl BitCount);
    Inc(BitCount, CodeSize);
    while BitCount >= 8 do
    begin
      EmitByte(BitBuf and $FF);
      BitBuf := BitBuf shr 8;
      Dec(BitCount, 8);
    end;
  end;

  (* the decoder widens its codes when its table reaches 1 shl CodeSize;
     the encoder is one entry ahead, so it checks after emitting *)
  procedure GrowCheck;
  begin
    if (NextCode >= (1 shl CodeSize)) and (CodeSize < 12) then Inc(CodeSize);
  end;

  procedure ResetTable;
  var
    K: Integer;
  begin
    for K := 0 to HSize - 1 do HashKey[K] := -1;
    NextCode := EOICode + 1;
    CodeSize := MinCodeSize + 1;
  end;

begin
  SetLength(HashKey, HSize);
  SetLength(HashCode, HSize);
  BufAdd(Outp, MinCodeSize);
  ClearCode := 1 shl MinCodeSize;
  EOICode := ClearCode + 1;
  BitBuf := 0; BitCount := 0; BlockLen := 0;
  ResetTable;
  Emit(ClearCode);
  if Count > 0 then
  begin
    Prefix := Idx[0];
    for I := 1 to Count - 1 do
    begin
      C := Idx[I];
      Key := (C shl 12) or Prefix;
      Hh := ((C shl 4) xor Prefix) mod HSize;
      if Hh = 0 then Disp := 1 else Disp := HSize - Hh;
      Found := False;
      while HashKey[Hh] <> -1 do
      begin
        if HashKey[Hh] = Key then
        begin
          Found := True;
          Break;
        end;
        Dec(Hh, Disp);
        if Hh < 0 then Inc(Hh, HSize);
      end;
      if Found then
      begin
        Prefix := HashCode[Hh];
        Continue;
      end;
      Emit(Prefix);
      GrowCheck;
      if NextCode < 4096 then
      begin
        HashKey[Hh] := Key;
        HashCode[Hh] := NextCode;
        Inc(NextCode);
      end
      else
      begin
        Emit(ClearCode);
        ResetTable;
      end;
      Prefix := C;
    end;
    Emit(Prefix);
    GrowCheck;
  end;
  Emit(EOICode);
  if BitCount > 0 then EmitByte(BitBuf and $FF);
  FlushBlock;
  BufAdd(Outp, 0);
end;

(* Decodes LZW data (sub-blocks already joined) into Outp[0..NPix-1].
   Returns the number of pixels produced. Corrupt codes end the stream. *)
function LzwDecode(const Data: TBytes; DataLen, MinCodeSize: Integer;
  var Outp: TBytes; NPix: Integer): Integer;
var
  Prefix: array[0..4095] of Integer;
  Suffix: array[0..4095] of Byte;
  Stack: array[0..4096] of Byte;
  SP, ClearCode, EOICode, NextCode, CodeSize, CodeMask: Integer;
  Pos, BitBuf, BitCount, Code, InCode, Prev, C, I: Integer;
  FirstCh: Byte;
begin
  Result := 0;
  if (MinCodeSize < 1) or (MinCodeSize > 11) then GifError('bad LZW code size');
  ClearCode := 1 shl MinCodeSize;
  EOICode := ClearCode + 1;
  for I := 0 to ClearCode - 1 do
  begin
    Prefix[I] := -1;
    Suffix[I] := I and $FF;
  end;
  NextCode := EOICode + 1;
  CodeSize := MinCodeSize + 1;
  CodeMask := (1 shl CodeSize) - 1;
  Pos := 0; BitBuf := 0; BitCount := 0;
  Prev := -1; FirstCh := 0;
  while Result < NPix do
  begin
    while BitCount < CodeSize do
    begin
      if Pos >= DataLen then Exit;
      BitBuf := BitBuf or (Integer(Data[Pos]) shl BitCount);
      Inc(Pos);
      Inc(BitCount, 8);
    end;
    Code := BitBuf and CodeMask;
    BitBuf := BitBuf shr CodeSize;
    Dec(BitCount, CodeSize);

    if Code = ClearCode then
    begin
      NextCode := EOICode + 1;
      CodeSize := MinCodeSize + 1;
      CodeMask := (1 shl CodeSize) - 1;
      Prev := -1;
      Continue;
    end;
    if Code = EOICode then Exit;
    if Prev = -1 then
    begin
      if Code >= ClearCode then Exit; (* corrupt *)
      Outp[Result] := Suffix[Code];
      Inc(Result);
      Prev := Code;
      FirstCh := Suffix[Code];
      Continue;
    end;
    InCode := Code;
    SP := 0;
    if Code >= NextCode then
    begin
      if Code > NextCode then Exit; (* corrupt *)
      Stack[SP] := FirstCh; Inc(SP);
      C := Prev;
    end
    else
      C := Code;
    while C >= ClearCode do
    begin
      if SP >= 4096 then Exit;
      Stack[SP] := Suffix[C]; Inc(SP);
      C := Prefix[C];
    end;
    FirstCh := Suffix[C];
    Stack[SP] := FirstCh; Inc(SP);
    while (SP > 0) and (Result < NPix) do
    begin
      Dec(SP);
      Outp[Result] := Stack[SP];
      Inc(Result);
    end;
    if NextCode < 4096 then
    begin
      Prefix[NextCode] := Prev;
      Suffix[NextCode] := FirstCh;
      Inc(NextCode);
      if (NextCode >= (1 shl CodeSize)) and (CodeSize < 12) then
      begin
        Inc(CodeSize);
        CodeMask := (1 shl CodeSize) - 1;
      end;
    end;
    Prev := InCode;
  end;
end;

(* ---------- TGifFrame ---------- *)

constructor TGifFrame.Create(ARaster: TRaster);
begin
  inherited Create;
  if ARaster = nil then ARaster := TRaster.Create(0, 0);
  Raster := ARaster;
  DelayMs := 100;
end;

destructor TGifFrame.Destroy;
begin
  Raster.Free;
  inherited;
end;

(* ---------- TGifAnimation ---------- *)

constructor TGifAnimation.Create;
begin
  inherited Create;
  FFrames := TObjectList.Create(True);
  MaxColors := 256;
  Dither := gdFloydSteinberg;
  LoopCount := 0;
end;

destructor TGifAnimation.Destroy;
begin
  FFrames.Free;
  inherited;
end;

function TGifAnimation.FrameCount: Integer;
begin
  Result := FFrames.Count;
end;

function TGifAnimation.Frame(Index: Integer): TGifFrame;
begin
  Result := TGifFrame(FFrames[Index]);
end;

function TGifAnimation.AddFrame(ARaster: TRaster; DelayMs: Integer): TGifFrame;
begin
  Result := TGifFrame.Create(ARaster);
  Result.DelayMs := DelayMs;
  FFrames.Add(Result);
  if (FFrames.Count = 1) and (Width <= 0) and (Height <= 0) then
  begin
    Width := Result.Raster.Width;
    Height := Result.Raster.Height;
  end;
end;

procedure TGifAnimation.DeleteFrame(Index: Integer);
begin
  if (Index >= 0) and (Index < FFrames.Count) then FFrames.Delete(Index);
end;

procedure TGifAnimation.Clear;
begin
  FFrames.Clear;
end;

function TGifAnimation.TotalDurationMs: Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to FrameCount - 1 do Inc(Result, Frame(I).DelayMs);
end;

function TGifAnimation.HasTransparentPixels: Boolean;
var
  I, K: Integer;
  P: PPixel;
  R: TRaster;
begin
  Result := False;
  for I := 0 to FrameCount - 1 do
  begin
    R := Frame(I).Raster;
    if R.Width * R.Height = 0 then Continue;
    P := R.PixelPtr(0, 0);
    for K := 0 to R.Width * R.Height - 1 do
    begin
      if P^.A < 128 then Exit(True);
      Inc(P);
    end;
  end;
end;

procedure WritePalette(var B: TByteBuf; const Pal: TPixelDynArray; Bits: Integer);
var
  I: Integer;
begin
  for I := 0 to (1 shl Bits) - 1 do
    if I < Length(Pal) then
    begin
      BufAdd(B, Pal[I].R); BufAdd(B, Pal[I].G); BufAdd(B, Pal[I].B);
    end
    else
    begin
      BufAdd(B, 0); BufAdd(B, 0); BufAdd(B, 0);
    end;
end;

function PalBits(Count: Integer): Integer;
begin
  Result := 1;
  while (1 shl Result) < Count do Inc(Result);
end;

procedure TGifAnimation.SaveToStream(S: TStream);
var
  CW, CH, I, K, NF, MaxC, First, GBits, LBits, FL, FT, FRgt, FBot, Disp, Delay: Integer;
  Crops: array of TRaster;
  Owned: array of Boolean;
  PosL, PosT: array of Integer;
  Fr: TGifFrame;
  R: TRaster;
  Hash: TColorHash;
  UseGlobal, Exact: Boolean;
  GPal: TPixelDynArray;
  LPal: TPixelDynArray;
  Idx: TBytes;
  P: PPixel;
  Buf: TByteBuf;
begin
  NF := FrameCount;
  if NF = 0 then GifError('no frames to save');
  CW := Width; CH := Height;
  if (CW <= 0) or (CH <= 0) then
  begin
    CW := 0; CH := 0;
    for I := 0 to NF - 1 do
    begin
      CW := Max(CW, Frame(I).Left + Frame(I).Raster.Width);
      CH := Max(CH, Frame(I).Top + Frame(I).Raster.Height);
    end;
  end;
  if (CW <= 0) or (CH <= 0) or (CW > 65535) or (CH > 65535) then
    GifError('invalid canvas size');
  MaxC := EnsureRange(MaxColors, 2, 256);
  if Transparent then First := 1 else First := 0;

  SetLength(Crops, NF);
  SetLength(Owned, NF);
  SetLength(PosL, NF);
  SetLength(PosT, NF);
  Buf.Len := 0;
  try
    (* clip each frame to the canvas *)
    for I := 0 to NF - 1 do
    begin
      Fr := Frame(I);
      FL := Max(0, Fr.Left); FT := Max(0, Fr.Top);
      FRgt := Min(CW, Fr.Left + Fr.Raster.Width);
      FBot := Min(CH, Fr.Top + Fr.Raster.Height);
      PosL[I] := FL;
      PosT[I] := FT;
      if (FRgt <= FL) or (FBot <= FT) then
      begin
        PosL[I] := 0;
        PosT[I] := 0;
        Crops[I] := TRaster.Create(1, 1, clTransparentPx);
        Owned[I] := True;
      end
      else if (FL = Fr.Left) and (FT = Fr.Top) and (FRgt - FL = Fr.Raster.Width) and
        (FBot - FT = Fr.Raster.Height) then
      begin
        Crops[I] := Fr.Raster;
        Owned[I] := False;
      end
      else
      begin
        Crops[I] := TRaster.Create(FRgt - FL, FBot - FT);
        Crops[I].CopyRect(Fr.Raster, IntRect(FL - Fr.Left, FT - Fr.Top,
          FRgt - Fr.Left, FBot - Fr.Top), 0, 0);
        Owned[I] := True;
      end;
    end;

    (* single global palette when all frames fit exactly *)
    HashInit(Hash, 1024);
    Exact := True;
    for I := 0 to NF - 1 do
      if not CollectColors(Crops[I], Transparent, Hash, MaxC - First) then
      begin
        Exact := False;
        Break;
      end;
    UseGlobal := Exact or (NF = 1);
    if Exact then
    begin
      SetLength(GPal, First + Max(1, Hash.Count));
      if Transparent then GPal[0] := clTransparentPx;
      if Hash.Count = 0 then GPal[First] := clBlackPx;
      for K := 0 to High(Hash.Keys) do
        if Hash.Keys[K] <> -1 then
          GPal[First + Hash.Vals[K]] := MakePixel((Hash.Keys[K] shr 16) and $FF,
            (Hash.Keys[K] shr 8) and $FF, Hash.Keys[K] and $FF);
    end
    else if NF = 1 then
      QuantizeRaster(Crops[0], MaxC, Dither, GPal, Idx, Transparent);

    (* header *)
    BufAddStr(Buf, 'GIF89a');
    BufAddWord(Buf, CW);
    BufAddWord(Buf, CH);
    if UseGlobal then
    begin
      GBits := PalBits(Length(GPal));
      BufAdd(Buf, $80 or ($07 shl 4) or (GBits - 1));
    end
    else
    begin
      GBits := 0;
      BufAdd(Buf, $70);
    end;
    BufAdd(Buf, 0); (* background colour index *)
    BufAdd(Buf, 0); (* aspect *)
    if UseGlobal then WritePalette(Buf, GPal, GBits);

    if NF > 1 then
    begin
      BufAdd(Buf, $21); BufAdd(Buf, $FF); BufAdd(Buf, 11);
      BufAddStr(Buf, 'NETSCAPE2.0');
      BufAdd(Buf, 3); BufAdd(Buf, 1);
      BufAddWord(Buf, EnsureRange(LoopCount, 0, 65535));
      BufAdd(Buf, 0);
    end;

    for I := 0 to NF - 1 do
    begin
      Fr := Frame(I);
      R := Crops[I];
      LBits := 0;
      if Exact then
      begin
        SetLength(Idx, R.Width * R.Height);
        P := R.PixelPtr(0, 0);
        for K := 0 to R.Width * R.Height - 1 do
        begin
          if Transparent and (P^.A < 128) then Idx[K] := 0
          else Idx[K] := First + Hash.Vals[HashFindSlot(Hash, KeyOf(P^))];
          Inc(P);
        end;
      end
      else if not UseGlobal then
      begin
        QuantizeRaster(R, MaxC, Dither, LPal, Idx, Transparent);
        LBits := PalBits(Length(LPal));
      end;
      (* (NF = 1 and not Exact: Idx already computed with GPal) *)

      (* graphic control extension *)
      if Transparent then Disp := 2 else Disp := 1;
      Delay := EnsureRange((Fr.DelayMs + 5) div 10, 0, 65535);
      BufAdd(Buf, $21); BufAdd(Buf, $F9); BufAdd(Buf, 4);
      BufAdd(Buf, (Disp shl 2) or Ord(Transparent));
      BufAddWord(Buf, Delay);
      BufAdd(Buf, 0); (* transparent index is always 0 when used *)
      BufAdd(Buf, 0);

      (* image descriptor *)
      BufAdd(Buf, $2C);
      BufAddWord(Buf, PosL[I]);
      BufAddWord(Buf, PosT[I]);
      BufAddWord(Buf, R.Width);
      BufAddWord(Buf, R.Height);
      if LBits > 0 then
      begin
        BufAdd(Buf, $80 or (LBits - 1));
        WritePalette(Buf, LPal, LBits);
        LzwEncode(Idx, R.Width * R.Height, Max(2, LBits), Buf);
      end
      else
      begin
        BufAdd(Buf, 0);
        LzwEncode(Idx, R.Width * R.Height, Max(2, GBits), Buf);
      end;
    end;
    BufAdd(Buf, $3B);
    S.WriteBuffer(Buf.Data[0], Buf.Len);
  finally
    for I := 0 to NF - 1 do
      if Owned[I] then Crops[I].Free;
  end;
end;

procedure TGifAnimation.SaveToFile(const FileName: string);
var
  M: TMemoryStream;
begin
  M := TMemoryStream.Create;
  try
    SaveToStream(M);
    M.SaveToFile(FileName);
  finally
    M.Free;
  end;
end;

procedure TGifAnimation.LoadFromStream(S: TStream);
var
  Buf: TBytes;
  Len, P, CW, CH, Flags, GCount, LCount, I, X, Y, Row: Integer;
  GPal, LPal: array[0..255] of TPixel;
  PalPtr: ^TPixel;
  HasGPal: Boolean;
  Lbl, BlkLen: Integer;
  GceDelay, GceTrans, GceDisposal: Integer;
  FX, FY, FW, FH, MinCode, NPix, Got, PalCount: Integer;
  Interlaced: Boolean;
  Data, Indices: TBytes;
  DataLen: Integer;
  Canvas, Saved: TRaster;
  RowMap: array of Integer;
  Pass, Start, Step: Integer;
  TotalPix: Int64;
  NewFrame: TGifFrame;
  Pal: TPixelDynArray;
  C: Byte;
  Dst: PPixel;
  AnyTrans: Boolean;
  App: string;

  procedure Need(N: Integer);
  begin
    if (N < 0) or (P + N > Len) then GifError('unexpected end of data');
  end;

  function U8: Integer;
  begin
    Need(1);
    Result := Buf[P];
    Inc(P);
  end;

  function U16: Integer;
  begin
    Need(2);
    Result := Buf[P] or (Integer(Buf[P + 1]) shl 8);
    Inc(P, 2);
  end;

  procedure ReadPal(var Pl: array of TPixel; Count: Integer);
  var
    K: Integer;
  begin
    Need(Count * 3);
    for K := 0 to Count - 1 do
    begin
      Pl[K] := MakePixel(Buf[P], Buf[P + 1], Buf[P + 2]);
      Inc(P, 3);
    end;
  end;

  procedure SkipSubBlocks;
  var
    N: Integer;
  begin
    repeat
      N := U8;
      Need(N);
      Inc(P, N);
    until N = 0;
  end;

begin
  Clear;
  if S.Size - S.Position > MaxInt div 2 then GifError('file too large');
  Len := Integer(S.Size - S.Position);
  if Len < 0 then Len := 0;
  SetLength(Buf, Len);
  if Len > 0 then S.ReadBuffer(Buf[0], Len);
  P := 0;
  Need(13);
  if (Buf[0] <> Ord('G')) or (Buf[1] <> Ord('I')) or (Buf[2] <> Ord('F')) or
    (Buf[3] <> Ord('8')) or not (Buf[4] in [Ord('7'), Ord('9')]) or (Buf[5] <> Ord('a')) then
    GifError('not a GIF file');
  P := 6;
  CW := U16; CH := U16;
  Flags := U8;
  U8; U8; (* background, aspect *)
  if (CW <= 0) or (CH <= 0) or (CW > MaxGifDim) or (CH > MaxGifDim) then
    GifError('invalid canvas size');
  (* refuse canvases that are absurdly large compared with the data *)
  if (Int64(CW) * CH > 16 * 1000 * 1000) and (Int64(CW) * CH > Int64(Len) * 4096) then
    GifError('canvas too large for file');
  HasGPal := (Flags and $80) <> 0;
  GCount := 0;
  if HasGPal then
  begin
    GCount := 2 shl (Flags and 7);
    ReadPal(GPal, GCount);
  end;
  Width := CW; Height := CH;
  LoopCount := 0;
  Transparent := False;
  AnyTrans := False;
  GceDelay := 0; GceTrans := -1; GceDisposal := 0;
  TotalPix := 0;
  Canvas := TRaster.Create(CW, CH);
  try
    while P < Len do
    begin
      C := Buf[P];
      Inc(P);
      if C = $3B then Break
      else if C = $21 then
      begin
        Lbl := U8;
        if Lbl = $F9 then
        begin
          BlkLen := U8;
          Need(BlkLen);
          if BlkLen >= 4 then
          begin
            Flags := Buf[P];
            GceDisposal := (Flags shr 2) and 7;
            GceDelay := Buf[P + 1] or (Integer(Buf[P + 2]) shl 8);
            if (Flags and 1) <> 0 then GceTrans := Buf[P + 3] else GceTrans := -1;
          end;
          Inc(P, BlkLen);
          if BlkLen > 0 then SkipSubBlocks;
        end
        else if Lbl = $FF then
        begin
          BlkLen := U8;
          Need(BlkLen);
          App := '';
          for I := 0 to Min(BlkLen, 11) - 1 do App := App + Chr(Buf[P + I]);
          Inc(P, BlkLen);
          if (BlkLen > 0) and ((App = 'NETSCAPE2.0') or (App = 'ANIMEXTS1.0')) then
          begin
            BlkLen := U8;
            Need(BlkLen);
            if (BlkLen >= 3) and (Buf[P] = 1) then
              LoopCount := Buf[P + 1] or (Integer(Buf[P + 2]) shl 8);
            Inc(P, BlkLen);
            if BlkLen > 0 then SkipSubBlocks;
          end
          else if BlkLen > 0 then
            SkipSubBlocks;
        end
        else
          SkipSubBlocks;
      end
      else if C = $2C then
      begin
        FX := U16; FY := U16; FW := U16; FH := U16;
        Flags := U8;
        Interlaced := (Flags and $40) <> 0;
        if (Flags and $80) <> 0 then
        begin
          LCount := 2 shl (Flags and 7);
          ReadPal(LPal, LCount);
          PalPtr := @LPal[0];
          PalCount := LCount;
        end
        else if HasGPal then
        begin
          PalPtr := @GPal[0];
          PalCount := GCount;
        end
        else
        begin
          (* no palette at all: use a grey ramp *)
          for I := 0 to 255 do LPal[I] := MakePixel(I, I, I);
          PalPtr := @LPal[0];
          PalCount := 256;
        end;
        SetLength(Pal, PalCount);
        for I := 0 to PalCount - 1 do
        begin
          Pal[I] := PalPtr^;
          Inc(PalPtr);
        end;
        MinCode := U8;
        (* join the data sub-blocks *)
        DataLen := 0;
        SetLength(Data, 0);
        repeat
          BlkLen := U8;
          Need(BlkLen);
          if BlkLen > 0 then
          begin
            if DataLen + BlkLen > Length(Data) then
              SetLength(Data, Max(DataLen + BlkLen, Length(Data) * 2 + 1024));
            Move(Buf[P], Data[DataLen], BlkLen);
            Inc(DataLen, BlkLen);
            Inc(P, BlkLen);
          end;
        until BlkLen = 0;
        NPix := FW * FH;
        TotalPix := TotalPix + Int64(CW) * CH;
        if TotalPix > MaxTotalFramePixels then GifError('animation too large');
        if (NPix > 16 * 1000 * 1000) and (Int64(NPix) > Int64(DataLen + 1) * 4096) then
          GifError('frame too large for its data');
        SetLength(Indices, NPix);
        if NPix > 0 then
        begin
          Got := LzwDecode(Data, DataLen, MinCode, Indices, NPix);
          (* short data: fill the rest with the transparent/first index *)
          for I := Got to NPix - 1 do
            if GceTrans >= 0 then Indices[I] := GceTrans else Indices[I] := 0;
        end;
        (* row mapping for interlaced images *)
        SetLength(RowMap, FH);
        if Interlaced then
        begin
          Row := 0;
          for Pass := 0 to 3 do
          begin
            case Pass of
              0: begin Start := 0; Step := 8; end;
              1: begin Start := 4; Step := 8; end;
              2: begin Start := 2; Step := 4; end;
            else
              begin Start := 1; Step := 2; end;
            end;
            Y := Start;
            while Y < FH do
            begin
              RowMap[Row] := Y;
              Inc(Row);
              Inc(Y, Step);
            end;
          end;
        end
        else
          for Y := 0 to FH - 1 do RowMap[Y] := Y;

        Saved := nil;
        try
          if GceDisposal = 3 then Saved := Canvas.Clone;
          (* draw onto the canvas *)
          for Row := 0 to FH - 1 do
          begin
            Y := FY + RowMap[Row];
            if (Y < 0) or (Y >= CH) then Continue;
            for X := 0 to FW - 1 do
            begin
              if FX + X >= CW then Break;
              I := Indices[Row * FW + X];
              if I = GceTrans then Continue;
              Dst := Canvas.PixelPtr(FX + X, Y);
              if I < PalCount then Dst^ := Pal[I] else Dst^ := clBlackPx;
            end;
          end;
          if GceTrans >= 0 then AnyTrans := True;
          NewFrame := AddFrame(Canvas.Clone, GceDelay * 10);
          NewFrame.Disposal := GceDisposal;
          (* disposal for the next frame *)
          if GceDisposal = 2 then
          begin
            for Y := Max(0, FY) to Min(CH, FY + FH) - 1 do
              for X := Max(0, FX) to Min(CW, FX + FW) - 1 do
                Canvas.PixelPtr(X, Y)^ := clTransparentPx;
          end
          else if (GceDisposal = 3) and (Saved <> nil) then
            Canvas.Assign(Saved);
        finally
          Saved.Free;
        end;
        GceDelay := 0; GceTrans := -1; GceDisposal := 0;
      end
      else if C = 0 then
        Continue (* stray padding *)
      else
        GifError('unknown block type');
    end;
  finally
    Canvas.Free;
  end;
  if FrameCount = 0 then GifError('no images in file');
  Width := CW; Height := CH;
  Transparent := AnyTrans;
end;

procedure TGifAnimation.LoadFromFile(const FileName: string);
var
  FS: TFileStream;
begin
  FS := TFileStream.Create(FileName, fmOpenRead or fmShareDenyWrite);
  try
    LoadFromStream(FS);
  finally
    FS.Free;
  end;
end;

(* ---------- AnimationFromObjects ---------- *)

function AnimationFromObjects(Doc: TImgDocument; DelayMs: Integer; KeepBackground: Boolean): TGifAnimation;
var
  I: Integer;
  Obj, Bg: TImgObject;
  R: TRaster;
begin
  Result := TGifAnimation.Create;
  try
    Result.Width := Doc.Width;
    Result.Height := Doc.Height;
    Bg := Doc[0];
    for I := 0 to Doc.Count - 1 do
    begin
      Obj := Doc[I];
      if not Obj.Visible then Continue;
      R := TRaster.Create(Doc.Width, Doc.Height);
      if KeepBackground and (I > 0) and Bg.Visible then
        R.Draw(Bg.Raster, Bg.Left, Bg.Top, Bg.Opacity, bmNormal);
      R.Draw(Obj.Raster, Obj.Left, Obj.Top, Obj.Opacity, Obj.BlendMode);
      Result.AddFrame(R, DelayMs);
    end;
    Result.Transparent := Result.HasTransparentPixels;
  except
    Result.Free;
    raise;
  end;
end;

end.
