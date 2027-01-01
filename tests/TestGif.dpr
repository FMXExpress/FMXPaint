program TestGif;

(*
  FMXPaint - GIF engine tests (console): optimised / lossy encoder, decoder
  corner cases, scanning, frame selection and fuzzing.
  Build:
    fpc -Mdelphi -O2 -Cr -Fu../src TestGif.dpr
  Exit code 1 when any check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgGif;

var
  Passed, Failed: Integer;

procedure Check(Cond: Boolean; const Name: string);
begin
  if Cond then
    Inc(Passed)
  else
  begin
    Inc(Failed);
    WriteLn('FAIL: ', Name);
  end;
end;

(* same displayed pixel: both transparent, or same opaque colour *)
function SameShown(const A, B: TPixel): Boolean;
begin
  if (A.A < 128) or (B.A < 128) then
    Result := (A.A < 128) and (B.A < 128)
  else
    Result := (A.R = B.R) and (A.G = B.G) and (A.B = B.B);
end;

function SameRaster(A, B: TRaster): Boolean;
var
  X, Y: Integer;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height);
  if not Result then Exit;
  for Y := 0 to A.Height - 1 do
    for X := 0 to A.Width - 1 do
      if not SameShown(A[X, Y], B[X, Y]) then Exit(False);
end;

function MeanAbsError(A, B: TRaster): Double;
var
  X, Y: Integer;
  S: Double;
  P, Q: TPixel;
begin
  S := 0;
  for Y := 0 to A.Height - 1 do
    for X := 0 to A.Width - 1 do
    begin
      P := A[X, Y];
      Q := B[X, Y];
      S := S + Abs(P.R - Q.R) + Abs(P.G - Q.G) + Abs(P.B - Q.B);
    end;
  Result := S / (3.0 * Max(1, A.Width * A.Height));
end;

var
  Seed: Cardinal = 12345;

function Rnd(N: Integer): Integer;
begin
  Seed := Cardinal((UInt64(Seed) * 1103515245 + 12345) and $FFFFFFFF);
  Result := Integer((Seed shr 8) mod Cardinal(Max(1, N)));
end;

procedure FillBox(R: TRaster; L, T, Rt, B: Integer; const P: TPixel);
var
  X, Y: Integer;
begin
  for Y := T to B - 1 do
    for X := L to Rt - 1 do R[X, Y] := P;
end;

(* ---------- test animations ---------- *)

(* sprite moving over a few-colour background (<= 256 colours in total) *)
function MakeSprites(W, H, N: Integer; WithAlpha: Boolean): TGifAnimation;
var
  F, X, Y: Integer;
  R: TRaster;
begin
  Result := TGifAnimation.Create;
  Result.Width := W;
  Result.Height := H;
  for F := 0 to N - 1 do
  begin
    R := TRaster.Create(W, H);
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
        if WithAlpha and (X < 6) then
          R[X, Y] := clTransparentPx
        else
          R[X, Y] := MakePixel((X div 8) * 30, (Y div 8) * 40, 90);
    for Y := 5 to 15 do
      for X := 10 + F * 3 to 20 + F * 3 do
        if (X < W) and (Y < H) then R[X, Y] := MakePixel(250, 200 + F, 10);
    Result.AddFrame(R, 40 + F * 10);
  end;
  Result.Transparent := WithAlpha;
  Result.LoopCount := 3;
end;

(* every frame has its own 200 colours (exact only with local palettes) *)
function MakeColourShift(W, H, N: Integer): TGifAnimation;
var
  F, X, Y, C: Integer;
  R: TRaster;
begin
  Result := TGifAnimation.Create;
  Result.Width := W;
  Result.Height := H;
  for F := 0 to N - 1 do
  begin
    R := TRaster.Create(W, H);
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
      begin
        C := (X + Y * W) mod 200;
        R[X, Y] := MakePixel(C, (F * 70 + C * 3) and 255, 255 - F * 60);
      end;
    Result.AddFrame(R, 100);
  end;
end;

(* noisy gradient video for the lossy tests *)
function MakeNoisy(W, H, N: Integer): TGifAnimation;
var
  F, X, Y, V: Integer;
  R: TRaster;
begin
  Result := TGifAnimation.Create;
  Result.Width := W;
  Result.Height := H;
  for F := 0 to N - 1 do
  begin
    R := TRaster.Create(W, H);
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
      begin
        V := Rnd(9) - 4;
        R[X, Y] := MakePixel(EnsureRange(X * 255 div W + V, 0, 255),
          EnsureRange(Y * 255 div H + V, 0, 255), EnsureRange(((X + F * 4) * 7) and 255, 0, 255));
      end;
    Result.AddFrame(R, 50);
  end;
end;

function EncodeToStream(A: TGifAnimation): TMemoryStream;
begin
  Result := TMemoryStream.Create;
  A.SaveToStream(Result);
  Result.Position := 0;
end;

function Decode(S: TStream): TGifAnimation;
begin
  Result := TGifAnimation.Create;
  S.Position := 0;
  Result.LoadFromStream(S);
end;

function SameAnim(A, B: TGifAnimation): Boolean;
var
  I: Integer;
begin
  Result := (A.FrameCount = B.FrameCount) and (A.Width = B.Width) and (A.Height = B.Height);
  if not Result then Exit;
  for I := 0 to A.FrameCount - 1 do
    if not SameRaster(A.Frame(I).Raster, B.Frame(I).Raster) or
      (A.Frame(I).DelayMs <> B.Frame(I).DelayMs) then Exit(False);
end;

(* ---------- hand-written GIF files for decoder tests ---------- *)

type
  TGifWriter = class
  public
    S: TMemoryStream;
    constructor Create(W, H: Integer; const GPal: array of TPixel);
    destructor Destroy; override;
    procedure B(V: Integer);
    procedure W16(V: Integer);
    procedure Loop(Count: Integer);
    procedure Gce(Disposal, DelayCs, Trans: Integer);
    (* image with 8-bit code size, uncompressed-style codes; Idx row-major
       in the order they are stored (already interlaced if Interlace) *)
    procedure Image(X, Y, W, H: Integer; const Idx: array of Byte; Interlace: Boolean;
      const LPal: array of TPixel);
    procedure Trailer;
  end;

constructor TGifWriter.Create(W, H: Integer; const GPal: array of TPixel);
var
  I, Bits: Integer;
const
  Sig: AnsiString = 'GIF89a';
begin
  inherited Create;
  S := TMemoryStream.Create;
  S.WriteBuffer(Sig[1], 6);
  W16(W);
  W16(H);
  if Length(GPal) > 0 then
  begin
    Bits := 0;
    while (2 shl Bits) < Length(GPal) do Inc(Bits);
    B($80 or Bits);
    B(0);
    B(0);
    for I := 0 to (2 shl Bits) - 1 do
      if I < Length(GPal) then
      begin
        B(GPal[I].R); B(GPal[I].G); B(GPal[I].B);
      end
      else
      begin
        B(0); B(0); B(0);
      end;
  end
  else
  begin
    B(0); B(0); B(0);
  end;
end;

destructor TGifWriter.Destroy;
begin
  S.Free;
  inherited;
end;

procedure TGifWriter.B(V: Integer);
var
  X: Byte;
begin
  X := V;
  S.WriteBuffer(X, 1);
end;

procedure TGifWriter.W16(V: Integer);
begin
  B(V and 255);
  B((V shr 8) and 255);
end;

procedure TGifWriter.Loop(Count: Integer);
const
  N: AnsiString = 'NETSCAPE2.0';
begin
  B($21); B($FF); B(11);
  S.WriteBuffer(N[1], 11);
  B(3); B(1); W16(Count); B(0);
end;

procedure TGifWriter.Gce(Disposal, DelayCs, Trans: Integer);
begin
  B($21); B($F9); B(4);
  if Trans >= 0 then B((Disposal shl 2) or 1) else B(Disposal shl 2);
  W16(DelayCs);
  if Trans >= 0 then B(Trans) else B(0);
  B(0);
end;

procedure TGifWriter.Image(X, Y, W, H: Integer; const Idx: array of Byte; Interlace: Boolean;
  const LPal: array of TPixel);
var
  Flags, I, Bits, Acc, NAcc, SinceClear: Integer;
  Buf: TBytes;
  NBuf, P: Integer;

  procedure Code(C: Integer);
  begin
    Acc := Acc or (C shl NAcc);
    Inc(NAcc, 9);
    while NAcc >= 8 do
    begin
      if NBuf >= Length(Buf) then SetLength(Buf, Length(Buf) * 2 + 64);
      Buf[NBuf] := Acc and 255;
      Inc(NBuf);
      Acc := Acc shr 8;
      Dec(NAcc, 8);
    end;
  end;

begin
  B($2C);
  W16(X); W16(Y); W16(W); W16(H);
  Flags := 0;
  if Interlace then Flags := Flags or $40;
  Bits := 0;
  if Length(LPal) > 0 then
  begin
    while (2 shl Bits) < Length(LPal) do Inc(Bits);
    Flags := Flags or $80 or Bits;
  end;
  B(Flags);
  if Length(LPal) > 0 then
    for I := 0 to (2 shl Bits) - 1 do
      if I < Length(LPal) then
      begin
        B(LPal[I].R); B(LPal[I].G); B(LPal[I].B);
      end
      else
      begin
        B(0); B(0); B(0);
      end;
  B(8);
  SetLength(Buf, 64);
  NBuf := 0;
  Acc := 0;
  NAcc := 0;
  Code(256);
  SinceClear := 0;
  for I := 0 to High(Idx) do
  begin
    if SinceClear >= 200 then
    begin
      Code(256);
      SinceClear := 0;
    end;
    Code(Idx[I]);
    Inc(SinceClear);
  end;
  Code(257);
  if NAcc > 0 then
  begin
    if NBuf >= Length(Buf) then SetLength(Buf, Length(Buf) + 1);
    Buf[NBuf] := Acc and 255;
    Inc(NBuf);
  end;
  P := 0;
  while P < NBuf do
  begin
    I := Min(255, NBuf - P);
    B(I);
    S.WriteBuffer(Buf[P], I);
    Inc(P, I);
  end;
  B(0);
end;

procedure TGifWriter.Trailer;
begin
  B($3B);
end;

function Pal4: TPixelDynArray;
begin
  SetLength(Result, 4);
  Result[0] := MakePixel(0, 0, 0);
  Result[1] := MakePixel(255, 0, 0);
  Result[2] := MakePixel(0, 255, 0);
  Result[3] := MakePixel(0, 0, 255);
end;

function Fill(N, V: Integer): TBytes;
begin
  SetLength(Result, N);
  if N > 0 then FillChar(Result[0], N, V);
end;

function IsCol(const P: TPixel; R, G, B: Integer): Boolean;
begin
  Result := (P.A >= 128) and (P.R = R) and (P.G = G) and (P.B = B);
end;

(* ---------- tests ---------- *)

procedure TestExactRoundTrips;
var
  A, D: TGifAnimation;
  M: TMemoryStream;
  Legacy, Opt: Int64;
  PM: TGifPaletteMode;
  Err, GlobalErr: Double;
  I, J: Integer;
begin
  (* legacy writer *)
  A := MakeSprites(64, 40, 6, False);
  M := EncodeToStream(A);
  Legacy := M.Size;
  D := Decode(M);
  Check(SameAnim(A, D), 'legacy round trip exact');
  Check(D.LoopCount = 3, 'legacy loop count');
  D.Free;
  M.Free;
  (* optimised writer *)
  A.Optimize := True;
  M := EncodeToStream(A);
  Opt := M.Size;
  D := Decode(M);
  Check(SameAnim(A, D), 'optimised round trip exact');
  Check(D.LoopCount = 3, 'optimised loop count');
  Check(Opt < Legacy, Format('optimised smaller (%d < %d)', [Opt, Legacy]));
  Check(A.LastStats.PixelsWritten < A.LastStats.PixelsFull, 'optimised crops changed rect');
  Check(A.LastStats.ExactColors, 'optimised exact colours');
  Check(A.LastStats.Bytes = Opt, 'stats bytes');
  D.Free;
  M.Free;
  A.Free;

  (* transparency *)
  A := MakeSprites(48, 30, 5, True);
  A.Optimize := True;
  M := EncodeToStream(A);
  D := Decode(M);
  Check(SameAnim(A, D), 'optimised transparent round trip');
  D.Free;
  M.Free;
  A.Optimize := False;
  M := EncodeToStream(A);
  D := Decode(M);
  Check(SameAnim(A, D), 'legacy transparent round trip');
  D.Free;
  M.Free;
  A.Free;

  (* disappearing sprite on transparency: needs restore-to-background *)
  A := TGifAnimation.Create;
  A.Width := 20;
  A.Height := 20;
  A.Transparent := True;
  A.AddFrame(TRaster.Create(20, 20, clTransparentPx), 100);
  FillBox(A.Frame(0).Raster, 2, 2, 10, 10, MakePixel(255, 0, 0));
  A.AddFrame(TRaster.Create(20, 20, clTransparentPx), 100);
  FillBox(A.Frame(1).Raster, 8, 8, 18, 18, MakePixel(0, 0, 255));
  A.AddFrame(TRaster.Create(20, 20, clTransparentPx), 100);
  A.Optimize := True;
  M := EncodeToStream(A);
  D := Decode(M);
  Check(SameAnim(A, D), 'optimised transparency cleared between frames');
  D.Free;
  M.Free;
  A.Free;

  (* per-frame palettes *)
  GlobalErr := 0;
  for J := 0 to 2 do
  begin
    case J of
      0: PM := gpGlobal;
      1: PM := gpAuto;
    else
      PM := gpLocal;
    end;
    A := MakeColourShift(80, 60, 4);
    A.Optimize := True;
    A.PaletteMode := PM;
    A.Dither := gdNone;
    M := EncodeToStream(A);
    D := Decode(M);
    Err := 0;
    if D.FrameCount = A.FrameCount then
      for I := 0 to A.FrameCount - 1 do
        Err := Err + MeanAbsError(A.Frame(I).Raster, D.Frame(I).Raster);
    Check(D.FrameCount = 4, 'palette mode frames');
    case PM of
      gpGlobal:
        begin
          Check(A.LastStats.LocalPalettes = 0, 'global mode has no local palettes');
          Check(Err > 0, 'global mode is lossy here');
          GlobalErr := Err;
        end;
      gpAuto:
        begin
          Check(A.LastStats.LocalPalettes > 0, 'auto mode uses local palettes');
          Check(Err < GlobalErr, Format('auto mode closer than global (%.3f < %.3f)', [Err, GlobalErr]));
        end;
      gpLocal:
        begin
          Check(A.LastStats.LocalPalettes = 4, 'local mode: every frame local');
          Check(SameAnim(A, D), 'local mode exact');
        end;
    end;
    D.Free;
    M.Free;
    A.Free;
  end;

  (* given palette *)
  A := MakeSprites(32, 24, 3, False);
  A.Optimize := True;
  A.Dither := gdNone;
  A.GlobalPalette := Pal4;
  M := EncodeToStream(A);
  D := Decode(M);
  Check(D.FrameCount = 3, 'given palette frames');
  Check(IsCol(D.Frame(0).Raster[12, 8], 255, 0, 0), 'given palette maps sprite to red');
  D.Free;
  M.Free;
  A.Free;

  (* identical frames: still all present with their delays *)
  A := TGifAnimation.Create;
  A.Width := 10;
  A.Height := 10;
  A.AddFrame(TRaster.Create(10, 10, MakePixel(9, 9, 9)), 30);
  A.AddFrame(TRaster.Create(10, 10, MakePixel(9, 9, 9)), 70);
  A.AddFrame(TRaster.Create(10, 10, MakePixel(9, 9, 9)), 110);
  A.Optimize := True;
  M := EncodeToStream(A);
  D := Decode(M);
  Check(SameAnim(A, D), 'identical frames keep count and delays');
  D.Free;
  M.Free;
  A.Free;
end;

procedure TestLossy;
var
  A, D: TGifAnimation;
  M: TMemoryStream;
  Exact, Lossy, L2: Int64;
  I: Integer;
  Err: Double;
begin
  Seed := 777;
  A := MakeNoisy(96, 64, 8);
  A.Optimize := True;
  M := EncodeToStream(A);
  Exact := M.Size;
  M.Free;
  A.Lossy := 80;
  M := EncodeToStream(A);
  Lossy := M.Size;
  D := Decode(M);
  Check(D.FrameCount = A.FrameCount, 'lossy frame count');
  Err := 0;
  for I := 0 to Min(D.FrameCount, A.FrameCount) - 1 do
  begin
    Check(D.Frame(I).DelayMs = A.Frame(I).DelayMs, 'lossy delay ' + IntToStr(I));
    Err := Max(Err, MeanAbsError(A.Frame(I).Raster, D.Frame(I).Raster));
  end;
  Check(Lossy < Exact, Format('lossy smaller (%d < %d)', [Lossy, Exact]));
  Check(Err < 12, Format('lossy error bounded (%.2f)', [Err]));
  Check(A.LastStats.LossyFrames > 0, 'lossy frames counted');
  D.Free;
  M.Free;
  A.Lossy := 200;
  M := EncodeToStream(A);
  L2 := M.Size;
  D := Decode(M);
  Check(D.FrameCount = A.FrameCount, 'lossy 200 frame count');
  Check(L2 <= Lossy, Format('stronger lossy not larger (%d <= %d)', [L2, Lossy]));
  D.Free;
  M.Free;
  (* lossy on the legacy path *)
  A.Optimize := False;
  A.Lossy := 80;
  M := EncodeToStream(A);
  D := Decode(M);
  Check(D.FrameCount = A.FrameCount, 'legacy lossy frame count');
  D.Free;
  M.Free;
  A.Free;
  (* lossy with transparency keeps the transparent area *)
  A := MakeSprites(48, 30, 4, True);
  A.Optimize := True;
  A.Lossy := 120;
  M := EncodeToStream(A);
  D := Decode(M);
  Check((D.FrameCount = 4) and (D.Frame(2).Raster[2, 10].A < 128) and
    (D.Frame(2).Raster[30, 25].A >= 128), 'lossy keeps transparency');
  D.Free;
  M.Free;
  A.Free;
end;

procedure TestDecoder;
var
  G: TGifWriter;
  A: TGifAnimation;
  Idx: TBytes;
  Y, X: Integer;
  OK: Boolean;
  Info: TGifInfo;
  Cut: TMemoryStream;
const
  Order: array[0..9] of Integer = (0, 8, 4, 2, 6, 1, 3, 5, 7, 9);
begin
  (* interlace: 3x10, row r has colour r mod 4; stored in pass order *)
  G := TGifWriter.Create(3, 10, Pal4);
  G.Loop(5);
  SetLength(Idx, 30);
  for Y := 0 to 9 do
    for X := 0 to 2 do Idx[Y * 3 + X] := Order[Y] mod 4;
  G.Image(0, 0, 3, 10, Idx, True, []);
  G.Trailer;
  A := Decode(G.S);
  OK := A.FrameCount = 1;
  if OK then
    for Y := 0 to 9 do
      if not SameShown(A.Frame(0).Raster[1, Y], Pal4[Y mod 4]) then OK := False;
  Check(OK, 'interlaced rows in order');
  Check(A.LoopCount = 5, 'NETSCAPE loop count read');
  A.Free;
  G.Free;

  (* disposal 2 / 3, local palette, odd offsets, frame partly off-canvas *)
  G := TGifWriter.Create(8, 6, Pal4);
  G.Gce(1, 10, -1);
  G.Image(0, 0, 8, 6, Fill(48, 1), False, []);             (* red everywhere *)
  G.Gce(3, 20, -1);
  G.Image(3, 1, 2, 3, Fill(6, 2), False, []);              (* green, restore to previous *)
  G.Gce(2, 30, -1);
  G.Image(5, 3, 2, 2, Fill(4, 0), False,
    [MakePixel(10, 20, 30), MakePixel(1, 1, 1)]);           (* local palette, restore to bg *)
  G.Gce(1, 40, 3);
  G.Image(6, 4, 5, 5, Fill(25, 3), False, []);             (* transparent, runs off the canvas *)
  G.Trailer;
  A := Decode(G.S);
  Check(A.FrameCount = 4, 'disposal file frame count');
  if A.FrameCount = 4 then
  begin
    Check(IsCol(A.Frame(1).Raster[3, 1], 0, 255, 0) and IsCol(A.Frame(1).Raster[2, 1], 255, 0, 0),
      'frame 2 drawn at odd offset');
    Check(IsCol(A.Frame(2).Raster[3, 1], 255, 0, 0), 'restore to previous');
    Check(IsCol(A.Frame(2).Raster[5, 3], 10, 20, 30), 'local palette colour');
    Check(A.Frame(3).Raster[5, 3].A < 128, 'restore to background clears');
    Check(A.Frame(3).Raster[6, 4].A < 128, 'transparent index over cleared area');
    Check(IsCol(A.Frame(3).Raster[7, 5], 255, 0, 0), 'transparent index keeps what is below');
    Check(IsCol(A.Frame(3).Raster[0, 0], 255, 0, 0), 'untouched area kept');
    Check((A.Frame(0).DelayMs = 100) and (A.Frame(3).DelayMs = 400), 'delays');
    Check((A.Frame(1).Disposal = 3) and (A.Frame(2).Disposal = 2), 'disposal reported');
  end;
  A.Free;

  (* truncated after two complete frames: keeps them *)
  G.S.Position := 0;
  Cut := TMemoryStream.Create;
  Cut.CopyFrom(G.S, G.S.Size - 30);
  A := TGifAnimation.Create;
  Cut.Position := 0;
  try
    A.LoadFromStream(Cut);
    Check((A.FrameCount >= 2) and A.Truncated, Format('truncated keeps frames (%d)', [A.FrameCount]));
  except
    on E: Exception do Check(False, 'truncated raised ' + E.Message);
  end;
  A.Free;
  Cut.Position := 0;
  Check(GifScan(Cut, Info) and Info.Truncated and (Cut.Position = 0), 'scan reports truncation');
  Cut.Free;

  (* no trailer at all *)
  Cut := TMemoryStream.Create;
  G.S.Position := 0;
  Cut.CopyFrom(G.S, G.S.Size - 1);
  A := Decode(Cut);
  Check(A.FrameCount = 4, 'missing trailer still loads');
  A.Free;
  Cut.Free;
  G.Free;

  (* frame entirely outside the canvas, and no global palette *)
  G := TGifWriter.Create(4, 4, []);
  G.Image(0, 0, 4, 4, Fill(16, 200), False, []);
  G.Image(100, 100, 2, 2, Fill(4, 3), False, []);
  G.Trailer;
  A := Decode(G.S);
  Check((A.FrameCount = 2) and IsCol(A.Frame(1).Raster[1, 1], 200, 200, 200),
    'off-canvas frame and grey fallback palette');
  A.Free;
  G.Free;
end;

procedure TestScanAndSelect;
var
  A, D, Full: TGifAnimation;
  M: TMemoryStream;
  Info: TGifInfo;
  O: TGifLoadOptions;
  I: Integer;
  OK: Boolean;
begin
  A := MakeSprites(40, 30, 10, False);
  A.Optimize := True;
  M := EncodeToStream(A);
  M.Position := 0;
  Check(GifScan(M, Info), 'scan ok');
  Check(M.Position = 0, 'scan restores position');
  Check((Info.Width = 40) and (Info.Height = 30) and (Info.FrameCount = 10), 'scan size and frames');
  Check(Info.HasLoop and (Info.LoopCount = 3), 'scan loop');
  Check(Info.TotalDurationMs = A.TotalDurationMs, 'scan duration');
  Check(Info.FrameBytes = 40 * 30 * 4, 'scan frame bytes');
  Check(Info.DecodedBytes >= 10 * Info.FrameBytes, 'scan decoded bytes');
  Check(not Info.Truncated and (Info.FileBytes = M.Size), 'scan file bytes');

  O := GifDefaultLoadOptions;
  Check(GifSelectedFrames(10, O) = 10, 'select all');
  O.Step := 3;
  Check(GifSelectedFrames(10, O) = 4, 'select every 3rd');
  Check(GifEstimateLoadBytes(Info, O) < Info.DecodedBytes, 'estimate smaller for subset');
  O.FirstFrame := 2;
  O.LastFrame := 6;
  O.Step := 2;
  Check(GifSelectedFrames(10, O) = 3, 'select range step');
  Check(GifLastNeededFrame(O) = 6, 'last needed frame');

  Full := Decode(M);
  (* every 3rd *)
  O := GifDefaultLoadOptions;
  O.Step := 3;
  D := TGifAnimation.Create;
  M.Position := 0;
  D.LoadFromStreamEx(M, O);
  OK := D.FrameCount = 4;
  if OK then
    for I := 0 to 3 do
      if (D.Frame(I).SourceIndex <> I * 3) or
        not SameRaster(D.Frame(I).Raster, Full.Frame(I * 3).Raster) then OK := False;
  Check(OK, 'every 3rd frame matches full decode');
  Check(D.SourceFrameCount = 10, 'source frame count');
  D.Free;
  (* merged delays *)
  O.MergeDelays := True;
  D := TGifAnimation.Create;
  M.Position := 0;
  D.LoadFromStreamEx(M, O);
  Check((D.FrameCount = 4) and (D.Frame(0).DelayMs = 40 + 50 + 60), 'merged delays');
  Check(D.TotalDurationMs = Full.TotalDurationMs, 'merged delays keep total time');
  D.Free;
  (* range *)
  O := GifDefaultLoadOptions;
  O.FirstFrame := 7;
  O.LastFrame := 8;
  D := TGifAnimation.Create;
  M.Position := 0;
  D.LoadFromStreamEx(M, O);
  Check((D.FrameCount = 2) and SameRaster(D.Frame(1).Raster, Full.Frame(8).Raster), 'range 7..8');
  D.Free;
  (* first only *)
  O := GifDefaultLoadOptions;
  O.MaxFrames := 1;
  D := TGifAnimation.Create;
  M.Position := 0;
  D.LoadFromStreamEx(M, O);
  Check((D.FrameCount = 1) and SameRaster(D.Frame(0).Raster, Full.Frame(0).Raster), 'first frame only');
  D.Free;
  (* pixel cap *)
  O := GifDefaultLoadOptions;
  O.MaxTotalPixels := 40 * 30 * 3;
  D := TGifAnimation.Create;
  M.Position := 0;
  OK := False;
  try
    D.LoadFromStreamEx(M, O);
  except
    on E: EImgFormat do OK := True;
  end;
  Check(OK and (D.FrameCount = 0), 'pixel cap raises EImgFormat');
  O.MaxFrames := 3;
  M.Position := 0;
  D.LoadFromStreamEx(M, O);
  Check(D.FrameCount = 3, 'pixel cap with fewer frames loads');
  D.Free;
  Full.Free;
  A.Free;
  (* garbage *)
  M.Clear;
  M.WriteBuffer(PAnsiChar('not a gif at all')^, 16);
  M.Position := 0;
  Check(not GifScan(M, Info), 'scan rejects non-gif');
  M.Free;
end;

procedure TestExtract;
var
  A: TGifAnimation;
  R: TRaster;
begin
  A := MakeSprites(20, 20, 2, False);
  R := A.ExtractRaster(1);
  Check((R <> nil) and (R.Width = 20) and IsCol(R[15, 8], 250, 201, 10), 'extract raster content');
  Check(A.Frame(1).Raster <> R, 'frame keeps another raster');
  R.Free;
  A.Free;
end;

procedure TestFuzz;
var
  Src: array[0..2] of TMemoryStream;
  A: TGifAnimation;
  G: TGifWriter;
  M: TMemoryStream;
  I, J, N, K: Integer;
  P: PByte;
  Bad, Ok: Integer;
  Info: TGifInfo;
  Msg: string;
begin
  A := MakeSprites(30, 20, 4, True);
  A.Optimize := True;
  Src[0] := EncodeToStream(A);
  A.Optimize := False;
  Src[1] := EncodeToStream(A);
  A.Free;
  G := TGifWriter.Create(6, 6, Pal4);
  G.Loop(0);
  G.Gce(3, 5, 2);
  G.Image(1, 1, 4, 4, Fill(16, 3), True, [MakePixel(1, 2, 3), MakePixel(4, 5, 6)]);
  G.Gce(2, 5, -1);
  G.Image(0, 0, 6, 6, Fill(36, 1), False, []);
  G.Trailer;
  Src[2] := TMemoryStream.Create;
  G.S.Position := 0;
  Src[2].CopyFrom(G.S, G.S.Size);
  G.Free;
  Bad := 0;
  Ok := 0;
  Msg := '';
  Seed := 4242;
  for I := 1 to 3000 do
  begin
    M := TMemoryStream.Create;
    Src[I mod 3].Position := 0;
    M.CopyFrom(Src[I mod 3], Src[I mod 3].Size);
    P := M.Memory;
    N := 1 + Rnd(8);
    for J := 1 to N do
    begin
      K := Rnd(M.Size);
      case Rnd(4) of
        0: PByte(PAnsiChar(P) + K)^ := Rnd(256);
        1: PByte(PAnsiChar(P) + K)^ := PByte(PAnsiChar(P) + K)^ xor (1 shl Rnd(8));
        2: PByte(PAnsiChar(P) + K)^ := 255;
        3: PByte(PAnsiChar(P) + K)^ := 0;
      end;
    end;
    if Rnd(4) = 0 then M.Size := Rnd(M.Size);
    M.Position := 0;
    try
      GifScan(M, Info);
    except
      on E: Exception do
      begin
        Inc(Bad);
        Msg := 'scan: ' + E.ClassName + ' ' + E.Message;
      end;
    end;
    A := TGifAnimation.Create;
    M.Position := 0;
    try
      try
        A.LoadFromStream(M);
        Inc(Ok);
      except
        on E: EImgFormat do ;
        on E: Exception do
        begin
          Inc(Bad);
          Msg := E.ClassName + ' ' + E.Message;
        end;
      end;
    finally
      A.Free;
    end;
    M.Free;
  end;
  Check(Bad = 0, Format('fuzz: only EImgFormat (%d bad, last %s)', [Bad, Msg]));
  Check(Ok > 0, 'fuzz: some mutants still load');
  for I := 0 to 2 do Src[I].Free;
end;

procedure TestSpeed;
var
  A: TGifAnimation;
  R: TRaster;
  X, Y: Integer;
  M: TMemoryStream;
  T: TDateTime;
  Ms: Integer;
begin
  Seed := 99;
  R := TRaster.Create(1920, 1080);
  for Y := 0 to 1079 do
    for X := 0 to 1919 do
      R[X, Y] := MakePixel((X * 255 div 1920 + Rnd(7)) and 255, (Y * 255 div 1080) and 255,
        ((X xor Y) and 255));
  A := TGifAnimation.Create;
  A.Width := 1920;
  A.Height := 1080;
  A.AddFrame(R, 100);
  A.Optimize := True;
  M := TMemoryStream.Create;
  T := Now;
  A.SaveToStream(M);
  Ms := Round((Now - T) * 86400000);
  WriteLn(Format('1080p frame: %d ms, %d bytes', [Ms, M.Size]));
  Check(M.Size > 0, '1080p encode');
  M.Free;
  A.Free;
end;

begin
  Passed := 0;
  Failed := 0;
  TestExactRoundTrips;
  TestLossy;
  TestDecoder;
  TestScanAndSelect;
  TestExtract;
  TestFuzz;
  TestSpeed;
  WriteLn(Format('TestGif: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then
  begin
    WriteLn('FAILED');
    Halt(1);
  end;
  WriteLn('PASS');
end.
