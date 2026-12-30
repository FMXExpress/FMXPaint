unit ImgAdjustCmd;

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

(*
  FMXPaint - adjustment layers as macro commands (adjmacro workstream).

  Commands (ImgMacro; recordable, undoable through the app's runner,
  usable in batch jobs and offered as agent tools):

    adjust.add   kind=<kind> [settings=<JSON>] [typed settings]
                 [name=] [opacity=0..255] [blend=] [clip=true|false]
                 [position=above-active|top|above-index] [index=]
                 [mask=selection|full]
        adds an adjustment layer above the active object (or at the top,
        or above object <index>) and makes it active. Its mask is the
        selection when there is one (mask=full: always white).
    adjust.set   [index=] [kind=] [settings=<JSON>] [typed settings]
                 [name=] [opacity=] [blend=] [visible=] [clip=]
        changes the active (or the indexed) adjustment layer. The settings
        are a patch: keys that are left out keep their value; a different
        kind starts from that kind's defaults.
    adjust.get   [index=] [kind=] [data=true|false]   (read-only query)
        the layer's settings in the same JSON form ({"ok":true,"index":..,
        "name":..,"opacity":..,"blend":..,"visible":..,"clipped":..,
        "settings":{...}}); with kind= and no adjustment layer asked for,
        the defaults of that kind.
    Removing a layer: object.delete (it deletes the active object).

  Typed settings (each is the JSON key of the same name, so a kind that
  has no such setting rejects it): brightness contrast hue saturation
  lightness vibrance exposure offset gamma threshold levels density color
  filter.

  Settings JSON: one object, "kind" plus that kind's keys. Every key is
  optional (defaults, or the current value for adjust.set); unknown keys,
  wrong types and values out of range are errors.
    levels               "rgb","red","green","blue","alpha": {"in_black":0..254,
                         "in_white":1..255,"gamma":0.1..9.99,"out_black":0..255,
                         "out_white":0..255}
    curves               "rgb","red","green","blue","alpha": [[x,y],...] 0..255,
                         2..256 points (sorted, one per x)
    brightness-contrast  "brightness","contrast": -100..100; "use_legacy":
                         bool (default true: Photoshop's legacy formula,
                         exact); false = Photoshop's modern form
                         (approximated; brightness -150..150, contrast
                         -50..100) (curvesbc)
    hue-saturation       "hue": -180..180, "saturation","lightness": -100..100
                         (the master settings); "colorize": bool,
                         "colorize_hue": 0..360, "colorize_saturation":
                         0..100, "colorize_lightness": -100..100;
                         "ranges": {"reds"|"yellows"|"greens"|"cyans"|
                         "blues"|"magentas": {"hue": -180..180,
                         "saturation","lightness": -100..100, "range":
                         [begin ramp, begin, end, end ramp] degrees 0..359
                         in order going round the circle}} (each part
                         optional, a patch) (huesat)
    color-balance        "shadows","midtones","highlights": [cyan-red,
                         magenta-green, yellow-blue] -100..100;
                         "preserve_luminosity": bool
    exposure             "exposure": -20..20 stops, "offset": -1..1,
                         "gamma": 0.1..9.99; "linear": bool (Photoshop's
                         32-bit form: in linear light, no 2.2 curve) (adjmore)
    invert               (no settings)
    threshold            "threshold": 0..255
    posterize            "levels": 2..64
    gradient-map         "start","end": "#RRGGBB[AA]" (the first and last
                         stop colours), "reverse": bool; (adjmore:) "stops":
                         [{"location": 0..100 %, "midpoint": 0..100 %
                         (between the previous stop and this one, as
                         Photoshop stores it), "color": "#RRGGBB"}, ...]
                         (2..256),
                         "opacity_stops": [{"location","midpoint",
                         "opacity": 0..100 %}, ...], "smoothness": 0..100 %,
                         "method": "classic"|"perceptual"|"linear"|"smooth",
                         "dither": bool, "name": string, "noise": bool,
                         "seed": 0..4294967295, "roughness": 0..100 %,
                         "color_model": "rgb"|"hsb"|"lab", "min","max":
                         [4 x 0..100 %] (the noise channel ranges),
                         "restrict_colors", "add_transparency": bool
    channel-mixer        "red","green","blue": [from red %, from green %,
                         from blue %, constant %] -200..200; "monochrome": bool
    photo-filter         "color": "#RRGGBB", "density": 0..100,
                         "preserve_luminosity": bool
    filter               "filter": an effect name ("Gaussian Blur"),
                         "params": {"radius": 3, ...} (the effect's
                         parameters by their effect-command names, within
                         their ranges), "color": "#RRGGBB";
                         Shadows/Highlights also takes
                         "shadows_highlights": {"shadow_amount",
                         "shadow_tone", "highlight_amount",
                         "highlight_tone": 0..100, "shadow_radius",
                         "highlight_radius": 0..2500, "color",
                         "midtone": -100..100, "black_clip",
                         "white_clip": 0..50} (adjmore)
    black-white          "reds","yellows","greens","cyans","blues","magentas":
                         -200..300; "tint": bool, "tint_color": "#RRGGBB"
    selective-color      "reds","yellows","greens","cyans","blues","magentas",
                         "whites","neutrals","blacks": [cyan, magenta,
                         yellow, black] -100..100; "absolute": bool
    vibrance             "vibrance","saturation": -100..100
    color-lookup         "file": path of a .cube / .3dl file (read when the
                         command runs; sets data, format and name),
                         "data": base64 of the LUT file's text, "format":
                         "CUBE"|"3DL"|"LOOK"|"", "profile": base64 of an
                         ICC device link, "name": the name shown
  Kind names also accept "colour" for "color", and a "kind" in settings
  must match the kind parameter when both are given.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgTone, ImgFilters, ImgJson, ImgMacro,
  ImgAdjust, ImgAdjustMore,
  ImgHueSat, (* huesat *)
  ImgGradMap, ImgShadowHigh; (* adjmore *)

(* 'curves', 'black-white', ... (MacroSlug of AdjustKindNames) *)
function AdjustKindSlug(K: TAdjustKind): string;
(* accepts the slug, the caption and 'colour' spellings *)
function AdjustKindFromSlug(const S: string; out K: TAdjustKind): Boolean;
(* every kind's slug separated by '|' *)
function AdjustKindChoices: string;

(* the settings as JSON (owned by the caller); WithData = False leaves the
   colour lookup's data and profile out (their sizes are given instead) *)
function AdjustParamsToJsonNode(const P: TAdjustParams; WithData: Boolean = True): TJsonNode;
function AdjustParamsToJson(const P: TAdjustParams; WithData: Boolean = True): string;
(* patches P from N (an object; its "kind" must be P.Kind); raises EMacroError *)
procedure AdjustPatchFromJson(var P: TAdjustParams; N: TJsonNode);
(* complete parameters from JSON text with a "kind" (defaults for the rest);
   raises EMacroError *)
function AdjustParamsFromJson(const S: string): TAdjustParams;

(* macro parameters that make adjust.add create P (kind and full settings) *)
procedure AdjustAddToParams(const P: TAdjustParams; MP: TMacroParams);
(* macro parameters that make adjust.set give the active layer P *)
procedure AdjustSetToParams(const P: TAdjustParams; MP: TMacroParams);

const
  AdjustAddId = 'adjust.add';
  AdjustSetId = 'adjust.set';
  AdjustGetId = 'adjust.get';

implementation

uses
  ImgLayers,
  ImgAdjustPs; (* curvesbc *)

var
  GFS: TFormatSettings;

const
  ChanKeys: array[TToneChannel] of string = ('rgb', 'red', 'green', 'blue', 'alpha');
  BalanceKeys: array[0..2] of string = ('shadows', 'midtones', 'highlights');
  MixerKeys: array[0..2] of string = ('red', 'green', 'blue');
  BWKeys: array[0..5] of string = ('reds', 'yellows', 'greens', 'cyans', 'blues', 'magentas');
  SelKeys: array[0..8] of string = ('reds', 'yellows', 'greens', 'cyans', 'blues', 'magentas',
    'whites', 'neutrals', 'blacks');
  (* typed parameters: the JSON key of the same name *)
  TypedInts: array[0..8] of string = ('brightness', 'contrast', 'hue', 'saturation',
    'lightness', 'vibrance', 'threshold', 'levels', 'density');
  TypedFloats: array[0..2] of string = ('exposure', 'offset', 'gamma');

(* ====================================================================== *)
(* kinds                                                                   *)
(* ====================================================================== *)

function AdjustKindSlug(K: TAdjustKind): string;
begin
  Result := MacroSlug(AdjustKindNames[K]);
end;

function AdjustKindFromSlug(const S: string; out K: TAdjustKind): Boolean;
var
  T: string;
  I: TAdjustKind;
begin
  T := MacroSlug(StringReplace(LowerCase(S), 'colour', 'color', [rfReplaceAll]));
  if T = 'black-and-white' then T := 'black-white';
  for I := Low(TAdjustKind) to High(TAdjustKind) do
    if AdjustKindSlug(I) = T then
    begin
      K := I;
      Exit(True);
    end;
  K := akLevels;
  Result := False;
end;

function AdjustKindChoices: string;
var
  K: TAdjustKind;
begin
  Result := '';
  for K := Low(TAdjustKind) to High(TAdjustKind) do
  begin
    if Result <> '' then Result := Result + '|';
    Result := Result + AdjustKindSlug(K);
  end;
end;

(* ====================================================================== *)
(* writing                                                                 *)
(* ====================================================================== *)

(* a Single as the shortest number that reads back as the same Single *)
function SNum(V: Single): Double;
begin
  Result := StrToFloat(MacroFloatStr(V), GFS);
end;

function SameLevels(const A, B: TLevelsParams): Boolean;
begin
  Result := (A.InBlack = B.InBlack) and (A.InWhite = B.InWhite) and (A.Gamma = B.Gamma) and
    (A.OutBlack = B.OutBlack) and (A.OutWhite = B.OutWhite);
end;

function SameCurve(const A, B: TCurvePoints): Boolean;
var
  I: Integer;
begin
  Result := Length(A) = Length(B);
  if not Result then Exit;
  for I := 0 to High(A) do
    if (A[I].X <> B[I].X) or (A[I].Y <> B[I].Y) then Exit(False);
end;

function IntArr(N: TJsonNode; const Key: string; const V: array of Integer): TJsonNode;
var
  I: Integer;
begin
  Result := N.AddArray(Key);
  for I := 0 to High(V) do Result.Add(TJsonNode.NewInt(V[I]));
end;

(* ---- huesat: colorize and the colour ranges ---- *)
procedure HueSatExtraToJson(N: TJsonNode; const X: THueSatExtra);
var
  Q, A: TJsonNode;
  I: Integer;
begin
  N.AddBool('colorize', X.Colorize);
  N.AddInt('colorize_hue', X.ColHue);
  N.AddInt('colorize_saturation', X.ColSat);
  N.AddInt('colorize_lightness', X.ColLight);
  A := N.AddObject('ranges');
  for I := 0 to HsRangeCount - 1 do
  begin
    Q := A.AddObject(HsRangeKeys[I]);
    Q.AddInt('hue', X.Ranges[I].Hue);
    Q.AddInt('saturation', X.Ranges[I].Sat);
    Q.AddInt('lightness', X.Ranges[I].Light);
    IntArr(Q, 'range', [X.Ranges[I].A, X.Ranges[I].B, X.Ranges[I].C, X.Ranges[I].D]);
  end;
end;
(* ---- end huesat ---- *)

(* ---- adjmore: the gradient map's and Shadows/Highlights' settings ---- *)
const
  GmModelKeys: array[0..2] of string = ('rgb', 'hsb', 'lab');
  GmModelIds: array[0..2] of Integer = (GmModelRGB, GmModelHSB, GmModelLab);
  GmMethodKeys: array[0..3] of string = ('classic', 'perceptual', 'linear', 'smooth');
  GmMethodIds: array[0..3] of string = (GmMethodClassic, GmMethodPerceptual, GmMethodLinear,
    GmMethodSmooth);
  ShKeys: array[0..9] of string = ('shadow_amount', 'shadow_tone', 'shadow_radius',
    'highlight_amount', 'highlight_tone', 'highlight_radius', 'color', 'midtone',
    'black_clip', 'white_clip');

function ShGet(const S: TShParams; I: Integer): Single;
begin
  case I of
    0: Result := S.ShAmount;
    1: Result := S.ShTone;
    2: Result := S.ShRadius;
    3: Result := S.HiAmount;
    4: Result := S.HiTone;
    5: Result := S.HiRadius;
    6: Result := S.Color;
    7: Result := S.Midtone;
    8: Result := S.BlackClip;
  else
    Result := S.WhiteClip;
  end;
end;

procedure ShPut(var S: TShParams; I: Integer; V: Single);
begin
  case I of
    0: S.ShAmount := V;
    1: S.ShTone := V;
    2: S.ShRadius := V;
    3: S.HiAmount := V;
    4: S.HiTone := V;
    5: S.HiRadius := V;
    6: S.Color := V;
    7: S.Midtone := V;
    8: S.BlackClip := V;
  else
    S.WhiteClip := V;
  end;
end;

procedure ShRange(I: Integer; out AMin, AMax: Double);
begin
  case I of
    2, 5: begin AMin := 0; AMax := ShRadiusMax; end;
    6, 7: begin AMin := -100; AMax := 100; end;
    8, 9: begin AMin := 0; AMax := ShClipMax; end;
  else
    begin AMin := 0; AMax := 100; end;
  end;
end;

procedure GradMapToJson(N: TJsonNode; const P: TAdjustParams);
var
  X: TGradMapX;
  A, Q: TJsonNode;
  I: Integer;
begin
  X := GmEffective(P.GradX, P.GradStart, P.GradEnd);
  N.AddStr('name', GmName(X));
  for I := 0 to 3 do
    if GmMethodIds[I] = X.Method then N.AddStr('method', GmMethodKeys[I]);
  N.AddNum('smoothness', X.Smooth * 100 / 4096);
  A := N.AddArray('stops');
  for I := 0 to High(X.Stops) do
  begin
    Q := A.AddObject('');
    Q.AddNum('location', X.Stops[I].Loc * 100 / 4096);
    Q.AddInt('midpoint', X.Stops[I].Mid);
    Q.AddStr('color', MacroColorStr(X.Stops[I].Color));
  end;
  A := N.AddArray('opacity_stops');
  for I := 0 to High(X.Alphas) do
  begin
    Q := A.AddObject('');
    Q.AddNum('location', X.Alphas[I].Loc * 100 / 4096);
    Q.AddInt('midpoint', X.Alphas[I].Mid);
    Q.AddNum('opacity', X.Alphas[I].Opacity * 100 / 255);
  end;
  N.AddBool('dither', X.Dither);
  N.AddBool('noise', X.Noise);
  N.AddInt('seed', X.Seed);
  N.AddNum('roughness', X.Roughness * 100 / 4096);
  for I := 0 to 2 do
    if GmModelIds[I] = X.Model then N.AddStr('color_model', GmModelKeys[I]);
  A := N.AddArray('min');
  for I := 0 to 3 do A.Add(TJsonNode.NewNumber(X.MinC[I] * 100 / GmRangeMax));
  A := N.AddArray('max');
  for I := 0 to 3 do A.Add(TJsonNode.NewNumber(X.MaxC[I] * 100 / GmRangeMax));
  N.AddBool('restrict_colors', X.RestrictColors);
  N.AddBool('add_transparency', X.AddTransparency);
end;
(* ---- end adjmore ---- *)

function AdjustParamsToJsonNode(const P: TAdjustParams; WithData: Boolean): TJsonNode;
var
  N, A, Q: TJsonNode;
  C: TToneChannel;
  I, Idx: Integer;
  LR: TLevelsParams;
  CR: TCurvePoints;
  Info: TFilterInfo;
begin
  N := TJsonNode.NewObject;
  try
    N.AddStr('kind', AdjustKindSlug(P.Kind));
    case P.Kind of
      akLevels:
        begin
          LevelsReset(LR);
          for C := Low(TToneChannel) to High(TToneChannel) do
            if (C <> tcAlpha) or not SameLevels(P.Levels[C], LR) then
            begin
              Q := N.AddObject(ChanKeys[C]);
              Q.AddInt('in_black', P.Levels[C].InBlack);
              Q.AddInt('in_white', P.Levels[C].InWhite);
              Q.AddNum('gamma', SNum(P.Levels[C].Gamma));
              Q.AddInt('out_black', P.Levels[C].OutBlack);
              Q.AddInt('out_white', P.Levels[C].OutWhite);
            end;
        end;
      akCurves:
        begin
          CurveReset(CR);
          for C := Low(TToneChannel) to High(TToneChannel) do
            if (C <> tcAlpha) or not SameCurve(P.Curves.Points[C], CR) then
            begin
              A := N.AddArray(ChanKeys[C]);
              for I := 0 to High(P.Curves.Points[C]) do
                IntArr(A, '', [P.Curves.Points[C][I].X, P.Curves.Points[C][I].Y]);
            end;
        end;
      akBrightContrast:
        begin
          N.AddInt('brightness', P.Brightness);
          N.AddInt('contrast', P.Contrast);
          N.AddBool('use_legacy', not P.BcModern); (* curvesbc *)
        end;
      akHueSat:
        begin
          N.AddInt('hue', P.Hue);
          N.AddInt('saturation', P.Saturation);
          N.AddInt('lightness', P.Lightness);
          HueSatExtraToJson(N, P.HueSatX); (* huesat *)
        end;
      akColorBalance:
        begin
          for I := 0 to 2 do
            IntArr(N, BalanceKeys[I], [P.Balance[I][0], P.Balance[I][1], P.Balance[I][2]]);
          N.AddBool('preserve_luminosity', P.BalancePreserveLum);
        end;
      akExposure:
        begin
          N.AddNum('exposure', SNum(P.Exposure));
          N.AddNum('offset', SNum(P.ExpOffset));
          N.AddNum('gamma', SNum(P.ExpGamma));
          N.AddBool('linear', P.ExpLinear); (* adjmore *)
        end;
      akThreshold: N.AddInt('threshold', P.Threshold);
      akPosterize: N.AddInt('levels', P.PosterizeLevels);
      akGradientMap:
        begin
          N.AddStr('start', MacroColorStr(P.GradStart));
          N.AddStr('end', MacroColorStr(P.GradEnd));
          N.AddBool('reverse', P.GradReverse);
          GradMapToJson(N, P); (* adjmore *)
        end;
      akChannelMixer:
        begin
          for I := 0 to 2 do
            IntArr(N, MixerKeys[I], [P.Mixer[I][0], P.Mixer[I][1], P.Mixer[I][2], P.Mixer[I][3]]);
          N.AddBool('monochrome', P.Monochrome);
        end;
      akPhotoFilter:
        begin
          N.AddStr('color', MacroColorStr(P.PhotoColor));
          N.AddInt('density', P.PhotoDensity);
          N.AddBool('preserve_luminosity', P.PhotoPreserveLum);
        end;
      akFilter:
        begin
          N.AddStr('filter', P.FilterName);
          Q := N.AddObject('params');
          Idx := FindFilter(P.FilterName);
          if Idx >= 0 then
          begin
            Info := FilterInfo(Idx);
            for I := 0 to Min(2, Info.ParamCount - 1) do
              Q.AddNum(MacroSlug(Info.Params[I].Name), SNum(P.FilterParams[I]));
          end;
          N.AddStr('color', MacroColorStr(P.FilterColor));
          (* ---- adjmore ---- *)
          if SameText(P.FilterName, ShFilterName) then
          begin
            Q := N.AddObject('shadows_highlights');
            for I := 0 to 9 do
              Q.AddNum(ShKeys[I], SNum(ShGet(ShWithFilterParams(P.ShX, P.FilterParams[0],
                P.FilterParams[1], P.FilterParams[2]), I)));
          end;
          (* ---- end adjmore ---- *)
        end;
      akBlackWhite:
        begin
          for I := 0 to 5 do N.AddInt(BWKeys[I], P.More.BW[I]);
          N.AddBool('tint', P.More.BWTint);
          N.AddStr('tint_color', MacroColorStr(P.More.BWTintColor));
        end;
      akSelectiveColor:
        begin
          for I := 0 to 8 do
            IntArr(N, SelKeys[I], [P.More.Sel[I][0], P.More.Sel[I][1], P.More.Sel[I][2],
              P.More.Sel[I][3]]);
          N.AddBool('absolute', P.More.SelAbsolute);
        end;
      akVibrance:
        begin
          N.AddInt('vibrance', P.More.Vibrance);
          N.AddInt('saturation', P.More.VibSaturation);
        end;
      akColorLookup:
        begin
          N.AddStr('name', P.More.LutName);
          N.AddStr('format', P.More.LutFormat);
          if WithData then
          begin
            N.AddStr('data', B64Encode(P.More.LutFile));
            N.AddStr('profile', B64Encode(P.More.LutProfile));
          end
          else
          begin
            N.AddInt('data_bytes', Length(P.More.LutFile));
            N.AddInt('profile_bytes', Length(P.More.LutProfile));
            N.AddStr('note', 'data and profile left out; adjust.set keeps them unless given');
          end;
        end;
    end;
    Result := N;
    N := nil;
  finally
    N.Free;
  end;
end;

function AdjustParamsToJson(const P: TAdjustParams; WithData: Boolean): string;
var
  N: TJsonNode;
begin
  N := AdjustParamsToJsonNode(P, WithData);
  try
    Result := N.ToJson;
  finally
    N.Free;
  end;
end;

(* ====================================================================== *)
(* reading                                                                 *)
(* ====================================================================== *)

type
  TIntVec = array of Integer;

procedure Fail(K: TAdjustKind; const Msg: string);
begin
  raise EMacroError.Create(AdjustKindNames[K] + ' settings: ' + Msg);
end;

function JInt(K: TAdjustKind; const Key: string; V: TJsonNode; AMin, AMax: Integer): Integer;
begin
  if (V.Kind <> jkNumber) or (Frac(V.Num) <> 0) or (V.Num < AMin) or (V.Num > AMax) then
    Fail(K, Format('"%s" must be a whole number from %d to %d', [Key, AMin, AMax]));
  Result := Round(V.Num);
end;

function JFloat(K: TAdjustKind; const Key: string; V: TJsonNode; AMin, AMax: Double): Double;
var
  E: Double;
begin
  (* a little slack: a bound stored as a Single reads back as a nearby decimal *)
  E := 1E-6 * Max(1, Max(Abs(AMin), Abs(AMax)));
  if (V.Kind <> jkNumber) or IsNan(V.Num) or (V.Num < AMin - E) or (V.Num > AMax + E) then
    Fail(K, Format('"%s" must be a number from %s to %s', [Key, MacroFloatStr(AMin),
      MacroFloatStr(AMax)]));
  Result := EnsureRange(V.Num, AMin, AMax);
end;

function JBool(K: TAdjustKind; const Key: string; V: TJsonNode): Boolean;
begin
  if V.Kind <> jkBool then Fail(K, Format('"%s" must be true or false', [Key]));
  Result := V.Bool;
end;

function JStr(K: TAdjustKind; const Key: string; V: TJsonNode): string;
begin
  if V.Kind <> jkString then Fail(K, Format('"%s" must be a string', [Key]));
  Result := V.Str;
end;

function HexVal(C: Char): Integer;
begin
  case C of
    '0'..'9': Result := Ord(C) - Ord('0');
    'a'..'f': Result := Ord(C) - Ord('a') + 10;
    'A'..'F': Result := Ord(C) - Ord('A') + 10;
  else
    Result := -1;
  end;
end;

function JColor(K: TAdjustKind; const Key: string; V: TJsonNode): TPixel;
var
  T: string;
  I, H: Integer;
  B: array[0..3] of Integer;
  Ok: Boolean;
begin
  Result := clBlackPx;
  T := '';
  if V.Kind = jkString then T := Trim(V.Str);
  if (T <> '') and (T[1] = '#') then Delete(T, 1, 1);
  Ok := (Length(T) = 6) or (Length(T) = 8);
  B[3] := 255;
  if Ok then
    for I := 0 to Length(T) div 2 - 1 do
    begin
      H := HexVal(T[I * 2 + 1]);
      if (H < 0) or (HexVal(T[I * 2 + 2]) < 0) then
      begin
        Ok := False;
        Break;
      end;
      B[I] := H * 16 + HexVal(T[I * 2 + 2]);
    end;
  if not Ok then Fail(K, Format('"%s" must be a colour "#RRGGBB" or "#RRGGBBAA"', [Key]));
  Result.R := B[0];
  Result.G := B[1];
  Result.B := B[2];
  Result.A := B[3];
end;

function JInts(K: TAdjustKind; const Key: string; V: TJsonNode; Count, AMin, AMax: Integer): TIntVec;
var
  I: Integer;
begin
  Result := nil;
  if (V.Kind <> jkArray) or (V.Count <> Count) then
    Fail(K, Format('"%s" must be an array of %d whole numbers from %d to %d',
      [Key, Count, AMin, AMax]));
  SetLength(Result, Count);
  for I := 0 to Count - 1 do Result[I] := JInt(K, Key, V[I], AMin, AMax);
end;

function KeyIn(const Key: string; const Keys: array of string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(Keys) do
    if Keys[I] = Key then Exit(I);
  Result := -1;
end;

function ChanOf(const Key: string; out C: TToneChannel): Boolean;
var
  I: TToneChannel;
begin
  for I := Low(TToneChannel) to High(TToneChannel) do
    if ChanKeys[I] = Key then
    begin
      C := I;
      Exit(True);
    end;
  C := tcMaster;
  Result := False;
end;

procedure PatchLevels(K: TAdjustKind; const Key: string; V: TJsonNode; var L: TLevelsParams);
var
  I: Integer;
  S: string;
begin
  if V.Kind <> jkObject then
    Fail(K, Format('"%s" must be an object {"in_black","in_white","gamma","out_black","out_white"}', [Key]));
  for I := 0 to V.Count - 1 do
  begin
    S := V.Keys[I];
    if S = 'in_black' then L.InBlack := JInt(K, Key + '.' + S, V[I], 0, 254)
    else if S = 'in_white' then L.InWhite := JInt(K, Key + '.' + S, V[I], 1, 255)
    else if S = 'gamma' then L.Gamma := JFloat(K, Key + '.' + S, V[I], MinGamma, MaxGamma)
    else if S = 'out_black' then L.OutBlack := JInt(K, Key + '.' + S, V[I], 0, 255)
    else if S = 'out_white' then L.OutWhite := JInt(K, Key + '.' + S, V[I], 0, 255)
    else Fail(K, Format('"%s" has no "%s"; it takes in_black, in_white, gamma, out_black, out_white', [Key, S]));
  end;
  if L.InBlack >= L.InWhite then Fail(K, Format('"%s": in_black must be below in_white', [Key]));
end;

function ReadCurve(K: TAdjustKind; const Key: string; V: TJsonNode): TCurvePoints;
var
  I: Integer;
  Pt: TIntVec;
begin
  Result := nil;
  if (V.Kind <> jkArray) or (V.Count < 2) or (V.Count > 256) then
    Fail(K, Format('"%s" must be an array of 2 to 256 points [x, y] (0..255)', [Key]));
  SetLength(Result, V.Count);
  for I := 0 to V.Count - 1 do
  begin
    Pt := JInts(K, Key + ' point', V[I], 2, 0, 255);
    Result[I].X := Pt[0];
    Result[I].Y := Pt[1];
  end;
  Result := CurveNormalize(Result);
  if Length(Result) < 2 then Fail(K, Format('"%s" needs at least two points with different x', [Key]));
end;

procedure ClearCompiledLut(var M: TAdjustMore);
var
  I: Integer;
begin
  M.LutReady := False;
  M.LutOk := False;
  for I := 0 to 2 do
  begin
    M.LA[I] := nil;
    M.LM[I] := nil;
    M.LB[I] := nil;
    M.LGrid[I] := 0;
  end;
  M.LClut := nil;
  M.LHasMat := False;
  FillChar(M.LMat, SizeOf(M.LMat), 0);
end;

function ReadFileBytes(const FileName: string): TBytes;
var
  F: TFileStream;
begin
  Result := nil;
  F := TFileStream.Create(FileName, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(Result, F.Size);
    if Length(Result) > 0 then F.ReadBuffer(Result[0], Length(Result));
  finally
    F.Free;
  end;
end;

procedure PatchLookup(var M: TAdjustMore; N: TJsonNode; out Changed: Boolean);
const
  K = akColorLookup;
var
  I: Integer;
  S, FN: string;
  B: TBytes;
begin
  Changed := False;
  FN := '';
  for I := 0 to N.Count - 1 do
  begin
    S := N.Keys[I];
    if S = 'kind' then Continue;
    if S = 'name' then M.LutName := JStr(K, S, N[I])
    else if S = 'format' then
    begin
      M.LutFormat := UpperCase(JStr(K, S, N[I]));
      if KeyIn(M.LutFormat, ['', 'CUBE', '3DL', 'LOOK']) < 0 then
        Fail(K, '"format" must be "CUBE", "3DL", "LOOK" or ""');
      Changed := True;
    end
    else if (S = 'data') or (S = 'profile') then
    begin
      try
        B := B64Decode(JStr(K, S, N[I]));
      except
        on E: EJsonError do
        begin
          Fail(K, Format('"%s" is not base64: %s', [S, E.Message]));
          B := nil;
        end;
      end;
      if S = 'data' then M.LutFile := B else M.LutProfile := B;
      Changed := True;
    end
    else if S = 'file' then FN := JStr(K, S, N[I])
    else if (S = 'data_bytes') or (S = 'profile_bytes') or (S = 'note') then
      (* what adjust.get writes without the data: ignored *)
    else
      Fail(K, Format('there is no setting "%s"; the settings are file, data, format, profile, name', [S]));
  end;
  if FN <> '' then
  begin
    if not FileExists(FN) then Fail(K, Format('the file "%s" does not exist', [FN]));
    try
      B := ReadFileBytes(FN);
    except
      on E: Exception do
      begin
        Fail(K, Format('cannot read "%s": %s', [FN, E.Message]));
        B := nil;
      end;
    end;
    if not MoreLoadLutFile(M, B, FN) then
      Fail(K, Format('"%s" is not a .cube or .3dl lookup table that can be read', [FN]));
    Changed := True;
  end;
end;

(* ---- huesat: one key of the hue-saturation settings beyond hue,
   saturation and lightness; False when S is no such key ---- *)
function PatchHueSatExtra(var X: THueSatExtra; const S: string; V: TJsonNode): Boolean;
const
  K = akHueSat;
var
  I, J, Idx: Integer;
  R: THsRange;
  Q: TJsonNode;
  W: TIntVec;
  Key: string;
begin
  Result := True;
  if S = 'colorize' then X.Colorize := JBool(K, S, V)
  else if S = 'colorize_hue' then X.ColHue := JInt(K, S, V, 0, 360) mod 360
  else if S = 'colorize_saturation' then X.ColSat := JInt(K, S, V, 0, 100)
  else if S = 'colorize_lightness' then X.ColLight := JInt(K, S, V, -100, 100)
  else if S = 'ranges' then
  begin
    if V.Kind <> jkObject then
      Fail(K, '"ranges" must be an object {"reds": {...}, "yellows": ..., "magentas": ...}');
    for I := 0 to V.Count - 1 do
    begin
      Idx := KeyIn(V.Keys[I], HsRangeKeys);
      if Idx < 0 then
        Fail(K, Format('"ranges" has no "%s"; the ranges are reds, yellows, greens, cyans, blues, magentas',
          [V.Keys[I]]));
      Q := V[I];
      Key := 'ranges.' + V.Keys[I];
      if Q.Kind <> jkObject then
        Fail(K, Format('"%s" must be an object {"hue","saturation","lightness","range"}', [Key]));
      R := X.Ranges[Idx];
      for J := 0 to Q.Count - 1 do
      begin
        if Q.Keys[J] = 'hue' then R.Hue := JInt(K, Key + '.hue', Q[J], -180, 180)
        else if Q.Keys[J] = 'saturation' then R.Sat := JInt(K, Key + '.saturation', Q[J], -100, 100)
        else if Q.Keys[J] = 'lightness' then R.Light := JInt(K, Key + '.lightness', Q[J], -100, 100)
        else if Q.Keys[J] = 'range' then
        begin
          W := JInts(K, Key + '.range', Q[J], 4, 0, 359);
          if not HsRangeSlidersValid(W[0], W[1], W[2], W[3]) then
            Fail(K, Format('"%s.range" [%d, %d, %d, %d] must be in order going round the circle ' +
              '(begin ramp, begin, end, end ramp)', [Key, W[0], W[1], W[2], W[3]]));
          R.A := W[0];
          R.B := W[1];
          R.C := W[2];
          R.D := W[3];
        end
        else
          Fail(K, Format('"%s" has no "%s"; it takes hue, saturation, lightness, range', [Key, Q.Keys[J]]));
      end;
      X.Ranges[Idx] := R;
    end;
  end
  else Result := False;
end;
(* ---- end huesat ---- *)

(* ---- adjmore: one key of the gradient map beyond start, end and reverse;
   False when S is no such key ---- *)
function PatchGradMap(var P: TAdjustParams; const S: string; V: TJsonNode): Boolean;
const
  K = akGradientMap;
var
  I, J, Idx: Integer;
  Q: TJsonNode;
  Key, T: string;
  St: TGmStop;
begin
  Result := True;
  if S = 'name' then GmSetName(P.GradX, JStr(K, S, V))
  else if S = 'method' then
  begin
    T := LowerCase(JStr(K, S, V));
    Idx := KeyIn(T, GmMethodKeys);
    if Idx < 0 then Fail(K, '"method" must be "classic", "perceptual", "linear" or "smooth"');
    P.GradX.Method := GmMethodIds[Idx];
    if (P.GradX.Method <> GmMethodClassic) and (P.GradX.Version < 3) then P.GradX.Version := 3;
  end
  else if S = 'smoothness' then P.GradX.Smooth := Round(JFloat(K, S, V, 0, 100) * 40.96)
  else if S = 'dither' then P.GradX.Dither := JBool(K, S, V)
  else if S = 'noise' then P.GradX.Noise := JBool(K, S, V)
  else if S = 'seed' then
  begin
    if (V.Kind <> jkNumber) or (Frac(V.Num) <> 0) or (V.Num < 0) or (V.Num > 4294967295.0) then
      Fail(K, '"seed" must be a whole number from 0 to 4294967295');
    P.GradX.Seed := Cardinal(Round(V.Num));
  end
  else if S = 'roughness' then P.GradX.Roughness := Round(JFloat(K, S, V, 0, 100) * 40.96)
  else if S = 'color_model' then
  begin
    Idx := KeyIn(LowerCase(JStr(K, S, V)), GmModelKeys);
    if Idx < 0 then Fail(K, '"color_model" must be "rgb", "hsb" or "lab"');
    P.GradX.Model := GmModelIds[Idx];
  end
  else if (S = 'min') or (S = 'max') then
  begin
    if (V.Kind <> jkArray) or (V.Count <> 4) then
      Fail(K, Format('"%s" must be an array of 4 numbers from 0 to 100 (%%)', [S]));
    for I := 0 to 3 do
      if S = 'min' then P.GradX.MinC[I] := Round(JFloat(K, S, V[I], 0, 100) * GmRangeMax / 100)
      else P.GradX.MaxC[I] := Round(JFloat(K, S, V[I], 0, 100) * GmRangeMax / 100);
  end
  else if S = 'restrict_colors' then P.GradX.RestrictColors := JBool(K, S, V)
  else if S = 'add_transparency' then P.GradX.AddTransparency := JBool(K, S, V)
  else if S = 'stops' then
  begin
    if (V.Kind <> jkArray) or (V.Count < 2) or (V.Count > 256) then
      Fail(K, '"stops" must be an array of 2 to 256 objects {"location","midpoint","color"}');
    P.GradX.Stops := nil;
    SetLength(P.GradX.Stops, V.Count);
    for I := 0 to V.Count - 1 do
    begin
      Q := V[I];
      Key := Format('stops[%d]', [I]);
      if Q.Kind <> jkObject then Fail(K, Format('"%s" must be an object {"location","midpoint","color"}', [Key]));
      St := GmStop(Round(I * 4096 / (V.Count - 1)), 50, clBlackPx);
      for J := 0 to Q.Count - 1 do
        if Q.Keys[J] = 'location' then St.Loc := Round(JFloat(K, Key + '.location', Q[J], 0, 100) * 40.96)
        else if Q.Keys[J] = 'midpoint' then St.Mid := Round(JFloat(K, Key + '.midpoint', Q[J], 0, 100))
        else if Q.Keys[J] = 'color' then St := GmStop(St.Loc, St.Mid, JColor(K, Key + '.color', Q[J]))
        else Fail(K, Format('"%s" has no "%s"; it takes location, midpoint, color', [Key, Q.Keys[J]]));
      P.GradX.Stops[I] := St;
    end;
    GmNormalize(P.GradX);
    (* the older settings' alpha stays (it does not change the result) *)
    St.Color := GmFirstColor(P.GradX);
    St.Color.A := P.GradStart.A;
    P.GradStart := St.Color;
    St.Color := GmLastColor(P.GradX);
    St.Color.A := P.GradEnd.A;
    P.GradEnd := St.Color;
  end
  else if S = 'opacity_stops' then
  begin
    if (V.Kind <> jkArray) or (V.Count < 2) or (V.Count > 256) then
      Fail(K, '"opacity_stops" must be an array of 2 to 256 objects {"location","midpoint","opacity"}');
    P.GradX.Alphas := nil;
    SetLength(P.GradX.Alphas, V.Count);
    for I := 0 to V.Count - 1 do
    begin
      Q := V[I];
      Key := Format('opacity_stops[%d]', [I]);
      if Q.Kind <> jkObject then
        Fail(K, Format('"%s" must be an object {"location","midpoint","opacity"}', [Key]));
      P.GradX.Alphas[I].Loc := Round(I * 4096 / (V.Count - 1));
      P.GradX.Alphas[I].Mid := 50;
      P.GradX.Alphas[I].Opacity := 255;
      for J := 0 to Q.Count - 1 do
        if Q.Keys[J] = 'location' then
          P.GradX.Alphas[I].Loc := Round(JFloat(K, Key + '.location', Q[J], 0, 100) * 40.96)
        else if Q.Keys[J] = 'midpoint' then
          P.GradX.Alphas[I].Mid := Round(JFloat(K, Key + '.midpoint', Q[J], 0, 100))
        else if Q.Keys[J] = 'opacity' then
          P.GradX.Alphas[I].Opacity := Round(JFloat(K, Key + '.opacity', Q[J], 0, 100) * 2.55)
        else Fail(K, Format('"%s" has no "%s"; it takes location, midpoint, opacity', [Key, Q.Keys[J]]));
    end;
    GmNormalize(P.GradX);
  end
  else Result := False;
end;

procedure PatchShadowHigh(var P: TAdjustParams; V: TJsonNode);
const
  K = akFilter;
var
  I, J, Idx: Integer;
  Lo, Hi: Double;
  S: string;
begin
  if not SameText(P.FilterName, ShFilterName) then
    Fail(K, '"shadows_highlights" is only for the Shadows/Highlights filter');
  if V.Kind <> jkObject then Fail(K, '"shadows_highlights" must be an object');
  P.ShX := ShWithFilterParams(P.ShX, P.FilterParams[0], P.FilterParams[1], P.FilterParams[2]);
  for I := 0 to V.Count - 1 do
  begin
    Idx := KeyIn(V.Keys[I], ShKeys);
    if Idx < 0 then
    begin
      S := '';
      for J := 0 to 9 do
      begin
        if S <> '' then S := S + ', ';
        S := S + ShKeys[J];
      end;
      Fail(K, Format('"shadows_highlights" has no "%s"; it takes %s', [V.Keys[I], S]));
    end;
    ShRange(Idx, Lo, Hi);
    ShPut(P.ShX, Idx, JFloat(K, 'shadows_highlights.' + V.Keys[I], V[I], Lo, Hi));
  end;
  P.FilterParams[0] := P.ShX.ShAmount;
  P.FilterParams[1] := P.ShX.HiAmount;
  P.FilterParams[2] := P.ShX.ShRadius;
end;
(* ---- end adjmore ---- *)

procedure AdjustPatchFromJson(var P: TAdjustParams; N: TJsonNode);
var
  K, K2: TAdjustKind;
  I, J, Idx, PI_: Integer;
  S: string;
  V, Q: TJsonNode;
  C: TToneChannel;
  W: TIntVec;
  Info: TFilterInfo;
  LutChanged, Known: Boolean;
  Lev: TLevelsParams;
begin
  K := P.Kind;
  if (N = nil) or (N.Kind <> jkObject) then Fail(K, 'the settings must be a JSON object');
  V := N.Find('kind');
  if V <> nil then
  begin
    if (V.Kind <> jkString) or not AdjustKindFromSlug(V.Str, K2) then
      Fail(K, '"kind" must be one of ' + StringReplace(AdjustKindChoices, '|', ', ', [rfReplaceAll]));
    if K2 <> K then
      Fail(K, Format('"kind" is "%s" but the layer is %s', [V.Str, AdjustKindSlug(K)]));
  end;
  if K = akColorLookup then
  begin
    PatchLookup(P.More, N, LutChanged);
    if LutChanged then
    begin
      ClearCompiledLut(P.More);
      if ((Length(P.More.LutFile) > 0) or (Length(P.More.LutProfile) > 0)) and
        not MoreCompileLut(P.More) then
        Fail(K, 'the lookup table (data / profile) cannot be read');
    end;
    Exit;
  end;
  (* a new filter starts from that filter's defaults, before its params *)
  if K = akFilter then
  begin
    V := N.Find('filter');
    if V <> nil then
    begin
      S := JStr(K, 'filter', V);
      Idx := FindFilter(S);
      if Idx < 0 then Fail(K, Format('there is no effect "%s"', [S]));
      if not SameText(FilterInfo(Idx).Name, P.FilterName) then
      begin
        S := FilterInfo(Idx).Name;
        P.FilterName := S;
        for J := 0 to 2 do P.FilterParams[J] := AdjustFilterDefaults(S).FilterParams[J];
        P.ShX := AdjustFilterDefaults(S).ShX; (* adjmore *)
      end;
    end;
  end;
  for I := 0 to N.Count - 1 do
  begin
    S := N.Keys[I];
    V := N[I];
    if S = 'kind' then Continue;
    Known := True;
    case K of
      akLevels:
        if ChanOf(S, C) then
        begin
          Lev := P.Levels[C];
          PatchLevels(K, S, V, Lev);
          P.Levels[C] := Lev;
        end
        else Known := False;
      akCurves:
        if ChanOf(S, C) then P.Curves.Points[C] := ReadCurve(K, S, V)
        else Known := False;
      akBrightContrast:
        (* curvesbc: use_legacy false = Photoshop's modern form (brightness
           -150..150, contrast -50..100); legacy: -100..100 each *)
        if S = 'brightness' then P.Brightness := JInt(K, S, V, -150, 150)
        else if S = 'contrast' then P.Contrast := JInt(K, S, V, -100, 100)
        else if S = 'use_legacy' then P.BcModern := not JBool(K, S, V)
        else Known := False;
      akHueSat:
        if S = 'hue' then P.Hue := JInt(K, S, V, -180, 180)
        else if S = 'saturation' then P.Saturation := JInt(K, S, V, -100, 100)
        else if S = 'lightness' then P.Lightness := JInt(K, S, V, -100, 100)
        else Known := PatchHueSatExtra(P.HueSatX, S, V); (* huesat *)
      akColorBalance:
        if KeyIn(S, BalanceKeys) >= 0 then
        begin
          W := JInts(K, S, V, 3, -100, 100);
          for J := 0 to 2 do P.Balance[KeyIn(S, BalanceKeys)][J] := W[J];
        end
        else if S = 'preserve_luminosity' then P.BalancePreserveLum := JBool(K, S, V)
        else Known := False;
      akExposure:
        if S = 'exposure' then P.Exposure := JFloat(K, S, V, -20, 20)
        else if S = 'offset' then P.ExpOffset := JFloat(K, S, V, -1, 1)
        else if S = 'gamma' then P.ExpGamma := JFloat(K, S, V, MinGamma, MaxGamma)
        else if S = 'linear' then P.ExpLinear := JBool(K, S, V) (* adjmore *)
        else Known := False;
      akThreshold:
        if S = 'threshold' then P.Threshold := JInt(K, S, V, 0, 255)
        else Known := False;
      akPosterize:
        if S = 'levels' then P.PosterizeLevels := JInt(K, S, V, 2, 64)
        else Known := False;
      akGradientMap:
        (* adjmore: start / end are the first and last stop colours *)
        if S = 'start' then
        begin
          P.GradStart := JColor(K, S, V);
          P.GradX := GmEffective(P.GradX, P.GradStart, P.GradEnd);
        end
        else if S = 'end' then
        begin
          P.GradEnd := JColor(K, S, V);
          P.GradX := GmEffective(P.GradX, P.GradStart, P.GradEnd);
        end
        else if S = 'reverse' then P.GradReverse := JBool(K, S, V)
        else Known := PatchGradMap(P, S, V); (* adjmore *)
      akChannelMixer:
        if KeyIn(S, MixerKeys) >= 0 then
        begin
          W := JInts(K, S, V, 4, -200, 200);
          for J := 0 to 3 do P.Mixer[KeyIn(S, MixerKeys)][J] := W[J];
        end
        else if S = 'monochrome' then P.Monochrome := JBool(K, S, V)
        else Known := False;
      akPhotoFilter:
        if S = 'color' then P.PhotoColor := JColor(K, S, V)
        else if S = 'density' then P.PhotoDensity := JInt(K, S, V, 0, 100)
        else if S = 'preserve_luminosity' then P.PhotoPreserveLum := JBool(K, S, V)
        else Known := False;
      akFilter:
        if S = 'filter' then (* done above *)
        else if S = 'color' then P.FilterColor := JColor(K, S, V)
        else if S = 'shadows_highlights' then PatchShadowHigh(P, V) (* adjmore *)
        else if S = 'params' then
        begin
          Idx := FindFilter(P.FilterName);
          if Idx < 0 then Fail(K, 'set "filter" (an effect name) first');
          Info := FilterInfo(Idx);
          if V.Kind <> jkObject then Fail(K, '"params" must be an object of the effect''s parameters');
          for J := 0 to V.Count - 1 do
          begin
            PI_ := -1;
            for Idx := 0 to Min(2, Info.ParamCount - 1) do
              if MacroSlug(Info.Params[Idx].Name) = V.Keys[J] then PI_ := Idx;
            if PI_ < 0 then
            begin
              S := '';
              for Idx := 0 to Min(2, Info.ParamCount - 1) do
              begin
                if S <> '' then S := S + ', ';
                S := S + MacroSlug(Info.Params[Idx].Name);
              end;
              if S = '' then S := 'none';
              Fail(K, Format('%s has no parameter "%s" (its parameters: %s)',
                [Info.Name, V.Keys[J], S]));
            end;
            P.FilterParams[PI_] := JFloat(K, 'params.' + V.Keys[J], V[J],
              Info.Params[PI_].MinValue, Info.Params[PI_].MaxValue);
          end;
        end
        else Known := False;
      akBlackWhite:
        if KeyIn(S, BWKeys) >= 0 then P.More.BW[KeyIn(S, BWKeys)] := JInt(K, S, V, -200, 300)
        else if S = 'tint' then P.More.BWTint := JBool(K, S, V)
        else if S = 'tint_color' then P.More.BWTintColor := JColor(K, S, V)
        else Known := False;
      akSelectiveColor:
        if KeyIn(S, SelKeys) >= 0 then
        begin
          W := JInts(K, S, V, 4, -100, 100);
          for J := 0 to 3 do P.More.Sel[KeyIn(S, SelKeys)][J] := W[J];
        end
        else if S = 'absolute' then P.More.SelAbsolute := JBool(K, S, V)
        else Known := False;
      akVibrance:
        if S = 'vibrance' then P.More.Vibrance := JInt(K, S, V, -100, 100)
        else if S = 'saturation' then P.More.VibSaturation := JInt(K, S, V, -100, 100)
        else Known := False;
    else
      Known := False;
    end;
    if not Known then
    begin
      Q := AdjustParamsToJsonNode(AdjustDefaults(K), False);
      try
        S := '';
        for J := 0 to Q.Count - 1 do
          if Q.Keys[J] <> 'kind' then
          begin
            if S <> '' then S := S + ', ';
            S := S + Q.Keys[J];
          end;
      finally
        Q.Free;
      end;
      if K = akLevels then S := 'rgb, red, green, blue, alpha';
      if K = akCurves then S := 'rgb, red, green, blue, alpha';
      if S = '' then S := 'none';
      Fail(K, Format('there is no setting "%s"; the settings are: %s', [N.Keys[I], S]));
    end;
  end;
  (* ---- curvesbc ---- the ranges of the form *)
  if K = akBrightContrast then
  begin
    if P.BcModern then
    begin
      if (P.Contrast < PsContrastMinModern) or (P.Contrast > PsContrastMaxModern) then
        Fail(K, Format('"contrast" must be %d..%d (use_legacy false)', [PsContrastMinModern, PsContrastMaxModern]));
    end
    else if (P.Brightness < -100) or (P.Brightness > 100) then
      Fail(K, '"brightness" must be -100..100 (use_legacy true; -150..150 with use_legacy false)');
  end;
  (* ---- end curvesbc ---- *)
  (* ---- adjmore: Shadows/Highlights keeps all its settings in ShX ---- *)
  if (K = akFilter) and SameText(P.FilterName, ShFilterName) then
    P.ShX := ShWithFilterParams(P.ShX, P.FilterParams[0], P.FilterParams[1], P.FilterParams[2]);
  (* ---- end adjmore ---- *)
end;

function ParseObject(const S: string): TJsonNode;
begin
  Result := nil;
  if Trim(S) = '' then
  begin
    Result := TJsonNode.NewObject;
    Exit;
  end;
  try
    Result := JsonParse(S);
  except
    on E: Exception do raise EMacroError.Create('settings: not valid JSON (' + E.Message + ')');
  end;
  if Result.Kind <> jkObject then
  begin
    FreeAndNil(Result);
    raise EMacroError.Create('settings: must be a JSON object {"kind": ..., ...}');
  end;
end;

function DefaultsOf(K: TAdjustKind): TAdjustParams;
begin
  if K = akFilter then Result := AdjustFilterDefaults('Gaussian Blur')
  else Result := AdjustDefaults(K);
end;

function AdjustParamsFromJson(const S: string): TAdjustParams;
var
  N, V: TJsonNode;
  K: TAdjustKind;
begin
  N := ParseObject(S);
  try
    V := N.Find('kind');
    if (V = nil) or (V.Kind <> jkString) or not AdjustKindFromSlug(V.Str, K) then
      raise EMacroError.Create('settings: "kind" must be one of ' +
        StringReplace(AdjustKindChoices, '|', ', ', [rfReplaceAll]));
    Result := DefaultsOf(K);
    AdjustPatchFromJson(Result, N);
  finally
    N.Free;
  end;
end;

(* ====================================================================== *)
(* macro parameters                                                        *)
(* ====================================================================== *)

procedure AdjustAddToParams(const P: TAdjustParams; MP: TMacroParams);
begin
  MP.SetStr('kind', AdjustKindSlug(P.Kind));
  if P.Kind <> akInvert then MP.SetStr('settings', AdjustParamsToJson(P));
end;

procedure AdjustSetToParams(const P: TAdjustParams; MP: TMacroParams);
begin
  MP.SetStr('settings', AdjustParamsToJson(P));
end;

(* the settings of a command: the settings text with the typed parameters
   laid over it; Base gives the kind (and the values left out) *)
function CommandParams(const Base: TAdjustParams; P: TMacroParams): TAdjustParams;
var
  N: TJsonNode;
  I: Integer;
begin
  N := ParseObject(P.Str('settings'));
  try
    for I := 0 to High(TypedInts) do
      if P.Has(TypedInts[I]) then N.AddInt(TypedInts[I], P.Int(TypedInts[I]));
    for I := 0 to High(TypedFloats) do
      if P.Has(TypedFloats[I]) then N.AddNum(TypedFloats[I], P.Float(TypedFloats[I]));
    if P.Has('color') then N.AddStr('color', MacroColorStr(P.Color('color')));
    if P.Has('filter') then N.AddStr('filter', P.Str('filter'));
    Result := AdjustParamsCopy(Base);
    AdjustPatchFromJson(Result, N);
  finally
    N.Free;
  end;
end;

(* the kind a command asks for: the kind parameter and / or the settings'
   "kind"; False when neither gives one *)
function CommandKind(P: TMacroParams; out K: TAdjustKind): Boolean;
var
  N, V: TJsonNode;
  K2: TAdjustKind;
  HasK: Boolean;
begin
  HasK := P.Has('kind');
  K := akLevels;
  if HasK and not AdjustKindFromSlug(P.Str('kind'), K) then
    raise EMacroError.CreateFmt('Unknown adjustment kind "%s"', [P.Str('kind')]);
  N := ParseObject(P.Str('settings'));
  try
    V := N.Find('kind');
    if V <> nil then
    begin
      if (V.Kind <> jkString) or not AdjustKindFromSlug(V.Str, K2) then
        raise EMacroError.Create('settings: "kind" must be one of ' +
          StringReplace(AdjustKindChoices, '|', ', ', [rfReplaceAll]));
      if HasK and (K2 <> K) then
        raise EMacroError.CreateFmt('settings: "kind" is "%s" but kind=%s', [V.Str, P.Str('kind')]);
      K := K2;
      HasK := True;
    end;
  finally
    N.Free;
  end;
  Result := HasK;
end;

function BlendOf(P: TMacroParams; out B: TBlendMode): Boolean;
var
  M: TBlendMode;
begin
  B := bmNormal;
  Result := P.Has('blend');
  if not Result then Exit;
  for M := Low(TBlendMode) to High(TBlendMode) do
    if SameText(MacroSlug(BlendModeName(M)), P.Str('blend')) then
    begin
      B := M;
      if B = bmPassThrough then raise EMacroError.Create('Pass Through is for groups only');
      Exit;
    end;
  raise EMacroError.CreateFmt('Unknown blend mode "%s"', [P.Str('blend')]);
end;

function BlendChoices: string;
var
  M: TBlendMode;
begin
  Result := '';
  for M := Low(TBlendMode) to High(TBlendMode) do
    if M <> bmPassThrough then
    begin
      if Result <> '' then Result := Result + '|';
      Result := Result + MacroSlug(BlendModeName(M));
    end;
end;

(* ====================================================================== *)
(* commands                                                                *)
(* ====================================================================== *)

procedure ExecAdd(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  K: TAdjustKind;
  AP: TAdjustParams;
  B: TBlendMode;
  HasBlend: Boolean;
  Pos_, Above, OldActive, I: Integer;
  A: TAdjustmentObject;
begin
  (* everything is checked before the document changes *)
  if not CommandKind(P, K) then
    raise EMacroError.Create('Give the adjustment kind (kind=curves, ...)');
  AP := CommandParams(DefaultsOf(K), P);
  HasBlend := BlendOf(P, B);
  if Doc.Count = 0 then raise EMacroError.Create('There is no object');
  Pos_ := 0;
  if P.Str('position', 'above-active') = 'top' then Pos_ := 1
  else if P.Str('position', 'above-active') = 'above-index' then Pos_ := 2;
  Above := Doc.ActiveIndex;
  if Pos_ = 1 then Above := Doc.Count - 1
  else if Pos_ = 2 then
  begin
    if not P.Has('index') then raise EMacroError.Create('position=above-index needs index');
    Above := P.Int('index');
    if Above >= Doc.Count then
      raise EMacroError.CreateFmt('There is no object %d (0..%d)', [Above, Doc.Count - 1]);
  end;
  OldActive := Doc.ActiveIndex;
  Doc.ActiveIndex := Above;
  A := AddAdjustmentLayer(Doc, AP, P.Str('name', ''));
  if P.Str('mask', 'selection') = 'full' then AdjustMaskReset(Doc, A);
  if P.Has('opacity') then A.Opacity := P.Int('opacity');
  if HasBlend then A.BlendMode := B;
  if P.Bool('clip', False) then
  begin
    I := Doc.ActiveIndex;
    SetClipped(Doc, I, True);
    if not Doc[I].Clipped then
    begin
      (* nothing to clip to: the layer goes again *)
      Doc.DeleteObject(I);
      Doc.ActiveIndex := OldActive;
      raise EMacroError.Create('The new adjustment layer has nothing below it to clip to');
    end;
  end;
end;

function TargetIndex(Doc: TImgDocument; P: TMacroParams): Integer;
begin
  if P.Has('index') then Result := P.Int('index') else Result := Doc.ActiveIndex;
  if (Result < 0) or (Result >= Doc.Count) then
    raise EMacroError.CreateFmt('There is no object %d', [Result]);
  if AdjustmentAt(Doc, Result) = nil then
  begin
    if P.Has('index') then
      raise EMacroError.CreateFmt('Object %d ("%s") is not an adjustment layer',
        [Result, Doc[Result].Name])
    else
      raise EMacroError.Create('The active object is not an adjustment layer');
  end;
end;

procedure ExecSet(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  I: Integer;
  A: TAdjustmentObject;
  K: TAdjustKind;
  Base, AP: TAdjustParams;
  B: TBlendMode;
  HasBlend, AutoName: Boolean;
begin
  I := TargetIndex(Doc, P);
  A := AdjustmentAt(Doc, I);
  Base := A.Params;
  if CommandKind(P, K) and (K <> Base.Kind) then Base := DefaultsOf(K);
  AP := CommandParams(Base, P);
  HasBlend := BlendOf(P, B);
  (* clipping first: it is the one change that can still fail *)
  if P.Has('clip') and (P.Bool('clip') <> A.Clipped) then
  begin
    SetClipped(Doc, I, P.Bool('clip'));
    if A.Clipped <> P.Bool('clip') then
      raise EMacroError.Create('The adjustment layer has nothing below it to clip to');
  end;
  AutoName := A.Name = AdjustParamsCaption(A.Params);
  if not AdjustParamsEqual(AP, A.Params) then A.Params := AP;
  if P.Has('name') then A.Name := P.Str('name')
  else if AutoName then A.Name := AdjustParamsCaption(AP);
  if P.Has('opacity') then A.Opacity := P.Int('opacity');
  if HasBlend then A.BlendMode := B;
  if P.Has('visible') then A.Visible := P.Bool('visible');
end;

function QueryGet(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams): string;
var
  N, L: TJsonNode;
  I: Integer;
  K: TAdjustKind;
  A: TAdjustmentObject;
begin
  N := TJsonNode.NewObject;
  try
    N.AddBool('ok', True);
    if P.Has('kind') and not P.Has('index') then
    begin
      if not AdjustKindFromSlug(P.Str('kind'), K) then
        raise EMacroError.CreateFmt('Unknown adjustment kind "%s"', [P.Str('kind')]);
      N.AddStr('note', 'the defaults of this kind');
      N.Add('settings', AdjustParamsToJsonNode(DefaultsOf(K), P.Bool('data', False)));
    end
    else
    begin
      if not P.Has('index') and (AdjustmentAt(Doc, Doc.ActiveIndex) = nil) then
      begin
        L := TJsonNode.NewArray;
        try
          for I := 0 to Doc.Count - 1 do
            if AdjustmentAt(Doc, I) <> nil then L.Add(TJsonNode.NewInt(I));
          if L.Count = 0 then
            raise EMacroError.Create('The image has no adjustment layers (adjust.add adds one)')
          else
            raise EMacroError.Create('The active object is not an adjustment layer; ' +
              'adjustment layers are at index ' + L.ToJson);
        finally
          L.Free;
        end;
      end;
      I := TargetIndex(Doc, P);
      A := AdjustmentAt(Doc, I);
      N.AddInt('index', I);
      N.AddStr('name', A.Name);
      N.AddStr('caption', AdjustParamsCaption(A.Params));
      N.AddInt('opacity', A.Opacity);
      N.AddStr('blend', MacroSlug(BlendModeName(A.BlendMode)));
      N.AddBool('visible', A.Visible);
      N.AddBool('clipped', A.Clipped);
      N.AddBool('active', I = Doc.ActiveIndex);
      N.Add('settings', AdjustParamsToJsonNode(A.Params, P.Bool('data', False)));
    end;
    Result := N.ToJson;
  finally
    N.Free;
  end;
end;

const
  SettingsHelp =
    'settings is a JSON object: "kind" plus that kind''s keys, every key optional. ' +
    'levels: "rgb"/"red"/"green"/"blue": {"in_black","in_white","gamma","out_black","out_white"}; ' +
    'curves: "rgb"/"red"/"green"/"blue": [[x,y],...] 0..255 (e.g. [[0,0],[128,160],[255,255]]); ' +
    'brightness-contrast: brightness, contrast -100..100; ' +
    'hue-saturation: hue -180..180, saturation, lightness -100..100; ' +
    'color-balance: "shadows"/"midtones"/"highlights": [cyan-red, magenta-green, yellow-blue] ' +
    '-100..100, preserve_luminosity; exposure: exposure -20..20, offset -1..1, gamma 0.1..9.99; ' +
    'invert: none; threshold: threshold 0..255; posterize: levels 2..64; ' +
    'gradient-map: start, end "#RRGGBB", reverse; ' +
    'channel-mixer: "red"/"green"/"blue": [r%, g%, b%, constant%] -200..200, monochrome; ' +
    'photo-filter: color, density 0..100, preserve_luminosity; ' +
    'filter: filter (an effect name such as "Gaussian Blur"), params {"radius": 3}, color; ' +
    'black-white: reds, yellows, greens, cyans, blues, magentas -200..300, tint, tint_color; ' +
    'selective-color: "reds".."blacks" (reds yellows greens cyans blues magentas whites ' +
    'neutrals blacks): [cyan, magenta, yellow, black] -100..100, absolute; ' +
    'vibrance: vibrance, saturation -100..100; ' +
    'color-lookup: file (a .cube/.3dl path), or data (base64), format, profile, name. ' +
    'The typed parameters (brightness, hue, exposure, threshold, levels, density, color, ' +
    'filter ...) are the same keys and win over settings.';

procedure AddTyped(var Defs: TMacroParamDefs);

  procedure Put(const D: TMacroParamDef);
  begin
    SetLength(Defs, Length(Defs) + 1);
    Defs[High(Defs)] := MPOptional(D);
  end;

begin
  Put(MPInt('brightness', 'Brightness (brightness-contrast; -150..150 with use_legacy false)', 0, -150, 150));
  Put(MPInt('contrast', 'Contrast (brightness-contrast)', 0, -100, 100));
  Put(MPInt('hue', 'Hue (hue-saturation)', 0, -180, 180));
  Put(MPInt('saturation', 'Saturation (hue-saturation, vibrance)', 0, -100, 100));
  Put(MPInt('lightness', 'Lightness (hue-saturation)', 0, -100, 100));
  Put(MPInt('vibrance', 'Vibrance (vibrance)', 0, -100, 100));
  Put(MPFloat('exposure', 'Exposure in stops (exposure)', 0, -20, 20));
  Put(MPFloat('offset', 'Offset (exposure)', 0, -1, 1));
  Put(MPFloat('gamma', 'Gamma (exposure)', 1, MinGamma, MaxGamma));
  Put(MPInt('threshold', 'Threshold level (threshold)', 128, 0, 255));
  Put(MPInt('levels', 'Levels per channel (posterize)', 4, 2, 64));
  Put(MPInt('density', 'Density % (photo-filter)', 25, 0, 100));
  Put(MPColor('color', 'Colour (photo-filter, filter)', MakePixel(236, 138, 0)));
  Put(MPStr('filter', 'Effect name (filter)', 'Gaussian Blur'));
end;

procedure RegisterAdjustCommands;
var
  Defs: TMacroParamDefs;
  C: TMacroCommand;
  Q: TMacroParamDef;
begin
  (* adjust.add *)
  SetLength(Defs, 2);
  Defs[0] := MPOptional(MPStr('kind', 'Kind', 'levels', AdjustKindChoices));
  Defs[1] := MPOptional(MPStr('settings', 'Settings (JSON)', ''));
  AddTyped(Defs);
  SetLength(Defs, Length(Defs) + 7);
  Defs[High(Defs) - 6] := MPOptional(MPStr('name', 'Name (default: the kind)', ''));
  Defs[High(Defs) - 5] := MPOptional(MPInt('opacity', 'Opacity (0..255)', 255, 0, 255));
  Defs[High(Defs) - 4] := MPOptional(MPStr('blend', 'Blend mode', 'normal', BlendChoices));
  Defs[High(Defs) - 3] := MPOptional(MPBool('clip', 'Clip to the object below', False));
  Defs[High(Defs) - 2] := MPOptional(MPStr('position', 'Position', 'above-active',
    'above-active|top|above-index'));
  Defs[High(Defs) - 1] := MPOptional(MPInt('index', 'Object to go above (position=above-index)',
    0, 0, 100000));
  Defs[High(Defs)] := MPOptional(MPStr('mask', 'Mask', 'selection', 'selection|full'));
  C := RegisterMacroCommand(AdjustAddId, 'New Adjustment Layer', 'Object/New Adjustment Layer',
    Defs, ExecAdd);
  C.Help := 'Adds a non-destructive adjustment layer (it changes how everything below it ' +
    'looks; its mask is the selection when there is one, mask=full for none) and makes it ' +
    'active. Give kind, and settings or the typed parameters; the rest keep their defaults ' +
    '(adjust_get with kind shows them). ' + SettingsHelp +
    ' Remove a layer with object_delete after selecting it.';

  (* adjust.set *)
  SetLength(Defs, 3);
  Defs[0] := MPOptional(MPInt('index', 'Object index (default: the active object)', 0, 0, 100000));
  Defs[1] := MPOptional(MPStr('kind', 'Change to kind', 'levels', AdjustKindChoices));
  Defs[2] := MPOptional(MPStr('settings', 'Settings (JSON, the keys to change)', ''));
  AddTyped(Defs);
  SetLength(Defs, Length(Defs) + 5);
  Defs[High(Defs) - 4] := MPOptional(MPStr('name', 'Name', ''));
  Defs[High(Defs) - 3] := MPOptional(MPInt('opacity', 'Opacity (0..255)', 255, 0, 255));
  Defs[High(Defs) - 2] := MPOptional(MPStr('blend', 'Blend mode', 'normal', BlendChoices));
  Defs[High(Defs) - 1] := MPOptional(MPBool('visible', 'Visible', True));
  Defs[High(Defs)] := MPOptional(MPBool('clip', 'Clipped to the object below', False));
  C := RegisterMacroCommand(AdjustSetId, 'Edit Adjustment Layer', 'Object/Adjustment Layer',
    Defs, ExecSet);
  C.Help := 'Changes an adjustment layer (the active one, or index). settings is a patch: ' +
    'keys left out keep their value (read them with adjust_get); kind changes the type, ' +
    'starting from its defaults. ' + SettingsHelp;

  (* adjust.get *)
  SetLength(Defs, 3);
  Defs[0] := MPOptional(MPInt('index', 'Object index (default: the active object)', 0, 0, 100000));
  Defs[1] := MPOptional(MPStr('kind', 'Kind (without index: that kind''s defaults)', 'levels',
    AdjustKindChoices));
  Q := MPBool('data', 'Include colour lookup data (base64)', False);
  Defs[2] := MPOptional(Q);
  C := RegisterMacroQuery(AdjustGetId, 'Get Adjustment Layer', 'Object/Adjustment Layer',
    Defs, QueryGet);
  C.Help := 'Returns an adjustment layer''s kind, name, opacity, blend mode and its settings ' +
    'in the JSON form adjust_add and adjust_set take (or, with kind and no index, the ' +
    'defaults of that kind).';
end;

initialization
  GFS := FormatSettings;
  GFS.DecimalSeparator := '.';
  GFS.ThousandSeparator := ',';
  RegisterAdjustCommands;

end.
