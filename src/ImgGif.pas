unit ImgGif;

(*
  FMXPaint - GIF engine.

  - TGifAnimation: frame list with GIF87a/89a decoder and GIF89a encoder.
  - Decoder: reads the stream through a small buffer (the file is never held
    in memory as a whole), handles interlace, local/global palettes, all
    disposal methods (restore-to-previous keeps only the frame rectangle),
    transparency, frames outside the canvas, NETSCAPE/ANIMEXTS loops and
    truncated files (whatever decoded is kept). Corrupt data only ever
    raises EImgFormat. Frame selection (range, every Nth, first only) lets
    very large animations load in a fraction of the memory; GifScan reads
    only the block structure to report frame count, size and memory needs.
  - Encoder: LZW with measured dictionary strategy (eager or deferred
    CLEAR, whichever is smaller), and with Optimize:
      * frames are re-derived as displayed images and re-coded as deltas:
        changed rectangle, unchanged pixels as the transparent index where it
        shortens the LZW strings, disposal chosen per frame (restore to
        background only where later frames need transparency),
      * one global palette, or local palettes for frames the global palette
        represents badly (PaletteMode),
      * Lossy > 0: LZW-guided colour errors (see the lossy section) - perceptual
        Oklab mapping with temporal hold and rate/distortion choice of
        dictionary continuations. Output stays standard GIF89a.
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
    SourceIndex: Integer; (* extra: index of the frame in the file it was loaded from, else -1 *)
    constructor Create(ARaster: TRaster); (* takes ownership *)
    destructor Destroy; override;
  end;

  TGifDither = (gdNone, gdOrdered, gdFloydSteinberg);

  (* Optimize: gpAuto = global palette, local ones for frames it represents
     badly; gpGlobal = one palette; gpLocal = a palette per frame *)
  TGifPaletteMode = (gpAuto, gpGlobal, gpLocal);

  TGifEncodeStats = record
    Bytes: Int64;
    Frames: Integer;
    LocalPalettes: Integer;   (* frames written with their own palette *)
    PaletteColors: Integer;   (* entries of the global palette *)
    ExactColors: Boolean;     (* no colour reduction was needed *)
    PixelsFull: Int64;        (* frames * canvas pixels *)
    PixelsWritten: Int64;     (* pixels inside the written frame rectangles *)
    HoldPixels: Int64;        (* written pixels coded as "unchanged" (transparent index) *)
    LossyFrames: Integer;     (* frames where LZW-guided errors were kept *)
  end;

  (* frame selection for loading *)
  TGifLoadOptions = record
    FirstFrame: Integer;      (* 0-based, default 0 *)
    LastFrame: Integer;       (* inclusive, -1 = to the end *)
    Step: Integer;            (* keep every Step-th frame from FirstFrame, default 1 *)
    MaxFrames: Integer;       (* 0 = no limit, 1 = first selected frame only *)
    MergeDelays: Boolean;     (* a kept frame also gets the delays of the skipped frames after it *)
    MaxTotalPixels: Int64;    (* cap on kept frame pixels (EImgFormat beyond); 0 = default (400 M), < 0 = none *)
  end;

  (* result of GifScan: block structure only, nothing decoded *)
  TGifInfo = record
    Width, Height: Integer;
    FrameCount: Integer;
    LoopCount: Integer;       (* 0 = forever / none given *)
    HasLoop: Boolean;         (* a NETSCAPE/ANIMEXTS block was present *)
    TotalDurationMs: Int64;
    GlobalPalette: Boolean;
    LocalPalettes: Integer;   (* frames with their own palette *)
    Interlaced: Integer;      (* interlaced frames *)
    Transparency: Boolean;    (* any frame uses a transparent index *)
    Truncated: Boolean;       (* data ended before the trailer *)
    FileBytes: Int64;         (* bytes from the start position to the trailer / end *)
    FrameBytes: Int64;        (* memory of one decoded canvas frame (4 bytes / pixel) *)
    DecodedBytes: Int64;      (* estimated memory to load every frame *)
  end;

  TGifAnimation = class
  private
    FFrames: TObjectList;
    FMerge: Boolean;
    FKeptPixels, FMaxPixels: Int64;
    procedure DoLoadFrame(SourceIndex: Integer; Canvas: TRaster; DelayMs, Disposal: Integer;
      var Stop: Boolean);
    procedure SaveLegacy(S: TStream);
    procedure SaveOptimized(S: TStream);
  public
    Width, Height: Integer;
    LoopCount: Integer;   (* 0 = forever *)
    MaxColors: Integer;   (* 2..256, default 256 *)
    Dither: TGifDither;   (* default gdFloydSteinberg *)
    Transparent: Boolean; (* alpha<128 -> transparent index *)
    (* ---- encoder extras (defaults keep the classic output) ---- *)
    Optimize: Boolean;    (* re-code frames as optimised deltas (see unit header) *)
    Lossy: Integer;       (* 0 = exact; 1..200 = LZW-guided colour errors *)
    PaletteMode: TGifPaletteMode;
    (* optional palette to map every frame to (Pal[0] transparent when its
       alpha < 128); empty = build one *)
    GlobalPalette: TPixelDynArray;
    LastStats: TGifEncodeStats;   (* filled by SaveToStream *)
    (* ---- decoder extras ---- *)
    Truncated: Boolean;           (* last load stopped at a premature end *)
    SourceFrameCount: Integer;    (* frames seen in the file by the last load *)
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
    (* extra: loads only the frames Opts selects *)
    procedure LoadFromStreamEx(S: TStream; const Opts: TGifLoadOptions);
    procedure LoadFromFileEx(const FileName: string; const Opts: TGifLoadOptions);
    (* extra: hands the raster of frame Index to the caller (frame keeps an empty one) *)
    function ExtractRaster(Index: Integer): TRaster;
    (* extra: total play time of one loop in milliseconds *)
    function TotalDurationMs: Integer;
    (* extra: True if any frame has a pixel with alpha < 128 *)
    function HasTransparentPixels: Boolean;
  end;

  (* streaming decode: called once per selected frame with the composited
     canvas (owned by the decoder - clone it to keep it). With MergeDelays,
     skipped frames inside the selected range are reported with Canvas = nil
     (only their delay matters). *)
  TGifFrameEvent = procedure(SourceIndex: Integer; Canvas: TRaster; DelayMs,
    Disposal: Integer; var Stop: Boolean) of object;

(* Median-cut quantizer (optionally refined with a few k-means passes).
   Palette has at most MaxColors entries (MaxColors is clamped to 2..256).
   If ReserveTransparent is True, Palette[0] is the transparent entry
   (clTransparentPx), every pixel with alpha < 128 gets index 0, and the
   remaining pixels use Palette[1..]. Otherwise alpha is ignored.
   If the image has no more distinct colours than fit, the mapping is exact
   and no dithering is applied. Indices has Width*Height entries, row-major. *)
procedure QuantizeRaster(Src: TRaster; MaxColors: Integer; Dither: TGifDither;
  out Palette: TPixelDynArray; out Indices: TBytes; ReserveTransparent: Boolean);

(* Maps the rectangle (RX, RY, W, H) of Src onto Pal[First..] with the given
   dithering (ordered dithering is aligned to Src coordinates, so it is
   stable between overlapping delta frames). Idx gets W*H entries. *)
procedure MapToPalette(Src: TRaster; RX, RY, W, H: Integer; const Pal: TPixelDynArray;
  First: Integer; Dither: TGifDither; var Idx: TBytes);

(* Creates an animation where each VISIBLE object of Doc, bottom to top, becomes a frame:
   frame N = background composited with object N (if KeepBackground) else object alone.
   "Background" is Objects[0] and is only used when it is visible; its own
   frame is just the background. Frames are full document size.
   Transparent is set when any frame contains transparent pixels. *)
function AnimationFromObjects(Doc: TImgDocument; DelayMs: Integer; KeepBackground: Boolean): TGifAnimation;

(* ---- load options, scanning, streaming ---- *)
function GifDefaultLoadOptions: TGifLoadOptions;
(* Reads only the block structure from the current position (restored on
   return). False if the data does not start like a GIF. Never raises for
   corrupt data. *)
function GifScan(S: TStream; out Info: TGifInfo): Boolean;
function GifScanFile(const FileName: string; out Info: TGifInfo): Boolean;
(* number of frames Opts keeps out of FrameCount *)
function GifSelectedFrames(FrameCount: Integer; const Opts: TGifLoadOptions): Integer;
(* estimated memory to load the selected frames *)
function GifEstimateLoadBytes(const Info: TGifInfo; const Opts: TGifLoadOptions): Int64;
(* index of the last source frame Opts needs (-1 = all) *)
function GifLastNeededFrame(const Opts: TGifLoadOptions): Integer;
(* Streaming decode from the current position; OnFrame gets every selected
   frame. Info receives what was seen (FrameCount = frames decoded so far).
   Returns the number of frames delivered. *)
function GifDecodeStream(S: TStream; const Opts: TGifLoadOptions; OnFrame: TGifFrameEvent;
  out Info: TGifInfo): Integer;


implementation

const
  MaxGifDim = 30000;
  MaxTotalFramePixels = 400 * 1000 * 1000; (* ~1.6 GB of frames *)


procedure GifError(const Msg: string);
begin
  raise EImgFormat.Create('GIF: ' + Msg);
end;

(* ====================== LZW coder ====================== *)



type
  TGifBuf = record
    Data: TBytes;
    Len: Integer;
  end;

  TLzwClearMode = (lcEager, lcDeferred, lcBest);


(* Codes Count indices as one GIF image data block (code size byte, data
   sub-blocks, terminator) appended to Outp. Returns the bytes appended.
   Flex (may be nil): Flex[i] <> 0 means pixel i may be coded as HoldIdx
   instead of Idx[i]. PreferHold: a new string at a flexible pixel starts
   with HoldIdx (else with Idx[i]). Chosen (may be nil) receives the symbol
   actually coded for each pixel. *)

(* Encoded size only (no output kept); same arguments as LzwEncode *)

(* Decodes LZW data (sub-blocks already joined) into Outp[0..NPix-1].
   Returns the number of pixels produced; corrupt codes end the stream.
   MinCodeSize must be 1..11 (checked by the caller). *)


procedure GifBufReset(var B: TGifBuf);
begin
  B.Len := 0;
end;

procedure GifBufGrow(var B: TGifBuf; Need: Integer);
var
  N: Integer;
begin
  if B.Len + Need <= Length(B.Data) then Exit;
  N := Max(4096, Length(B.Data) * 2);
  while N < B.Len + Need do N := N * 2;
  SetLength(B.Data, N);
end;

procedure GifBufAdd(var B: TGifBuf; V: Byte);
begin
  if B.Len >= Length(B.Data) then GifBufGrow(B, 1);
  B.Data[B.Len] := V;
  Inc(B.Len);
end;

procedure GifBufAddWord(var B: TGifBuf; V: Integer);
begin
  GifBufAdd(B, V and $FF);
  GifBufAdd(B, (V shr 8) and $FF);
end;

procedure GifBufAddStr(var B: TGifBuf; const S: string);
var
  I: Integer;
begin
  for I := 1 to Length(S) do GifBufAdd(B, Byte(Ord(S[I])));
end;

procedure GifBufAddBuf(var B: TGifBuf; const Src: TGifBuf);
begin
  if Src.Len = 0 then Exit;
  GifBufGrow(B, Src.Len);
  Move(Src.Data[0], B.Data[B.Len], Src.Len);
  Inc(B.Len, Src.Len);
end;

(* ---------- encoder ---------- *)

const
  HashBits = 14;
  HashSize = 1 shl HashBits;
  HashMask = HashSize - 1;
  LookAhead = 24;
  (* deferred mode: window of pixels used to measure the output rate *)
  RateWindow = 2048;

type
  TLzwDict = record
    Keys: array[0..HashSize - 1] of Integer;   (* (prefix shl 8) or symbol *)
    Codes: array[0..HashSize - 1] of Word;
    Stamp: array[0..HashSize - 1] of Integer;
    Gen: Integer;
  end;
  PLzwDict = ^TLzwDict;

  TLzwState = record
    Dict: PLzwDict;
    Outp: ^TGifBuf;
    Counting: Boolean;
    Bytes: Integer;
    Block: array[0..254] of Byte;
    BlockLen: Integer;
    BitBuf: Cardinal;
    BitCount: Integer;
    CodeSize, NextCode, ClearCode, EOICode, MinCodeSize: Integer;
    Frozen: Boolean;
  end;

function DictFind(D: PLzwDict; Prefix, Sym: Integer): Integer; inline;
var
  K, H: Integer;
begin
  K := (Prefix shl 8) or Sym;
  H := Integer(((Cardinal(K) * Cardinal(2654435761)) and $FFFFFFFF) shr (32 - HashBits));
  while D^.Stamp[H] = D^.Gen do
  begin
    if D^.Keys[H] = K then Exit(D^.Codes[H]);
    H := (H + 1) and HashMask;
  end;
  Result := -1;
end;

procedure DictAdd(D: PLzwDict; Prefix, Sym, Code: Integer); inline;
var
  K, H: Integer;
begin
  K := (Prefix shl 8) or Sym;
  H := Integer(((Cardinal(K) * Cardinal(2654435761)) and $FFFFFFFF) shr (32 - HashBits));
  while D^.Stamp[H] = D^.Gen do H := (H + 1) and HashMask;
  D^.Stamp[H] := D^.Gen;
  D^.Keys[H] := K;
  D^.Codes[H] := Code;
end;

procedure StFlushBlock(var St: TLzwState);
var
  K: Integer;
begin
  if St.BlockLen = 0 then Exit;
  Inc(St.Bytes, St.BlockLen + 1);
  if not St.Counting then
  begin
    GifBufGrow(St.Outp^, St.BlockLen + 1);
    St.Outp^.Data[St.Outp^.Len] := St.BlockLen;
    for K := 0 to St.BlockLen - 1 do
      St.Outp^.Data[St.Outp^.Len + 1 + K] := St.Block[K];
    Inc(St.Outp^.Len, St.BlockLen + 1);
  end;
  St.BlockLen := 0;
end;

procedure StEmit(var St: TLzwState; Code: Integer);
begin
  St.BitBuf := St.BitBuf or (Cardinal(Code) shl St.BitCount);
  Inc(St.BitCount, St.CodeSize);
  while St.BitCount >= 8 do
  begin
    St.Block[St.BlockLen] := St.BitBuf and $FF;
    Inc(St.BlockLen);
    if St.BlockLen = 255 then StFlushBlock(St);
    St.BitBuf := St.BitBuf shr 8;
    Dec(St.BitCount, 8);
  end;
end;

procedure StReset(var St: TLzwState);
begin
  Inc(St.Dict^.Gen);
  St.NextCode := St.EOICode + 1;
  St.CodeSize := St.MinCodeSize + 1;
  St.Frozen := False;
end;

(* bits written so far *)
function StBits(const St: TLzwState): Int64; inline;
begin
  Result := Int64(St.Bytes) * 8 + Int64(St.BlockLen) * 8 + St.BitCount;
end;

function DoEncode(Idx, Flex: PByte; Count, MinCodeSize, HoldIdx: Integer;
  Deferred, PreferHold: Boolean; Counting: Boolean; var Outp: TGifBuf;
  Chosen: PByte; D: PLzwDict): Integer;
var
  St: TLzwState;
  Prefix, I, C, Alt, Code, LenA, LenB, NewSym: Integer;
  IsFlex: Boolean;
  WinStart: Integer;
  WinBits0: Int64;
  BaseRate, CurRate: Double;
  Start0: Integer;

  procedure SetChosen(K, V: Integer);
  begin
    if Chosen <> nil then PByte(PAnsiChar(Chosen) + K)^ := V;
  end;

  (* how many further pixels after K extend from Code greedily *)
  function Follow(Code, K: Integer): Integer;
  var
    J, Nx: Integer;
  begin
    Result := 0;
    J := K + 1;
    while (J < Count) and (Result < LookAhead) do
    begin
      Nx := DictFind(D, Code, PByte(PAnsiChar(Idx) + (J))^);
      if (Nx < 0) and ((Flex <> nil) and (PByte(PAnsiChar(Flex) + (J))^ <> 0)) then Nx := DictFind(D, Code, HoldIdx);
      if Nx < 0 then Break;
      Code := Nx;
      Inc(Result);
      Inc(J);
    end;
  end;

begin
  St.Dict := D;
  St.Outp := @Outp;
  St.Counting := Counting;
  St.Bytes := 0;
  St.BlockLen := 0;
  St.BitBuf := 0;
  St.BitCount := 0;
  St.MinCodeSize := MinCodeSize;
  St.ClearCode := 1 shl MinCodeSize;
  St.EOICode := St.ClearCode + 1;
  Start0 := Outp.Len;
  if not Counting then GifBufAdd(Outp, MinCodeSize);
  Inc(St.Bytes);
  StReset(St);
  StEmit(St, St.ClearCode);
  BaseRate := 0;
  WinStart := 0;
  WinBits0 := 0;
  if Count > 0 then
  begin
    C := PByte(PAnsiChar(Idx) + (0))^;
    if ((Flex <> nil) and (PByte(PAnsiChar(Flex) + (0))^ <> 0)) and PreferHold then C := HoldIdx;
    Prefix := C;
    SetChosen(0, C);
    for I := 1 to Count - 1 do
    begin
      C := PByte(PAnsiChar(Idx) + (I))^;
      IsFlex := ((Flex <> nil) and (PByte(PAnsiChar(Flex) + (I))^ <> 0)) and (C <> HoldIdx);
      Code := DictFind(D, Prefix, C);
      if IsFlex then
      begin
        Alt := DictFind(D, Prefix, HoldIdx);
        if (Code >= 0) and (Alt >= 0) then
        begin
          LenA := Follow(Code, I);
          LenB := Follow(Alt, I);
          if (LenB > LenA) or ((LenB = LenA) and PreferHold) then
          begin
            Code := Alt;
            C := HoldIdx;
          end;
        end
        else if Alt >= 0 then
        begin
          Code := Alt;
          C := HoldIdx;
        end;
      end;
      if Code >= 0 then
      begin
        Prefix := Code;
        SetChosen(I, C);
        Continue;
      end;
      (* no continuation: emit the string, start a new one *)
      StEmit(St, Prefix);
      NewSym := C;
      if IsFlex then
      begin
        (* start the new string with whichever symbol matches further *)
        LenA := Follow(C, I);
        LenB := Follow(HoldIdx, I);
        if (LenB > LenA) or ((LenB = LenA) and PreferHold) then NewSym := HoldIdx;
      end;
      if not St.Frozen then
      begin
        if (St.NextCode >= (1 shl St.CodeSize)) and (St.CodeSize < 12) then Inc(St.CodeSize);
        if St.NextCode < 4096 then
        begin
          DictAdd(D, Prefix, NewSym, St.NextCode);
          Inc(St.NextCode);
        end
        else if Deferred then
        begin
          St.Frozen := True;
          WinStart := I;
          WinBits0 := StBits(St);
          BaseRate := 0;
        end
        else
        begin
          StEmit(St, St.ClearCode);
          StReset(St);
        end;
      end
      else
      begin
        (* frozen table: measure bits per pixel over windows; clear when the
           rate is clearly worse than right after the table filled *)
        if I - WinStart >= RateWindow then
        begin
          CurRate := (StBits(St) - WinBits0) / (I - WinStart);
          if BaseRate = 0 then BaseRate := CurRate
          else if CurRate > BaseRate * 1.12 + 0.05 then
          begin
            StEmit(St, St.ClearCode);
            StReset(St);
          end;
          WinStart := I;
          WinBits0 := StBits(St);
        end;
      end;
      Prefix := NewSym;
      SetChosen(I, NewSym);
    end;
    StEmit(St, Prefix);
    if not St.Frozen then
      if (St.NextCode >= (1 shl St.CodeSize)) and (St.CodeSize < 12) then Inc(St.CodeSize);
  end;
  StEmit(St, St.EOICode);
  if St.BitCount > 0 then
  begin
    St.Block[St.BlockLen] := St.BitBuf and $FF;
    Inc(St.BlockLen);
    St.BitCount := 0;
  end;
  StFlushBlock(St);
  if not Counting then GifBufAdd(Outp, 0);
  Inc(St.Bytes);
  if Counting then Result := St.Bytes else Result := Outp.Len - Start0;
end;

function NewDict: PLzwDict;
begin
  New(Result);
  FillChar(Result^.Stamp, SizeOf(Result^.Stamp), 0);
  Result^.Gen := 0;
end;

function LzwEncodedSize(Idx, Flex: PByte; Count, MinCodeSize, HoldIdx: Integer;
  Mode: TLzwClearMode; PreferHold: Boolean): Integer;
var
  D: PLzwDict;
  Dummy: TGifBuf;
  A: Integer;
begin
  if (HoldIdx < 0) or (HoldIdx > 255) then Flex := nil;
  D := NewDict;
  try
    Dummy.Len := 0;
    if Mode = lcBest then
    begin
      Result := DoEncode(Idx, Flex, Count, MinCodeSize, HoldIdx, False, PreferHold, True, Dummy, nil, D);
      A := DoEncode(Idx, Flex, Count, MinCodeSize, HoldIdx, True, PreferHold, True, Dummy, nil, D);
      if A < Result then Result := A;
    end
    else
      Result := DoEncode(Idx, Flex, Count, MinCodeSize, HoldIdx, Mode = lcDeferred, PreferHold,
        True, Dummy, nil, D);
  finally
    Dispose(D);
  end;
end;

function LzwEncode(Idx, Flex: PByte; Count, MinCodeSize, HoldIdx: Integer;
  Mode: TLzwClearMode; PreferHold: Boolean; var Outp: TGifBuf; Chosen: PByte): Integer;
var
  D: PLzwDict;
  Dummy: TGifBuf;
  Deferred: Boolean;
begin
  if (HoldIdx < 0) or (HoldIdx > 255) then Flex := nil;
  D := NewDict;
  try
    Deferred := Mode = lcDeferred;
    if Mode = lcBest then
    begin
      Dummy.Len := 0;
      Deferred := DoEncode(Idx, Flex, Count, MinCodeSize, HoldIdx, True, PreferHold, True, Dummy, nil, D) <
        DoEncode(Idx, Flex, Count, MinCodeSize, HoldIdx, False, PreferHold, True, Dummy, nil, D);
    end;
    Result := DoEncode(Idx, Flex, Count, MinCodeSize, HoldIdx, Deferred, PreferHold, False, Outp, Chosen, D);
  finally
    Dispose(D);
  end;
end;

(* ---------- decoder ---------- *)

function LzwDecode(Data: PByte; DataLen, MinCodeSize: Integer;
  Outp: PByte; NPix: Integer): Integer;
var
  Prefix: array[0..4095] of Integer;
  Suffix: array[0..4095] of Byte;
  Stack: array[0..4096] of Byte;
  SP, ClearCode, EOICode, NextCode, CodeSize, CodeMask: Integer;
  Pos, BitCount, Code, InCode, Prev, C, I: Integer;
  BitBuf: Cardinal;
  FirstCh: Byte;
  Src, Dst: PByte;
begin
  Result := 0;
  if (MinCodeSize < 1) or (MinCodeSize > 11) or (NPix <= 0) then Exit;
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
  Src := Data;
  Dst := Outp;
  while Result < NPix do
  begin
    while BitCount < CodeSize do
    begin
      if Pos >= DataLen then Exit;
      BitBuf := BitBuf or (Cardinal(Src^) shl BitCount);
      Inc(Src);
      Inc(Pos);
      Inc(BitCount, 8);
    end;
    Code := BitBuf and Cardinal(CodeMask);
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
      Dst^ := Suffix[Code];
      Inc(Dst);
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
    if C < 0 then Exit;
    FirstCh := Suffix[C];
    Stack[SP] := FirstCh; Inc(SP);
    while (SP > 0) and (Result < NPix) do
    begin
      Dec(SP);
      Dst^ := Stack[SP];
      Inc(Dst);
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


(* ====================== lossy coding (Oklab, RDO) ====================== *)

(*
  Lossy frames: "LZW-guided colour errors".

  The idea follows the Supergif encoder (Jordan Fulghum, 2026, MIT licence):
  instead of picking the nearest palette colour first and compressing
  afterwards, the colour chosen for a pixel may depend on what the LZW
  dictionary can already code cheaply. This is an independent Object Pascal
  implementation of that idea:

  1. LossyMapFrame - perceptual mapping of a frame rectangle in Oklab
     (squared distance, 1 unit = 0.01 Oklab): error diffusion (serpentine,
     small clamped errors) or a position-stable ordered pattern; activity
     masking (smooth areas: full diffusion and a low bit price, textured
     areas: a higher price); temporal hold - a pixel keeps the colour the
     decoder already shows (coded as the transparent index) when the source
     did not change, or when that colour is within a temporal penalty of the
     best new one. This removes flicker and makes long LZW runs.
  2. RdoRefine - walks the live LZW dictionary the way the coder will. At
     every pixel the cost of ending the current string (one code of the
     current width, priced Lambda x bits x the pixel's bit weight) is weighed
     against the extra distortion of continuing it with one of the existing
     extensions of the prefix; the cheaper choice wins. Pixels that must stay
     as shown (unchanged or transparent) may only take the hold symbol or the
     exact canvas colour.
  3. The caller keeps the refined symbols only when the bytes saved pay for
     the distortion added (frame-level rate/distortion check).
*)



type
  TLab = record
    L, A, B: Single;
  end;
  TLabArray = array of TLab;

  TRdoTarget = record
    X: TLab;           (* colour wanted (after diffusion) *)
    Penalty: Single;   (* extra cost of changing the shown colour *)
    Weight: Single;    (* bit price weight (activity masking) *)
  end;
  TRdoTargetArray = array of TRdoTarget;

  (* pixel kinds for RdoRefine *)
const
  rkFree = 0;      (* any symbol *)
  rkHold = 1;      (* must keep showing the canvas colour *)
  rkClear = 2;     (* must be the transparent / hold symbol *)

type
  (* nearest palette colour in Oklab with a cache *)
  TLabNearest = class
  private
    FLab: TLabArray;       (* sorted by L *)
    FIdx: array of Integer;
    FCount: Integer;
    FCacheKey: array of Integer;
    FCacheIdx: array of Integer;
  public
    constructor Create(const Pal: TPixelDynArray; First: Integer);
    function Nearest(const X: TLab; out D: Single): Integer;
  end;


(* Maps the rectangle (RX, RY, W, H) of the display frame Src (full canvas,
   alpha < 128 = transparent).
   Canvas: what the decoder shows before this frame (palette colours, alpha
   < 128 = nothing shown); Truth: the source colours the canvas pixels stand
   for (same size, may be nil). Pal/First: palette and first opaque entry;
   HoldIdx: transparent index (-1 = none). Rate: lossy strength (> 0).
   DitherMode: 0 none, 1 ordered, 2 diffusion.
   Outputs, one entry per rectangle pixel: Sym (initial symbols), Kind,
   Targets, OldLab/OldValid (canvas colour). *)

(* Refines Sym in place (see unit header). Returns the distortion added. *)

(* Sum of the distortion of Sym against Targets (for frame decisions) *)


var
  GLinLut: array[0..255] of Single;
  GLabKey: array[0..262143] of Integer;
  GLabVal: array[0..262143] of TLab;
  GLabInit: Boolean = False;

const
  CbrtN = 4096;
var
  GCbrt: array[0..CbrtN + 1] of Single;   (* cbrt((i/N)^2) *)

procedure InitLuts;
var
  I: Integer;
  V: Double;
begin
  for I := 0 to 255 do
  begin
    V := I / 255;
    if V <= 0.04045 then V := V / 12.92
    else V := Power((V + 0.055) / 1.055, 2.4);
    GLinLut[I] := V;
  end;
  for I := 0 to High(GLabKey) do GLabKey[I] := -1;
  for I := 0 to CbrtN + 1 do GCbrt[I] := Power(Sqr(I / CbrtN), 1 / 3);
  GLabInit := True;
end;

(* cube root of X in [0, 1] via sqrt and a table (error far below 0.01 Oklab) *)
function CubeRoot(X: Double): Double; inline;
var
  T: Double;
  I: Integer;
begin
  if X <= 0 then Exit(0);
  if X >= 1 then Exit(Exp(Ln(X) / 3));
  T := Sqrt(X) * CbrtN;
  I := Trunc(T);
  T := T - I;
  Result := GCbrt[I] + (GCbrt[I + 1] - GCbrt[I]) * T;
end;

function ComputeLab(R, G, B: Integer): TLab;
var
  LR, LG, LB, L, M, S: Double;
begin
  LR := GLinLut[R]; LG := GLinLut[G]; LB := GLinLut[B];
  (* Ottosson's Oklab, linear sRGB -> LMS -> cube root -> Lab *)
  L := CubeRoot(0.4122214708 * LR + 0.5363325363 * LG + 0.0514459929 * LB);
  M := CubeRoot(0.2119034982 * LR + 0.6806995451 * LG + 0.1073969566 * LB);
  S := CubeRoot(0.0883024619 * LR + 0.2817188376 * LG + 0.6299787005 * LB);
  Result.L := 100 * (0.2104542553 * L + 0.7936177850 * M - 0.0040720468 * S);
  Result.A := 100 * (1.9779984951 * L - 2.4285922050 * M + 0.4505937099 * S);
  Result.B := 100 * (0.0259040371 * L + 0.7827717662 * M - 0.8086757660 * S);
end;

function RgbToLab(R, G, B: Integer): TLab;
var
  Key, H: Integer;
begin
  if not GLabInit then InitLuts;
  Key := (R shl 16) or (G shl 8) or B;
  H := (Key xor (Key shr 13) xor (Key shr 5)) and 262143;
  if GLabKey[H] = Key then Exit(GLabVal[H]);
  Result := ComputeLab(R, G, B);
  GLabKey[H] := Key;
  GLabVal[H] := Result;
end;

function LabDist(const X, Y: TLab): Single; inline;
begin
  Result := Sqr(X.L - Y.L) + Sqr(X.A - Y.A) + Sqr(X.B - Y.B);
end;

function PaletteToLab(const Pal: TPixelDynArray): TLabArray;
var
  I: Integer;
begin
  SetLength(Result, Length(Pal));
  for I := 0 to High(Pal) do Result[I] := RgbToLab(Pal[I].R, Pal[I].G, Pal[I].B);
end;

(* ---------- TLabNearest ---------- *)

const
  NearCacheSize = 65536;

constructor TLabNearest.Create(const Pal: TPixelDynArray; First: Integer);
var
  I, J, N, TI: Integer;
  T: TLab;
begin
  inherited Create;
  N := Max(0, Length(Pal) - First);
  FCount := N;
  SetLength(FLab, N);
  SetLength(FIdx, N);
  for I := 0 to N - 1 do
  begin
    FLab[I] := RgbToLab(Pal[First + I].R, Pal[First + I].G, Pal[First + I].B);
    FIdx[I] := First + I;
  end;
  (* insertion sort by L (N <= 256) *)
  for I := 1 to N - 1 do
  begin
    T := FLab[I]; TI := FIdx[I];
    J := I - 1;
    while (J >= 0) and (FLab[J].L > T.L) do
    begin
      FLab[J + 1] := FLab[J];
      FIdx[J + 1] := FIdx[J];
      Dec(J);
    end;
    FLab[J + 1] := T;
    FIdx[J + 1] := TI;
  end;
  SetLength(FCacheKey, NearCacheSize);
  SetLength(FCacheIdx, NearCacheSize);
  for I := 0 to NearCacheSize - 1 do FCacheKey[I] := -1;
end;

function TLabNearest.Nearest(const X: TLab; out D: Single): Integer;
var
  Key, H, Lo, Hi, Mid, I, Best: Integer;
  BD, Dl, Dd: Single;
  QL, QA, QB: Integer;
begin
  if FCount = 0 then
  begin
    D := 0;
    Exit(0);
  end;
  QL := EnsureRange(Round(X.L * 2), 0, 255);
  QA := EnsureRange(Round(X.A * 2) + 128, 0, 255);
  QB := EnsureRange(Round(X.B * 2) + 128, 0, 255);
  Key := (QL shl 16) or (QA shl 8) or QB;
  H := (Key xor (Key shr 13) xor (Key shr 5)) and (NearCacheSize - 1);
  if FCacheKey[H] = Key then
  begin
    Best := FCacheIdx[H];
    D := LabDist(X, FLab[Best]);
    Exit(FIdx[Best]);
  end;
  (* binary search on L *)
  Lo := 0; Hi := FCount - 1;
  while Lo < Hi do
  begin
    Mid := (Lo + Hi) div 2;
    if FLab[Mid].L < X.L then Lo := Mid + 1 else Hi := Mid;
  end;
  Best := Lo;
  BD := LabDist(X, FLab[Lo]);
  I := Lo + 1;
  while I < FCount do
  begin
    Dl := Sqr(FLab[I].L - X.L);
    if Dl >= BD then Break;
    Dd := LabDist(X, FLab[I]);
    if Dd < BD then begin BD := Dd; Best := I; end;
    Inc(I);
  end;
  I := Lo - 1;
  while I >= 0 do
  begin
    Dl := Sqr(FLab[I].L - X.L);
    if Dl >= BD then Break;
    Dd := LabDist(X, FLab[I]);
    if Dd < BD then begin BD := Dd; Best := I; end;
    Dec(I);
  end;
  D := BD;
  Result := FIdx[Best];
  FCacheKey[H] := Key;
  FCacheIdx[H] := Best;
end;

(* ---------- stage 1: mapping ---------- *)

const
  Bayer4: array[0..3, 0..3] of Integer = (
    (0, 8, 2, 10), (12, 4, 14, 6), (3, 11, 1, 9), (15, 7, 13, 5));

procedure LossyMapFrame(Src, Canvas, Truth: TRaster; RX, RY, W, H: Integer;
  const Pal: TPixelDynArray; const PalLab: TLabArray; Near: TLabNearest;
  First, HoldIdx: Integer; Rate: Single; DitherMode: Integer;
  var Sym, Kind: TBytes; var Targets: TRdoTargetArray; var OldLab: TLabArray;
  var OldValid: TBytes);
type
  TErrRow = array of TLab;
var
  X, Y, I, K, Idx, XX, Th: Integer;
  RowLab: array[0..2] of TErrRow;  (* source Lab of rows y-1, y, y+1 *)
  ErrCur, ErrNext, ErrTmp: TErrRow;
  P, Q: PPixel;
  Pt, Xt, Old, Chosen: TLab;
  OldOk, HoldOk, Rev: Boolean;
  Activity, Strength, Change, Penalty, OldErr, D, Bound: Single;
  Pr: TPixel;

  procedure LoadRow(Slot, YY: Integer);
  var
    J: Integer;
    S: PPixel;
  begin
    YY := EnsureRange(YY, 0, H - 1);
    S := Src.PixelPtr(RX, RY + YY);
    for J := 0 to W - 1 do
    begin
      RowLab[Slot][J] := RgbToLab(S^.R, S^.G, S^.B);
      Inc(S);
    end;
  end;

  function Clamp3(V: Single): Single; inline;
  begin
    if V > 3 then Result := 3 else if V < -3 then Result := -3 else Result := V;
  end;

var
  Ev: TLab;
  Dir: Integer;
begin
  K := W * H;
  SetLength(Sym, K);
  SetLength(Kind, K);
  SetLength(Targets, K);
  SetLength(OldLab, K);
  SetLength(OldValid, K);
  if K = 0 then Exit;
  HoldOk := (HoldIdx >= 0) and (HoldIdx <= 255);
  for I := 0 to 2 do SetLength(RowLab[I], W);
  SetLength(ErrCur, W);
  SetLength(ErrNext, W);
  for X := 0 to W - 1 do
  begin
    ErrCur[X].L := 0; ErrCur[X].A := 0; ErrCur[X].B := 0;
  end;
  LoadRow(0, -1);
  LoadRow(1, 0);
  LoadRow(2, 1);
  for Y := 0 to H - 1 do
  begin
    if Y > 0 then
    begin
      ErrTmp := RowLab[0]; RowLab[0] := RowLab[1]; RowLab[1] := RowLab[2]; RowLab[2] := ErrTmp;
      LoadRow(2, Y + 1);
    end;
    for X := 0 to W - 1 do
    begin
      ErrNext[X].L := 0; ErrNext[X].A := 0; ErrNext[X].B := 0;
    end;
    Rev := (DitherMode = 2) and Odd(Y);
    if Rev then Dir := -1 else Dir := 1;
    for XX := 0 to W - 1 do
    begin
      if Rev then X := W - 1 - XX else X := XX;
      I := Y * W + X;
      P := Src.PixelPtr(RX + X, RY + Y);
      Q := Canvas.PixelPtr(RX + X, RY + Y);
      OldOk := HoldOk and (Q^.A >= 128);
      OldValid[I] := Ord(Q^.A >= 128);
      if Q^.A >= 128 then Old := RgbToLab(Q^.R, Q^.G, Q^.B)
      else begin Old.L := 0; Old.A := 0; Old.B := 0; end;
      OldLab[I] := Old;
      Targets[I].Penalty := 0;
      Targets[I].Weight := 1;
      if P^.A < 128 then
      begin
        Sym[I] := Max(0, HoldIdx);
        Kind[I] := rkClear;
        Targets[I].X := Old;
        Continue;
      end;
      Pt := RowLab[1][X];
      (* unchanged source pixel that is shown already: hold it *)
      if OldOk and (Truth <> nil) then
      begin
        Pr := Truth.PixelPtr(RX + X, RY + Y)^;
        if (Pr.A >= 128) and (Pr.R = P^.R) and (Pr.G = P^.G) and (Pr.B = P^.B) then
        begin
          Sym[I] := HoldIdx;
          Kind[I] := rkHold;
          Targets[I].X := Pt;
          Continue;
        end;
      end;
      (* activity: squared distances to the 4 neighbours *)
      Activity := LabDist(Pt, RowLab[0][X]) + LabDist(Pt, RowLab[2][X]) +
        LabDist(Pt, RowLab[1][Max(0, X - 1)]) + LabDist(Pt, RowLab[1][Min(W - 1, X + 1)]);
      Strength := 0.98 * Max(0, 1 - Activity / 3);
      case DitherMode of
        1:
          begin
            Th := (Bayer4[(RY + Y) and 3, (RX + X) and 3] - 8) * 2;
            Xt := RgbToLab(Clamp255(P^.R + Th), Clamp255(P^.G + Th), Clamp255(P^.B + Th));
          end;
        2:
          begin
            Xt.L := Pt.L + Strength * ErrCur[X].L;
            Xt.A := Pt.A + Strength * ErrCur[X].A;
            Xt.B := Pt.B + Strength * ErrCur[X].B;
          end;
      else
        Xt := Pt;
      end;
      if (Truth <> nil) and OldOk then
      begin
        Pr := Truth.PixelPtr(RX + X, RY + Y)^;
        if Pr.A >= 128 then Change := LabDist(Pt, RgbToLab(Pr.R, Pr.G, Pr.B))
        else Change := 100;
      end
      else
        Change := 100;
      Penalty := Rate * (0.75 + 2 / (1 + Change * 4));
      Idx := -1;
      if OldOk then
      begin
        OldErr := LabDist(Xt, Old);
        Bound := Penalty - Min(0.5 * Penalty, 0.24 * Change / (1 + Change));
        if OldErr <= Bound then Idx := HoldIdx;
      end
      else
        OldErr := MaxSingle;
      if Idx < 0 then
      begin
        Idx := Near.Nearest(Xt, D);
        if OldOk and (OldErr <= D + Penalty) then Idx := HoldIdx;
      end;
      Sym[I] := Idx;
      Kind[I] := rkFree;
      Targets[I].X := Xt;
      Targets[I].Penalty := Penalty;
      Targets[I].Weight := 1 - 0.9 * Strength;
      if DitherMode = 2 then
      begin
        if Idx = HoldIdx then Chosen := Old else Chosen := PalLab[Idx];
        Ev.L := Clamp3(Xt.L - Chosen.L) / 16;
        Ev.A := Clamp3(Xt.A - Chosen.A) / 16;
        Ev.B := Clamp3(Xt.B - Chosen.B) / 16;
        K := X + Dir;
        if (K >= 0) and (K < W) then
        begin
          ErrCur[K].L := ErrCur[K].L + Ev.L * 7;
          ErrCur[K].A := ErrCur[K].A + Ev.A * 7;
          ErrCur[K].B := ErrCur[K].B + Ev.B * 7;
          ErrNext[K].L := ErrNext[K].L + Ev.L;
          ErrNext[K].A := ErrNext[K].A + Ev.A;
          ErrNext[K].B := ErrNext[K].B + Ev.B;
        end;
        K := X - Dir;
        if (K >= 0) and (K < W) then
        begin
          ErrNext[K].L := ErrNext[K].L + Ev.L * 3;
          ErrNext[K].A := ErrNext[K].A + Ev.A * 3;
          ErrNext[K].B := ErrNext[K].B + Ev.B * 3;
        end;
        ErrNext[X].L := ErrNext[X].L + Ev.L * 5;
        ErrNext[X].A := ErrNext[X].A + Ev.A * 5;
        ErrNext[X].B := ErrNext[X].B + Ev.B * 5;
      end;
    end;
    ErrTmp := ErrCur; ErrCur := ErrNext; ErrNext := ErrTmp;
  end;
end;

(* ---------- stage 2: RDO over the live dictionary ---------- *)

function SymCost(C, K: Integer; Kd: Byte; HoldIdx: Integer; const Targets: TRdoTargetArray;
  const OldLab: TLabArray; const OldValid: TBytes; const PalLab: TLabArray): Single; inline;
var
  Col: TLab;
  Same: Boolean;
begin
  if Kd = rkClear then
  begin
    if C = HoldIdx then Exit(0) else Exit(MaxSingle);
  end;
  if C = HoldIdx then
  begin
    if OldValid[K] = 0 then Exit(MaxSingle);
    Col := OldLab[K];
    Same := True;
  end
  else
  begin
    if C >= Length(PalLab) then Exit(MaxSingle);
    Col := PalLab[C];
    Same := (OldValid[K] <> 0) and (Col.L = OldLab[K].L) and (Col.A = OldLab[K].A) and (Col.B = OldLab[K].B);
  end;
  if Kd = rkHold then
  begin
    if Same then Exit(0) else Exit(MaxSingle);
  end;
  Result := LabDist(Targets[K].X, Col);
  if not Same then Result := Result + Targets[K].Penalty;
end;

function SymDistortion(const Sym, Kind: TBytes; Count, HoldIdx: Integer;
  const Targets: TRdoTargetArray; const OldLab: TLabArray; const OldValid: TBytes;
  const PalLab: TLabArray): Double;
var
  I: Integer;
  C: Single;
begin
  Result := 0;
  for I := 0 to Count - 1 do
  begin
    C := SymCost(Sym[I], I, Kind[I], HoldIdx, Targets, OldLab, OldValid, PalLab);
    if C < 1e30 then Result := Result + C;
  end;
end;

function RdoRefine(var Sym: TBytes; const Kind: TBytes; Count, HoldIdx,
  MinCodeSize: Integer; const Targets: TRdoTargetArray; const OldLab: TLabArray;
  const OldValid: TBytes; const PalLab: TLabArray; Lambda: Single): Single;
const
  Inf = 1e30;
var
  Children, HoldChild, Sibling: array[0..4095] of Word;
  LinkSym: array[0..4095] of Byte;
  NextCode, Width, Prefix, I, V, Child, Winner, FirstCode, NPal, C: Integer;
  D0, Best, D, Bits, TL, TA, TB, OL, OA, OB, Pen: Single;
  Kd: Byte;
  OldOk: Boolean;

  (* cost of showing symbol C at the current pixel (see unit notes) *)
  function Cost(C: Integer): Single;
  var
    CL, CA, CB: Single;
    Same: Boolean;
  begin
    if Kd = rkClear then
    begin
      if C = HoldIdx then Exit(0) else Exit(Inf);
    end;
    if C = HoldIdx then
    begin
      if not OldOk then Exit(Inf);
      CL := OL; CA := OA; CB := OB;
      Same := True;
    end
    else
    begin
      if C >= NPal then Exit(Inf);
      CL := PalLab[C].L; CA := PalLab[C].A; CB := PalLab[C].B;
      Same := OldOk and (CL = OL) and (CA = OA) and (CB = OB);
    end;
    if Kd = rkHold then
    begin
      if Same then Exit(0) else Exit(Inf);
    end;
    Result := Sqr(TL - CL) + Sqr(TA - CA) + Sqr(TB - CB);
    if not Same then Result := Result + Pen;
  end;

begin
  Result := 0;
  if Count <= 0 then Exit;
  NPal := Length(PalLab);
  FirstCode := (1 shl MinCodeSize) + 2;
  FillChar(Children, SizeOf(Children), 0);
  FillChar(HoldChild, SizeOf(HoldChild), 0);
  FillChar(Sibling, SizeOf(Sibling), 0);
  FillChar(LinkSym, SizeOf(LinkSym), 0);
  NextCode := FirstCode;
  Width := MinCodeSize + 1;
  Prefix := Sym[0];
  for I := 1 to Count - 1 do
  begin
    V := Sym[I];
    Kd := Kind[I];
    (* a hold that can extend with the hold symbol: free *)
    if (V = HoldIdx) and (Kd <> rkFree) and (HoldIdx >= 0) and (HoldChild[Prefix] <> 0) then
    begin
      Prefix := HoldChild[Prefix];
      Continue;
    end;
    TL := Targets[I].X.L; TA := Targets[I].X.A; TB := Targets[I].X.B;
    Pen := Targets[I].Penalty;
    OldOk := OldValid[I] <> 0;
    OL := OldLab[I].L; OA := OldLab[I].A; OB := OldLab[I].B;
    D0 := Cost(V);
    if NextCode >= 4096 then Bits := 24 else Bits := Width;
    if D0 >= Inf then Best := Inf
    else Best := D0 + Targets[I].Weight * Lambda * Bits;
    Winner := 0;
    Child := Children[Prefix];
    while Child <> 0 do
    begin
      C := LinkSym[Child];
      if C <> V then
      begin
        D := Cost(C);
        if D < Best then
        begin
          Best := D;
          Winner := Child;
          if D <= D0 then Break;
        end;
      end
      else
      begin
        (* the wanted symbol itself continues the string *)
        Best := D0;
        Winner := Child;
        Break;
      end;
      Child := Sibling[Child];
    end;
    if Winner <> 0 then
    begin
      Sym[I] := LinkSym[Winner];
      if D0 < Inf then Result := Result + (Best - D0);
      Prefix := Winner;
      Continue;
    end;
    (* emit Prefix; dictionary grows by (Prefix, V) *)
    if NextCode >= 4096 then
    begin
      FillChar(Children, SizeOf(Children), 0);
      FillChar(HoldChild, SizeOf(HoldChild), 0);
      NextCode := FirstCode;
      Width := MinCodeSize + 1;
    end
    else
    begin
      if (NextCode >= (1 shl Width)) and (Width < 12) then Inc(Width);
      LinkSym[NextCode] := V;
      Sibling[NextCode] := Children[Prefix];
      Children[Prefix] := NextCode;
      if V = HoldIdx then HoldChild[Prefix] := NextCode;
      Inc(NextCode);
    end;
    Prefix := V;
  end;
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

type
  (* nearest palette entry (weights 3/4/2): the RGB cube is cut into 16^3
     cells; each cell lazily gets the list of entries that can be nearest
     for some colour inside it. Plus a direct-mapped cache. *)
  TPalSearch = record
    PR, PG, PB, PIdx: array of Integer;
    Count: Integer;
    CellStart, CellLen: array of Integer;   (* -1 = not built *)
    List: array of Integer;
    ListLen: Integer;
    Keys: array of Integer;
    Vals: array of Byte;
  end;

procedure PalSearchInit(var PS: TPalSearch; const Pal: TPixelDynArray; First: Integer);
var
  I, N: Integer;
begin
  N := Max(0, Length(Pal) - First);
  PS.Count := N;
  SetLength(PS.PR, N); SetLength(PS.PG, N); SetLength(PS.PB, N); SetLength(PS.PIdx, N);
  for I := 0 to N - 1 do
  begin
    PS.PR[I] := Pal[First + I].R; PS.PG[I] := Pal[First + I].G; PS.PB[I] := Pal[First + I].B;
    PS.PIdx[I] := First + I;
  end;
  SetLength(PS.CellStart, 4096);
  SetLength(PS.CellLen, 4096);
  for I := 0 to 4095 do PS.CellStart[I] := -1;
  SetLength(PS.List, 1024);
  PS.ListLen := 0;
  SetLength(PS.Keys, 65536);
  SetLength(PS.Vals, 65536);
  for I := 0 to 65535 do PS.Keys[I] := -1;
end;

procedure PalBuildCell(var PS: TPalSearch; Cell: Integer);
var
  I, Lo0, Lo1, Lo2, D, MinMax, Dx: Integer;
  Near: TIntArr;
  function AxisMin(C, L: Integer): Integer;
  begin
    if C < L then Result := L - C
    else if C > L + 15 then Result := C - (L + 15)
    else Result := 0;
  end;
  function AxisMax(C, L: Integer): Integer;
  begin
    Result := Max(Abs(C - L), Abs(C - (L + 15)));
  end;
begin
  Lo0 := ((Cell shr 8) and 15) * 16;
  Lo1 := ((Cell shr 4) and 15) * 16;
  Lo2 := (Cell and 15) * 16;
  SetLength(Near, PS.Count);
  MinMax := MaxInt;
  for I := 0 to PS.Count - 1 do
  begin
    Dx := Sqr(AxisMax(PS.PR[I], Lo0)) * 3 + Sqr(AxisMax(PS.PG[I], Lo1)) * 4 + Sqr(AxisMax(PS.PB[I], Lo2)) * 2;
    if Dx < MinMax then MinMax := Dx;
    Near[I] := Sqr(AxisMin(PS.PR[I], Lo0)) * 3 + Sqr(AxisMin(PS.PG[I], Lo1)) * 4 + Sqr(AxisMin(PS.PB[I], Lo2)) * 2;
  end;
  PS.CellStart[Cell] := PS.ListLen;
  D := 0;
  for I := 0 to PS.Count - 1 do
    if Near[I] <= MinMax then
    begin
      if PS.ListLen >= Length(PS.List) then SetLength(PS.List, Length(PS.List) * 2);
      PS.List[PS.ListLen] := I;
      Inc(PS.ListLen);
      Inc(D);
    end;
  PS.CellLen[Cell] := D;
end;

function PalNearest(var PS: TPalSearch; R, G, B: Integer): Integer;
var
  Key, Slot, Cell, I, E, Best, BD, D: Integer;
begin
  Key := (R shl 16) or (G shl 8) or B;
  Slot := HashSlot(Key) and $FFFF;
  if PS.Keys[Slot] = Key then Exit(PS.Vals[Slot]);
  if PS.Count = 0 then Exit(0);
  Cell := ((R shr 4) shl 8) or ((G shr 4) shl 4) or (B shr 4);
  if PS.CellStart[Cell] < 0 then PalBuildCell(PS, Cell);
  Best := PS.List[PS.CellStart[Cell]];
  BD := MaxInt;
  for I := PS.CellStart[Cell] to PS.CellStart[Cell] + PS.CellLen[Cell] - 1 do
  begin
    E := PS.List[I];
    D := Sqr(PS.PR[E] - R) * 3 + Sqr(PS.PG[E] - G) * 4 + Sqr(PS.PB[E] - B) * 2;
    if (D < BD) or ((D = BD) and (E < Best)) then
    begin
      BD := D;
      Best := E;
    end;
  end;
  Result := PS.PIdx[Best];
  PS.Keys[Slot] := Key;
  PS.Vals[Slot] := Result;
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
  PS: TPalSearch;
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
  PalSearchInit(PS, Palette, First);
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
            Indices[Y * W + X] := PalNearest(PS, P^.R, P^.G, P^.B)
          else
          begin
            Off := ((Bayer8[Y and 7, X and 7] * 2 - 63) * Spread) div 128;
            Indices[Y * W + X] := PalNearest(PS,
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
              Idx := PalNearest(PS, CR, CG, CB);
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

(* ---------- palette mapping ---------- *)

procedure MapToPalette(Src: TRaster; RX, RY, W, H: Integer; const Pal: TPixelDynArray;
  First: Integer; Dither: TGifDither; var Idx: TBytes);
var
  X, Y, I, Off, CR, CG, CB, ER, EG, EB, K: Integer;
  PS: TPalSearch;
  ErrCur, ErrNext, Tmp: TIntArr;
  P: PPixel;
begin
  SetLength(Idx, W * H);
  if (W <= 0) or (H <= 0) then Exit;
  if Length(Pal) <= First then
  begin
    FillChar(Idx[0], W * H, 0);
    Exit;
  end;
  PalSearchInit(PS, Pal, First);
  if Dither = gdFloydSteinberg then
  begin
    SetLength(ErrCur, (W + 2) * 3);
    SetLength(ErrNext, (W + 2) * 3);
  end;
  for Y := 0 to H - 1 do
  begin
    if Dither = gdFloydSteinberg then
      for I := 0 to High(ErrNext) do ErrNext[I] := 0;
    P := Src.PixelPtr(RX, RY + Y);
    for X := 0 to W - 1 do
    begin
      K := Y * W + X;
      if (First > 0) and (P^.A < 128) then
        Idx[K] := 0
      else
        case Dither of
          gdNone:
            Idx[K] := PalNearest(PS, P^.R, P^.G, P^.B);
          gdOrdered:
            begin
              Off := (Bayer4[(RY + Y) and 3, (RX + X) and 3] - 8) * 2;
              Idx[K] := PalNearest(PS,
                Clamp255(P^.R + Off), Clamp255(P^.G + Off), Clamp255(P^.B + Off));
            end;
        else
          begin
            CR := Clamp255(P^.R + ErrCur[(X + 1) * 3] div 16);
            CG := Clamp255(P^.G + ErrCur[(X + 1) * 3 + 1] div 16);
            CB := Clamp255(P^.B + ErrCur[(X + 1) * 3 + 2] div 16);
            I := PalNearest(PS, CR, CG, CB);
            Idx[K] := I;
            ER := CR - Pal[I].R;
            EG := CG - Pal[I].G;
            EB := CB - Pal[I].B;
            Inc(ErrCur[(X + 2) * 3], ER * 7); Inc(ErrCur[(X + 2) * 3 + 1], EG * 7); Inc(ErrCur[(X + 2) * 3 + 2], EB * 7);
            Inc(ErrNext[X * 3], ER * 3); Inc(ErrNext[X * 3 + 1], EG * 3); Inc(ErrNext[X * 3 + 2], EB * 3);
            Inc(ErrNext[(X + 1) * 3], ER * 5); Inc(ErrNext[(X + 1) * 3 + 1], EG * 5); Inc(ErrNext[(X + 1) * 3 + 2], EB * 5);
            Inc(ErrNext[(X + 2) * 3], ER); Inc(ErrNext[(X + 2) * 3 + 1], EG); Inc(ErrNext[(X + 2) * 3 + 2], EB);
          end;
        end;
      Inc(P);
    end;
    if Dither = gdFloydSteinberg then
    begin
      Tmp := ErrCur; ErrCur := ErrNext; ErrNext := Tmp;
    end;
  end;
end;

(* ---------- TGifFrame ---------- *)

constructor TGifFrame.Create(ARaster: TRaster);
begin
  inherited Create;
  if ARaster = nil then ARaster := TRaster.Create(0, 0);
  Raster := ARaster;
  DelayMs := 100;
  SourceIndex := -1;
end;

destructor TGifFrame.Destroy;
begin
  Raster.Free;
  inherited;
end;

(* ---------- TGifAnimation basics ---------- *)

constructor TGifAnimation.Create;
begin
  inherited Create;
  FFrames := TObjectList.Create(True);
  MaxColors := 256;
  Dither := gdFloydSteinberg;
  LoopCount := 0;
  PaletteMode := gpAuto;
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

function TGifAnimation.ExtractRaster(Index: Integer): TRaster;
var
  F: TGifFrame;
begin
  F := Frame(Index);
  Result := F.Raster;
  F.Raster := TRaster.Create(0, 0);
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

(* ---------- writer helpers ---------- *)

procedure WritePalette(var B: TGifBuf; const Pal: TPixelDynArray; Bits: Integer);
var
  I: Integer;
begin
  for I := 0 to (1 shl Bits) - 1 do
    if I < Length(Pal) then
    begin
      GifBufAdd(B, Pal[I].R); GifBufAdd(B, Pal[I].G); GifBufAdd(B, Pal[I].B);
    end
    else
    begin
      GifBufAdd(B, 0); GifBufAdd(B, 0); GifBufAdd(B, 0);
    end;
end;

function PalBits(Count: Integer): Integer;
begin
  Result := 1;
  while (1 shl Result) < Count do Inc(Result);
end;

procedure WriteGce(var B: TGifBuf; Disp: Integer; UseTrans: Boolean; TransIdx, DelayMs: Integer);
begin
  GifBufAdd(B, $21); GifBufAdd(B, $F9); GifBufAdd(B, 4);
  GifBufAdd(B, (Disp shl 2) or Ord(UseTrans));
  GifBufAddWord(B, EnsureRange((DelayMs + 5) div 10, 0, 65535));
  if UseTrans then GifBufAdd(B, TransIdx and $FF) else GifBufAdd(B, 0);
  GifBufAdd(B, 0);
end;

procedure WriteHeader(var B: TGifBuf; CW, CH: Integer; const GPal: TPixelDynArray;
  GBits, NF, Loop: Integer);
begin
  GifBufAddStr(B, 'GIF89a');
  GifBufAddWord(B, CW);
  GifBufAddWord(B, CH);
  if GBits > 0 then GifBufAdd(B, $80 or ($07 shl 4) or (GBits - 1))
  else GifBufAdd(B, $70);
  GifBufAdd(B, 0); (* background colour index *)
  GifBufAdd(B, 0); (* aspect *)
  if GBits > 0 then WritePalette(B, GPal, GBits);
  if NF > 1 then
  begin
    GifBufAdd(B, $21); GifBufAdd(B, $FF); GifBufAdd(B, 11);
    GifBufAddStr(B, 'NETSCAPE2.0');
    GifBufAdd(B, 3); GifBufAdd(B, 1);
    GifBufAddWord(B, EnsureRange(Loop, 0, 65535));
    GifBufAdd(B, 0);
  end;
end;

(* palette colour -> index for Pal[First..] *)
procedure PaletteHash(const Pal: TPixelDynArray; First: Integer; var H: TColorHash);
var
  I, Slot: Integer;
begin
  HashInit(H, 1024);
  for I := First to High(Pal) do
  begin
    Slot := HashFindSlot(H, KeyOf(Pal[I]));
    if H.Keys[Slot] = -1 then
    begin
      H.Keys[Slot] := KeyOf(Pal[I]);
      H.Vals[Slot] := I;
      Inc(H.Count);
    end;
  end;
end;

function PaletteLookup(const H: TColorHash; const P: TPixel): Integer;
var
  Slot: Integer;
begin
  Slot := HashFindSlot(H, KeyOf(P));
  if H.Keys[Slot] = -1 then Result := -1 else Result := H.Vals[Slot];
end;

(* mean weighted squared error of mapping sampled pixels to Pal[First..] *)
function PaletteError(const Samples: TPixelDynArray; Count: Integer; const Pal: TPixelDynArray;
  First: Integer): Double;
var
  I, J, N: Integer;
  PS: TPalSearch;
  DR, DG, DB: Integer;
begin
  Result := 0;
  if (Count <= 0) or (Length(Pal) <= First) then Exit;
  PalSearchInit(PS, Pal, First);
  N := 0;
  for I := 0 to Count - 1 do
  begin
    J := PalNearest(PS, Samples[I].R, Samples[I].G, Samples[I].B);
    DR := Samples[I].R - Pal[J].R; DG := Samples[I].G - Pal[J].G; DB := Samples[I].B - Pal[J].B;
    Result := Result + DR * DR * 3 + DG * DG * 4 + DB * DB * 2;
    Inc(N);
  end;
  Result := Result / N;
end;

(* LZW-guided lossy symbols for one rectangle; returns True when the
   refined (dictionary-guided) symbols were kept *)
function LossySymbols(Src, Canvas, Truth: TRaster; RX, RY, W, H: Integer;
  const Pal: TPixelDynArray; First, HoldIdx, MinCode, Lossy: Integer; Dither: TGifDither;
  var Sym: TBytes): Boolean;
var
  PalLab, OldLab: TLabArray;
  Near: TLabNearest;
  Kind, OldValid, Refined: TBytes;
  Targets: TRdoTargetArray;
  Rate, Lambda, Dist: Single;
  DMode, Size0, Size1: Integer;
begin
  Result := False;
  Rate := Lossy / 20;
  Lambda := 0.11 * Rate;
  case Dither of
    gdOrdered: DMode := 1;
    gdFloydSteinberg: DMode := 2;
  else
    DMode := 0;
  end;
  PalLab := PaletteToLab(Pal);
  Near := TLabNearest.Create(Pal, First);
  try
    LossyMapFrame(Src, Canvas, Truth, RX, RY, W, H, Pal, PalLab, Near, First, HoldIdx,
      Rate, DMode, Sym, Kind, Targets, OldLab, OldValid);
  finally
    Near.Free;
  end;
  if W * H < 2 then Exit;
  Refined := Copy(Sym, 0, W * H);
  Dist := RdoRefine(Refined, Kind, W * H, HoldIdx, MinCode, Targets, OldLab, OldValid,
    PalLab, Lambda);
  Size0 := LzwEncodedSize(@Sym[0], nil, W * H, MinCode, HoldIdx, lcBest, True);
  Size1 := LzwEncodedSize(@Refined[0], nil, W * H, MinCode, HoldIdx, lcBest, True);
  if (Size1 < Size0) and (Dist < Lambda * 8 * (Size0 - Size1)) then
  begin
    Sym := Refined;
    Result := True;
  end;
end;

(* encodes Sym (W*H) and appends the data block. With flexible pixels
   (Flex[i] <> 0: may be Sym[i] or HoldIdx, both show the same colour)
   several codings are measured and the smallest kept: the coder choosing
   per pixel (preferring the hold or the colour on new strings), unchanged
   runs that span several colours made transparent (other runs keep their
   colour), every unchanged pixel transparent, and no transparency.
   The dictionary strategy (eager / deferred CLEAR) is measured too. *)
procedure EncodeSymbols(const Sym, Flex: TBytes; Count, MinCode, HoldIdx: Integer;
  var Outp: TGifBuf; var Chosen: TBytes);
var
  Cand: array[0..4] of TBytes;
  CandFlex: array[0..4] of Boolean;
  CandPrefer: array[0..4] of Boolean;
  NC, I, J, K, Best, BestSize, Sz, C0: Integer;
  PFlex: PByte;
  Mode: TLzwClearMode;
  Multi: Boolean;
begin
  SetLength(Chosen, Count);
  if Count = 0 then Exit;
  if not ((Length(Flex) >= Count) and (HoldIdx >= 0)) then
  begin
    if LzwEncodedSize(@Sym[0], nil, Count, MinCode, HoldIdx, lcDeferred, True) <
      LzwEncodedSize(@Sym[0], nil, Count, MinCode, HoldIdx, lcEager, True) then Mode := lcDeferred
    else Mode := lcEager;
    LzwEncode(@Sym[0], nil, Count, MinCode, HoldIdx, Mode, True, Outp, @Chosen[0]);
    Exit;
  end;
  (* 0, 1: per-pixel choice by the coder *)
  Cand[0] := Sym; CandFlex[0] := True; CandPrefer[0] := True;
  Cand[1] := Sym; CandFlex[1] := True; CandPrefer[1] := False;
  (* 2: runs of unchanged pixels with two or more colours become transparent *)
  Cand[2] := Copy(Sym, 0, Count);
  I := 0;
  while I < Count do
  begin
    if Flex[I] = 0 then
    begin
      Inc(I);
      Continue;
    end;
    J := I;
    C0 := Sym[I];
    Multi := False;
    while (J < Count) and (Flex[J] <> 0) do
    begin
      if Sym[J] <> C0 then Multi := True;
      Inc(J);
    end;
    if Multi then
      for K := I to J - 1 do Cand[2][K] := HoldIdx;
    I := J;
  end;
  CandFlex[2] := False; CandPrefer[2] := True;
  (* 3: every unchanged pixel transparent *)
  Cand[3] := Copy(Sym, 0, Count);
  for I := 0 to Count - 1 do
    if Flex[I] <> 0 then Cand[3][I] := HoldIdx;
  CandFlex[3] := False; CandPrefer[3] := True;
  (* 4: no transparency for unchanged pixels *)
  Cand[4] := Sym; CandFlex[4] := False; CandPrefer[4] := True;
  NC := 5;
  Best := 0;
  BestSize := MaxInt;
  for I := 0 to NC - 1 do
  begin
    if CandFlex[I] then PFlex := @Flex[0] else PFlex := nil;
    Sz := LzwEncodedSize(@Cand[I][0], PFlex, Count, MinCode, HoldIdx, lcDeferred, CandPrefer[I]);
    if Sz < BestSize then
    begin
      BestSize := Sz;
      Best := I;
    end;
  end;
  if CandFlex[Best] then PFlex := @Flex[0] else PFlex := nil;
  if LzwEncodedSize(@Cand[Best][0], PFlex, Count, MinCode, HoldIdx, lcEager, CandPrefer[Best]) < BestSize then
    Mode := lcEager
  else
    Mode := lcDeferred;
  LzwEncode(@Cand[Best][0], PFlex, Count, MinCode, HoldIdx, Mode, CandPrefer[Best], Outp, @Chosen[0]);
end;

(* re-codes the frame with a table holding only the colours it uses when
   that is smaller including the table; updates the frame's palette, hold
   index, table bits, code size, data and chosen symbols *)
procedure TryCompactTable(const Idx, Flex: TBytes; Count, GBits: Integer;
  var FPal: TPixelDynArray; var FHold, LBits, MinCode: Integer; var Img: TGifBuf;
  var Chosen: TBytes);
var
  Used: array[0..255] of Boolean;
  Map: array[0..255] of Integer;
  I, N, B, NewHold: Integer;
  Idx2, Flex2, Chosen2: TBytes;
  CPal: TPixelDynArray;
  Img2: TGifBuf;
begin
  if Count < 64 then Exit;
  FillChar(Used, SizeOf(Used), 0);
  for I := 0 to Count - 1 do Used[Idx[I]] := True;
  if (FHold >= 0) and (Length(Flex) >= Count) then
    for I := 0 to Count - 1 do
      if Flex[I] <> 0 then
      begin
        Used[FHold] := True;
        Break;
      end;
  N := 0;
  NewHold := -1;
  if (FHold >= 0) and Used[FHold] then
  begin
    Map[FHold] := 0;
    NewHold := 0;
    N := 1;
  end;
  for I := 0 to 255 do
    if Used[I] and (I <> FHold) then
    begin
      Map[I] := N;
      Inc(N);
    end;
  B := PalBits(Max(2, N));
  if B >= GBits then Exit;
  SetLength(CPal, N);
  for I := 0 to 255 do
    if Used[I] then
    begin
      if I = FHold then CPal[Map[I]] := clTransparentPx
      else if I < Length(FPal) then CPal[Map[I]] := FPal[I]
      else CPal[Map[I]] := clBlackPx;
    end;
  SetLength(Idx2, Count);
  for I := 0 to Count - 1 do Idx2[I] := Map[Idx[I]];
  if NewHold >= 0 then Flex2 := Flex else SetLength(Flex2, 0);
  Img2.Len := 0;
  EncodeSymbols(Idx2, Flex2, Count, Max(2, B), NewHold, Img2, Chosen2);
  if Img2.Len + 3 * (1 shl B) < Img.Len then
  begin
    FPal := CPal;
    FHold := NewHold;
    LBits := B;
    MinCode := Max(2, B);
    Img := Img2;
    Chosen := Chosen2;
  end;
end;

procedure TGifAnimation.SaveToStream(S: TStream);
begin
  FillChar(LastStats, SizeOf(LastStats), 0);
  if FrameCount = 0 then GifError('no frames to save');
  if Optimize then SaveOptimized(S) else SaveLegacy(S);
end;

(* canvas size of the animation, from Width/Height or the frames *)
procedure AnimCanvasSize(A: TGifAnimation; out CW, CH: Integer);
var
  I: Integer;
begin
  CW := A.Width; CH := A.Height;
  if (CW <= 0) or (CH <= 0) then
  begin
    CW := 0; CH := 0;
    for I := 0 to A.FrameCount - 1 do
    begin
      CW := Max(CW, A.Frame(I).Left + A.Frame(I).Raster.Width);
      CH := Max(CH, A.Frame(I).Top + A.Frame(I).Raster.Height);
    end;
  end;
  if (CW <= 0) or (CH <= 0) or (CW > 65535) or (CH > 65535) then
    GifError('invalid canvas size');
end;

(* palette with entry 0 transparent when Need, from a given one *)
function PrepareGivenPalette(const Given: TPixelDynArray; Need: Boolean; out First: Integer): TPixelDynArray;
var
  I: Integer;
begin
  Result := Copy(Given, 0, Min(256, Length(Given)));
  if Length(Result) = 0 then
  begin
    SetLength(Result, 1);
    Result[0] := clBlackPx;
  end;
  First := 0;
  if Result[0].A < 128 then
  begin
    First := 1;
    if Length(Result) = 1 then
    begin
      SetLength(Result, 2);
      Result[1] := clBlackPx;
    end;
    Exit;
  end;
  if not Need then Exit;
  if Length(Result) >= 256 then SetLength(Result, 255);
  SetLength(Result, Length(Result) + 1);
  for I := High(Result) downto 1 do Result[I] := Result[I - 1];
  Result[0] := clTransparentPx;
  First := 1;
end;

procedure TGifAnimation.SaveLegacy(S: TStream);
var
  CW, CH, I, K, NF, MaxC, First, GBits, LBits, FL, FT, FRgt, FBot, Disp, MinCode, HoldI: Integer;
  Crops: array of TRaster;
  Owned: array of Boolean;
  PosL, PosT: array of Integer;
  Fr: TGifFrame;
  R, Empty: TRaster;
  Hash: TColorHash;
  UseGlobal, Exact, Given: Boolean;
  GPal, LPal, FPal: TPixelDynArray;
  Idx, Chosen, NoFlex: TBytes;
  P: PPixel;
  Buf: TGifBuf;
begin
  NF := FrameCount;
  AnimCanvasSize(Self, CW, CH);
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

    Given := Length(GlobalPalette) > 0;
    Exact := False;
    if Given then
    begin
      GPal := PrepareGivenPalette(GlobalPalette, Transparent, First);
      UseGlobal := True;
    end
    else
    begin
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
    end;
    LastStats.ExactColors := Exact;

    if UseGlobal then GBits := PalBits(Length(GPal)) else GBits := 0;
    WriteHeader(Buf, CW, CH, GPal, GBits, NF, LoopCount);
    LastStats.PaletteColors := Length(GPal);

    for I := 0 to NF - 1 do
    begin
      Fr := Frame(I);
      R := Crops[I];
      LBits := 0;
      if Given then
        MapToPalette(R, 0, 0, R.Width, R.Height, GPal, First, Dither, Idx)
      else if Exact then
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
        Inc(LastStats.LocalPalettes);
      end;
      (* (NF = 1 and not Exact: Idx already computed with GPal) *)
      if LBits > 0 then
      begin
        FPal := LPal;
        MinCode := Max(2, LBits);
      end
      else
      begin
        FPal := GPal;
        MinCode := Max(2, GBits);
      end;
      if Transparent then HoldI := 0 else HoldI := -1;
      if Lossy > 0 then
      begin
        Empty := TRaster.Create(R.Width, R.Height, clTransparentPx);
        try
          if LossySymbols(R, Empty, nil, 0, 0, R.Width, R.Height, FPal, First, HoldI,
            MinCode, Lossy, Dither, Idx) then Inc(LastStats.LossyFrames);
        finally
          Empty.Free;
        end;
      end;

      (* graphic control extension *)
      if Transparent then Disp := 2 else Disp := 1;
      WriteGce(Buf, Disp, Transparent, 0, Fr.DelayMs);

      (* image descriptor *)
      GifBufAdd(Buf, $2C);
      GifBufAddWord(Buf, PosL[I]);
      GifBufAddWord(Buf, PosT[I]);
      GifBufAddWord(Buf, R.Width);
      GifBufAddWord(Buf, R.Height);
      if LBits > 0 then
      begin
        GifBufAdd(Buf, $80 or (LBits - 1));
        WritePalette(Buf, LPal, LBits);
      end
      else
        GifBufAdd(Buf, 0);
      SetLength(NoFlex, 0);
      EncodeSymbols(Idx, NoFlex, R.Width * R.Height, MinCode, HoldI, Buf, Chosen);
      Inc(LastStats.PixelsWritten, Int64(R.Width) * R.Height);
    end;
    GifBufAdd(Buf, $3B);
    S.WriteBuffer(Buf.Data[0], Buf.Len);
    LastStats.Bytes := Buf.Len;
    LastStats.Frames := NF;
    LastStats.PixelsFull := Int64(NF) * CW * CH;
  finally
    for I := 0 to NF - 1 do
      if Owned[I] then Crops[I].Free;
  end;
end;

(* draws frame Fr onto the display image D the way the classic writer shows
   it: transparent animations replace the whole image (restore-to-background
   between frames), opaque ones paint over the previous image *)
procedure ApplyToDisplay(D: TRaster; Fr: TGifFrame; Transparent: Boolean);
var
  X, Y, X0, X1, Y0, Y1: Integer;
  Src, Dst: PPixel;
begin
  if Transparent then D.Clear(clTransparentPx);
  X0 := Max(0, Fr.Left); Y0 := Max(0, Fr.Top);
  X1 := Min(D.Width, Fr.Left + Fr.Raster.Width);
  Y1 := Min(D.Height, Fr.Top + Fr.Raster.Height);
  for Y := Y0 to Y1 - 1 do
  begin
    Src := Fr.Raster.PixelPtr(X0 - Fr.Left, Y - Fr.Top);
    Dst := D.PixelPtr(X0, Y);
    for X := X0 to X1 - 1 do
    begin
      if not Transparent then
      begin
        Dst^ := Src^;
        Dst^.A := 255;
      end
      else if Src^.A >= 128 then
      begin
        Dst^ := Src^;
        Dst^.A := 255;
      end;
      Inc(Src); Inc(Dst);
    end;
  end;
end;

function SameRGB(const A, B: TPixel): Boolean; inline;
begin
  Result := (A.R = B.R) and (A.G = B.G) and (A.B = B.B);
end;

procedure TGifAnimation.SaveOptimized(S: TStream);
const
  MaxSamples = 262144;
var
  LSym, Chosen3: TBytes;
  LossyKept: Boolean;
  LDith: TGifDither;
  CPal: TPixelDynArray;
  CHold, CBits, CMin, LRX, LRY, LFW, LFH: Integer;
  SizeExact, SizeLossy: Integer;
  Img3: TGifBuf;
  CW, CH, NF, MaxC, I, K, X, Y, Stp, NSamp, First, HoldIdx, GBits, LBits, MinCode: Integer;
  FW, FH, RX, RY, Disp, FFirst, FHold: Integer;
  D, DNext, Cv, Tr, Tmp, Crop: TRaster;
  Hash, PH: TColorHash;
  Exact, AnyTrans, HoldWanted, UseLocal, UsedHold: Boolean;
  Samples, Pal, LPal, FPal: TPixelDynArray;
  Idx, Flex, Chosen, LIdx: TBytes;
  Buf, Img: TGifBuf;
  P, PC, PT, PN: PPixel;
  NX0, NY0, NX1, NY1, CX0, CY0, CX1, CY1: Integer;
  MontageErr, GErr, LErr: Double;
  RegSamp: TPixelDynArray;
  NReg, SStep: Integer;
  Montage: TRaster;
  Prev: TPixel;
  Stable: Boolean;
  Q: Integer;
begin
  NF := FrameCount;
  AnimCanvasSize(Self, CW, CH);
  MaxC := EnsureRange(MaxColors, 2, 256);
  D := TRaster.Create(CW, CH, clTransparentPx);
  DNext := TRaster.Create(CW, CH, clTransparentPx);
  Cv := TRaster.Create(CW, CH, clTransparentPx);
  Tr := TRaster.Create(CW, CH, clTransparentPx);
  Buf.Len := 0;
  Img.Len := 0;
  try
    (* ---- pass 1: colours of the displayed frames ---- *)
    HashInit(Hash, 1024);
    Exact := Length(GlobalPalette) = 0;
    AnyTrans := False;
    Stp := 1;
    while (Int64(NF) * CW * CH) div (Int64(Stp) * Stp) > MaxSamples do Inc(Stp);
    SetLength(Samples, 1024);
    NSamp := 0;
    for I := 0 to NF - 1 do
    begin
      ApplyToDisplay(D, Frame(I), Transparent);
      for Y := 0 to CH - 1 do
      begin
        P := D.PixelPtr(0, Y);
        Prev := clTransparentPx;
        for X := 0 to CW - 1 do
        begin
          if P^.A < 128 then AnyTrans := True
          else if Exact and ((X = 0) or (PCardinal(P)^ <> PCardinal(@Prev)^)) then
          begin
            K := HashFindSlot(Hash, KeyOf(P^));
            if Hash.Keys[K] = -1 then
            begin
              if Hash.Count >= MaxC then Exact := False
              else
              begin
                Hash.Keys[K] := KeyOf(P^);
                Hash.Vals[K] := Hash.Count;
                Inc(Hash.Count);
              end;
            end;
            Prev := P^;
          end;
          Inc(P);
        end;
        if (Y mod Stp) = (I mod Stp) then
        begin
          X := (Y div Stp) mod Stp;
          while X < CW do
          begin
            P := D.PixelPtr(X, Y);
            if P^.A >= 128 then
            begin
              if NSamp >= Length(Samples) then SetLength(Samples, Length(Samples) * 2);
              Samples[NSamp] := P^;
              Inc(NSamp);
            end;
            Inc(X, Stp);
          end;
        end;
      end;
    end;
    HoldWanted := (NF > 1) or AnyTrans;

    (* ---- palette ---- *)
    if Length(GlobalPalette) > 0 then
    begin
      Pal := PrepareGivenPalette(GlobalPalette, HoldWanted, First);
      Exact := False;
    end
    else if Exact and (Hash.Count + Ord(AnyTrans) <= 256) then
    begin
      if HoldWanted and (Hash.Count < 256) then First := 1 else First := 0;
      SetLength(Pal, First + Max(1, Hash.Count));
      if First = 1 then Pal[0] := clTransparentPx;
      if Hash.Count = 0 then Pal[First] := clBlackPx;
      for K := 0 to High(Hash.Keys) do
        if Hash.Keys[K] <> -1 then
          Pal[First + Hash.Vals[K]] := MakePixel((Hash.Keys[K] shr 16) and $FF,
            (Hash.Keys[K] shr 8) and $FF, Hash.Keys[K] and $FF);
    end
    else
    begin
      Exact := False;
      K := Max(1, Min(NSamp, 512));
      Montage := TRaster.Create(K, Max(1, (NSamp + K - 1) div K), clTransparentPx);
      try
        for I := 0 to NSamp - 1 do Montage.PixelPtr(I mod K, I div K)^ := Samples[I];
        for I := NSamp to Montage.Width * Montage.Height - 1 do
          if NSamp > 0 then Montage.PixelPtr(I mod K, I div K)^ := Samples[0];
        QuantizeRaster(Montage, MaxC, gdNone, Pal, Idx, HoldWanted);
      finally
        Montage.Free;
      end;
      if HoldWanted then First := 1 else First := 0;
      if Length(Pal) <= First then
      begin
        SetLength(Pal, First + 1);
        Pal[First] := clBlackPx;
      end;
    end;
    if First = 1 then HoldIdx := 0 else HoldIdx := -1;
    if AnyTrans and (HoldIdx < 0) then GifError('no palette entry left for transparency');
    LastStats.ExactColors := Exact;
    LastStats.PaletteColors := Length(Pal);
    MontageErr := 0;
    if (not Exact) and (PaletteMode = gpAuto) then
      MontageErr := PaletteError(Samples, NSamp, Pal, First);
    SetLength(Samples, 0);
    PaletteHash(Pal, First, PH);

    GBits := PalBits(Length(Pal));
    WriteHeader(Buf, CW, CH, Pal, GBits, NF, LoopCount);

    (* ---- pass 2: frames ---- *)
    D.Clear(clTransparentPx);
    ApplyToDisplay(D, Frame(0), Transparent);
    for I := 0 to NF - 1 do
    begin
      if I < NF - 1 then
      begin
        DNext.Assign(D);
        ApplyToDisplay(DNext, Frame(I + 1), Transparent);
      end;
      (* pixels to draw: shown wrongly now *)
      NX0 := MaxInt; NY0 := MaxInt; NX1 := -1; NY1 := -1;
      CX0 := MaxInt; CY0 := MaxInt; CX1 := -1; CY1 := -1;
      for Y := 0 to CH - 1 do
      begin
        P := D.PixelPtr(0, Y);
        PC := Cv.PixelPtr(0, Y);
        PT := Tr.PixelPtr(0, Y);
        if I < NF - 1 then PN := DNext.PixelPtr(0, Y) else PN := nil;
        for X := 0 to CW - 1 do
        begin
          if P^.A >= 128 then
          begin
            if not ((PC^.A >= 128) and (PT^.A >= 128) and SameRGB(P^, PT^)) then
            begin
              if X < NX0 then NX0 := X;
              if X > NX1 then NX1 := X;
              if Y < NY0 then NY0 := Y;
              NY1 := Y;
            end;
            if (PN <> nil) and (PN^.A < 128) then
            begin
              if X < CX0 then CX0 := X;
              if X > CX1 then CX1 := X;
              if Y < CY0 then CY0 := Y;
              CY1 := Y;
            end;
          end;
          Inc(P); Inc(PC); Inc(PT);
          if PN <> nil then Inc(PN);
        end;
      end;
      Disp := 1;
      if CX1 >= 0 then
      begin
        Disp := 2;
        NX0 := Min(NX0, CX0); NY0 := Min(NY0, CY0);
        NX1 := Max(NX1, CX1); NY1 := Max(NY1, CY1);
      end;
      if NX1 < 0 then
      begin
        RX := 0; RY := 0; FW := 1; FH := 1;
      end
      else
      begin
        RX := NX0; RY := NY0; FW := NX1 - NX0 + 1; FH := NY1 - NY0 + 1;
      end;

      (* palette for this frame *)
      UseLocal := False;
      if (not Exact) and (NX1 >= 0) and (PaletteMode <> gpGlobal) and (FW * FH >= 256) then
      begin
        if PaletteMode = gpLocal then UseLocal := True
        else
        begin
          (* sample the pixels to draw; try a local palette when the global
             one is clearly worse here than on average *)
          SStep := 1;
          while (Int64(FW) * FH) div (Int64(SStep) * SStep) > 4096 do Inc(SStep);
          SetLength(RegSamp, (FW div SStep + 1) * (FH div SStep + 1));
          NReg := 0;
          Y := RY;
          while Y < RY + FH do
          begin
            X := RX;
            while X < RX + FW do
            begin
              P := D.PixelPtr(X, Y);
              if P^.A >= 128 then
              begin
                RegSamp[NReg] := P^;
                Inc(NReg);
              end;
              Inc(X, SStep);
            end;
            Inc(Y, SStep);
          end;
          GErr := PaletteError(RegSamp, NReg, Pal, First);
          (* clearly worse than average, or simply poor on a frame big
             enough to pay for its own table *)
          UseLocal := (NReg >= 64) and ((GErr > 2 * MontageErr + 24) or
            ((GErr > 32) and (Int64(FW) * FH >= 4096)));
          if UseLocal then
          begin
            (* the local palette must also beat the global one clearly *)
            Crop := TRaster.Create(FW, FH);
            try
              Crop.CopyRect(D, IntRect(RX, RY, RX + FW, RY + FH), 0, 0);
              QuantizeRaster(Crop, MaxC, gdNone, LPal, LIdx, True);
            finally
              Crop.Free;
            end;
            LErr := PaletteError(RegSamp, NReg, LPal, 1);
            UseLocal := LErr < 0.6 * GErr;
          end;
        end;
        if UseLocal and (PaletteMode = gpLocal) then
        begin
          Crop := TRaster.Create(FW, FH);
          try
            Crop.CopyRect(D, IntRect(RX, RY, RX + FW, RY + FH), 0, 0);
            (* only the pixels that will be drawn shape the palette *)
            for Y := 0 to FH - 1 do
            begin
              P := Crop.PixelPtr(0, Y);
              PC := Cv.PixelPtr(RX, RY + Y);
              PT := Tr.PixelPtr(RX, RY + Y);
              for X := 0 to FW - 1 do
              begin
                if (PC^.A >= 128) and (PT^.A >= 128) and SameRGB(P^, PT^) then P^.A := 0;
                Inc(P); Inc(PC); Inc(PT);
              end;
            end;
            QuantizeRaster(Crop, MaxC, gdNone, LPal, LIdx, True);
          finally
            Crop.Free;
          end;
          if Length(LPal) < 2 then
          begin
            SetLength(LPal, 2);
            LPal[1] := clBlackPx;
          end;
        end;
      end;
      if UseLocal then
      begin
        FPal := LPal; FFirst := 1; FHold := 0;
        LBits := PalBits(Length(LPal));
        MinCode := Max(2, LBits);
        Inc(LastStats.LocalPalettes);
      end
      else
      begin
        FPal := Pal; FFirst := First; FHold := HoldIdx;
        LBits := 0;
        MinCode := Max(2, GBits);
      end;

      (* symbols *)
      SetLength(Flex, 0);
      if NX1 < 0 then
      begin
        SetLength(Idx, 1);
        if FHold >= 0 then Idx[0] := FHold
        else
        begin
          K := PaletteLookup(PH, Cv.PixelPtr(0, 0)^);
          if K < 0 then K := FFirst;
          Idx[0] := K;
        end;
        SetLength(Chosen, 1);
        Chosen[0] := Idx[0];
        Img.Len := 0;
        LzwEncode(@Idx[0], nil, 1, MinCode, FHold, lcEager, True, Img, nil);
      end
      else
      begin
        begin
          if Exact then MapToPalette(D, RX, RY, FW, FH, FPal, FFirst, gdNone, Idx)
          else MapToPalette(D, RX, RY, FW, FH, FPal, FFirst, Dither, Idx);
          if FHold >= 0 then
          begin
            SetLength(Flex, FW * FH);
            FillChar(Flex[0], FW * FH, 0);
          end;
          for Y := 0 to FH - 1 do
          begin
            P := D.PixelPtr(RX, RY + Y);
            PC := Cv.PixelPtr(RX, RY + Y);
            PT := Tr.PixelPtr(RX, RY + Y);
            for X := 0 to FW - 1 do
            begin
              K := Y * FW + X;
              if P^.A < 128 then
              begin
                if FHold >= 0 then Idx[K] := FHold;
              end
              else
              begin
                Stable := (PC^.A >= 128) and (PT^.A >= 128) and SameRGB(P^, PT^);
                if Stable then
                begin
                  if UseLocal then Q := -1 else Q := PaletteLookup(PH, PC^);
                  if FHold >= 0 then
                  begin
                    if Q >= 0 then
                    begin
                      Idx[K] := Q;
                      Flex[K] := 1;
                    end
                    else
                      Idx[K] := FHold;
                  end
                  else if Q >= 0 then
                    Idx[K] := Q;
                end;
              end;
              Inc(P); Inc(PC); Inc(PT);
            end;
          end;
        end;
        (* exact mapping *)
        CPal := FPal; CHold := FHold; CBits := LBits; CMin := MinCode;
        Img.Len := 0;
        EncodeSymbols(Idx, Flex, FW * FH, MinCode, FHold, Img, Chosen);
        (* a frame that uses few colours may code shorter with its own
           small table (shorter LZW codes) *)
        if not UseLocal then
          TryCompactTable(Idx, Flex, FW * FH, GBits, FPal, FHold, LBits, MinCode, Img, Chosen);
        (* lossy: LZW-guided symbols, kept only when the frame codes shorter
           than the exact mapping (screen content often does not gain) *)
        if Lossy > 0 then
        begin
          if Exact then LDith := gdNone else LDith := Dither;
          LossyKept := LossySymbols(D, Cv, Tr, RX, RY, FW, FH, CPal, FFirst, CHold, CMin,
            Lossy, LDith, LSym);
          LRX := RX; LRY := RY; LFW := FW; LFH := FH;
          (* holds may leave the border unchanged: shrink the rectangle *)
          if (Disp = 1) and (CHold >= 0) then
          begin
            NX0 := MaxInt; NY0 := MaxInt; NX1 := -1; NY1 := -1;
            for Y := 0 to FH - 1 do
              for X := 0 to FW - 1 do
                if LSym[Y * FW + X] <> CHold then
                begin
                  if X < NX0 then NX0 := X;
                  if X > NX1 then NX1 := X;
                  if Y < NY0 then NY0 := Y;
                  NY1 := Y;
                end;
            if NX1 < 0 then
            begin
              NX0 := 0; NY0 := 0; NX1 := 0; NY1 := 0;
            end;
            if (NX1 - NX0 + 1 < FW) or (NY1 - NY0 + 1 < FH) then
            begin
              K := NX1 - NX0 + 1;
              SetLength(LIdx, K * (NY1 - NY0 + 1));
              for Y := NY0 to NY1 do
                Move(LSym[Y * FW + NX0], LIdx[(Y - NY0) * K], K);
              LSym := LIdx;
              LIdx := nil;
              Inc(LRX, NX0); Inc(LRY, NY0);
              LFW := K; LFH := NY1 - NY0 + 1;
            end;
          end;
          Img3.Len := 0;
          EncodeSymbols(LSym, nil, LFW * LFH, CMin, CHold, Img3, Chosen3);
          if not UseLocal then
            TryCompactTable(LSym, nil, LFW * LFH, GBits, CPal, CHold, CBits, CMin, Img3, Chosen3);
          SizeExact := Img.Len;
          if LBits > 0 then Inc(SizeExact, 3 shl LBits);
          SizeLossy := Img3.Len;
          if CBits > 0 then Inc(SizeLossy, 3 shl CBits);
          if SizeLossy < SizeExact then
          begin
            Img := Img3;
            Img3.Data := nil;   (* Img now owns the buffer: never share it *)
            Img3.Len := 0;
            Chosen := Chosen3;
            FPal := CPal; FHold := CHold; LBits := CBits; MinCode := CMin;
            RX := LRX; RY := LRY; FW := LFW; FH := LFH;
            if LossyKept then Inc(LastStats.LossyFrames);
          end;
          LSym := nil;
          Chosen3 := nil;
        end;
      end;

      UsedHold := False;
      if FHold >= 0 then
        for K := 0 to FW * FH - 1 do
          if Chosen[K] = FHold then
          begin
            UsedHold := True;
            Inc(LastStats.HoldPixels);
          end;
      WriteGce(Buf, Disp, UsedHold, FHold, Frame(I).DelayMs);
      GifBufAdd(Buf, $2C);
      GifBufAddWord(Buf, RX);
      GifBufAddWord(Buf, RY);
      GifBufAddWord(Buf, FW);
      GifBufAddWord(Buf, FH);
      if LBits > 0 then
      begin
        GifBufAdd(Buf, $80 or (LBits - 1));
        WritePalette(Buf, FPal, LBits);
      end
      else
        GifBufAdd(Buf, 0);
      GifBufAddBuf(Buf, Img);
      Inc(LastStats.PixelsWritten, Int64(FW) * FH);

      (* what the decoder now shows *)
      for Y := 0 to FH - 1 do
      begin
        P := D.PixelPtr(RX, RY + Y);
        PC := Cv.PixelPtr(RX, RY + Y);
        PT := Tr.PixelPtr(RX, RY + Y);
        for X := 0 to FW - 1 do
        begin
          K := Chosen[Y * FW + X];
          if (FHold < 0) or (K <> FHold) then
          begin
            if K < Length(FPal) then PC^ := FPal[K] else PC^ := clBlackPx;
            PC^.A := 255;
          end;
          if (P^.A >= 128) and (PC^.A >= 128) then PT^ := P^
          else PT^ := clTransparentPx;
          Inc(P); Inc(PC); Inc(PT);
        end;
      end;
      if Disp = 2 then
        for Y := RY to RY + FH - 1 do
        begin
          PC := Cv.PixelPtr(RX, Y);
          PT := Tr.PixelPtr(RX, Y);
          for X := 0 to FW - 1 do
          begin
            PC^ := clTransparentPx;
            PT^ := clTransparentPx;
            Inc(PC); Inc(PT);
          end;
        end;
      Tmp := D; D := DNext; DNext := Tmp;
    end;
    GifBufAdd(Buf, $3B);
    S.WriteBuffer(Buf.Data[0], Buf.Len);
    LastStats.Bytes := Buf.Len;
    LastStats.Frames := NF;
    LastStats.PixelsFull := Int64(NF) * CW * CH;
  finally
    D.Free;
    DNext.Free;
    Cv.Free;
    Tr.Free;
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

(* ====================== decoder ====================== *)

type
  (* buffered forward reader; never raises on end of data *)
  TGifReader = class
  private
    FS: TStream;
    FBuf: TBytes;
    FLen, FPos: Integer;
    FEof: Boolean;
    FConsumed: Int64;
    function Fill: Boolean;
  public
    constructor Create(S: TStream);
    function ReadByte(out V: Integer): Boolean;
    function ReadBytes(Dst: PByte; N: Integer): Integer;
    function Skip(N: Integer): Boolean;
    property Consumed: Int64 read FConsumed;
  end;

constructor TGifReader.Create(S: TStream);
begin
  inherited Create;
  FS := S;
  SetLength(FBuf, 65536);
end;

function TGifReader.Fill: Boolean;
begin
  Result := False;
  if FEof then Exit;
  FLen := FS.Read(FBuf[0], Length(FBuf));
  FPos := 0;
  if FLen <= 0 then
  begin
    FLen := 0;
    FEof := True;
    Exit;
  end;
  Result := True;
end;

function TGifReader.ReadByte(out V: Integer): Boolean;
begin
  if (FPos >= FLen) and not Fill then
  begin
    V := -1;
    Exit(False);
  end;
  V := FBuf[FPos];
  Inc(FPos);
  Inc(FConsumed);
  Result := True;
end;

function TGifReader.ReadBytes(Dst: PByte; N: Integer): Integer;
var
  K: Integer;
begin
  Result := 0;
  while N > 0 do
  begin
    if (FPos >= FLen) and not Fill then Exit;
    K := Min(N, FLen - FPos);
    if Dst <> nil then
    begin
      Move(FBuf[FPos], Dst^, K);
      Inc(Dst, K);
    end;
    Inc(FPos, K);
    Inc(FConsumed, K);
    Dec(N, K);
    Inc(Result, K);
  end;
end;

function TGifReader.Skip(N: Integer): Boolean;
begin
  Result := ReadBytes(nil, N) = N;
end;

function GifDefaultLoadOptions: TGifLoadOptions;
begin
  Result.FirstFrame := 0;
  Result.LastFrame := -1;
  Result.Step := 1;
  Result.MaxFrames := 0;
  Result.MergeDelays := False;
  Result.MaxTotalPixels := 0;
end;

function GifLastNeededFrame(const Opts: TGifLoadOptions): Integer;
var
  F, St: Integer;
begin
  F := Max(0, Opts.FirstFrame);
  St := Max(1, Opts.Step);
  Result := Opts.LastFrame;
  if Opts.MaxFrames > 0 then
  begin
    if (Result < 0) or (Int64(F) + Int64(Opts.MaxFrames - 1) * St < Result) then
      Result := Integer(Min(Int64(MaxInt), Int64(F) + Int64(Opts.MaxFrames - 1) * St));
  end;
end;

function GifSelectedFrames(FrameCount: Integer; const Opts: TGifLoadOptions): Integer;
var
  F, L, St: Integer;
begin
  F := Max(0, Opts.FirstFrame);
  St := Max(1, Opts.Step);
  L := FrameCount - 1;
  if (Opts.LastFrame >= 0) and (Opts.LastFrame < L) then L := Opts.LastFrame;
  if L < F then Exit(0);
  Result := (L - F) div St + 1;
  if (Opts.MaxFrames > 0) and (Result > Opts.MaxFrames) then Result := Opts.MaxFrames;
end;

function GifEstimateLoadBytes(const Info: TGifInfo; const Opts: TGifLoadOptions): Int64;
begin
  (* kept frames + decoder canvas + index buffer *)
  Result := Int64(GifSelectedFrames(Info.FrameCount, Opts)) * Info.FrameBytes +
    Info.FrameBytes + Int64(Info.Width) * Info.Height;
end;


type
  TGifWalker = class
  public
    Rd: TGifReader;
    Stream: TStream;
    Decode: Boolean;
    Opts: TGifLoadOptions;
    OnFrame: TGifFrameEvent;
    Info: TGifInfo;
    Delivered: Integer;
    CW, CH: Integer;
    GPal: array[0..255] of TPixel;
    GCount: Integer;
    HasGPal: Boolean;
    Canvas: TRaster;
    Data, Indices: TBytes;
    FirstF, StepF, LastF, LastNeed: Integer;
    Stopped: Boolean;
    GceDelay, GceTrans, GceDisposal: Integer;
    constructor Create(S: TStream; ADecode: Boolean; const AOpts: TGifLoadOptions;
      AOnFrame: TGifFrameEvent);
    destructor Destroy; override;
    procedure Run;
    function SkipSub: Boolean;
    function ReadImage: Boolean;
    function InRange(K: Integer): Boolean;
    function Selected(K: Integer): Boolean;
    procedure Corrupt(const Msg: string);
  end;

constructor TGifWalker.Create(S: TStream; ADecode: Boolean; const AOpts: TGifLoadOptions;
  AOnFrame: TGifFrameEvent);
begin
  inherited Create;
  Stream := S;
  Rd := TGifReader.Create(S);
  Decode := ADecode;
  Opts := AOpts;
  OnFrame := AOnFrame;
  FillChar(Info, SizeOf(Info), 0);
  FirstF := Max(0, Opts.FirstFrame);
  StepF := Max(1, Opts.Step);
  LastF := Opts.LastFrame;
  LastNeed := GifLastNeededFrame(Opts);
end;

destructor TGifWalker.Destroy;
begin
  Rd.Free;
  Canvas.Free;
  inherited;
end;

function TGifWalker.InRange(K: Integer): Boolean;
begin
  Result := (K >= FirstF) and ((LastF < 0) or (K <= LastF));
end;

function TGifWalker.Selected(K: Integer): Boolean;
begin
  Result := InRange(K) and ((K - FirstF) mod StepF = 0) and
    ((Opts.MaxFrames <= 0) or (Delivered < Opts.MaxFrames));
end;

(* corrupt data inside the image stream: keep what decoded so far *)
procedure TGifWalker.Corrupt(const Msg: string);
begin
  if Delivered = 0 then GifError(Msg);
  Info.Truncated := True;
  Stopped := True;
end;

function TGifWalker.SkipSub: Boolean;
var
  N: Integer;
begin
  repeat
    if not Rd.ReadByte(N) then Exit(False);
    if not Rd.Skip(N) then Exit(False);
  until N = 0;
  Result := True;
end;

function TGifWalker.ReadImage: Boolean;
var
  D: array[0..8] of Byte;
  B: array[0..767] of Byte;
  Pal: array[0..255] of TPixel;
  FX, FY, FW, FH, Flags, PalCount, MinCode, K, N, I, X, Y, Row, Got, DataLen: Integer;
  X0, X1, Pass, Start, Step, Base, Limit, Idx: Integer;
  Interlaced, Short, Need, Sel, Stop: Boolean;
  NPix: Int64;
  RowMap: array of Integer;
  Saved: TRaster;
  SR: TIntRect;
  Dst: PPixel;
begin
  Result := False;
  if Rd.ReadBytes(@D[0], 9) < 9 then
  begin
    Info.Truncated := True;
    Exit;
  end;
  FX := D[0] or (D[1] shl 8);
  FY := D[2] or (D[3] shl 8);
  FW := D[4] or (D[5] shl 8);
  FH := D[6] or (D[7] shl 8);
  Flags := D[8];
  Interlaced := (Flags and $40) <> 0;
  if (Flags and $80) <> 0 then
  begin
    PalCount := 2 shl (Flags and 7);
    if Rd.ReadBytes(@B[0], PalCount * 3) < PalCount * 3 then
    begin
      Info.Truncated := True;
      Exit;
    end;
    for I := 0 to PalCount - 1 do Pal[I] := MakePixel(B[I * 3], B[I * 3 + 1], B[I * 3 + 2]);
    Inc(Info.LocalPalettes);
  end
  else if HasGPal then
  begin
    PalCount := GCount;
    for I := 0 to PalCount - 1 do Pal[I] := GPal[I];
  end
  else
  begin
    (* no palette at all: use a grey ramp *)
    PalCount := 256;
    for I := 0 to 255 do Pal[I] := MakePixel(I, I, I);
  end;
  K := Info.FrameCount;
  Inc(Info.FrameCount);
  Inc(Info.TotalDurationMs, GceDelay * 10);
  if Interlaced then Inc(Info.Interlaced);
  if GceTrans >= 0 then Info.Transparency := True;
  if not Rd.ReadByte(MinCode) then
  begin
    Info.Truncated := True;
    Exit;
  end;
  Need := Decode and not Stopped and ((LastNeed < 0) or (K <= LastNeed));
  if not Need then
  begin
    if not SkipSub then
    begin
      Info.Truncated := True;
      Exit;
    end;
    if Decode then
    begin
      if Opts.MergeDelays and InRange(K) and (Delivered > 0) and Assigned(OnFrame) then
      begin
        Stop := False;
        OnFrame(K, nil, GceDelay * 10, GceDisposal, Stop);
        if Stop then Exit;
      end;
      (* nothing after this frame can matter any more *)
      if (LastNeed >= 0) and (K >= LastNeed) and
        not (Opts.MergeDelays and ((LastF < 0) or (K < LastF))) then Exit;
    end;
    Exit(True);
  end;

  (* join the data sub-blocks *)
  DataLen := 0;
  Short := False;
  repeat
    if not Rd.ReadByte(N) then
    begin
      Short := True;
      Break;
    end;
    if N > 0 then
    begin
      if DataLen + N > Length(Data) then
        SetLength(Data, Max(DataLen + N, Length(Data) * 2 + 4096));
      I := Rd.ReadBytes(@Data[DataLen], N);
      Inc(DataLen, I);
      if I < N then
      begin
        Short := True;
        Break;
      end;
    end;
  until N = 0;
  if Short then
  begin
    (* a file cut inside its first image has nothing complete to keep *)
    if Delivered = 0 then GifError('unexpected end of data');
    Info.Truncated := True;
  end;

  NPix := Int64(FW) * FH;
  if (NPix > 16 * 1000 * 1000) and (NPix > Int64(DataLen + 1) * 4096) then
  begin
    Corrupt('frame too large for its data');
    Exit;
  end;
  if NPix > 256 * 1000 * 1000 then
  begin
    Corrupt('frame too large');
    Exit;
  end;
  if (MinCode < 1) or (MinCode > 11) then
  begin
    Corrupt('bad LZW code size');
    Exit;
  end;
  if Length(Indices) < NPix then
  begin
    SetLength(Indices, 0);
    SetLength(Indices, NPix);
  end;
  Got := 0;
  if (NPix > 0) and (DataLen > 0) then
    Got := LzwDecode(@Data[0], DataLen, MinCode, @Indices[0], Integer(NPix));
  if Short then
    Limit := Got
  else
  begin
    (* short data in a complete file: fill with the transparent/first index *)
    if GceTrans >= 0 then Idx := GceTrans else Idx := 0;
    if NPix > Got then FillChar(Indices[Got], NPix - Got, Idx);
    Limit := Integer(NPix);
  end;
  if Canvas = nil then Canvas := TRaster.Create(CW, CH, clTransparentPx);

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

  SR := IntRect(Min(FX, CW), Min(FY, CH), Min(CW, FX + FW), Min(CH, FY + FH));
  Saved := nil;
  try
    if (GceDisposal = 3) and not RectIsEmpty(SR) then
    begin
      Saved := TRaster.Create(RectWidth(SR), RectHeight(SR));
      Saved.CopyRect(Canvas, SR, 0, 0);
    end;
    X0 := 0;
    X1 := Min(FW, CW - FX);
    for Row := 0 to FH - 1 do
    begin
      Base := Row * FW;
      if Base >= Limit then Break;
      Y := FY + RowMap[Row];
      if Y >= CH then Continue;
      if X1 <= X0 then Continue;
      Dst := Canvas.PixelPtr(FX + X0, Y);
      for X := X0 to X1 - 1 do
      begin
        if Base + X >= Limit then Break;
        I := Indices[Base + X];
        if I <> GceTrans then
        begin
          if I < PalCount then Dst^ := Pal[I] else Dst^ := clBlackPx;
        end;
        Inc(Dst);
      end;
    end;
    Sel := Selected(K);
    if Sel then
    begin
      Inc(Delivered);
      if Assigned(OnFrame) then
      begin
        Stop := False;
        OnFrame(K, Canvas, GceDelay * 10, GceDisposal, Stop);
        if Stop then Stopped := True;
      end;
    end
    else if Opts.MergeDelays and InRange(K) and (Delivered > 0) and Assigned(OnFrame) then
    begin
      Stop := False;
      OnFrame(K, nil, GceDelay * 10, GceDisposal, Stop);
      if Stop then Stopped := True;
    end;
    (* disposal for the next frame *)
    if (GceDisposal = 2) and not RectIsEmpty(SR) then
    begin
      for Y := SR.Top to SR.Bottom - 1 do
      begin
        Dst := Canvas.PixelPtr(SR.Left, Y);
        for X := SR.Left to SR.Right - 1 do
        begin
          Dst^ := clTransparentPx;
          Inc(Dst);
        end;
      end;
    end
    else if (GceDisposal = 3) and (Saved <> nil) then
      Canvas.CopyRect(Saved, IntRect(0, 0, Saved.Width, Saved.Height), SR.Left, SR.Top);
  finally
    Saved.Free;
  end;
  if Short or Stopped then Exit;
  if (Opts.MaxFrames > 0) and (Delivered >= Opts.MaxFrames) and not Opts.MergeDelays then Exit;
  Result := True;
end;

procedure TGifWalker.Run;
var
  H: array[0..12] of Byte;
  B: array[0..767] of Byte;
  App: array[0..255] of Byte;
  Flags, C, Lbl, N, I, M: Integer;
  Remain: Int64;
  Name: string;
begin
  if Rd.ReadBytes(@H[0], 13) < 13 then GifError('not a GIF file');
  if (H[0] <> Ord('G')) or (H[1] <> Ord('I')) or (H[2] <> Ord('F')) or
    (H[3] <> Ord('8')) or not (H[4] in [Ord('7'), Ord('9')]) or (H[5] <> Ord('a')) then
    GifError('not a GIF file');
  CW := H[6] or (H[7] shl 8);
  CH := H[8] or (H[9] shl 8);
  Flags := H[10];
  if (CW <= 0) or (CH <= 0) or (CW > MaxGifDim) or (CH > MaxGifDim) then
    GifError('invalid canvas size');
  if Decode and (Int64(CW) * CH > 16 * 1000 * 1000) then
  begin
    (* refuse canvases that are absurdly large compared with the data *)
    try
      Remain := Stream.Size - Stream.Position + 13;
    except
      Remain := -1;
    end;
    if (Remain >= 0) and (Int64(CW) * CH > Remain * 4096) then
      GifError('canvas too large for file');
  end;
  Info.Width := CW;
  Info.Height := CH;
  Info.FrameBytes := Int64(CW) * CH * 4;
  HasGPal := (Flags and $80) <> 0;
  Info.GlobalPalette := HasGPal;
  GceDelay := 0; GceTrans := -1; GceDisposal := 0;
  try
    if HasGPal then
    begin
      GCount := 2 shl (Flags and 7);
      if Rd.ReadBytes(@B[0], GCount * 3) < GCount * 3 then
      begin
        Info.Truncated := True;
        Exit;
      end;
      for I := 0 to GCount - 1 do GPal[I] := MakePixel(B[I * 3], B[I * 3 + 1], B[I * 3 + 2]);
    end;
    while True do
    begin
      if not Rd.ReadByte(C) then
      begin
        Info.Truncated := True;
        Break;
      end;
      if C = $3B then Break
      else if C = $21 then
      begin
        if not Rd.ReadByte(Lbl) then begin Info.Truncated := True; Break; end;
        if Lbl = $F9 then
        begin
          if not Rd.ReadByte(N) then begin Info.Truncated := True; Break; end;
          if Rd.ReadBytes(@App[0], N) < N then begin Info.Truncated := True; Break; end;
          if N >= 4 then
          begin
            GceDisposal := (App[0] shr 2) and 7;
            GceDelay := App[1] or (Integer(App[2]) shl 8);
            if (App[0] and 1) <> 0 then GceTrans := App[3] else GceTrans := -1;
          end;
          if (N > 0) and not SkipSub then begin Info.Truncated := True; Break; end;
        end
        else if Lbl = $FF then
        begin
          if not Rd.ReadByte(N) then begin Info.Truncated := True; Break; end;
          if Rd.ReadBytes(@App[0], N) < N then begin Info.Truncated := True; Break; end;
          Name := '';
          for I := 0 to Min(N, 11) - 1 do Name := Name + Chr(App[I]);
          if N > 0 then
          begin
            if (Name = 'NETSCAPE2.0') or (Name = 'ANIMEXTS1.0') then
            begin
              repeat
                if not Rd.ReadByte(M) then begin Info.Truncated := True; Break; end;
                if Rd.ReadBytes(@App[0], M) < M then begin Info.Truncated := True; Break; end;
                if (M >= 3) and (App[0] = 1) then
                begin
                  Info.LoopCount := App[1] or (Integer(App[2]) shl 8);
                  Info.HasLoop := True;
                end;
              until M = 0;
              if Info.Truncated then Break;
            end
            else if not SkipSub then begin Info.Truncated := True; Break; end;
          end;
        end
        else if not SkipSub then begin Info.Truncated := True; Break; end;
      end
      else if C = $2C then
      begin
        if not ReadImage then Break;
        GceDelay := 0; GceTrans := -1; GceDisposal := 0;
      end
      else if C = 0 then
        Continue (* stray padding *)
      else
      begin
        if Info.FrameCount = 0 then GifError('unknown block type');
        (* garbage after images: stop, keep what we have *)
        Info.Truncated := True;
        Break;
      end;
    end;
  finally
    Info.FileBytes := Rd.Consumed;
    Info.DecodedBytes := Int64(Info.FrameCount) * Info.FrameBytes;
  end;
end;

function GifDecodeStream(S: TStream; const Opts: TGifLoadOptions; OnFrame: TGifFrameEvent;
  out Info: TGifInfo): Integer;
var
  W: TGifWalker;
begin
  FillChar(Info, SizeOf(Info), 0);
  W := TGifWalker.Create(S, True, Opts, OnFrame);
  try
    try
      W.Run;
    except
      on E: EImgFormat do raise;
      on E: EAbort do raise;
      on E: Exception do
        raise EImgFormat.Create('GIF: corrupt data (' + E.Message + ')');
    end;
    Info := W.Info;
    Result := W.Delivered;
  finally
    W.Free;
  end;
end;

function GifScan(S: TStream; out Info: TGifInfo): Boolean;
var
  W: TGifWalker;
  Pos0: Int64;
begin
  FillChar(Info, SizeOf(Info), 0);
  try
    Pos0 := S.Position;
  except
    Pos0 := -1;
  end;
  W := TGifWalker.Create(S, False, GifDefaultLoadOptions, nil);
  try
    try
      W.Run;
      Result := True;
    except
      on E: Exception do
        Result := W.Info.Width > 0;
    end;
    Info := W.Info;
  finally
    W.Free;
    if Pos0 >= 0 then
      try
        S.Position := Pos0;
      except
      end;
  end;
end;

function GifScanFile(const FileName: string; out Info: TGifInfo): Boolean;
var
  FS: TFileStream;
begin
  FS := TFileStream.Create(FileName, fmOpenRead or fmShareDenyWrite);
  try
    Result := GifScan(FS, Info);
  finally
    FS.Free;
  end;
end;

(* ---------- TGifAnimation loading ---------- *)

procedure TGifAnimation.DoLoadFrame(SourceIndex: Integer; Canvas: TRaster; DelayMs,
  Disposal: Integer; var Stop: Boolean);
var
  F: TGifFrame;
begin
  if Canvas = nil then
  begin
    if FMerge and (FrameCount > 0) then
      Frame(FrameCount - 1).DelayMs := Frame(FrameCount - 1).DelayMs + DelayMs;
    Exit;
  end;
  Inc(FKeptPixels, Int64(Canvas.Width) * Canvas.Height);
  if (FMaxPixels > 0) and (FKeptPixels > FMaxPixels) then
    GifError('animation too large (load fewer frames)');
  F := AddFrame(Canvas.Clone, DelayMs);
  F.Disposal := Disposal;
  F.SourceIndex := SourceIndex;
end;

procedure TGifAnimation.LoadFromStreamEx(S: TStream; const Opts: TGifLoadOptions);
var
  Info: TGifInfo;
begin
  Clear;
  Width := 0; Height := 0;
  Truncated := False;
  SourceFrameCount := 0;
  FMerge := Opts.MergeDelays;
  FKeptPixels := 0;
  if Opts.MaxTotalPixels = 0 then FMaxPixels := MaxTotalFramePixels
  else FMaxPixels := Opts.MaxTotalPixels;
  try
    GifDecodeStream(S, Opts, DoLoadFrame, Info);
  except
    Clear;
    raise;
  end;
  if FrameCount = 0 then GifError('no images in file');
  Width := Info.Width;
  Height := Info.Height;
  LoopCount := Info.LoopCount;
  Transparent := Info.Transparency;
  Truncated := Info.Truncated;
  SourceFrameCount := Info.FrameCount;
end;

procedure TGifAnimation.LoadFromStream(S: TStream);
begin
  LoadFromStreamEx(S, GifDefaultLoadOptions);
end;

procedure TGifAnimation.LoadFromFileEx(const FileName: string; const Opts: TGifLoadOptions);
var
  FS: TFileStream;
begin
  FS := TFileStream.Create(FileName, fmOpenRead or fmShareDenyWrite);
  try
    LoadFromStreamEx(FS, Opts);
  finally
    FS.Free;
  end;
end;

procedure TGifAnimation.LoadFromFile(const FileName: string);
begin
  LoadFromFileEx(FileName, GifDefaultLoadOptions);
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
