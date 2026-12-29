unit ImgAnim;

(*
  FMXPaint - animation engine (frame-per-object, in the manner of the
  classic animated-GIF builders).

  Frame model
  - Every object of a document is one frame; the frame order is the object
    order (Objects[0] first).
  - "Background stays visible" mode: Objects[0] is not a frame of its own
    but is drawn under every frame. Frames are then Objects[1..Count-1]
    (a document with a single object still has that one frame).
  - ImgCore has no metadata, so animation settings live in bracket tags at
    the end of object names:
        'Frame 3 [120ms]'                 frame delay in milliseconds
        'Background [100ms] [loop 2] [bg]' on Objects[0]: loop count
                                          (0 = forever) and background mode
    Tags are parsed in any order and written back in the order above.
    Missing tags mean: delay 100 ms, loop 0 (forever), background mode off.
  - Frames are rendered whatever their Visible flag (all objects are
    frames); the background in background mode is drawn only when visible.

  Export builds a TGifAnimation (ImgGif) with optional optimisation:
  - one shared palette for all frames (exact when the frames use few
    enough colours, else a median-cut palette of a sample of every frame),
  - opaque animations: every frame after the first is cropped to the
    rectangle that changed against the previous frame (GIF delta frames,
    "leave in place" disposal),
  - animations with transparency: ImgGif writes "restore to background"
    disposal, so each frame is cropped to the box of its own visible
    pixels instead.

  Compiles with Free Pascal ({$MODE DELPHI}) and Delphi 11+.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgGif;

const
  AnimDefaultDelayMs = 100;
  AnimMinDelayMs = 10;
  AnimMaxDelayMs = 655350;

type
  TAnimTags = record
    HasDelay: Boolean;
    DelayMs: Integer;
    HasLoop: Boolean;
    LoopCount: Integer;
    KeepBackground: Boolean;
  end;

  TAnimTweenMode = (atmAuto, atmCrossFade, atmPosition);

  TAnimExportOptions = record
    MaxColors: Integer;    (* 2..256 *)
    Dither: TGifDither;
    Optimize: Boolean;     (* shared palette + cropped delta frames *)
    LoopCount: Integer;    (* 0 = forever; -1 = use the document's setting *)
    (* extras (AnimDefaultExportOptions sets them) *)
    Lossy: Integer;        (* 0 = exact, 1..200 = LZW-guided colour errors *)
    PaletteMode: TGifPaletteMode; (* with Optimize: auto / one shared / per frame *)
  end;

  TAnimExportStats = record
    FrameCount: Integer;
    Transparent: Boolean;
    SharedPalette: Boolean;  (* frames were mapped to / fit one palette *)
    ExactColors: Boolean;    (* no colour reduction was needed *)
    PixelsFull: Int64;       (* frames * width * height *)
    PixelsWritten: Int64;    (* pixels in the (cropped) frames written *)
    Bytes: Int64;            (* encoded size, set by AnimEncodeGif / AnimEstimateGifSize *)
    (* extras, set by AnimEncodeGif *)
    LocalPalettes: Integer;  (* frames written with their own palette *)
    HoldPixels: Int64;       (* written pixels coded as "unchanged" *)
    LossyFrames: Integer;    (* frames where LZW-guided colour errors were kept *)
  end;

(* ---- name tags ---- *)
procedure AnimParseName(const Name: string; out Base: string; out Tags: TAnimTags);
function AnimBuildName(const Base: string; const Tags: TAnimTags): string;
function AnimBaseName(const Name: string): string;

(* ---- per-object / document settings ---- *)
function AnimFrameDelay(Obj: TImgObject): Integer;
procedure AnimSetFrameDelay(Obj: TImgObject; DelayMs: Integer);
function AnimLoopCount(Doc: TImgDocument): Integer;
procedure AnimSetLoopCount(Doc: TImgDocument; Loop: Integer);
function AnimKeepBackground(Doc: TImgDocument): Boolean;
procedure AnimSetKeepBackground(Doc: TImgDocument; Keep: Boolean);

(* ---- frame <-> object mapping ---- *)
function AnimFrameCount(Doc: TImgDocument): Integer;
function AnimFirstFrameObject(Doc: TImgDocument): Integer;      (* 0 or 1 *)
function AnimFrameObjectIndex(Doc: TImgDocument; Frame: Integer): Integer;
(* frame of an object index, -1 for the background in background mode *)
function AnimFrameOfObject(Doc: TImgDocument; ObjIndex: Integer): Integer;
function AnimTotalMs(Doc: TImgDocument): Integer;
function AnimNominalFps(Doc: TImgDocument): Double;

(* ---- rendering ---- *)
(* Dest is resized to the document size; transparent where nothing is drawn *)
procedure AnimRenderFrame(Doc: TImgDocument; Frame: Integer; Dest: TRaster);
(* Frame with up to Before previous and After next frames drawn under it at
   reduced opacity (Opacity for the nearest, fading for farther ones). *)
procedure AnimRenderOnion(Doc: TImgDocument; Frame: Integer; Dest: TRaster;
  Before, After: Integer; Opacity: Byte);

(* ---- editing (callers push undo first) ---- *)
(* duplicates the active object as a new frame right above it; returns its object index *)
function AnimAddFrame(Doc: TImgDocument): Integer;
(* deletes the frame; False when it is the last frame *)
function AnimDeleteFrame(Doc: TImgDocument; Frame: Integer): Boolean;
(* moves a frame by Delta places; returns the new frame index *)
function AnimMoveFrame(Doc: TImgDocument; Frame, Delta: Integer): Integer;
(* True when A and B hold identical pixels at different positions *)
function AnimSameImage(A, B: TImgObject): Boolean;
(* Inserts Count in-between objects after object IndexA (towards IndexB).
   atmAuto uses position interpolation when AnimSameImage, else cross-fade.
   atmPosition always moves a copy of A towards B's position.
   Returns the number of objects inserted. *)
function AnimTween(Doc: TImgDocument; IndexA, IndexB, Count: Integer;
  Mode: TAnimTweenMode): Integer;

(* ---- GIF ---- *)
function AnimDefaultExportOptions: TAnimExportOptions;
function AnimBuildGif(Doc: TImgDocument; const Opts: TAnimExportOptions;
  out Stats: TAnimExportStats): TGifAnimation;
procedure AnimEncodeGif(Doc: TImgDocument; const Opts: TAnimExportOptions;
  S: TStream; out Stats: TAnimExportStats);
function AnimEstimateGifSize(Doc: TImgDocument; const Opts: TAnimExportOptions): Int64;
procedure AnimExportGifFile(Doc: TImgDocument; const FileName: string;
  const Opts: TAnimExportOptions);
(* Every GIF frame becomes an object (full canvas) with its delay tag *)
function AnimDocumentFromGif(Anim: TGifAnimation): TImgDocument;
function AnimImportGifFile(const FileName: string): TImgDocument;
function AnimImportGifStream(S: TStream): TImgDocument;
(* extra: imports only the frames Opts selects; the frames' rasters are
   moved, not copied, so peak memory is one set of frames *)
function AnimImportGifStreamEx(S: TStream; const Opts: TGifLoadOptions): TImgDocument;
function AnimImportGifFileEx(const FileName: string; const Opts: TGifLoadOptions): TImgDocument;

implementation

(* ---------- tags ---------- *)

procedure ClearTags(out Tags: TAnimTags);
begin
  Tags.HasDelay := False;
  Tags.DelayMs := AnimDefaultDelayMs;
  Tags.HasLoop := False;
  Tags.LoopCount := 0;
  Tags.KeepBackground := False;
end;

function ParseIntStr(const S: string; out V: Integer): Boolean;
var
  I: Integer;
begin
  Result := (S <> '') and (Length(S) <= 9);
  if not Result then Exit;
  for I := 1 to Length(S) do
    if (S[I] < '0') or (S[I] > '9') then Exit(False);
  V := StrToInt(S);
end;

(* interprets one tag body; False if it is not one of ours *)
function ApplyTag(const Body: string; var Tags: TAnimTags): Boolean;
var
  S: string;
  V: Integer;
begin
  Result := False;
  S := LowerCase(Trim(Body));
  if S = 'bg' then
  begin
    Tags.KeepBackground := True;
    Exit(True);
  end;
  if (Length(S) > 2) and (Copy(S, Length(S) - 1, 2) = 'ms') then
    if ParseIntStr(Trim(Copy(S, 1, Length(S) - 2)), V) then
    begin
      Tags.HasDelay := True;
      Tags.DelayMs := V;
      Exit(True);
    end;
  if Copy(S, 1, 4) = 'loop' then
    if ParseIntStr(Trim(Copy(S, 5, MaxInt)), V) then
    begin
      Tags.HasLoop := True;
      Tags.LoopCount := V;
      Exit(True);
    end;
end;

procedure AnimParseName(const Name: string; out Base: string; out Tags: TAnimTags);
var
  S: string;
  P: Integer;
begin
  ClearTags(Tags);
  S := TrimRight(Name);
  while (Length(S) > 0) and (S[Length(S)] = ']') do
  begin
    P := Length(S) - 1;
    while (P >= 1) and (S[P] <> '[') and (S[P] <> ']') do Dec(P);
    if (P < 1) or (S[P] <> '[') then Break;
    if not ApplyTag(Copy(S, P + 1, Length(S) - P - 1), Tags) then Break;
    S := TrimRight(Copy(S, 1, P - 1));
  end;
  Base := S;
end;

function AnimBuildName(const Base: string; const Tags: TAnimTags): string;
begin
  Result := Base;
  if Tags.HasDelay then Result := Result + Format(' [%dms]', [Tags.DelayMs]);
  if Tags.HasLoop then Result := Result + Format(' [loop %d]', [Tags.LoopCount]);
  if Tags.KeepBackground then Result := Result + ' [bg]';
  Result := Trim(Result);
end;

function AnimBaseName(const Name: string): string;
var
  T: TAnimTags;
begin
  AnimParseName(Name, Result, T);
end;

(* ---------- settings ---------- *)

function AnimFrameDelay(Obj: TImgObject): Integer;
var
  B: string;
  T: TAnimTags;
begin
  AnimParseName(Obj.Name, B, T);
  Result := EnsureRange(T.DelayMs, AnimMinDelayMs, AnimMaxDelayMs);
end;

procedure AnimSetFrameDelay(Obj: TImgObject; DelayMs: Integer);
var
  B: string;
  T: TAnimTags;
begin
  AnimParseName(Obj.Name, B, T);
  T.HasDelay := True;
  T.DelayMs := EnsureRange(DelayMs, AnimMinDelayMs, AnimMaxDelayMs);
  Obj.Name := AnimBuildName(B, T);
end;

function AnimLoopCount(Doc: TImgDocument): Integer;
var
  B: string;
  T: TAnimTags;
begin
  AnimParseName(Doc[0].Name, B, T);
  Result := Max(0, T.LoopCount);
end;

procedure AnimSetLoopCount(Doc: TImgDocument; Loop: Integer);
var
  B: string;
  T: TAnimTags;
begin
  AnimParseName(Doc[0].Name, B, T);
  T.HasLoop := True;
  T.LoopCount := EnsureRange(Loop, 0, 65535);
  Doc[0].Name := AnimBuildName(B, T);
end;

function AnimKeepBackground(Doc: TImgDocument): Boolean;
var
  B: string;
  T: TAnimTags;
begin
  AnimParseName(Doc[0].Name, B, T);
  Result := T.KeepBackground;
end;

procedure AnimSetKeepBackground(Doc: TImgDocument; Keep: Boolean);
var
  B: string;
  T: TAnimTags;
begin
  AnimParseName(Doc[0].Name, B, T);
  T.KeepBackground := Keep;
  Doc[0].Name := AnimBuildName(B, T);
end;

(* ---------- mapping ---------- *)

function AnimFirstFrameObject(Doc: TImgDocument): Integer;
begin
  if AnimKeepBackground(Doc) and (Doc.Count > 1) then Result := 1 else Result := 0;
end;

function AnimFrameCount(Doc: TImgDocument): Integer;
begin
  if Doc = nil then Exit(0);
  Result := Doc.Count - AnimFirstFrameObject(Doc);
end;

function AnimFrameObjectIndex(Doc: TImgDocument; Frame: Integer): Integer;
begin
  Result := Frame + AnimFirstFrameObject(Doc);
end;

function AnimFrameOfObject(Doc: TImgDocument; ObjIndex: Integer): Integer;
begin
  Result := ObjIndex - AnimFirstFrameObject(Doc);
  if Result < 0 then Result := -1;
end;

function AnimTotalMs(Doc: TImgDocument): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to AnimFrameCount(Doc) - 1 do
    Inc(Result, AnimFrameDelay(Doc[AnimFrameObjectIndex(Doc, I)]));
end;

function AnimNominalFps(Doc: TImgDocument): Double;
var
  T: Integer;
begin
  T := AnimTotalMs(Doc);
  if T <= 0 then Result := 0
  else Result := AnimFrameCount(Doc) * 1000 / T;
end;

(* ---------- rendering ---------- *)

procedure PrepareDest(Doc: TImgDocument; Dest: TRaster);
var
  Bg: TImgObject;
begin
  Dest.SetSize(Doc.Width, Doc.Height);
  Dest.Clear(clTransparentPx);
  if AnimFirstFrameObject(Doc) = 1 then
  begin
    Bg := Doc[0];
    if Bg.Visible then Dest.Draw(Bg.Raster, Bg.Left, Bg.Top, Bg.Opacity, Bg.BlendMode);
  end;
end;

procedure AnimRenderFrame(Doc: TImgDocument; Frame: Integer; Dest: TRaster);
var
  Obj: TImgObject;
begin
  PrepareDest(Doc, Dest);
  if (Frame < 0) or (Frame >= AnimFrameCount(Doc)) then Exit;
  Obj := Doc[AnimFrameObjectIndex(Doc, Frame)];
  Dest.Draw(Obj.Raster, Obj.Left, Obj.Top, Obj.Opacity, Obj.BlendMode);
end;

procedure AnimRenderOnion(Doc: TImgDocument; Frame: Integer; Dest: TRaster;
  Before, After: Integer; Opacity: Byte);
var
  K, F, N, Op: Integer;
  Obj: TImgObject;
begin
  PrepareDest(Doc, Dest);
  N := AnimFrameCount(Doc);
  if (Frame < 0) or (Frame >= N) then Exit;
  (* farthest first, so nearer ghosts are on top *)
  for K := Before downto 1 do
  begin
    F := Frame - K;
    if F < 0 then Continue;
    Obj := Doc[AnimFrameObjectIndex(Doc, F)];
    Op := (Opacity * (Before - K + 1)) div Before;
    Dest.Draw(Obj.Raster, Obj.Left, Obj.Top, (Op * Obj.Opacity) div 255, bmNormal);
  end;
  for K := After downto 1 do
  begin
    F := Frame + K;
    if F >= N then Continue;
    Obj := Doc[AnimFrameObjectIndex(Doc, F)];
    Op := (Opacity * (After - K + 1)) div After;
    Dest.Draw(Obj.Raster, Obj.Left, Obj.Top, (Op * Obj.Opacity) div 255, bmNormal);
  end;
  Obj := Doc[AnimFrameObjectIndex(Doc, Frame)];
  Dest.Draw(Obj.Raster, Obj.Left, Obj.Top, Obj.Opacity, Obj.BlendMode);
end;

(* ---------- editing ---------- *)

function NextFrameName(Doc: TImgDocument): string;
var
  I, N, V: Integer;
  B: string;
  T: TAnimTags;
begin
  N := 0;
  for I := 0 to Doc.Count - 1 do
  begin
    AnimParseName(Doc[I].Name, B, T);
    if (Copy(B, 1, 6) = 'Frame ') and ParseIntStr(Copy(B, 7, MaxInt), V) then
      N := Max(N, V);
  end;
  Result := 'Frame ' + IntToStr(Max(N, AnimFrameCount(Doc)) + 1);
end;

function AnimAddFrame(Doc: TImgDocument): Integer;
var
  Src, Obj: TImgObject;
  Idx, Delay: Integer;
  T: TAnimTags;
  B: string;
begin
  Idx := Doc.ActiveIndex;
  if (Idx < 0) or (Idx >= Doc.Count) then Idx := Doc.Count - 1;
  Src := Doc[Idx];
  Delay := AnimFrameDelay(Src);
  Obj := Src.Clone;
  ClearTags(T);
  T.HasDelay := True;
  T.DelayMs := Delay;
  B := NextFrameName(Doc);
  Obj.Name := AnimBuildName(B, T);
  Obj.Visible := True;
  Doc.ActiveIndex := Idx;
  Doc.AddObject(Obj);
  Result := Doc.ActiveIndex;
end;

function AnimDeleteFrame(Doc: TImgDocument; Frame: Integer): Boolean;
var
  Idx: Integer;
  B: string;
  T, T0: TAnimTags;
begin
  Result := False;
  if (Frame < 0) or (Frame >= AnimFrameCount(Doc)) or (AnimFrameCount(Doc) <= 1) then Exit;
  Idx := AnimFrameObjectIndex(Doc, Frame);
  if Doc.Count <= 1 then Exit;
  if Idx = 0 then
  begin
    (* the document-wide tags live on Objects[0]: hand them to the new first object *)
    AnimParseName(Doc[0].Name, B, T0);
    AnimParseName(Doc[1].Name, B, T);
    T.HasLoop := T0.HasLoop;
    T.LoopCount := T0.LoopCount;
    T.KeepBackground := False;
    Doc[1].Name := AnimBuildName(B, T);
  end;
  Doc.DeleteObject(Idx);
  Result := True;
end;

function AnimMoveFrame(Doc: TImgDocument; Frame, Delta: Integer): Integer;
var
  N, NewF, FromIdx, ToIdx: Integer;
  B0, B1: string;
  T0, T1: TAnimTags;
  Loop: Boolean;
  LoopN: Integer;
begin
  N := AnimFrameCount(Doc);
  Result := Frame;
  if (Frame < 0) or (Frame >= N) then Exit;
  NewF := EnsureRange(Frame + Delta, 0, N - 1);
  if NewF = Frame then Exit;
  FromIdx := AnimFrameObjectIndex(Doc, Frame);
  ToIdx := AnimFrameObjectIndex(Doc, NewF);
  if (FromIdx = 0) or (ToIdx = 0) then
  begin
    (* keep the document tags on whatever ends up at index 0 *)
    AnimParseName(Doc[0].Name, B0, T0);
    Loop := T0.HasLoop;
    LoopN := T0.LoopCount;
    T0.HasLoop := False;
    Doc[0].Name := AnimBuildName(B0, T0);
    Doc.MoveObject(FromIdx, ToIdx);
    AnimParseName(Doc[0].Name, B1, T1);
    T1.HasLoop := Loop;
    T1.LoopCount := LoopN;
    Doc[0].Name := AnimBuildName(B1, T1);
  end
  else
    Doc.MoveObject(FromIdx, ToIdx);
  Doc.ActiveIndex := ToIdx;
  Result := NewF;
end;

function AnimSameImage(A, B: TImgObject): Boolean;
var
  I: Integer;
  PA, PB: PPixel;
begin
  Result := False;
  if (A.Raster.Width <> B.Raster.Width) or (A.Raster.Height <> B.Raster.Height) then Exit;
  if (A.Left = B.Left) and (A.Top = B.Top) then Exit;
  if A.Raster.Width * A.Raster.Height = 0 then Exit;
  PA := A.Raster.PixelPtr(0, 0);
  PB := B.Raster.PixelPtr(0, 0);
  for I := 0 to A.Raster.Width * A.Raster.Height - 1 do
  begin
    if (PA^.A <> PB^.A) or ((PA^.A <> 0) and
      ((PA^.R <> PB^.R) or (PA^.G <> PB^.G) or (PA^.B <> PB^.B))) then Exit;
    Inc(PA); Inc(PB);
  end;
  Result := True;
end;

function PixelAtDoc(Obj: TImgObject; X, Y: Integer): TPixel; inline;
begin
  X := X - Obj.Left;
  Y := Y - Obj.Top;
  if (X < 0) or (Y < 0) or (X >= Obj.Raster.Width) or (Y >= Obj.Raster.Height) then
    Result := clTransparentPx
  else
    Result := Obj.Raster.PixelPtr(X, Y)^;
end;

(* premultiplied cross-fade, T in 0..1 *)
function CrossFadePixel(const A, B: TPixel; T: Single): TPixel;
var
  WA, WB, OA: Single;
begin
  WA := A.A * (1 - T);
  WB := B.A * T;
  OA := WA + WB;
  if OA < 0.5 then
  begin
    Result := clTransparentPx;
    Exit;
  end;
  Result.R := ClampF255((A.R * WA + B.R * WB) / OA);
  Result.G := ClampF255((A.G * WA + B.G * WB) / OA);
  Result.B := ClampF255((A.B * WA + B.B * WB) / OA);
  Result.A := ClampF255(OA);
end;

function AnimTween(Doc: TImgDocument; IndexA, IndexB, Count: Integer;
  Mode: TAnimTweenMode): Integer;
var
  A, B, Obj: TImgObject;
  K, X, Y, Tmp, DA, DB: Integer;
  T: Single;
  U: TIntRect;
  UsePos: Boolean;
  Tags: TAnimTags;
  Base: string;
  P: PPixel;
begin
  Result := 0;
  if (IndexA < 0) or (IndexB < 0) or (IndexA >= Doc.Count) or (IndexB >= Doc.Count) or
    (IndexA = IndexB) or (Count < 1) then Exit;
  if IndexA > IndexB then
  begin
    Tmp := IndexA; IndexA := IndexB; IndexB := Tmp;
  end;
  A := Doc[IndexA];
  B := Doc[IndexB];
  case Mode of
    atmPosition: UsePos := True;
    atmCrossFade: UsePos := False;
  else
    UsePos := AnimSameImage(A, B);
  end;
  DA := AnimFrameDelay(A);
  DB := AnimFrameDelay(B);
  U := UnionIntRect(A.DocRect, B.DocRect);
  Doc.BeginUpdate;
  try
    for K := 1 to Count do
    begin
      T := K / (Count + 1);
      if UsePos then
      begin
        Obj := A.Clone;
        Obj.Left := Round(A.Left + (B.Left - A.Left) * T);
        Obj.Top := Round(A.Top + (B.Top - A.Top) * T);
      end
      else
      begin
        Obj := TImgObject.Create('', Max(1, RectWidth(U)), Max(1, RectHeight(U)));
        Obj.Left := U.Left;
        Obj.Top := U.Top;
        Obj.BlendMode := A.BlendMode;
        for Y := 0 to Obj.Raster.Height - 1 do
        begin
          P := Obj.Raster.PixelPtr(0, Y);
          for X := 0 to Obj.Raster.Width - 1 do
          begin
            P^ := CrossFadePixel(PixelAtDoc(A, U.Left + X, U.Top + Y),
              PixelAtDoc(B, U.Left + X, U.Top + Y), T);
            Inc(P);
          end;
        end;
      end;
      Obj.Opacity := ClampF255(A.Opacity + (B.Opacity - A.Opacity) * T);
      Obj.Visible := True;
      Obj.Locked := False;
      ClearTags(Tags);
      Tags.HasDelay := True;
      Tags.DelayMs := Round(DA + (DB - DA) * T);
      Base := Format('Tween %d', [K]);
      Obj.Name := AnimBuildName(Base, Tags);
      Doc.ActiveIndex := IndexA + K - 1;
      Doc.AddObject(Obj);
      Inc(Result);
    end;
  finally
    Doc.EndUpdate;
  end;
  Doc.Changed;
end;

(* ---------- GIF export ---------- *)

function AnimDefaultExportOptions: TAnimExportOptions;
begin
  Result.MaxColors := 256;
  Result.Dither := gdFloydSteinberg;
  Result.Optimize := True;
  Result.LoopCount := -1;
  Result.Lossy := 0;
  Result.PaletteMode := gpAuto;
end;

type
  TRasterArray = array of TRaster;
  TAnimIntArray = array of Integer;

  TColorSet = record
    Keys: array of Integer;
    Mask, Count: Integer;
  end;

function SetSlot(Key: Integer): Integer; inline;
begin
  Result := Key xor (Key shr 9) xor (Key shr 17) xor ((Key and $1FF) shl 7);
end;

(* adds the colours of R (pixels with alpha < 128 skipped when SkipTrans);
   False once more than Limit distinct colours were seen *)
function CollectInto(var CS: TColorSet; R: TRaster; SkipTrans: Boolean; Limit: Integer): Boolean;
var
  I, S, Key: Integer;
  P: PPixel;
begin
  Result := True;
  if R.Width * R.Height = 0 then Exit;
  P := R.PixelPtr(0, 0);
  for I := 0 to R.Width * R.Height - 1 do
  begin
    if not (SkipTrans and (P^.A < 128)) then
    begin
      Key := (Integer(P^.R) shl 16) or (Integer(P^.G) shl 8) or P^.B;
      S := SetSlot(Key) and CS.Mask;
      while (CS.Keys[S] <> -1) and (CS.Keys[S] <> Key) do S := (S + 1) and CS.Mask;
      if CS.Keys[S] = -1 then
      begin
        if CS.Count >= Limit then Exit(False);
        CS.Keys[S] := Key;
        Inc(CS.Count);
      end;
    end;
    Inc(P);
  end;
end;

(* box of pixels that differ between A and B (same size); empty if none *)
function DiffRect(A, B: TRaster): TIntRect;
var
  X, Y, X0, Y0, X1, Y1: Integer;
  PA, PB: PPixel;
begin
  X0 := MaxInt; Y0 := MaxInt; X1 := -1; Y1 := -1;
  for Y := 0 to A.Height - 1 do
  begin
    PA := A.PixelPtr(0, Y);
    PB := B.PixelPtr(0, Y);
    for X := 0 to A.Width - 1 do
    begin
      if PCardinal(PA)^ <> PCardinal(PB)^ then
      begin
        if X < X0 then X0 := X;
        if X > X1 then X1 := X;
        if Y < Y0 then Y0 := Y;
        Y1 := Y;
      end;
      Inc(PA); Inc(PB);
    end;
  end;
  if X1 < 0 then Result := IntRect(0, 0, 0, 0)
  else Result := IntRect(X0, Y0, X1 + 1, Y1 + 1);
end;

function OpaqueRect(A: TRaster): TIntRect;
var
  X, Y, X0, Y0, X1, Y1: Integer;
  P: PPixel;
begin
  X0 := MaxInt; Y0 := MaxInt; X1 := -1; Y1 := -1;
  for Y := 0 to A.Height - 1 do
  begin
    P := A.PixelPtr(0, Y);
    for X := 0 to A.Width - 1 do
    begin
      if P^.A >= 128 then
      begin
        if X < X0 then X0 := X;
        if X > X1 then X1 := X;
        if Y < Y0 then Y0 := Y;
        Y1 := Y;
      end;
      Inc(P);
    end;
  end;
  if X1 < 0 then Result := IntRect(0, 0, 0, 0)
  else Result := IntRect(X0, Y0, X1 + 1, Y1 + 1);
end;

(* thresholds alpha: < 128 fully transparent, else opaque *)
procedure HardenAlpha(R: TRaster);
var
  I: Integer;
  P: PPixel;
begin
  if R.Width * R.Height = 0 then Exit;
  P := R.PixelPtr(0, 0);
  for I := 0 to R.Width * R.Height - 1 do
  begin
    if P^.A < 128 then P^ := clTransparentPx else P^.A := 255;
    Inc(P);
  end;
end;

function HasHole(R: TRaster): Boolean;
var
  I: Integer;
  P: PPixel;
begin
  Result := False;
  if R.Width * R.Height = 0 then Exit;
  P := R.PixelPtr(0, 0);
  for I := 0 to R.Width * R.Height - 1 do
  begin
    if P^.A = 0 then Exit(True);
    Inc(P);
  end;
end;

(* sample of every frame (at most ~MaxPix pixels) for building one palette *)
function BuildMontage(const Frames: TRasterArray; MaxPix: Integer): TRaster;
var
  I, X, Y, Total, Step, N, W: Integer;
  Pix: TPixelDynArray;
  R: TRaster;
begin
  Total := 0;
  for I := 0 to High(Frames) do Inc(Total, Frames[I].Width * Frames[I].Height);
  Step := 1;
  while (Total div (Step * Step)) > MaxPix do Inc(Step);
  N := 0;
  SetLength(Pix, Total div (Step * Step) + Length(Frames) * 64 + 16);
  for I := 0 to High(Frames) do
  begin
    R := Frames[I];
    Y := 0;
    while Y < R.Height do
    begin
      X := (Y div Step) mod Step; (* stagger the grid a little *)
      while X < R.Width do
      begin
        if N >= Length(Pix) then SetLength(Pix, Length(Pix) * 2);
        Pix[N] := R.PixelPtr(X, Y)^;
        Inc(N);
        Inc(X, Step);
      end;
      Inc(Y, Step);
    end;
  end;
  W := Max(1, Min(N, 512));
  Result := TRaster.Create(W, Max(1, (N + W - 1) div W), clTransparentPx);
  for I := 0 to N - 1 do
    Result.PixelPtr(I mod W, I div W)^ := Pix[I];
  (* padding cells repeat the first sample so they add no colour *)
  for I := N to Result.Width * Result.Height - 1 do
    if N > 0 then Result.PixelPtr(I mod W, I div W)^ := Pix[0];
end;

type
  TNearCache = record
    Keys: array[0..32767] of Integer;
    Vals: array[0..32767] of Byte;
  end;
  PNearCache = ^TNearCache;

function NearestOf(const Pal: TPixelDynArray; First, R, G, B: Integer;
  Cache: PNearCache): Integer;
var
  I, D, Best, Key, S: Integer;
begin
  R := EnsureRange(R, 0, 255);
  G := EnsureRange(G, 0, 255);
  B := EnsureRange(B, 0, 255);
  Key := (R shl 16) or (G shl 8) or B;
  S := (Key xor (Key shr 11) xor (Key shr 5)) and 32767;
  if Cache^.Keys[S] = Key then Exit(Cache^.Vals[S]);
  Result := First;
  Best := MaxInt;
  for I := First to High(Pal) do
  begin
    D := Sqr(Pal[I].R - R) * 3 + Sqr(Pal[I].G - G) * 4 + Sqr(Pal[I].B - B) * 2;
    if D < Best then
    begin
      Best := D;
      Result := I;
      if D = 0 then Break;
    end;
  end;
  Cache^.Keys[S] := Key;
  Cache^.Vals[S] := Result;
end;

const
  Bayer4: array[0..3, 0..3] of Integer = (
    (0, 8, 2, 10), (12, 4, 14, 6), (3, 11, 1, 9), (15, 7, 13, 5));

(* maps R in place onto Pal (alpha already hardened); OX/OY are the canvas
   position of R so ordered dithering lines up between delta frames *)
procedure MapToPalette(R: TRaster; const Pal: TPixelDynArray; First: Integer;
  Dither: TGifDither; OX, OY: Integer; Cache: PNearCache);
var
  X, Y, I, W, ER, EG, EB, CR, CG, CB, Th: Integer;
  P: PPixel;
  Cur, Nxt, Tmp: TAnimIntArray;
begin
  W := R.Width;
  if Dither = gdFloydSteinberg then
  begin
    SetLength(Cur, (W + 2) * 3);
    SetLength(Nxt, (W + 2) * 3);
  end;
  for Y := 0 to R.Height - 1 do
  begin
    if Dither = gdFloydSteinberg then
      for I := 0 to High(Nxt) do Nxt[I] := 0;
    P := R.PixelPtr(0, Y);
    for X := 0 to W - 1 do
    begin
      if P^.A = 0 then
      begin
        Inc(P);
        Continue;
      end;
      CR := P^.R; CG := P^.G; CB := P^.B;
      case Dither of
        gdOrdered:
          begin
            Th := (Bayer4[(Y + OY) and 3, (X + OX) and 3] - 8) * 2;
            Inc(CR, Th); Inc(CG, Th); Inc(CB, Th);
          end;
        gdFloydSteinberg:
          begin
            Inc(CR, Cur[(X + 1) * 3] div 16);
            Inc(CG, Cur[(X + 1) * 3 + 1] div 16);
            Inc(CB, Cur[(X + 1) * 3 + 2] div 16);
          end;
      end;
      I := NearestOf(Pal, First, CR, CG, CB, Cache);
      if Dither = gdFloydSteinberg then
      begin
        ER := EnsureRange(CR, 0, 255) - Pal[I].R;
        EG := EnsureRange(CG, 0, 255) - Pal[I].G;
        EB := EnsureRange(CB, 0, 255) - Pal[I].B;
        Inc(Cur[(X + 2) * 3], ER * 7); Inc(Cur[(X + 2) * 3 + 1], EG * 7); Inc(Cur[(X + 2) * 3 + 2], EB * 7);
        Inc(Nxt[X * 3], ER * 3); Inc(Nxt[X * 3 + 1], EG * 3); Inc(Nxt[X * 3 + 2], EB * 3);
        Inc(Nxt[(X + 1) * 3], ER * 5); Inc(Nxt[(X + 1) * 3 + 1], EG * 5); Inc(Nxt[(X + 1) * 3 + 2], EB * 5);
        Inc(Nxt[(X + 2) * 3], ER); Inc(Nxt[(X + 2) * 3 + 1], EG); Inc(Nxt[(X + 2) * 3 + 2], EB);
      end;
      P^.R := Pal[I].R; P^.G := Pal[I].G; P^.B := Pal[I].B; P^.A := 255;
      Inc(P);
    end;
    if Dither = gdFloydSteinberg then
    begin
      Tmp := Cur; Cur := Nxt; Nxt := Tmp;
    end;
  end;
end;

function CropOf(R: TRaster; const Rc: TIntRect): TRaster;
begin
  Result := TRaster.Create(RectWidth(Rc), RectHeight(Rc));
  Result.CopyRect(R, Rc, 0, 0);
end;

function AnimBuildGif(Doc: TImgDocument; const Opts: TAnimExportOptions;
  out Stats: TAnimExportStats): TGifAnimation;
var
  N, I, MaxC, First: Integer;
  Frames: TRasterArray;
  CS: TColorSet;
  Pal: TPixelDynArray;
  IdxBytes: TBytes;
  Montage, Fr: TRaster;
  Rc: TIntRect;
  Cache: PNearCache;
  GF: TGifFrame;
  NeedMap: Boolean;
begin
  N := AnimFrameCount(Doc);
  if N < 1 then raise EImgFormat.Create('Animation: no frames');
  FillChar(Stats, SizeOf(Stats), 0);
  Stats.FrameCount := N;
  MaxC := EnsureRange(Opts.MaxColors, 2, 256);
  SetLength(Frames, N);
  Cache := nil;
  Result := TGifAnimation.Create;
  try
    Result.Width := Doc.Width;
    Result.Height := Doc.Height;
    if Opts.LoopCount < 0 then Result.LoopCount := AnimLoopCount(Doc)
    else Result.LoopCount := Opts.LoopCount;
    Result.MaxColors := MaxC;
    Result.Dither := Opts.Dither;
    Result.Optimize := Opts.Optimize;
    Result.Lossy := EnsureRange(Opts.Lossy, 0, 200);
    Result.PaletteMode := Opts.PaletteMode;
    for I := 0 to N - 1 do
    begin
      Frames[I] := TRaster.Create(0, 0);
      AnimRenderFrame(Doc, I, Frames[I]);
      HardenAlpha(Frames[I]);
    end;
    Stats.Transparent := False;
    for I := 0 to N - 1 do
      if HasHole(Frames[I]) then
      begin
        Stats.Transparent := True;
        Break;
      end;
    Result.Transparent := Stats.Transparent;
    if Stats.Transparent then First := 1 else First := 0;

    (* palette *)
    NeedMap := False;
    if Opts.Optimize or (N = 1) then
    begin
      SetLength(CS.Keys, 4096);
      for I := 0 to High(CS.Keys) do CS.Keys[I] := -1;
      CS.Mask := High(CS.Keys);
      CS.Count := 0;
      Stats.ExactColors := True;
      for I := 0 to N - 1 do
        if not CollectInto(CS, Frames[I], Stats.Transparent, MaxC - First) then
        begin
          Stats.ExactColors := False;
          Break;
        end;
      NeedMap := not Stats.ExactColors;
      Stats.SharedPalette := True;
      if NeedMap then
      begin
        Montage := BuildMontage(Frames, 262144);
        try
          QuantizeRaster(Montage, MaxC, gdNone, Pal, IdxBytes, Stats.Transparent);
        finally
          Montage.Free;
        end;
        SetLength(IdxBytes, 0);
        if Length(Pal) <= First then
        begin
          SetLength(Pal, First + 1);
          Pal[First] := clBlackPx;
        end;
        if Opts.Optimize or (Result.Lossy > 0) then
        begin
          (* the GIF encoder maps the true colours itself (delta-aware,
             lossy, optional local palettes) *)
          Result.GlobalPalette := Pal;
          NeedMap := False;
        end
        else
        begin
          New(Cache);
          for I := 0 to 32767 do Cache^.Keys[I] := -1;
        end;
      end;
    end
    else
      Stats.ExactColors := False; (* per-frame palettes chosen by ImgGif *)

    for I := 0 to N - 1 do
    begin
      if not Opts.Optimize then
        Rc := IntRect(0, 0, Doc.Width, Doc.Height)
      else if Stats.Transparent then
        Rc := OpaqueRect(Frames[I])
      else if I = 0 then
        Rc := IntRect(0, 0, Doc.Width, Doc.Height)
      else
        Rc := DiffRect(Frames[I - 1], Frames[I]);
      if RectIsEmpty(Rc) then Rc := IntRect(0, 0, 1, 1);
      if (Rc.Left = 0) and (Rc.Top = 0) and (Rc.Right = Doc.Width) and (Rc.Bottom = Doc.Height) then
        Fr := Frames[I].Clone
      else
        Fr := CropOf(Frames[I], Rc);
      if NeedMap then
        MapToPalette(Fr, Pal, First, Opts.Dither, Rc.Left, Rc.Top, Cache);
      GF := Result.AddFrame(Fr, AnimFrameDelay(Doc[AnimFrameObjectIndex(Doc, I)]));
      GF.Left := Rc.Left;
      GF.Top := Rc.Top;
      Inc(Stats.PixelsWritten, Int64(Fr.Width) * Fr.Height);
    end;
    Stats.PixelsFull := Int64(N) * Doc.Width * Doc.Height;
  except
    Result.Free;
    if Cache <> nil then Dispose(Cache);
    for I := 0 to High(Frames) do Frames[I].Free;
    raise;
  end;
  if Cache <> nil then Dispose(Cache);
  for I := 0 to High(Frames) do Frames[I].Free;
end;

procedure AnimEncodeGif(Doc: TImgDocument; const Opts: TAnimExportOptions;
  S: TStream; out Stats: TAnimExportStats);
var
  A: TGifAnimation;
  P0: Int64;
begin
  A := AnimBuildGif(Doc, Opts, Stats);
  try
    P0 := S.Position;
    A.SaveToStream(S);
    Stats.Bytes := S.Position - P0;
    Stats.LocalPalettes := A.LastStats.LocalPalettes;
    Stats.HoldPixels := A.LastStats.HoldPixels;
    Stats.LossyFrames := A.LastStats.LossyFrames;
    if A.Optimize then
    begin
      Stats.PixelsWritten := A.LastStats.PixelsWritten;
      if A.LastStats.LocalPalettes > 0 then Stats.SharedPalette := False;
    end;
  finally
    A.Free;
  end;
end;

function AnimEstimateGifSize(Doc: TImgDocument; const Opts: TAnimExportOptions): Int64;
var
  M: TMemoryStream;
  St: TAnimExportStats;
begin
  M := TMemoryStream.Create;
  try
    AnimEncodeGif(Doc, Opts, M, St);
    Result := St.Bytes;
  finally
    M.Free;
  end;
end;

procedure AnimExportGifFile(Doc: TImgDocument; const FileName: string;
  const Opts: TAnimExportOptions);
var
  M: TMemoryStream;
  St: TAnimExportStats;
begin
  M := TMemoryStream.Create;
  try
    AnimEncodeGif(Doc, Opts, M, St);
    M.SaveToFile(FileName);
  finally
    M.Free;
  end;
end;

(* ---------- GIF import ---------- *)

function AnimDocumentFromGif(Anim: TGifAnimation): TImgDocument;
var
  I, W, H: Integer;
  Obj: TImgObject;
  Fr: TGifFrame;
  T: TAnimTags;
begin
  if Anim.FrameCount = 0 then raise EImgFormat.Create('Animation: GIF has no frames');
  W := Anim.Width;
  H := Anim.Height;
  if (W <= 0) or (H <= 0) then
  begin
    W := Anim.Frame(0).Raster.Width;
    H := Anim.Frame(0).Raster.Height;
  end;
  Result := TImgDocument.Create(W, H, clTransparentPx);
  try
    Result.BeginUpdate;
    try
      for I := 0 to Anim.FrameCount - 1 do
      begin
        Fr := Anim.Frame(I);
        ClearTags(T);
        T.HasDelay := True;
        if Fr.DelayMs <= 0 then T.DelayMs := AnimDefaultDelayMs
        else T.DelayMs := EnsureRange(Fr.DelayMs, AnimMinDelayMs, AnimMaxDelayMs);
        if I = 0 then
        begin
          Obj := Result[0];
          Obj.Raster.Assign(Fr.Raster);
          T.HasLoop := True;
          T.LoopCount := Anim.LoopCount;
        end
        else
        begin
          Obj := TImgObject.Create('', 1, 1);
          Obj.Raster.Assign(Fr.Raster);
          Result.ActiveIndex := Result.Count - 1;
          Result.AddObject(Obj);
        end;
        Obj.Left := Fr.Left;
        Obj.Top := Fr.Top;
        Obj.Name := AnimBuildName('Frame ' + IntToStr(I + 1), T);
      end;
    finally
      Result.EndUpdate;
    end;
    Result.ActiveIndex := 0;
    Result.Modified := False;
  except
    Result.Free;
    raise;
  end;
end;

(* AnimDocumentFromGif, but moving the frame rasters out of Anim *)
function DocumentFromGifTake(Anim: TGifAnimation): TImgDocument;
var
  I: Integer;
  Obj: TImgObject;
  Fr: TGifFrame;
  T: TAnimTags;
begin
  if Anim.FrameCount = 0 then raise EImgFormat.Create('Animation: GIF has no frames');
  Result := TImgDocument.Create(Max(1, Anim.Width), Max(1, Anim.Height), clTransparentPx);
  try
    Result.BeginUpdate;
    try
      for I := 0 to Anim.FrameCount - 1 do
      begin
        Fr := Anim.Frame(I);
        ClearTags(T);
        T.HasDelay := True;
        if Fr.DelayMs <= 0 then T.DelayMs := AnimDefaultDelayMs
        else T.DelayMs := EnsureRange(Fr.DelayMs, AnimMinDelayMs, AnimMaxDelayMs);
        if I = 0 then
        begin
          Obj := Result[0];
          T.HasLoop := True;
          T.LoopCount := Anim.LoopCount;
        end
        else
        begin
          Obj := TImgObject.Create('', 1, 1);
          Result.ActiveIndex := Result.Count - 1;
          Result.AddObject(Obj);
        end;
        Obj.Raster.Free;
        Obj.Raster := Anim.ExtractRaster(I);
        Obj.Left := Fr.Left;
        Obj.Top := Fr.Top;
        Obj.Name := AnimBuildName('Frame ' + IntToStr(I + 1), T);
      end;
    finally
      Result.EndUpdate;
    end;
    Result.ActiveIndex := 0;
    Result.Modified := False;
  except
    Result.Free;
    raise;
  end;
end;

function AnimImportGifStreamEx(S: TStream; const Opts: TGifLoadOptions): TImgDocument;
var
  A: TGifAnimation;
begin
  A := TGifAnimation.Create;
  try
    A.LoadFromStreamEx(S, Opts);
    Result := DocumentFromGifTake(A);
  finally
    A.Free;
  end;
end;

function AnimImportGifStream(S: TStream): TImgDocument;
begin
  Result := AnimImportGifStreamEx(S, GifDefaultLoadOptions);
end;

function AnimImportGifFileEx(const FileName: string; const Opts: TGifLoadOptions): TImgDocument;
var
  FS: TFileStream;
begin
  FS := TFileStream.Create(FileName, fmOpenRead or fmShareDenyWrite);
  try
    Result := AnimImportGifStreamEx(FS, Opts);
    Result.FileName := '';
  finally
    FS.Free;
  end;
end;

function AnimImportGifFile(const FileName: string): TImgDocument;
var
  FS: TFileStream;
begin
  FS := TFileStream.Create(FileName, fmOpenRead or fmShareDenyWrite);
  try
    Result := AnimImportGifStream(FS);
    Result.FileName := '';
  finally
    FS.Free;
  end;
end;

end.
