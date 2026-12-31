program TestLab13;

(*
  FMXPaint - engine tests for the layers' own Lab values (ImgLabPlane) and
  Lab gradient fills (ImgLabFill), lab13:
    - a Lab PSD (written here, 8 and 16 bits) keeps each layer's L, a, b:
      the Lab composite starts from the file's values, so a colour outside
      sRGB is not clipped before it is mixed;
    - painting falls back pixel by pixel (the painted pixels in RGB, the
      rest from the file), undo brings the file's values back, a resized
      layer drops them;
    - PSD and .fxp round trips keep them losslessly, a record that does not
      fit its pixels is dropped, duplicates keep them;
    - the merged image's white matte is undone in Lab;
    - Classic gradients of Lab stops (LabGradientAt) against the values of
      psd-tools colormodes/4x4_8bit_lab.psd's gradient (worked out in
      ImgLabFill's header), and the two-stop / turning-stop cases against
      ImgLayerFx's bend.
  Expected values come from the encodings and formulas, not from the
  compositor.

  Optional: FMX_PSD_CORPUS = the psd-tools test files: the 16-bit Lab file
  whose gradient fill is stored without pixels is compared with its merged
  image in Lab.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgLayers, ImgLayersHi, ImgFile, ImgHiBit, ImgPsd,
  ImgPsdLayers, ImgWorkSpace, ImgLabStore, ImgLabPlane, ImgLabFill;

var
  Passed, Failed: Integer;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then
  begin
    Inc(Passed);
    WriteLn('  ok   ', Msg);
  end
  else
  begin
    Inc(Failed);
    WriteLn('  FAIL ', Msg);
  end;
end;

{ ---------- a Lab PSD written here ---------- }

type
  TCodes = array[0..2] of Integer;   (* 8-bit Lab codes: L * 2.55, a + 128, b + 128 *)
  TLayerSpec = record
    Rect: TIntRect;
    C: TCodes;
    Opacity: Byte;
  end;
  TLayerSpecs = array of TLayerSpec;

procedure W8(S: TStream; V: Byte);
begin
  S.WriteBuffer(V, 1);
end;

procedure W16(S: TStream; V: Integer);
begin
  W8(S, (V shr 8) and $FF);
  W8(S, V and $FF);
end;

procedure W32(S: TStream; V: Integer);
begin
  W16(S, (V shr 16) and $FFFF);
  W16(S, V and $FFFF);
end;

procedure WStr(S: TStream; const T: AnsiString);
begin
  if T <> '' then S.WriteBuffer(T[1], Length(T));
end;

(* a code as the file stores it *)
function FileVal(C, Ch, Bits: Integer): Integer;
begin
  if Bits = 8 then Result := C
  else if Ch = 0 then Result := C * 257
  else Result := EnsureRange(32768 + (C - 128) * 256, 0, 65535);
end;

procedure WSample(S: TStream; V, Bits: Integer);
begin
  if Bits = 8 then W8(S, V) else W16(S, V);
end;

function MakeLabPsd(W, H, Bits: Integer; const L: TLayerSpecs): TBytes;
var
  S, LI, Ch: TMemoryStream;
  I, C, N, Bp: Integer;
  LW, LH: Integer;
begin
  S := TMemoryStream.Create;
  LI := TMemoryStream.Create;
  Ch := TMemoryStream.Create;
  try
    Bp := Bits div 8;
    WStr(S, '8BPS');
    W16(S, 1);
    W32(S, 0);
    W16(S, 0);
    W16(S, 3);
    W32(S, H);
    W32(S, W);
    W16(S, Bits);
    W16(S, 9);
    W32(S, 0); (* colour mode data *)
    W32(S, 0); (* image resources *)
    (* layer info *)
    W16(LI, Length(L));
    for I := 0 to High(L) do
    begin
      LW := L[I].Rect.Right - L[I].Rect.Left;
      LH := L[I].Rect.Bottom - L[I].Rect.Top;
      W32(LI, L[I].Rect.Top);
      W32(LI, L[I].Rect.Left);
      W32(LI, L[I].Rect.Bottom);
      W32(LI, L[I].Rect.Right);
      W16(LI, 4);
      for C := -1 to 2 do
      begin
        W16(LI, C);
        W32(LI, 2 + LW * LH * Bp);
      end;
      WStr(LI, '8BIMnorm');
      W8(LI, L[I].Opacity);
      W8(LI, 0);
      W8(LI, 0);
      W8(LI, 0);
      W32(LI, 4 + 4 + 4);
      W32(LI, 0); (* mask *)
      W32(LI, 0); (* blending ranges *)
      W8(LI, 1);
      WStr(LI, 'L');
      W16(LI, 0);
      for C := -1 to 2 do
      begin
        W16(Ch, 0);
        for N := 0 to LW * LH - 1 do
          if C < 0 then WSample(Ch, (1 shl Bits) - 1, Bits)
          else WSample(Ch, FileVal(L[I].C[C], C, Bits), Bits);
      end;
    end;
    LI.CopyFrom(Ch, 0);
    if LI.Size mod 2 = 1 then W8(LI, 0);
    W32(S, LI.Size + 4 + 4);
    W32(S, LI.Size);
    S.CopyFrom(LI, 0);
    W32(S, 0); (* global mask *)
    (* merged image: the bottom layer's colour *)
    W16(S, 0);
    for C := 0 to 2 do
      for N := 0 to W * H - 1 do WSample(S, FileVal(L[0].C[C], C, Bits), Bits);
    Result := nil;
    SetLength(Result, S.Size);
    Move(S.Memory^, Result[0], S.Size);
  finally
    S.Free;
    LI.Free;
    Ch.Free;
  end;
end;

function LoadBytes(const B: TBytes): TImgDocument;
var
  S: TMemoryStream;
begin
  S := TMemoryStream.Create;
  try
    S.WriteBuffer(B[0], Length(B));
    S.Position := 0;
    Result := LoadPsdFromStream(S);
  finally
    S.Free;
  end;
end;

function Spec(L, T, R, B: Integer; C0, C1, C2: Integer; Op: Byte): TLayerSpec;
begin
  Result.Rect := IntRect(L, T, R, B);
  Result.C[0] := C0;
  Result.C[1] := C1;
  Result.C[2] := C2;
  Result.Opacity := Op;
end;

(* two layers: an opaque one far outside sRGB (L 50, a +100, b -100), a
   half-opaque one over its left half *)
function TwoLayers: TLayerSpecs;
begin
  Result := nil;
  SetLength(Result, 2);
  Result[0] := Spec(0, 0, 8, 6, 128, 228, 28, 255);
  Result[1] := Spec(0, 0, 4, 6, 180, 60, 200, 128);
end;

(* the Lab composite in 8-bit codes (16-bit documents: rounded) *)
procedure LabAt(D: TImgDocument; X, Y: Integer; out C: TCodes);
var
  R: TRaster;
  H: TRaster16;
  L, A, B: Word;
begin
  if D.BitDepth = 16 then
  begin
    H := HiRenderRangeLab(D, 0, D.Count - 1, 0, IntRect(0, 0, D.Width, D.Height));
    try
      L := H[X, Y].R;
      A := H[X, Y].G;
      B := H[X, Y].B;
      LabStore16ToFile16(L, A, B);
      C[0] := Round(L / 257);
      C[1] := Round((A - 32768) / 256 + 128);
      C[2] := Round((B - 32768) / 256 + 128);
    finally
      H.Free;
    end;
  end
  else
  begin
    R := RenderRangeLab(D, 0, D.Count - 1, 0, IntRect(0, 0, D.Width, D.Height));
    try
      C[0] := R[X, Y].R;
      C[1] := R[X, Y].G;
      C[2] := R[X, Y].B;
    finally
      R.Free;
    end;
  end;
end;

function Near(const C: TCodes; C0, C1, C2, Tol: Integer): Boolean;
begin
  Result := (Abs(C[0] - C0) <= Tol) and (Abs(C[1] - C1) <= Tol) and (Abs(C[2] - C2) <= Tol);
end;

function CodesTxt(const C: TCodes): string;
begin
  Result := Format('%d %d %d', [C[0], C[1], C[2]]);
end;

{ ---------- the file's values ---------- }

procedure TestKept(Bits: Integer);
var
  D: TImgDocument;
  C: TCodes;
  T: string;
  P: TLabPlane;
begin
  T := Format(' (%d bits)', [Bits]);
  D := LoadBytes(MakeLabPsd(8, 6, Bits, TwoLayers));
  try
    Check(D.LabBlend, 'a Lab PSD composites in Lab' + T);
    Check((D.Count = 2) and (ObjLabPlane(D[0]) <> nil) and (ObjLabPlane(D[1]) <> nil),
      'each layer keeps its Lab channels' + T);
    P := ObjLabPlane(D[0]);
    Check((P <> nil) and (P.Bits = Bits), 'at the file''s depth' + T);
    LabAt(D, 6, 3, C);
    Check(Near(C, 128, 228, 28, 0), 'an opaque layer outside sRGB keeps its Lab values: ' + CodesTxt(C) + T);
    (* half of each: (128 + 180) / 2, (228 + 60) / 2, (28 + 200) / 2 *)
    LabAt(D, 1, 3, C);
    Check(Near(C, 154, 144, 114, 1), 'half-opaque layer mixed with the file''s values in Lab: ' + CodesTxt(C) + T);
    Check(LabPlaneCount(D) = 2, 'both planes in use' + T);
    (* without the planes: the clipped colour is mixed *)
    SetObjLabPlane(D[0], nil);
    SetObjLabPlane(D[1], nil);
    D.Changed;
    LabAt(D, 6, 3, C);
    Check(not Near(C, 128, 228, 28, 8), 'without them the colour is clipped first (as before): ' + CodesTxt(C) + T);
  finally
    D.Free;
  end;
end;

{ ---------- edits ---------- }

procedure Paint(O: TImgObject; X0, X1: Integer; const C: TPixel);
var
  X, Y: Integer;
begin
  for Y := 0 to O.Raster.Height - 1 do
    for X := X0 to X1 do O.Raster.PixelPtr(X, Y)^ := C;
  if ObjHi(O) <> nil then ObjHi(O).SyncFrom(O.Raster);
end;

procedure TestEdits(Bits: Integer);
var
  D: TImgDocument;
  C, Want: TCodes;
  T: string;
  Saved: TRaster;
  SavedHi: TRaster16;
  Px: TPixel;
  Dup: TImgObject;
begin
  T := Format(' (%d bits)', [Bits]);
  D := LoadBytes(MakeLabPsd(8, 6, Bits, TwoLayers));
  try
    Saved := D[0].Raster.Clone;
    if ObjHi(D[0]) <> nil then SavedHi := ObjHi(D[0]).Clone else SavedHi := nil;
    Paint(D[0], 5, 6, MakePixel(30, 120, 200));
    D.Changed;
    Px := MakePixel(30, 120, 200);
    LabPxFromRgb8(Px);
    Want[0] := Px.R;
    Want[1] := Px.G;
    Want[2] := Px.B;
    LabAt(D, 5, 3, C);
    Check(Near(C, Want[0], Want[1], Want[2], 1), 'a painted pixel: its new colour (' + CodesTxt(C) + ')' + T);
    LabAt(D, 7, 3, C);
    Check(Near(C, 128, 228, 28, 0), 'an unpainted pixel of the same layer: still the file''s values' + T);
    Check(LabPlaneUsedPixels(D[0], Bits = 16) = 8 * 6 - 2 * 6, 'the plane gives the unpainted pixels' + T);
    (* undo: the old pixels, the file's values again *)
    D[0].Raster.Assign(Saved);
    if SavedHi <> nil then ObjHi(D[0]).Assign(SavedHi);
    D.Changed;
    LabAt(D, 5, 3, C);
    Check(Near(C, 128, 228, 28, 0), 'undone: the file''s values again' + T);
    (* the layer duplicated keeps them *)
    Dup := TImgObject.Create('dup', 1, 1);
    Dup.Raster.Assign(D[0].Raster);
    if ObjHi(D[0]) <> nil then
    begin
      Dup.Hi := TRaster16.Create(0, 0);
      ObjHi(Dup).Assign(ObjHi(D[0]));
    end;
    Dup.CopyLayerProps(D[0]);
    Check((ObjLabPlane(Dup) <> nil) and (ObjLabPlane(Dup) <> ObjLabPlane(D[0])) and
      (LabPlaneUsedPixels(Dup, Bits = 16) = 48), 'a duplicate has its own copy' + T);
    Dup.Free;
    (* resized: no longer the file's layer *)
    D[0].Raster.ResizeCanvas(9, 6, 0, 0, MakePixel(0, 0, 0, 0));
    if ObjHi(D[0]) <> nil then ObjHi(D[0]).FromRaster(D[0].Raster);
    D.Changed;
    Check(LabPlaneUsedPixels(D[0], Bits = 16) = 0, 'a layer of another size takes nothing from it' + T);
    LabAt(D, 6, 3, C);
    Check(not Near(C, 128, 228, 28, 8), 'and is composited from its RGB pixels' + T);
    Saved.Free;
    SavedHi.Free;
  finally
    D.Free;
  end;
end;

{ ---------- files ---------- }

function SameCodes(P, Q: TLabPlane): Boolean;
var
  I: Integer;
begin
  Result := (P <> nil) and (Q <> nil) and (P.Bits = Q.Bits) and (Length(P.Codes) = Length(Q.Codes));
  if Result then
    for I := 0 to High(P.Codes) do
      if P.Codes[I] <> Q.Codes[I] then Exit(False);
end;

function OutDir: string;
begin
  Result := GetEnvironmentVariable('FMX_TEST_OUT');
  if Result = '' then Result := GetTempDir;
  Result := IncludeTrailingPathDelimiter(Result);
end;

procedure TestFiles(Bits: Integer);
var
  D, B: TImgDocument;
  S: TMemoryStream;
  T, F: string;
  C, Want: TCodes;
  Px: TPixel;
  Rec: TBytes;
begin
  T := Format(' (%d bits)', [Bits]);
  D := LoadBytes(MakeLabPsd(8, 6, Bits, TwoLayers));
  try
    Paint(D[1], 0, 0, MakePixel(250, 250, 0));
    D.Changed;
    S := TMemoryStream.Create;
    try
      SavePsdToStream(D, S);
      S.Position := 0;
      B := LoadPsdFromStream(S);
    finally
      S.Free;
    end;
    try
      Check(B.LabBlend and (B.Count = 2), 'PSD round trip: a Lab document' + T);
      Check(SameCodes(ObjLabPlane(D[0]), ObjLabPlane(B[0])), 'PSD round trip: the Lab values unchanged, exactly' + T);
      Check(LabPlaneUsedPixels(B[1], Bits = 16) = 4 * 6, 'PSD round trip: the painted layer''s record fits all its pixels' + T);
      LabAt(B, 6, 3, C);
      Check(Near(C, 128, 228, 28, 0), 'PSD round trip: still outside sRGB' + T);
      Px := MakePixel(250, 250, 0);
      LabPxFromRgb8(Px);
      Want[0] := Px.R;
      Want[1] := Px.G;
      Want[2] := Px.B;
      LabAt(B, 0, 3, C);
      LabAt(D, 0, 3, Want);
      Check(Near(C, Want[0], Want[1], Want[2], 1), 'PSD round trip: the painted pixels as painted' + T);
    finally
      B.Free;
    end;
    F := OutDir + Format('lab13_%d.fxp', [Bits]);
    SaveImageFile(D, F);
    B := LoadImageFile(F);
    try
      Check(SameCodes(ObjLabPlane(D[0]), ObjLabPlane(B[0])), '.fxp round trip: the Lab values unchanged, exactly' + T);
      LabAt(B, 6, 3, C);
      Check(Near(C, 128, 228, 28, 0), '.fxp round trip: still outside sRGB' + T);
    finally
      B.Free;
      DeleteFile(F);
    end;
    (* a record for other pixels is dropped *)
    Rec := LabPlaneEncode(D[0], True);
    Check(Length(Rec) > 0, 'the record of a plane' + T);
    Check(LabPlaneDecode(D[0], Rec, 0, Length(Rec), True) <> nil, 'read back for its own pixels' + T);
    Paint(D[0], 2, 2, MakePixel(1, 2, 3));
    Check(LabPlaneDecode(D[0], Rec, 0, Length(Rec), True) = nil, 'dropped for changed pixels' + T);
  finally
    D.Free;
  end;
end;

{ ---------- the merged image's matte ---------- }

procedure TestUnmatte;
var
  P: TLabPlane;
  A8: TBytes;
begin
  P := TLabPlane.CreatePlane(2, 1, 8);
  try
    (* a colour (L 40, a 60, b -50) at half alpha over white *)
    P.Codes[0] := Round((102 + 255) / 2);
    P.Codes[1] := Round((188 + 128) / 2);
    P.Codes[2] := Round((78 + 128) / 2);
    P.Codes[3] := 10;
    P.Codes[4] := 20;
    P.Codes[5] := 30;
    SetLength(A8, 2);
    A8[0] := 128;
    A8[1] := 255;
    LabPlaneUnmatte(P, A8, nil);
    Check((Abs(P.Codes[0] - 102) <= 1) and (Abs(P.Codes[1] - 188) <= 1) and (Abs(P.Codes[2] - 78) <= 1),
      Format('merged image: the white matte undone in Lab (%d %d %d)', [P.Codes[0], P.Codes[1], P.Codes[2]]));
    Check((P.Codes[3] = 10) and (P.Codes[4] = 20) and (P.Codes[5] = 30), 'merged image: opaque pixels untouched');
  finally
    P.Free;
  end;
end;

{ ---------- Lab gradients ---------- }

function Stop(Loc: Integer; L, A, B: Double): TLabStop;
begin
  Result.Loc := Loc;
  Result.Mid := 50;
  Result.Lab[0] := L;
  Result.Lab[1] := A;
  Result.Lab[2] := B;
end;

procedure TestGradient;
var
  S: TLabStopArr;
  V: TLabVec;
  U, Want: Double;
  I: Integer;
  Ok: Boolean;
begin
  (* psd-tools colormodes/4x4_8bit_lab.psd: stops at 0 / 50 / 100 %,
     smoothness 100 %; its pixels at 25 % and 75 % in codes *)
  SetLength(S, 3);
  S[0] := Stop(0, 19.07, 52.29, -85.08);
  S[1] := Stop(2048, 54.29, 80.8, 69.89);
  S[2] := Stop(4096, 96.84, -14.39, 92.87);
  LabGradientAt(S, 100, 0.25, V);
  Check((Abs(V[0] * 2.55 - 86.75) < 0.1) and (Abs(V[1] + 128 - 200.49) < 0.1) and (Abs(V[2] + 128 - 118.97) < 0.1),
    Format('Lab gradient at 25 %%: %.2f %.2f %.2f (file 86.75 200.49 118.97)', [V[0] * 2.55, V[1] + 128, V[2] + 128]));
  LabGradientAt(S, 100, 0.75, V);
  Check((Abs(V[0] * 2.55 - 198.30) < 0.1) and (Abs(V[1] + 128 - 162.97) < 0.1) and (Abs(V[2] + 128 - 219.06) < 0.1),
    Format('Lab gradient at 75 %%: %.2f %.2f %.2f (file 198.30 162.97 219.06)', [V[0] * 2.55, V[1] + 128, V[2] + 128]));
  LabGradientAt(S, 100, 0.5, V);
  Check((Abs(V[0] - 54.29) < 1e-6) and (Abs(V[1] - 80.8) < 1e-6), 'Lab gradient: a stop''s own colour at its place');
  LabGradientAt(S, 0, 0.25, V);
  Check(Abs(V[0] - (19.07 + 54.29) / 2) < 1e-6, 'Lab gradient: smoothness 0 mixes linearly');
  (* two stops: ImgLayerFx's (1 - k) u + k smoothstep(u) bend *)
  SetLength(S, 2);
  S[0] := Stop(0, 10, -40, 30);
  S[1] := Stop(4096, 90, 60, -20);
  Ok := True;
  for I := 0 to 20 do
  begin
    U := I / 20;
    LabGradientAt(S, 60, U, V);
    Want := 10 + 80 * ((1 - 0.3) * U + 0.3 * U * U * (3 - 2 * U));
    if Abs(V[0] - Want) > 1e-6 then Ok := False;
  end;
  Check(Ok, 'Lab gradient: two stops bend as the RGB Classic gradient');
  (* a stop the colour turns back at, at full smoothness: tangent 0 *)
  SetLength(S, 3);
  S[0] := Stop(0, 20, 0, 0);
  S[1] := Stop(2048, 80, 0, 0);
  S[2] := Stop(4096, 20, 0, 0);
  LabGradientAt(S, 100, 0.25, V);
  Check(Abs(V[0] - (20 + 60 * 0.5 + 0.5 * 60 * 0.125)) < 1e-6,
    Format('Lab gradient: a turning stop rests (%.3f)', [V[0]]));
end;

{ ---------- the corpus ---------- }

procedure TestCorpus;
var
  Dir, F: string;
  D, Pv: TImgDocument;
  H: TRaster16;
  P: TLabPlane;
  X, Y, MaxD: Integer;
  L, A, B: Word;
begin
  Dir := GetEnvironmentVariable('FMX_PSD_CORPUS');
  F := IncludeTrailingPathDelimiter(Dir) + 'colormodes' + PathDelim + '4x4_16bit_lab.psd';
  if (Dir = '') or not FileExists(F) then
  begin
    WriteLn('  (FMX_PSD_CORPUS not set: corpus check skipped)');
    Exit;
  end;
  D := LoadImageFile(F);
  PsdForcePreview := True;
  try
    Pv := LoadImageFile(F);
  finally
    PsdForcePreview := False;
  end;
  H := nil;
  try
    H := HiRenderRangeLab(D, 0, D.Count - 1, 0, IntRect(0, 0, D.Width, D.Height));
    (* the merged image's Lab: the preview object's plane *)
    P := ObjLabPlane(Pv[Pv.Count - 1]);
    MaxD := 0;
    if (P <> nil) and (H <> nil) then
      for Y := 0 to 3 do
        for X := 0 to 3 do
        begin
          L := H[X, Y].R;
          A := H[X, Y].G;
          B := H[X, Y].B;
          LabStore16ToFile16(L, A, B);
          MaxD := Max(MaxD, Abs(L - P.Codes[(Y * 4 + X) * 3]));
          MaxD := Max(MaxD, Abs(A - P.Codes[(Y * 4 + X) * 3 + 1]));
          MaxD := Max(MaxD, Abs(B - P.Codes[(Y * 4 + X) * 3 + 2]));
        end;
    Check((P <> nil) and (H <> nil) and (MaxD <= 257), Format('psd-tools 4x4_16bit_lab: the gradient fill drawn in Lab is within %d / 65535 of Photoshop''s merged Lab', [MaxD]));
  finally
    H.Free;
    D.Free;
    Pv.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  try
    TestKept(8);
    TestKept(16);
    TestEdits(8);
    TestEdits(16);
    TestFiles(8);
    TestFiles(16);
    TestUnmatte;
    TestGradient;
    TestCorpus;
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('  FAIL exception: ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestLab13: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
