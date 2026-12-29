unit Img8bfHi;

(*
  FMXPaint - filter plug-ins (.8bf) on 16-bit images: the engine side of
  the host in app/FP8bf.pas, kept here so that it can be tested.

  - PiPL: the 'mode' property (supported image modes, one flag per mode,
    the first mode in the high bit of the first byte, as the plug-in SDK's
    resource template packs them) and the 'enbl' property (an enable
    expression such as "in (PSHOP_ImageMode, RGBMode, RGB48Mode)").
    A plug-in gets 16-bit data only when one of them names RGB48.
  - 16-bit plane buffers as Photoshop hands them to plug-ins: one Word per
    sample on the 0..32768 scale, planes interleaved (R, G, B, then
    transparency).
  - Output tiles written back into a 16-bit raster: a sample the plug-in
    left as it was keeps the exact 16-bit value it came from (32768 steps
    cannot hold all 65536 values), others are scaled back.
  - The result blended into the object through the selection at 16 bits,
    and the 8-bit proxy regenerated.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgHiBit;

const
  Ps4cModes = $6D6F6465;    (* 'mode' *)
  Ps4cEnable = $656E626C;   (* 'enbl' *)
  PsModeRGB = 3;
  PsModeRGB48 = 11;         (* plugInModeRGB48 *)
  PsMax16 = 32768;          (* white in 16-bit plug-in data *)

type
  TWordBuf = array of Word;
  TMaskBytes = array of Byte;

(* the 'mode' property data says the plug-in supports image mode Mode *)
function PiplModeSupports(D: PByte; Len, Mode: Integer): Boolean;
(* the 'enbl' expression names 16-bit RGB *)
function PiplEnableSupportsRGB48(const Expr: string): Boolean;

(* 0..65535 -> 0..32768, and back *)
function Ps16FromHi(V: Word): Word;
function Ps16ToHi(V: Word): Word;

(* planes Lo..Hi (0 red, 1 green, 2 blue, 3 transparency) of the rectangle
   L, T, R, B of Src, interleaved, on the 0..32768 scale; outside Src the
   edge is repeated (Replicate) or PadValue (0..255 scale, scaled) is used *)
procedure PsFill16(Src: TRaster16; L, T, R, B, Lo, Hi: Integer; Replicate: Boolean;
  PadValue: Integer; var Buf: TWordBuf);
(* writes an output tile (RowWords words per row) back into Dst; a sample
   equal to the one Orig gave keeps Orig's 16-bit value *)
procedure PsFlush16(Dst, Orig: TRaster16; L, T, R, B, Lo, Hi: Integer; const Buf: TWordBuf;
  RowWords: Integer);
(* the object's 16-bit pixels := Src blended to Dst by Mask (W * H bytes,
   used when UseMask), then the proxy rounded from them *)
procedure PsCommit16(Obj: TImgObject; Src, Dst: TRaster16; const Mask: TMaskBytes; UseMask: Boolean);

implementation

function PiplModeSupports(D: PByte; Len, Mode: Integer): Boolean;
var
  ByteIx: Integer;
  B: Byte;
begin
  Result := False;
  if (D = nil) or (Mode < 0) then Exit;
  ByteIx := Mode div 8;
  if ByteIx >= Len then Exit;
  B := PByte(NativeInt(D) + ByteIx)^;
  Result := (B and ($80 shr (Mode mod 8))) <> 0;
end;

function PiplEnableSupportsRGB48(const Expr: string): Boolean;
var
  U: string;
begin
  U := UpperCase(Expr);
  Result := (Pos('RGB48MODE', U) > 0) or
    ((Pos('PSHOP_IMAGEDEPTH', U) > 0) and (Pos('16', U) > 0) and (Pos('RGBMODE', U) > 0));
end;

function Ps16FromHi(V: Word): Word;
begin
  Result := (Cardinal(V) * PsMax16 + 32767) div 65535;
end;

function Ps16ToHi(V: Word): Word;
begin
  if V >= PsMax16 then Result := 65535
  else Result := (Cardinal(V) * 65535 + PsMax16 div 2) div PsMax16;
end;

(* plane index -> sample of a TPixel16 *)
function PlaneSample(const P: TPixel16; Plane: Integer): Word;
begin
  case Plane of
    0: Result := P.R;
    1: Result := P.G;
    2: Result := P.B;
  else
    Result := P.A;
  end;
end;

procedure SetPlaneSample(var P: TPixel16; Plane: Integer; V: Word);
begin
  case Plane of
    0: P.R := V;
    1: P.G := V;
    2: P.B := V;
  else
    P.A := V;
  end;
end;

procedure PsFill16(Src: TRaster16; L, T, R, B, Lo, Hi: Integer; Replicate: Boolean;
  PadValue: Integer; var Buf: TWordBuf);
var
  RW, RH, N, X, Y, SX, SY, P, I: Integer;
  Inside: Boolean;
  Px: PPixel16;
  Pad: Word;
begin
  RW := Max(0, R - L);
  RH := Max(0, B - T);
  N := Max(0, Hi - Lo + 1);
  SetLength(Buf, RW * RH * N);
  if (PadValue >= 0) and (PadValue <= 255) then Pad := (PadValue * PsMax16 + 127) div 255
  else Pad := 0;
  I := 0;
  for Y := 0 to RH - 1 do
    for X := 0 to RW - 1 do
    begin
      SX := L + X;
      SY := T + Y;
      Inside := (SX >= 0) and (SY >= 0) and (SX < Src.Width) and (SY < Src.Height);
      if not Inside and Replicate and (Src.Width > 0) and (Src.Height > 0) then
      begin
        SX := EnsureRange(SX, 0, Src.Width - 1);
        SY := EnsureRange(SY, 0, Src.Height - 1);
        Inside := True;
      end;
      if Inside then
      begin
        Px := Src.PixelPtr(SX, SY);
        for P := Lo to Hi do
        begin
          Buf[I] := Ps16FromHi(PlaneSample(Px^, P));
          Inc(I);
        end;
      end
      else
        for P := Lo to Hi do
        begin
          Buf[I] := Pad;
          Inc(I);
        end;
    end;
end;

procedure PsFlush16(Dst, Orig: TRaster16; L, T, R, B, Lo, Hi: Integer; const Buf: TWordBuf;
  RowWords: Integer);
var
  RW, RH, N, X, Y, SX, SY, P, K: Integer;
  D: PPixel16;
  O: TPixel16;
  V: Word;
begin
  if Length(Buf) = 0 then Exit;
  RW := R - L;
  RH := B - T;
  N := Hi - Lo + 1;
  for Y := 0 to RH - 1 do
  begin
    SY := T + Y;
    if (SY < 0) or (SY >= Dst.Height) then Continue;
    for X := 0 to RW - 1 do
    begin
      SX := L + X;
      if (SX < 0) or (SX >= Dst.Width) then Continue;
      D := Dst.PixelPtr(SX, SY);
      O := Orig.PixelPtr(SX, SY)^;
      K := Y * RowWords + X * N;
      if K + N > Length(Buf) then Exit;
      for P := Lo to Hi do
      begin
        V := Buf[K];
        Inc(K);
        if V = Ps16FromHi(PlaneSample(O, P)) then SetPlaneSample(D^, P, PlaneSample(O, P))
        else SetPlaneSample(D^, P, Ps16ToHi(V));
      end;
    end;
  end;
end;

function MixMask16(A, B: Word; M: Integer): Word;
begin
  Result := (Cardinal(A) * Cardinal(255 - M) + Cardinal(B) * Cardinal(M) + 127) div 255;
end;

procedure PsCommit16(Obj: TImgObject; Src, Dst: TRaster16; const Mask: TMaskBytes; UseMask: Boolean);
var
  Hi: TRaster16;
  X, Y, W, H, M: Integer;
  S, D, T: PPixel16;
begin
  Hi := ObjHi(Obj);
  if (Hi = nil) or (Hi.Width <> Src.Width) or (Hi.Height <> Src.Height) then Exit;
  W := Src.Width;
  H := Src.Height;
  for Y := 0 to H - 1 do
  begin
    S := Src.PixelPtr(0, Y);
    D := Dst.PixelPtr(0, Y);
    T := Hi.PixelPtr(0, Y);
    for X := 0 to W - 1 do
    begin
      if UseMask then M := Mask[Y * W + X] else M := 255;
      if M = 255 then T^ := D^
      else if M = 0 then T^ := S^
      else
      begin
        T^.R := MixMask16(S^.R, D^.R, M);
        T^.G := MixMask16(S^.G, D^.G, M);
        T^.B := MixMask16(S^.B, D^.B, M);
        T^.A := MixMask16(S^.A, D^.A, M);
      end;
      Inc(S);
      Inc(D);
      Inc(T);
    end;
  end;
  HiUpdateProxy(Obj);
end;

end.
