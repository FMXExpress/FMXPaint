program TestTextPlus;

(*
  FMXPaint - engine tests for the text additions of the textplus work
  (ImgTextGeom, ImgTextWarp, ImgTextBidi and their parts in ImgTextLayer,
  ImgPsdText and ImgTextCmds):

  1. transforms keep text live: the object transform (scale, rotate,
     flip, skew with text.transform), Image Size, Canvas Size, crop and
     Rotate / Flip Image change the text's transform and draw it again;
     painted text is still resampled; PSD round trips of the transform;
  2. kerning: a fake rasterizer that reports pairs (metrics, optical,
     none, manual kerning, right-to-left pairs), the EngineData keys;
  3. warp: the mapping (identity at 0, Arc's fixed bottom corners and
     half angle, vertical orientation, the inverse for every style),
     warped rendering, editing warped text, the PSD warp descriptor and
     warp box round trip (also read by psd-tools when installed);
  4. bidi: a subset of the Unicode conformance file BidiTest.txt (text3:
     also cases with explicit embeddings, isolates and paragraph
     separators inside; the whole file when FMX_BIDI_TEST names it), right-to-left
     layout, caret positions and visual caret moves, Arabic shaping;
  5. the commands (text.transform, text.warp, text.set kerning), undo /
     redo, macro record / replay and the edit-session diff;
  6. text3: horizontal / vertical scale (layout, drawing, text.set, undo,
     .fxp and PSD round trips, also read by psd-tools); the full bidi
     algorithm (explicit embeddings, overrides, isolates, brackets,
     separators inside; BidiTest.txt with FMX_BIDI_TEST and
     BidiCharacterTest.txt with FMX_BIDI_CHAR_TEST); OpenType GPOS and
     kern table kerning (ImgOtKern) against HarfBuzz's values for fonts
     installed here (skipped when they are missing).

  Working files go to FMX_TEST_OUT (default /tmp/fxt_textplus/).
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgFile, ImgUndo, ImgMacro, ImgPsd, ImgPsdLayers,
  ImgHiBit, ImgLayers, ImgTransform, ImgEngineData, ImgTextLayer, ImgPsdText, ImgTextCmds,
  ImgTextWarp, ImgTextBidi, ImgTextGeom, ImgOtKern;

var
  Passed, Failed: Integer;
  OutDir, TestsDir: string;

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

function Near(A, B: Double; Tol: Double = 1e-3): Boolean;
begin
  Result := Abs(A - B) <= Tol;
end;

function U(const S: string): UnicodeString;
begin
  Result := TxUni(S);
end;

function W(const Codes: array of Integer): UnicodeString;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Codes) do Result := Result + WideChar(Codes[I]);
end;

function SameRaster(A, B: TRaster): Boolean;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height) and
    ((A.Width * A.Height = 0) or CompareMem(A.PixelPtr(0, 0), B.PixelPtr(0, 0), A.Width * A.Height * 4));
end;

function Style(Size: Single): TTxStyle;
begin
  Result := DefaultTxStyle;
  Result.Family := 'Arial';
  Result.Size := Size;
end;

procedure Run(D: TImgDocument; U1: TUndoStack; const Id, Params: string);
var
  P: TMacroParams;
begin
  P := TMacroParams.Create;
  try
    P.Decode(Params);
    if U1 <> nil then U1.Push(Id);
    ExecuteMacroCommand(D, Id, P);
  finally
    P.Free;
  end;
end;

function Python: string;
begin
  if FileExists('/usr/bin/python3') then Result := '/usr/bin/python3'
  else if FileExists('/usr/local/bin/python3') then Result := '/usr/local/bin/python3'
  else Result := '';
end;

(* psd-tools reads the warp and transform of the first type layer *)
procedure PsdToolsCheck(const F: string; const Args: array of string; const What: string);
var
  A: array of string;
  I: Integer;
begin
  if (Python = '') or not FileExists(TestsDir + 'TestTextPlus_xcheck.py') or
    (ExecuteProcess(Python, ['-c', 'import psd_tools']) <> 0) then
  begin
    WriteLn('SKIP: psd-tools check of ', What);
    Exit;
  end;
  SetLength(A, 2 + Length(Args));
  A[0] := TestsDir + 'TestTextPlus_xcheck.py';
  A[1] := F;
  for I := 0 to High(Args) do A[2 + I] := Args[I];
  Flush(Output);
  Check(ExecuteProcess(Python, A) = 0, 'psd-tools reads ' + What);
end;

function ActiveText(D: TImgDocument): TImgTextObject;
begin
  if D.ActiveLayer is TImgTextObject then Result := TImgTextObject(D.ActiveLayer) else Result := nil;
end;

function FirstText(D: TImgDocument): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to D.Count - 1 do
    if D[I] is TImgTextObject then
    begin
      Result := I;
      Exit;
    end;
end;

(* a document 300 x 200 with the text "Live" at (40, 80), size 30 *)
function MakeDoc: TImgDocument;
var
  T: TImgTextObject;
  S: TTxStyle;
begin
  Result := TImgDocument.Create(300, 200, MakePixel(255, 255, 255, 255));
  S := Style(30);
  S.Color := MakePixel(200, 0, 0, 255);
  T := TImgTextObject.CreateText('Text', NewPointTextModel(U('Live'), S, 40, 80));
  T.Render;
  Result.AddObject(T);
end;

(* the pixels a fresh object with the same model draws *)
function FreshRender(T: TImgTextObject; out L, Tp: Integer): TRaster;
begin
  Result := RenderTextModel(T.Model, nil, L, Tp);
end;

function MatchesFresh(T: TImgTextObject): Boolean;
var
  R: TRaster;
  L, Tp: Integer;
begin
  T.SyncPosition;
  R := FreshRender(T, L, Tp);
  try
    Result := SameRaster(R, T.Raster) and (L = T.Left) and (Tp = T.Top);
  finally
    R.Free;
  end;
end;

function ModelIs(M: TTxModel; XX, XY, YX, YY, TX, TY: Double): Boolean;
begin
  Result := Near(M.XX, XX, 1e-6) and Near(M.XY, XY, 1e-6) and Near(M.YX, YX, 1e-6) and
    Near(M.YY, YY, 1e-6) and Near(M.TX, TX, 1e-4) and Near(M.TY, TY, 1e-4);
end;

(* ====================================================================== *)
(* 1. transforms                                                           *)
(* ====================================================================== *)

procedure TestTransforms;
var
  D, D2: TImgDocument;
  T, T2: TImgTextObject;
  X: TObjTransform;
  F: string;
  R: TRaster;
  L0, T0, W0: Integer;
  C, S: Double;
begin
  (* object transform: scale about the top-left *)
  D := MakeDoc;
  try
    T := ActiveText(D);
    W0 := T.Raster.Width;
    X := IdentityTransform(40, 80);
    X.ScaleX := 2;
    X.ScaleY := 2;
    TransformObject(T, X, rqBicubic);
    T := ActiveText(D);
    Check((T <> nil) and not T.IsStale, 'transform: scaled text stays live text');
    Check(ModelIs(T.Model, 2, 0, 0, 2, 40, 80), 'transform: scale 2 doubles the transform about the pivot');
    Check(MatchesFresh(T), 'transform: the pixels are drawn from the text');
    Check(Abs(T.Raster.Width - 2 * W0) <= 4, 'transform: about twice as wide');
    Check(Near(T.Model.Runs[0].Style.Size, 30), 'transform: the font size stays (the transform scales)');
    (* rotate 90 about the pivot, through the 16-bit path too *)
    X := IdentityTransform(40, 80);
    X.Angle := 90;
    HiTransformObject(D, T, X, rqNearest);
    T := ActiveText(D);
    Check(not T.IsStale and ModelIs(T.Model, 0, 2, -2, 0, 40, 80), 'transform: rotate 90 keeps it live');
    Check(MatchesFresh(T) and (T.Raster.Height > T.Raster.Width), 'transform: rotated text drawn upright... on its side');
    (* painted text is resampled as before *)
    T.Raster[T.Raster.Width div 2, T.Raster.Height div 2] := MakePixel(0, 255, 0, 255);
    Check(T.IsStale, 'transform: painted text is stale');
    X := IdentityTransform(T.Left, T.Top);
    X.ScaleX := 0.5;
    X.ScaleY := 0.5;
    TransformObject(T, X, rqBicubic);
    Check(ModelIs(T.Model, 0, 2, -2, 0, 40, 80), 'transform: stale text keeps its model (pixels resampled)');
  finally
    D.Free;
  end;
  (* the commands *)
  D := MakeDoc;
  try
    Run(D, nil, 'object.rotate', 'angle=90');
    T := ActiveText(D);
    Check((T <> nil) and not T.IsStale and Near(T.Model.XX, 0, 1e-9) and Near(T.Model.XY, 1, 1e-9) and
      MatchesFresh(T), 'object.rotate: live');
    Run(D, nil, 'object.flip', 'direction=horizontal');
    T := ActiveText(D);
    Check(not T.IsStale and Near(T.Model.YX, 1, 1e-9) and MatchesFresh(T), 'object.flip: live, mirrored');
    Run(D, nil, 'object.transform', 'width=' + IntToStr(T.Raster.Width) + ' height=' +
      IntToStr(T.Raster.Height) + ' angle=30');
    T := ActiveText(D);
    Check(not T.IsStale and Near(T.Model.Scale, 1, 1e-6) and MatchesFresh(T), 'object.transform: 30 degrees live');
    Run(D, nil, 'object.transform', 'width=' + IntToStr(T.Raster.Width * 2) + ' height=' +
      IntToStr(T.Raster.Height));
    T := ActiveText(D);
    Check(not T.IsStale and MatchesFresh(T), 'object.transform: resize live');
    (* skew *)
    Run(D, nil, 'text.transform', 'xx=1 xy=0 yx=0.5 yy=1 tx=40 ty=80');
    T := ActiveText(D);
    Check(ModelIs(T.Model, 1, 0, 0.5, 1, 40, 80) and MatchesFresh(T), 'text.transform: skew');
  finally
    D.Free;
  end;
  (* Image Size *)
  D := MakeDoc;
  try
    Run(D, nil, 'image.size', 'width=600 height=300');
    T := ActiveText(D);
    Check((T <> nil) and not T.IsStale and ModelIs(T.Model, 2, 0, 0, 1.5, 80, 120), 'image size: scales the transform');
    Check(MatchesFresh(T), 'image size: drawn again from the text');
  finally
    D.Free;
  end;
  (* Canvas Size and crop move it *)
  D := MakeDoc;
  try
    T := ActiveText(D);
    R := TRaster.Create(0, 0);
    R.Assign(T.Raster);
    L0 := T.Left;
    T0 := T.Top;
    Run(D, nil, 'image.canvas-size', 'width=340 height=260 anchor=center');
    T := ActiveText(D);
    Check(not T.IsStale and SameRaster(R, T.Raster) and (T.Left = L0 + 20) and (T.Top = T0 + 30),
      'canvas size: moved, the same pixels');
    T.SyncPosition;
    Check(ModelIs(T.Model, 1, 0, 0, 1, 60, 110), 'canvas size: the transform follows');
    D.CropTo(IntRect(10, 5, 300, 200));
    T := ActiveText(D);
    T.SyncPosition;
    Check(not T.IsStale and SameRaster(R, T.Raster) and ModelIs(T.Model, 1, 0, 0, 1, 50, 105),
      'crop: moved, live');
    R.Free;
    (* rotate and flip the image *)
    D.RotateImage90CW;
    T := ActiveText(D);
    Check(not T.IsStale and ModelIs(T.Model, 0, 1, -1, 0, 195 - 105, 50) and MatchesFresh(T),
      'rotate image 90: the text turns with it');
    D.FlipImageVertical;
    T := ActiveText(D);
    Check(not T.IsStale and MatchesFresh(T) and Near(T.Model.XY, -1, 1e-9), 'flip image: mirrored live text');
    D.RotateImage180;
    D.RotateImage90CCW;
    T := ActiveText(D);
    Check(not T.IsStale and MatchesFresh(T), 'rotate 180 / 90 CCW: live');
  finally
    D.Free;
  end;
  (* PSD round trip of a transformed text *)
  D := MakeDoc;
  try
    T := ActiveText(D);
    C := Cos(25 * Pi / 180) * 1.5;
    S := Sin(25 * Pi / 180) * 1.5;
    Run(D, nil, 'text.transform', Format('xx=%.10f xy=%.10f yx=%.10f yy=%.10f tx=60 ty=90',
      [C, S, -S, C], FormatSettings));
    T := ActiveText(D);
    F := OutDir + 'transformed.psd';
    SaveImageFile(D, F);
    PsdToolsCheck(F, ['warpNone', '0', '0', '0', 'Hrzn', FloatToStr(C, FormatSettings), FloatToStr(S, FormatSettings),
      FloatToStr(-S, FormatSettings), FloatToStr(C, FormatSettings), '60', '90'], 'the transform');
    D2 := LoadImageFile(F);
    try
      T2 := TextObjectAt(D2, FirstText(D2));
      Check((T2 <> nil) and ModelIs(T2.Model, C, S, -S, C, 60, 90), 'psd: the transform reads back');
      if T2 <> nil then
      begin
        Check(SameRaster(T2.Raster, T.Raster), 'psd: the transformed pixels read back');
        (* scale it again after reading: the TySh gets the new transform *)
        D2.ActiveIndex := FirstText(D2);
        Run(D2, nil, 'image.size', 'width=150 height=100');
        T2 := ActiveText(D2);
        SaveImageFile(D2, OutDir + 'transformed2.psd');
      end;
    finally
      D2.Free;
    end;
    D2 := LoadImageFile(OutDir + 'transformed2.psd');
    try
      T2 := TextObjectAt(D2, FirstText(D2));
      Check((T2 <> nil) and ModelIs(T2.Model, C / 2, S / 2, -S / 2, C / 2, 30, 45),
        'psd: Image Size after reading writes the scaled transform');
    finally
      D2.Free;
    end;
  finally
    D.Free;
  end;
end;

(* ====================================================================== *)
(* 2. kerning                                                              *)
(* ====================================================================== *)

type
  TKernRasterizer = class(TTxBoxRasterizer)
  public
    Calls: Integer;
    function Kerning(const F: TTxFont; const Left, Right: UnicodeString): Single; override;
  end;

function TKernRasterizer.Kerning(const F: TTxFont; const Left, Right: UnicodeString): Single;
begin
  Inc(Calls);
  Result := 0;
  (* "AV" and "VA" tighten by 0.1 em, "To" by 0.08 em; Hebrew alef then
     bet (visual left, right) by 0.05 em *)
  if ((Left = 'A') and (Right = 'V')) or ((Left = 'V') and (Right = 'A')) then Result := -0.1 * F.Size
  else if (Left = 'T') and (Right = 'o') then Result := -0.08 * F.Size
  else if (Left = W([$05D1])) and (Right = W([$05D0])) then Result := -0.05 * F.Size;
end;

procedure TestKerning;
var
  R: TKernRasterizer;
  Box: TTxBoxRasterizer;
  M: TTxModel;
  F, F0: TTxFlow;
  S: TTxStyle;
  Root, SSD: TEdNode;
  Ty: TPsdTySh;
  B: TBytes;
  M2: TTxModel;
begin
  R := TKernRasterizer.Create;
  Box := TTxBoxRasterizer.Create;
  M := NewPointTextModel(U('AVA'), Style(100), 0, 0);
  try
    F0 := LayoutText(M, Box, 1);
    F := LayoutText(M, R, 1);
    try
      Check(Near(F.Glyphs[1].X, F0.Glyphs[1].X - 10) and Near(F.Glyphs[2].X, F0.Glyphs[2].X - 20),
        'kerning: metrics pairs move the glyphs (AV, VA: -0.1 em)');
    finally
      F.Free;
      F0.Free;
    end;
    S := M.Runs[0].Style;
    S.KernMode := tkOptical;
    M.SetStyle(0, 3, S, [sfKernMode]);
    F := LayoutText(M, R, 1);
    try
      Check(Near(F.Glyphs[2].X, 2 * 60 - 20), 'kerning: optical uses the pairs too (approximation)');
    finally
      F.Free;
    end;
    S.KernMode := tkNone;
    M.SetStyle(0, 3, S, [sfKernMode]);
    F := LayoutText(M, R, 1);
    try
      Check(Near(F.Glyphs[2].X, 120), 'kerning: "0" turns the pairs off');
    finally
      F.Free;
    end;
    (* only the first pair kerned: the second character's run has none *)
    S.KernMode := tkMetrics;
    M.SetStyle(0, 2, S, [sfKernMode]);
    F := LayoutText(M, R, 1);
    try
      Check(Near(F.Glyphs[1].X, 50) and Near(F.Glyphs[2].X, 110), 'kerning: per run');
    finally
      F.Free;
    end;
    (* manual kerning after a character *)
    S.KernMode := tkNone;
    S.Kern := 200;
    M.SetStyle(0, 1, S, [sfKernMode, sfKern]);
    F := LayoutText(M, R, 1);
    try
      Check(Near(F.Glyphs[1].X, 60 + 20), 'kerning: manual kerning 200/1000 em after the character');
    finally
      F.Free;
    end;
    (* a different size does not kern across *)
    M.Free;
    M := NewPointTextModel(U('To'), Style(100), 0, 0);
    S := Style(50);
    M.SetStyle(1, 1, S, [sfSize]);
    F := LayoutText(M, R, 1);
    try
      Check(Near(F.Glyphs[1].X, 60), 'kerning: no pair across fonts of different sizes');
    finally
      F.Free;
    end;
    (* right to left: alef bet -> visually bet (left) alef (right) *)
    M.Free;
    M := NewPointTextModel(W([$05D0, $05D1]), Style(100), 0, 0);
    F := LayoutText(M, R, 1);
    try
      Check(Near(F.Glyphs[1].X, 0) and Near(F.Glyphs[0].X, 60 - 5), 'kerning: right-to-left pair in visual order');
    finally
      F.Free;
    end;
    (* the model text and EngineData *)
    M.Free;
    M := NewPointTextModel(U('AV'), Style(20), 0, 0);
    S := M.Runs[0].Style;
    S.KernMode := tkNone;
    S.Kern := -50;
    M.SetStyle(0, 1, S, [sfKernMode, sfKern]);
    M2 := TTxModel.Create;
    try
      Check(M2.FromText(M.ToText) and M2.SameAs(M) and (M2.Runs[0].Style.Kern = -50) and
        (M2.Runs[0].Style.KernMode = tkNone) and (M2.Runs[1].Style.KernMode = tkMetrics),
        'kerning: model text round trip');
    finally
      M2.Free;
    end;
    Ty.Ok := False;
    B := PsdBuildTySh(Ty, M);
    Ty := PsdParseTySh(B, 0, Length(B));
    Root := PsdTyShEngine(Ty);
    try
      SSD := nil;
      if Root <> nil then SSD := Root.Path('EngineDict/StyleRun/RunArray/0/StyleSheet/StyleSheetData');
      Check((SSD <> nil) and not SSD.BoolOf('AutoKerning', True) and (SSD.IntOf('Kerning', 0) = -50),
        'kerning: EngineData AutoKerning false, Kerning -50');
      if Root <> nil then SSD := Root.Path('EngineDict/StyleRun/RunArray/1/StyleSheet/StyleSheetData');
      Check((SSD <> nil) and SSD.BoolOf('AutoKerning', False), 'kerning: metrics = AutoKerning true');
    finally
      Root.Free;
    end;
    Check(PsdTyShToModel(Ty, M2) and (M2.Runs[0].Style.KernMode = tkNone) and (M2.Runs[0].Style.Kern = -50) and
      (M2.Runs[1].Style.KernMode = tkMetrics), 'kerning: read back from the TySh');
    M2.Free;
  finally
    M.Free;
    R.Free;
    Box.Free;
  end;
end;

(* ====================================================================== *)
(* 3. warp                                                                 *)
(* ====================================================================== *)

function MkWarp(St: TTxWarpStyle; Bend, H, V: Double; Vert: Boolean): TTxWarp;
begin
  Result.Style := St;
  Result.Bend := Bend;
  Result.HDist := H;
  Result.VDist := V;
  Result.Vertical := Vert;
  Result.L := 0;
  Result.T := -30;
  Result.R := 200;
  Result.B := 10;
end;

procedure TestWarp;
var
  Wp: TTxWarp;
  St: TTxWarpStyle;
  X, Y, WX, WY, UX, UY, MaxErr, A, Th: Double;
  I, J: Integer;
  Ok: Boolean;
  D, D2: TImgDocument;
  T, T2: TImgTextObject;
  F: string;
  Plain: TRaster;
  Ty: TPsdTySh;
  Ofs, Len: Integer;
  K: Integer;
  V: Single;
  C: Cardinal;
  Un: TUndoStack;
  Mac: TMacro;
begin
  (* identity *)
  Wp := MkWarp(twArc, 0, 0, 0, False);
  TxWarpPoint(Wp, 37, -12, WX, WY);
  Check(Near(WX, 37) and Near(WY, -12) and not TxWarpActive(Wp), 'warp: bend 0 is the identity');
  (* Arc: bottom corners fixed, half angle = bend x 90 degrees *)
  Wp := MkWarp(twArc, 0.32, 0, 0, False);
  TxWarpPoint(Wp, 0, 10, WX, WY);
  Check(Near(WX, 0, 1e-6) and Near(WY, 10, 1e-6), 'warp: arc keeps the bottom-left corner');
  TxWarpPoint(Wp, 200, 10, WX, WY);
  Check(Near(WX, 200, 1e-6) and Near(WY, 10, 1e-6), 'warp: arc keeps the bottom-right corner');
  TxWarpPoint(Wp, 0, -30, WX, WY);
  TxWarpPoint(Wp, 0, 10, UX, UY);
  A := ArcTan2(UX - WX, UY - WY) * 180 / Pi; (* tilt of the left edge from vertical *)
  Check(Near(Abs(A), 0.32 * 90, 0.01), 'warp: arc left edge tilted by bend x 90 degrees');
  TxWarpPoint(Wp, 100, 10, WX, WY);
  Th := 0.32 * Pi / 2;
  Check(Near(WY, 10 - (100 / Sin(Th)) * (1 - Cos(Th)), 1e-6), 'warp: arc bottom edge bends up by R(1 - cos)');
  Wp := MkWarp(twArc, -0.32, 0, 0, False);
  TxWarpPoint(Wp, 200, -30, WX, WY);
  TxWarpPoint(Wp, 100, -30, UX, UY);
  Check(Near(WX, 200, 1e-6) and Near(WY, -30, 1e-6) and (UY > -30), 'warp: negative arc keeps the top corners, bends down');
  (* vertical orientation: the same map with x and y swapped *)
  Wp := MkWarp(twFlag, 0.5, 0, 0, True);
  Wp.L := -30; Wp.T := 0; Wp.R := 10; Wp.B := 200;
  TxWarpPoint(Wp, 0, 50, WX, WY);
  Wp := MkWarp(twFlag, 0.5, 0, 0, False);
  TxWarpPoint(Wp, 50, 0, UX, UY);
  Check(Near(WX, UY) and Near(WY, UX), 'warp: vertical orientation swaps the axes');
  (* flag: no change at the ends and the centre, up on the left half *)
  TxWarpPoint(Wp, 50, -10, WX, WY);
  Check(WY < -10, 'warp: flag lifts the left half');
  (* every style: the inverse finds the point back *)
  Ok := True;
  MaxErr := 0;
  for St := Succ(twNone) to High(TTxWarpStyle) do
    for K := 0 to 1 do
    begin
      Wp := MkWarp(St, 0.5 - K, 0.2, -0.1, K = 1);
      for I := 0 to 8 do
        for J := 0 to 4 do
        begin
          X := Wp.L + (Wp.R - Wp.L) * I / 8;
          Y := Wp.T + (Wp.B - Wp.T) * J / 4;
          TxWarpPoint(Wp, X, Y, WX, WY);
          UX := WX;
          UY := WY;
          if not TxUnwarpPoint(Wp, WX, WY, UX, UY) then
          begin
            Ok := False;
            WriteLn('  no inverse: ', TxWarpNames[St], ' ', X:0:1, ',', Y:0:1);
          end;
          if Max(Abs(UX - X), Abs(UY - Y)) > 0.1 then
            WriteLn('  inverse off: ', TxWarpNames[St], ' ', K, ' ', X:0:1, ',', Y:0:1, ' -> ', UX:0:2, ',', UY:0:2);
          MaxErr := Max(MaxErr, Max(Abs(UX - X), Abs(UY - Y)));
        end;
    end;
  (* within a tenth of a pixel: where a map squeezes (Inflate's corners) a
     tiny error in the result is a larger one in the source *)
  Check(Ok and (MaxErr < 0.1), 'warp: the inverse of every style (max error ' + FloatToStrF(MaxErr, ffFixed, 6, 4) + ')');
  Check((TxWarpStyleFromName('warpArcLower') = twArcLower) and (TxWarpStyleFromName('fisheye') = twFishEye) and
    (TxWarpStyleFromName('Shell Upper') = twShellUpper), 'warp: names');
  (* rendering and editing *)
  D := MakeDoc;
  Un := TUndoStack.Create(D);
  Mac := TMacro.Create;
  try
    Plain := TRaster.Create(0, 0);
    Plain.Assign(ActiveText(D).Raster);
    Run(D, Un, 'text.warp', 'style=arc bend=50 horizontal=0 vertical=0 orientation=horizontal');
    Mac.Add('text.warp', nil).Params.Decode('style=arc bend=50 horizontal=0 vertical=0 orientation=horizontal');
    T := ActiveText(D);
    Check(T.Model.Warped and (T.Model.WarpStyleId = twArc) and Near(T.Model.WarpBend, 50) and not T.IsStale,
      'text.warp: the text is warped and live');
    Check((T.Raster.Height > Plain.Height + 5) and MatchesFresh(T), 'text.warp: drawn through the warp (taller)');
    Run(D, Un, 'text.replace', 'start=0 length=-1 text="Warped text"');
    Mac.Add('text.replace', nil).Params.Decode('start=0 length=-1 text="Warped text"');
    T := ActiveText(D);
    Check((T.Model.Text = U('Warped text')) and T.Model.Warped and not T.IsStale and MatchesFresh(T),
      'text.warp: retyped text warps again');
    Run(D, Un, 'text.warp', 'style=flag bend=-40 horizontal=20 vertical=-10 orientation=vertical');
    T := ActiveText(D);
    Check((T.Model.WarpStyleId = twFlag) and T.Model.WarpVertical and Near(T.Model.WarpHDist, 20), 'text.warp: flag, vertical');
    Un.Undo;
    T := ActiveText(D);
    Check((T.Model.WarpStyleId = twArc) and not T.Model.WarpVertical, 'text.warp: undo');
    Un.Redo;
    T := ActiveText(D);
    Check(T.Model.WarpStyleId = twFlag, 'text.warp: redo');
    Run(D, nil, 'text.warp', 'style=none');
    T := ActiveText(D);
    Check(not T.Model.Warped, 'text.warp: none removes the warp');
    Run(D, nil, 'text.warp', 'style=arc bend=50');
    (* replay *)
    D2 := MakeDoc;
    try
      PlayMacro(Mac, D2);
      Check(ActiveText(D2).Model.SameAs(ActiveText(D).Model) and SameRaster(ActiveText(D2).Raster,
        ActiveText(D).Raster), 'text.warp: macro replay gives the same text and pixels');
    finally
      D2.Free;
    end;
    (* PSD round trip *)
    Run(D, nil, 'text.warp', 'style=wave bend=-35 horizontal=12 vertical=-7 orientation=vertical');
    T := ActiveText(D);
    F := OutDir + 'warped.psd';
    SaveImageFile(D, F);
    PsdToolsCheck(F, ['warpWave', '-35', '12', '-7', 'Vrtc', '1', '0', '0', '1', '40', '80'], 'the warp descriptor');
    D2 := LoadImageFile(F);
    try
      T2 := TextObjectAt(D2, FirstText(D2));
      Check((T2 <> nil) and (T2.Model.WarpStyleId = twWave) and Near(T2.Model.WarpBend, -35) and
        Near(T2.Model.WarpHDist, 12) and Near(T2.Model.WarpVDist, -7) and T2.Model.WarpVertical,
        'psd: the warp descriptor reads back');
      if T2 <> nil then
      begin
        Check(SameRaster(T2.Raster, T.Raster), 'psd: warped pixels read back');
        Check(PsdKeptTySh(T2, Ofs, Len), 'psd: TySh kept');
        Ty := PsdParseTySh(T2.PsdKeep, Ofs, Len);
        Ok := Ty.Ok and (Ty.WarpDescEnd > 0) and (Ty.WarpDescEnd + 16 <= Length(Ty.D));
        if Ok then
        begin
          C := (Cardinal(Ty.D[Ty.WarpDescEnd + 8]) shl 24) or (Cardinal(Ty.D[Ty.WarpDescEnd + 9]) shl 16) or
            (Cardinal(Ty.D[Ty.WarpDescEnd + 10]) shl 8) or Ty.D[Ty.WarpDescEnd + 11];
          Move(C, V, 4);
          Ok := V > 50; (* the right edge of "Warped text" at size 30 *)
        end;
        Check(Ok, 'psd: the warp box is written after the descriptor');
        (* edit the read text: the warp stays and is written again *)
        D2.ActiveIndex := FirstText(D2);
        Run(D2, nil, 'text.warp', 'style=arc-upper bend=25 horizontal=0 vertical=0 orientation=horizontal');
        SaveImageFile(D2, OutDir + 'warped2.psd');
      end;
    finally
      D2.Free;
    end;
    D2 := LoadImageFile(OutDir + 'warped2.psd');
    try
      T2 := TextObjectAt(D2, FirstText(D2));
      Check((T2 <> nil) and (T2.Model.WarpStyleId = twArcUpper) and Near(T2.Model.WarpBend, 25) and
        not T2.Model.WarpVertical, 'psd: a changed warp is spliced into the kept TySh');
    finally
      D2.Free;
    end;
    Plain.Free;
  finally
    Mac.Free;
    Un.Free;
    D.Free;
  end;
end;

(* ====================================================================== *)
(* 4. bidi                                                                 *)
(* ====================================================================== *)

(* from the Unicode conformance file BidiTest.txt (Unicode 18.0, the
   Unicode terms of use apply): classes; paragraph direction (0 auto,
   1 LTR, 2 RTL); levels; visual order. Every 800th passing case without
   explicit formatting classes or a paragraph separator inside. *)
{$I TestTextPlus_bidi.inc}

function ClassChar(const C: string): WideChar;
begin
  if C = 'L' then Result := 'a'
  else if C = 'R' then Result := WideChar($05D0)
  else if C = 'AL' then Result := WideChar($0627)
  else if C = 'EN' then Result := '1'
  else if C = 'ES' then Result := '+'
  else if C = 'ET' then Result := '$'
  else if C = 'AN' then Result := WideChar($0660)
  else if C = 'CS' then Result := ','
  else if C = 'NSM' then Result := WideChar($0300)
  else if C = 'BN' then Result := WideChar($00AD)
  else if C = 'B' then Result := WideChar($2029)
  else if C = 'S' then Result := #9
  else if C = 'WS' then Result := ' '
  else if C = 'ON' then Result := '!'
  (* text3: the explicit formatting characters *)
  else if C = 'LRE' then Result := WideChar($202A)
  else if C = 'RLE' then Result := WideChar($202B)
  else if C = 'PDF' then Result := WideChar($202C)
  else if C = 'LRO' then Result := WideChar($202D)
  else if C = 'RLO' then Result := WideChar($202E)
  else if C = 'LRI' then Result := WideChar($2066)
  else if C = 'RLI' then Result := WideChar($2067)
  else if C = 'FSI' then Result := WideChar($2068)
  else if C = 'PDI' then Result := WideChar($2069)
  else Result := #0;
end;

(* one case: True when the levels and the order match *)
function BidiCase(const Classes: string; Dir: Integer; const ExpLv, ExpOrd: string): Boolean;
var
  L: TStringList;
  S: UnicodeString;
  I, NV, PL: Integer;
  Lv, Lv2, PLv: TBidiLevelArray;
  Vis, Keep: TBidiIntArray;
  Cls: TBidiClassArray;
  Got, GotOrd: string;
begin
  Result := False;
  L := TStringList.Create;
  try
    L.Delimiter := ' ';
    L.StrictDelimiter := True;
    L.DelimitedText := Classes;
    S := '';
    for I := 0 to L.Count - 1 do
    begin
      if ClassChar(L[I]) = #0 then Exit;
      S := S + ClassChar(L[I]);
    end;
  finally
    L.Free;
  end;
  case Dir of
    0: PL := -1;
    1: PL := 0;
  else
    PL := 1;
  end;
  BidiResolve(S, PL, Lv, PLv);
  BidiLineLevels(S, Lv, 0, Length(S), PLv);
  BidiClasses(S, Cls);
  Got := '';
  NV := 0;
  SetLength(Lv2, Length(Lv));
  SetLength(Keep, Length(Lv));
  for I := 0 to High(Lv) do
  begin
    if I > 0 then Got := Got + ' ';
    if BidiRemovedByX9(Cls[I]) then Got := Got + 'x'
    else
    begin
      Got := Got + IntToStr(Lv[I]);
      Lv2[NV] := Lv[I];
      Keep[NV] := I;
      Inc(NV);
    end;
  end;
  SetLength(Lv2, NV);
  BidiVisualOrder(Lv2, Vis);
  GotOrd := '';
  for I := 0 to NV - 1 do
  begin
    if I > 0 then GotOrd := GotOrd + ' ';
    GotOrd := GotOrd + IntToStr(Keep[Vis[I]]);
  end;
  Result := (Got = ExpLv) and (GotOrd = ExpOrd);
  if not Result then WriteLn('  bidi: ', Classes, ' dir ', Dir, ' expected ', ExpLv, ' / ', ExpOrd, ' got ', Got, ' / ', GotOrd);
end;

procedure BidiFullFile(const FileName: string);
var
  L, F: TStringList;
  I, D, Bits, Ok, Bad: Integer;
  Ln, ExpLv, ExpOrd, Cls: string;
begin
  L := TStringList.Create;
  F := TStringList.Create;
  try
    L.LoadFromFile(FileName);
    F.Delimiter := ';';
    F.StrictDelimiter := True;
    Ok := 0;
    Bad := 0;
    for I := 0 to L.Count - 1 do
    begin
      Ln := Trim(L[I]);
      if (Ln = '') or (Ln[1] = '#') then Continue;
      if Copy(Ln, 1, 8) = '@Levels:' then
      begin
        ExpLv := Trim(Copy(Ln, 9, MaxInt));
        Continue;
      end;
      if Copy(Ln, 1, 9) = '@Reorder:' then
      begin
        ExpOrd := Trim(Copy(Ln, 10, MaxInt));
        Continue;
      end;
      F.DelimitedText := Ln;
      if F.Count < 2 then Continue;
      Cls := ' ' + Trim(F[0]) + ' ';
      Bits := StrToIntDef(Trim(F[1]), 0);
      for D := 0 to 2 do
        if (Bits and (1 shl D)) <> 0 then
        begin
          if BidiCase(Trim(F[0]), D, ExpLv, ExpOrd) then Inc(Ok) else Inc(Bad);
        end;
    end;
    WriteLn('  BidiTest.txt: ', Ok, ' cases pass, ', Bad, ' fail');
    Check((Bad = 0) and (Ok > 400000), 'bidi: every case of BidiTest.txt passes (text3: explicit formatting, separators inside)');
  finally
    L.Free;
    F.Free;
  end;
end;

(* text3: explicit embeddings, isolates, brackets and separators in the
   text-layer API *)
procedure TestBidiExplicit;
var
  Lv, PLv: TBidiLevelArray;
  PL: Integer;
  S: UnicodeString;
  Box: TTxBoxRasterizer;
  M: TTxModel;
  Fl: TTxFlow;
begin
  (* RLE a b PDF c: a, b at level 1 *)
  BidiResolve(W([$202B]) + U('ab') + W([$202C]) + U('c'), 0, Lv, PL);
  Check((Lv[1] = 2) and (Lv[2] = 2) and (Lv[4] = 0), 'bidi X2: RLE raises Latin to level 2');
  (* RLO a b PDF: overridden to R (level 1) *)
  BidiResolve(W([$202E]) + U('ab') + W([$202C]), 0, Lv, PL);
  Check((Lv[1] = 1) and (Lv[2] = 1), 'bidi X4: RLO makes Latin right to left');
  (* alef RLI? no: a LRI alef PDI b: the isolate does not affect a / b *)
  S := U('a ') + W([$2067, $05D0, $2069]) + U(' b');
  BidiResolve(S, -1, Lv, PL);
  Check((PL = 0) and (Lv[3] = 1) and (Lv[0] = 0) and (Lv[6] = 0), 'bidi X5a: RLI isolates its Hebrew');
  (* FSI then Hebrew: the paragraph level skips the isolate (P2) *)
  S := W([$2068, $05D0, $2069]) + U('abc');
  Check(BidiParagraphLevel(S) = 0, 'bidi P2: the first strong character outside isolates');
  (* N0: alef ( b ) in a RTL paragraph: the brackets take R *)
  S := W([$05D0]) + U('(b)') + W([$05D1]);
  BidiResolve(S, 1, Lv, PL);
  Check((Lv[1] = 1) and (Lv[3] = 1) and (Lv[2] = 2), 'bidi N0: brackets around Latin in Hebrew take R');
  (* N0: a ( alef ) b in LTR: brackets L since e = L is not inside but the context is L *)
  S := U('a(') + W([$05D0]) + U(')b');
  BidiResolve(S, 0, Lv, PL);
  Check((Lv[1] = 0) and (Lv[3] = 0) and (Lv[2] = 1), 'bidi N0: brackets around Hebrew in Latin text stay L');
  (* paragraph separator inside: each paragraph its own level *)
  S := W([$05D0]) + W([$2029]) + U('a');
  BidiResolve(S, -1, Lv, PLv);
  Check((PLv[0] = 1) and (PLv[2] = 0) and (Lv[1] = 1), 'bidi P1: a separator inside starts a new paragraph');
  Check(BidiMirror($2039) = $203A, 'bidi L4: mirroring table');
  Check(BidiMirror($2208) = $220B, 'bidi L4: mirroring table (Unicode data, not only brackets)');
  (* layout: alef ( b c ) bet in a right-to-left paragraph: the brackets
     stay around "bc" and are mirrored; controls take no room *)
  Box := TTxBoxRasterizer.Create;
  M := NewPointTextModel(W([$05D0]) + U('(bc)') + W([$05D1, $202B, $202C]), Style(10), 0, 0);
  Fl := LayoutText(M, Box, 1);
  try
    (* visual, left to right: bet ( b c ) alef: "(" logical 1 is drawn as ")" at the right *)
    Check((Fl.Lines[0].ParaLevel = 1) and (Fl.Glyphs[5].X < Fl.Glyphs[4].X) and (Fl.Glyphs[4].X < Fl.Glyphs[2].X) and
      (Fl.Glyphs[2].X < Fl.Glyphs[3].X) and (Fl.Glyphs[3].X < Fl.Glyphs[1].X) and (Fl.Glyphs[1].X < Fl.Glyphs[0].X),
      'bidi layout: brackets around Latin in Hebrew (N0) keep their pair');
    Check((Fl.Glyphs[1].Ch = ')') and (Fl.Glyphs[4].Ch = '('), 'bidi layout: the paired brackets are mirrored');
    Check(Near(Fl.Glyphs[6].Adv, 0) and (Fl.Glyphs[6].Ch = ''), 'bidi layout: embedding controls are invisible');
  finally
    Fl.Free;
    M.Free;
    Box.Free;
  end;
  Check(BidiDataVersion = '18.0.0', 'bidi: Unicode 18 tables');
end;

(* the code point index of UTF-16 unit U *)
function UnitToCp(const S: UnicodeString; U: Integer): Integer;
var
  I: Integer;
begin
  Result := 0;
  I := 0;
  while I < U do
  begin
    if (Ord(S[I + 1]) >= $D800) and (Ord(S[I + 1]) <= $DBFF) then Inc(I, 2) else Inc(I);
    Inc(Result);
  end;
end;

(* text3: BidiCharacterTest.txt: code points; paragraph direction (0 LTR,
   1 RTL, 2 auto); resolved paragraph level; levels; visual order *)
procedure BidiCharFile(const FileName: string);
var
  L, F, Cs: TStringList;
  I, J, Ok, Bad, Dir, PL, NV: Integer;
  S: UnicodeString;
  C: Cardinal;
  Lv, Lv2, PLv: TBidiLevelArray;
  Vis, Keep: TBidiIntArray;
  Cls: TBidiClassArray;
  Got, GotOrd: string;
begin
  L := TStringList.Create;
  F := TStringList.Create;
  Cs := TStringList.Create;
  try
    L.LoadFromFile(FileName);
    F.Delimiter := ';';
    F.StrictDelimiter := True;
    Cs.Delimiter := ' ';
    Cs.StrictDelimiter := True;
    Ok := 0;
    Bad := 0;
    for I := 0 to L.Count - 1 do
    begin
      if (L[I] = '') or (L[I][1] = '#') then Continue;
      F.DelimitedText := L[I];
      if F.Count < 5 then Continue;
      Cs.DelimitedText := Trim(F[0]);
      S := '';
      for J := 0 to Cs.Count - 1 do
      begin
        C := StrToInt('$' + Cs[J]);
        if C > $FFFF then
          S := S + WideChar($D800 + ((C - $10000) shr 10)) + WideChar($DC00 + ((C - $10000) and $3FF))
        else S := S + WideChar(C);
      end;
      Dir := StrToInt(Trim(F[1]));
      if Dir = 2 then Dir := -1;
      BidiResolve(S, Dir, Lv, PLv);
      BidiLineLevels(S, Lv, 0, Length(S), PLv);
      BidiClasses(S, Cls);
      Got := '';
      NV := 0;
      SetLength(Lv2, Length(Lv));
      SetLength(Keep, Length(Lv));
      J := 0;
      PL := -1;
      while J < Length(S) do
      begin
        if PL < 0 then PL := PLv[J];
        if Got <> '' then Got := Got + ' ';
        if BidiRemovedByX9(Cls[J]) then Got := Got + 'x'
        else
        begin
          Got := Got + IntToStr(Lv[J]);
          Lv2[NV] := Lv[J];
          Keep[NV] := J;
          Inc(NV);
        end;
        if (Ord(S[J + 1]) >= $D800) and (Ord(S[J + 1]) <= $DBFF) then Inc(J, 2) else Inc(J);
      end;
      SetLength(Lv2, NV);
      BidiVisualOrder(Lv2, Vis);
      GotOrd := '';
      for J := 0 to NV - 1 do
      begin
        if J > 0 then GotOrd := GotOrd + ' ';
        GotOrd := GotOrd + IntToStr(UnitToCp(S, Keep[Vis[J]]));
      end;
      if (Got = Trim(F[3])) and (GotOrd = Trim(F[4])) and (IntToStr(PL) = Trim(F[2])) then Inc(Ok)
      else
      begin
        Inc(Bad);
        if Bad < 20 then WriteLn('  bidi char: line ', I + 1, ' expected ', Trim(F[2]), ' / ', Trim(F[3]), ' / ',
          Trim(F[4]), ' got ', PL, ' / ', Got, ' / ', GotOrd);
      end;
    end;
    WriteLn('  BidiCharacterTest.txt: ', Ok, ' cases pass, ', Bad, ' fail');
    Check((Bad = 0) and (Ok > 90000), 'bidi: every case of BidiCharacterTest.txt passes');
  finally
    L.Free;
    F.Free;
    Cs.Free;
  end;
end;

procedure TestBidi;
var
  I, Ok, Bad: Integer;
  F: TStringList;
  M: TTxModel;
  Box: TTxBoxRasterizer;
  Fl: TTxFlow;
  X, Tp, Bt: Single;
  S, Sh: UnicodeString;
  Lv: TBidiLevelArray;
  PL, C: Integer;
  Seen: string;
begin
  (* the conformance subset *)
  F := TStringList.Create;
  try
    F.Delimiter := ';';
    F.StrictDelimiter := True;
    Ok := 0;
    Bad := 0;
    for I := 0 to High(BidiCases) do
    begin
      F.DelimitedText := BidiCases[I];
      if BidiCase(F[0], StrToInt(F[1]), F[2], F[3]) then Inc(Ok) else Inc(Bad);
    end;
    Check((Bad = 0) and (Ok = Length(BidiCases)), 'bidi: ' + IntToStr(Ok) + ' BidiTest.txt cases (levels and order)');
    (* text3 *)
    Ok := 0;
    Bad := 0;
    for I := 0 to High(BidiCasesX) do
    begin
      F.DelimitedText := BidiCasesX[I];
      if BidiCase(F[0], StrToInt(F[1]), F[2], F[3]) then Inc(Ok) else Inc(Bad);
    end;
    Check((Bad = 0) and (Ok = Length(BidiCasesX)), 'bidi: ' + IntToStr(Ok) +
      ' BidiTest.txt cases with embeddings, overrides, isolates or separators');
  finally
    F.Free;
  end;
  if (GetEnvironmentVariable('FMX_BIDI_TEST') <> '') and FileExists(GetEnvironmentVariable('FMX_BIDI_TEST')) then
    BidiFullFile(GetEnvironmentVariable('FMX_BIDI_TEST'))
  else
    WriteLn('SKIP: the whole of BidiTest.txt (set FMX_BIDI_TEST)');
  if (GetEnvironmentVariable('FMX_BIDI_CHAR_TEST') <> '') and FileExists(GetEnvironmentVariable('FMX_BIDI_CHAR_TEST')) then
    BidiCharFile(GetEnvironmentVariable('FMX_BIDI_CHAR_TEST'))
  else
    WriteLn('SKIP: the whole of BidiCharacterTest.txt (set FMX_BIDI_CHAR_TEST)');
  TestBidiExplicit;
  (* paragraph level *)
  Check((BidiParagraphLevel(U('abc ') + W([$05D0])) = 0) and (BidiParagraphLevel(U('12 ') + W([$05D0]) + U('b')) = 1) and
    (BidiParagraphLevel(U('123'), 1) = 1), 'bidi: paragraph level from the first strong character');
  BidiResolve(W([$05D0, $05D1]) + U(' 123 ') + W([$05D2]), -1, Lv, PL);
  Check((PL = 1) and (Lv[0] = 1) and (Lv[3] = 2) and (Lv[5] = 2) and (Lv[7] = 1), 'bidi: numbers in Hebrew text');
  (* layout: "ab " + alef bet gimel + " cd" *)
  Box := TTxBoxRasterizer.Create;
  M := NewPointTextModel(U('ab ') + W([$05D0, $05D1, $05D2]) + U(' cd'), Style(10), 0, 0);
  Fl := LayoutText(M, Box, 1);
  try
    (* every glyph is 6 wide except the space (3) *)
    Check(Near(Fl.Glyphs[0].X, 0) and Near(Fl.Glyphs[5].X, 15) and Near(Fl.Glyphs[4].X, 21) and
      Near(Fl.Glyphs[3].X, 27) and Near(Fl.Glyphs[7].X, 36), 'bidi layout: the Hebrew run is reversed');
    Check(Odd(Fl.Glyphs[3].Level) and not Odd(Fl.Glyphs[0].Level), 'bidi layout: levels on the glyphs');
    Fl.CaretPos(3, X, Tp, Bt);
    Check(Near(X, 33), 'bidi caret: before alef = its right edge');
    Fl.CaretPos(4, X, Tp, Bt);
    Check(Near(X, 27), 'bidi caret: before bet = right edge of bet');
    Check((Fl.HitTest(28, 0) = 4) and (Fl.HitTest(32, 0) = 3), 'bidi hit test: right-to-left run');
    (* visual moves: from after "ab " (caret 3 at x 33) to the right *)
    Check(Fl.VisualMove(3, 1) <> 3, 'bidi caret: moves right from the run start');
    Seen := '';
    C := 0;
    for I := 0 to 12 do
    begin
      Fl.CaretPos(C, X, Tp, Bt);
      Seen := Seen + IntToStr(Round(X)) + ' ';
      C := Fl.VisualMove(C, 1);
    end;
    (* at the direction change the caret is at alef's leading edge (33), as
       before the space after the run *)
    Check(Seen = '0 6 12 21 27 33 36 42 48 48 48 48 48 ', 'bidi caret: right arrow walks the screen left to right (' + Seen + ')');
  finally
    Fl.Free;
    M.Free;
  end;
  (* a right-to-left paragraph: the text starts at the right of the origin
     area and trailing spaces hang on the left *)
  M := NewPointTextModel(W([$05D0, $05D1]) + U(' ab'), Style(10), 0, 0);
  Fl := LayoutText(M, Box, 1);
  try
    Check((Fl.Lines[0].ParaLevel = 1) and Near(Fl.Glyphs[3].X, 0) and Near(Fl.Glyphs[1].X, 15) and
      Near(Fl.Glyphs[0].X, 21), 'bidi layout: right-to-left paragraph order');
    Fl.CaretPos(5, X, Tp, Bt);
    Check(Near(X, 12), 'bidi caret: end of the Latin run inside the right-to-left paragraph');
  finally
    Fl.Free;
    M.Free;
  end;
  (* mirrored brackets *)
  M := NewPointTextModel(W([$05D0]) + U('(') + W([$05D1]) + U(')'), Style(10), 0, 0);
  Fl := LayoutText(M, Box, 1);
  try
    Check((Fl.Glyphs[1].Ch = ')') and (Fl.Glyphs[3].Ch = '('), 'bidi: brackets mirrored in right-to-left text');
  finally
    Fl.Free;
    M.Free;
  end;
  Box.Free;
  (* Arabic shaping: beh yeh teh -> initial, medial, final; lam alef *)
  Sh := ArabicShape(W([$0628, $064A, $062A]));
  Check(Sh = W([$FE91, $FEF4, $FE96]), 'arabic: initial, medial, final forms');
  Sh := ArabicShape(W([$0644, $0627]));
  Check(Sh = W([$FEFB, 0]), 'arabic: lam-alef ligature');
  Sh := ArabicShape(W([$0628, $0644, $0627]));
  Check(Sh = W([$FE91, $FEFC, 0]), 'arabic: joined lam-alef takes the final form');
  Sh := ArabicShape(W([$062F, $0628]));
  Check(Sh = W([$FEA9, $FE8F]), 'arabic: dal does not join to the left');
  Sh := ArabicShape(W([$0628, $064E, $0628]));
  Check(Sh = W([$FE91, $064E, $FE90]), 'arabic: harakat are transparent');
  S := W([$0628, $0644, $0627]);
  M := NewPointTextModel(S, Style(10), 0, 0);
  Box := TTxBoxRasterizer.Create;
  Fl := LayoutText(M, Box, 1);
  try
    Check((Length(Fl.Glyphs) = 2) and (Fl.Glyphs[1].Count = 2) and (Fl.Glyphs[1].Ch = W([$FEFC])) and
      (Fl.Glyphs[1].X < Fl.Glyphs[0].X), 'arabic layout: shaped glyphs, ligature covers two characters, right to left');
    Fl.CaretPos(3, X, Tp, Bt);
    Check(Near(X, Fl.Glyphs[1].X), 'arabic caret: the end is on the left');
  finally
    Fl.Free;
    M.Free;
    Box.Free;
  end;
  (* combining marks stay with their base *)
  M := NewPointTextModel(U('e') + W([$0301]) + U('x'), Style(10), 0, 0);
  Box := TTxBoxRasterizer.Create;
  Fl := LayoutText(M, Box, 1);
  try
    Check((Length(Fl.Glyphs) = 2) and (Fl.Glyphs[0].Count = 2), 'clusters: a combining mark joins its base');
  finally
    Fl.Free;
    M.Free;
    Box.Free;
  end;
end;

(* ====================================================================== *)
(* 5. commands, edit sessions                                              *)
(* ====================================================================== *)

procedure TestCommands;
var
  D, D2: TImgDocument;
  Un: TUndoStack;
  Mac: TMacro;
  T: TImgTextObject;
  Before, After: TTxModel;
  I: Integer;
  HasWarp, HasModel: Boolean;
begin
  D := MakeDoc;
  Un := TUndoStack.Create(D);
  Mac := TMacro.Create;
  try
    Run(D, Un, 'text.set', 'kerning=none kern=40');
    Mac.Add('text.set', nil).Params.Decode('kerning=none kern=40');
    T := ActiveText(D);
    Check((T.Model.Runs[0].Style.KernMode = tkNone) and (T.Model.Runs[0].Style.Kern = 40), 'text.set: kerning');
    Run(D, Un, 'text.transform', 'xx=1.5 xy=0.2 yx=-0.2 yy=1.5 tx=50 ty=90');
    Mac.Add('text.transform', nil).Params.Decode('xx=1.5 xy=0.2 yx=-0.2 yy=1.5 tx=50 ty=90');
    T := ActiveText(D);
    Check(ModelIs(T.Model, 1.5, 0.2, -0.2, 1.5, 50, 90) and not T.IsStale, 'text.transform: sets the transform');
    Run(D, Un, 'image.size', 'width=150 height=100');
    Mac.Add('image.size', nil).Params.Decode('width=150 height=100');
    T := ActiveText(D);
    Check(ModelIs(T.Model, 0.75, 0.1, -0.1, 0.75, 25, 45), 'image.size: the text transform halves');
    Un.Undo;
    T := ActiveText(D);
    Check(ModelIs(T.Model, 1.5, 0.2, -0.2, 1.5, 50, 90) and not T.IsStale, 'undo: image size');
    Un.Undo;
    T := ActiveText(D);
    Check(ModelIs(T.Model, 1, 0, 0, 1, 40, 80), 'undo: text.transform');
    Un.Redo;
    Un.Redo;
    T := ActiveText(D);
    Check(ModelIs(T.Model, 0.75, 0.1, -0.1, 0.75, 25, 45) and MatchesFresh(T), 'redo: both');
    D2 := MakeDoc;
    try
      PlayMacro(Mac, D2);
      Check(ActiveText(D2).Model.SameAs(ActiveText(D).Model) and SameRaster(ActiveText(D2).Raster,
        ActiveText(D).Raster), 'replay: kerning, transform and image size give the same text');
    finally
      D2.Free;
    end;
    (* edit session diff with a warp and kerning change *)
    Before := ActiveText(D).Model.Clone;
    After := Before.Clone;
    try
      After.ReplaceRange(0, 0, U('Very '));
      After.SetWarp(twBulge, 30, 0, 10, False);
      Mac.Clear;
      TextEditSteps(Before, After, Mac);
      HasWarp := False;
      HasModel := False;
      for I := 0 to Mac.Count - 1 do
      begin
        if Mac[I].CommandId = TextCmdWarp then HasWarp := True;
        if Mac[I].CommandId = TextCmdModel then HasModel := True;
      end;
      Check(HasWarp and not HasModel, 'edit steps: a warp change becomes text.warp');
      PlayMacro(Mac, D);
      Check(ActiveText(D).Model.SameAs(After), 'edit steps: replaying them gives the edited model');
    finally
      Before.Free;
      After.Free;
    end;
  finally
    Mac.Free;
    Un.Free;
    D.Free;
  end;
end;

(* ====================================================================== *)
(* 6. text3: scale, OpenType kerning                                       *)
(* ====================================================================== *)

{$I TestTextPlus_kern.inc}

type
  (* the box rasterizer with a real font's tables *)
  TFileFontRasterizer = class(TTxBoxRasterizer)
  public
    FontFile: TBytes;
    function FontTable(const F: TTxFont; const Tag: string; out Data: TBytes): Boolean; override;
  end;

function TFileFontRasterizer.FontTable(const F: TTxFont; const Tag: string; out Data: TBytes): Boolean;
begin
  Result := SfntTable(FontFile, Tag, 0, Data);
end;

function ReadBytes(const F: string): TBytes;
var
  S: TFileStream;
begin
  SetLength(Result, 0);
  if not FileExists(F) then Exit;
  S := TFileStream.Create(F, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, S.Size);
    if S.Size > 0 then S.ReadBuffer(Result[0], S.Size);
  finally
    S.Free;
  end;
end;

function TableOf(const B: TBytes; const Tag: string): TBytes;
begin
  SfntTable(B, Tag, 0, Result);
end;

procedure TestOtKern;
var
  K: TOtKern;
  Fi, I, J, Bad, Ok, NZ, V: Integer;
  L: TStringList;
  B: TBytes;
  R: TFileFontRasterizer;
  M: TTxModel;
  Fl, F0: TTxFlow;
  Box: TTxBoxRasterizer;
  Kv: Single;
  Tf: TTxFont;
begin
  L := TStringList.Create;
  try
    L.Delimiter := ' ';
    L.StrictDelimiter := True;
    for Fi := 0 to High(KernFonts) do
    begin
      B := ReadBytes(KernFonts[Fi]);
      if Length(B) = 0 then
      begin
        WriteLn('SKIP: kerning of ', KernFonts[Fi], ' (not installed)');
        Continue;
      end;
      K := TOtKern.Create;
      try
        Check(K.LoadFont(B), 'opentype kern: loads ' + ExtractFileName(KernFonts[Fi]));
        Bad := 0;
        Ok := 0;
        NZ := 0;
        for I := 0 to High(KernChars) do
        begin
          L.DelimitedText := KernRows[Fi, I];
          for J := 0 to High(KernChars) do
          begin
            V := K.CharKern(KernChars[I], KernChars[J]);
            if V = StrToInt(L[J]) then Inc(Ok)
            else
            begin
              Inc(Bad);
              if Bad < 6 then WriteLn('  kern ', ExtractFileName(KernFonts[Fi]), ' ', IntToHex(KernChars[I], 4), ' ',
                IntToHex(KernChars[J], 4), ' expected ', L[J], ' got ', V);
            end;
            if StrToInt(L[J]) <> 0 then Inc(NZ);
          end;
        end;
        Check((Bad = 0) and (NZ > 20), 'opentype kern: ' + IntToStr(Ok) + ' pairs of ' + ExtractFileName(KernFonts[Fi]) +
          ' as HarfBuzz (' + IntToStr(NZ) + ' kerned)');
      finally
        K.Free;
      end;
    end;
  finally
    L.Free;
  end;
  (* the legacy kern table: DejaVu Sans has both; without GPOS it uses kern *)
  B := ReadBytes(KernFonts[0]);
  if Length(B) > 0 then
  begin
    K := TOtKern.Create;
    try
      Check(K.LoadTables(TableOf(B, 'cmap'), TableOf(B, 'head'), nil, TableOf(B, 'kern')) and not K.HasGposKern,
        'kern table: loads without GPOS');
      Check(K.CharKern(Ord('A'), Ord('V')) < 0, 'kern table: A V is kerned (' + IntToStr(K.CharKern(Ord('A'), Ord('V'))) + ')');
      V := K.CharKern(Ord('A'), Ord('V'));
      K.LoadFont(B);
      Check(V = K.CharKern(Ord('A'), Ord('V')), 'kern table: the same value as GPOS for A V in DejaVu Sans');
    finally
      K.Free;
    end;
    (* through the rasterizer callback: layout kerned in pixels *)
    R := TFileFontRasterizer.Create;
    Box := TTxBoxRasterizer.Create;
    R.FontFile := B;
    M := NewPointTextModel(U('AVA'), Style(100), 0, 0);
    try
      Tf.Family := 'Arial';
      Tf.Bold := False;
      Tf.Italic := False;
      Tf.Size := 100;
      Check(R.FontKerning(Tf, 'A', 'V', Kv) and Near(Kv, -131 * 100 / 2048, 1e-3),
        'rasterizer: FontKerning from the font tables, pixels at the size');
      Check(not Box.FontKerning(Tf, 'A', 'V', Kv), 'rasterizer: no tables, no font kerning');
      F0 := LayoutText(M, Box, 1);
      Fl := LayoutText(M, R, 1);
      try
        Check(Near(Fl.Glyphs[1].X, F0.Glyphs[1].X - 131 * 100 / 2048, 1e-3), 'layout: GPOS kerning moves V');
      finally
        Fl.Free;
        F0.Free;
      end;
    finally
      M.Free;
      R.Free;
      Box.Free;
    end;
  end;
end;

procedure TestScale;
var
  Box: TTxBoxRasterizer;
  M: TTxModel;
  Fl: TTxFlow;
  S: TTxStyle;
  D, D2: TImgDocument;
  Un: TUndoStack;
  T, T2: TImgTextObject;
  R0, R1: TRaster;
  L, Tp, W0, H0, W1, H1: Integer;
  F: string;
  M2: TTxModel;

  procedure InkSize(R: TRaster; out IW, IH: Integer);
  var
    X, Y, X0, Y0, X1, Y1: Integer;
  begin
    X0 := MaxInt; Y0 := MaxInt; X1 := -1; Y1 := -1;
    for Y := 0 to R.Height - 1 do
      for X := 0 to R.Width - 1 do
        if R.PixelPtr(X, Y)^.A >= 128 then
        begin
          X0 := Min(X0, X); X1 := Max(X1, X); Y0 := Min(Y0, Y); Y1 := Max(Y1, Y);
        end;
    IW := X1 - X0 + 1;
    IH := Y1 - Y0 + 1;
  end;

begin
  Box := TTxBoxRasterizer.Create;
  S := Style(10);
  S.HScale := 2;
  M := NewPointTextModel(U('ab'), S, 0, 0);
  Fl := LayoutText(M, Box, 1);
  try
    Check(Near(Fl.Glyphs[1].X, 12) and Near(Fl.Glyphs[1].Adv, 12), 'scale: horizontal 200 % doubles the advances');
  finally
    Fl.Free;
    M.Free;
  end;
  S := Style(10);
  S.VScale := 2;
  S.Tracking := 100;
  M := NewPointTextModel(U('ab'), S, 0, 0);
  Fl := LayoutText(M, Box, 1);
  try
    Check(Near(Fl.Glyphs[1].X, 7) and Near(Fl.Lines[0].Ascent, 15), 'scale: vertical 200 % raises the ascent, tracking unscaled');
  finally
    Fl.Free;
    M.Free;
  end;
  (* drawn: the ink of "Live" at 30 px, 150 % wide and 50 % high *)
  S := Style(30);
  M := NewPointTextModel(U('Live'), S, 40, 80);
  R0 := RenderTextModel(M, Box, L, Tp);
  S.HScale := 1.5;
  S.VScale := 0.5;
  M.SetStyle(0, 4, S, [sfHScale, sfVScale]);
  R1 := RenderTextModel(M, Box, L, Tp);
  try
    InkSize(R0, W0, H0);
    InkSize(R1, W1, H1);
    Check((Abs(W1 - W0 * 1.5) <= 2) and (Abs(H1 - H0 * 0.5) <= 1),
      'scale: drawn ink ' + IntToStr(W0) + 'x' + IntToStr(H0) + ' -> ' + IntToStr(W1) + 'x' + IntToStr(H1));
    Check(Tp + R1.Height <= 80 + 2, 'scale: glyphs stand on the baseline');
  finally
    R0.Free;
    R1.Free;
    M.Free;
  end;
  Box.Free;
  (* text.set, undo, .fxp and PSD *)
  D := MakeDoc;
  Un := TUndoStack.Create(D);
  try
    T := ActiveText(D);
    W0 := T.Raster.Width;
    Run(D, Un, 'text.set', 'start=0 length=2 hscale=1.5 vscale=0.8');
    T := ActiveText(D);
    Check(Near(T.Model.StyleAt(0).HScale, 1.5) and Near(T.Model.StyleAt(1).VScale, 0.8) and
      Near(T.Model.StyleAt(2).HScale, 1) and (T.Raster.Width > W0) and MatchesFresh(T), 'text.set: hscale / vscale on a range');
    Un.Undo;
    T := ActiveText(D);
    Check(Near(T.Model.StyleAt(0).HScale, 1) and (T.Raster.Width = W0), 'text.set scale: undo');
    Un.Redo;
    T := ActiveText(D);
    F := OutDir + 'scaled.fxp';
    SaveImageFile(D, F);
    D2 := LoadImageFile(F);
    try
      T2 := TextObjectAt(D2, FirstText(D2));
      Check((T2 <> nil) and T2.Model.SameAs(T.Model) and SameRaster(T2.Raster, T.Raster), 'fxp: scale round trip');
    finally
      D2.Free;
    end;
    F := OutDir + 'scaled.psd';
    SaveImageFile(D, F);
    D2 := LoadImageFile(F);
    try
      T2 := TextObjectAt(D2, FirstText(D2));
      Check((T2 <> nil) and Near(T2.Model.StyleAt(0).HScale, 1.5) and Near(T2.Model.StyleAt(1).VScale, 0.8) and
        Near(T2.Model.StyleAt(3).HScale, 1), 'psd: HorizontalScale / VerticalScale round trip');
      if T2 <> nil then
      begin
        M2 := T2.Model.Clone;
        try
          T2.Render;
          Check(SameRaster(T2.Raster, T.Raster), 'psd: the read scaled text draws the same');
        finally
          M2.Free;
        end;
      end;
    finally
      D2.Free;
    end;
    if (Python <> '') and (ExecuteProcess(Python, ['-c', 'import psd_tools']) = 0) then
      Check(ExecuteProcess(Python, ['-c', 'import sys;from psd_tools import PSDImage;' +
        'l=[x for x in PSDImage.open(sys.argv[1]).descendants() if x.kind=="type"][0];' +
        'r=l.engine_dict["StyleRun"]["RunArray"];' +
        's=[x["StyleSheet"]["StyleSheetData"] for x in r];' +
        'sys.exit(0 if abs(s[0]["HorizontalScale"]-1.5)<1e-3 and abs(s[0]["VerticalScale"]-0.8)<1e-3 and ' +
        'abs(s[-1].get("HorizontalScale",1)-1)<1e-3 else 1)', F]) = 0, 'psd-tools reads the scales in the EngineData')
    else WriteLn('SKIP: psd-tools check of the scales');
  finally
    Un.Free;
    D.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  OutDir := GetEnvironmentVariable('FMX_TEST_OUT');
  if OutDir = '' then OutDir := '/tmp/fxt_textplus/';
  OutDir := IncludeTrailingPathDelimiter(OutDir);
  ForceDirectories(OutDir);
  TestsDir := GetEnvironmentVariable('FMX_TESTS_DIR');
  if TestsDir <> '' then TestsDir := IncludeTrailingPathDelimiter(TestsDir);
  try
    TestTransforms;
    TestKerning;
    TestWarp;
    TestBidi;
    TestCommands;
    TestScale;
    TestOtKern;
  except
    on E: Exception do
    begin
      WriteLn('FAIL exception: ', E.ClassName, ': ', E.Message);
      Inc(Failed);
    end;
  end;
  WriteLn('TestTextPlus: ', Passed, ' passed, ', Failed, ' failed');
  if Failed > 0 then Halt(1);
end.
