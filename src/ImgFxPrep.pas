unit ImgFxPrep;

(*
  FMXPaint - layer effects prepared before a render is split into row bands
  (hifx16), for the 8-bit and the 16-bit compositor (ImgLayers,
  ImgLayersHi).

  An object's effects (ImgLayerFx) are computed from a shape: the object's
  own pixels, or for a group / a clipping base the composite of the group
  / the clipping group. Bands of a few rows on several threads cannot each
  compute them (the effects reach past the band, and they keep a render
  cache on the object), so before the bands start:
  - FxJobsCollect walks the document as the compositor will draw it and
    lists every object with effects that a band will draw (a "job": the
    object's unit and its clipped layers); objects inside a group or a
    clipping group whose effects are prepared are drawn while that one is
    prepared, and are not listed (except the layers of a Pass Through
    clipping base whose effects go under its clipped layers: drawn again
    in the bands, prepared after the base);
  - FxJobsRun runs the compositor's capture for each job: it draws the
    unit over the whole document (a group or a clipping group: only where
    its layers can leave pixels, which gives the same shape) up to the
    point where the effects would begin, and keeps the prepared pass
    (ImgLayerFx.LayerFxPrepare8 / 16) in Items[object index]. Jobs are
    independent (each touches only its own objects) and run at once on
    the threads of ImgHiPar; the ones below another job run after it;
  - the bands then apply the prepared passes (LayerFxApply8 / 16), which
    they only read.
  The result does not depend on the bands or on the rectangle rendered:
  a group's or a clipping base's effects come from its composite over the
  whole document, as if the document were rendered whole.

  What cannot be prepared (FxPreparable False): a clipping base with
  effects on the clipping group's composite that is a Pass Through group
  (its composite depends on the backdrop) or that has knockout layers
  around; the compositors then draw the whole document as one band, as
  before.

  The bounds helpers say how far effects reach past the layers' pixels
  (the 16-bit compositor draws a unit only inside them).

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, ImgCore, ImgHiPar, ImgLayerFx;

var
  (* False (tests): effects are not prepared, documents with effects are
     drawn as one band (groups and clipping bases with effects over the
     whole document), as before *)
  HiFxPrepare: Boolean = True;
  (* tests: objects with effects a band met unprepared (0 expected) *)
  HiFxMisses: Integer = 0;

type
  TFxPassArr = array of TLayerFxPass;
  TFxIntArr = array of Integer;
  TFxIntArrArr = array of TFxIntArr;

  TFxJobs = record
    Items: TFxPassArr;   (* by object index: the prepared effects, or nil *)
    Limit: TIntRect;     (* the rectangle of the render (styled pixels inside it) *)
    Whole: TIntRect;     (* the document *)
    (* the jobs: unit start, object, clipped units (start, top), nesting *)
    S, K, N, Nest: TFxIntArr;
    ClipS, ClipK: TFxIntArrArr;
    Count: Integer;
    Missing: Boolean;    (* a job left no prepared pass *)
    (* FxJobsRun *)
    Proc: THiBandProc;
    Owner: Pointer;      (* the compositor's context *)
    Par: TFxIntArr;
    NPar, Depth: Integer;
  end;
  PFxJobs = ^TFxJobs;

(* an object of Doc[First..Last] with active effects *)
function FxIn(Doc: TImgDocument; First, Last: Integer): Boolean;
(* layers are clipped to Doc[K] *)
function FxHasClips(Doc: TImgDocument; K: Integer): Boolean;
(* True when the effects of the group or clipping base Doc[K] can be
   prepared (see above); False when HiFxPrepare is off *)
function FxPreparable(Doc: TImgDocument; K: Integer): Boolean;
(* lists the jobs of Doc (Items sized, empty); Limit: the render's rectangle *)
procedure FxJobsCollect(Doc: TImgDocument; var J: TFxJobs; const Limit: TIntRect);
(* Proc(@J, job) for every job (J.Owner: for Proc), at once where possible;
   Missing set when a job left Items[K] nil *)
procedure FxJobsRun(var J: TFxJobs; Proc: THiBandProc; Owner: Pointer);
procedure FxJobsFree(var J: TFxJobs);

(* the adjustments' tables (some built on first use, without a lock) built
   on the calling thread, before bands on several threads apply them *)
procedure WarmAdjustments(Doc: TImgDocument);

(* ---- bounds ---- *)
(* the union of the visible layers (not groups, not adjustments) *)
function FxLayerBounds(Doc: TImgDocument; First, Last: Integer): TIntRect;
(* how far the effects of Doc[First..Last] can paint past the layers'
   pixels (nested ones add up); -1 when an object follows a vector path
   with them (its path may lie past its pixels) *)
function FxGrowIn(Doc: TImgDocument; First, Last: Integer): Integer;
(* what Doc[First..Last] leave in a buffer does not depend on the buffer's
   area (no group or clipping base with effects, no path effects) *)
function FxLocal(Doc: TImgDocument; First, Last: Integer): Boolean;
(* the part of Area where the layers of Doc[First..Last] can leave pixels,
   or Area itself when that depends on the area *)
function FxContentArea(Doc: TImgDocument; First, Last: Integer; const Area: TIntRect): TIntRect;
(* the area a job's clipping group is composited on while it is prepared *)
function FxJobArea(Doc: TImgDocument; const J: TFxJobs; Job: Integer): TIntRect;

implementation

uses
  ImgBlendOpts,
  ImgComp13; (* comp13 *)

function FxIn(Doc: TImgDocument; First, Last: Integer): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := First to Last do
    if Doc[I].Visible and LayerFxActive(Doc[I]) then
    begin
      Result := True;
      Exit;
    end;
end;

function FxHasClips(Doc: TImgDocument; K: Integer): Boolean;
var
  J: Integer;
begin
  Result := False;
  if K + 1 >= Doc.Count then Exit;
  J := K + 1;
  while (J < Doc.Count - 1) and (Doc[J].Depth > Doc[K].Depth) do Inc(J);
  Result := (Doc[J].Depth = Doc[K].Depth) and Doc[J].Clipped;
end;

function FxPreparable(Doc: TImgDocument; K: Integer): Boolean;
var
  O: TImgObject;
begin
  O := Doc[K];
  Result := HiFxPrepare;
  if not Result then Exit;
  if not FxHasClips(Doc, K) or ObjClipsSeparate(O) then Exit;
  if LayerFxClipsOver(O) then
    Result := not (O.IsGroup and RangeHasKnockout(Doc, 0, Doc.Count - 1))
  else
    Result := not ((O.IsGroup and (O.BlendMode = bmPassThrough)) or
      RangeHasKnockout(Doc, 0, Doc.Count - 1));
end;

{ ---------- the walk ---------- }

function UnitTop(Doc: TImgDocument; I, Last, Depth: Integer): Integer;
begin
  Result := I;
  while (Result < Last) and (Doc[Result].Depth > Depth) do Inc(Result);
end;

procedure AddJob(Doc: TImgDocument; var J: TFxJobs; S, K: Integer; const ClipS, ClipK: TFxIntArr;
  NClips: Integer);
var
  N: Integer;
begin
  N := J.Count;
  if N >= Length(J.S) then
  begin
    SetLength(J.S, 2 * N + 8);
    SetLength(J.K, 2 * N + 8);
    SetLength(J.N, 2 * N + 8);
    SetLength(J.Nest, 2 * N + 8);
    SetLength(J.ClipS, 2 * N + 8);
    SetLength(J.ClipK, 2 * N + 8);
  end;
  J.S[N] := S;
  J.K[N] := K;
  J.N[N] := NClips;
  J.Nest[N] := J.Depth;
  J.ClipS[N] := Copy(ClipS, 0, NClips);
  J.ClipK[N] := Copy(ClipK, 0, NClips);
  J.Count := N + 1;
end;

procedure WalkUnit(Doc: TImgDocument; var J: TFxJobs; S, K: Integer; const ClipS, ClipK: TFxIntArr;
  NClips: Integer); forward;

procedure WalkLevel(Doc: TImgDocument; var J: TFxJobs; First, Last, Depth: Integer);
var
  I, K, Q, K2, N: Integer;
  ClipS, ClipK: TFxIntArr;
begin
  I := First;
  while I <= Last do
  begin
    K := UnitTop(Doc, I, Last, Depth);
    N := 0;
    ClipS := nil;
    ClipK := nil;
    Q := K + 1;
    while Q <= Last do
    begin
      K2 := UnitTop(Doc, Q, Last, Depth);
      if not Doc[K2].Clipped then Break;
      SetLength(ClipS, N + 1);
      SetLength(ClipK, N + 1);
      ClipS[N] := Q;
      ClipK[N] := K2;
      Inc(N);
      Q := K2 + 1;
    end;
    WalkUnit(Doc, J, I, K, ClipS, ClipK, N);
    I := Q;
  end;
end;

(* as the compositors' DrawUnit draws the unit *)
procedure WalkUnit(Doc: TImgDocument; var J: TFxJobs; S, K: Integer; const ClipS, ClipK: TFxIntArr;
  NClips: Integer);
var
  O: TImgObject;
  I: Integer;
  NoClips: TFxIntArr;
begin
  O := Doc[K];
  if not O.Visible then Exit;
  NoClips := nil;
  if O.IsAdjustment and not O.IsGroup then
  begin
    (* layers clipped to an adjustment are drawn onto its colours *)
    for I := 0 to NClips - 1 do WalkUnit(Doc, J, ClipS[I], ClipK[I], NoClips, NoClips, 0);
    Exit;
  end;
  if NClips = 0 then
  begin
    if LayerFxActive(O) then AddJob(Doc, J, S, K, NoClips, NoClips, 0)
    else if O.IsGroup then WalkLevel(Doc, J, S, K - 1, O.Depth + 1);
    (* ---- comp13 ---- a Pass Through group with only outer effects: its
       layers are drawn again over the backdrop (ImgComp13; prepared after
       it, not at the same time) *)
    if PassOuterGroup(Doc, K) then
    begin
      Inc(J.Depth);
      WalkLevel(Doc, J, S, K - 1, O.Depth + 1);
      Dec(J.Depth);
    end;
    (* ---- end comp13 ---- *)
    Exit;
  end;
  if LayerFxActive(O) and not ObjClipsSeparate(O) then
  begin
    AddJob(Doc, J, S, K, ClipS, ClipK, NClips);
    (* on the clipping group's composite: the clipped layers are in it *)
    if not LayerFxClipsOver(O) then Exit;
    (* under the clipped layers, a Pass Through base: its layers are drawn
       again over the backdrop (prepared after it, not at the same time) *)
    if O.IsGroup and (O.BlendMode = bmPassThrough) then
    begin
      Inc(J.Depth);
      WalkLevel(Doc, J, S, K - 1, O.Depth + 1);
      Dec(J.Depth);
    end;
  end
  else if O.IsGroup then WalkLevel(Doc, J, S, K - 1, O.Depth + 1);
  for I := 0 to NClips - 1 do WalkUnit(Doc, J, ClipS[I], ClipK[I], NoClips, NoClips, 0);
end;

procedure FxJobsCollect(Doc: TImgDocument; var J: TFxJobs; const Limit: TIntRect);
begin
  FxJobsFree(J);
  SetLength(J.Items, Doc.Count);
  J.Limit := Limit;
  J.Whole := IntRect(0, 0, Doc.Width, Doc.Height);
  J.Count := 0;
  J.Depth := 0;
  J.Missing := False;
  WalkLevel(Doc, J, 0, Doc.Count - 1, 0);
end;

procedure ParJob(Ctx: Pointer; I: Integer);
begin
  PFxJobs(Ctx)^.Proc(Ctx, PFxJobs(Ctx)^.Par[I]);
end;

procedure FxJobsRun(var J: TFxJobs; Proc: THiBandProc; Owner: Pointer);
var
  I: Integer;
begin
  J.Proc := Proc;
  J.Owner := Owner;
  SetLength(J.Par, J.Count);
  J.NPar := 0;
  for I := 0 to J.Count - 1 do
    if J.Nest[I] = 0 then
    begin
      J.Par[J.NPar] := I;
      Inc(J.NPar);
    end;
  HiRunBands(ParJob, @J, J.NPar);
  for I := 0 to J.Count - 1 do
    if J.Nest[I] > 0 then Proc(@J, I);
  for I := 0 to J.Count - 1 do
    if J.Items[J.K[I]] = nil then J.Missing := True;
end;

procedure FxJobsFree(var J: TFxJobs);
var
  I: Integer;
begin
  for I := 0 to High(J.Items) do FreeAndNil(J.Items[I]);
  J.Items := nil;
  J.Count := 0;
end;

procedure WarmAdjustments(Doc: TImgDocument);
var
  I: Integer;
  T: TRaster;
begin
  T := TRaster.Create(1, 1);
  try
    for I := 0 to Doc.Count - 1 do
      if Doc[I].IsAdjustment and not Doc[I].IsGroup and Doc[I].Visible then
      begin
        T[0, 0] := MakePixel(128, 128, 128, 255);
        Doc[I].ApplyAdjustment(T, 0, 0, T.BoundsRect);
      end;
  finally
    T.Free;
  end;
end;

{ ---------- bounds ---------- }

function FxLayerBounds(Doc: TImgDocument; First, Last: Integer): TIntRect;
var
  I: Integer;
  O: TImgObject;
begin
  Result := IntRect(0, 0, 0, 0);
  for I := First to Last do
  begin
    O := Doc[I];
    if O.Visible and not O.IsGroup and not O.IsAdjustment and (O.Raster.Width > 0) and
      (O.Raster.Height > 0) then
    begin
      if RectIsEmpty(Result) then Result := O.DocRect
      else Result := UnionIntRect(Result, O.DocRect);
    end;
  end;
end;

function FxGrowIn(Doc: TImgDocument; First, Last: Integer): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := First to Last do
    if Doc[I].Visible and LayerFxActive(Doc[I]) then
    begin
      if Doc[I].VecShape <> nil then
      begin
        Result := -1;
        Exit;
      end;
      Inc(Result, LayerFxExtent(Doc[I]));
    end;
end;

function FxLocal(Doc: TImgDocument; First, Last: Integer): Boolean;
var
  I: Integer;
begin
  Result := FxGrowIn(Doc, First, Last) >= 0;
  if Result then
    for I := First to Last do
      if Doc[I].Visible and LayerFxActive(Doc[I]) and (Doc[I].IsGroup or FxHasClips(Doc, I)) then
      begin
        Result := False;
        Exit;
      end;
  (* ---- shapemask ---- an artboard paints its background past its layers *)
  if Result then
    for I := First to Last do
      if Doc[I].Visible and (Doc[I].Artboard <> nil) then
      begin
        Result := False;
        Exit;
      end;
  (* ---- end shapemask ---- *)
end;

function FxContentArea(Doc: TImgDocument; First, Last: Integer; const Area: TIntRect): TIntRect;
var
  G: Integer;
  B: TIntRect;
begin
  Result := Area;
  if not FxLocal(Doc, First, Last) then Exit;
  G := FxGrowIn(Doc, First, Last);
  B := FxLayerBounds(Doc, First, Last);
  if not RectIsEmpty(B) then
    Result := IntersectIntRect(Area, IntRect(B.Left - G, B.Top - G, B.Right + G, B.Bottom + G));
  if RectIsEmpty(B) or RectIsEmpty(Result) then
    Result := IntRect(Area.Left, Area.Top, Area.Left, Area.Top);
end;

function FxJobArea(Doc: TImgDocument; const J: TFxJobs; Job: Integer): TIntRect;
var
  K, N: Integer;
  O: TImgObject;
  A: TIntRect;
begin
  Result := J.Whole;
  K := J.K[Job];
  N := J.N[Job];
  if N = 0 then Exit;
  (* a clipping group leaves pixels only inside its base: the base's
     bounds, or a group's layers and how far their effects reach *)
  O := Doc[K];
  if not FxLocal(Doc, J.S[Job], K - 1) or not FxLocal(Doc, K + 1, J.ClipK[Job][N - 1]) then Exit;
  if O.IsGroup then A := FxContentArea(Doc, J.S[Job], K - 1, J.Whole)
  else A := IntersectIntRect(O.DocRect, J.Whole);
  if RectIsEmpty(A) then A := IntRect(J.Whole.Left, J.Whole.Top, J.Whole.Left, J.Whole.Top);
  Result := A;
end;

end.
