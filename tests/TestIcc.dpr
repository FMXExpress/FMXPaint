program TestIcc;

(*
  FMXPaint - tests for the ICC colour engine (ImgIcc) and the profile
  readers/writers of the file formats (ImgIccIO).

    TestIcc                 self-contained tests
    TestIcc --dump DIR      writes the built-in profiles to DIR
    TestIcc DIR             also compares against LittleCMS results made by
                            tests/TestIcc_ref.py DIR (see that script)
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgFile, ImgIcc, ImgIccIO, ImgPng, ImgTiff, ImgPsd,
  ImgWebP, ImgAvif, ImgGif;

var
  Passed, Failed: Integer;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then
  begin
    Inc(Passed);
    WriteLn('PASS ', Msg);
  end
  else
  begin
    Inc(Failed);
    WriteLn('FAIL ', Msg);
  end;
end;

function ReadFileBytes(const FN: string): TBytes;
var
  FS: TFileStream;
begin
  Result := nil;
  FS := TFileStream.Create(FN, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(Result, FS.Size);
    if Length(Result) > 0 then FS.ReadBuffer(Result[0], Length(Result));
  finally
    FS.Free;
  end;
end;

procedure WriteFileBytes(const FN: string; const B: TBytes);
var
  FS: TFileStream;
begin
  FS := TFileStream.Create(FN, fmCreate);
  try
    if Length(B) > 0 then FS.WriteBuffer(B[0], Length(B));
  finally
    FS.Free;
  end;
end;

const
  BuiltinFiles: array[TIccBuiltin] of string = ('srgb', 'p3', 'adobe', 'prophoto', 'rec2020', 'linear');

procedure Dump(const Dir: string);
var
  B: TIccBuiltin;
begin
  ForceDirectories(Dir);
  for B := Low(TIccBuiltin) to High(TIccBuiltin) do
    WriteFileBytes(IncludeTrailingPathDelimiter(Dir) + 'builtin_' + BuiltinFiles[B] + '.icc',
      IccBuiltinProfile(B));
  WriteLn('dumped built-in profiles to ', Dir);
end;

function MakeXf(const A, B: TBytes; Intent: TIccIntent; BPC: Boolean = False): TIccTransform;
var
  PA, PB: TIccProfile;
begin
  PA := TIccProfile.FromBytes(A);
  PB := TIccProfile.FromBytes(B);
  try
    Result := TIccTransform.Create(PA, PB, Intent, BPC);
  finally
    PA.Free;
    PB.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)

procedure TestBuiltins;
var
  B: TIccBuiltin;
  P: TIccProfile;
  Ok: Boolean;
  M: TIccMat3;
begin
  Ok := True;
  for B := Low(TIccBuiltin) to High(TIccBuiltin) do
  begin
    P := TIccProfile.FromBytes(IccBuiltinProfile(B));
    if (P = nil) or not P.HasMatrixShaper or (P.Description <> IccBuiltinName(B)) then Ok := False;
    if (P <> nil) and ((B = ibSRGB) <> P.IsSRGB) then Ok := False;
    P.Free;
  end;
  Check(Ok, 'built-in profiles parse, have the right names, only sRGB counts as sRGB');
  P := TIccProfile.FromBytes(IccBuiltinProfile(ibSRGB));
  M := P.Matrix;
  P.Free;
  (* the standard D50 sRGB colorants (IEC 61966-2-1 profile) *)
  Check((Abs(M[0][0] - 0.4361) < 0.0005) and (Abs(M[1][0] - 0.2225) < 0.0005) and
    (Abs(M[2][2] - 0.7141) < 0.0005) and (Abs(M[1][1] - 0.7169) < 0.0005),
    Format('sRGB colorants rX=%.4f rY=%.4f gY=%.4f bZ=%.4f', [M[0][0], M[1][0], M[1][1], M[2][2]]));
  Check(IccIsSRGB(nil), 'an empty profile means sRGB');
  Check(not IccIsSRGB(IccBuiltinProfile(ibDisplayP3)), 'Display P3 is not sRGB');
  Check(IccIsSRGB(IccBuiltinProfile(ibSRGB)), 'built-in sRGB is sRGB');
  if FileExists('/usr/share/color/icc/colord/sRGB.icc') then
    Check(IccIsSRGB(ReadFileBytes('/usr/share/color/icc/colord/sRGB.icc')), 'colord sRGB (v4, para) counts as sRGB');
  if FileExists('/usr/share/color/icc/ghostscript/srgb.icc') then
    Check(IccIsSRGB(ReadFileBytes('/usr/share/color/icc/ghostscript/srgb.icc')), 'ghostscript sRGB (v2, table) counts as sRGB');
end;

procedure TestKnownValues;
var
  X: TIccTransform;
  Px: array[0..3] of TPixel;
  W: array[0..5] of Word;
  Ok: Boolean;
  I, D, MaxD: Integer;
  R: TRaster;
  Buf: array of TPixel;
begin
  (* LittleCMS 2.14: sRGB (255,0,0) -> Display P3 = (234,51,35), green -> (117,251,76) *)
  X := MakeXf(IccBuiltinProfile(ibSRGB), IccBuiltinProfile(ibDisplayP3), iiRelative);
  try
    Check(X.Kind = tkMatShaper, 'sRGB -> P3 uses the matrix/shaper path');
    Px[0] := MakePixel(255, 0, 0);
    Px[1] := MakePixel(0, 255, 0);
    Px[2] := MakePixel(128, 128, 128, 77);
    Px[3] := MakePixel(0, 0, 0);
    X.TransformBGRA8(@Px[0], @Px[0], 4);
    Check((Abs(Px[0].R - 234) <= 1) and (Abs(Px[0].G - 51) <= 1) and (Abs(Px[0].B - 35) <= 1),
      Format('sRGB red in P3 = %d,%d,%d', [Px[0].R, Px[0].G, Px[0].B]));
    Check((Abs(Px[1].R - 117) <= 1) and (Abs(Px[1].G - 251) <= 1) and (Abs(Px[1].B - 76) <= 1),
      Format('sRGB green in P3 = %d,%d,%d', [Px[1].R, Px[1].G, Px[1].B]));
    Check((Px[2].R = 128) and (Px[2].G = 128) and (Px[2].B = 128) and (Px[2].A = 77),
      'neutral grey stays neutral, alpha is copied');
    Check((Px[3].R = 0) and (Px[3].G = 0) and (Px[3].B = 0), 'black stays black');
    W[0] := 65535; W[1] := 0; W[2] := 0; W[3] := 32768; W[4] := 32768; W[5] := 32768;
    X.TransformRGB16(@W[0], @W[0], 2, 3);
    Check((Abs(W[0] - 234 * 257) < 300) and (Abs(W[3] - 32768) <= 2) and (Abs(W[4] - 32768) <= 2),
      Format('16-bit: red -> %d,%d,%d; grey -> %d', [W[0], W[1], W[2], W[3]]));
  finally
    X.Free;
  end;
  (* P3 -> sRGB -> P3 round trip inside the sRGB gamut *)
  R := TRaster.Create(64, 64);
  try
    for I := 0 to 64 * 64 - 1 do
      R.Data[I] := MakePixel(60 + (I mod 64) * 2, 60 + (I div 64) * 2, 128);
    SetLength(Buf, 64 * 64);
    Move(R.Data[0], Buf[0], 64 * 64 * 4);
    IccConvertRaster(R, IccBuiltinProfile(ibSRGB), IccBuiltinProfile(ibDisplayP3));
    IccConvertRaster(R, IccBuiltinProfile(ibDisplayP3), IccBuiltinProfile(ibSRGB));
    MaxD := 0;
    for I := 0 to 64 * 64 - 1 do
    begin
      D := Max(Abs(R.Data[I].R - Buf[I].R), Max(Abs(R.Data[I].G - Buf[I].G), Abs(R.Data[I].B - Buf[I].B)));
      if D > MaxD then MaxD := D;
    end;
    Check(MaxD <= 1, Format('sRGB -> P3 -> sRGB round trip, max error %d', [MaxD]));
  finally
    R.Free;
  end;
  (* sRGB -> sRGB is the identity *)
  X := MakeXf(IccBuiltinProfile(ibSRGB), IccBuiltinProfile(ibSRGB), iiPerceptual);
  try
    Check(X.Kind = tkIdentity, 'sRGB -> sRGB is detected as identity');
  finally
    X.Free;
  end;
  Ok := not IccConvertRaster(nil, nil, nil);
  Check(Ok, 'IccConvertRaster(nil) does nothing');
end;

procedure TestCicp;
var
  B: TBytes;
  X: TIccTransform;
begin
  Check(not IccProfileFromCicp(1, 13, B), 'nclx 1/13 is sRGB: no profile');
  Check(not IccProfileFromCicp(2, 2, B), 'nclx unspecified: no profile');
  Check(IccProfileFromCicp(12, 13, B), 'nclx 12/13 builds a profile');
  X := MakeXf(B, IccBuiltinProfile(ibDisplayP3), iiRelative);
  try
    Check(X.Kind = tkIdentity, 'nclx 12/13 = Display P3');
  finally
    X.Free;
  end;
  Check(IccProfileFromCicp(9, 1, B), 'nclx 9/1 builds a profile');
  X := MakeXf(B, IccBuiltinProfile(ibRec2020), iiRelative);
  try
    Check(X.Kind = tkIdentity, 'nclx 9/1 = Rec. 2020');
  finally
    X.Free;
  end;
  Check(IccProfileFromCicp(9, 16, B) and (TIccProfile.FromBytes(B) <> nil), 'nclx 9/16 (PQ) builds a usable profile');
  Check(IccProfileFromCicp(9, 18, B) and (Pos('HLG', IccDescription(B)) > 0), 'nclx 9/18 (HLG) builds a usable profile');
  Check(IccProfileFromCicp(1, 8, B) and (Pos('linear', IccDescription(B)) > 0), 'nclx 1/8 is linear BT.709');
  Check(not IccProfileFromChrmGama(False, [0], True, 0.45455, B), 'PNG gAMA 0.45455 alone = sRGB');
  Check(IccProfileFromChrmGama(False, [0], True, 1.0, B), 'PNG gAMA 1.0 builds a linear profile');
  Check(IccProfileFromChrmGama(True, [0.3127, 0.3290, 0.68, 0.32, 0.265, 0.69, 0.15, 0.06], True, 0.45455, B),
    'PNG cHRM (P3) + gAMA builds a profile');
end;

procedure TestSpeed;
const
  N = 4000 * 3000;
var
  Buf: array of TPixel;
  I: Integer;
  X: TIccTransform;
  T0: TDateTime;
  Ms: Double;
  W: array of Word;
begin
  SetLength(Buf, N);
  for I := 0 to N - 1 do Buf[I] := MakePixel(I and 255, (I shr 8) and 255, (I shr 16) and 255);
  X := MakeXf(IccBuiltinProfile(ibDisplayP3), IccBuiltinProfile(ibSRGB), iiRelative);
  try
    T0 := Now;
    X.TransformBGRA8(@Buf[0], @Buf[0], N);
    Ms := (Now - T0) * 86400000;
    Check(Ms < 1000, Format('12 MP P3 -> sRGB (matrix/shaper, %d threads): %.0f ms', [IccThreads, Ms]));
  finally
    X.Free;
  end;
  if FileExists('/usr/share/color/icc/colord/FOGRA39L_coated.icc') then
  begin
    X := MakeXf(IccBuiltinProfile(ibSRGB), IccBuiltinProfile(ibSRGB), iiRelative);
    X.Free;
  end;
  X := MakeXf(IccBuiltinProfile(ibSRGB), IccBuiltinProfile(ibProPhoto), iiPerceptual);
  try
    SetLength(W, 3 * 1000000);
    for I := 0 to High(W) do W[I] := (I * 7919) and $FFFF;
    T0 := Now;
    X.TransformRGB16(@W[0], @W[0], 1000000, 3);
    Ms := (Now - T0) * 86400000;
    Check(Ms < 500, Format('1 MP 16-bit sRGB -> ProPhoto: %.0f ms (tables included)', [Ms]));
  finally
    X.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* comparison with LittleCMS                                              *)
(* ---------------------------------------------------------------------- *)

type
  TCmpStats = class
  public
    Max_, MaxO: array[Boolean, Boolean] of Integer;      (* [Is16, IsLut] *)
    Sum, SumO: array[Boolean, Boolean] of Double;
    N: array[Boolean, Boolean] of Integer;
    procedure Add(Is16, IsLut: Boolean; MaxD: Integer; Mean: Double; MaxOpt: Integer; MeanOpt: Double);
    procedure Report;
  end;

procedure TCmpStats.Add(Is16, IsLut: Boolean; MaxD: Integer; Mean: Double; MaxOpt: Integer; MeanOpt: Double);
begin
  if MaxD > Max_[Is16, IsLut] then Max_[Is16, IsLut] := MaxD;
  if MaxOpt > MaxO[Is16, IsLut] then MaxO[Is16, IsLut] := MaxOpt;
  Sum[Is16, IsLut] := Sum[Is16, IsLut] + Mean;
  SumO[Is16, IsLut] := SumO[Is16, IsLut] + MeanOpt;
  Inc(N[Is16, IsLut]);
end;

procedure TCmpStats.Report;
const
  Names: array[Boolean] of string = ('matrix/TRC', 'LUT/gray/CMYK');
  Depth: array[Boolean] of string = ('8-bit', '16-bit');
var
  A, B: Boolean;
begin
  for A := False to True do
    for B := False to True do
      if N[A, B] > 0 then
        WriteLn(Format('SUMMARY %s %s (%d cases): vs lcms exact max %d, mean %.4f; vs lcms optimised max %d, mean %.4f',
          [Depth[A], Names[B], N[A, B], Max_[A, B], Sum[A, B] / N[A, B], MaxO[A, B], SumO[A, B] / N[A, B]]));
end;

(* Compares one case. Ref = LittleCMS with cmsFLAGS_NOOPTIMIZE (its float
   pipeline per pixel, the accurate reference); Opt = LittleCMS default
   (optimised: 8-bit matrix/shaper, or a resampled CLUT), reported too. *)
procedure CompareCase(const Line: string; const Dir: string; var Stats: TCmpStats);
var
  Parts: TStringList;
  Id, Kind, SrcF, DstF, Base: string;
  Intent, N, I, C, D, DO_, MaxD, MaxO, Ch, Lim: Integer;
  BPC, IsLut, Is16, Synthetic: Boolean;
  Inp, Ref, Opt: TBytes;
  X: TIccTransform;
  Px: array of TPixel;
  W: array of Word;
  Sum, SumO: Double;
  PS, PD: TIccProfile;
  Mine, RefV, OptV: Integer;
begin
  Parts := TStringList.Create;
  try
    Parts.Delimiter := '|';
    Parts.StrictDelimiter := True;
    Parts.DelimitedText := Line;
    if Parts.Count < 7 then Exit;
    Id := Parts[0]; SrcF := Parts[1]; DstF := Parts[2];
    Intent := StrToInt(Parts[3]); BPC := Parts[4] = '1'; Kind := Parts[5]; N := StrToInt(Parts[6]);
  finally
    Parts.Free;
  end;
  Base := Dir + 'case' + Format('%.3d', [StrToInt(Id)]);
  Inp := ReadFileBytes(Base + '.in');
  Ref := ReadFileBytes(Base + '.ex');
  Opt := ReadFileBytes(Base + '.out');
  X := MakeXf(ReadFileBytes(SrcF), ReadFileBytes(DstF), TIccIntent(Intent), BPC);
  PS := TIccProfile.FromBytes(ReadFileBytes(SrcF));
  PD := TIccProfile.FromBytes(ReadFileBytes(DstF));
  IsLut := PS.HasLut(True, TIccIntent(Intent)) or PD.HasLut(False, TIccIntent(Intent)) or
    (PS.ColorSpace <> IccSigRGB) or (PD.ColorSpace <> IccSigRGB);
  PS.Free;
  PD.Free;
  Synthetic := (Pos('lut_', ExtractFileName(SrcF)) = 1) or (Pos('lut_', ExtractFileName(DstF)) = 1);
  MaxD := 0; MaxO := 0;
  Sum := 0; SumO := 0;
  Is16 := Pos('16', Kind) > 0;
  try
    if not Is16 then
    begin
      SetLength(Px, N);
      for I := 0 to N - 1 do
        if Kind = 'gray8' then Px[I] := MakePixel(Inp[I], Inp[I], Inp[I])
        else if Kind = 'cmyk8' then Px[I] := MakePixel(0, 0, 0)
        else Px[I] := MakePixel(Inp[I * 3], Inp[I * 3 + 1], Inp[I * 3 + 2]);
      if Kind = 'cmyk8' then
        X.TransformCMYK8(@Inp[0], @Px[0], N, False) (* memory order C,M,Y,K *)
      else
        X.TransformBGRA8(@Px[0], @Px[0], N);
      if Kind = 'rgb2gray8' then Ch := 1 else Ch := 3;
      for I := 0 to N - 1 do
        for C := 0 to Ch - 1 do
        begin
          case C of
            0: Mine := Px[I].R;
            1: Mine := Px[I].G;
          else
            Mine := Px[I].B;
          end;
          D := Abs(Mine - Ref[I * Ch + C]);
          DO_ := Abs(Mine - Opt[I * Ch + C]);
          Sum := Sum + D; SumO := SumO + DO_;
          if D > MaxD then MaxD := D;
          if DO_ > MaxO then MaxO := DO_;
        end;
      (* matrix/TRC: one 8-bit level. LUT transforms are interpolated from a
         49^3 / 21^4 grid; the synthetic lut_* test profiles have square-root
         segments that no grid follows exactly. *)
      if not IsLut then Lim := 1
      else if Synthetic then Lim := 8
      else Lim := 4;
    end
    else
    begin
      SetLength(W, N * 3);
      for I := 0 to N - 1 do
        if Kind = 'gray16' then
        begin
          D := Inp[I * 2] or (Inp[I * 2 + 1] shl 8);
          W[I * 3] := D; W[I * 3 + 1] := D; W[I * 3 + 2] := D;
        end
        else
          for C := 0 to 2 do W[I * 3 + C] := Inp[I * 6 + C * 2] or (Inp[I * 6 + C * 2 + 1] shl 8);
      X.TransformRGB16(@W[0], @W[0], N, 3);
      Ch := 3;
      for I := 0 to N * 3 - 1 do
      begin
        RefV := Ref[I * 2] or (Ref[I * 2 + 1] shl 8);
        OptV := Opt[I * 2] or (Opt[I * 2 + 1] shl 8);
        D := Abs(W[I] - RefV);
        DO_ := Abs(W[I] - OptV);
        Sum := Sum + D; SumO := SumO + DO_;
        if D > MaxD then MaxD := D;
        if DO_ > MaxO then MaxO := DO_;
      end;
      if not IsLut then Lim := 160
      else if Synthetic then Lim := 2048
      else Lim := 257;
    end;
    Stats.Add(Is16, IsLut, MaxD, Sum / (N * Ch), MaxO, SumO / (N * Ch));
    Check(MaxD <= Lim, Format('lcms %s #%s %s -> %s intent %d bpc %d: exact max %d mean %.4f; ' +
      'lcms-optimised max %d mean %.4f (limit %d)',
      [Kind, Id, ExtractFileName(SrcF), ExtractFileName(DstF), Intent, Ord(BPC), MaxD, Sum / (N * Ch),
       MaxO, SumO / (N * Ch), Lim]));
  finally
    X.Free;
  end;
end;

procedure CompareWithLcms(const Dir: string);
var
  L: TStringList;
  I: Integer;
  St: TCmpStats;
begin
  if not FileExists(Dir + 'cases.txt') then
  begin
    WriteLn('no LittleCMS reference data in ', Dir, ' (run tests/TestIcc_ref.py)');
    Exit;
  end;
  L := TStringList.Create;
  St := TCmpStats.Create;
  try
    L.LoadFromFile(Dir + 'cases.txt');
    for I := 0 to L.Count - 1 do
      if Trim(L[I]) <> '' then CompareCase(L[I], Dir, St);
    St.Report;
  finally
    St.Free;
    L.Free;
  end;
end;

{$I TestIccFormats.inc}

var
  Dir: string;
begin
  Passed := 0;
  Failed := 0;
  if (ParamCount >= 2) and (ParamStr(1) = '--dump') then
  begin
    Dump(ParamStr(2));
    Halt(0);
  end;
  try
    TestBuiltins;
    TestKnownValues;
    TestCicp;
    TestFormats;
    TestSpeed;
    if ParamCount >= 1 then
    begin
      Dir := IncludeTrailingPathDelimiter(ParamStr(1));
      CompareWithLcms(Dir);
    end;
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('FAIL exception: ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestIcc: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
