unit ImgHealMacro;

(*
  FMXPaint - Content-Aware Fill as a macro command (hiperf), so it can be
  recorded, run in a batch and used by the agent panel:

    edit.content-aware-fill  sampling = whole | around   (sampling area)
                             margin   = 1..2000          (around: distance in pixels)
                             adapt    = true | false     (colour adaptation)
                             seed     = 0..2147483647    (random seed; the same seed, the same fill)

  It fills the selection on the active object (ImgHeal.ContentAwareFill);
  in a 16-bit document the fill is computed and written at 16 bits
  (ImgHiHeal.HiContentAwareFill), the proxy rounded from it.

  The Edit > Content-Aware Fill dialog computes the fill on a worker thread
  with a preview, then runs this command; CafOfferResult hands it the result
  so that the command does not compute it a second time. The result is
  used only for the same document, object, pixels, selection and options.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgFilters, ImgHeal, ImgHiBit, ImgHiPaint, ImgHiHeal, ImgMacro;

const
  CafCommandId = 'edit.content-aware-fill';

(* the command's parameters for Opt, and back *)
function CafParams(const Opt: TContentFillOptions): TMacroParams;
function CafOptions(P: TMacroParams): TContentFillOptions;
(* A result computed ahead for the active object Obj of Doc with Opt: R is
   the filled 8-bit raster, Hi the filled 16-bit one (nil in an 8-bit
   document). Takes ownership of both. The next run of the command on the
   same pixels, selection and options uses it. *)
procedure CafOfferResult(Doc: TImgDocument; Obj: TImgObject; const Opt: TContentFillOptions;
  R: TRaster; Hi: TRaster16);
(* drops an offered result (tests) *)
procedure CafDropOffer;
(* the number of times the command used an offered result (tests) *)
function CafOffersUsed: Integer;

implementation

type
  TCafOffer = record
    Doc: TImgDocument;
    Obj: TImgObject;
    Opt: TContentFillOptions;
    Key: Cardinal;
    R: TRaster;
    Hi: TRaster16;
  end;

  (* TFilterProgress -> THealProgress *)
  TProgressBridge = class
  public
    P: TFilterProgress;
    function Step(Percent: Integer): Boolean;
  end;

var
  GOffer: TCafOffer;
  GUsed: Integer;

function TProgressBridge.Step(Percent: Integer): Boolean;
begin
  if Assigned(P) then P(Percent);
  Result := True;
end;

const
  SampNames: array[TFillSampling] of string = ('whole', 'around');

function CafParams(const Opt: TContentFillOptions): TMacroParams;
begin
  Result := TMacroParams.Create;
  Result.SetStr('sampling', SampNames[Opt.Sampling]);
  Result.SetInt('margin', Opt.Margin);
  Result.SetBool('adapt', Opt.ColorAdapt);
  Result.SetInt('seed', Integer(Opt.Seed and $7FFFFFFF));
end;

function CafOptions(P: TMacroParams): TContentFillOptions;
begin
  Result := DefaultContentFillOptions;
  if P = nil then Exit;
  if P.Str('sampling', 'whole') = 'around' then Result.Sampling := fsAroundSelection
  else Result.Sampling := fsWholeImage;
  Result.Margin := P.Int('margin', Result.Margin);
  Result.ColorAdapt := P.Bool('adapt', Result.ColorAdapt);
  Result.Seed := Cardinal(P.Int('seed', Integer(Result.Seed)));
end;

(* FNV-1a over the object's pixels (both depths) and the selection *)
function StateKey(Doc: TImgDocument; Obj: TImgObject): Cardinal;
var
  H: Cardinal;
  I, N: Integer;
  B: PByte;

  procedure Feed(P: PByte; Count: Int64);
  var
    K: Int64;
  begin
    for K := 0 to Count - 1 do
    begin
      H := (H xor P^) * 16777619;
      Inc(P);
    end;
  end;

begin
  H := 2166136261;
  N := Obj.Raster.Width * Obj.Raster.Height;
  if N > 0 then Feed(PByte(Obj.Raster.PixelPtr(0, 0)), Int64(N) * SizeOf(TPixel));
  if (Obj.Hi <> nil) and (Obj.Hi.DataBytes > 0) then Feed(PByte(Obj.Hi.DataPtr), Obj.Hi.DataBytes);
  for I := 0 to Doc.Mask.Height - 1 do
  begin
    B := Doc.Mask.RowPtr(I);
    Feed(B, Doc.Mask.Width);
  end;
  H := (H xor Cardinal(Obj.Left)) * 16777619;
  H := (H xor Cardinal(Obj.Top)) * 16777619;
  Result := H;
end;

procedure CafDropOffer;
begin
  FreeAndNil(GOffer.R);
  FreeAndNil(GOffer.Hi);
  GOffer.Doc := nil;
  GOffer.Obj := nil;
end;

procedure CafOfferResult(Doc: TImgDocument; Obj: TImgObject; const Opt: TContentFillOptions;
  R: TRaster; Hi: TRaster16);
begin
  CafDropOffer;
  GOffer.Doc := Doc;
  GOffer.Obj := Obj;
  GOffer.Opt := Opt;
  GOffer.Key := StateKey(Doc, Obj);
  GOffer.R := R;
  GOffer.Hi := Hi;
end;

function CafOffersUsed: Integer;
begin
  Result := GUsed;
end;

function SameOpt(const A, B: TContentFillOptions): Boolean;
begin
  Result := (A.Sampling = B.Sampling) and (A.ColorAdapt = B.ColorAdapt) and (A.Seed = B.Seed) and
    ((A.Sampling = fsWholeImage) or (A.Margin = B.Margin));
end;

procedure ExecContentAwareFill(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams;
  Ctx: TMacroContext);
var
  Opt: TContentFillOptions;
  Obj: TImgObject;
  R: TRaster;
  Hi, T: TRaster16;
  Br: TProgressBridge;
  Ok: Boolean;
begin
  Opt := CafOptions(P);
  Obj := Doc.Active;
  if Obj = nil then raise EMacroError.Create('There is no active object');
  if Obj.Locked then raise EMacroError.Create('The active object is locked');
  if not Obj.Visible then raise EMacroError.Create('The active object is hidden');
  if not Doc.HasSelection then raise EMacroError.Create('Content-Aware Fill: select the area to fill first');
  T := HiPaintTargetRaster(Doc, Obj); (* 16-bit document: the object's 16 bits, synced *)
  (* a result computed ahead for exactly this state *)
  if (GOffer.R <> nil) and (GOffer.Doc = Doc) and (GOffer.Obj = Obj) and SameOpt(GOffer.Opt, Opt) and
    ((GOffer.Hi <> nil) = (T <> nil)) and (GOffer.R.Width = Obj.Raster.Width) and
    (GOffer.R.Height = Obj.Raster.Height) and (GOffer.Key = StateKey(Doc, Obj)) then
  begin
    Obj.Raster.Assign(GOffer.R);
    if (T <> nil) and (GOffer.Hi <> nil) then T.Assign(GOffer.Hi);
    Inc(GUsed);
    CafDropOffer;
    Exit;
  end;
  CafDropOffer;
  R := Obj.Raster.Clone;
  Hi := nil;
  Br := TProgressBridge.Create;
  try
    if Ctx <> nil then Br.P := Ctx.Progress;
    if T <> nil then
    begin
      Hi := T.Clone;
      Ok := HiContentAwareFill(R, Hi, Doc.Mask, Obj.Left, Obj.Top, Opt, Br.Step);
    end
    else
      Ok := ContentAwareFill(R, Doc.Mask, Obj.Left, Obj.Top, Opt, Br.Step);
    if not Ok then raise EMacroError.Create('Content-Aware Fill: there is nothing to sample from');
    Obj.Raster.Assign(R);
    if (T <> nil) and (Hi <> nil) then T.Assign(Hi);
  finally
    Br.Free;
    R.Free;
    Hi.Free;
  end;
end;

procedure RegisterCaf;
begin
  RegisterMacroCommand(CafCommandId, 'Content-Aware Fill', 'Edit',
    [MPStr('sampling', 'Sampling area', 'whole', 'whole|around'),
     MPInt('margin', 'Margin (pixels)', 100, 8, 2000),
     MPBool('adapt', 'Colour adaptation', True),
     MPInt('seed', 'Seed', 1, 0, MaxInt)], ExecContentAwareFill);
end;

initialization
  GOffer.R := nil;
  GOffer.Hi := nil;
  RegisterCaf;

finalization
  CafDropOffer;

end.
