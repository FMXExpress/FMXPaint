program TestVectorShape;

(*
  FMXPaint - vector shapes read from PSD files (ImgPsdVector) and the
  layer effects that follow their paths.

  - parsing: every layer with a vector mask or shape (vmsk / vsms) in
    psd-tools' test files (FMX_PSD_CORPUS) has the subpaths, operations
    and knots psd-tools reads (TestVectorShape_ref.py writes them)
  - geometry: exact coverage of squares, half-pixel edges, a circle, the
    four path operations, merged subpaths, inversion; signed distances
  - .fxp: the path survives the VSHP chunk; files without one load
  - PSD: an untouched path is written back byte for byte, a moved shape
    keeps its path at its new place, a new one is written as vmsk
  - drawing: an outside stroke follows the path, not the pixels, in 8 and
    16 bits; edited pixels drop the path

  Exit code 1 when a check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgFile, ImgPsd, ImgPsdLayers, ImgLayers, ImgHiBit,
  ImgLayerFx, ImgLayerFxPsd, ImgLayersHi, ImgPsdVector;

type
  TSingleArr = array of Single;

var
  NPass, NFail: Integer;
  OutDir: string;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then
  begin
    Inc(NPass);
    WriteLn('PASS ', Msg);
  end
  else
  begin
    Inc(NFail);
    WriteLn('FAIL ', Msg);
  end;
end;

function Px(R: TRaster; X, Y: Integer): TPixel;
begin
  Result := R.PixelPtr(X, Y)^;
end;

function PS(const P: TPixel): string;
begin
  Result := Format('(%d,%d,%d,%d)', [P.R, P.G, P.B, P.A]);
end;

(* ---------------------------------------------------------------- shapes *)

procedure SetKnot(var K: TVecKnot; X, Y: Double);
begin
  K.X := X;
  K.Y := Y;
  K.InX := X;
  K.InY := Y;
  K.OutX := X;
  K.OutY := Y;
  K.Linked := False;
end;

procedure AddRect(V: TVecShape; X0, Y0, X1, Y1: Double; Op: Integer);
var
  N: Integer;
begin
  N := Length(V.Subpaths);
  SetLength(V.Subpaths, N + 1);
  V.Subpaths[N].Closed := True;
  V.Subpaths[N].Op := Op;
  V.Subpaths[N].Rest := nil;
  SetLength(V.Subpaths[N].Knots, 4);
  SetKnot(V.Subpaths[N].Knots[0], X0, Y0);
  SetKnot(V.Subpaths[N].Knots[1], X1, Y0);
  SetKnot(V.Subpaths[N].Knots[2], X1, Y1);
  SetKnot(V.Subpaths[N].Knots[3], X0, Y1);
  V.Changed;
end;

(* a circle of four cubic Beziers *)
procedure AddCircle(V: TVecShape; CX, CY, R: Double);
var
  N: Integer;
  K: Double;

  procedure Kn(J: Integer; X, Y, IX, IY, OX, OY: Double);
  begin
    V.Subpaths[N].Knots[J].X := X;
    V.Subpaths[N].Knots[J].Y := Y;
    V.Subpaths[N].Knots[J].InX := IX;
    V.Subpaths[N].Knots[J].InY := IY;
    V.Subpaths[N].Knots[J].OutX := OX;
    V.Subpaths[N].Knots[J].OutY := OY;
    V.Subpaths[N].Knots[J].Linked := True;
  end;

begin
  N := Length(V.Subpaths);
  SetLength(V.Subpaths, N + 1);
  V.Subpaths[N].Closed := True;
  V.Subpaths[N].Op := 1;
  V.Subpaths[N].Rest := nil;
  SetLength(V.Subpaths[N].Knots, 4);
  K := R * 0.5522847498;
  Kn(0, CX, CY - R, CX - K, CY - R, CX + K, CY - R);
  Kn(1, CX + R, CY, CX + R, CY - K, CX + R, CY + K);
  Kn(2, CX, CY + R, CX + K, CY + R, CX - K, CY + R);
  Kn(3, CX - R, CY, CX - R, CY + K, CX - R, CY - K);
  V.Changed;
end;

function CoverSum(V: TVecShape; const WR: TIntRect; out C: TSingleArr): Double;
var
  I: Integer;
begin
  SetLength(C, RectWidth(WR) * RectHeight(WR));
  VecCoverage(V, 0, 0, WR, C);
  Result := 0;
  for I := 0 to High(C) do Result := Result + C[I];
end;

procedure TestGeometry;
var
  V: TVecShape;
  C, D: TSingleArr;
  WR: TIntRect;
  S: Double;
  Ops: array[0..3] of Integer;
  Want: array[0..3] of Double;
  I: Integer;
  X0, Y0, X1, Y1: Double;
  Ok: Boolean;
begin
  WR := IntRect(0, 0, 8, 8);
  V := TVecShape.Create;
  try
    AddRect(V, 2, 2, 6, 6, 1);
    S := CoverSum(V, WR, C);
    Check(Abs(S - 16) < 1e-4, Format('coverage: a 4x4 square covers 16 pixels (%.5f)', [S]));
    Check((Abs(C[3 * 8 + 3] - 1) < 1e-6) and (C[1 * 8 + 1] = 0) and (C[3 * 8 + 6] = 0),
      'coverage: inside 1, outside 0');
    Check(V.Inside(4, 4) and not V.Inside(7, 4), 'inside test');
    Ok := V.Bounds(X0, Y0, X1, Y1);
    Check(Ok and (Abs(X0 - 2) < 1e-9) and (Abs(Y0 - 2) < 1e-9) and (Abs(X1 - 6) < 1e-9) and (Abs(Y1 - 6) < 1e-9),
      Format('bounds (%g, %g, %g, %g)', [X0, Y0, X1, Y1]));
    SetLength(D, 64);
    VecSignedDistance(V, 0, 0, WR, 10, D);
    Check(Abs(D[3 * 8 + 3] + 1.5) < 1e-5, Format('distance: (3.5, 3.5) is 1.5 inside (%.4f)', [D[3 * 8 + 3]]));
    Check(Abs(D[3 * 8 + 7] - 1.5) < 1e-5, Format('distance: (7.5, 3.5) is 1.5 outside (%.4f)', [D[3 * 8 + 7]]));
    Check(Abs(D[7 * 8 + 7] - Sqrt(4.5)) < 1e-5, Format('distance: (7.5, 7.5) is 2.12 from the corner (%.4f)', [D[7 * 8 + 7]]));
    (* the same square, shifted half a pixel *)
    V.Subpaths := nil;
    AddRect(V, 2.5, 2.5, 5.5, 5.5, 1);
    S := CoverSum(V, WR, C);
    Check(Abs(S - 9) < 1e-4, Format('coverage: a 3x3 square at half pixels covers 9 (%.5f)', [S]));
    Check((Abs(C[3 * 8 + 2] - 0.5) < 1e-5) and (Abs(C[2 * 8 + 2] - 0.25) < 1e-5) and (Abs(C[3 * 8 + 3] - 1) < 1e-5),
      Format('coverage: edges 0.5, corners 0.25 (%.4f, %.4f)', [C[3 * 8 + 2], C[2 * 8 + 2]]));
    (* inverted *)
    V.Subpaths := nil;
    AddRect(V, 2, 2, 6, 6, 1);
    V.Invert := True;
    V.Changed;
    S := CoverSum(V, WR, C);
    Check(Abs(S - 48) < 1e-4, Format('coverage: inverted, the rest of the rectangle (%.5f)', [S]));
    V.Invert := False;
    (* a circle of radius 10 *)
    V.Subpaths := nil;
    AddCircle(V, 12.3, 11.7, 10);
    S := CoverSum(V, IntRect(0, 0, 25, 25), C);
    Check(Abs(S - Pi * 100) < 0.4, Format('coverage: a circle of radius 10 covers pi r^2 (%.3f)', [S]));
    Check(C[12 * 25 + 12] = 1, 'coverage: the circle''s middle is full');
  finally
    V.Free;
  end;
  (* the operations of a second 10x10 square, overlapping a quarter *)
  Ops[0] := 1;   Want[0] := 175;   (* union *)
  Ops[1] := 2;   Want[1] := 75;    (* subtract *)
  Ops[2] := 3;   Want[2] := 25;    (* intersect *)
  Ops[3] := 0;   Want[3] := 150;   (* exclude *)
  for I := 0 to 3 do
  begin
    V := TVecShape.Create;
    try
      AddRect(V, 0, 0, 10, 10, 1);
      AddRect(V, 5, 5, 15, 15, Ops[I]);
      S := CoverSum(V, IntRect(0, 0, 16, 16), C);
      Check(Abs(S - Want[I]) < 1e-3, Format('operation %d: area %.3f, want %.0f', [Ops[I], S, Want[I]]));
    finally
      V.Free;
    end;
  end;
  (* merged into the first component: even-odd *)
  V := TVecShape.Create;
  try
    AddRect(V, 0, 0, 10, 10, 1);
    AddRect(V, 5, 5, 15, 15, -1);
    S := CoverSum(V, IntRect(0, 0, 16, 16), C);
    Check(Abs(S - 150) < 1e-3, Format('merged subpaths fill even-odd (%.3f)', [S]));
    Check(Length(V.Boundary) > 0, 'merged subpaths have a boundary');
  finally
    V.Free;
  end;
  (* a subtract as the first operation leaves the rest of the plane *)
  V := TVecShape.Create;
  try
    AddRect(V, 2, 2, 6, 6, 2);
    S := CoverSum(V, IntRect(0, 0, 8, 8), C);
    Check(Abs(S - 48) < 1e-3, Format('subtract first: the plane minus the square (%.3f)', [S]));
  finally
    V.Free;
  end;
end;

(* ---------------------------------------------------------------- objects *)

(* white 64x64 document; a 40x40 shape at (12, 12) whose path is a circle
   of radius 16 round (20, 20) and whose pixels are only the square
   10..30 inside it: pixels that do not show the path *)
function ShapeDoc: TImgDocument;
var
  O: TImgObject;
  V: TVecShape;
  X, Y: Integer;
begin
  Result := TImgDocument.Create(64, 64, MakePixel(255, 255, 255));
  O := TImgObject.Create('Shape', 40, 40);
  O.Raster.Clear(MakePixel(0, 0, 0, 0));
  for Y := 10 to 29 do
    for X := 10 to 29 do O.Raster.PixelPtr(X, Y)^ := MakePixel(255, 0, 0);
  O.Left := 12;
  O.Top := 12;
  O.PsdKind := 3;
  Result.AddObject(O);
  Result.ActiveIndex := 1;
  V := TVecShape.Create;
  V.Key := 'vsms';
  AddCircle(V, 20, 20, 16);
  SetObjVecShape(O, V);
end;

function SamePath(A, B: TVecShape; DX, DY, Tol: Double): Boolean;
var
  I, K: Integer;
  P, Q: TVecKnot;
begin
  Result := (A <> nil) and (B <> nil) and (Length(A.Subpaths) = Length(B.Subpaths)) and
    (A.Invert = B.Invert) and (A.Disabled = B.Disabled);
  if not Result then Exit;
  for I := 0 to High(A.Subpaths) do
  begin
    if (A.Subpaths[I].Closed <> B.Subpaths[I].Closed) or (A.Subpaths[I].Op <> B.Subpaths[I].Op) or
      (Length(A.Subpaths[I].Knots) <> Length(B.Subpaths[I].Knots)) then Exit(False);
    for K := 0 to High(A.Subpaths[I].Knots) do
    begin
      P := A.Subpaths[I].Knots[K];
      Q := B.Subpaths[I].Knots[K];
      if (Abs(P.X + DX - Q.X) > Tol) or (Abs(P.Y + DY - Q.Y) > Tol) or
        (Abs(P.InX + DX - Q.InX) > Tol) or (Abs(P.InY + DY - Q.InY) > Tol) or
        (Abs(P.OutX + DX - Q.OutX) > Tol) or (Abs(P.OutY + DY - Q.OutY) > Tol) then Exit(False);
    end;
  end;
end;

function SameBytes(const A, B: TBytes): Boolean;
begin
  Result := (Length(A) > 0) and (Length(A) = Length(B)) and CompareMem(@A[0], @B[0], Length(A));
end;

procedure TestFxp;
var
  D, B: TImgDocument;
  S: TMemoryStream;
  V: TVecShape;
begin
  D := ShapeDoc;
  S := TMemoryStream.Create;
  try
    V := ObjVecShapeRaw(D[1]);
    V.Stroke.Present := True;
    V.Stroke.Enabled := True;
    V.Stroke.Width := 3;
    V.Stroke.Align := 2;
    V.Stroke.Opacity := 50;
    V.Invert := False;
    SetLength(V.Head, 26);
    FillChar(V.Head[0], 26, 0);
    V.Head[1] := 6;
    SaveImageToStream(D, S, '.fxp');
    S.Position := 0;
    B := LoadImageFromStream(S, '.fxp');
    try
      Check(SameBytes(VecShapeToBytes(ObjVecShapeRaw(B[1])), VecShapeToBytes(V)),
        '.fxp: the path, its stroke style and raw records survive the VSHP chunk');
      Check(ObjVecShape(B[1]) <> nil, '.fxp: the path still matches the pixels');
      Check(ObjVecShapeRaw(B[0]) = nil, '.fxp: objects without a path stay without');
    finally
      B.Free;
    end;
    (* a file without paths has no VSHP chunk and loads as before *)
    SetObjVecShape(D[1], nil);
    S.Clear;
    SaveImageToStream(D, S, '.fxp');
    S.Position := 0;
    B := LoadImageFromStream(S, '.fxp');
    try
      Check(ObjVecShapeRaw(B[1]) = nil, '.fxp: no path, none after loading');
    finally
      B.Free;
    end;
  finally
    S.Free;
    D.Free;
  end;
end;

procedure TestPsdNew;
var
  D, B: TImgDocument;
  S: TMemoryStream;
  V: TVecShape;
  Tol: Double;
begin
  Tol := 64 / 16777216 * 2;
  D := ShapeDoc;
  S := TMemoryStream.Create;
  try
    SaveImageToStream(D, S, '.psd');
    S.Position := 0;
    B := LoadImageFromStream(S, '.psd');
    try
      V := ObjVecShapeRaw(B[1]);
      Check(V <> nil, 'PSD: a new shape''s path is written (vmsk) and read back');
      Check(SamePath(ObjVecShapeRaw(D[1]), V, D[1].Left - B[1].Left, D[1].Top - B[1].Top, Tol),
        'PSD: the knots come back within the file''s precision');
    finally
      B.Free;
    end;
    (* moved: the path moves with the object *)
    D[1].Left := D[1].Left + 5;
    D[1].Top := D[1].Top - 3;
    S.Clear;
    SaveImageToStream(D, S, '.psd');
    S.Position := 0;
    B := LoadImageFromStream(S, '.psd');
    try
      Check(SamePath(ObjVecShapeRaw(D[1]), ObjVecShapeRaw(B[1]), D[1].Left - B[1].Left,
        D[1].Top - B[1].Top, Tol), 'PSD: a moved shape keeps its path at its new place');
    finally
      B.Free;
    end;
  finally
    S.Free;
    D.Free;
  end;
end;

function KeptBlock(O: TImgObject; const Want: string): TBytes;
var
  I, Ofs, Len: Integer;
  Sig, Key: string;
begin
  Result := nil;
  I := 0;
  while PsdKeepBlock(O.PsdKeep, I, Sig, Key, Ofs, Len) do
  begin
    Inc(I);
    if Key = Want then Exit(Copy(O.PsdKeep, Ofs, Len));
  end;
end;

procedure TestPsdCorpus(const Root: string);
var
  F: string;
  D, B: TImgDocument;
  S: TMemoryStream;
  I, N, Same, Moved: Integer;
  V: TVecShape;
  Tol: Double;
begin
  F := IncludeTrailingPathDelimiter(Root) + 'effects' + PathDelim + 'stroke-effects.psd';
  if not FileExists(F) then
  begin
    WriteLn('NOTE: ', F, ' not found, PSD corpus round trip skipped');
    Exit;
  end;
  D := LoadImageFile(F);
  S := TMemoryStream.Create;
  try
    Tol := D.Width / 16777216 * 2;
    SaveImageToStream(D, S, '.psd');
    S.Position := 0;
    B := LoadImageFromStream(S, '.psd');
    try
      N := 0;
      Same := 0;
      for I := 0 to D.Count - 1 do
      begin
        V := ObjVecShapeRaw(D[I]);
        if V = nil then Continue;
        Inc(N);
        if (I < B.Count) and SamePath(V, ObjVecShapeRaw(B[I]), 0, 0, 1e-9) and
          SameBytes(KeptBlock(D[I], V.Key), KeptBlock(B[I], V.Key)) then Inc(Same);
      end;
      Check((N > 0) and (Same = N), Format('PSD: %d of %d untouched paths written back byte for byte', [Same, N]));
    finally
      B.Free;
    end;
    (* move every shape: the paths are written from the model *)
    for I := 0 to D.Count - 1 do
      if ObjVecShape(D[I]) <> nil then D[I].Left := D[I].Left + 2;
    S.Clear;
    SaveImageToStream(D, S, '.psd');
    S.Position := 0;
    B := LoadImageFromStream(S, '.psd');
    try
      N := 0;
      Moved := 0;
      for I := 0 to D.Count - 1 do
      begin
        V := ObjVecShape(D[I]);
        if (V = nil) or (VecHasStroke(V) and (V.Stroke.Align <> 0)) then Continue;
        Inc(N);
        if (I < B.Count) and SamePath(V, ObjVecShapeRaw(B[I]), D[I].Left - B[I].Left,
          D[I].Top - B[I].Top, Tol) then Inc(Moved);
      end;
      Check((N > 0) and (Moved = N), Format('PSD: %d of %d moved shapes keep their paths', [Moved, N]));
    finally
      B.Free;
    end;
  finally
    S.Free;
    D.Free;
  end;
end;

(* ---------------------------------------------------------------- parsing vs psd-tools *)

function FindScript: string;
var
  C: array[0..3] of string;
  I: Integer;
begin
  C[0] := ExtractFilePath(ParamStr(0)) + 'TestVectorShape_ref.py';
  C[1] := GetCurrentDir + PathDelim + 'TestVectorShape_ref.py';
  C[2] := GetCurrentDir + PathDelim + 'tests' + PathDelim + 'TestVectorShape_ref.py';
  C[3] := GetEnvironmentVariable('FMX_TESTS_DIR') + PathDelim + 'TestVectorShape_ref.py';
  for I := 0 to High(C) do
    if FileExists(C[I]) then Exit(C[I]);
  Result := '';
end;

function Python: string;
begin
  if FileExists('/usr/bin/python3') then Result := '/usr/bin/python3'
  else if FileExists('/usr/local/bin/python3') then Result := '/usr/local/bin/python3'
  else Result := '';
end;

function Field(const S: string; N: Integer): string;
var
  I, K, P: Integer;
begin
  K := 0;
  P := 1;
  for I := 1 to Length(S) + 1 do
    if (I > Length(S)) or (S[I] = '|') then
    begin
      if K = N then Exit(Copy(S, P, I - P));
      Inc(K);
      P := I + 1;
    end;
  Result := '';
end;

function FD(const S: string): Double;
var
  FS: TFormatSettings;
begin
  FS := DefaultFormatSettings;
  FS.DecimalSeparator := '.';
  Result := StrToFloat(S, FS);
end;

(* the Occ-th object (from 0) named Name *)
function FindNamed(D: TImgDocument; const Name: string; Occ: Integer): TImgObject;
var
  I: Integer;
begin
  Result := nil;
  for I := 0 to D.Count - 1 do
    if D[I].Name = Name then
    begin
      if Occ = 0 then Exit(D[I]);
      Dec(Occ);
    end;
end;

(* the N-th object (from 0) that is not a group *)
function FindOrdinal(D: TImgDocument; N: Integer): TImgObject;
var
  I: Integer;
begin
  Result := nil;
  for I := 0 to D.Count - 1 do
    if not D[I].IsGroup then
    begin
      if N = 0 then Exit(D[I]);
      Dec(N);
    end;
end;

procedure TestParsing(const Root: string);
var
  Script, Py, RefFile, Cur, Line, Fn, Why: string;
  L: TStringList;
  D: TImgDocument;
  O: TImgObject;
  V: TVecShape;
  I, Code, NLayers, NOk, NSkip, NFiles, SI, KI: Integer;
  Ok: Boolean;
  Kn: TVecKnot;
  Tol: Double;
begin
  Script := FindScript;
  Py := Python;
  if (Script = '') or (Py = '') then
  begin
    WriteLn('SKIP: parsing vs psd-tools (python3 or TestVectorShape_ref.py not found)');
    Exit;
  end;
  RefFile := OutDir + 'vecshape_ref.txt';
  Code := ExecuteProcess(Py, [Script, Root, RefFile]);
  if Code = 2 then
  begin
    WriteLn('SKIP: parsing vs psd-tools (psd-tools not installed)');
    Exit;
  end;
  Check((Code = 0) and FileExists(RefFile), 'psd-tools reference paths written');
  if not FileExists(RefFile) then Exit;
  L := TStringList.Create;
  D := nil;
  Cur := '';
  NLayers := 0;
  NOk := 0;
  NSkip := 0;
  NFiles := 0;
  try
    L.LoadFromFile(RefFile);
    I := 0;
    while I < L.Count do
    begin
      Line := L[I];
      Inc(I);
      if Copy(Line, 1, 2) <> 'F|' then Continue;
      Fn := Field(Line, 1);
      if Fn <> Cur then
      begin
        FreeAndNil(D);
        Cur := Fn;
        try
          D := LoadImageFile(IncludeTrailingPathDelimiter(Root) + StringReplace(Fn, '/', PathDelim, [rfReplaceAll]));
          Inc(NFiles);
        except
          D := nil;
        end;
      end;
      Inc(NLayers);
      Why := '';
      O := nil;
      if D = nil then Why := 'file does not load'
      else
      begin
        if Field(Line, 2) <> '' then O := FindNamed(D, Field(Line, 2), StrToInt(Field(Line, 3)))
        else O := FindOrdinal(D, StrToInt(Field(Line, 7)));
        if O = nil then Why := 'no such layer';
      end;
      if (O <> nil) and (O.IsGroup or O.IsAdjustment) then
      begin
        (* fill layers and groups: their paths are kept as blocks only *)
        Inc(NSkip);
        Continue;
      end;
      V := nil;
      if Why = '' then
      begin
        V := ObjVecShapeRaw(O);
        if V = nil then Why := 'no path read';
      end;
      Ok := Why = '';
      if Ok then
      begin
        Tol := Max(D.Width, D.Height) * 1e-6 + 1e-6;
        Ok := (Ord(V.Invert) = StrToInt(Field(Line, 4))) and (Ord(V.Disabled) = StrToInt(Field(Line, 5))) and
          (Length(V.Subpaths) = StrToInt(Field(Line, 6)));
        if not Ok then Why := 'flags or subpath count';
        SI := 0;
        while Ok and (I < L.Count) and (Copy(L[I], 1, 2) = 'S|') do
        begin
          Line := L[I];
          Inc(I);
          Ok := (SI < Length(V.Subpaths)) and (Ord(V.Subpaths[SI].Closed) = StrToInt(Field(Line, 1))) and
            (V.Subpaths[SI].Op = StrToInt(Field(Line, 2))) and
            (Length(V.Subpaths[SI].Knots) = StrToInt(Field(Line, 3)));
          if not Ok then
          begin
            Why := Format('subpath %d header', [SI]);
            Break;
          end;
          KI := 0;
          while (I < L.Count) and (Copy(L[I], 1, 2) = 'K|') do
          begin
            Line := L[I];
            Inc(I);
            Kn := V.Subpaths[SI].Knots[KI];
            if (Abs(Kn.X + O.Left - FD(Field(Line, 1))) > Tol) or (Abs(Kn.Y + O.Top - FD(Field(Line, 2))) > Tol) or
              (Abs(Kn.InX + O.Left - FD(Field(Line, 3))) > Tol) or (Abs(Kn.InY + O.Top - FD(Field(Line, 4))) > Tol) or
              (Abs(Kn.OutX + O.Left - FD(Field(Line, 5))) > Tol) or (Abs(Kn.OutY + O.Top - FD(Field(Line, 6))) > Tol) then
            begin
              Ok := False;
              Why := Format('subpath %d knot %d', [SI, KI]);
            end;
            Inc(KI);
          end;
          Inc(SI);
        end;
      end;
      if Ok then Inc(NOk)
      else WriteLn('  mismatch: ', Cur, ' / ', Field(L[I - 1], 0), ' ', Why);
    end;
  finally
    D.Free;
    L.Free;
  end;
  WriteLn(Format('parsing: %d layers with paths in %d files; %d match psd-tools, %d fill layers or groups skipped',
    [NLayers, NFiles, NOk, NSkip]));
  Check((NLayers > 0) and (NOk + NSkip = NLayers), 'parsing: every path matches psd-tools (subpaths, operations, knots)');
end;

(* ---------------------------------------------------------------- drawing *)

procedure TestDrawing;
var
  D: TImgDocument;
  E: TLayerEffect;
  R: TRaster;
  H: TRaster16;
  P: TPixel;
  Q: TPixel16;
begin
  D := ShapeDoc;
  try
    E := EnsureObjFx(D[1]).AddNew(fxStroke);
    E.Size := 3;
    E.Position := 0;
    E.Color := MakePixel(0, 255, 0);
    E.Opacity := 100;
    R := TRaster.Create(D.Width, D.Height);
    try
      D.Composite(R, False);
      (* (32.5, 14.5) is 1.5 outside the circle's top; the pixels start at 22 *)
      P := Px(R, 32, 14);
      Check((P.G = 255) and (P.R = 0), '8 bits: the outside stroke follows the path ' + PS(P));
      P := Px(R, 32, 12);
      Check((P.R = 255) and (P.G = 255) and (P.B = 255), '8 bits: nothing beyond the stroke ' + PS(P));
      P := Px(R, 32, 18);
      Check((P.R = 255) and (P.G = 255) and (P.B = 255), '8 bits: no stroke inside the path ' + PS(P));
      P := Px(R, 32, 32);
      Check((P.R = 255) and (P.G = 0), '8 bits: the pixels themselves ' + PS(P));
      (* the circle's left edge at x 16: (13.5, 32.5) is 2.5 outside *)
      P := Px(R, 13, 32);
      Check(P.G = 255, '8 bits: stroke on the left side ' + PS(P));
    finally
      R.Free;
    end;
    HiSetDocumentDepth(D, 16);
    Check(ObjVecShape(D[1]) <> nil, '16 bits: the path still belongs to the pixels');
    H := TRaster16.Create(D.Width, D.Height);
    try
      HiComposite(D, H);
      Q := H.PixelPtr(32, 14)^;
      Check((Q.G = 65535) and (Q.R = 0), Format('16 bits: the outside stroke follows the path (%d,%d,%d)', [Q.R, Q.G, Q.B]));
      Q := H.PixelPtr(32, 18)^;
      Check((Q.R = 65535) and (Q.G = 65535), '16 bits: no stroke inside the path');
    finally
      H.Free;
    end;
  finally
    D.Free;
  end;
  (* painted pixels: the path no longer describes them *)
  D := ShapeDoc;
  try
    D[1].Raster.PixelPtr(0, 0)^ := MakePixel(1, 2, 3);
    Check(ObjVecShape(D[1]) = nil, 'edited pixels drop the path');
    E := EnsureObjFx(D[1]).AddNew(fxStroke);
    E.Size := 3;
    E.Position := 0;
    E.Color := MakePixel(0, 255, 0);
    R := TRaster.Create(D.Width, D.Height);
    try
      D.Composite(R, False);
      P := Px(R, 32, 14);
      Check((P.R = 255) and (P.G = 255) and (P.B = 255), 'edited pixels: the stroke follows the pixels ' + PS(P));
      P := Px(R, 32, 20);
      Check((P.G = 255) and (P.R = 0), 'edited pixels: stroke round the square ' + PS(P));
    finally
      R.Free;
    end;
  finally
    D.Free;
  end;
end;

var
  Root: string;
begin
  OutDir := GetEnvironmentVariable('FMX_TEST_OUT');
  if OutDir = '' then OutDir := GetTempDir;
  OutDir := IncludeTrailingPathDelimiter(OutDir);
  ForceDirectories(OutDir);
  Root := GetEnvironmentVariable('FMX_PSD_CORPUS');
  if Root = '' then Root := GetEnvironmentVariable('PSD_CORPUS');
  TestGeometry;
  TestFxp;
  TestPsdNew;
  TestDrawing;
  if (Root <> '') and DirectoryExists(Root) then
  begin
    TestPsdCorpus(Root);
    TestParsing(Root);
  end
  else
    WriteLn('NOTE: FMX_PSD_CORPUS not set, corpus checks skipped');
  WriteLn(Format('TestVectorShape: %d passed, %d failed', [NPass, NFail]));
  if NFail > 0 then Halt(1);
end.
