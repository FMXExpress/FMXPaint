program TestAi;

(*
  FMXPaint - AI engine tests (console): JSON, model presets, OpenAPI schema
  -> parameter forms, estimates, result placement (8/16-bit, selection,
  ICC, undo), the ai.run macro command, a batch "remove background from a
  folder" job and the Replicate client state machine against a fake
  transport (success, official endpoint, failure, cancel, 429, timeout,
  expired output, Files API upload, 402/422 errors, version fallback).
  Build (from the repository root):
    fpc -Mdelphi -O2 -Fusrc -Fisrc -Futests tests/TestAi.dpr
  Run from the repository root (reads tests/fixtures/ai and src/ImgAiPresets.json),
  or pass the root as the first argument. Exit code 1 when any check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, Contnrs, ImgCore, ImgJson, ImgMacro, ImgUndo, ImgHiBit,
  ImgIcc, ImgPng, ImgFile, ImgBatch, ImgAi, ImgAiReplicate, AiFakeTransport;

var
  Passed, Failed: Integer;
  Root, Tmp: string;
  Fake: TFakeTransport;
  Rep: TReplicateProvider;

procedure Check(Cond: Boolean; const Name: string);
begin
  if Cond then
    Inc(Passed)
  else
  begin
    Inc(Failed);
    WriteLn('FAIL: ', Name);
  end;
end;

function ReadFile(const FN: string): string;
var
  L: TStringList;
begin
  L := TStringList.Create;
  try
    L.LoadFromFile(FN);
    Result := L.Text;
  finally
    L.Free;
  end;
end;

function Fixture(const Name: string): string;
begin
  Result := ReadFile(Root + 'tests' + PathDelim + 'fixtures' + PathDelim + 'ai' + PathDelim + Name);
end;

function FixtureJson(const Name: string): TJsonNode;
begin
  Result := JsonParse(Fixture(Name));
end;

(* ---------------------------------------------------------------- *)
(* fake provider: returns a prepared result                          *)
(* ---------------------------------------------------------------- *)

type
  TFakeProvider = class(TAiProvider)
  public
    Calls: Integer;
    LastW, LastH: Integer;
    LastHasMask: Boolean;
    LastImage: TRaster;
    MakeResult: function(Req: TAiRequest): TAiResult;
    destructor Destroy; override;
    function Name: string; override;
    function Run(Req: TAiRequest; Job: TAiJob): TAiResult; override;
  end;

destructor TFakeProvider.Destroy;
begin
  LastImage.Free;
  inherited;
end;

function TFakeProvider.Name: string;
begin
  Result := 'fake';
end;

function TFakeProvider.Run(Req: TAiRequest; Job: TAiJob): TAiResult;
begin
  Inc(Calls);
  LastW := Req.Image.Width;
  LastH := Req.Image.Height;
  LastHasMask := Req.Mask <> nil;
  FreeAndNil(LastImage);
  LastImage := Req.Image.Clone;
  Result := MakeResult(Req);
end;

var
  FP: TFakeProvider;

(* a cut-out: alpha 0 in the left half, 255 in the right half, colours kept *)
function CutoutResult(Req: TAiRequest): TAiResult;
var
  R: TRaster;
  X, Y: Integer;
  P: TPixel;
begin
  R := Req.Image.Clone;
  for Y := 0 to R.Height - 1 do
    for X := 0 to R.Width - 1 do
    begin
      P := R[X, Y];
      if X < R.Width div 2 then P.A := 0 else P.A := 255;
      R[X, Y] := P;
    end;
  Result := TAiResult.Create;
  Result.AddImage(R);
end;

(* a grey matte image: value = x * 4 *)
function MatteResult(Req: TAiRequest): TAiResult;
var
  R: TRaster;
  X, Y: Integer;
begin
  R := TRaster.Create(Req.Image.Width, Req.Image.Height);
  for Y := 0 to R.Height - 1 do
    for X := 0 to R.Width - 1 do
      R[X, Y] := MakePixel(Min(255, X * 4), Min(255, X * 4), Min(255, X * 4), 255);
  Result := TAiResult.Create;
  Result.AddImage(R);
end;

(* an image: inverted colours *)
function InvertResult(Req: TAiRequest): TAiResult;
var
  R: TRaster;
  X, Y: Integer;
  P: TPixel;
begin
  R := Req.Image.Clone;
  for Y := 0 to R.Height - 1 do
    for X := 0 to R.Width - 1 do
    begin
      P := R[X, Y];
      R[X, Y] := MakePixel(255 - P.R, 255 - P.G, 255 - P.B, 255);
    end;
  Result := TAiResult.Create;
  Result.AddImage(R);
end;

(* 2x upscale: nearest neighbour *)
function Upscale2Result(Req: TAiRequest): TAiResult;
var
  R: TRaster;
  X, Y: Integer;
begin
  R := TRaster.Create(Req.Image.Width * 2, Req.Image.Height * 2);
  for Y := 0 to R.Height - 1 do
    for X := 0 to R.Width - 1 do
      R[X, Y] := Req.Image[X div 2, Y div 2];
  Result := TAiResult.Create;
  Result.AddImage(R);
end;

(* the image unchanged (ICC round trip) *)
function SameResult(Req: TAiRequest): TAiResult;
begin
  Result := TAiResult.Create;
  Result.AddImage(Req.Image.Clone);
end;

function FakeModel(const Id: string; Output: TAiOutputKind; Placement: TAiPlacement): TAiModel;
var
  P: TAiParam;
begin
  Result := TAiModel.Create;
  Result.Id := Id;
  Result.Name := 'Fake ' + Id;
  Result.Provider := 'fake';
  Result.ModelRef := 'test/' + Id;
  Result.Output := Output;
  Result.Placement := Placement;
  FillChar(P, SizeOf(P), 0);
  P.Name := 'image';
  P.Kind := akImage;
  P.Source := isImage;
  Result.AddParam(P);
  P.Name := 'mask';
  P.Kind := akImage;
  P.Source := isSelection;
  Result.AddParam(P);
  P.Name := 'strength';
  P.Kind := akNumber;
  P.Source := isNone;
  P.Default := '0.5';
  P.HasMin := True;
  P.MinValue := 0;
  P.HasMax := True;
  P.MaxValue := 1;
  Result.AddParam(P);
  AiModels.Add(Result);
end;

function MakeDoc(W, H: Integer): TImgDocument;
var
  X, Y: Integer;
begin
  Result := TImgDocument.Create(W, H, clWhitePx);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      Result[0].Raster[X, Y] := MakePixel((X * 7) and 255, (Y * 5) and 255, (X * Y) and 255);
end;

(* layer mask value of Doc[Idx] at object pixel X, Y; -1 = no mask *)
function MaskVal(Doc: TImgDocument; Idx, X, Y: Integer): Integer;
begin
  if Doc[Idx].LayerMask = nil then Result := -1
  else Result := Doc[Idx].LayerMask.ValueAt(Doc[Idx].Left + X, Doc[Idx].Top + Y);
end;

(* ---------------------------------------------------------------- *)
(* JSON                                                              *)
(* ---------------------------------------------------------------- *)

procedure TestJson;
var
  J, K: TJsonNode;
  B: TBytes;
  I: Integer;
  S: string;
begin
  J := JsonParse('{"a": 1, "b": [true, false, null, -2.5e3], "c": {"d": "x\"y\\z\n\u00e9\ud83d\ude00"}, "a": 7}');
  try
    Check(J.GetInt('a') = 7, 'json: duplicate key, last wins');
    Check(J.Find('b').Count = 4, 'json: array count');
    Check(J.Find('b')[0].Bool and not J.Find('b')[1].Bool, 'json: bools');
    Check(J.Find('b')[2].IsNull, 'json: null');
    Check(J.Find('b')[3].Num = -2500, 'json: exponent number');
    S := J.FindPath('c.d').Str;
    Check(Copy(S, 1, 6) = 'x"y\z' + #10, 'json: escapes');
    Check(Utf8Bytes(S)[6] = $C3, 'json: \u00e9 -> UTF-8');
    Check(Length(Utf8Bytes(S)) = 6 + 2 + 4, 'json: surrogate pair -> 4 UTF-8 bytes');
    K := JsonParse(J.ToJson);
    try
      Check(K.ToJson = J.ToJson, 'json: write/read round trip');
    finally
      K.Free;
    end;
  finally
    J.Free;
  end;
  Check(JsonTryParse('{"a":}') = nil, 'json: bad input rejected');
  Check(JsonTryParse('[1,2') = nil, 'json: unterminated rejected');
  Check(JsonTryParse('{"a":1} x') = nil, 'json: trailing text rejected');
  Check(JsonNumStr(0.1) = '0.1', 'json: 0.1 written short');
  Check(JsonNumStr(3) = '3', 'json: integer written plain');
  SetLength(B, 256);
  for I := 0 to 255 do B[I] := I;
  S := B64Encode(B);
  Check(Length(B64Decode(S)) = 256, 'base64: length');
  Check(B64Decode(S)[200] = 200, 'base64: content');
  Check(B64Encode(Utf8Bytes('Ma')) = 'TWE=', 'base64: padding');
  Check(Utf8String(B64Decode('TWFu')) = 'Man', 'base64: decode');
end;

(* ---------------------------------------------------------------- *)
(* presets                                                           *)
(* ---------------------------------------------------------------- *)

function IsHex64(const S: string): Boolean;
var
  I: Integer;
begin
  Result := Length(S) = 64;
  if Result then
    for I := 1 to 64 do
      if not CharInSet(S[I], ['0'..'9', 'a'..'f']) then Exit(False);
end;

procedure TestPresets;
var
  L, L2: TAiModelList;
  M: TAiModel;
  I: Integer;
  S, User: string;
  Ok: Boolean;
begin
  L := TAiModelList.Create;
  L2 := TAiModelList.Create;
  try
    L.LoadFromText(AiDefaultPresetsText, False, True);
    Check(L.Count = 13, 'presets: 13 shipped models');
    (* the .inc is generated from the .json *)
    L2.LoadFromText(ReadFile(Root + 'src' + PathDelim + 'ImgAiPresets.json'));
    Check(L2.SaveToText = L.SaveToText, 'presets: ImgAiPresets.inc matches ImgAiPresets.json');
    Ok := True;
    for I := 0 to L.Count - 1 do
    begin
      M := L[I];
      if (M.Id = '') or (M.Name = '') or (Length(M.Params) = 0) then Ok := False;
      if M.Provider = 'replicate' then
      begin
        if Pos('/', M.ModelRef) = 0 then Ok := False;
        if (not M.Official) and not IsHex64(M.Version) then Ok := False;
        if M.PriceKind = pkUnknown then Ok := False;
        if M.FirstImageParam < 0 then Ok := False;
      end
      else if M.Provider <> 'onnx' then Ok := False;
    end;
    Check(Ok, 'presets: every model complete (ref, version or official, price, image input)');
    M := L.Find('upscale');
    Check((M <> nil) and (M.ModelRef = 'philz1337x/crystal-upscaler') and M.Official and
      (M.ScaleParam = 'scale_factor') and (M.Output = aoResized) and (M.Placement = apNewDocument),
      'presets: upscale = crystal-upscaler, new image');
    M := L.Find('enhance-upscale');
    Check((M <> nil) and (M.ModelRef = 'philz1337x/clarity-pro-upscaler') and
      (M.PriceKind = pkPerMegapixel) and (M.Params[M.ParamIndex('scale_factor')].Kind = akEnum) and
      (M.Params[M.ParamIndex('scale_factor')].ValueType = akInteger),
      'presets: enhance = clarity-pro-upscaler, integer enum scale');
    Check(M.Name = 'Enhance & Upscale', 'presets: name with ampersand');
    M := L.Find('generative-fill');
    Check((M <> nil) and M.HasSelectionInput and (M.Params[M.ParamIndex('prompt')].Kind = akText) and
      M.Params[M.ParamIndex('prompt')].Required, 'presets: fill sends the selection and a prompt');
    M := L.Find('remove-bg-fast');
    Check((M <> nil) and (M.Output = aoCutout) and (M.Placement = apObjectMask) and
      M.Params[M.ParamIndex('format')].Hidden, 'presets: fast removal = cut-out applied as alpha');
    M := L.Find('local-remove-bg');
    Check((M <> nil) and (M.Provider = 'onnx') and (M.OnnxSize = 320) and
      (Abs(M.OnnxStd[2] - 0.225) < 1e-6) and (M.OnnxPost = 'clip-minmax'), 'presets: onnx u2net');
    (* save / load round trip *)
    S := L.SaveToText;
    L2.LoadFromText(S);
    Check(L2.SaveToText = S, 'presets: save/load round trip');
    (* user file: override one, add one *)
    User := '{"models":[{"id":"remove-bg-fast","name":"My fast removal","provider":"replicate",' +
      '"model":"851-labs/background-remover","version":"' + L.Find('remove-bg-fast').Version + '",' +
      '"output":"cutout","placement":"mask","inputs":[{"name":"image","kind":"image"}]},' +
      '{"id":"mine","name":"Mine","model":"me/mine","official":true,"inputs":[{"name":"image","kind":"image"},' +
      '{"name":"level","kind":"enum","choices":["a","b"],"default":"b"}]}]}';
    L.LoadFromText(User, True, False);
    Check(L.Count = 14, 'presets: user file adds a model');
    Check(L.Find('remove-bg-fast').Name = 'My fast removal', 'presets: user file overrides by id');
    Check(not L.Find('mine').BuiltIn and L.Find('upscale').BuiltIn, 'presets: built-in flag');
    Check(L.Find('mine').Params[1].Choices = 'a|b', 'presets: choices');
    L2.LoadFromText(L.SaveToText(True));
    Check(L2.Count = 2, 'presets: save only the user''s models');
  finally
    L.Free;
    L2.Free;
  end;
  try
    L := TAiModelList.Create;
    try
      L.LoadFromText('{"models":[{"name":"no id"}]}');
    finally
      L.Free;
    end;
    Check(False, 'presets: missing id rejected');
  except
    on E: EAiError do Check(True, 'presets: missing id rejected');
  end;
end;

(* ---------------------------------------------------------------- *)
(* OpenAPI schema -> parameters                                      *)
(* ---------------------------------------------------------------- *)

function ModelFromFixture(const FN, Ref: string): TAiModel;
var
  J: TJsonNode;
begin
  J := FixtureJson(FN);
  try
    Result := AiModelFromReplicate(Ref, '', J);
  finally
    J.Free;
  end;
end;

procedure TestOpenApi;
var
  M: TAiModel;
  I: Integer;
  V: TStringList;
begin
  M := ModelFromFixture('model_851-labs__background-remover.json', '851-labs/background-remover');
  try
    Check(Length(M.Params) = 5, 'openapi bg: 5 inputs');
    Check((M.Params[0].Name = 'image') and (M.Params[0].Kind = akImage) and
      (M.Params[0].Source = isImage) and M.Params[0].Required, 'openapi bg: image first (x-order)');
    I := M.ParamIndex('threshold');
    Check((I = 1) and (M.Params[I].Kind = akNumber) and (M.Params[I].Default = '0'), 'openapi bg: threshold number');
    I := M.ParamIndex('reverse');
    Check((M.Params[I].Kind = akBool) and (M.Params[I].Default = 'false'), 'openapi bg: reverse bool');
    Check(M.Params[M.ParamIndex('format')].Kind = akString, 'openapi bg: format string');
    Check((M.Output = aoCutout) and (M.Placement = apObjectMask), 'openapi bg: guessed cut-out / alpha');
    Check(IsHex64(M.Version) and (M.ModelRef = '851-labs/background-remover'), 'openapi bg: version + ref');
    Check(M.Id = '851-labs-background-remover', 'openapi bg: id slug');
  finally
    M.Free;
  end;
  M := ModelFromFixture('model_black-forest-labs__flux-fill-pro.json', 'black-forest-labs/flux-fill-pro');
  try
    I := M.ParamIndex('prompt');
    Check((I = 0) and (M.Params[I].Kind = akText) and M.Params[I].Required, 'openapi fill: prompt required text');
    I := M.ParamIndex('mask');
    Check((M.Params[I].Kind = akImage) and (M.Params[I].Source = isSelection), 'openapi fill: mask = selection');
    I := M.ParamIndex('outpaint');
    Check((M.Params[I].Kind = akEnum) and (Pos('Zoom out 2x', M.Params[I].Choices) > 0) and
      (M.Params[I].Default = 'None'), 'openapi fill: outpaint enum');
    I := M.ParamIndex('steps');
    Check((M.Params[I].Kind = akInteger) and M.Params[I].HasMin and (M.Params[I].MinValue = 15) and
      (M.Params[I].MaxValue = 50) and (M.Params[I].Default = '50'), 'openapi fill: steps range');
    I := M.ParamIndex('seed');
    Check((M.Params[I].Kind = akInteger) and (M.Params[I].Default = ''), 'openapi fill: seed optional');
    Check((M.ParamIndex('output_format') >= 0) and
      (M.Params[M.ParamIndex('output_format')].Choices = 'jpg|png'), 'openapi fill: output_format enum');
    Check((M.Output = aoImage) and (M.Placement = apNewObject), 'openapi fill: image / new object');
  finally
    M.Free;
  end;
  M := ModelFromFixture('model_philz1337x__clarity-pro-upscaler.json', 'philz1337x/clarity-pro-upscaler');
  try
    I := M.ParamIndex('scale_factor');
    Check((M.Params[I].Kind = akEnum) and (M.Params[I].ValueType = akInteger) and
      (M.Params[I].Choices = '2|4|8|16') and (M.Params[I].Default = '2'), 'openapi clarity: integer enum');
    I := M.ParamIndex('creativity');
    Check((M.Params[I].MinValue = -10) and (M.Params[I].MaxValue = 10), 'openapi clarity: creativity range');
    Check((M.ScaleParam = 'scale_factor') and (M.Output = aoResized) and (M.Placement = apNewDocument),
      'openapi clarity: upscaler guessed');
  finally
    M.Free;
  end;
  (* the API's non-dereferenced form: allOf + $ref *)
  M := ModelFromFixture('model_clarity_refform.json', 'philz1337x/clarity-pro-upscaler');
  try
    I := M.ParamIndex('scale_factor');
    Check((I >= 0) and (M.Params[I].Kind = akEnum) and (M.Params[I].Choices = '2|4|8|16') and
      (M.Params[I].Default = '2') and (M.Params[I].ValueType = akInteger), 'openapi: $ref enum resolved');
    I := M.ParamIndex('output_format');
    Check((M.Params[I].Kind = akEnum) and (M.Params[I].Choices = 'png|jpg'), 'openapi: $ref string enum');
  finally
    M.Free;
  end;
  M := ModelFromFixture('model_philz1337x__crystal-upscaler.json', 'philz1337x/crystal-upscaler');
  try
    I := M.ParamIndex('scale_factor');
    Check((M.Params[I].Kind = akNumber) and (M.Params[I].Default = '2'), 'openapi crystal: number scale');
  finally
    M.Free;
  end;
  M := ModelFromFixture('model_chenxwh__depth-anything-v2.json', 'chenxwh/depth-anything-v2');
  try
    Check((M.OutputKey = 'grey_depth') and (M.Output = aoMap), 'openapi depth: object output, grey key, map');
    Check(M.Params[M.ParamIndex('model_size')].Choices = 'Small|Base|Large', 'openapi depth: enum');
  finally
    M.Free;
  end;
  M := ModelFromFixture('model_google__nano-banana.json', 'google/nano-banana');
  try
    I := M.ParamIndex('image_input');
    Check((M.Params[I].Kind = akImageList) and (M.Params[I].Source = isImage), 'openapi nano: image list');
    Check(M.Params[M.ParamIndex('prompt')].Required, 'openapi nano: prompt required');
  finally
    M.Free;
  end;
  M := ModelFromFixture('model_sczhou__codeformer.json', 'sczhou/codeformer');
  try
    V := TStringList.Create;
    try
      Check(AiValidateValues(M, V) = '', 'values: defaults are valid');
      V.Values['codeformer_fidelity'] := '1.5';
      Check(Pos('at most 1', AiValidateValues(M, V)) > 0, 'values: range checked');
      V.Values['codeformer_fidelity'] := 'abc';
      Check(Pos('number expected', AiValidateValues(M, V)) > 0, 'values: number checked');
      V.Values['codeformer_fidelity'] := '0.7';
      V.Values['background_enhance'] := 'maybe';
      Check(Pos('true or false', AiValidateValues(M, V)) > 0, 'values: bool checked');
      V.Values['background_enhance'] := 'false';
      V.Values['upscale'] := '2.5';
      Check(Pos('whole number', AiValidateValues(M, V)) > 0, 'values: integer checked');
    finally
      V.Free;
    end;
  finally
    M.Free;
  end;
end;

procedure TestRefs;
var
  R, V: string;
begin
  Check(ParseReplicateRef('owner/model', R, V) and (R = 'owner/model') and (V = ''), 'ref: plain');
  Check(ParseReplicateRef('a/b:0123abcd', R, V) and (R = 'a/b') and (V = '0123abcd'), 'ref: with version');
  Check(ParseReplicateRef('https://replicate.com/philz1337x/crystal-upscaler', R, V) and
    (R = 'philz1337x/crystal-upscaler') and (V = ''), 'ref: model page URL');
  Check(ParseReplicateRef('a/b/versions/ff00', R, V) and (R = 'a/b') and (V = 'ff00'), 'ref: versions URL');
  Check(not ParseReplicateRef('justname', R, V), 'ref: no owner rejected');
  Check(not ParseReplicateRef('a/b c', R, V), 'ref: space rejected');
  Check(not ParseReplicateRef('a/b:zz!', R, V), 'ref: bad version rejected');
end;

(* ---------------------------------------------------------------- *)
(* values / estimates                                                *)
(* ---------------------------------------------------------------- *)

procedure TestValuesAndEstimates;
var
  M: TAiModel;
  V, V2: TStringList;
  S: string;
  W, H: Integer;
  C: Double;
begin
  M := AiModels.Find('generative-fill');
  V := TStringList.Create;
  V2 := TStringList.Create;
  try
    V.Values['prompt'] := 'a red "barn", at dusk';
    V.Values['steps'] := '50';     (* default: not encoded *)
    V.Values['guidance'] := '30';
    S := AiEncodeValues(M, V);
    Check((Pos('steps', S) = 0) and (Pos('guidance=30', S) > 0), 'values: only non-defaults encoded');
    AiDecodeValues(M, S, V2);
    Check(V2.Values['prompt'] = 'a red "barn", at dusk', 'values: decoded prompt with quotes');
    Check(AiParamValue(M.Params[M.ParamIndex('steps')], V2) = '50', 'values: default filled');
    Check(AiValidateValues(M, V2) = '', 'values: valid fill');
    V2.Clear;
    Check(Pos('required', AiValidateValues(M, V2)) > 0, 'values: missing prompt reported');
    V.Clear;
    (* clarity: $0.03/MP, minimum $0.03 *)
    M := AiModels.Find('enhance-upscale');
    V.Values['scale_factor'] := '4';
    AiEstimate(M, V, 512, 512, W, H, C);
    Check((W = 2048) and (H = 2048) and (Abs(C - 0.03 * 2048 * 2048 / 1e6) < 1e-9), 'estimate: clarity x4 size + cost');
    V.Values['scale_factor'] := '2';
    AiEstimate(M, V, 100, 100, W, H, C);
    Check((W = 200) and (Abs(C - 0.03) < 1e-9), 'estimate: clarity minimum');
    (* crystal: tiers per output image *)
    M := AiModels.Find('upscale');
    V.Values['scale_factor'] := '2';
    AiEstimate(M, V, 1000, 1000, W, H, C);
    Check((W = 2000) and (Abs(C - 0.05) < 1e-9), 'estimate: crystal tier 1');
    AiEstimate(M, V, 3000, 2000, W, H, C);
    Check((W = 6000) and (H = 4000) and (Abs(C - 0.40) < 1e-9), 'estimate: crystal 24 MP tier');
    AiEstimate(M, V, 8000, 8000, W, H, C);
    Check(Abs(C - 3.20) < 1e-9, 'estimate: crystal top tier');
    S := AiEstimateText(M, V, 1000, 1000);
    Check((Pos('2000 x 2000', S) > 0) and (Pos('$0.050', S) > 0), 'estimate: text ' + S);
    M := AiModels.Find('remove-bg-hq');
    AiEstimate(M, V, 5000, 5000, W, H, C);
    Check((W = 5000) and (Abs(C - 0.018) < 1e-9), 'estimate: per image, size kept');
    Check(Pos('locally', AiEstimateText(AiModels.Find('local-remove-bg'), V, 10, 10)) > 0, 'estimate: local is free');
  finally
    V.Free;
    V2.Free;
  end;
end;

(* ---------------------------------------------------------------- *)
(* placement                                                         *)
(* ---------------------------------------------------------------- *)

function RunAi(Doc: TImgDocument; const Id: string; const Params: string = '';
  const Placement: string = ''): Boolean;
var
  P: TMacroParams;
begin
  P := TMacroParams.Create;
  try
    P.SetStr('model', Id);
    if Params <> '' then P.SetStr('params', Params);
    if Placement <> '' then P.SetStr('placement', Placement);
    ExecuteMacroCommand(Doc, AiRunCommandId, P);
    Result := True;
  finally
    P.Free;
  end;
end;

procedure TestPlacement8;
var
  Doc: TImgDocument;
  Undo: TUndoStack;
  Before, After: TRaster;
  X, Y: Integer;
  Ok: Boolean;
  Obj: TImgObject;
  Req: TAiRequest;
  Res: TAiResult;
  NewDoc: TImgDocument;
  V: TStringList;
begin
  FakeModel('t-cutout', aoCutout, apObjectMask);
  FakeModel('t-matte', aoMatte, apObjectMask);
  FakeModel('t-image', aoImage, apNewObject);
  FakeModel('t-replace', aoImage, apReplace);
  FakeModel('t-up', aoResized, apNewDocument);
  FakeModel('t-map', aoMap, apNewObject);

  (* cut-out -> non-destructive alpha *)
  Doc := MakeDoc(64, 48);
  Undo := TUndoStack.Create(Doc);
  Before := TRaster.Create(1, 1);
  After := TRaster.Create(1, 1);
  try
    Doc.Composite(Before);
    FP.MakeResult := CutoutResult;
    Undo.Push('AI');
    RunAi(Doc, 't-cutout');
    Check((Doc.Count = 1) and (Doc.ActiveIndex = 0), 'place cutout: no object added');
    Check((Doc[0].LayerMask <> nil) and Doc[0].LayerMask.Enabled, 'place cutout: layer mask added');
    Ok := Doc[0].LayerMask <> nil;
    if Ok then
      for Y := 0 to 47 do
        for X := 0 to 63 do
        begin
          if (X < 32) and (MaskVal(Doc, 0, X, Y) <> 0) then Ok := False;
          if (X >= 32) and (MaskVal(Doc, 0, X, Y) <> 255) then Ok := False;
        end;
    Check(Ok, 'place cutout: mask from the cut-out alpha');
    Check(CompareMem(@Before.Data[0], @Doc[0].Raster.Data[0], 64 * 48 * 4), 'place cutout: pixels untouched');
    Doc.Composite(After);
    Check((After[5, 5].A = 0) and (After[40, 5].A = 255) and (After[40, 5].R = Before[40, 5].R),
      'place cutout: composite is cut out');
    Undo.Undo;
    Doc.Composite(After);
    Check((Doc.Count = 1) and CompareMem(@Before.Data[0], @After.Data[0], 64 * 48 * 4), 'place cutout: undo restores');
    Check(FP.LastW = 64, 'place cutout: provider saw the object');
  finally
    Before.Free;
    After.Free;
    Undo.Free;
    Doc.Free;
  end;

  (* with a selection: only inside changes; mask sent *)
  Doc := MakeDoc(64, 48);
  try
    FP.MakeResult := MatteResult;
    Doc.Mask.Clear;
    for Y := 0 to 47 do
      for X := 0 to 31 do Doc.Mask[X, Y] := 255;
    RunAi(Doc, 't-matte');
    Check(FP.LastHasMask, 'place matte: selection sent as a mask');
    Check((MaskVal(Doc, 0, 2, 3) = 8) and (MaskVal(Doc, 0, 40, 3) = 255), 'place matte: limited to the selection');
    (* a second matte multiplies into the existing (user-edited) mask *)
    Doc[0].LayerMask.Raster[50, 3] := MakePixel(128, 128, 128, 255);
    Doc.Mask.Clear;
    Doc.Mask.Invert;
    FP.MakeResult := MatteResult;
    RunAi(Doc, 't-matte');
    Check((Doc.Count = 1) and (MaskVal(Doc, 0, 50, 3) = (128 * 200 + 127) div 255) and
      (MaskVal(Doc, 0, 2, 3) = (8 * 8 + 127) div 255), 'place matte: existing mask kept and multiplied');
  finally
    Doc.Free;
  end;

  (* object offset and smaller than the document *)
  Doc := MakeDoc(64, 48);
  try
    Obj := TImgObject.Create('Small', 20, 10);
    Obj.Raster.Clear(MakePixel(10, 200, 30, 255));
    Obj.Left := 30;
    Obj.Top := 20;
    Doc.AddObject(Obj);
    Doc.Mask.Clear;
    for Y := 0 to 47 do
      for X := 0 to 39 do Doc.Mask[X, Y] := 255;   (* covers the object's left half *)
    FP.MakeResult := InvertResult;
    RunAi(Doc, 't-image');
    Check((FP.LastW = 20) and (FP.LastH = 10), 'place image: object pixels sent');
    Check((Doc.Count = 3) and (Doc.ActiveIndex = 2) and (Doc[2].Left = 30) and (Doc[2].Top = 20),
      'place image: new object above, same position');
    Check((Doc[2].Raster[0, 0].R = 245) and (Doc[2].Raster[0, 0].A = 255) and (Doc[2].Raster[15, 0].A = 0),
      'place image: result limited to the selection');
    Doc.ActiveIndex := 1;
    Doc.Mask.Clear;
    RunAi(Doc, 't-replace');
    Check((Doc.Count = 3) and (Doc[1].Raster[3, 3].G = 55), 'place replace: object pixels replaced');
  finally
    Doc.Free;
  end;

  (* new document (interactive) and in place (batch) *)
  Doc := MakeDoc(30, 20);
  V := TStringList.Create;
  try
    FP.MakeResult := Upscale2Result;
    Req := AiBuildRequest(Doc, AiModels.Find('t-up'), V);
    Res := AiRun(Req, nil);
    try
      AiPlaceResult(Doc, Req, Res, apNewDocument, True, NewDoc);
      Check((NewDoc <> nil) and (NewDoc.Width = 60) and (NewDoc.Height = 40) and (Doc.Width = 30),
        'place resized: new document of the new size');
      Check((NewDoc <> nil) and (NewDoc[0].Raster[3, 3].R = Doc[0].Raster[1, 1].R), 'place resized: pixels');
      NewDoc.Free;
    finally
      Res.Free;
      Req.Free;
    end;
    RunAi(Doc, 't-up');
    Check((Doc.Width = 60) and (Doc.Height = 40) and (Doc.Count = 1), 'place resized: playback resizes the document');
    FP.MakeResult := MatteResult;
    RunAi(Doc, 't-map');
    Check((Doc.Count = 2) and (Doc[1].Raster[10, 5].R = Doc[1].Raster[10, 5].B), 'place map: grey object');
  finally
    V.Free;
    Doc.Free;
  end;

  (* adjustment / bad model *)
  Doc := MakeDoc(8, 8);
  try
    try
      RunAi(Doc, 'no-such-model');
      Check(False, 'ai.run: unknown model rejected');
    except
      on E: EMacroError do Check(Pos('Unknown AI model', E.Message) > 0, 'ai.run: unknown model rejected');
    end;
    try
      RunAi(Doc, 't-image', 'strength=7');
      Check(False, 'ai.run: out of range param rejected');
    except
      on E: EMacroError do Check(Pos('at most 1', E.Message) > 0, 'ai.run: out of range param rejected');
    end;
  finally
    Doc.Free;
  end;
end;

procedure TestPlacement16;
var
  Doc: TImgDocument;
  Hi0, Hi1: TRaster16;
  Comp: TRaster;
  X, Y: Integer;
  Ok, OkA: Boolean;
  P: TPixel16;
begin
  Doc := MakeDoc(40, 30);
  try
    Doc.BitDepth := 16;
    Doc.SyncHi;
    Hi0 := TRaster16(Doc[0].Hi);
    (* colour detail below 8 bits *)
    for Y := 0 to 29 do
      for X := 0 to 39 do
      begin
        P := Hi0[X, Y];
        P.R := 1000 + X * 13 + Y;
        P.G := 30001;
        P.B := 65000 - X;
        Hi0[X, Y] := P;
      end;
    Hi0.ToRaster(Doc[0].Raster);
    FP.MakeResult := MatteResult;
    RunAi(Doc, 't-matte');
    Check((Doc.Count = 1) and (Doc[0].LayerMask <> nil), 'hibit matte: layer mask added');
    Hi1 := TRaster16(Doc[0].Hi);
    Ok := Hi1 <> nil;
    OkA := Ok;
    if Ok then
      for Y := 0 to 29 do
        for X := 0 to 39 do
        begin
          if (Hi1[X, Y].R <> 1000 + X * 13 + Y) or (Hi1[X, Y].G <> 30001) or (Hi1[X, Y].B <> 65000 - X) or
            (Hi1[X, Y].A <> 65535) then Ok := False;
          if MaskVal(Doc, 0, X, Y) <> Min(255, X * 4) then OkA := False;
        end;
    Check(Ok, 'hibit matte: 16-bit pixels untouched');
    Check(OkA, 'hibit matte: mask = matte');
    Check(Doc.HiPrecisionLost = 0, 'hibit matte: no precision lost');
    Comp := TRaster.Create(1, 1);
    try
      Doc.Composite(Comp);
      Check((Comp[10, 5].A = 40) and (Comp[0, 5].A = 0) and (Comp[39, 5].A = 156), 'hibit matte: composite uses the mask');
    finally
      Comp.Free;
    end;
    (* an image result is widened *)
    FP.MakeResult := InvertResult;
    RunAi(Doc, 't-image');
    Check((Doc[1].Hi <> nil) and (TRaster16(Doc[1].Hi)[4, 4].R = Doc[1].Raster[4, 4].R * 257),
      'hibit image: result widened');
    Check(FP.LastImage.Width = 40, 'hibit: 8-bit proxy sent');
  finally
    Doc.Free;
  end;
end;

procedure TestIccRoundTrip;
var
  Doc: TImgDocument;
  X, Y, D, MaxD: Integer;
  Sent: Boolean;
begin
  Doc := MakeDoc(32, 16);
  try
    (* colours well inside both gamuts *)
    for Y := 0 to 15 do
      for X := 0 to 31 do
        Doc[0].Raster[X, Y] := MakePixel(80 + X * 3, 90 + Y * 4, 120);
    Doc.IccProfile := IccBuiltinProfile(ibAdobeRGB);
    FP.MakeResult := SameResult;
    RunAi(Doc, 't-image');
    Sent := (FP.LastImage[20, 10].R <> Doc[0].Raster[20, 10].R) or
      (FP.LastImage[20, 10].G <> Doc[0].Raster[20, 10].G);
    Check(Sent, 'icc: sent pixels converted to sRGB');
    MaxD := 0;
    for Y := 0 to 15 do
      for X := 0 to 31 do
      begin
        D := Abs(Doc[1].Raster[X, Y].R - Doc[0].Raster[X, Y].R) +
          Abs(Doc[1].Raster[X, Y].G - Doc[0].Raster[X, Y].G);
        if D > MaxD then MaxD := D;
      end;
    Check(MaxD <= 6, 'icc: result converted back (max diff ' + IntToStr(MaxD) + ')');
  finally
    Doc.Free;
  end;
end;

(* ---------------------------------------------------------------- *)
(* Replicate client                                                  *)
(* ---------------------------------------------------------------- *)

const
  ApiP = 'https://api.replicate.com/v1';
  OutUrl = 'https://replicate.delivery/xezq/fake/out.png';

function IfThenS(C: Boolean; const A, B: string): string;
begin
  if C then Result := A else Result := B;
end;

function Pred(const Id, Status, Output, Error, Logs: string): string;
begin
  Result := '{"id":"' + Id + '","model":"851-labs/background-remover","version":"a029",' +
    '"input":{},"logs":' + JsonQuote(Logs) + ',"output":' + Output + ',"data_removed":false,' +
    '"error":' + Error + ',"status":"' + Status + '","created_at":"2026-12-29T07:00:00.000Z",' +
    '"urls":{"cancel":"' + ApiP + '/predictions/' + Id + '/cancel","get":"' + ApiP +
    '/predictions/' + Id + '","stream":"https://stream.replicate.com/v1/files/x","web":' +
    '"https://replicate.com/p/' + Id + '"}' + IfThenS(Status = 'succeeded',
    ',"metrics":{"predict_time":1.25}', '') + '}';
end;

function CutoutPng(W, H: Integer): TBytes;
var
  R: TRaster;
  X, Y: Integer;
begin
  R := TRaster.Create(W, H);
  try
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
        if X < W div 2 then R[X, Y] := MakePixel(0, 0, 0, 0)
        else R[X, Y] := MakePixel(200, 100, 50, 255);
    Result := EncodePNG(R);
  finally
    R.Free;
  end;
end;

type
  TCancelAfter = class
  public
    Waits, After: Integer;
    procedure OnWait(Ms: Integer; Job: TAiJob);
  end;

procedure TCancelAfter.OnWait(Ms: Integer; Job: TAiJob);
begin
  Inc(Waits);
  if Waits >= After then Job.Cancelled := True;
end;

function RepRequest(const ModelId: string; Doc: TImgDocument): TAiRequest;
var
  V: TStringList;
begin
  V := TStringList.Create;
  try
    Result := AiBuildRequest(Doc, AiModels.Find(ModelId), V);
  finally
    V.Free;
  end;
end;

procedure TestReplicate;
var
  Doc: TImgDocument;
  Req: TAiRequest;
  Res: TAiResult;
  Job: TAiJob;
  Rec: TFakeRecord;
  J: TJsonNode;
  Msg: string;
  CA: TCancelAfter;
  M: TAiModel;
  I: Integer;
  Big: TImgDocument;
begin
  Doc := MakeDoc(48, 32);
  Job := TAiJob.Create;
  try
    (* ---- success, community model: version endpoint, poll, download ---- *)
    Fake.ClearRules;
    Fake.ClearLog;
    Fake.AddText('POST', ApiP + '/predictions', 201, Pred('p1', 'starting', 'null', 'null', ''), 1);
    Fake.AddText('GET', '/predictions/p1', 200, Pred('p1', 'processing', 'null', 'null', 'loading'), 1);
    Fake.AddText('GET', '/predictions/p1', 200, Pred('p1', 'processing', 'null', 'null', ' 40%|####'), 1);
    Fake.AddText('GET', '/predictions/p1', 200, Pred('p1', 'succeeded', '"' + OutUrl + '"', 'null', '100%'), 1);
    Fake.AddBytes('GET', OutUrl, 200, CutoutPng(48, 32));
    Req := RepRequest('remove-bg-fast', Doc);
    Rep.Token := 'r8_TESTTOKEN_DO_NOT_LOG';
    Res := nil;
    try
      Res := Rep.Run(Req, Job);
      Check((Res <> nil) and (Res.ImageCount = 1) and (Res.Image(0).Width = 48), 'replicate: success decoded');
      Check(Res.Image(0)[1, 1].A = 0, 'replicate: output alpha');
      Rec := Fake.Find('POST', '/predictions');
      Check(Rec.Url = ApiP + '/predictions', 'replicate: community model -> /v1/predictions');
      J := JsonParse(Rec.BodyText);
      try
        Check(J.GetStr('version') = AiModels.Find('remove-bg-fast').Version, 'replicate: version sent');
        Check(Copy(J.FindPath('input.image').AsText, 1, 22) = 'data:image/png;base64,', 'replicate: small image as data URL');
        Check((J.FindPath('input.format').AsText = 'png') and (J.FindPath('input.threshold').Kind = jkNumber) and
          (J.FindPath('input.reverse').Kind = jkBool), 'replicate: typed inputs (hidden values too)');
      finally
        J.Free;
      end;
      Check(Pos('Authorization: Bearer r8_TESTTOKEN_DO_NOT_LOG', Rec.Headers) > 0, 'replicate: token sent to the API');
      Check(Pos('Prefer: wait=5', Rec.Headers) > 0, 'replicate: Prefer wait');
      Rec := Fake.Find('GET', OutUrl);
      Check((Rec <> nil) and (Pos('Authorization', Rec.Headers) = 0), 'replicate: no token sent to the file host');
      Check(Fake.CountOf('GET', '/predictions/p1') = 3, 'replicate: polled until succeeded');
      Check(Pos('r8_TEST', Job.Log.Text) = 0, 'replicate: token not in the log');
      Check(Job.PredictionId = 'p1', 'replicate: prediction id');
      Check(Abs(Job.Seconds - 1.25) < 1e-9, 'replicate: metrics read');
      Check(Fake.CountOf('POST', '/cancel') = 0, 'replicate: no cancel on success');
    finally
      Res.Free;
      Req.Free;
    end;

    (* ---- official model: model endpoint, finished in the create call (Prefer: wait) ---- *)
    Fake.ClearRules;
    Fake.ClearLog;
    Fake.AddText('POST', ApiP + '/models/bria/remove-background/predictions', 201,
      Pred('p2', 'succeeded', '"' + OutUrl + '"', 'null', ''));
    Fake.AddBytes('GET', OutUrl, 200, CutoutPng(48, 32));
    Req := RepRequest('remove-bg-hq', Doc);
    try
      Res := Rep.Run(Req, Job);
      Res.Free;
      J := JsonParse(Fake.Find('POST', '/models/').BodyText);
      try
        Check(not J.Has('version') and (J.FindPath('input.preserve_partial_alpha').Kind = jkBool),
          'replicate official: no version, model endpoint');
      finally
        J.Free;
      end;
      Check(Fake.CountOf('GET', '/predictions/') = 0, 'replicate official: no polling needed');
    finally
      Req.Free;
    end;

    (* ---- failure ---- *)
    Fake.ClearRules;
    Fake.ClearLog;
    Fake.AddText('POST', '/predictions', 201, Pred('p3', 'starting', 'null', 'null', ''));
    Fake.AddText('GET', '/predictions/p3', 200, Pred('p3', 'failed', 'null', '"CUDA out of memory"', ''));
    Req := RepRequest('remove-bg-fast', Doc);
    try
      Msg := '';
      try
        Rep.Run(Req, Job).Free;
      except
        on E: EAiError do Msg := E.Message;
      end;
      Check(Pos('CUDA out of memory', Msg) > 0, 'replicate failed: error text reported');
      Check(Fake.CountOf('POST', '/cancel') = 0, 'replicate failed: nothing to cancel');
    finally
      Req.Free;
    end;

    (* ---- cancel while polling: cancelled on the server too ---- *)
    Fake.ClearRules;
    Fake.ClearLog;
    Fake.AddText('POST', '/predictions/p4/cancel', 200, Pred('p4', 'canceled', 'null', 'null', ''));
    Fake.AddText('POST', '/predictions', 201, Pred('p4', 'starting', 'null', 'null', ''));
    Fake.AddText('GET', '/predictions/p4', 200, Pred('p4', 'processing', 'null', 'null', ''));
    CA := TCancelAfter.Create;
    CA.After := 3;
    Fake.OnWait := CA.OnWait;
    Req := RepRequest('remove-bg-fast', Doc);
    try
      Msg := '';
      try
        Rep.Run(Req, Job).Free;
      except
        on E: EAiCancelled do Msg := 'cancelled';
      end;
      Check(Msg = 'cancelled', 'replicate cancel: EAiCancelled');
      Check(Fake.CountOf('POST', '/predictions/p4/cancel') = 1, 'replicate cancel: cancelled remotely');
    finally
      Req.Free;
      Fake.OnWait := nil;
      CA.Free;
      Job.Cancelled := False;
    end;

    (* ---- 429 with Retry-After, then success ---- *)
    Fake.ClearRules;
    Fake.ClearLog;
    Fake.Waited := 0;
    Fake.AddText('POST', '/predictions', 429, '{"detail":"Request was throttled. Expected available in 3 seconds.","status":429}',
      2, 'Retry-After: 3');
    Fake.AddText('POST', '/predictions', 201, Pred('p5', 'succeeded', '["' + OutUrl + '"]', 'null', ''));
    Fake.AddBytes('GET', OutUrl, 200, CutoutPng(48, 32));
    Req := RepRequest('remove-bg-fast', Doc);
    try
      Res := Rep.Run(Req, Job);
      Check((Res <> nil) and (Res.ImageCount = 1), 'replicate 429: retried and succeeded (list output)');
      Res.Free;
      Check(Fake.CountOf('POST', '/predictions') = 3, 'replicate 429: two retries');
      Check(Fake.Waited = 6000, 'replicate 429: Retry-After honoured (' + IntToStr(Fake.Waited) + ' ms)');
    finally
      Req.Free;
    end;
    (* 429 forever: gives up with the server's text *)
    Fake.ClearRules;
    Fake.AddText('POST', '/predictions', 429, '{"detail":"Request was throttled.","status":429}', 0, 'Retry-After: 1');
    Req := RepRequest('remove-bg-fast', Doc);
    try
      Msg := '';
      try
        Rep.Run(Req, Job).Free;
      except
        on E: EAiError do Msg := E.Message;
      end;
      Check(Pos('throttled', Msg) > 0, 'replicate 429: gives up after the retries');
    finally
      Req.Free;
    end;

    (* ---- timeout: cancelled on the server ---- *)
    Fake.ClearRules;
    Fake.ClearLog;
    Fake.AddText('POST', '/predictions/p6/cancel', 200, Pred('p6', 'canceled', 'null', 'null', ''));
    Fake.AddText('POST', '/predictions', 201, Pred('p6', 'starting', 'null', 'null', ''));
    Fake.AddText('GET', '/predictions/p6', 200, Pred('p6', 'starting', 'null', 'null', ''));
    Rep.TimeoutSec := 30;
    Req := RepRequest('remove-bg-fast', Doc);
    try
      Msg := '';
      try
        Rep.Run(Req, Job).Free;
      except
        on E: EAiError do Msg := E.Message;
      end;
      Check(Pos('did not finish within 30 s', Msg) > 0, 'replicate timeout: reported');
      Check(Fake.CountOf('POST', '/p6/cancel') = 1, 'replicate timeout: cancelled remotely');
    finally
      Req.Free;
      Rep.TimeoutSec := 600;
    end;

    (* ---- expired output ---- *)
    Fake.ClearRules;
    Fake.ClearLog;
    Fake.AddText('POST', '/predictions', 201, Pred('p7', 'succeeded', '"' + OutUrl + '"', 'null', ''));
    Fake.AddText('GET', OutUrl, 404, 'Not Found');
    Req := RepRequest('remove-bg-fast', Doc);
    try
      Msg := '';
      try
        Rep.Run(Req, Job).Free;
      except
        on E: EAiError do Msg := E.Message;
      end;
      Check(Pos('no longer available', Msg) > 0, 'replicate expired: reported');
    finally
      Req.Free;
    end;

    (* ---- network failure (status 0) retried, then 402 billing ---- *)
    Fake.ClearRules;
    Fake.ClearLog;
    Fake.AddText('POST', '/predictions', 0, '', 1);
    Fake.AddText('POST', '/predictions', 402, Fixture('error_402.json'));
    Req := RepRequest('remove-bg-fast', Doc);
    try
      Msg := '';
      try
        Rep.Run(Req, Job).Free;
      except
        on E: EAiError do Msg := E.Message;
      end;
      Check((Pos('billing', Msg) > 0) and (Pos('402', Msg) > 0), 'replicate 402: real error body reported');
      Check(Fake.CountOf('POST', '/predictions') = 2, 'replicate: network error retried');
    finally
      Req.Free;
    end;

    (* ---- 422 validation ---- *)
    Fake.ClearRules;
    Fake.AddText('POST', '/predictions', 422,
      '{"detail":[{"loc":["body","input","threshold"],"msg":"Input should be less than or equal to 1","type":"less_than_equal"}],"status":422}');
    Req := RepRequest('remove-bg-fast', Doc);
    try
      Msg := '';
      try
        Rep.Run(Req, Job).Free;
      except
        on E: EAiError do Msg := E.Message;
      end;
      Check(Pos('less than or equal to 1 (threshold)', Msg) > 0, 'replicate 422: validation detail');
    finally
      Req.Free;
    end;

    (* ---- larger image: Files API upload, deleted afterwards ---- *)
    Fake.ClearRules;
    Fake.ClearLog;
    Fake.AddText('POST', ApiP + '/files', 201, '{"id":"f-123","name":"image.png","content_type":"image/png",' +
      '"size":1,"urls":{"get":"' + ApiP + '/files/f-123"}}');
    Fake.AddText('DELETE', '/files/f-123', 204, '');
    Fake.AddText('POST', '/models/', 201, Pred('p8', 'succeeded', '"' + OutUrl + '"', 'null', ''));
    Fake.AddBytes('GET', OutUrl, 200, CutoutPng(48, 32));
    Rep.DataUrlLimit := 100;
    Req := RepRequest('generative-fill', Doc);
    try
      Req.Values.Values['prompt'] := 'grass';
      Res := Rep.Run(Req, Job);
      Res.Free;
      Rec := Fake.Find('POST', '/files');
      Check((Rec <> nil) and (Pos('multipart/form-data; boundary=', Rec.Headers) > 0) and
        (Pos('name="content"; filename="image.png"', Rec.BodyText) > 0), 'replicate files: multipart upload');
      Check(Fake.CountOf('POST', '/files') = 2, 'replicate files: image and mask uploaded');
      J := JsonParse(Fake.Find('POST', '/models/').BodyText);
      try
        Check((J.FindPath('input.image').AsText = ApiP + '/files/f-123') and
          (J.FindPath('input.prompt').AsText = 'grass') and (J.FindPath('input.mask') <> nil),
          'replicate files: file URL used as input, prompt and mask sent');
      finally
        J.Free;
      end;
      Check(Fake.CountOf('DELETE', '/files/f-123') = 2, 'replicate files: uploads deleted');
    finally
      Req.Free;
      Rep.DataUrlLimit := 256 * 1024;
    end;

    (* ---- run any model: GET model, then models endpoint refused -> version ---- *)
    Fake.ClearRules;
    Fake.ClearLog;
    Fake.AddText('GET', ApiP + '/models/sczhou/codeformer', 200, Fixture('model_sczhou__codeformer.json'));
    M := Rep.ModelFromApi('sczhou/codeformer', Job);
    try
      Check((M.ParamIndex('codeformer_fidelity') >= 0) and IsHex64(M.Version), 'run any: model fetched and mapped');
      M.Id := 'any-codeformer';
      AiModels.Add(M.Clone);
    finally
      M.Free;
    end;
    Fake.AddText('POST', '/models/sczhou/codeformer/predictions', 404, '{"detail":"Not found.","status":404}');
    Fake.AddText('POST', ApiP + '/predictions', 201, Pred('p9', 'succeeded', '"' + OutUrl + '"', 'null', ''));
    Fake.AddBytes('GET', OutUrl, 200, CutoutPng(48, 32));
    Req := RepRequest('any-codeformer', Doc);
    try
      Res := Rep.Run(Req, Job);
      Res.Free;
      J := JsonParse(Fake.Find('POST', ApiP + '/predictions').BodyText);
      try
        Check(IsHex64(J.GetStr('version')) and (J.FindPath('input.upscale').Kind = jkNumber),
          'run any: version fallback after the model endpoint refused');
      finally
        J.Free;
      end;
    finally
      Req.Free;
    end;
    Fake.ClearRules;
    Fake.AddText('GET', '/models/nobody/nothing', 404, '{"detail":"Not found.","status":404}');
    Msg := '';
    try
      Rep.ModelFromApi('nobody/nothing', Job).Free;
    except
      on E: EAiError do Msg := E.Message;
    end;
    Check(Pos('has no model "nobody/nothing"', Msg) > 0, 'run any: unknown model reported');

    (* ---- object output (depth) ---- *)
    Fake.ClearRules;
    Fake.AddText('POST', '/predictions', 201, Pred('pa', 'succeeded',
      '{"color_depth":"https://replicate.delivery/c.png","grey_depth":"' + OutUrl + '"}', 'null', ''));
    Fake.AddBytes('GET', OutUrl, 200, CutoutPng(48, 32));
    Fake.AddText('GET', 'c.png', 500, '');
    Req := RepRequest('depth-map', Doc);
    try
      Res := Rep.Run(Req, Job);
      Check(Res.ImageCount = 1, 'replicate: object output, grey_depth taken');
      Res.Free;
    finally
      Req.Free;
    end;
    I := 0;
    Check(I = 0, 'replicate: done');
  finally
    Job.Free;
    Doc.Free;
  end;
  (* the whole thing through ai.run: placement of a real round trip *)
  Big := MakeDoc(48, 32);
  try
    Fake.ClearRules;
    Fake.ClearLog;
    Fake.AddText('POST', '/predictions', 201, Pred('pb', 'succeeded', '"' + OutUrl + '"', 'null', ''));
    Fake.AddBytes('GET', OutUrl, 200, CutoutPng(48, 32));
    RunAi(Big, 'remove-bg-fast', 'threshold=0.5');
    Check((Big.Count = 1) and (Big[0].LayerMask <> nil) and (MaskVal(Big, 0, 2, 2) = 0) and
      (MaskVal(Big, 0, 40, 2) = 255) and (Big[0].Raster[2, 2].A = 255), 'ai.run replicate: cut-out as a layer mask');
    J := JsonParse(Fake.Find('POST', '/predictions').BodyText);
    try
      Check(J.FindPath('input.threshold').AsNumber = 0.5, 'ai.run replicate: macro params sent');
    finally
      J.Free;
    end;
  finally
    Big.Free;
  end;
end;

(* ---------------------------------------------------------------- *)
(* pending result + macro + batch                                    *)
(* ---------------------------------------------------------------- *)

function AiEncodeValuesTest: string;
var
  V: TStringList;
begin
  V := TStringList.Create;
  try
    V.Values['prompt'] := 'blue sky with "clouds"';
    Result := AiEncodeValues(AiModels.Find('generative-fill'), V);
  finally
    V.Free;
  end;
end;

procedure TestPendingAndMacro;
var
  Doc: TImgDocument;
  Res: TAiResult;
  Mac: TMacro;
  P: TMacroParams;
  L: TStringList;
  Calls: Integer;
begin
  Doc := MakeDoc(16, 16);
  Mac := TMacro.Create;
  try
    (* a result computed before the command (interactive run) is used once *)
    FP.MakeResult := CutoutResult;
    Calls := FP.Calls;
    Res := TAiResult.Create;
    Res.AddImage(TRaster.Create(16, 16, MakePixel(1, 2, 3, 0)));
    AiSetPendingResult(AiResultKey(Doc, 't-cutout', ''), Res);
    RunAi(Doc, 't-cutout');
    Check(FP.Calls = Calls, 'pending: provider not called again');
    Check(MaskVal(Doc, 0, 10, 10) = 0, 'pending: prepared result placed');
    Check(AiTakePendingResult(AiResultKey(Doc, 't-cutout', '')) = nil, 'pending: consumed');
    (* macro text round trip *)
    P := TMacroParams.Create;
    try
      P.SetStr('model', 'generative-fill');
      P.SetStr('params', AiEncodeValuesTest);
      Mac.Add(AiRunCommandId, P);
    finally
      P.Free;
    end;
    L := TStringList.Create;
    try
      Mac.SaveToStrings(L);
      Mac.Clear;
      Mac.LoadFromStrings(L);
      Check((Mac.Count = 1) and (Pos('prompt=', Mac[0].Params.Str('params')) > 0), 'macro: ai.run step saved and loaded');
      L.Clear;
      Check(Mac.Validate(L), 'macro: ai.run step validates');
    finally
      L.Free;
    end;
  finally
    Mac.Free;
    Doc.Free;
  end;
end;

procedure TestBatchFolder;
var
  Dir, OutDir, MacFile: string;
  I, X, Y: Integer;
  R: TRaster;
  Job: TBatchJob;
  St: TBatchStep;
  Runner: TBatchRunner;
  Mac: TMacro;
  P: TMacroParams;
  Out: TRaster;
  Ok: Boolean;
begin
  Dir := Tmp + 'batch_in' + PathDelim;
  OutDir := Tmp + 'batch_out' + PathDelim;
  ForceDirectories(Dir);
  ForceDirectories(OutDir);
  for I := 1 to 3 do
  begin
    R := TRaster.Create(20 + I * 4, 12);
    try
      for Y := 0 to R.Height - 1 do
        for X := 0 to R.Width - 1 do
          R[X, Y] := MakePixel(X * 9, Y * 20, I * 60);
      SaveRasterToFile(R, Dir + Format('photo%d.png', [I]));
    finally
      R.Free;
    end;
    DeleteFile(OutDir + Format('photo%d.png', [I]));
  end;
  (* the macro: remove the background through the Replicate provider *)
  MacFile := Tmp + 'removebg.fxmacro';
  Mac := TMacro.Create;
  P := TMacroParams.Create;
  try
    Mac.Name := 'Remove background';
    P.SetStr('model', 'remove-bg-fast');
    Mac.Add(AiRunCommandId, P);
    Mac.SaveToFile(MacFile);
  finally
    P.Free;
    Mac.Free;
  end;
  Fake.ClearRules;
  Fake.ClearLog;
  Fake.AddText('POST', '/predictions', 201, Pred('pz', 'succeeded', '"' + OutUrl + '"', 'null', ''));
  Fake.AddBytes('GET', OutUrl, 200, CutoutPng(24, 12));
  Job := TBatchJob.Create;
  try
    Job.UseFolder := True;
    Job.Folder := Dir;
    Job.Mask := '*.png';
    Job.OutputDir := OutDir;
    St := Job.AddStep(bsMacro);
    St.MacroFile := MacFile;
    St := Job.AddStep(bsConvert);
    St.Ext := '.png';
    Runner := TBatchRunner.Create(Job);
    try
      Check(Runner.Run = 3, 'batch: 3 files done (' + IntToStr(Runner.FailCount) + ' failed)');
      if Runner.FailCount > 0 then WriteLn('  batch: ', Runner.Results[0].Message);
    finally
      Runner.Free;
    end;
  finally
    Job.Free;
  end;
  Check(Fake.CountOf('POST', '/predictions') = 3, 'batch: one prediction per file');
  Ok := True;
  for I := 1 to 3 do
  begin
    if not FileExists(OutDir + Format('photo%d.png', [I])) then
    begin
      Ok := False;
      Continue;
    end;
    Out := LoadRasterFromFile(OutDir + Format('photo%d.png', [I]));
    try
      if (Out.Width <> 20 + I * 4) or (Out[1, 5].A <> 0) or (Out[Out.Width - 1, 5].A <> 255) then Ok := False;
      if Out[Out.Width - 1, 5].B <> I * 60 then Ok := False;
    finally
      Out.Free;
    end;
  end;
  Check(Ok, 'batch: transparent cut-outs written, original colours, original sizes');
end;

begin
  Passed := 0;
  Failed := 0;
  if ParamCount >= 1 then Root := IncludeTrailingPathDelimiter(ParamStr(1))
  else Root := IncludeTrailingPathDelimiter(GetCurrentDir);
  Tmp := IncludeTrailingPathDelimiter(GetTempDir) + 'fmxpaint_testai' + PathDelim;
  ForceDirectories(Tmp);
  FP := TFakeProvider.Create;
  AiRegisterProvider(FP);
  Fake := TFakeTransport.Create;
  Rep := TReplicateProvider.Create(Fake);
  Rep.Token := 'r8_TESTTOKEN_DO_NOT_LOG';
  AiRegisterProvider(Rep);
  try
    TestJson;
    TestPresets;
    TestOpenApi;
    TestRefs;
    TestValuesAndEstimates;
    TestPlacement8;
    TestPlacement16;
    TestIccRoundTrip;
    TestReplicate;
    TestPendingAndMacro;
    TestBatchFolder;
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('FAIL: exception ', E.ClassName, ': ', E.Message);
      {$IFDEF FPC}DumpExceptionBacktrace(Output);{$ENDIF}
    end;
  end;
  WriteLn(Format('TestAi: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
