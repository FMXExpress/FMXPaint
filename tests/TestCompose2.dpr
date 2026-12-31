program TestCompose2;

(*
  FMXPaint - engine tests for this round's compositing (compose2):
  - per-channel blending (Advanced Blending's channel boxes, PSD 'brst'):
    the channels left out keep the backdrop, in RGB at 8 and 16 bits, in
    the linear, Lab and CMYK working spaces, in Pass Through and isolated
    groups and on adjustment layers; kept by the layer-effects JSON, .fxp,
    PSD (written as 'brst', read back) and the object.blending macro;
  - a CMYK document's artboard: its background painted by the compositor
    of the inks as by the general one;
  - a special-mode fill with effects over a half-transparent backdrop:
    the backdrop's alpha mixes the result over the backdrop made opaque
    with the layer alone (Linear Dodge: ar = ab + (1 - ab) f,
    ar C = ab b + f s);
  - HDR: the scale of a 32-bit document (LinearScale) in the blend modes,
    the clipped view, undo, .fxp, and 32-bit PSD / PSB written with floats
    and read back with the values above 1;
  - layer effects mixing in linear light in a linear document.
  The match with Photoshop's own composites is TestPsdFidelity's job.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgBlend, ImgLayers, ImgLayersHi, ImgUndo, ImgFile,
  ImgAdjust, ImgMacro, ImgHiBit, ImgPsd, ImgBlendOpts, ImgBlendOptsCmd, ImgLayerFx,
  ImgWorkSpace, ImgWorkSpaceAdj, ImgLinear32, ImgChanBlend, ImgCmyk, ImgCmykComp,
  ImgArtboard;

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

function Px(R, G, B: Integer; A: Integer = 255): TPixel;
begin
  Result := MakePixel(R, G, B, A);
end;

function TwoLayers(const Back, Top: TPixel; Mode: TBlendMode; Off: Cardinal): TImgDocument;
var
  O: TImgObject;
  B: TBlendOptions;
begin
  Result := TImgDocument.Create(4, 4, Back);
  O := TImgObject.Create('Top', 4, 4);
  O.Raster.Clear(Top);
  O.BlendMode := Mode;
  Result.AddObject(O);
  B := GetBlendOptions(O);
  B.ChanOff := Off;
  SetBlendOptions(O, B);
end;

procedure SetChanOffTo(O: TImgObject; Off: Cardinal);
var
  B: TBlendOptions;
begin
  B := GetBlendOptions(O);
  B.ChanOff := Off;
  SetBlendOptions(O, B);
end;

function Comp8(D: TImgDocument): TPixel;
var
  R: TRaster;
begin
  R := TRaster.Create(D.Width, D.Height);
  try
    D.Composite(R, False);
    Result := R.Data[5];
  finally
    R.Free;
  end;
end;

function Comp16(D: TImgDocument): TPixel16;
var
  R: TRaster16;
begin
  R := TRaster16.Create(0, 0);
  try
    HiComposite(D, R);
    Result := R.Data[5];
  finally
    R.Free;
  end;
end;

function Near(A, B, Tol: Integer): Boolean;
begin
  Result := Abs(A - B) <= Tol;
end;

function Enc8(V: Double): Integer;
begin
  Result := Round(Lin32EncodeExact(Min(1, Max(0, V))) * 255);
end;

{ ---------------- channels ---------------- }

procedure TestChannelsRgb;
var
  D: TImgDocument;
  P: TPixel;
  Q: TPixel16;
  G: TImgObject;
  I: Integer;
begin
  WriteLn('per-channel blending, RGB');
  D := TwoLayers(Px(200, 100, 50), Px(10, 20, 250), bmNormal, 2);
  try
    P := Comp8(D);
    Check((P.R = 10) and (P.G = 100) and (P.B = 250), Format('8-bit: G left out keeps the backdrop''s G (%d,%d,%d)', [P.R, P.G, P.B]));
    HiSetDocumentDepth(D, 16);
    Q := Comp16(D);
    (* comp15: a 16-bit composite lies on Photoshop's 15-bit grid (250 x
       257 = 64250 -> 64251) *)
    Check(Near(Q.R, 10 * 257, 1) and Near(Q.G, 100 * 257, 1) and Near(Q.B, 250 * 257, 1), '16-bit: the same');
  finally
    D.Free;
  end;
  D := TwoLayers(Px(200, 100, 50), Px(128, 128, 128), bmMultiply, 1 or 4);
  try
    P := Comp8(D);
    Check((P.R = 200) and Near(P.G, 50, 1) and (P.B = 50), Format('Multiply with R and B left out (%d,%d,%d)', [P.R, P.G, P.B]));
  finally
    D.Free;
  end;
  (* a half-transparent layer: the left-out channel still keeps the backdrop *)
  D := TwoLayers(Px(200, 100, 50), Px(0, 0, 0, 128), bmNormal, 4);
  try
    P := Comp8(D);
    Check(Near(P.R, 100, 1) and Near(P.G, 50, 1) and (P.B = 50), Format('half-transparent layer, B left out (%d,%d,%d)', [P.R, P.G, P.B]));
  finally
    D.Free;
  end;
  (* a group with channels left out (isolated, and Pass Through) *)
  for I := 0 to 1 do
  begin
    D := TwoLayers(Px(200, 100, 50), Px(10, 20, 250), bmNormal, 0);
    try
      GroupRange(D, 1, 1, 'G');
      G := D[D.Count - 1];
      if I = 1 then G.BlendMode := bmPassThrough else G.BlendMode := bmNormal;
      SetChanOffTo(G, 1);
      P := Comp8(D);
      Check((P.R = 200) and (P.G = 20) and (P.B = 250), Format('a group (%s) with R left out (%d,%d,%d)',
        [BoolToStr(I = 1, 'pass through', 'isolated'), P.R, P.G, P.B]));
    finally
      D.Free;
    end;
  end;
  (* an adjustment layer with a channel left out *)
  D := TImgDocument.Create(4, 4, Px(200, 100, 50));
  try
    D.ActiveIndex := 0;
    SetChanOffTo(AddAdjustmentLayer(D, AdjustDefaults(akInvert)), 2);
    P := Comp8(D);
    Check((P.R = 55) and (P.G = 100) and (P.B = 205), Format('Invert with G left out (%d,%d,%d)', [P.R, P.G, P.B]));
  finally
    D.Free;
  end;
end;

procedure TestChannelsSpaces;
var
  D: TImgDocument;
  P: TPixel;
  Q: TPixel16;
  Vb, Vt, Vr: TWsVec;
  R, G, B: Double;
  Icc: TBytes;
begin
  WriteLn('per-channel blending in the working spaces');
  (* linear: Multiply on R and B only, G kept *)
  D := TwoLayers(Px(200, 100, 50), Px(128, 200, 128), bmMultiply, 2);
  try
    HiSetDocumentDepth(D, 16);
    SetDocWorkSpace(D, wsLinear, nil);
    Q := Comp16(D);
    Check(Near(Q.R, Lin32Enc16(Lin32DecodeExact(200 / 255) * Lin32DecodeExact(128 / 255)), 3) and
      (Q.G = 100 * 257), Format('linear: Multiply on R, G left alone (%d,%d)', [Q.R, Q.G]));
  finally
    D.Free;
  end;
  (* Lab: L left out keeps the backdrop's lightness, a and b come from the layer *)
  D := TwoLayers(Px(150, 120, 100), Px(90, 110, 140), bmNormal, 1);
  try
    SetDocWorkSpace(D, wsLab, nil);
    P := Comp8(D);
    WsRgbToLabEnc(150 / 255, 120 / 255, 100 / 255, Vb);
    WsRgbToLabEnc(90 / 255, 110 / 255, 140 / 255, Vt);
    WsRgbToLabEnc(P.R / 255, P.G / 255, P.B / 255, Vr);
    Check((Abs(Vr[0] - Vb[0]) < 0.02) and (Abs(Vr[1] - Vt[1]) < 0.03) and (Abs(Vr[2] - Vt[2]) < 0.03),
      Format('Lab: L of the backdrop (%.3f / %.3f), a b of the layer', [Vr[0], Vb[0]]));
  finally
    D.Free;
  end;
  (* CMYK (general compositor): K left out keeps the backdrop's black *)
  Icc := nil;
  D := TwoLayers(Px(200, 100, 50), Px(20, 60, 220), bmNormal, 8);
  try
    SetDocWorkSpace(D, wsCmyk, Icc);
    P := Comp8(D);
    WsRgbToCmyk(Icc, 200 / 255, 100 / 255, 50 / 255, Vb);
    WsRgbToCmyk(Icc, P.R / 255, P.G / 255, P.B / 255, Vr);
    WsRgbToCmyk(Icc, 20 / 255, 60 / 255, 220 / 255, Vt);
    Check(Abs(Vr[3] - Vb[3]) < 0.03, Format('CMYK: K of the backdrop (%.3f / %.3f; layer %.3f)', [Vr[3], Vb[3], Vt[3]]));
    WsCmykToRgb(Icc, Vr, R, G, B);
    Check(DocChanCount(D) = 4, 'four channels in CMYK');
  finally
    D.Free;
  end;
end;

procedure TestChannelsPersist;
var
  D, D2: TImgDocument;
  S: TMemoryStream;
  Fx: TLayerFx;
  J: string;
  P: TMacroParams;
  Q: string;
begin
  WriteLn('per-channel blending kept');
  D := TwoLayers(Px(200, 100, 50), Px(10, 20, 250), bmNormal, 5);
  S := TMemoryStream.Create;
  try
    J := LayerFxToJson(ObjFx(D[1]));
    Fx := LayerFxFromJson(J);
    try
      Check((Pos('"channels-off":5', J) > 0) and (Fx.ChanOff = 5), 'layer-effects JSON: channels-off');
    finally
      Fx.Free;
    end;
    Fx := LayerFxFromJson('{"fill":200}');
    try
      Check(Fx.ChanOff = 0, 'old JSON: all channels');
    finally
      Fx.Free;
    end;
    SaveNativeToStream(D, S);
    S.Position := 0;
    D2 := LoadNativeFromStream(S);
    try
      Check(ObjChanOff(D2[1]) = 5, '.fxp keeps it');
    finally
      D2.Free;
    end;
    S.Clear;
    SavePsdToStream(D, S);
    S.Position := 0;
    D2 := LoadPsdFromStream(S);
    try
      Check((D2.Count = 2) and (ObjChanOff(D2[1]) = 5), 'PSD: written as brst, read back');
      Check(Comp8(D2).G = 20, 'PSD: drawn the same');
      SetChanOffTo(D2[1], 0);
      S.Clear;
      SavePsdToStream(D2, S);
    finally
      D2.Free;
    end;
    S.Position := 0;
    D2 := LoadPsdFromStream(S);
    try
      Check(ObjChanOff(D2[1]) = 0, 'PSD: all channels again after a change (brst patched)');
    finally
      D2.Free;
    end;
    Check(ParseChanList(D, 'R, B') = 5, 'channel list "R, B"');
    Check(ChanListText(D, 6) = 'G,B', 'channel text');
    P := TMacroParams.Create;
    try
      P.SetInt('index', 1);
      P.SetStr('channels-off', 'g');
      ExecuteMacroCommand(D, BlendingId, P);
      Check(ObjChanOff(D[1]) = 2, 'object.blending channels-off=g');
      P.Clear;
      P.SetInt('index', 1);
      Q := RunMacroQuery(D, BlendingGetId, P);
      Check(Pos('"channels-off":"G"', Q) > 0, 'object.blending-get: ' + Q);
      P.SetStr('channels-off', '');
      ExecuteMacroCommand(D, BlendingId, P);
      Check(ObjChanOff(D[1]) = 0, 'channels-off= (empty): all channels');
      P.SetStr('channels-off', 'x');
      try
        ExecuteMacroCommand(D, BlendingId, P);
        Check(False, 'a wrong channel is refused');
      except
        on E: EMacroError do Check(True, 'a wrong channel is refused');
      end;
    finally
      P.Free;
    end;
  finally
    S.Free;
    D.Free;
  end;
end;

{ ---------------- CMYK artboard ---------------- }

procedure W8(S: TStream; V: Integer);
var
  B: Byte;
begin
  B := V and $FF;
  S.WriteBuffer(B, 1);
end;

procedure W16(S: TStream; V: Integer);
begin
  W8(S, V shr 8);
  W8(S, V);
end;

procedure W32(S: TStream; V: Cardinal);
begin
  W8(S, V shr 24);
  W8(S, V shr 16);
  W8(S, V shr 8);
  W8(S, V);
end;

procedure WStr(S: TStream; const K: string);
var
  I: Integer;
begin
  for I := 1 to Length(K) do W8(S, Ord(K[I]));
end;

(* an 8-bit CMYK PSD of DW x DH with two opaque layers: the background
   and a smaller one at (L, T) *)
function CmykPsd(DW, DH, L, T, W, H: Integer): TBytes;
var
  S, LI, Ex: TMemoryStream;
  I, J, C, LW, LH, LL, LT: Integer;
  Name: string;
begin
  S := TMemoryStream.Create;
  LI := TMemoryStream.Create;
  try
    WStr(S, '8BPS');
    W16(S, 1);
    for I := 1 to 6 do W8(S, 0);
    W16(S, 4);
    W32(S, DH);
    W32(S, DW);
    W16(S, 8);
    W16(S, 4);
    W32(S, 0);
    W32(S, 0);
    W16(LI, 2);
    for I := 0 to 1 do
    begin
      if I = 0 then begin LL := 0; LT := 0; LW := DW; LH := DH; Name := 'Back'; end
      else begin LL := L; LT := T; LW := W; LH := H; Name := 'Top'; end;
      W32(LI, LT);
      W32(LI, LL);
      W32(LI, LT + LH);
      W32(LI, LL + LW);
      W16(LI, 5);
      W16(LI, $FFFF);
      W32(LI, 2 + LW * LH);
      for C := 0 to 3 do
      begin
        W16(LI, C);
        W32(LI, 2 + LW * LH);
      end;
      WStr(LI, '8BIM');
      WStr(LI, 'norm');
      W8(LI, 255);
      W8(LI, 0);
      W8(LI, 0);
      W8(LI, 0);
      Ex := TMemoryStream.Create;
      try
        W32(Ex, 0);
        W32(Ex, 0);
        W8(Ex, Length(Name));
        WStr(Ex, Name);
        for J := 1 to ((Length(Name) + 1 + 3) and not 3) - (Length(Name) + 1) do W8(Ex, 0);
        W32(LI, Ex.Size);
        LI.CopyFrom(Ex, 0);
      finally
        Ex.Free;
      end;
    end;
    for I := 0 to 1 do
    begin
      if I = 0 then begin LW := DW; LH := DH; end else begin LW := W; LH := H; end;
      W16(LI, 0);
      for J := 0 to LW * LH - 1 do W8(LI, 255);
      for C := 0 to 3 do
      begin
        W16(LI, 0);
        for J := 0 to LW * LH - 1 do
          if I = 0 then W8(LI, 255 - (J * 7 + C * 40) mod 120)
          else W8(LI, 255 - (60 + C * 50 + J mod 30) mod 256);
      end;
    end;
    if LI.Size mod 2 <> 0 then W8(LI, 0);
    W32(S, LI.Size + 8);
    W32(S, LI.Size);
    S.CopyFrom(LI, 0);
    W32(S, 0);
    W16(S, 0);
    for C := 0 to 3 do
      for J := 0 to DW * DH - 1 do W8(S, 255);
    Result := nil;
    SetLength(Result, S.Size);
    S.Position := 0;
    S.ReadBuffer(Result[0], S.Size);
  finally
    S.Free;
    LI.Free;
  end;
end;

function LoadBytes(const B: TBytes): TImgDocument;
var
  M: TMemoryStream;
begin
  M := TMemoryStream.Create;
  try
    M.WriteBuffer(B[0], Length(B));
    M.Position := 0;
    Result := LoadPsdFromStream(M);
  finally
    M.Free;
  end;
end;

function MaxDiff(A, B: TRaster): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to A.Width * A.Height - 1 do
  begin
    Result := Max(Result, Abs(A.Data[I].R - B.Data[I].R));
    Result := Max(Result, Abs(A.Data[I].G - B.Data[I].G));
    Result := Max(Result, Abs(A.Data[I].B - B.Data[I].B));
    Result := Max(Result, Abs(A.Data[I].A - B.Data[I].A));
  end;
end;

procedure TestCmykArtboard;
var
  D: TImgDocument;
  Ab: TArtboard;
  G: TImgObject;
  R1, R2: TRaster;
  K: Integer;
begin
  WriteLn('CMYK artboards');
  for K := 0 to 1 do
  begin
    D := LoadBytes(CmykPsd(20, 16, 6, 5, 6, 5));
    try
      GroupRange(D, 1, 1, 'Artboard');
      G := D[D.Count - 1];
      Ab := TArtboard.Create;
      Ab.Rect := IntRect(3, 2, 15, 13);
      Ab.OrgX := G.Left;
      Ab.OrgY := G.Top;
      if K = 0 then
      begin
        Ab.BgType := ArtBgColor;
        Ab.Color := Px(40, 120, 200);
      end
      else
        Ab.BgType := ArtBgWhite;
      SetObjArtboard(G, Ab);
      D.Changed;
      Check(CmykCompositeSupported(D), 'composited from the inks');
      R1 := TRaster.Create(D.Width, D.Height);
      R2 := TRaster.Create(D.Width, D.Height);
      try
        D.Composite(R1, False);
        CmykCompositeEnabled := False;
        D.Composite(R2, False);
        CmykCompositeEnabled := True;
        Check(MaxDiff(R1, R2) <= 2, Format('%s background: as the general compositor (max %d)',
          [ArtBgName(Ab.BgType), MaxDiff(R1, R2)]));
        if K = 0 then
          Check((R1[4, 3].R = 40) and (R1[4, 3].G = 120) and (R1[4, 3].B = 200),
            Format('the colour shows inside the artboard (%d,%d,%d)', [R1[4, 3].R, R1[4, 3].G, R1[4, 3].B]))
        else
          Check((R1[4, 3].R = 255) and (R1[4, 3].G = 255) and (R1[4, 3].B = 255), 'white inside the artboard');
      finally
        R1.Free;
        R2.Free;
      end;
    finally
      D.Free;
    end;
  end;
end;

{ ---------------- special fill over transparency ---------------- }

procedure TestFillSplit;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
  B: TBlendOptions;
  P: TPixel;
  Q: TPixel16;
  Ab, F, Ar: Double;
  WantA, WantR, WantG, I: Integer;
begin
  WriteLn('special fill over a half-transparent backdrop');
  for I := 0 to 1 do
  begin
    D := TImgDocument.Create(12, 12, Px(200, 100, 50, 128));
    try
      O := TImgObject.Create('Dodge', 12, 12);
      O.Raster.Clear(Px(40, 80, 120));
      O.BlendMode := bmAdd;
      D.AddObject(O);
      E := EnsureObjFx(O).AddNew(fxStroke);
      E.Size := 1;
      E.Position := 0; (* outside: nothing over the layer's pixels *)
      B := GetBlendOptions(O);
      B.Fill := 128;
      B.TransShapes := True;
      SetBlendOptions(O, B);
      Check(FillSplitNeeded(O), 'Linear Dodge, fill 50 %, effects: drawn in two halves');
      Ab := 128 / 255;
      F := 128 / 255;
      Ar := Ab + (1 - Ab) * F;
      WantA := Round(Ar * 255);
      WantR := Round((Ab * 200 + F * 40) / Ar);
      WantG := Round((Ab * 100 + F * 80) / Ar);
      if I = 0 then
      begin
        P := Comp8(D);
        Check(Near(P.A, WantA, 1) and Near(P.R, WantR, 2) and Near(P.G, WantG, 2),
          Format('8-bit: ar = ab + (1 - ab) f, ar C = ab b + f s (%d,%d a%d; want %d,%d a%d)',
          [P.R, P.G, P.A, WantR, WantG, WantA]));
      end
      else
      begin
        HiSetDocumentDepth(D, 16);
        Q := Comp16(D);
        Check(Near(Q.A, WantA * 257, 400) and Near(Q.R, WantR * 257, 600) and Near(Q.G, WantG * 257, 600),
          Format('16-bit: the same (%d,%d a%d)', [Q.R div 257, Q.G div 257, Q.A div 257]));
      end;
    finally
      D.Free;
    end;
  end;
end;

{ ---------------- HDR ---------------- }

function HdrDoc: TImgDocument;
var
  O: TImgObject;
  Hi: TRaster16;
  X: Integer;
begin
  Result := TImgDocument.Create(4, 4, Px(0, 0, 0));
  HiSetDocumentDepth(Result, 16);
  SetDocWorkSpace(Result, wsLinear, nil);
  Result.LinearScale := 4;
  (* the background: true linear 0.5 (stored 0.125); the layer: true 2.0
     on the left half (stored 0.5), true 0.25 on the right *)
  Hi := ObjHi(Result[0]);
  for X := 0 to 15 do
  begin
    Hi.Data[X].R := Lin32Enc16(0.125);
    Hi.Data[X].G := Lin32Enc16(0.125);
    Hi.Data[X].B := Lin32Enc16(0.125);
    Hi.Data[X].A := 65535;
  end;
  HiUpdateProxy(Result[0]);
  O := TImgObject.Create('Bright', 4, 4);
  Result.AddObject(O);
  HiSetDocumentDepth(Result, 16);
  Hi := ObjHi(O);
  for X := 0 to 15 do
  begin
    if X mod 4 < 2 then Hi.Data[X].R := Lin32Enc16(0.5) else Hi.Data[X].R := Lin32Enc16(0.0625);
    Hi.Data[X].G := Lin32Enc16(0.0625);
    Hi.Data[X].B := 0;
    Hi.Data[X].A := 65535;
  end;
  HiUpdateProxy(O);
  O.BlendMode := bmMultiply;
end;

function BE32(const B: TBytes; P: Integer): Single;
var
  C: Cardinal;
begin
  C := (Cardinal(B[P]) shl 24) or (Cardinal(B[P + 1]) shl 16) or (Cardinal(B[P + 2]) shl 8) or B[P + 3];
  Move(C, Result, 4);
end;

procedure TestHdr;
var
  D, D2: TImgDocument;
  V, Vs, Res: TWsVec;
  Q: TPixel16;
  R8: TRaster;
  S: TMemoryStream;
  B: TBytes;
  U: TUndoStack;
  Big: Integer;
begin
  WriteLn('HDR (32-bit values above 1)');
  Check((Lin32ScaleFor(0.9) = 1) and (Lin32ScaleFor(1.5) = 2) and (Lin32ScaleFor(4.24) = 8) and
    (Lin32ScaleFor(4) = 4), 'the scale: the power of 2 at or above the largest value');
  V[0] := 0.5; V[1] := 0.25; V[2] := 0; V[3] := 0;
  Vs[0] := 0.5; Vs[1] := 0.5; Vs[2] := 0; Vs[3] := 0;
  Lin32BlenderScaled(4).BlendVec(V, Vs, bmMultiply, Res);
  Check((Abs(Res[0] - 1) < 1e-9) and (Abs(Res[1] - 0.5) < 1e-9),
    'Multiply at scale 4: 2 x 2 = 4 (stored 1), 1 x 2 = 2 (stored 0.5)');
  Lin32BlenderScaled(1).BlendVec(V, Vs, bmMultiply, Res);
  Check(Abs(Res[0] - 0.25) < 1e-9, 'scale 1: unchanged');
  D := HdrDoc;
  try
    (* Multiply: 0.5 x 2.0 = 1.0 (stored 0.25); 0.5 x 0.25 = 0.125 *)
    Q := Comp16(D);
    Check(Near(Q.R, Lin32Enc16(0.25), 3) and Near(Q.G, Lin32Enc16(0.5 * 0.25 / 4), 3),
      Format('Multiply with the true values (R %d, want %d)', [Q.R, Lin32Enc16(0.25)]));
    R8 := TRaster.Create(4, 4);
    try
      D.Composite(R8, False);
      Check((R8.Data[0].R = 255) and Near(R8.Data[2].R, Enc8(0.5 * 0.25), 1),
        Format('the view clips at 1 (%d) and shows the true values below it (%d, want %d)',
        [R8.Data[0].R, R8.Data[2].R, Enc8(0.125)]));
    finally
      R8.Free;
    end;
    U := TUndoStack.Create(D);
    try
      U.Push('scale');
      D.LinearScale := 1;
      U.Undo;
      Check(D.LinearScale = 4, 'undo restores the scale');
    finally
      U.Free;
    end;
    D2 := TImgDocument.Create(1, 1, Px(0, 0, 0));
    try
      D2.AssignFrom(D);
      Check(D2.LinearScale = 4, 'AssignFrom copies it');
    finally
      D2.Free;
    end;
    S := TMemoryStream.Create;
    try
      SaveNativeToStream(D, S);
      S.Position := 0;
      D2 := LoadNativeFromStream(S);
      try
        Check(D2.LinearScale = 4, '.fxp keeps the scale (HDRS)');
      finally
        D2.Free;
      end;
      for Big := 0 to 1 do
      begin
        S.Clear;
        if Big = 1 then SavePsbToStream(D, S) else SavePsdToStream(D, S);
        SetLength(B, S.Size);
        S.Position := 0;
        S.ReadBuffer(B[0], S.Size);
        Check((B[22] = 0) and (B[23] = 32) and (B[24] = 0) and (B[25] = 3),
          Format('%s: a 32-bit RGB header', [BoolToStr(Big = 1, 'PSB', 'PSD')]));
        S.Position := 0;
        D2 := LoadPsdFromStream(S);
        try
          Check((D2.LinearScale = 4) and D2.LinearBlend and (D2.Count = 2), 'read back: scale 4, linear, 2 layers');
          Check(Near(ObjHi(D2[1]).Data[0].R, ObjHi(D[1]).Data[0].R, 2) and
            Near(ObjHi(D2[1]).Data[3].R, ObjHi(D[1]).Data[3].R, 2) and
            Near(ObjHi(D2[0]).Data[0].G, ObjHi(D[0]).Data[0].G, 2), 'the layers'' samples kept');
          Check(D2[1].BlendMode = bmMultiply, 'the blend mode kept');
        finally
          D2.Free;
        end;
      end;
      (* the merged image's floats: the last 4 planes of 16 floats, raw *)
      S.Clear;
      SavePsdToStream(D, S);
      SetLength(B, S.Size);
      S.Position := 0;
      S.ReadBuffer(B[0], S.Size);
      Check((B[Length(B) - 4 * 16 * 4 - 2] = 0) and (B[Length(B) - 4 * 16 * 4 - 1] = 0), 'merged image: raw');
      Check(Abs(BE32(B, Length(B) - 4 * 16 * 4) - 1.0) < 0.002, Format('merged image: R = 1.0 (%.4f)',
        [BE32(B, Length(B) - 4 * 16 * 4)]));
      PsdSaveLinear16 := True;
      S.Clear;
      SavePsdToStream(D, S);
      PsdSaveLinear16 := False;
      SetLength(B, S.Size);
      S.Position := 0;
      S.ReadBuffer(B[0], S.Size);
      Check(B[23] = 16, 'PsdSaveLinear16: 16-bit as before');
    finally
      S.Free;
    end;
  finally
    D.Free;
  end;
  (* 8 / 16-bit documents: untouched *)
  D := TImgDocument.Create(4, 4, Px(10, 20, 30));
  S := TMemoryStream.Create;
  try
    HiSetDocumentDepth(D, 16);
    SavePsdToStream(D, S);
    SetLength(B, S.Size);
    S.Position := 0;
    S.ReadBuffer(B[0], S.Size);
    Check((B[23] = 16) and (D.LinearScale = 0), 'a 16-bit RGB document is saved at 16 bits');
  finally
    S.Free;
    D.Free;
  end;
end;

{ ---------------- effects in linear light ---------------- }

procedure TestFxLinear;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
  Q: TPixel16;
  Sp: Integer;
begin
  WriteLn('layer effects in linear light');
  for Sp := 0 to 1 do
  begin
    D := TImgDocument.Create(8, 8, Px(255, 255, 255));
    try
      O := TImgObject.Create('Black', 8, 8);
      O.Raster.Clear(Px(0, 0, 0));
      D.AddObject(O);
      E := EnsureObjFx(O).AddNew(fxColorOverlay);
      E.Color := Px(255, 255, 255);
      E.Opacity := 50;
      E.Mode := bmNormal;
      HiSetDocumentDepth(D, 16);
      if Sp = 1 then SetDocWorkSpace(D, wsLinear, nil);
      Q := Comp16(D);
      if Sp = 1 then
        Check(Near(Q.R, Lin32Enc16(0.5), 300), Format('linear: a 50 %% white overlay on black is linear 0.5 (%d)', [Q.R div 257]))
      else
        Check(Near(Q.R, 32896, 300), Format('RGB: 50 %% of the sRGB values (%d)', [Q.R div 257]));
    finally
      D.Free;
    end;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  try
    TestChannelsRgb;
    TestChannelsSpaces;
    TestChannelsPersist;
    TestCmykArtboard;
    TestFillSplit;
    TestHdr;
    TestFxLinear;
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('  FAIL exception: ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn;
  WriteLn(Format('TestCompose2: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
