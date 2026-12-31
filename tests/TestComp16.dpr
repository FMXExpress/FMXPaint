program TestComp16;

(*
  FMXPaint - round 16 compositing (comp16).

  - Clipped knockouts: with "Blend clipped layers as group" on, a layer
    clipped to a base that knocks out (shallow or deep) reveals the
    clipping base, never what is below the clipping group, and does not
    widen the base's transparency (Photoshop's rule as the MIT-licensed
    Patchy project pins it with COM captures: docs/blend-modes-groups.md,
    "Knockout transparency"; its test
    compositor_knockout_clipped_member_reveals_base). Checked as an
    identity: the document equals the same document without the clipped
    layers the knockout covers and without the knockout - at the top level,
    in a Pass Through group and in an isolated group, 8 and 16 bits, in
    the RGB, Lab, CMYK and linear working spaces and on CMYK inks
    (ImgCmykComp, cmyk15's rule, so that RGB and CMYK agree). With the
    option off the knockout goes to the real backdrop (the Background at
    the top level), as before.
  - Vibrance (ImgVibrance, comp16): every setting goes through Patchy's
    fitted model, with refitted red terms for a boost. Checked on
    Photoshop 2026's own renders that Patchy (MIT) pins in its test
    vibrance_matches_photoshop_2026_calibration (12 colours, 10 settings:
    the table below is that data), and on the four colours under the
    Vibrance +25 layer of psd-tools' smart-complex-four-10.psd with
    Photoshop's merged image.
  Exit code 1 when a check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgLayers, ImgHiBit, ImgLayerFx, ImgBlendOpts, ImgLayersHi,
  ImgHiPar, ImgWorkSpace, ImgCmykPlane, ImgCmykComp, ImgAdjust, ImgAdjustMore;

var
  Passed, Failed: Integer;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then Inc(Passed)
  else
  begin
    Inc(Failed);
    WriteLn('FAIL ', Msg);
  end;
end;

const
  DW = 30;
  DH = 6;

function Flat(D: TImgDocument; const Name: string; L, W: Integer; const C: TPixel): TImgObject;
begin
  Result := TImgObject.Create(Name, W, DH);
  Result.Left := L;
  Result.Top := 0;
  Result.Raster.Clear(C);
  D.AddObject(Result);
end;

procedure SetOpts(O: TImgObject; Fill, Ko: Byte; Clips: Boolean = True);
var
  B: TBlendOptions;
begin
  B := GetBlendOptions(O);
  B.Fill := Fill;
  B.Knockout := Ko;
  B.BlendClips := Clips;
  SetBlendOptions(O, B);
end;

(* flat inks for O (Inks: True) so that ImgCmykComp draws the document *)
procedure InkOf(D: TImgDocument; O: TImgObject; C, M, Y, K: Integer);
var
  P: TCmykPlane;
  I, Mx: Integer;
  V: array[0..3] of Integer;
begin
  if D.IsHiBit then P := TCmykPlane.CreatePlane(O.Raster.Width, O.Raster.Height, 16)
  else P := TCmykPlane.CreatePlane(O.Raster.Width, O.Raster.Height, 8);
  Mx := P.MaxValue;
  V[0] := C;
  V[1] := M;
  V[2] := Y;
  V[3] := K;
  for I := 0 to O.Raster.Width * O.Raster.Height * 4 - 1 do
    P.Data[I] := Mx - (V[I mod 4] * Mx) div 100;
  SetObjCmykPlane(O, P);
end;

(* a cyan Background, an orange layer over it (what a knockout to the
   Background would skip), a magenta base over x 5..29 whose first column
   is half covered, and clipped to it a yellow layer (WithYellow) and a
   blue one at fill 50 % that knocks out (Ko) - or, for the reference, the
   blue one without knockout and no yellow. Where: 0 the top level, 1 a
   Pass Through group, 2 an isolated group *)
function MakeDoc(Where: Integer; Ko: Byte; WithYellow: Boolean; Clips: Boolean; Bits: Integer;
  Space: TWorkSpace; Inks: Boolean): TImgDocument;
var
  O, Base, Ye, Cut, Under: TImgObject;
  Y: Integer;
  Icc: TBytes;
begin
  Result := TImgDocument.Create(DW, DH, MakePixel(0, 200, 220));
  Result[0].Name := 'Background';
  Under := Flat(Result, 'Under', 0, DW, MakePixel(240, 140, 40));
  Base := Flat(Result, 'Base', 5, 25, MakePixel(220, 30, 200));
  for Y := 0 to DH - 1 do Base.Raster[0, Y] := MakePixel(220, 30, 200, 128);
  if not Clips then SetOpts(Base, 255, KnockNone, False);
  Ye := nil;
  if WithYellow then
  begin
    Ye := Flat(Result, 'Yellow', 0, DW, MakePixel(250, 240, 20));
    Ye.Clipped := True;
  end;
  Cut := Flat(Result, 'Cut', 0, DW, MakePixel(30, 40, 230));
  Cut.Clipped := True;
  SetOpts(Cut, 128, Ko);
  if Where > 0 then
  begin
    Result.ActiveIndex := Result.Count - 1;
    GroupRange(Result, 2, Result.Count - 1, 'G');
    O := Result[Result.Count - 1];
    if Where = 1 then O.BlendMode := bmPassThrough else O.BlendMode := bmNormal;
  end;
  Icc := nil;
  if Space <> wsRGB then SetDocWorkSpace(Result, Space, Icc);
  if Bits = 16 then HiSetDocumentDepth(Result, 16);
  if Inks then
  begin
    InkOf(Result, Result[0], 80, 0, 15, 0);
    InkOf(Result, Under, 0, 50, 90, 0);
    InkOf(Result, Base, 10, 90, 0, 0);
    if Ye <> nil then InkOf(Result, Ye, 0, 5, 95, 0);
    InkOf(Result, Cut, 90, 80, 0, 5);
  end;
  Result.Changed;
end;

function Render(D: TImgDocument): TRaster16;
var
  R: TRaster;
  I: Integer;
begin
  Result := TRaster16.Create(DW, DH);
  if D.BitDepth = 16 then HiComposite(D, Result)
  else
  begin
    R := TRaster.Create(0, 0);
    try
      D.Composite(R, False);
      for I := 0 to DW * DH - 1 do
      begin
        Result.Data[I].R := R.Data[I].R * 257;
        Result.Data[I].G := R.Data[I].G * 257;
        Result.Data[I].B := R.Data[I].B * 257;
        Result.Data[I].A := R.Data[I].A * 257;
      end;
    finally
      R.Free;
    end;
  end;
end;

(* the largest difference, in 8-bit levels *)
function MaxDiff(A, B: TRaster16): Double;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to DW * DH - 1 do
  begin
    Result := Max(Result, Abs(A.Data[I].R - B.Data[I].R) / 257);
    Result := Max(Result, Abs(A.Data[I].G - B.Data[I].G) / 257);
    Result := Max(Result, Abs(A.Data[I].B - B.Data[I].B) / 257);
    Result := Max(Result, Abs(A.Data[I].A - B.Data[I].A) / 257);
  end;
end;

function Px8(R: TRaster16; X: Integer): TPixel;
begin
  Result := MakePixel(Round(R.Data[X].R / 257), Round(R.Data[X].G / 257), Round(R.Data[X].B / 257),
    Round(R.Data[X].A / 257));
end;

procedure TestClipFloor;
var
  Where, B, SpI: Integer;
  Ko: Byte;
  Space: TWorkSpace;
  Inks: Boolean;
  D, E: TImgDocument;
  A, R: TRaster16;
  Tag: string;
  Dm: Double;
  Dx: Integer;
  Tol: Double;
begin
  for SpI := 0 to 4 do
    for B := 0 to 1 do
      for Where := 0 to 2 do
        for Ko := KnockShallow to KnockDeep do
        begin
          Inks := SpI = 4;
          case SpI of
            1: Space := wsLab;
            2: Space := wsCmyk;
            3: Space := wsLinear;
            4: Space := wsCmyk;
          else
            Space := wsRGB;
          end;
          if (Space = wsLinear) and (B = 0) then Continue;
          Tag := Format(' (%d bits, %s%s, where %d, knockout %d)', [8 + 8 * B, WorkSpaceNames[Space],
            Copy(' inks', 1, 5 * Ord(Inks)), Where, Ko]);
          D := MakeDoc(Where, Ko, True, True, 8 + 8 * B, Space, Inks);
          E := MakeDoc(Where, KnockNone, False, True, 8 + 8 * B, Space, Inks);
          A := nil;
          R := nil;
          try
            if Inks then
              Check(CmykCompositeSupported(D), 'drawn on the inks' + Tag + ': ' + CmykFallbackReason(D));
            A := Render(D);
            R := Render(E);
            Dm := MaxDiff(A, R);
            if (Dm > 2) and (GetEnvironmentVariable('C16DBG') <> '') then
              for Dx := 0 to DW - 1 do
                if (Px8(A, Dx).R <> Px8(R, Dx).R) or (Px8(A, Dx).G <> Px8(R, Dx).G) or (Px8(A, Dx).B <> Px8(R, Dx).B) then
                  WriteLn(Dx, ': ', Px8(A, Dx).R, ' ', Px8(A, Dx).G, ' ', Px8(A, Dx).B, ' / ', Px8(R, Dx).R, ' ', Px8(R, Dx).G, ' ', Px8(R, Dx).B);
            (* 8-bit Lab: the knockout path takes the layer's colour as 8-bit
               Lab codes first (ImgLayers.LabKnockout8), the plain path
               converts it on the fly: up to 3 levels apart on this blue *)
            if (Space = wsLab) and (B = 0) then Tol := 3 else Tol := 2;
            Check(Dm <= Tol, Format('the knockout reveals the base, its alpha not widened%s: off by %.2f',
              [Tag, Dm]));
          finally
            A.Free;
            R.Free;
            D.Free;
            E.Free;
          end;
        end;
end;

(* "Blend clipped layers as group" off: the knockout goes to the real
   backdrop (at the top level the Background), not to the base *)
procedure TestClipsOff;
var
  B: Integer;
  D: TImgDocument;
  A: TRaster16;
  P: TPixel;
  Want: array[0..2] of Integer;
  Tag: string;
begin
  for B := 0 to 1 do
  begin
    Tag := Format(' (%d bits)', [8 + 8 * B]);
    D := MakeDoc(0, KnockDeep, True, False, 8 + 8 * B, wsRGB, False);
    A := nil;
    try
      A := Render(D);
      P := Px8(A, 15);
      (* the blue at fill 128 over the cyan Background *)
      Want[0] := Round(0 + (30 - 0) * 128 / 255);
      Want[1] := Round(200 + (40 - 200) * 128 / 255);
      Want[2] := Round(220 + (230 - 220) * 128 / 255);
      Check((Abs(P.R - Want[0]) <= 2) and (Abs(P.G - Want[1]) <= 2) and (Abs(P.B - Want[2]) <= 2),
        Format('clips blended separately: the knockout shows the Background%s (%d %d %d)',
        [Tag, P.R, P.G, P.B]));
    finally
      A.Free;
      D.Free;
    end;
  end;
end;

(* one and four threads give the same composite *)
(* ---- Vibrance ---- *)
const
  VibIn: array[0..11, 0..2] of Byte = (
    (17, 68, 204), (136, 136, 136), (51, 170, 238), (204, 102, 34), (255, 0, 0), (238, 204, 170), (85, 85, 119), (136, 119, 119), (119, 136, 119), (221, 51, 102), (102, 170, 34), (34, 17, 17));
  VibSet: array[0..9, 0..1] of Integer = ((100, 0), (50, 0), (25, 0), (-50, 0), (-100, 0), (0, 100), (0, -50), (50, 50), (-40, 30), (70, -60));
  VibOut: array[0..9, 0..11, 0..2] of Byte = (
    ((3, 66, 204), (136, 136, 136), (19, 167, 238), (204, 98, 11), (255, 0, 0), (240, 198, 155), (55, 55, 124), (140, 115, 115), (100, 140, 100), (222, 21, 94), (99, 171, 10), (35, 15, 15)),
    ((11, 67, 204), (136, 136, 136), (39, 169, 238), (204, 100, 25), (255, 0, 0), (239, 203, 166), (76, 76, 121), (137, 118, 118), (114, 138, 114), (221, 40, 98), (101, 170, 25), (34, 16, 16)),
    ((14, 67, 204), (136, 136, 136), (45, 169, 238), (204, 101, 30), (255, 0, 0), (238, 203, 169), (81, 81, 120), (136, 119, 119), (117, 137, 117), (221, 46, 100), (101, 170, 30), (34, 17, 17)),
    ((82, 101, 204), (136, 136, 136), (110, 182, 237), (203, 123, 88), (255, 99, 99), (235, 215, 197), (91, 91, 109), (128, 120, 120), (120, 128, 120), (220, 104, 130), (114, 168, 76), (32, 25, 25)),
    ((111, 123, 203), (136, 136, 136), (142, 192, 237), (202, 139, 117), (255, 137, 137), (231, 222, 214), (90, 90, 97), (119, 117, 117), (117, 119, 117), (219, 133, 150), (124, 167, 99), (30, 28, 28)),
    ((0, 76, 255), (136, 136, 136), (0, 189, 255), (248, 0, 0), (255, 0, 0), (255, 193, 100), (85, 85, 144), (147, 114, 114), (105, 140, 105), (255, 0, 52), (0, 184, 0), (42, 9, 9)),
    ((43, 63, 154), (136, 136, 136), (113, 159, 200), (176, 124, 105), (210, 106, 106), (227, 209, 194), (85, 85, 104), (130, 122, 122), (125, 134, 125), (184, 102, 118), (131, 162, 115), (29, 20, 20)),
    ((0, 71, 242), (136, 136, 136), (0, 179, 255), (228, 69, 0), (255, 0, 0), (250, 197, 133), (76, 76, 138), (143, 115, 115), (104, 141, 104), (252, 0, 76), (49, 178, 0), (39, 12, 12)),
    ((68, 97, 225), (136, 136, 136), (71, 185, 255), (216, 108, 34), (255, 41, 41), (240, 211, 183), (91, 91, 116), (131, 119, 119), (118, 130, 118), (237, 73, 117), (94, 172, 0), (34, 23, 23)),
    ((44, 60, 141), (136, 136, 136), (116, 155, 190), (170, 126, 112), (199, 115, 115), (224, 208, 195), (70, 70, 95), (130, 122, 122), (124, 134, 124), (174, 104, 118), (136, 161, 123), (28, 20, 20)));
  (* smart-complex-four-10.psd: the colour under the Vibrance +25 layer
     (the round 15 compositor's, exact against Photoshop's other files)
     and Photoshop's merged image there *)
  SmIn: array[0..3, 0..2] of Byte = ((232, 137, 108), (134, 105, 108), (206, 89, 120), (216, 91, 120));
  SmOut: array[0..3, 0..2] of Byte = ((232, 134, 103), (135, 104, 108), (206, 84, 117), (216, 86, 117));

function Vib8(V, S: Integer; R, G, B: Byte): TPixel;
var
  T: TRaster;
  P: TAdjustParams;
  MK: TMoreKind;
begin
  P := AdjustDefaults(akVibrance);
  P.More.Vibrance := V;
  P.More.VibSaturation := S;
  T := TRaster.Create(1, 1);
  try
    T[0, 0] := MakePixel(R, G, B, 255);
    AdjustMoreKindOf(akVibrance, MK);
    MoreApply8(MK, P.More, T);
    Result := T[0, 0];
  finally
    T.Free;
  end;
end;

function Off3(const P: TPixel; R, G, B: Integer): Integer;
begin
  Result := Max(Abs(P.R - R), Max(Abs(P.G - G), Abs(P.B - B)));
end;

procedure TestVibrance;
var
  I, J, E, Exact, Tot, Worst, BoostWorst: Integer;
  Sum: Double;
  P: TPixel;
begin
  Exact := 0; Tot := 0; Worst := 0; BoostWorst := 0; Sum := 0;
  for J := 0 to High(VibSet) do
    for I := 0 to 11 do
    begin
      P := Vib8(VibSet[J, 0], VibSet[J, 1], VibIn[I, 0], VibIn[I, 1], VibIn[I, 2]);
      E := Abs(P.R - VibOut[J, I, 0]) + Abs(P.G - VibOut[J, I, 1]) + Abs(P.B - VibOut[J, I, 2]);
      Inc(Exact, Ord(P.R = VibOut[J, I, 0]) + Ord(P.G = VibOut[J, I, 1]) + Ord(P.B = VibOut[J, I, 2]));
      Inc(Tot, 3);
      Sum := Sum + E;
      E := Off3(P, VibOut[J, I, 0], VibOut[J, I, 1], VibOut[J, I, 2]);
      Worst := Max(Worst, E);
      if (VibSet[J, 0] > 0) and (VibSet[J, 1] = 0) then BoostWorst := Max(BoostWorst, E);
    end;
  WriteLn(Format('  Vibrance on Photoshop''s table: %d of %d channel values exact, mean %.3f, worst %d (boost alone: %d)',
    [Exact, Tot, Sum / Tot, Worst, BoostWorst]));
  (* comp12's HSB boost fit: 197 exact, mean 1.153; Patchy's model alone 221, mean 0.875 *)
  Check(Exact >= 224, Format('Vibrance: %d of %d channel values = Photoshop', [Exact, Tot]));
  Check(Sum / Tot < 0.78, Format('Vibrance: mean %.3f levels from Photoshop', [Sum / Tot]));
  Check(Worst <= 10, Format('Vibrance: worst %d levels from Photoshop', [Worst]));
  for I := 0 to 3 do
  begin
    P := Vib8(25, 0, SmIn[I, 0], SmIn[I, 1], SmIn[I, 2]);
    Check(Off3(P, SmOut[I, 0], SmOut[I, 1], SmOut[I, 2]) <= 1,
      Format('Vibrance +25 on %d,%d,%d: %d,%d,%d, Photoshop %d,%d,%d', [SmIn[I, 0], SmIn[I, 1], SmIn[I, 2],
      P.R, P.G, P.B, SmOut[I, 0], SmOut[I, 1], SmOut[I, 2]]));
  end;
  P := Vib8(100, 0, 128, 128, 128);
  Check(Off3(P, 128, 128, 128) = 0, 'Vibrance: grey stays');
end;

procedure TestThreads;
var
  B, Where: Integer;
  D: TImgDocument;
  A1, A4: TRaster16;
begin
  for B := 0 to 1 do
    for Where := 0 to 2 do
    begin
      D := MakeDoc(Where, KnockDeep, True, True, 8 + 8 * B, wsRGB, False);
      A1 := nil;
      A4 := nil;
      try
        HiParallelInstall(1);
        A1 := Render(D);
        HiParallelInstall(4);
        A4 := Render(D);
        HiParallelInstall(1);
        Check(MaxDiff(A1, A4) = 0, Format('one and four threads (%d bits, where %d)', [8 + 8 * B, Where]));
      finally
        A1.Free;
        A4.Free;
        D.Free;
      end;
    end;
end;

begin
  Passed := 0;
  Failed := 0;
  TestClipFloor;
  TestClipsOff;
  TestThreads;
  TestVibrance;
  WriteLn(Format('TestComp16: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
