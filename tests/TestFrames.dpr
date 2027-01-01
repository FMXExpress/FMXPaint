program TestFrames;

(* Tests for ImgFrames: sizes, transparency, determinism. *)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgMask, ImgFrames;

var
  Fails, Passes: Integer;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then
  begin
    Inc(Passes);
    WriteLn('PASS ', Msg);
  end
  else
  begin
    Inc(Fails);
    WriteLn('FAIL ', Msg);
  end;
end;

function SameRaster(A, B: TRaster): Boolean;
var
  I: Integer;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height);
  if not Result then Exit;
  for I := 0 to A.Width * A.Height - 1 do
    if PCardinal(@A.Data[I])^ <> PCardinal(@B.Data[I])^ then Exit(False);
end;

function SameMask(A, B: TMask): Boolean;
var
  X, Y: Integer;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height);
  if not Result then Exit;
  for Y := 0 to A.Height - 1 do
    for X := 0 to A.Width - 1 do
      if A[X, Y] <> B[X, Y] then Exit(False);
end;

function NewDoc: TImgDocument;
begin
  Result := TImgDocument.Create(200, 150, MakePixel(30, 120, 200));
end;

procedure TestRenderAll;
var
  S: TFrameStyle;
  P: TFrameParams;
  R: TRaster;
  Cut: TMask;
  L, T, Rr, B: Integer;
  Filled: Boolean;
begin
  for S := FrameStyleFirst to FrameStyleLast do
  begin
    P := DefaultFrameParams(S);
    P.Width := 20;
    Cut := TMask.Create(0, 0);
    R := RenderFrame(200, 150, P, Cut);
    try
      Check((R.Width = 200) and (R.Height = 150), FrameStyleName(S) + ': overlay size');
      Check((Cut.Width = 200) and (Cut.Height = 150), FrameStyleName(S) + ': cut size');
      Check(R[100, 75].A = 0, FrameStyleName(S) + ': centre transparent');
      Check(Cut[100, 75] = 255, FrameStyleName(S) + ': centre kept');
      FrameMargins(P, L, T, Rr, B);
      Filled := S in [fsSolidMat, fsDoubleLine, fsWood, fsBrushedMetal, fsFilmStrip,
        fsInstantPrint, fsShadowMat];
      if Filled then
      begin
        Check(R[L div 2, 75].A = 255, FrameStyleName(S) + ': left band opaque');
        Check(R[100, 150 - B div 2].A = 255, FrameStyleName(S) + ': bottom band opaque');
        Check(R[L + 2, 75].A = 0, FrameStyleName(S) + ': just inside band is clear');
      end;
    finally
      R.Free;
      Cut.Free;
    end;
  end;
end;

procedure TestCuts;
var
  P: TFrameParams;
  R: TRaster;
  Cut: TMask;
  I, Holes: Integer;
begin
  (* rounded corners: corners cut, overlay empty *)
  P := DefaultFrameParams(fsRoundedCorners);
  P.Width := 20;
  Cut := TMask.Create(0, 0);
  R := RenderFrame(200, 150, P, Cut);
  Check(Cut[0, 0] = 0, 'rounded: corner cut');
  Check(Cut[199, 149] = 0, 'rounded: far corner cut');
  Check(Cut[100, 0] = 255, 'rounded: edge middle kept');
  Check(R[0, 0].A = 0, 'rounded transparent: overlay empty at corner');
  R.Free;
  P.Transparent := False;
  R := RenderFrame(200, 150, P, Cut);
  Check(Cut[0, 0] = 255, 'rounded painted: nothing cut');
  Check(R[0, 0].A = 255, 'rounded painted: corner painted');
  R.Free;

  (* torn: outer pixels cut, paper rim present *)
  P := DefaultFrameParams(fsTornPaper);
  P.Width := 20;
  R := RenderFrame(200, 150, P, Cut);
  Check(Cut[0, 75] = 0, 'torn: outer edge cut');
  Check(Cut[25, 75] = 255, 'torn: inside kept');
  R.Free;

  (* stamp: holes along the top edge *)
  P := DefaultFrameParams(fsStampEdge);
  P.Width := 20;
  R := RenderFrame(200, 150, P, Cut);
  Holes := 0;
  for I := 0 to 199 do
    if Cut[I, 0] = 0 then Inc(Holes);
  Check((Holes > 20) and (Holes < 180), 'stamp: perforated top edge (' + IntToStr(Holes) + ')');
  Check(R[100, 19].A = 255, 'stamp: band painted');
  R.Free;

  (* spray: speckled band *)
  P := DefaultFrameParams(fsSprayEdge);
  P.Width := 20;
  R := RenderFrame(200, 150, P, Cut);
  Holes := 0;
  for I := 0 to 199 do
    if Cut[I, 10] = 0 then Inc(Holes);
  Check((Holes > 5) and (Holes < 195), 'spray: mixed row in band (' + IntToStr(Holes) + ')');
  Check(Cut[100, 0] = 0, 'spray: outer edge cut');
  R.Free;

  (* film: holes transparent when asked *)
  P := DefaultFrameParams(fsFilmStrip);
  P.Width := 20;
  P.Transparent := True;
  R := RenderFrame(200, 150, P, Cut);
  Holes := 0;
  for I := 0 to 199 do
    if Cut[I, 10] = 0 then Inc(Holes);
  Check(Holes > 20, 'film: sprocket holes cut (' + IntToStr(Holes) + ')');
  R.Free;
  Cut.Free;
end;

procedure TestDeterminism;
var
  S: TFrameStyle;
  P: TFrameParams;
  A, B: TRaster;
  CA, CB: TMask;
begin
  for S := FrameStyleFirst to FrameStyleLast do
  begin
    P := DefaultFrameParams(S);
    P.Width := 24;
    P.Seed := 42;
    CA := TMask.Create(0, 0); CB := TMask.Create(0, 0);
    A := RenderFrame(160, 120, P, CA);
    B := RenderFrame(160, 120, P, CB);
    Check(SameRaster(A, B) and SameMask(CA, CB), FrameStyleName(S) + ': same seed same result');
    A.Free; B.Free;
    if S in [fsWood, fsBrushedMetal, fsTornPaper, fsSprayEdge, fsVignette] then
    begin
      P.Seed := 43;
      A := RenderFrame(160, 120, P, CA);
      B := RenderFrame(160, 120, DefaultFrameParams(S), CB);
      P.Seed := 42;
      B.Free;
      B := RenderFrame(160, 120, P, CB);
      Check(not (SameRaster(A, B) and SameMask(CA, CB)), FrameStyleName(S) + ': other seed differs');
      B.Free;
      A.Free;
    end;
    CA.Free; CB.Free;
  end;
end;

procedure TestApply;
var
  D: TImgDocument;
  P: TFrameParams;
  O: TImgObject;
  C: TRaster;
  L, T, R, B: Integer;
begin
  D := NewDoc;
  D.AddObject('extra');
  D.ActiveIndex := 0;
  P := DefaultFrameParams(fsWood);
  P.Width := 16;
  O := ApplyFrame(D, P, False);
  Check((D.Width = 200) and (D.Height = 150), 'apply over: size unchanged');
  Check((O <> nil) and (D.Count = 3) and (D[2] = O) and (D.ActiveIndex = 2), 'apply over: new top object active');
  Check(Pos('Wood', O.Name) > 0, 'apply over: object named after style');
  D.Free;

  D := NewDoc;
  P := DefaultFrameParams(fsInstantPrint);
  P.Width := 10;
  FrameMargins(P, L, T, R, B);
  O := ApplyFrame(D, P, True);
  Check((D.Width = 200 + L + R) and (D.Height = 150 + T + B), 'expand: canvas grows by margins');
  Check(B > T * 2, 'instant print: wide bottom');
  C := TRaster.Create(0, 0);
  D.Composite(C);
  Check((C[L + 100, T + 75].B = 200) and (C[L + 100, T + 75].R = 30), 'expand: picture intact inside');
  Check(O.Raster[2, 2].A = 255, 'expand: border painted');
  C.Free;
  D.Free;

  D := NewDoc;
  P := DefaultFrameParams(fsRoundedCorners);
  P.Width := 25;
  O := ApplyFrame(D, P, False);
  Check(O = nil, 'rounded transparent: no overlay object');
  Check(D.Count = 1, 'rounded transparent: object count unchanged');
  Check(D[0].Raster[0, 0].A = 0, 'rounded transparent: background corner cleared');
  Check(D[0].Raster[100, 75].A = 255, 'rounded transparent: middle intact');
  D.Free;
end;

procedure TestPreview;
var
  Src, R: TRaster;
  P: TFrameParams;
  L, T, Rr, B: Integer;
begin
  Src := TRaster.Create(80, 60, MakePixel(10, 200, 10));
  P := ScaleFrameParams(DefaultFrameParams(fsFilmStrip), 0.25);
  Check(P.Width = 8, 'scale params');
  R := FramePreview(Src, P, True);
  FrameMargins(P, L, T, Rr, B);
  Check((R.Width = 80 + L + Rr) and (R.Height = 60 + T + B), 'preview expand size');
  Check(R[L + 40, T + 30].G = 200, 'preview keeps picture');
  R.Free;
  R := FramePreview(Src, P, False);
  Check((R.Width = 80) and (R.Height = 60), 'preview over size');
  R.Free;
  Src.Free;
end;

procedure TestEdgeMasks;
var
  M: TMask;
  D: TImgDocument;
  K: TEdgeMaskKind;
begin
  for K := emRounded to emVignette do
  begin
    M := MakeEdgeMask(120, 90, K, 15, 40, 7);
    Check((M.Width = 120) and (M.Height = 90), EdgeMaskName(K) + ': size');
    Check(M[0, 0] < 30, EdgeMaskName(K) + ': corner outside');
    Check(M[60, 45] = 255, EdgeMaskName(K) + ': centre inside');
    M.Free;
  end;
  D := NewDoc;
  ApplyEdgeMask(D, emRounded, 20, 0, 1, moIntersect);
  Check(D.HasSelection and (D.Mask[0, 0] = 0) and (D.Mask[100, 75] = 255), 'edge mask intersect on no selection');
  ApplyEdgeMask(D, emRounded, 20, 0, 1, moSubtract);
  Check(D.Mask[100, 75] = 0, 'edge mask subtract');
  MaskRect(D.Mask, IntRect(0, 0, 200, 150), moReplace);
  ApplyEdgeMask(D, emVignette, 30, 0, 1, moSubtract);
  Check((D.Mask[0, 75] = 255) and (D.Mask[100, 75] = 0), 'edge mask subtract keeps edge only');
  D.Free;
end;

begin
  Fails := 0; Passes := 0;
  TestRenderAll;
  TestCuts;
  TestDeterminism;
  TestApply;
  TestPreview;
  TestEdgeMasks;
  WriteLn(Format('%d passed, %d failed', [Passes, Fails]));
  if Fails > 0 then Halt(1);
end.
