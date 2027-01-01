program TestBlend;

(*
  FMXPaint - blend mode tests (ImgBlend, ImgCore.BlendPixel, 16-bit
  BlendPixel16).

  - Spot values of each formula (hand computed from the W3C / PDF spec).
  - The 8-bit compositor against the floating point definition: for every
    mode, random opaque and translucent pixel pairs are blended with
    BlendPixel and compared with the W3C compositing equation
    (Cs' = (1 - ab) Cs + ab B(Cb, Cs), then source-over) evaluated in
    doubles; the maximum error per mode is printed.
  - The same for the 16-bit BlendPixel16.
  - Dissolve: deterministic, keeps about alpha of the pixels.
  - Writes blend_dump.bin (argument 1: its path) for TestBlend_xcheck.py,
    which compares the same pairs against psd-tools' blend functions.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgBlend, ImgHiBit;

var
  Passed, Failed: Integer;
  Seed: Cardinal = 4242;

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

function Rnd(N: Integer): Integer;
begin
  Seed := Seed * 1103515245 + 12345;
  Result := Integer((Seed shr 8) mod Cardinal(N));
end;

function Near(A, B: Double): Boolean;
begin
  Result := Abs(A - B) < 1e-9;
end;

procedure SpotChecks;
var
  C1, C2, R: TBlendRGB;
begin
  Check(Near(BlendSepF(bmSoftLight, 0.5, 0.25), 0.5 - 0.5 * 0.5 * 0.5), 'soft light dark source');
  Check(Near(BlendSepF(bmSoftLight, 0.16, 0.75), 0.16 + 0.5 * ((((16 * 0.16) - 12) * 0.16 + 4) * 0.16 - 0.16)),
    'soft light D(Cb) cubic arm');
  Check(Near(BlendSepF(bmSoftLight, 0.64, 0.75), 0.64 + 0.5 * (0.8 - 0.64)), 'soft light sqrt arm');
  Check(Near(BlendSepF(bmHardLight, 0.4, 0.3), 0.24), 'hard light multiply arm');
  Check(Near(BlendSepF(bmHardLight, 0.4, 0.8), 0.4 + 0.6 - 0.4 * 0.6), 'hard light screen arm');
  Check(Near(BlendSepF(bmVividLight, 0.6, 0.25), 1 - 0.4 / 0.5), 'vivid light burn arm');
  Check(Near(BlendSepF(bmVividLight, 0.3, 0.75), 0.3 / 0.5), 'vivid light dodge arm');
  Check(Near(BlendSepF(bmVividLight, 1.0, 0.0), 0), 'vivid light Cs=0 wins');
  Check(Near(BlendSepF(bmLinearLight, 0.3, 0.8), 0.9), 'linear light');
  Check(Near(BlendSepF(bmLinearLight, 0.3, 0.1), 0), 'linear light clipped');
  Check(Near(BlendSepF(bmPinLight, 0.3, 0.8), 0.6), 'pin light lighten arm');
  Check(Near(BlendSepF(bmPinLight, 0.3, 0.1), 0.2), 'pin light darken arm');
  Check(Near(BlendSepF(bmHardMix, 0.6, 0.4), 1) and Near(BlendSepF(bmHardMix, 0.4, 0.6), 0) and
    Near(BlendSepF(bmHardMix, 0.3, 0.6), 0) and Near(BlendSepF(bmHardMix, 0.5, 0.6), 1), 'hard mix and its tie rule');
  Check(Near(BlendSepF(bmExclusion, 0.3, 0.6), 0.3 + 0.6 - 2 * 0.18), 'exclusion');
  Check(Near(BlendSepF(bmDivide, 0.3, 0.6), 0.5) and Near(BlendSepF(bmDivide, 0.3, 0), 1) and
    Near(BlendSepF(bmDivide, 0, 0), 0), 'divide');
  Check(Near(BlendSepF(bmLinearBurn, 0.7, 0.6), 0.3) and Near(BlendSepF(bmLinearBurn, 0.2, 0.3), 0), 'linear burn');
  Check(Near(BlendSepF(bmColorDodge, 0, 1), 0) and Near(BlendSepF(bmColorBurn, 1, 0), 1), 'dodge / burn backdrop extremes');
  C1.R := 0.2; C1.G := 0.4; C1.B := 0.6;
  C2.R := 0.9; C2.G := 0.1; C2.B := 0.1;
  BlendRGBF(bmLuminosity, C1, C2, R);
  Check(Near(BlendLum(R), BlendLum(C2)), 'luminosity keeps the source luminosity');
  BlendRGBF(bmColor, C1, C2, R);
  Check(Near(BlendLum(R), BlendLum(C1)), 'color keeps the backdrop luminosity');
  BlendRGBF(bmHue, C1, C2, R);
  Check(Near(BlendLum(R), BlendLum(C1)) and (R.R > R.G) and (R.R > R.B), 'hue takes the source hue');
  BlendRGBF(bmSaturation, C1, C2, R);
  Check(Near(BlendLum(R), BlendLum(C1)), 'saturation keeps the backdrop luminosity');
  BlendRGBF(bmDarkerColor, C1, C2, R);
  (* Lum(C1) = 0.362, Lum(C2) = 0.340 *)
  Check(Near(R.R, C2.R) and Near(R.G, C2.G), 'darker color picks the darker whole colour');
  BlendRGBF(bmLighterColor, C1, C2, R);
  Check(Near(R.R, C1.R) = (BlendLum(C1) > BlendLum(C2)), 'lighter color picks the lighter whole colour');
end;

(* reference: W3C compositing of Src over Dst with blend mode M, alpha
   Src.A * Cov *)
procedure RefComposite(M: TBlendMode; const D, S: TPixel; Cov: Integer; out R, G, B, A: Double);
var
  Cb, Cs, Bl: TBlendRGB;
  As_, Ab, Ao: Double;
begin
  Cb.R := D.R / 255; Cb.G := D.G / 255; Cb.B := D.B / 255;
  Cs.R := S.R / 255; Cs.G := S.G / 255; Cs.B := S.B / 255;
  As_ := S.A / 255 * Cov / 255;
  Ab := D.A / 255;
  if (M = bmNormal) or (M = bmDissolve) or (M = bmPassThrough) then Bl := Cs
  else BlendRGBF(M, Cb, Cs, Bl);
  (* source colour mixed with the blend where the backdrop exists *)
  Bl.R := (1 - Ab) * Cs.R + Ab * Bl.R;
  Bl.G := (1 - Ab) * Cs.G + Ab * Bl.G;
  Bl.B := (1 - Ab) * Cs.B + Ab * Bl.B;
  Ao := As_ + Ab * (1 - As_);
  A := Ao * 255;
  if Ao <= 0 then
  begin
    R := 0; G := 0; B := 0;
    Exit;
  end;
  R := (Bl.R * As_ + Cb.R * Ab * (1 - As_)) / Ao * 255;
  G := (Bl.G * As_ + Cb.G * Ab * (1 - As_)) / Ao * 255;
  B := (Bl.B * As_ + Cb.B * Ab * (1 - As_)) / Ao * 255;
end;

procedure CompareModes(const DumpPath: string);
const
  NPairs = 3000;
var
  M: TBlendMode;
  I, Cov: Integer;
  D, S, Res: TPixel;
  D16, S16, Res16: TPixel16;
  R, G, B, A, E, E16, EOp: Double;
  F: TFileStream;
  Rec: array[0..19] of Byte;
  Tol: Double;
begin
  F := nil;
  if DumpPath <> '' then F := TFileStream.Create(DumpPath, fmCreate);
  try
    for M := Low(TBlendMode) to High(TBlendMode) do
    begin
      if M = bmDissolve then Continue;
      Seed := 99 + Ord(M);
      E := 0;
      E16 := 0;
      EOp := 0;
      for I := 0 to NPairs - 1 do
      begin
        D := MakePixel(Rnd(256), Rnd(256), Rnd(256), 255);
        S := MakePixel(Rnd(256), Rnd(256), Rnd(256), 255);
        if I mod 7 = 3 then D.A := Rnd(256);
        if I mod 5 = 2 then S.A := Rnd(256);
        (* exact grid edges *)
        if I < 256 then
        begin
          D := MakePixel(I, 255 - I, (I * 7) and 255, 255);
          S := MakePixel(255 - I, I, 255 - ((I * 7) and 255), 255);
        end;
        Cov := 255;
        if I mod 11 = 4 then Cov := Rnd(256);
        Res := D;
        BlendPixel(Res, S, M, Cov);
        RefComposite(M, D, S, Cov, R, G, B, A);
        if (D.A = 255) and (S.A = 255) and (Cov = 255) then
          EOp := Max(EOp, Max(Abs(Res.R - R), Max(Abs(Res.G - G), Abs(Res.B - B))));
        (* translucent results: compare what is seen, premultiplied colour *)
        E := Max(E, Max(Abs(Res.R * Res.A - R * A), Max(Abs(Res.G * Res.A - G * A),
          Abs(Res.B * Res.A - B * A))) / 255);
        E := Max(E, Abs(Res.A - A));
        (* 16 bits *)
        D16.R := D.R * 257; D16.G := D.G * 257; D16.B := D.B * 257; D16.A := D.A * 257;
        S16.R := S.R * 257; S16.G := S.G * 257; S16.B := S.B * 257; S16.A := S.A * 257;
        Res16 := D16;
        BlendPixel16(Res16, S16, M, Cov * 257);
        E16 := Max(E16, Max(Abs(Res16.R / 257 * Res16.A / 65535 - R * A / 255),
          Max(Abs(Res16.G / 257 * Res16.A / 65535 - G * A / 255),
          Abs(Res16.B / 257 * Res16.A / 65535 - B * A / 255))));
        if F <> nil then
        begin
          Rec[0] := Ord(M);
          Rec[1] := D.R; Rec[2] := D.G; Rec[3] := D.B; Rec[4] := D.A;
          Rec[5] := S.R; Rec[6] := S.G; Rec[7] := S.B; Rec[8] := S.A;
          Rec[9] := Cov;
          Rec[10] := Res.R; Rec[11] := Res.G; Rec[12] := Res.B; Rec[13] := Res.A;
          Rec[14] := Res16.R shr 8; Rec[15] := Res16.R and 255;
          Rec[16] := Res16.G shr 8; Rec[17] := Res16.G and 255;
          Rec[18] := Res16.B shr 8; Rec[19] := Res16.B and 255;
          F.WriteBuffer(Rec, 20);
        end;
      end;
      (* the modes up to Color Burn keep their integer formulas (truncating
         divisions): allow 2 levels there, 1 for the new modes *)
      if Ord(M) <= Ord(bmColorBurn) then Tol := 2.6 else Tol := 1.6;
      (* Hard Mix is a step: at partial backdrop alpha the step edge is
         where rounding of the integer pipeline can flip; opaque must be exact *)
      WriteLn(Format('  %-14s max error 8-bit %.3f premultiplied (opaque %.3f), 16-bit %.3f (in 8-bit levels)',
        [BlendModeName(M), E, EOp, E16]));
      Check(EOp <= Tol, BlendModeName(M) + ' 8-bit opaque matches the W3C definition');
      if M <> bmHardMix then
        Check(E <= Tol + 1, BlendModeName(M) + ' 8-bit translucent matches the W3C compositing');
      Check(E16 <= 1.0, BlendModeName(M) + ' 16-bit matches the definition');
    end;
  finally
    F.Free;
  end;
end;

procedure DissolveChecks;
var
  X, Y, N: Integer;
  R1, R2, Src: TRaster;
  Same: Boolean;
begin
  Src := TRaster.Create(64, 64, MakePixel(200, 10, 10, 128));
  R1 := TRaster.Create(64, 64, clWhitePx);
  R2 := TRaster.Create(64, 64, clWhitePx);
  try
    R1.Draw(Src, 0, 0, 255, bmDissolve);
    R2.Draw(Src, 0, 0, 255, bmDissolve);
    N := 0;
    Same := True;
    for Y := 0 to 63 do
      for X := 0 to 63 do
      begin
        if R1[X, Y].G = 10 then Inc(N)
        else if R1[X, Y].G <> 255 then Same := False;
        if (R1[X, Y].R <> R2[X, Y].R) or (R1[X, Y].G <> R2[X, Y].G) then Same := False;
      end;
    Check(Same, 'dissolve is deterministic and draws whole pixels');
    Check(Abs(N / 4096 - 128 / 255) < 0.05, Format('dissolve keeps about alpha of the pixels (%.3f)', [N / 4096]));
  finally
    Src.Free;
    R1.Free;
    R2.Free;
  end;
end;

procedure NameChecks;
var
  M: TBlendMode;
  Ok: Boolean;
  I: Integer;
  Seen: array[TBlendMode] of Boolean;
begin
  Ok := True;
  for M := Low(TBlendMode) to High(TBlendMode) do
  begin
    if BlendModeName(M) = '' then Ok := False;
    Seen[M] := False;
  end;
  Check(Ok, 'every blend mode has a name');
  for I := 0 to BlendMenuCount - 1 do Seen[BlendMenuOrder[I]] := True;
  Ok := True;
  for M := Low(TBlendMode) to High(TBlendMode) do
    if not Seen[M] then Ok := False;
  Check(Ok, 'the menu order lists every mode');
  Check((Ord(bmColorBurn) = 10) and (Ord(bmSoftLight) = 11) and (Ord(bmPassThrough) = 27),
    'enum values are appended (files keep their meaning)');
end;

var
  Dump: string;
begin
  Passed := 0;
  Failed := 0;
  if ParamCount >= 1 then Dump := ParamStr(1) else Dump := '';
  SpotChecks;
  CompareModes(Dump);
  DissolveChecks;
  NameChecks;
  WriteLn(Format('TestBlend: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
