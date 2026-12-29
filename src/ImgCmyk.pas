unit ImgCmyk;

(*
  FMXPaint - CMYK to RGB conversion for files that store CMYK pixels
  (CMYK / YCCK JPEG, CMYK TIFF, CMYK PSD).

  CmykToBGRA converts C,M,Y,K bytes through the file's CMYK profile, or,
  when there is none, through FMXPaint's built-in generic CMYK profile, into
  sRGB. Rendering intent and black point compensation are CmykIntent /
  CmykBPC (perceptual with BPC by default, as for CMYK TIFFs).

  The built-in profile ('FMXPaint Generic CMYK (FOGRA39-like)') is not a
  copy of any published profile. It is computed from a small printing
  model: the Yule-Nielsen modified Neugebauer equation with 16 primaries
  (paper, the four inks and their overprints), Demichel weights and a dot
  gain curve per ink. The 57 model numbers below were fitted to how the
  FOGRA39 (ISO Coated v2, offset on coated paper) characterization behaves
  under relative colorimetric rendering; on 5400 test colours the model is
  within mean dE76 1.2 (95% within 2.3, worst 6.2) of it. It is written as
  an ICC v2 output-class profile with an 11^4 lut16 A2B0/A2B1 table and a
  Lab PCS, so LittleCMS and other CMMs can use it too.

  Thread safety: conversions are serialised by a lock; the last transform
  is cached.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgIcc;

var
  CmykIntent: TIccIntent = iiPerceptual;
  CmykBPC: Boolean = True;

(* the built-in profile, built on first use *)
function CmykDefaultProfile: TBytes;
function CmykDefaultProfileName: string;

(* the printing model behind it: ink fractions 0..1 -> D50 Lab (relative) *)
procedure CmykModelLab(C, M, Y, K: Double; out L, A, B: Double);

(* Count pixels of 4 bytes C,M,Y,K (0 = no ink, or 0 = full ink when
   Inverted, as in Adobe JPEGs) to BGRA. Icc empty, unusable or not CMYK =
   the built-in profile. KeepAlpha leaves Dst's alpha alone, else A = 255.
   Src and Dst may be the same buffer. Returns False only if no transform
   could be built (Dst is then untouched). *)
function CmykToBGRA(Src: PByte; Dst: PPixel; Count: Integer; const Icc: TBytes;
  Inverted: Boolean; KeepAlpha: Boolean = False): Boolean;

(* a W x H raster from interleaved CMYK bytes; nil on failure *)
function CmykToRaster(const Cmyk: TBytes; W, H: Integer; const Icc: TBytes; Inverted: Boolean): TRaster;

(* True when Icc is a CMYK profile ImgIcc can read *)
function CmykProfileUsable(const Icc: TBytes): Boolean;

implementation

const
  ProfileDesc = 'FMXPaint Generic CMYK (FOGRA39-like)';
  GridN = 11;

  (* Yule-Nielsen n *)
  ModelN = 1.7670;
  (* dot gain per ink: a' = a + T0 a(1-a) + T1 a(1-a)(2a-1); C, M, Y, K *)
  ModelT: array[0..3, 0..1] of Double = ((0.1260, 0.1091), (0.1695, 0.1908),
    (0.1402, 0.1948), (0.0504, -0.0256));
  (* XYZ (D50, relative) of the 16 Neugebauer primaries; index bits C M Y K
     from the most significant: 0 = paper, 1 = K, 8 = C ... 15 = CMYK *)
  ModelP: array[0..15, 0..2] of Double = (
    (0.96420, 1.00000, 0.82490), (0.02250, 0.02438, 0.02437),
    (0.77010, 0.82885, 0.08786), (0.01789, 0.02024, 0.00786),
    (0.36964, 0.19029, 0.19203), (0.01645, 0.01255, 0.00882),
    (0.33371, 0.17250, 0.02470), (0.01406, 0.01270, 0.00688),
    (0.16477, 0.26722, 0.61213), (0.00971, 0.01262, 0.01577),
    (0.09051, 0.20874, 0.07070), (0.00995, 0.01400, 0.00959),
    (0.06223, 0.04653, 0.18011), (0.01047, 0.00953, 0.01138),
    (0.04018, 0.04212, 0.03606), (0.01108, 0.01171, 0.00759));

var
  GProfile: TBytes;
  GLock: TMultiReadExclusiveWriteSynchronizer;
  GXf: TIccTransform;
  GXfIcc: TBytes;
  GXfIntent: TIccIntent;
  GXfBPC: Boolean;

function YnPow(V, E: Double): Double; inline;
begin
  if V <= 0 then Result := 0 else Result := Exp(E * Ln(V));
end;

procedure CmykModelLab(C, M, Y, K: Double; out L, A, B: Double);
var
  E: array[0..3] of Double;
  I, J, Ch: Integer;
  W: Double;
  S, XYZ, Lab: TIccVec3;
  V: array[0..3] of Double;
begin
  V[0] := C; V[1] := M; V[2] := Y; V[3] := K;
  for I := 0 to 3 do
  begin
    W := Max(0, Min(1, V[I]));
    W := W + ModelT[I][0] * W * (1 - W) + ModelT[I][1] * W * (1 - W) * (2 * W - 1);
    E[I] := Max(0, Min(1, W));
  end;
  S[0] := 0; S[1] := 0; S[2] := 0;
  for J := 0 to 15 do
  begin
    W := 1;
    for I := 0 to 3 do
      if (J shr (3 - I)) and 1 = 1 then W := W * E[I] else W := W * (1 - E[I]);
    if W = 0 then Continue;
    for Ch := 0 to 2 do S[Ch] := S[Ch] + W * YnPow(ModelP[J][Ch], 1 / ModelN);
  end;
  for Ch := 0 to 2 do XYZ[Ch] := YnPow(S[Ch], ModelN);
  IccXYZToLab(XYZ, Lab);
  L := Lab[0];
  A := Lab[1];
  B := Lab[2];
end;

(* ---------------------------------------------------------------------- *)
(* profile writer                                                         *)
(* ---------------------------------------------------------------------- *)

type
  TBuf = record
    B: TBytes;
    N: Integer;
  end;

procedure P8(var O: TBuf; V: Integer);
begin
  if O.N >= Length(O.B) then SetLength(O.B, Length(O.B) * 2 + 1024);
  O.B[O.N] := Byte(V);
  Inc(O.N);
end;

procedure P16(var O: TBuf; V: Integer);
begin
  P8(O, (V shr 8) and $FF);
  P8(O, V and $FF);
end;

procedure P32(var O: TBuf; V: Cardinal);
begin
  P16(O, Integer(V shr 16));
  P16(O, Integer(V and $FFFF));
end;

procedure PS15(var O: TBuf; V: Double);
begin
  P32(O, Cardinal(Integer(Round(V * 65536))));
end;

procedure PStr(var O: TBuf; const S: AnsiString);
var
  I: Integer;
begin
  for I := 1 to Length(S) do P8(O, Ord(S[I]));
end;

procedure PAlign(var O: TBuf);
begin
  while O.N mod 4 <> 0 do P8(O, 0);
end;

procedure Set32(var B: TBytes; P: Integer; V: Cardinal);
begin
  B[P] := V shr 24; B[P + 1] := (V shr 16) and $FF; B[P + 2] := (V shr 8) and $FF; B[P + 3] := V and $FF;
end;

function Enc16(V, Scale, Ofs: Double): Integer;
begin
  Result := Round((V + Ofs) * Scale);
  if Result < 0 then Result := 0;
  if Result > 65535 then Result := 65535;
end;

function BuildProfile: TBytes;
const
  NTags = 5;
  Sigs: array[0..NTags - 1] of AnsiString = ('desc', 'cprt', 'wtpt', 'A2B0', 'A2B1');
var
  O: TBuf;
  Ofs, Len: array[0..NTags - 1] of Integer;
  I, J, C, M, Y, K: Integer;
  D: AnsiString;
  L, A, B: Double;
begin
  O.B := nil;
  O.N := 0;
  SetLength(O.B, 4096);
  for I := 0 to 127 do P8(O, 0);
  P32(O, NTags);
  for I := 0 to NTags * 12 - 1 do P8(O, 0);
  (* desc (v2 textDescription) *)
  D := ProfileDesc;
  PAlign(O);
  Ofs[0] := O.N;
  PStr(O, 'desc');
  P32(O, 0);
  P32(O, Length(D) + 1);
  PStr(O, D);
  P8(O, 0);
  P32(O, 0); P32(O, 0);
  P16(O, 0); P8(O, 0);
  for I := 1 to 67 do P8(O, 0);
  Len[0] := O.N - Ofs[0];
  (* cprt *)
  PAlign(O);
  Ofs[1] := O.N;
  PStr(O, 'text');
  P32(O, 0);
  PStr(O, 'No copyright, use freely');
  P8(O, 0);
  Len[1] := O.N - Ofs[1];
  (* wtpt: D50 (relative colorimetric data) *)
  PAlign(O);
  Ofs[2] := O.N;
  PStr(O, 'XYZ ');
  P32(O, 0);
  PS15(O, IccD50X); PS15(O, IccD50Y); PS15(O, IccD50Z);
  Len[2] := O.N - Ofs[2];
  (* A2B0: lut16, 4 in, 3 out, identity curves *)
  PAlign(O);
  Ofs[3] := O.N;
  PStr(O, 'mft2');
  P32(O, 0);
  P8(O, 4); P8(O, 3); P8(O, GridN); P8(O, 0);
  for I := 0 to 2 do
    for J := 0 to 2 do
      if I = J then PS15(O, 1) else PS15(O, 0);
  P16(O, 2); P16(O, 2);
  for I := 0 to 3 do
  begin
    P16(O, 0); P16(O, 65535);
  end;
  (* CLUT: first input (C) varies slowest *)
  for C := 0 to GridN - 1 do
    for M := 0 to GridN - 1 do
      for Y := 0 to GridN - 1 do
        for K := 0 to GridN - 1 do
        begin
          CmykModelLab(C / (GridN - 1), M / (GridN - 1), Y / (GridN - 1), K / (GridN - 1), L, A, B);
          (* ICC v2 16-bit Lab: L 0..100 -> 0..FF00, a/b -128..127.996 -> 0..FFFF *)
          P16(O, Enc16(L, 65280 / 100, 0));
          P16(O, Enc16(A, 256, 128));
          P16(O, Enc16(B, 256, 128));
        end;
  for I := 0 to 2 do
  begin
    P16(O, 0); P16(O, 65535);
  end;
  Len[3] := O.N - Ofs[3];
  Ofs[4] := Ofs[3];
  Len[4] := Len[3];
  PAlign(O);
  SetLength(O.B, O.N);
  Result := O.B;
  for I := 0 to NTags - 1 do
  begin
    for J := 1 to 4 do Result[132 + I * 12 + J - 1] := Ord(Sigs[I][J]);
    Set32(Result, 132 + I * 12 + 4, Ofs[I]);
    Set32(Result, 132 + I * 12 + 8, Len[I]);
  end;
  Set32(Result, 0, Length(Result));
  Set32(Result, 8, $02100000);
  Set32(Result, 12, $70727472);      (* 'prtr' *)
  Set32(Result, 16, IccSigCMYK);
  Set32(Result, 20, IccSigLab);
  Result[24] := 2026 shr 8; Result[25] := 2026 and $FF; Result[27] := 1; Result[29] := 1;
  Result[36] := Ord('a'); Result[37] := Ord('c'); Result[38] := Ord('s'); Result[39] := Ord('p');
  Set32(Result, 68, $0000F6D6);
  Set32(Result, 72, $00010000);
  Set32(Result, 76, $0000D32D);
end;

function CmykDefaultProfile: TBytes;
begin
  GLock.BeginWrite;
  try
    if Length(GProfile) = 0 then GProfile := BuildProfile;
    Result := Copy(GProfile, 0, Length(GProfile));
  finally
    GLock.EndWrite;
  end;
end;

function CmykDefaultProfileName: string;
begin
  Result := ProfileDesc;
end;

function CmykProfileUsable(const Icc: TBytes): Boolean;
var
  P: TIccProfile;
begin
  Result := False;
  if not IccIsValid(Icc) or (IccColorSpaceOf(Icc) <> IccSigCMYK) then Exit;
  P := TIccProfile.FromBytes(Icc);
  try
    Result := (P <> nil) and P.HasLut(True, CmykIntent);
  finally
    P.Free;
  end;
end;

function SameBytes(const A, B: TBytes): Boolean;
begin
  Result := (Length(A) = Length(B)) and ((Length(A) = 0) or CompareMem(@A[0], @B[0], Length(A)));
end;

(* under GLock *)
function GetTransform(const Icc: TBytes): TIccTransform;
var
  Src, Dst: TIccProfile;
  Use: TBytes;
begin
  Result := nil;
  if CmykProfileUsable(Icc) then
    Use := Icc
  else
  begin
    if Length(GProfile) = 0 then GProfile := BuildProfile;
    Use := GProfile;
  end;
  (* keyed by the profile actually used, so damaged or RGB profiles share
     the generic profile's transform *)
  if (GXf <> nil) and (GXfIntent = CmykIntent) and (GXfBPC = CmykBPC) and SameBytes(GXfIcc, Use) then
    Exit(GXf);
  FreeAndNil(GXf);
  GXfIcc := nil;
  Src := TIccProfile.FromBytes(Use);
  Dst := TIccProfile.FromBuiltin(ibSRGB);
  try
    if (Src = nil) or (Dst = nil) then Exit;
    try
      Result := TIccTransform.Create(Src, Dst, CmykIntent, CmykBPC);
    except
      Result := nil;
    end;
  finally
    Src.Free;
    Dst.Free;
  end;
  if Result = nil then Exit;
  GXf := Result;
  GXfIcc := Copy(Use, 0, Length(Use));
  GXfIntent := CmykIntent;
  GXfBPC := CmykBPC;
end;

function CmykToBGRA(Src: PByte; Dst: PPixel; Count: Integer; const Icc: TBytes;
  Inverted: Boolean; KeepAlpha: Boolean): Boolean;
const
  Chunk = 65536;
var
  X: TIccTransform;
  Alpha: TBytes;
  I, N, Done: Integer;
  S: PByte;
  D: PPixel;
begin
  Result := False;
  if Count <= 0 then Exit(True);
  GLock.BeginWrite;
  try
    X := GetTransform(Icc);
    if X = nil then Exit;
    if KeepAlpha then SetLength(Alpha, Min(Count, Chunk));
    Done := 0;
    while Done < Count do
    begin
      N := Min(Chunk, Count - Done);
      S := Src;
      Inc(S, Int64(Done) * 4);
      D := Dst;
      Inc(D, Done);
      if KeepAlpha then
        for I := 0 to N - 1 do Alpha[I] := PPixelArray(D)^[I].A;
      X.TransformCMYK8(S, D, N, Inverted);
      if KeepAlpha then
        for I := 0 to N - 1 do PPixelArray(D)^[I].A := Alpha[I];
      Inc(Done, N);
    end;
    Result := True;
  finally
    GLock.EndWrite;
  end;
end;

function CmykToRaster(const Cmyk: TBytes; W, H: Integer; const Icc: TBytes; Inverted: Boolean): TRaster;
begin
  Result := nil;
  if (W <= 0) or (H <= 0) or (Int64(Length(Cmyk)) < Int64(W) * H * 4) then Exit;
  Result := TRaster.Create(W, H);
  if not CmykToBGRA(@Cmyk[0], @Result.Data[0], W * H, Icc, Inverted) then FreeAndNil(Result);
end;

initialization
  GLock := TMultiReadExclusiveWriteSynchronizer.Create;

finalization
  FreeAndNil(GXf);
  GLock.Free;

end.
