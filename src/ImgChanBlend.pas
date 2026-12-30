unit ImgChanBlend;

(*
  FMXPaint - Advanced Blending's channel checkboxes (compose2 workstream).

  Photoshop's Blending Options let a layer blend into some channels of the
  document only: R, G, B in an RGB file (C, M, Y, K in CMYK, L, a, b in
  Lab, the grey channel in greyscale). A channel that is unchecked keeps
  what was below the layer: the layer, its effects and the layers clipped
  to it change only the checked channels.

  Model
  - TLayerFx.ChanOff (ImgLayerFx, kept with the other blending options of
    ImgBlendOpts.TBlendOptions): bit I set = channel I of the document's
    colour space is left out (RGB / linear 0 R, 1 G, 2 B; CMYK 0 C, 1 M,
    2 Y, 3 K; Lab 0 L, 1 a, 2 b). A greyscale file's channel sets all of
    R, G and B (the pixels are RGB here).
  - The compositors (ImgLayers at 8 bits, ImgLayersHi at 16 bits and in
    linear light, ImgCmykComp on the inks) draw the unit (the object with
    its effects and its clipped layers) as usual onto a buffer, then put
    the left-out channels back from a copy of the buffer taken before:
        Cr' = Cb * w + Cr * (1 - w),   w = ab / max(ab, ar)
    in the document's space (CMYK inks, Lab, linear light or RGB), ab and
    ar the backdrop's and the result's alpha. Over an opaque backdrop that
    is Cr' = Cb (checked against Photoshop: layer_effects.psd, an inner
    glow with B unchecked: the blue channel is the backdrop's exactly).
    Over transparency (ab = 0) the layer's own colour stays: there is
    nothing below to keep. In between the two are mixed by the backdrop's
    share of the result (no Photoshop file shows this case).
  - Files: PSD 'brst' (the unchecked channels, u32 each; ImgBlendOpts
    reads and writes it); .fxp with the layer effects (chunk 'LYFX', JSON
    key "channels-off"); macro object.blending channels-off=; the Blending
    Options page of the effects dialog.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgHiBit;

(* the channels O leaves out of the blend (0: none) *)
function ObjChanOff(O: TImgObject): Cardinal;
(* the number of channels of Doc's colour space (3, or 4 for CMYK) and the
   name of channel I ('R', 'C', 'L', ...) *)
function DocChanCount(Doc: TImgDocument): Integer;
function DocChanName(Doc: TImgDocument; I: Integer): string;
(* parses "R,G" / "rg" / "c,k" style lists (letters of Doc's space) or a
   number (the bit mask); raises EConvertError on an unknown letter *)
function ParseChanList(Doc: TImgDocument; const S: string): Cardinal;
function ChanListText(Doc: TImgDocument; Off: Cardinal): string;

(* Buf := Buf with the channels in Off taken back from Snap (Buf as it was
   before the unit was drawn; same size), in Doc's colour space *)
procedure ChanRestore8(Doc: TImgDocument; Buf, Snap: TRaster; Off: Cardinal);
procedure ChanRestore16(Doc: TImgDocument; Buf, Snap: TRaster16; Off: Cardinal);
(* one pixel of colour channels V (0..1, the space's channels), alpha A:
   the restore of the CMYK compositor (Res := Res with Off from Bk) *)
procedure ChanRestoreVec(var Res: array of Single; ResA: Single; const Bk: array of Single;
  BkA: Single; Off: Cardinal);

(* ---- a special-mode fill over a backdrop that is not opaque ----
   An object in one of the special fill modes (ImgBlendOpts.FillIsSpecial)
   with fill opacity under 100 % ("Transparency shapes layer" on), with or
   without layer effects: Photoshop's result, like its plain formula
       ar Cr = (1 - as) ab Cb + (1 - ab) as Cs + as ab B(Cb, Cs),
   is linear in the backdrop's alpha ab: the result over the backdrop made
   opaque, weighted by ab, plus the layer alone over transparency (where a
   special fill fades the layer as a plain opacity: the effects are drawn
   as in Normal mode), weighted by 1 - ab, in premultiplied terms (fitted:
   inner-effect-blend-mode/*dodge-nrml-fill128-lop255-bd128, whose
   backdrop has alpha 128). The compositors draw the unit both ways and
   mix them (FillSplitMix8 / 16). Without effects no test file has such a
   backdrop; the same rule is used (over transparency a special fill then
   fades the layer as Photoshop shows a layer alone, instead of keeping
   its alpha with the neutralised colour). *)
function FillSplitNeeded(O: TImgObject): Boolean;
(* some pixel of Buf is not opaque *)
function FillSplitBackdrop8(Buf: TRaster): Boolean;
function FillSplitBackdrop16(Buf: TRaster16): Boolean;
(* every pixel's alpha set to opaque (its colour kept) *)
procedure FillSplitOpaque8(Buf: TRaster);
procedure FillSplitOpaque16(Buf: TRaster16);
(* Buf (the backdrop on entry) := Tr mixed with Op by Buf's alpha *)
procedure FillSplitMix8(Doc: TImgDocument; Buf, Op, Tr: TRaster);
procedure FillSplitMix16(Doc: TImgDocument; Buf, Op, Tr: TRaster16);

implementation

uses
  ImgLayerFx, ImgWorkSpace, ImgBlendOpts;

function ObjChanOff(O: TImgObject): Cardinal;
var
  Fx: TLayerFx;
begin
  Fx := ObjFx(O);
  if Fx = nil then Result := 0 else Result := Fx.ChanOff and $F;
end;

function DocChanCount(Doc: TImgDocument): Integer;
begin
  if (Doc <> nil) and (DocWorkSpace(Doc) = wsCmyk) then Result := 4 else Result := 3;
end;

function DocChanName(Doc: TImgDocument; I: Integer): string;
const
  NRgb: array[0..3] of string = ('R', 'G', 'B', '');
  NCmyk: array[0..3] of string = ('C', 'M', 'Y', 'K');
  NLab: array[0..3] of string = ('L', 'a', 'b', '');
begin
  Result := '';
  if (I < 0) or (I > 3) then Exit;
  if Doc = nil then
  begin
    Result := NRgb[I];
    Exit;
  end;
  case DocWorkSpace(Doc) of
    wsCmyk: Result := NCmyk[I];
    wsLab: Result := NLab[I];
  else
    Result := NRgb[I];
  end;
end;

function ParseChanList(Doc: TImgDocument; const S: string): Cardinal;
var
  T: string;
  I, J, N, V: Integer;
  Found: Boolean;
begin
  T := Trim(S);
  if TryStrToInt(T, V) then
  begin
    if (V < 0) or (V > 15) then raise EConvertError.CreateFmt('channels-off: %d is not 0..15', [V]);
    Result := Cardinal(V) and ((Cardinal(1) shl DocChanCount(Doc)) - 1);
    Exit;
  end;
  Result := 0;
  N := DocChanCount(Doc);
  for I := 1 to Length(T) do
  begin
    if CharInSet(T[I], [',', ' ', ';', '+']) then Continue;
    Found := False;
    for J := 0 to N - 1 do
      if SameText(T[I], DocChanName(Doc, J)) then
      begin
        Result := Result or (Cardinal(1) shl J);
        Found := True;
        Break;
      end;
    if not Found then
      raise EConvertError.CreateFmt('Unknown channel "%s"', [T[I]]);
  end;
end;

function ChanListText(Doc: TImgDocument; Off: Cardinal): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to DocChanCount(Doc) - 1 do
    if (Off and (Cardinal(1) shl I)) <> 0 then
    begin
      if Result <> '' then Result := Result + ',';
      Result := Result + DocChanName(Doc, I);
    end;
end;

(* the space the channels are counted in (nil: RGB, the pixels themselves) *)
function SpaceBlender(Doc: TImgDocument): TWsBlender;
begin
  case DocWorkSpace(Doc) of
    wsLab: Result := WsBlenderOf(wsLab, nil);
    wsCmyk: Result := WsBlenderOf(wsCmyk, Doc.CmykBlendIcc);
    wsLinear: Result := WsBlenderOf(wsLinear, nil);
  else
    Result := nil;
  end;
end;

function Mix8(B, R: Byte; W: Double): Byte; inline;
var
  V: Integer;
begin
  V := Round(B * W + R * (1 - W));
  if V < 0 then V := 0 else if V > 255 then V := 255;
  Result := V;
end;

procedure ChanRestore8(Doc: TImgDocument; Buf, Snap: TRaster; Off: Cardinal);
var
  I, N, C: Integer;
  P, Q: PPixel;
  W: Double;
  Ws: TWsBlender;
  VR, VB: TWsVec;
  R8, G8, B8: Byte;
begin
  Off := Off and ((Cardinal(1) shl DocChanCount(Doc)) - 1);
  if (Off = 0) or (Buf = nil) or (Snap = nil) then Exit;
  N := Min(Length(Buf.Data), Length(Snap.Data));
  if N = 0 then Exit;
  Ws := SpaceBlender(Doc);
  P := @Buf.Data[0];
  Q := @Snap.Data[0];
  for I := 0 to N - 1 do
  begin
    if (PCardinal(P)^ <> PCardinal(Q)^) and (P^.A > 0) and (Q^.A > 0) then
    begin
      W := Q^.A / Max(Integer(Q^.A), Integer(P^.A));
      if Ws = nil then
      begin
        if (Off and 1) <> 0 then P^.R := Mix8(Q^.R, P^.R, W);
        if (Off and 2) <> 0 then P^.G := Mix8(Q^.G, P^.G, W);
        if (Off and 4) <> 0 then P^.B := Mix8(Q^.B, P^.B, W);
      end
      else
      begin
        Ws.ToSpace8(P^.R, P^.G, P^.B, VR);
        Ws.ToSpace8(Q^.R, Q^.G, Q^.B, VB);
        for C := 0 to 3 do
          if (Off and (Cardinal(1) shl C)) <> 0 then VR[C] := VB[C] * W + VR[C] * (1 - W);
        Ws.FromSpace8(VR, R8, G8, B8);
        P^.R := R8;
        P^.G := G8;
        P^.B := B8;
      end;
    end;
    Inc(P);
    Inc(Q);
  end;
end;

function Mix16(B, R: Word; W: Double): Word; inline;
var
  V: Integer;
begin
  V := Round(B * W + R * (1 - W));
  if V < 0 then V := 0 else if V > 65535 then V := 65535;
  Result := V;
end;

function W16(V: Double): Word; inline;
begin
  V := V * 65535;
  if V <= 0 then Result := 0 else if V >= 65535 then Result := 65535 else Result := Round(V);
end;

procedure ChanRestore16(Doc: TImgDocument; Buf, Snap: TRaster16; Off: Cardinal);
var
  I, N, C: Integer;
  P, Q: PPixel16;
  W: Double;
  Ws: TWsBlender;
  VR, VB: TWsVec;
  R, G, B: Double;
begin
  Off := Off and ((Cardinal(1) shl DocChanCount(Doc)) - 1);
  if (Off = 0) or (Buf = nil) or (Snap = nil) then Exit;
  N := Min(Buf.Width * Buf.Height, Snap.Width * Snap.Height);
  if N = 0 then Exit;
  Ws := SpaceBlender(Doc);
  P := Buf.PixelPtr(0, 0);
  Q := Snap.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    if ((P^.R <> Q^.R) or (P^.G <> Q^.G) or (P^.B <> Q^.B) or (P^.A <> Q^.A)) and
      (P^.A > 0) and (Q^.A > 0) then
    begin
      W := Q^.A / Max(Integer(Q^.A), Integer(P^.A));
      if Ws = nil then
      begin
        if (Off and 1) <> 0 then P^.R := Mix16(Q^.R, P^.R, W);
        if (Off and 2) <> 0 then P^.G := Mix16(Q^.G, P^.G, W);
        if (Off and 4) <> 0 then P^.B := Mix16(Q^.B, P^.B, W);
      end
      else
      begin
        Ws.ToSpace(P^.R / 65535, P^.G / 65535, P^.B / 65535, VR);
        Ws.ToSpace(Q^.R / 65535, Q^.G / 65535, Q^.B / 65535, VB);
        for C := 0 to 3 do
          if (Off and (Cardinal(1) shl C)) <> 0 then VR[C] := VB[C] * W + VR[C] * (1 - W);
        Ws.FromSpace(VR, R, G, B);
        P^.R := W16(R);
        P^.G := W16(G);
        P^.B := W16(B);
      end;
    end;
    Inc(P);
    Inc(Q);
  end;
end;

procedure ChanRestoreVec(var Res: array of Single; ResA: Single; const Bk: array of Single;
  BkA: Single; Off: Cardinal);
var
  C: Integer;
  W: Double;
begin
  if (Off = 0) or (ResA <= 0) or (BkA <= 0) then Exit;
  W := BkA / Max(BkA, ResA);
  for C := 0 to Min(High(Res), High(Bk)) do
    if (Off and (Cardinal(1) shl C)) <> 0 then Res[C] := Bk[C] * W + Res[C] * (1 - W);
end;

{ ---- special fill over transparency ---- }

function FillSplitNeeded(O: TImgObject): Boolean;
begin
  Result := (O <> nil) and not O.IsAdjustment and (ObjFillOpacity(O) < 255) and
    FillIsSpecial(O.BlendMode) and GetBlendOptions(O).TransShapes;
end;

function FillSplitBackdrop8(Buf: TRaster): Boolean;
var
  I: Integer;
begin
  Result := True;
  for I := 0 to Length(Buf.Data) - 1 do
    if Buf.Data[I].A < 255 then Exit;
  Result := False;
end;

function FillSplitBackdrop16(Buf: TRaster16): Boolean;
var
  I: Integer;
  P: PPixel16;
begin
  Result := True;
  if Buf.Width * Buf.Height = 0 then
  begin
    Result := False;
    Exit;
  end;
  P := Buf.PixelPtr(0, 0);
  for I := 0 to Buf.Width * Buf.Height - 1 do
  begin
    if P^.A < 65535 then Exit;
    Inc(P);
  end;
  Result := False;
end;

procedure FillSplitOpaque8(Buf: TRaster);
var
  I: Integer;
begin
  for I := 0 to Length(Buf.Data) - 1 do Buf.Data[I].A := 255;
end;

procedure FillSplitOpaque16(Buf: TRaster16);
var
  I: Integer;
  P: PPixel16;
begin
  if Buf.Width * Buf.Height = 0 then Exit;
  P := Buf.PixelPtr(0, 0);
  for I := 0 to Buf.Width * Buf.Height - 1 do
  begin
    P^.A := 65535;
    Inc(P);
  end;
end;

function MixerOf(Doc: TImgDocument): TWsBlender;
begin
  if DocWorkSpace(Doc) = wsRGB then Result := nil else Result := WsMixerFor(Doc);
end;

procedure FillSplitMix8(Doc: TImgDocument; Buf, Op, Tr: TRaster);
var
  I, Ab: Integer;
  P: TPixel;
  Ws: TWsBlender;
  Mf, Wb, Wt: Double;
begin
  Ws := MixerOf(Doc);
  for I := 0 to Length(Buf.Data) - 1 do
  begin
    Ab := Buf.Data[I].A;
    P := Tr.Data[I];
    if Ab = 255 then P := Op.Data[I]
    else if Ab > 0 then
    begin
      if Ws <> nil then Ws.Mix8(P, Op.Data[I], Ab / 255)
      else
      begin
        Mf := Ab / 255;
        Wb := P.A * (1 - Mf);
        Wt := Op.Data[I].A * Mf;
        if Wb + Wt > 0 then
        begin
          P.R := ClampF255((P.R * Wb + Op.Data[I].R * Wt) / (Wb + Wt));
          P.G := ClampF255((P.G * Wb + Op.Data[I].G * Wt) / (Wb + Wt));
          P.B := ClampF255((P.B * Wb + Op.Data[I].B * Wt) / (Wb + Wt));
        end;
        P.A := Clamp255(Round(Wb + Wt));
      end;
    end;
    Buf.Data[I] := P;
  end;
end;

procedure FillSplitMix16(Doc: TImgDocument; Buf, Op, Tr: TRaster16);
var
  I: Integer;
  B, O, T: PPixel16;
  Ws: TWsBlender;
  Mf, Wb, Wt: Double;
  R, G, Bl, A: Word;
begin
  if Buf.Width * Buf.Height = 0 then Exit;
  Ws := MixerOf(Doc);
  B := Buf.PixelPtr(0, 0);
  O := Op.PixelPtr(0, 0);
  T := Tr.PixelPtr(0, 0);
  for I := 0 to Buf.Width * Buf.Height - 1 do
  begin
    if B^.A = 65535 then B^ := O^
    else if B^.A = 0 then B^ := T^
    else
    begin
      Mf := B^.A / 65535;
      if Ws <> nil then
      begin
        R := T^.R;
        G := T^.G;
        Bl := T^.B;
        A := T^.A;
        Ws.Mix16(R, G, Bl, A, O^.R, O^.G, O^.B, O^.A, Mf);
        B^.R := R;
        B^.G := G;
        B^.B := Bl;
        B^.A := A;
      end
      else
      begin
        Wb := T^.A * (1 - Mf);
        Wt := O^.A * Mf;
        if Wb + Wt > 0 then
        begin
          B^.R := W16((T^.R * Wb + O^.R * Wt) / (Wb + Wt) / 65535);
          B^.G := W16((T^.G * Wb + O^.G * Wt) / (Wb + Wt) / 65535);
          B^.B := W16((T^.B * Wb + O^.B * Wt) / (Wb + Wt) / 65535);
        end
        else
        begin
          B^.R := 0;
          B^.G := 0;
          B^.B := 0;
        end;
        B^.A := W16((Wb + Wt) / 65535);
      end;
    end;
    Inc(B);
    Inc(O);
    Inc(T);
  end;
end;

end.
