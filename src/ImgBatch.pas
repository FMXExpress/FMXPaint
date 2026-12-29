unit ImgBatch;

(*
  FMXPaint - batch processing engine.

  A TBatchJob holds the sources (an explicit file list, or a folder + mask
  + recurse flag), an ordered list of TBatchStep and the output settings.
  TBatchRunner runs the job file by file: load, apply every enabled step,
  work out the output name and format, save. Each file gets a
  TBatchFileResult (ok / skipped / failed + message), a progress event is
  raised before each file and the run can be cancelled between files.

  Formats ImgFile knows are loaded and saved here. Others (PNG, JPEG, TIFF
  through FMX codecs) go through the injectable LoadFunc / SaveFunc, so the
  UI can pass its FPBridge helpers while the engine stays FMX free.

  A bsMacro step runs a recorded .fxmacro (ImgMacro) on each image: the
  raster is wrapped in a one-object document, the macro is played headless
  and the result is flattened back. Its file.export steps can write extra
  outputs; {name} there is the source file name.

  Jobs are stored as .fxbatch text files (key=value lines, one Step= line
  per step, its fields as name=value pairs separated by '|').

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, Math, Contnrs, ImgCore, ImgFilters, ImgFile, ImgTransform, ImgMacro;

type
  TBatchStepKind = (bsResize, bsCanvas, bsRotate, bsFlip, bsEffect, bsAutoLevels,
    bsGrayscale, bsFrame, bsConvert, bsRename, bsMacro);

  TBatchResizeMode = (rmFit, rmPercent, rmExact);

  (* what to do when the output file already exists *)
  TBatchExisting = (beUnique, beOverwrite, beSkip);

  (* One processing step. Only the fields of its Kind are used:
       bsResize   ResizeMode, Width, Height, Percent, KeepAspect, NoEnlarge, Color
                  (rmFit: fit inside Width x Height, aspect kept;
                   rmPercent: Percent of the size;
                   rmExact: Width x Height; with KeepAspect the image is fitted
                   and centred on a Width x Height canvas filled with Color;
                   a 0 Width or Height is computed from the aspect ratio)
       bsCanvas   Width, Height, Relative (add to the size), Anchor 0..8, Color
       bsRotate   Angle 90 / 180 / 270 (clockwise)
       bsFlip     Vertical (False = horizontal mirror)
       bsEffect   EffectName (ImgFilters name), Params[0..2], Color
       bsAutoLevels, bsGrayscale: no fields
       bsFrame    Size (pixels, grows the image), Color
       bsConvert  Ext ('.png', '.bmp' ...), Quality 1..100
       bsRename   Pattern, StartNumber
       bsMacro    MacroFile (.fxmacro, played headless on each image) *)
  TBatchStep = class
  public
    Kind: TBatchStepKind;
    Enabled: Boolean;
    ResizeMode: TBatchResizeMode;
    Width, Height: Integer;
    Percent: Single;
    KeepAspect: Boolean;
    NoEnlarge: Boolean;
    Relative: Boolean;
    Anchor: Integer;
    Color: TPixel;
    Angle: Integer;
    Vertical: Boolean;
    EffectName: string;
    Params: array[0..2] of Single;
    Size: Integer;
    Ext: string;
    Quality: Integer;
    Pattern: string;
    StartNumber: Integer;
    MacroFile: string;
    constructor Create(AKind: TBatchStepKind);
    function Clone: TBatchStep;
    procedure Assign(Src: TBatchStep);
    (* loads the default parameters of EffectName into Params *)
    procedure SetEffectDefaults;
    function Describe: string;            (* one line, for lists and logs *)
    function Encode: string;              (* 'kind=resize|mode=fit|w=800|...' *)
    procedure Decode(const S: string);    (* inverse of Encode; unknown keys ignored *)
  end;

  TBatchJob = class
  private
    FSteps: TObjectList;
    function GetStep(I: Integer): TBatchStep;
    function GetStepCount: Integer;
  public
    UseFolder: Boolean;       (* True: Folder + Mask + Recurse; False: Files *)
    Files: TStringList;
    Folder: string;
    Mask: string;             (* '*.bmp;*.tga'; '' = every supported image *)
    Recurse: Boolean;
    OutputDir: string;        (* '' = next to each source file *)
    Existing: TBatchExisting;
    constructor Create;
    destructor Destroy; override;
    procedure Clear;
    function AddStep(AKind: TBatchStepKind): TBatchStep; overload;
    function AddStep(Step: TBatchStep): TBatchStep; overload;  (* takes ownership *)
    procedure DeleteStep(Index: Integer);
    procedure MoveStep(FromIndex, ToIndex: Integer);
    procedure Assign(Src: TBatchJob);
    (* fills List with the source files (sorted, folder mode expanded).
       ExtraExts: ';' list of extensions that the load callback handles. *)
    procedure CollectSources(List: TStrings; const ExtraExts: string = '');
    procedure SaveToStrings(L: TStrings);
    procedure LoadFromStrings(L: TStrings);
    procedure SaveToFile(const FileName: string);
    procedure LoadFromFile(const FileName: string);
    property Steps[I: Integer]: TBatchStep read GetStep; default;
    property StepCount: Integer read GetStepCount;
  end;

  TBatchStatus = (bfOK, bfSkipped, bfFailed);

  TBatchFileResult = class
  public
    Source: string;
    Dest: string;
    Status: TBatchStatus;
    Message: string;
    Width, Height: Integer;   (* output size *)
  end;

  (* Load must return a new raster or raise; Save returns False (or raises) on failure *)
  TBatchLoadFunc = function(const FileName: string): TRaster;
  TBatchSaveFunc = function(R: TRaster; const FileName: string; Quality: Integer): Boolean;

  TBatchProgressEvent = procedure(Sender: TObject; Index, Count: Integer;
    const FileName: string; var Cancel: Boolean) of object;
  TBatchFileEvent = procedure(Sender: TObject; Res: TBatchFileResult) of object;

  TBatchRunner = class
  private
    FJob: TBatchJob;
    FResults: TObjectList;
    FCancelled: Boolean;
    FCancelRequest: Boolean;
    FUsedNames: TStringList;
    FMacros: TStringList;     (* file name -> TMacro, loaded once per run *)
    function GetMacro(const FileName: string): TMacro;
    function GetResult(I: Integer): TBatchFileResult;
    function GetResultCount: Integer;
    function CountStatus(S: TBatchStatus): Integer;
    procedure ProcessFile(const Src: string; Index: Integer; Res: TBatchFileResult);
  public
    LoadFunc: TBatchLoadFunc;
    SaveFunc: TBatchSaveFunc;
    ExtraLoadExts: string;    (* ';' list handled by LoadFunc, used in folder mode *)
    ExtraSaveExts: string;    (* ';' list handled by SaveFunc *)
    DefaultQuality: Integer;
    DryRun: Boolean;          (* load + process + name, but write nothing *)
    (* ---- hiperf: 16-bit sources stay at 16 bits (ImgBatchHi); default True ---- *)
    Keep16Bit: Boolean;
    OnProgress: TBatchProgressEvent;
    OnFileDone: TBatchFileEvent;
    constructor Create(AJob: TBatchJob);
    destructor Destroy; override;
    (* runs the job; returns the number of files written (or processed in DryRun) *)
    function Run: Integer;
    procedure Cancel;         (* safe to call from OnProgress / OnFileDone / a UI button *)
    property Results[I: Integer]: TBatchFileResult read GetResult;
    property ResultCount: Integer read GetResultCount;
    property Cancelled: Boolean read FCancelled;
    function OKCount: Integer;
    function FailCount: Integer;
    function SkipCount: Integer;
  end;

(* applies one step to R in place (bsConvert / bsRename do nothing to pixels) *)
procedure ApplyBatchStep(Step: TBatchStep; R: TRaster);
(* plays Macro headless on R (wrapped in a one-object document, flattened back).
   Ctx may be nil. Raises EMacroStepError on a failing step. *)
procedure ApplyMacroToRaster(Macro: TMacro; R: TRaster; Ctx: TMacroContext);
(* fills {name} {n} {n:3} {w} {h} {ext} {N} (same as {n}); illegal filename chars become '_' *)
function ExpandRenamePattern(const Pattern, BaseName: string; N, W, H: Integer;
  const SrcExt: string): string;
(* resize helper: target size for a resize step *)
procedure ResizeTarget(Step: TBatchStep; SrcW, SrcH: Integer; out NewW, NewH: Integer);
(* high-quality resample of R to NewW x NewH (area average down, bicubic up) *)
procedure BatchResample(R: TRaster; NewW, NewH: Integer);

function StepKindName(K: TBatchStepKind): string;     (* 'resize' ... as stored *)
function StepKindCaption(K: TBatchStepKind): string;  (* 'Resize' ... for the UI *)
function StepKindFromName(const S: string; out K: TBatchStepKind): Boolean;
function ColorToHex(const C: TPixel): string;         (* '#RRGGBBAA' *)
function HexToColor(const S: string; const Def: TPixel): TPixel;

const
  BatchJobExt = '.fxbatch';

implementation

uses
  ImgHiBit, ImgBatchHi; (* hiperf: 16-bit batch *)

const
  KindNames: array[TBatchStepKind] of string = ('resize', 'canvas', 'rotate', 'flip',
    'effect', 'autolevels', 'grayscale', 'frame', 'convert', 'rename', 'macro');
  KindCaptions: array[TBatchStepKind] of string = ('Resize', 'Canvas Size', 'Rotate',
    'Flip', 'Effect', 'Auto Levels', 'Grayscale', 'Frame', 'Convert Format', 'Rename',
    'Run Macro');
  ModeNames: array[TBatchResizeMode] of string = ('fit', 'percent', 'exact');
  ExistingNames: array[TBatchExisting] of string = ('unique', 'overwrite', 'skip');

var
  GFS: TFormatSettings;

(* ---------------------------------------------------------------------- *)
(* small helpers                                                          *)
(* ---------------------------------------------------------------------- *)

function StepKindName(K: TBatchStepKind): string;
begin
  Result := KindNames[K];
end;

function StepKindCaption(K: TBatchStepKind): string;
begin
  Result := KindCaptions[K];
end;

function StepKindFromName(const S: string; out K: TBatchStepKind): Boolean;
var
  I: TBatchStepKind;
begin
  for I := Low(TBatchStepKind) to High(TBatchStepKind) do
    if SameText(S, KindNames[I]) then
    begin
      K := I;
      Exit(True);
    end;
  K := bsResize;
  Result := False;
end;

function ColorToHex(const C: TPixel): string;
begin
  Result := Format('#%.2x%.2x%.2x%.2x', [C.R, C.G, C.B, C.A]);
end;

function ColorCaption(const C: TPixel): string;
begin
  if C.A = 255 then Result := Format('#%.2x%.2x%.2x', [C.R, C.G, C.B])
  else Result := ColorToHex(C);
end;

function HexToColor(const S: string; const Def: TPixel): TPixel;
var
  T: string;
  V: Int64;
begin
  T := Trim(S);
  if (T <> '') and (T[1] = '#') then Delete(T, 1, 1);
  if Length(T) = 6 then T := T + 'FF';
  if (Length(T) <> 8) or not TryStrToInt64('$' + T, V) then Exit(Def);
  Result.R := (V shr 24) and $FF;
  Result.G := (V shr 16) and $FF;
  Result.B := (V shr 8) and $FF;
  Result.A := V and $FF;
end;

function FloatStr(V: Single): string;
begin
  Result := FloatToStr(RoundTo(V, -4), GFS);
end;

function StrFloat(const S: string; Def: Single): Single;
begin
  Result := StrToFloatDef(Trim(S), Def, GFS);
end;

function BoolStr(B: Boolean): string;
begin
  if B then Result := '1' else Result := '0';
end;

function StrBool(const S: string): Boolean;
begin
  Result := (S = '1') or SameText(S, 'true') or SameText(S, 'yes');
end;

(* escapes the characters that structure the file: % | = and line breaks *)
function Esc(const S: string): string;
var
  I: Integer;
  C: Char;
begin
  Result := '';
  for I := 1 to Length(S) do
  begin
    C := S[I];
    if (C = '%') or (C = '|') or (C = '=') or (C = #13) or (C = #10) then
      Result := Result + '%' + IntToHex(Ord(C), 2)
    else
      Result := Result + C;
  end;
end;

function Unesc(const S: string): string;
var
  I, V: Integer;
begin
  Result := '';
  I := 1;
  while I <= Length(S) do
  begin
    if (S[I] = '%') and (I + 2 <= Length(S)) and TryStrToInt('$' + Copy(S, I + 1, 2), V) then
    begin
      Result := Result + Chr(V);
      Inc(I, 3);
    end
    else
    begin
      Result := Result + S[I];
      Inc(I);
    end;
  end;
end;

function NormExtB(const E: string): string;
begin
  Result := LowerCase(Trim(E));
  if (Result <> '') and (Result[1] <> '.') then Result := '.' + Result;
end;

function ExtInList(const Ext, List: string): Boolean;
var
  L: TStringList;
  I: Integer;
  E: string;
begin
  Result := False;
  E := NormExtB(Ext);
  if (E = '') or (List = '') then Exit;
  L := TStringList.Create;
  try
    L.StrictDelimiter := True;
    L.Delimiter := ';';
    L.DelimitedText := List;
    for I := 0 to L.Count - 1 do
      if NormExtB(StringReplace(L[I], '*', '', [rfReplaceAll])) = E then Exit(True);
  finally
    L.Free;
  end;
end;

(* simple wildcard match, '*' and '?', case-insensitive *)
function WildMatch(const Pat, S: string): Boolean;
var
  P, T, StarP, StarT: Integer;
  PU, SU: string;
begin
  PU := LowerCase(Pat);
  SU := LowerCase(S);
  P := 1;
  T := 1;
  StarP := 0;
  StarT := 0;
  while T <= Length(SU) do
  begin
    if (P <= Length(PU)) and ((PU[P] = '?') or (PU[P] = SU[T])) then
    begin
      Inc(P);
      Inc(T);
    end
    else if (P <= Length(PU)) and (PU[P] = '*') then
    begin
      StarP := P;
      StarT := T;
      Inc(P);
    end
    else if StarP > 0 then
    begin
      P := StarP + 1;
      Inc(StarT);
      T := StarT;
    end
    else
      Exit(False);
  end;
  while (P <= Length(PU)) and (PU[P] = '*') do Inc(P);
  Result := P > Length(PU);
end;

function MatchMaskList(const Masks, FileName: string): Boolean;
var
  L: TStringList;
  I: Integer;
begin
  Result := False;
  L := TStringList.Create;
  try
    L.StrictDelimiter := True;
    L.Delimiter := ';';
    L.DelimitedText := Masks;
    for I := 0 to L.Count - 1 do
      if (Trim(L[I]) <> '') and WildMatch(Trim(L[I]), FileName) then Exit(True);
  finally
    L.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* TBatchStep                                                             *)
(* ---------------------------------------------------------------------- *)

constructor TBatchStep.Create(AKind: TBatchStepKind);
begin
  inherited Create;
  Kind := AKind;
  Enabled := True;
  ResizeMode := rmFit;
  Width := 800;
  Height := 600;
  Percent := 50;
  KeepAspect := True;
  NoEnlarge := False;
  Relative := False;
  Anchor := 4;
  Color := clWhitePx;
  Angle := 90;
  Vertical := False;
  EffectName := 'Sharpen';
  Params[0] := 0;
  Params[1] := 0;
  Params[2] := 0;
  Size := 10;
  Ext := '.png';
  Quality := 90;
  Pattern := '{name}';
  StartNumber := 1;
  case AKind of
    bsCanvas:
      begin
        Relative := True;
        Width := 20;
        Height := 20;
      end;
    bsFrame: Color := clBlackPx;
    bsEffect: SetEffectDefaults;
  end;
end;

procedure TBatchStep.SetEffectDefaults;
var
  Idx, I: Integer;
  D: TFilterParamArray;
begin
  Params[0] := 0;
  Params[1] := 0;
  Params[2] := 0;
  Idx := FindFilter(EffectName);
  if Idx < 0 then Exit;
  D := FilterDefaults(Idx);
  for I := 0 to Min(2, High(D)) do Params[I] := D[I];
end;

function TBatchStep.Clone: TBatchStep;
begin
  Result := TBatchStep.Create(Kind);
  Result.Assign(Self);
end;

procedure TBatchStep.Assign(Src: TBatchStep);
begin
  Kind := Src.Kind;
  Enabled := Src.Enabled;
  ResizeMode := Src.ResizeMode;
  Width := Src.Width;
  Height := Src.Height;
  Percent := Src.Percent;
  KeepAspect := Src.KeepAspect;
  NoEnlarge := Src.NoEnlarge;
  Relative := Src.Relative;
  Anchor := Src.Anchor;
  Color := Src.Color;
  Angle := Src.Angle;
  Vertical := Src.Vertical;
  EffectName := Src.EffectName;
  Params[0] := Src.Params[0];
  Params[1] := Src.Params[1];
  Params[2] := Src.Params[2];
  Size := Src.Size;
  Ext := Src.Ext;
  Quality := Src.Quality;
  Pattern := Src.Pattern;
  StartNumber := Src.StartNumber;
  MacroFile := Src.MacroFile;
end;

function TBatchStep.Describe: string;
const
  AnchorNames: array[0..8] of string = ('top-left', 'top', 'top-right', 'left', 'centre',
    'right', 'bottom-left', 'bottom', 'bottom-right');
var
  Idx, I: Integer;
  Info: TFilterInfo;
  S: string;
begin
  case Kind of
    bsResize:
      case ResizeMode of
        rmFit: Result := Format('Resize: fit within %d x %d', [Width, Height]);
        rmPercent: Result := Format('Resize: %s%%', [FloatStr(Percent)]);
      else
        if KeepAspect then
          Result := Format('Resize: %d x %d (keep aspect, pad)', [Width, Height])
        else
          Result := Format('Resize: exactly %d x %d', [Width, Height]);
      end;
    bsCanvas:
      if Relative then
        Result := Format('Canvas: add %d x %d, %s', [Width, Height, AnchorNames[EnsureRange(Anchor, 0, 8)]])
      else
        Result := Format('Canvas: %d x %d, %s', [Width, Height, AnchorNames[EnsureRange(Anchor, 0, 8)]]);
    bsRotate: Result := Format('Rotate %d'#176' clockwise', [Angle]);
    bsFlip:
      if Vertical then Result := 'Flip vertical' else Result := 'Flip horizontal';
    bsEffect:
      begin
        Result := 'Effect: ' + EffectName;
        Idx := FindFilter(EffectName);
        if Idx >= 0 then
        begin
          Info := FilterInfo(Idx);
          S := '';
          for I := 0 to Info.ParamCount - 1 do
          begin
            if S <> '' then S := S + ', ';
            S := S + Info.Params[I].Name + ' ' + FloatStr(Params[I]);
          end;
          if S <> '' then Result := Result + ' (' + S + ')';
        end
        else
          Result := Result + ' (unknown)';
      end;
    bsAutoLevels: Result := 'Auto Levels';
    bsGrayscale: Result := 'Grayscale';
    bsFrame: Result := Format('Frame: %d px %s', [Size, ColorCaption(Color)]);
    bsConvert:
      if (Ext = '.jpg') or (Ext = '.jpeg') then
        Result := Format('Convert to %s (quality %d)', [UpperCase(Copy(Ext, 2, MaxInt)), Quality])
      else
        Result := 'Convert to ' + UpperCase(Copy(Ext, 2, MaxInt));
    bsRename: Result := 'Rename: ' + Pattern;
    bsMacro:
      if MacroFile = '' then Result := 'Run macro: (none chosen)'
      else Result := 'Run macro: ' + ChangeFileExt(ExtractFileName(MacroFile), '');
  else
    Result := '?';
  end;
  if not Enabled then Result := Result + ' [off]';
end;

function TBatchStep.Encode: string;
  procedure Add(const K, V: string);
  begin
    Result := Result + '|' + K + '=' + Esc(V);
  end;
begin
  Result := 'kind=' + KindNames[Kind];
  if not Enabled then Add('on', '0');
  case Kind of
    bsResize:
      begin
        Add('mode', ModeNames[ResizeMode]);
        Add('w', IntToStr(Width));
        Add('h', IntToStr(Height));
        Add('pct', FloatStr(Percent));
        Add('keep', BoolStr(KeepAspect));
        Add('noenlarge', BoolStr(NoEnlarge));
        Add('color', ColorToHex(Color));
      end;
    bsCanvas:
      begin
        Add('w', IntToStr(Width));
        Add('h', IntToStr(Height));
        Add('relative', BoolStr(Relative));
        Add('anchor', IntToStr(Anchor));
        Add('color', ColorToHex(Color));
      end;
    bsRotate: Add('angle', IntToStr(Angle));
    bsFlip: Add('vertical', BoolStr(Vertical));
    bsEffect:
      begin
        Add('name', EffectName);
        Add('p1', FloatStr(Params[0]));
        Add('p2', FloatStr(Params[1]));
        Add('p3', FloatStr(Params[2]));
        Add('color', ColorToHex(Color));
      end;
    bsFrame:
      begin
        Add('size', IntToStr(Size));
        Add('color', ColorToHex(Color));
      end;
    bsConvert:
      begin
        Add('ext', Ext);
        Add('quality', IntToStr(Quality));
      end;
    bsRename:
      begin
        Add('pattern', Pattern);
        Add('start', IntToStr(StartNumber));
      end;
    bsMacro: Add('file', MacroFile);
  end;
end;

procedure TBatchStep.Decode(const S: string);
var
  L: TStringList;
  I, P: Integer;
  K, V: string;
  NK: TBatchStepKind;
  M: TBatchResizeMode;
  Tmp: TBatchStep;
begin
  L := TStringList.Create;
  try
    L.StrictDelimiter := True;
    L.Delimiter := '|';
    L.DelimitedText := S;
    (* kind first, so defaults of that kind apply to missing keys *)
    for I := 0 to L.Count - 1 do
    begin
      P := Pos('=', L[I]);
      if (P > 0) and SameText(Trim(Copy(L[I], 1, P - 1)), 'kind') then
        if StepKindFromName(Trim(Copy(L[I], P + 1, MaxInt)), NK) then
        begin
          Tmp := TBatchStep.Create(NK);
          try
            Assign(Tmp);
          finally
            Tmp.Free;
          end;
        end;
    end;
    for I := 0 to L.Count - 1 do
    begin
      P := Pos('=', L[I]);
      if P = 0 then Continue;
      K := LowerCase(Trim(Copy(L[I], 1, P - 1)));
      V := Unesc(Copy(L[I], P + 1, MaxInt));
      if K = 'on' then Enabled := StrBool(V)
      else if K = 'mode' then
      begin
        for M := Low(TBatchResizeMode) to High(TBatchResizeMode) do
          if SameText(V, ModeNames[M]) then ResizeMode := M;
      end
      else if K = 'w' then Width := StrToIntDef(V, Width)
      else if K = 'h' then Height := StrToIntDef(V, Height)
      else if K = 'pct' then Percent := StrFloat(V, Percent)
      else if K = 'keep' then KeepAspect := StrBool(V)
      else if K = 'noenlarge' then NoEnlarge := StrBool(V)
      else if K = 'relative' then Relative := StrBool(V)
      else if K = 'anchor' then Anchor := EnsureRange(StrToIntDef(V, Anchor), 0, 8)
      else if K = 'color' then Color := HexToColor(V, Color)
      else if K = 'angle' then Angle := StrToIntDef(V, Angle)
      else if K = 'vertical' then Vertical := StrBool(V)
      else if K = 'name' then EffectName := V
      else if K = 'p1' then Params[0] := StrFloat(V, Params[0])
      else if K = 'p2' then Params[1] := StrFloat(V, Params[1])
      else if K = 'p3' then Params[2] := StrFloat(V, Params[2])
      else if K = 'size' then Size := StrToIntDef(V, Size)
      else if K = 'ext' then Ext := NormExtB(V)
      else if K = 'quality' then Quality := EnsureRange(StrToIntDef(V, Quality), 1, 100)
      else if K = 'pattern' then Pattern := V
      else if K = 'start' then StartNumber := StrToIntDef(V, StartNumber)
      else if K = 'file' then MacroFile := V;
    end;
  finally
    L.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* pixel operations                                                       *)
(* ---------------------------------------------------------------------- *)

procedure BatchResample(R: TRaster; NewW, NewH: Integer);
var
  Obj: TImgObject;
  Fix: TRaster;
begin
  if (NewW < 1) or (NewH < 1) or (R.Width < 1) or (R.Height < 1) then Exit;
  if (NewW = R.Width) and (NewH = R.Height) then Exit;
  Obj := TImgObject.Create('batch', 0, 0);
  try
    Obj.Raster.Assign(R);
    ResizeObject(Obj, NewW, NewH, rqBicubic);
    if (Obj.Raster.Width = NewW) and (Obj.Raster.Height = NewH) then
      R.Assign(Obj.Raster)
    else
    begin
      (* guard against rounding of the transformed bounding box *)
      Fix := TRaster.Create(NewW, NewH, clTransparentPx);
      try
        Fix.CopyRect(Obj.Raster, Obj.Raster.BoundsRect, 0, 0);
        R.Assign(Fix);
      finally
        Fix.Free;
      end;
    end;
  finally
    Obj.Free;
  end;
end;

procedure ResizeTarget(Step: TBatchStep; SrcW, SrcH: Integer; out NewW, NewH: Integer);
var
  S: Double;
  TW, TH: Integer;
begin
  NewW := SrcW;
  NewH := SrcH;
  if (SrcW < 1) or (SrcH < 1) then Exit;
  TW := Step.Width;
  TH := Step.Height;
  case Step.ResizeMode of
    rmPercent:
      begin
        S := Step.Percent / 100;
        if S <= 0 then Exit;
        NewW := Max(1, Round(SrcW * S));
        NewH := Max(1, Round(SrcH * S));
      end;
    rmFit:
      begin
        if (TW < 1) and (TH < 1) then Exit;
        if TW < 1 then S := TH / SrcH
        else if TH < 1 then S := TW / SrcW
        else S := Min(TW / SrcW, TH / SrcH);
        NewW := Max(1, Round(SrcW * S));
        NewH := Max(1, Round(SrcH * S));
        if TW >= 1 then NewW := Min(NewW, TW);
        if TH >= 1 then NewH := Min(NewH, TH);
      end;
    rmExact:
      begin
        if (TW < 1) and (TH < 1) then Exit;
        if TW < 1 then TW := Max(1, Round(SrcW * TH / SrcH));
        if TH < 1 then TH := Max(1, Round(SrcH * TW / SrcW));
        NewW := TW;
        NewH := TH;
      end;
  end;
  if Step.NoEnlarge and ((NewW > SrcW) or (NewH > SrcH)) then
  begin
    NewW := SrcW;
    NewH := SrcH;
  end;
end;

procedure AnchorOffset(Anchor, OldW, OldH, NewW, NewH: Integer; out OX, OY: Integer);
var
  AX, AY: Integer;
begin
  Anchor := EnsureRange(Anchor, 0, 8);
  AX := Anchor mod 3;
  AY := Anchor div 3;
  case AX of
    0: OX := 0;
    1: OX := (NewW - OldW) div 2;
  else
    OX := NewW - OldW;
  end;
  case AY of
    0: OY := 0;
    1: OY := (NewH - OldH) div 2;
  else
    OY := NewH - OldH;
  end;
end;

procedure RunNamedFilter(const Name: string; R: TRaster; const P: array of Single;
  const C: TPixel);
var
  Idx: Integer;
begin
  Idx := FindFilter(Name);
  if Idx < 0 then raise Exception.Create('Unknown effect "' + Name + '"');
  ApplyFilter(Idx, R, nil, 0, 0, P, C);
end;

procedure ApplyBatchStep(Step: TBatchStep; R: TRaster);
var
  NW, NH, OX, OY, Idx, I: Integer;
  P: TFilterParamArray;
  Info: TFilterInfo;
  Fit: TBatchStep;
  M: TMacro;
begin
  if (Step = nil) or not Step.Enabled then Exit;
  if (R.Width < 1) or (R.Height < 1) then Exit;
  case Step.Kind of
    bsResize:
      if (Step.ResizeMode = rmExact) and Step.KeepAspect and (Step.Width >= 1) and
        (Step.Height >= 1) then
      begin
        (* fit inside the box, then centre on an exact Width x Height canvas *)
        Fit := Step.Clone;
        try
          Fit.ResizeMode := rmFit;
          ResizeTarget(Fit, R.Width, R.Height, NW, NH);
        finally
          Fit.Free;
        end;
        BatchResample(R, NW, NH);
        R.ResizeCanvas(Step.Width, Step.Height, (Step.Width - R.Width) div 2,
          (Step.Height - R.Height) div 2, Step.Color);
      end
      else
      begin
        ResizeTarget(Step, R.Width, R.Height, NW, NH);
        BatchResample(R, NW, NH);
      end;
    bsCanvas:
      begin
        if Step.Relative then
        begin
          NW := R.Width + Step.Width;
          NH := R.Height + Step.Height;
        end
        else
        begin
          NW := Step.Width;
          NH := Step.Height;
        end;
        if (NW < 1) or (NH < 1) or (NW > MaxImageDim) or (NH > MaxImageDim) then
          raise Exception.CreateFmt('Canvas size %d x %d is out of range', [NW, NH]);
        AnchorOffset(Step.Anchor, R.Width, R.Height, NW, NH, OX, OY);
        R.ResizeCanvas(NW, NH, OX, OY, Step.Color);
      end;
    bsRotate:
      case ((Step.Angle mod 360) + 360) mod 360 of
        90: R.Rotate90CW;
        180: R.Rotate180;
        270: R.Rotate90CCW;
      end;
    bsFlip:
      if Step.Vertical then R.FlipVertical else R.FlipHorizontal;
    bsEffect:
      begin
        Idx := FindFilter(Step.EffectName);
        if Idx < 0 then raise Exception.Create('Unknown effect "' + Step.EffectName + '"');
        Info := FilterInfo(Idx);
        P := FilterDefaults(Idx);
        for I := 0 to Min(Info.ParamCount, 3) - 1 do
          if I <= High(P) then
            P[I] := EnsureRange(Step.Params[I], Info.Params[I].MinValue, Info.Params[I].MaxValue);
        ApplyFilter(Idx, R, nil, 0, 0, P, Step.Color);
      end;
    bsAutoLevels: RunNamedFilter('Auto Contrast', R, [], clBlackPx);
    bsGrayscale: RunNamedFilter('Grayscale', R, [], clBlackPx);
    bsFrame:
      if Step.Size > 0 then
      begin
        NW := R.Width + 2 * Step.Size;
        NH := R.Height + 2 * Step.Size;
        if (NW > MaxImageDim) or (NH > MaxImageDim) then
          raise Exception.Create('Frame makes the image too large');
        R.ResizeCanvas(NW, NH, Step.Size, Step.Size, Step.Color);
      end;
    bsMacro:
      begin
        if Step.MacroFile = '' then raise Exception.Create('No macro file chosen');
        M := TMacro.Create;
        try
          M.LoadFromFile(Step.MacroFile);
          ApplyMacroToRaster(M, R, nil);
        finally
          M.Free;
        end;
      end;
  end;
end;

procedure ApplyMacroToRaster(Macro: TMacro; R: TRaster; Ctx: TMacroContext);
var
  D: TImgDocument;
begin
  D := TImgDocument.Create(R.Width, R.Height, clTransparentPx);
  try
    D[0].Raster.Assign(R);
    if Ctx <> nil then D.FileName := Ctx.SourceFile;
    PlayMacro(Macro, D, Ctx);
    D.Composite(R);
  finally
    D.Free;
  end;
end;

function ExpandRenamePattern(const Pattern, BaseName: string; N, W, H: Integer;
  const SrcExt: string): string;
var
  I, J, Digits: Integer;
  Tok, Arg, V, E: string;
  C: Char;
begin
  Result := '';
  E := SrcExt;
  if (E <> '') and (E[1] = '.') then Delete(E, 1, 1);
  I := 1;
  while I <= Length(Pattern) do
  begin
    if Pattern[I] = '{' then
    begin
      J := I + 1;
      while (J <= Length(Pattern)) and (Pattern[J] <> '}') do Inc(J);
      if J > Length(Pattern) then
      begin
        Result := Result + Copy(Pattern, I, MaxInt);
        Break;
      end;
      Tok := Copy(Pattern, I + 1, J - I - 1);
      Arg := '';
      if Pos(':', Tok) > 0 then
      begin
        Arg := Copy(Tok, Pos(':', Tok) + 1, MaxInt);
        Tok := Copy(Tok, 1, Pos(':', Tok) - 1);
      end;
      Tok := LowerCase(Trim(Tok));
      if Tok = 'name' then V := BaseName
      else if Tok = 'n' then
      begin
        Digits := EnsureRange(StrToIntDef(Trim(Arg), 1), 1, 9);
        V := IntToStr(N);
        while Length(V) < Digits do V := '0' + V;
      end
      else if Tok = 'w' then V := IntToStr(W)
      else if Tok = 'h' then V := IntToStr(H)
      else if Tok = 'ext' then V := LowerCase(E)
      else V := '{' + Copy(Pattern, I + 1, J - I - 1) + '}';
      Result := Result + V;
      I := J + 1;
    end
    else
    begin
      Result := Result + Pattern[I];
      Inc(I);
    end;
  end;
  for I := 1 to Length(Result) do
  begin
    C := Result[I];
    if (C = '/') or (C = '\') or (C = ':') or (C = '*') or (C = '?') or (C = '"') or
      (C = '<') or (C = '>') or (C = '|') or (Ord(C) < 32) then
      Result[I] := '_';
  end;
  Result := Trim(Result);
  if Result = '' then Result := BaseName;
end;

(* ---------------------------------------------------------------------- *)
(* TBatchJob                                                              *)
(* ---------------------------------------------------------------------- *)

constructor TBatchJob.Create;
begin
  inherited Create;
  FSteps := TObjectList.Create(True);
  Files := TStringList.Create;
  Clear;
end;

destructor TBatchJob.Destroy;
begin
  FSteps.Free;
  Files.Free;
  inherited;
end;

procedure TBatchJob.Clear;
begin
  FSteps.Clear;
  Files.Clear;
  UseFolder := True;
  Folder := '';
  Mask := '';
  Recurse := False;
  OutputDir := '';
  Existing := beUnique;
end;

function TBatchJob.GetStep(I: Integer): TBatchStep;
begin
  Result := TBatchStep(FSteps[I]);
end;

function TBatchJob.GetStepCount: Integer;
begin
  Result := FSteps.Count;
end;

function TBatchJob.AddStep(AKind: TBatchStepKind): TBatchStep;
begin
  Result := AddStep(TBatchStep.Create(AKind));
end;

function TBatchJob.AddStep(Step: TBatchStep): TBatchStep;
begin
  FSteps.Add(Step);
  Result := Step;
end;

procedure TBatchJob.DeleteStep(Index: Integer);
begin
  if (Index >= 0) and (Index < FSteps.Count) then FSteps.Delete(Index);
end;

procedure TBatchJob.MoveStep(FromIndex, ToIndex: Integer);
begin
  if (FromIndex < 0) or (FromIndex >= FSteps.Count) then Exit;
  ToIndex := EnsureRange(ToIndex, 0, FSteps.Count - 1);
  if FromIndex <> ToIndex then FSteps.Move(FromIndex, ToIndex);
end;

procedure TBatchJob.Assign(Src: TBatchJob);
var
  I: Integer;
begin
  if Src = Self then Exit;
  Clear;
  UseFolder := Src.UseFolder;
  Files.Assign(Src.Files);
  Folder := Src.Folder;
  Mask := Src.Mask;
  Recurse := Src.Recurse;
  OutputDir := Src.OutputDir;
  Existing := Src.Existing;
  for I := 0 to Src.StepCount - 1 do AddStep(Src[I].Clone);
end;

procedure TBatchJob.CollectSources(List: TStrings; const ExtraExts: string);
var
  Found: TStringList;
  OutDirNorm: string;

  function Wanted(const Name: string): Boolean;
  var
    E: string;
  begin
    E := LowerCase(ExtractFileExt(Name));
    Result := (E <> '') and (CanLoadExt(E) or ExtInList(E, ExtraExts));
    if Result and (Trim(Mask) <> '') then Result := MatchMaskList(Mask, Name);
  end;

  procedure Walk(const Dir: string);
  var
    SR: TSearchRec;
    D: string;
  begin
    D := IncludeTrailingPathDelimiter(Dir);
    if FindFirst(D + '*', faAnyFile, SR) = 0 then
    try
      repeat
        if (SR.Name = '.') or (SR.Name = '..') then Continue;
        if (SR.Attr and faDirectory) <> 0 then
        begin
          (* never feed this job's own output back in *)
          if Recurse and not SameText(D + SR.Name, OutDirNorm) then Walk(D + SR.Name);
        end
        else if Wanted(SR.Name) then
          Found.Add(D + SR.Name);
      until FindNext(SR) <> 0;
    finally
      FindClose(SR);
    end;
  end;

var
  I: Integer;
begin
  List.Clear;
  if not UseFolder then
  begin
    for I := 0 to Files.Count - 1 do
      if Trim(Files[I]) <> '' then List.Add(Files[I]);
    Exit;
  end;
  if (Folder = '') or not DirectoryExists(Folder) then Exit;
  OutDirNorm := '';
  if OutputDir <> '' then OutDirNorm := ExcludeTrailingPathDelimiter(ExpandFileName(OutputDir));
  Found := TStringList.Create;
  try
    Walk(ExcludeTrailingPathDelimiter(ExpandFileName(Folder)));
    Found.CaseSensitive := False;
    Found.Sort;
    List.AddStrings(Found);
  finally
    Found.Free;
  end;
end;

procedure TBatchJob.SaveToStrings(L: TStrings);
var
  I: Integer;
begin
  L.Clear;
  L.Add('; FMXPaint batch job');
  L.Add('FXBatch=1');
  L.Add('UseFolder=' + BoolStr(UseFolder));
  L.Add('Folder=' + Esc(Folder));
  L.Add('Mask=' + Esc(Mask));
  L.Add('Recurse=' + BoolStr(Recurse));
  for I := 0 to Files.Count - 1 do L.Add('File=' + Esc(Files[I]));
  L.Add('OutputDir=' + Esc(OutputDir));
  L.Add('Existing=' + ExistingNames[Existing]);
  for I := 0 to StepCount - 1 do L.Add('Step=' + Steps[I].Encode);
end;

procedure TBatchJob.LoadFromStrings(L: TStrings);
var
  I, P: Integer;
  Line, K, V: string;
  St: TBatchStep;
  E: TBatchExisting;
  Seen: Boolean;
begin
  Clear;
  Seen := False;
  for I := 0 to L.Count - 1 do
  begin
    Line := Trim(L[I]);
    if (Line = '') or (Line[1] = ';') or (Line[1] = '#') then Continue;
    P := Pos('=', Line);
    if P = 0 then Continue;
    K := LowerCase(Trim(Copy(Line, 1, P - 1)));
    V := Copy(Line, P + 1, MaxInt);
    if K = 'fxbatch' then Seen := True
    else if K = 'usefolder' then UseFolder := StrBool(V)
    else if K = 'folder' then Folder := Unesc(V)
    else if K = 'mask' then Mask := Unesc(V)
    else if K = 'recurse' then Recurse := StrBool(V)
    else if K = 'file' then Files.Add(Unesc(V))
    else if K = 'outputdir' then OutputDir := Unesc(V)
    else if K = 'existing' then
    begin
      for E := Low(TBatchExisting) to High(TBatchExisting) do
        if SameText(Trim(V), ExistingNames[E]) then Existing := E;
    end
    else if K = 'step' then
    begin
      St := TBatchStep.Create(bsResize);
      St.Decode(V);   (* V is still escaped per field: Decode unescapes *)
      AddStep(St);
    end;
  end;
  if not Seen then raise Exception.Create('Not an FMXPaint batch job file');
end;

procedure TBatchJob.SaveToFile(const FileName: string);
var
  L: TStringList;
begin
  L := TStringList.Create;
  try
    SaveToStrings(L);
    L.SaveToFile(FileName);
  finally
    L.Free;
  end;
end;

procedure TBatchJob.LoadFromFile(const FileName: string);
var
  L: TStringList;
begin
  L := TStringList.Create;
  try
    L.LoadFromFile(FileName);
    LoadFromStrings(L);
  finally
    L.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* TBatchRunner                                                           *)
(* ---------------------------------------------------------------------- *)

constructor TBatchRunner.Create(AJob: TBatchJob);
begin
  inherited Create;
  FJob := AJob;
  FResults := TObjectList.Create(True);
  FUsedNames := TStringList.Create;
  FUsedNames.CaseSensitive := False;
  FUsedNames.Sorted := True;
  FUsedNames.Duplicates := dupIgnore;
  FMacros := TStringList.Create;
  DefaultQuality := 90;
  Keep16Bit := True; (* hiperf *)
end;

destructor TBatchRunner.Destroy;
var
  I: Integer;
begin
  FResults.Free;
  FUsedNames.Free;
  for I := 0 to FMacros.Count - 1 do FMacros.Objects[I].Free;
  FMacros.Free;
  inherited;
end;

function TBatchRunner.GetMacro(const FileName: string): TMacro;
var
  I: Integer;
begin
  if FileName = '' then raise Exception.Create('No macro file chosen');
  I := FMacros.IndexOf(FileName);
  if I >= 0 then
  begin
    Result := TMacro(FMacros.Objects[I]);
    Exit;
  end;
  if not FileExists(FileName) then raise Exception.Create('Macro not found: ' + FileName);
  Result := TMacro.Create;
  try
    Result.LoadFromFile(FileName);
  except
    on E: Exception do
    begin
      Result.Free;
      raise Exception.Create('Macro ' + ExtractFileName(FileName) + ': ' + E.Message);
    end;
  end;
  FMacros.AddObject(FileName, Result);
end;

function TBatchRunner.GetResult(I: Integer): TBatchFileResult;
begin
  Result := TBatchFileResult(FResults[I]);
end;

function TBatchRunner.GetResultCount: Integer;
begin
  Result := FResults.Count;
end;

function TBatchRunner.CountStatus(S: TBatchStatus): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to FResults.Count - 1 do
    if Results[I].Status = S then Inc(Result);
end;

function TBatchRunner.OKCount: Integer;
begin
  Result := CountStatus(bfOK);
end;

function TBatchRunner.FailCount: Integer;
begin
  Result := CountStatus(bfFailed);
end;

function TBatchRunner.SkipCount: Integer;
begin
  Result := CountStatus(bfSkipped);
end;

procedure TBatchRunner.Cancel;
begin
  FCancelRequest := True;
end;

procedure TBatchRunner.ProcessFile(const Src: string; Index: Integer; Res: TBatchFileResult);
var
  R: TRaster;
  R16: TRaster16;   (* hiperf: a 16-bit source, kept at 16 bits *)
  OutW, OutH: Integer;
  Note: string;
  SrcExt, OutExt, Pattern, Dir, Base, Dest, Stem: string;
  Quality, Start, I, K: Integer;
  St: TBatchStep;
  Rename, Taken: Boolean;
  Ctx: TMacroContext;
  Mac, Dry: TMacro;
begin
  Res.Source := Src;
  if not FileExists(Src) then raise Exception.Create('File not found');
  SrcExt := LowerCase(ExtractFileExt(Src));
  R16 := nil;
  Note := '';
  (* ---- hiperf: 16-bit sources ---- *)
  if Keep16Bit and BatchLoadKeep16(Src, R, R16) then
  else
  (* ---- end hiperf ---- *)
  if CanLoadExt(SrcExt) then
    R := LoadRasterFromFile(Src)
  else if Assigned(LoadFunc) then
    R := LoadFunc(Src)
  else
    raise Exception.Create('No decoder for ' + SrcExt + ' files');
  if (R = nil) and (R16 = nil) then raise Exception.Create('Could not decode the image');
  try
    OutExt := SrcExt;
    Quality := DefaultQuality;
    Rename := False;
    Pattern := '';
    Start := 1;
    for I := 0 to FJob.StepCount - 1 do
    begin
      St := FJob[I];
      if not St.Enabled then Continue;
      case St.Kind of
        bsConvert:
          begin
            OutExt := NormExtB(St.Ext);
            Quality := St.Quality;
          end;
        bsRename:
          begin
            Rename := True;
            Pattern := St.Pattern;
            Start := St.StartNumber;
          end;
        bsMacro:
          begin
            Ctx := TMacroContext.Create;
            try
              Ctx.SourceFile := Src;
              Ctx.OutputDir := FJob.OutputDir;
              Ctx.FileIndex := Index + 1;
              Ctx.SaveRaster := SaveFunc;
              Mac := GetMacro(St.MacroFile);
              if not DryRun then
              begin
                if R16 <> nil then ApplyMacroToRasterHi(Mac, R16, Ctx) (* hiperf *)
                else ApplyMacroToRaster(Mac, R, Ctx);
              end
              else
              begin
                (* a dry run must not write: play a copy without its export steps *)
                Dry := TMacro.Create;
                try
                  Dry.Assign(Mac);
                  for K := Dry.Count - 1 downto 0 do
                    if SameText(Dry[K].CommandId, 'file.export') then Dry.Delete(K);
                  if R16 <> nil then ApplyMacroToRasterHi(Dry, R16, Ctx) (* hiperf *)
                  else ApplyMacroToRaster(Dry, R, Ctx);
                finally
                  Dry.Free;
                end;
              end;
            finally
              Ctx.Free;
            end;
          end;
      else
        if R16 <> nil then ApplyBatchStepHi(St, R16) (* hiperf *)
        else ApplyBatchStep(St, R);
      end;
    end;
    if R16 <> nil then
    begin
      OutW := R16.Width;
      OutH := R16.Height;
    end
    else
    begin
      OutW := R.Width;
      OutH := R.Height;
    end;
    Res.Width := OutW;
    Res.Height := OutH;

    if not CanSaveExt(OutExt) then
      if not Assigned(SaveFunc) or ((ExtraSaveExts <> '') and not ExtInList(OutExt, ExtraSaveExts)) then
        raise Exception.Create('No encoder for ' + OutExt + ' files');

    Base := ChangeFileExt(ExtractFileName(Src), '');
    if Rename then Base := ExpandRenamePattern(Pattern, Base, Start + Index, OutW, OutH, SrcExt);
    if FJob.OutputDir <> '' then
      Dir := IncludeTrailingPathDelimiter(FJob.OutputDir)
    else
      Dir := ExtractFilePath(Src);
    Dest := Dir + Base + OutExt;

    (* name clashes: with an earlier output of this run, an existing file or the source *)
    Taken := (FUsedNames.IndexOf(Dest) >= 0) or FileExists(Dest);
    if Taken and (FUsedNames.IndexOf(Dest) < 0) and (FJob.Existing = beOverwrite) then
      Taken := False;
    if Taken and (FJob.Existing = beSkip) then
    begin
      Res.Dest := Dest;
      Res.Status := bfSkipped;
      Res.Message := 'Output exists: ' + ExtractFileName(Dest);
      Exit;
    end;
    if Taken then
    begin
      Stem := Dir + Base;
      K := 2;
      repeat
        Dest := Stem + ' (' + IntToStr(K) + ')' + OutExt;
        Inc(K);
      until (FUsedNames.IndexOf(Dest) < 0) and not FileExists(Dest);
    end;
    Res.Dest := Dest;
    FUsedNames.Add(Dest);

    (* ---- hiperf: 16 bits where the format has them, else rounded with a note ---- *)
    if (R16 <> nil) and not BatchExtKeeps16(OutExt) then
    begin
      R := TRaster.Create(0, 0);
      Raster16ToRaster(R16, R);
      FreeAndNil(R16);
      Note := ' (saved at 8 bits per channel: ' + OutExt + ' has no 16-bit form)';
    end;
    if (R16 <> nil) and not DryRun then
    begin
      if (Dir <> '') and not DirectoryExists(Dir) then
        if not ForceDirectories(Dir) then
          raise Exception.Create('Cannot create folder ' + Dir);
      BatchSaveHi(R16, Dest);
    end
    else
    (* ---- end hiperf ---- *)
    if not DryRun then
    begin
      if (Dir <> '') and not DirectoryExists(Dir) then
        if not ForceDirectories(Dir) then
          raise Exception.Create('Cannot create folder ' + Dir);
      if CanSaveExt(OutExt) then
        SaveRasterToFile(R, Dest)
      else if not SaveFunc(R, Dest, Quality) then
        raise Exception.Create('Could not encode ' + OutExt + ' file');
    end;
    Res.Status := bfOK;
    Res.Message := Format('%d x %d', [OutW, OutH]);
    if R16 <> nil then Res.Message := Res.Message + ', 16 bits per channel'; (* hiperf *)
    Res.Message := Res.Message + Note;
  finally
    R.Free;
    R16.Free;
  end;
end;

function TBatchRunner.Run: Integer;
var
  Src: TStringList;
  I: Integer;
  Res: TBatchFileResult;
  Stop: Boolean;
begin
  FResults.Clear;
  FUsedNames.Clear;
  for I := 0 to FMacros.Count - 1 do FMacros.Objects[I].Free;
  FMacros.Clear;
  FCancelled := False;
  FCancelRequest := False;
  Src := TStringList.Create;
  try
    FJob.CollectSources(Src, ExtraLoadExts);
    for I := 0 to Src.Count - 1 do
    begin
      Stop := FCancelRequest;
      if Assigned(OnProgress) then OnProgress(Self, I, Src.Count, Src[I], Stop);
      if Stop or FCancelRequest then
      begin
        FCancelled := True;
        Break;
      end;
      Res := TBatchFileResult.Create;
      FResults.Add(Res);
      try
        ProcessFile(Src[I], I, Res);
      except
        on E: Exception do
        begin
          Res.Source := Src[I];
          Res.Status := bfFailed;
          Res.Message := E.Message;
        end;
      end;
      if Assigned(OnFileDone) then OnFileDone(Self, Res);
    end;
    if not FCancelled then
    begin
      Stop := False;
      if Assigned(OnProgress) then OnProgress(Self, Src.Count, Src.Count, '', Stop);
    end;
  finally
    Src.Free;
  end;
  Result := OKCount;
end;

initialization
  GFS := FormatSettings;
  GFS.DecimalSeparator := '.';
  GFS.ThousandSeparator := ',';

end.
