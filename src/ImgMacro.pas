unit ImgMacro;

(*
  FMXPaint - macro (action) recording and playback engine.

  A macro is an ordered list of steps. Each step names a command id and
  carries named, typed parameters. Every command is registered once, with
  its parameter schema and an execute procedure that works on a
  TImgDocument without any UI, so the same macro runs in the editor, in a
  batch job and in tests.

  -------------------------------------------------------------------------
  Registering a command (one call, usually from an initialization section)

    procedure ExecMyThing(Cmd: TMacroCommand; Doc: TImgDocument;
      P: TMacroParams; Ctx: TMacroContext);
    begin
      MyEngineThing(Doc.Active.Raster, P.Int('amount'), P.Color('tint'));
    end;

    RegisterMacroCommand('effect.my-thing', 'My Thing', 'Effects',
      [MPInt('amount', 'Amount', 50, 0, 100),
       MPColor('tint', 'Tint', clBlackPx)],
      ExecMyThing);

  - Ids are lower case: letters, digits, '.', '-' and '_'. Use a prefix
    for the area: image., edit., mask., object., effect., tone., mode.,
    file. A later registration with the same id replaces the earlier one.
  - Parameter builders: MPInt, MPFloat, MPBool, MPStr (optionally with
    a '|' list of allowed values), MPColor, MPRect. Wrap any of them in
    MPOptional(...) for a parameter that may be left out (then P.Has is
    False inside Exec and the command keeps the current value).
  - Exec receives P already validated and completed with defaults, so
    P.Int / P.Float / P.Bool / P.Str / P.Color / P.Rect never fail there.
    Raise EMacroError for a state problem ('the active object is locked');
    the player reports it with the step number. Do not push undo and do
    not call Doc.Changed: the caller does both.
  - Optionally the app attaches a dialog to a command with
    SetMacroCommandDialog(Id, Func). During interactive playback a step
    marked "show dialog" calls Func with a copy of its parameters; the
    function edits them and returns False on Cancel (which stops playback).
  - In the app, a menu command that should be recordable collects its
    parameters into a TMacroParams and runs the command through the host
    (TFPHost.RunCommand), which pushes undo, executes and records.

  -------------------------------------------------------------------------
  File format (.fxmacro): UTF-8 text, one item per line

    ; comment lines start with ';' or '#'
    FXMacro 1
    Name=Web thumbnail
    Description=Resize, sharpen and rotate
    Step: image.size width=640 height=480
    Step[dialog]: effect.unsharp-mask radius=2 amount=100 threshold=0
    Step[off]: image.rotate angle=90
    Step: file.export folder="C:\Out Folder" name={name}_web format=.jpg quality=85

  Values are written bare, or in double quotes when they hold spaces,
  quotes or backslashes (inside quotes \" \\ \n \t are escapes).
  Types: int 42 / float 1.5 (always '.') / bool true|false / string /
  colour #RRGGBB or #RRGGBBAA / rect x,y,width,height.
  Step flags in [...]: dialog = show the command's dialog during
  interactive playback; off = step is skipped.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, Contnrs, ImgCore, ImgFilters, ImgGif, ImgTone, ImgFile,
  ImgMask, ImgTransform, ImgGuides, ImgHiBit;

type
  EMacroError = class(Exception);

  (* raised by PlayMacro; StepIndex is 0-based *)
  EMacroStepError = class(EMacroError)
  public
    StepIndex: Integer;
    CommandId: string;
  end;

  (* a "show dialog" step was cancelled during interactive playback *)
  EMacroCancelled = class(EMacroError);

  TMacroParamKind = (mtInt, mtFloat, mtBool, mtString, mtColor, mtRect);

  TMacroParamDef = record
    Name: string;        (* key in the file, lower case: 'radius' *)
    Caption: string;     (* for dialogs: 'Radius' *)
    Kind: TMacroParamKind;
    Default: string;     (* default in text form *)
    HasRange: Boolean;   (* mtInt / mtFloat: MinValue..MaxValue enforced *)
    MinValue, MaxValue: Double;
    Choices: string;     (* mtString: allowed values separated by '|', '' = any *)
    Optional: Boolean;   (* may be left out; no default is filled in *)
  end;
  TMacroParamDefs = array of TMacroParamDef;

  { TMacroParams - ordered name=value list with typed access }

  TMacroParams = class
  private
    FNames: TStringList;
    FValues: TStringList;
    function GetName(I: Integer): string;
    function GetValue(I: Integer): string;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Clear;
    procedure Assign(Src: TMacroParams);
    function Clone: TMacroParams;
    function Count: Integer;
    function IndexOf(const AName: string): Integer;
    function Has(const AName: string): Boolean;
    procedure Remove(const AName: string);
    function SameAs(Other: TMacroParams): Boolean;
    (* raw text; Set adds or replaces, keeping the order of first use *)
    procedure SetStr(const AName, Value: string);
    procedure SetInt(const AName: string; Value: Integer);
    procedure SetFloat(const AName: string; Value: Double);
    procedure SetBool(const AName: string; Value: Boolean);
    procedure SetColor(const AName: string; const Value: TPixel);
    procedure SetRect(const AName: string; const Value: TIntRect);
    (* typed reads; a missing name gives Def, a malformed value raises EMacroError *)
    function Str(const AName: string; const Def: string = ''): string;
    function Int(const AName: string; Def: Integer = 0): Integer;
    function Float(const AName: string; Def: Double = 0): Double;
    function Bool(const AName: string; Def: Boolean = False): Boolean;
    function Color(const AName: string): TPixel; overload;
    function Color(const AName: string; const Def: TPixel): TPixel; overload;
    function Rect(const AName: string): TIntRect; overload;
    function Rect(const AName: string; const Def: TIntRect): TIntRect; overload;
    (* 'a=1 b="x y"' and back; Decode raises EMacroError on bad syntax *)
    function Encode: string;
    procedure Decode(const S: string);
    property Names[I: Integer]: string read GetName;
    property Values[I: Integer]: string read GetValue;
  end;

  TMacroCommand = class;

  (* writes R (already flattened) to FileName; False = format not handled *)
  TMacroRasterSave = function(R: TRaster; const FileName: string; Quality: Integer): Boolean;
  TMacroStepEvent = procedure(Sender: TObject; Index, Count: Integer; const Caption: string) of object;

  { TMacroContext - everything a command may need besides the document }

  TMacroContext = class
  public
    SourceFile: string;     (* file the document came from ({name} in file.export) *)
    OutputDir: string;      (* default folder for file.export; '' = next to the source *)
    FileIndex: Integer;     (* {n} in file.export names (batch: 1-based file number) *)
    Interactive: Boolean;   (* honour "show dialog" steps *)
    Progress: TFilterProgress;
    SaveRaster: TMacroRasterSave;  (* for formats ImgFile cannot write (JPEG...) *)
    OnStep: TMacroStepEvent;
    Exported: TStringList;  (* every file written by file.export *)
    constructor Create;
    destructor Destroy; override;
  end;

  TMacroExecProc = procedure(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams;
    Ctx: TMacroContext);
  (* shows the command's dialog over P (a copy); False = cancelled *)
  TMacroDialogFunc = function(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams): Boolean;
  (* ---- adjmacro: a read-only query; returns JSON text, raises EMacroError ---- *)
  TMacroQueryFunc = function(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams): string;

  { TMacroCommand }

  TMacroCommand = class
  public
    Id: string;
    Caption: string;
    Category: string;
    Params: TMacroParamDefs;
    Exec: TMacroExecProc;
    Dialog: TMacroDialogFunc;   (* optional, set by the UI *)
    Data: string;               (* free for the registrant (effects: filter name) *)
    Tag: Integer;
    (* ---- adjmacro ---- *)
    Query: TMacroQueryFunc;     (* queries only (RegisterMacroQuery); nil for commands *)
    Help: string;               (* optional longer text (the agent's tool description) *)
    (* ---- end adjmacro ---- *)
    function ParamIndex(const AName: string): Integer;
    (* 'Gaussian Blur (radius 3)' *)
    function Describe(P: TMacroParams): string;
  end;

  { TMacroStep }

  TMacroStep = class
  public
    CommandId: string;
    Params: TMacroParams;
    ShowDialog: Boolean;
    Enabled: Boolean;
    constructor Create(const AId: string);
    destructor Destroy; override;
    procedure Assign(Src: TMacroStep);
    function Clone: TMacroStep;
    function Describe: string;
    function Encode: string;              (* 'Step[dialog]: id a=1' *)
  end;

  { TMacro }

  TMacro = class
  private
    FSteps: TObjectList;
    function GetStep(I: Integer): TMacroStep;
  public
    Name: string;
    Description: string;
    constructor Create;
    destructor Destroy; override;
    procedure Clear;
    procedure Assign(Src: TMacro);
    function Count: Integer;
    (* copies P (may be nil) *)
    function Add(const CommandId: string; P: TMacroParams): TMacroStep; overload;
    function Add(Step: TMacroStep): TMacroStep; overload;     (* takes ownership *)
    procedure Insert(Index: Integer; Step: TMacroStep);       (* takes ownership *)
    procedure Delete(Index: Integer);
    procedure Move(FromIndex, ToIndex: Integer);
    (* checks commands and parameters of every step; one line per problem *)
    function Validate(Errors: TStrings): Boolean;
    procedure SaveToStrings(L: TStrings);
    procedure LoadFromStrings(L: TStrings);   (* raises EMacroError with the line number *)
    procedure SaveToFile(const FileName: string);
    procedure LoadFromFile(const FileName: string);
    property Steps[I: Integer]: TMacroStep read GetStep; default;
  end;

  { TMacroRecorder - collects the commands the user runs while recording }

  TMacroRecorder = class
  private
    FMacro: TMacro;
    FRecording: Boolean;
    FOnChange: TNotifyEvent;
    procedure DoChange;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Start(const AName: string);
    (* ends recording; returns the macro (caller owns it), nil when not recording *)
    function Stop: TMacro;
    procedure Cancel;
    (* appends a step (P copied) when recording; ignored otherwise *)
    procedure Add(const CommandId: string; P: TMacroParams);
    (* appends the enabled steps of M (a macro played while recording) *)
    procedure AddMacro(M: TMacro);
    property Recording: Boolean read FRecording;
    property Macro: TMacro read FMacro;          (* steps so far *)
    property OnChange: TNotifyEvent read FOnChange write FOnChange;
  end;

(* ---------- registry ---------- *)

function RegisterMacroCommand(const Id, Caption, Category: string;
  const Params: array of TMacroParamDef; Exec: TMacroExecProc): TMacroCommand;
procedure SetMacroCommandDialog(const Id: string; Dialog: TMacroDialogFunc);
function MacroCommandCount: Integer;
function MacroCommandAt(Index: Integer): TMacroCommand;
function FindMacroCommand(const Id: string): TMacroCommand;   (* nil if unknown *)

(* ---- adjmacro: read-only queries ----
   A query has an id and typed parameters like a command, but it changes
   nothing and returns JSON text: it is never recorded, pushes no undo and
   is not a macro step. The agent panel offers every query as a tool whose
   result goes back to the model. *)
function RegisterMacroQuery(const Id, Caption, Category: string;
  const Params: array of TMacroParamDef; Query: TMacroQueryFunc): TMacroCommand;
function MacroQueryCount: Integer;
function MacroQueryAt(Index: Integer): TMacroCommand;
function FindMacroQuery(const Id: string): TMacroCommand;     (* nil if unknown *)
(* resolves P (may be nil) and runs the query; raises EMacroError *)
function RunMacroQuery(Doc: TImgDocument; const Id: string; P: TMacroParams): string;
(* ---- end adjmacro ---- *)

(* parameter builders *)
function MPInt(const AName, ACaption: string; Def, AMin, AMax: Integer): TMacroParamDef;
function MPFloat(const AName, ACaption: string; Def, AMin, AMax: Double): TMacroParamDef;
function MPBool(const AName, ACaption: string; Def: Boolean): TMacroParamDef;
function MPStr(const AName, ACaption, Def: string; const Choices: string = ''): TMacroParamDef;
function MPColor(const AName, ACaption: string; const Def: TPixel): TMacroParamDef;
function MPRect(const AName, ACaption: string): TMacroParamDef;
function MPOptional(const D: TMacroParamDef): TMacroParamDef;

(* ---------- running ---------- *)

(* Returns a new, validated copy of P with defaults filled in. Raises
   EMacroError for an unknown parameter, a malformed value, a value out of
   range or not among the choices. *)
function ResolveMacroParams(Cmd: TMacroCommand; P: TMacroParams): TMacroParams;
(* resolves and runs one command (no undo, no OnChange: callers do that).
   P may be nil (all defaults); Ctx may be nil. *)
procedure ExecuteMacroCommand(Doc: TImgDocument; const Id: string; P: TMacroParams;
  Ctx: TMacroContext = nil);
(* Validates the whole macro, then runs every enabled step in order inside
   Doc.BeginUpdate/EndUpdate. A failure raises EMacroStepError (or
   EMacroCancelled) naming the step; steps before it stay applied. *)
procedure PlayMacro(Macro: TMacro; Doc: TImgDocument; Ctx: TMacroContext = nil);

(* the application's recorder (one per process) *)
function MacroRecorder: TMacroRecorder;

var
  (* used for "show dialog" steps of commands without their own dialog
     (the app sets a generic parameter editor); nil = run without asking *)
  DefaultMacroDialog: TMacroDialogFunc = nil;

(* ---------- helpers ---------- *)

function MacroFloatStr(V: Double): string;     (* shortest text that reads back exactly *)
function MacroColorStr(const C: TPixel): string;
function MacroRectStr(const R: TIntRect): string;
(* 'Gaussian Blur' -> 'gaussian-blur' *)
function MacroSlug(const S: string): string;
(* id of the effect command for an ImgFilters index ('effect.gaussian-blur') *)
function EffectCommandId(FilterIndex: Integer): string;
(* fills P from an effect run (params in filter order, colour when used) *)
procedure EffectToParams(FilterIndex: Integer; const Values: array of Single;
  const Color: TPixel; P: TMacroParams);
(* back to ApplyFilter arguments; False when Cmd is not an effect command *)
function ParamsToEffect(Cmd: TMacroCommand; P: TMacroParams; out FilterIndex: Integer;
  out Values: TFilterParamArray; out Color: TPixel): Boolean;
(* curve / levels channel text ('0,0 128,150 255,255' / '10,245,1.2,0,255') *)
function CurveToText(const Pts: TCurvePoints): string;
function TextToCurve(const S: string): TCurvePoints;
function LevelsToText(const L: TLevelsParams): string;
function TextToLevels(const S: string): TLevelsParams;
procedure CurveSetToParams(const S: TCurveSet; P: TMacroParams);
procedure LevelsSetToParams(const S: TLevelsSet; P: TMacroParams);
(* anchor index 0..8 (row-major, 4 = centre) <-> 'top-left' ... 'bottom-right' *)
function AnchorName(Anchor: Integer): string;
function AnchorFromName(const S: string): Integer;

const
  MacroFileExt = '.fxmacro';
  MacroAnchorChoices = 'top-left|top|top-right|left|center|right|bottom-left|bottom|bottom-right';
  ParamKindNames: array[TMacroParamKind] of string =
    ('int', 'float', 'bool', 'string', 'colour', 'rect');

implementation

uses
  ImgShadowHigh, (* adjmore *)
  ImgHiFx, (* hifx: 16-bit resampling *)
  ImgLayers; (* layers: groups, layer masks, clipping *)

var
  GCommands: TObjectList;   (* TMacroCommand, owned *)
  GQueries: TObjectList;    (* adjmacro: TMacroCommand with Query set, owned *)
  GFS: TFormatSettings;
  GRecorder: TMacroRecorder;

const
  ChannelKeys: array[TToneChannel] of string = ('rgb', 'red', 'green', 'blue', 'alpha');

(* ====================================================================== *)
(* text helpers                                                           *)
(* ====================================================================== *)

function MacroFloatStr(V: Double): string;
var
  P: Integer;
  S, T: Single;
  D: Double;
begin
  if IsNan(V) or IsInfinite(V) then
  begin
    Result := '0';
    Exit;
  end;
  if Frac(V) = 0 then
    if Abs(V) < 1E15 then
    begin
      Result := IntToStr(Trunc(V));
      Exit;
    end;
  S := V;
  D := S;
  if D = V then
  begin
    (* a Single: shortest text that reads back as the same Single *)
    for P := 6 to 9 do
    begin
      Result := FloatToStrF(V, ffGeneral, P, 0, GFS);
      T := StrToFloat(Result, GFS);
      if T = S then Exit;
    end;
  end;
  for P := 15 to 17 do
  begin
    Result := FloatToStrF(V, ffGeneral, P, 0, GFS);
    D := StrToFloat(Result, GFS);
    if D = V then Exit;
  end;
end;

function TryMacroFloat(const S: string; out V: Double): Boolean;
var
  T: string;
  I: Integer;
begin
  T := Trim(S);
  Result := False;
  if T = '' then Exit;
  for I := 1 to Length(T) do
    if not CharInSet(T[I], ['0'..'9', '.', '-', '+', 'e', 'E']) then Exit;
  Result := TryStrToFloat(T, V, GFS);
  if Result then Result := not (IsNan(V) or IsInfinite(V));
end;

function TryMacroInt(const S: string; out V: Integer): Boolean;
var
  T: string;
  I: Integer;
begin
  T := Trim(S);
  Result := False;
  if T = '' then Exit;
  for I := 1 to Length(T) do
    if not (CharInSet(T[I], ['0'..'9']) or ((I = 1) and CharInSet(T[I], ['-', '+']))) then Exit;
  Result := TryStrToInt(T, V);
end;

function TryMacroBool(const S: string; out V: Boolean): Boolean;
var
  T: string;
begin
  T := LowerCase(Trim(S));
  Result := True;
  if (T = 'true') or (T = 'yes') or (T = 'on') or (T = '1') then V := True
  else if (T = 'false') or (T = 'no') or (T = 'off') or (T = '0') then V := False
  else Result := False;
end;

function MacroColorStr(const C: TPixel): string;
begin
  Result := Format('#%.2X%.2X%.2X', [C.R, C.G, C.B]);
  if C.A <> 255 then Result := Result + Format('%.2X', [C.A]);
end;

function TryMacroColor(const S: string; out C: TPixel): Boolean;
var
  T: string;
  I: Integer;
  V: Cardinal;
begin
  Result := False;
  T := Trim(S);
  if (T = '') or (T[1] <> '#') then Exit;
  Delete(T, 1, 1);
  if (Length(T) <> 6) and (Length(T) <> 8) then Exit;
  for I := 1 to Length(T) do
    if not CharInSet(T[I], ['0'..'9', 'a'..'f', 'A'..'F']) then Exit;
  V := StrToInt('$' + Copy(T, 1, 6));
  C.R := (V shr 16) and $FF;
  C.G := (V shr 8) and $FF;
  C.B := V and $FF;
  if Length(T) = 8 then C.A := StrToInt('$' + Copy(T, 7, 2)) else C.A := 255;
  Result := True;
end;

function MacroRectStr(const R: TIntRect): string;
begin
  Result := Format('%d,%d,%d,%d', [R.Left, R.Top, R.Right - R.Left, R.Bottom - R.Top]);
end;

function TryMacroRect(const S: string; out R: TIntRect): Boolean;
var
  L: TStringList;
  V: array[0..3] of Integer;
  I: Integer;
begin
  Result := False;
  L := TStringList.Create;
  try
    L.StrictDelimiter := True;
    L.Delimiter := ',';
    L.DelimitedText := Trim(S);
    if L.Count <> 4 then Exit;
    for I := 0 to 3 do
      if not TryMacroInt(L[I], V[I]) then Exit;
    if (V[2] < 0) or (V[3] < 0) then Exit;
    R := IntRect(V[0], V[1], V[0] + V[2], V[1] + V[3]);
    Result := True;
  finally
    L.Free;
  end;
end;

function MacroSlug(const S: string): string;
var
  I: Integer;
  C: Char;
  Dash: Boolean;
begin
  Result := '';
  Dash := False;
  for I := 1 to Length(S) do
  begin
    C := S[I];
    if CharInSet(C, ['A'..'Z']) then C := Chr(Ord(C) + 32);
    if CharInSet(C, ['a'..'z', '0'..'9']) then
    begin
      if Dash and (Result <> '') then Result := Result + '-';
      Dash := False;
      Result := Result + C;
    end
    else
      Dash := True;
  end;
  if Result = '' then Result := 'x';
end;

function ValidId(const S: string): Boolean;
var
  I: Integer;
begin
  Result := S <> '';
  for I := 1 to Length(S) do
    if not CharInSet(S[I], ['a'..'z', '0'..'9', '.', '-', '_']) then Result := False;
end;

function QuoteValue(const V: string): string;
var
  I: Integer;
  Need: Boolean;
begin
  Need := V = '';
  for I := 1 to Length(V) do
    if (V[I] <= ' ') or (V[I] = '"') or (V[I] = '\') then Need := True;
  if not Need then
  begin
    Result := V;
    Exit;
  end;
  Result := '"';
  for I := 1 to Length(V) do
    case V[I] of
      '"': Result := Result + '\"';
      '\': Result := Result + '\\';
      #10: Result := Result + '\n';
      #13: Result := Result + '\r';
      #9: Result := Result + '\t';
    else
      Result := Result + V[I];
    end;
  Result := Result + '"';
end;

function AnchorName(Anchor: Integer): string;
const
  N: array[0..8] of string = ('top-left', 'top', 'top-right', 'left', 'center', 'right',
    'bottom-left', 'bottom', 'bottom-right');
begin
  Result := N[EnsureRange(Anchor, 0, 8)];
end;

function AnchorFromName(const S: string): Integer;
var
  I: Integer;
begin
  for I := 0 to 8 do
    if SameText(S, AnchorName(I)) then
    begin
      Result := I;
      Exit;
    end;
  if SameText(S, 'centre') then Result := 4 else Result := -1;
end;

(* ====================================================================== *)
(* TMacroParams                                                           *)
(* ====================================================================== *)

constructor TMacroParams.Create;
begin
  inherited Create;
  FNames := TStringList.Create;
  FValues := TStringList.Create;
end;

destructor TMacroParams.Destroy;
begin
  FNames.Free;
  FValues.Free;
  inherited;
end;

procedure TMacroParams.Clear;
begin
  FNames.Clear;
  FValues.Clear;
end;

procedure TMacroParams.Assign(Src: TMacroParams);
begin
  if Src = Self then Exit;
  Clear;
  if Src = nil then Exit;
  FNames.Assign(Src.FNames);
  FValues.Assign(Src.FValues);
end;

function TMacroParams.Clone: TMacroParams;
begin
  Result := TMacroParams.Create;
  Result.Assign(Self);
end;

function TMacroParams.Count: Integer;
begin
  Result := FNames.Count;
end;

function TMacroParams.GetName(I: Integer): string;
begin
  Result := FNames[I];
end;

function TMacroParams.GetValue(I: Integer): string;
begin
  Result := FValues[I];
end;

function TMacroParams.IndexOf(const AName: string): Integer;
var
  I: Integer;
begin
  for I := 0 to FNames.Count - 1 do
    if SameText(FNames[I], AName) then
    begin
      Result := I;
      Exit;
    end;
  Result := -1;
end;

function TMacroParams.Has(const AName: string): Boolean;
begin
  Result := IndexOf(AName) >= 0;
end;

procedure TMacroParams.Remove(const AName: string);
var
  I: Integer;
begin
  I := IndexOf(AName);
  if I < 0 then Exit;
  FNames.Delete(I);
  FValues.Delete(I);
end;

function TMacroParams.SameAs(Other: TMacroParams): Boolean;
var
  I, J: Integer;
begin
  Result := (Other <> nil) and (Other.Count = Count);
  if not Result then Exit;
  for I := 0 to Count - 1 do
  begin
    J := Other.IndexOf(FNames[I]);
    if (J < 0) or (Other.FValues[J] <> FValues[I]) then
    begin
      Result := False;
      Exit;
    end;
  end;
end;

procedure TMacroParams.SetStr(const AName, Value: string);
var
  I: Integer;
begin
  I := IndexOf(AName);
  if I >= 0 then
    FValues[I] := Value
  else
  begin
    FNames.Add(LowerCase(AName));
    FValues.Add(Value);
  end;
end;

procedure TMacroParams.SetInt(const AName: string; Value: Integer);
begin
  SetStr(AName, IntToStr(Value));
end;

procedure TMacroParams.SetFloat(const AName: string; Value: Double);
begin
  SetStr(AName, MacroFloatStr(Value));
end;

procedure TMacroParams.SetBool(const AName: string; Value: Boolean);
begin
  if Value then SetStr(AName, 'true') else SetStr(AName, 'false');
end;

procedure TMacroParams.SetColor(const AName: string; const Value: TPixel);
begin
  SetStr(AName, MacroColorStr(Value));
end;

procedure TMacroParams.SetRect(const AName: string; const Value: TIntRect);
begin
  SetStr(AName, MacroRectStr(Value));
end;

function TMacroParams.Str(const AName: string; const Def: string): string;
var
  I: Integer;
begin
  I := IndexOf(AName);
  if I < 0 then Result := Def else Result := FValues[I];
end;

function BadValue(const AName, V, What: string): EMacroError;
begin
  Result := EMacroError.CreateFmt('Parameter "%s": "%s" is not %s', [AName, V, What]);
end;

function TMacroParams.Int(const AName: string; Def: Integer): Integer;
var
  I: Integer;
  D: Double;
begin
  I := IndexOf(AName);
  if I < 0 then
  begin
    Result := Def;
    Exit;
  end;
  if TryMacroInt(FValues[I], Result) then Exit;
  (* a whole float such as 3.0 is accepted *)
  if TryMacroFloat(FValues[I], D) and (Frac(D) = 0) and (Abs(D) < MaxInt) then
    Result := Trunc(D)
  else
    raise BadValue(AName, FValues[I], 'a whole number');
end;

function TMacroParams.Float(const AName: string; Def: Double): Double;
var
  I: Integer;
begin
  I := IndexOf(AName);
  if I < 0 then
    Result := Def
  else if not TryMacroFloat(FValues[I], Result) then
    raise BadValue(AName, FValues[I], 'a number');
end;

function TMacroParams.Bool(const AName: string; Def: Boolean): Boolean;
var
  I: Integer;
begin
  I := IndexOf(AName);
  if I < 0 then
    Result := Def
  else if not TryMacroBool(FValues[I], Result) then
    raise BadValue(AName, FValues[I], 'true or false');
end;

function TMacroParams.Color(const AName: string): TPixel;
begin
  Result := Color(AName, clBlackPx);
end;

function TMacroParams.Color(const AName: string; const Def: TPixel): TPixel;
var
  I: Integer;
begin
  I := IndexOf(AName);
  if I < 0 then
    Result := Def
  else if not TryMacroColor(FValues[I], Result) then
    raise BadValue(AName, FValues[I], 'a colour (#RRGGBB or #RRGGBBAA)');
end;

function TMacroParams.Rect(const AName: string): TIntRect;
begin
  Result := Rect(AName, IntRect(0, 0, 0, 0));
end;

function TMacroParams.Rect(const AName: string; const Def: TIntRect): TIntRect;
var
  I: Integer;
begin
  I := IndexOf(AName);
  if I < 0 then
    Result := Def
  else if not TryMacroRect(FValues[I], Result) then
    raise BadValue(AName, FValues[I], 'a rectangle (x,y,width,height)');
end;

function TMacroParams.Encode: string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to Count - 1 do
  begin
    if I > 0 then Result := Result + ' ';
    Result := Result + FNames[I] + '=' + QuoteValue(FValues[I]);
  end;
end;

procedure TMacroParams.Decode(const S: string);
var
  I, N, Start: Integer;
  K, V: string;
  C: Char;
begin
  Clear;
  N := Length(S);
  I := 1;
  while True do
  begin
    while (I <= N) and (S[I] <= ' ') do Inc(I);
    if I > N then Break;
    Start := I;
    while (I <= N) and (S[I] <> '=') and (S[I] > ' ') do Inc(I);
    K := LowerCase(Copy(S, Start, I - Start));
    if (I > N) or (S[I] <> '=') then
      raise EMacroError.CreateFmt('Expected name=value at "%s"', [Copy(S, Start, 40)]);
    if not ValidId(K) then
      raise EMacroError.CreateFmt('Bad parameter name "%s"', [K]);
    Inc(I); (* '=' *)
    V := '';
    if (I <= N) and (S[I] = '"') then
    begin
      Inc(I);
      while True do
      begin
        if I > N then
          raise EMacroError.CreateFmt('Missing closing quote for "%s"', [K]);
        C := S[I];
        if C = '"' then
        begin
          Inc(I);
          Break;
        end;
        if (C = '\') and (I < N) then
        begin
          Inc(I);
          case S[I] of
            'n': V := V + #10;
            'r': V := V + #13;
            't': V := V + #9;
          else
            V := V + S[I];
          end;
        end
        else
          V := V + C;
        Inc(I);
      end;
      if (I <= N) and (S[I] > ' ') then
        raise EMacroError.CreateFmt('Expected a space after the value of "%s"', [K]);
    end
    else
    begin
      Start := I;
      while (I <= N) and (S[I] > ' ') do Inc(I);
      V := Copy(S, Start, I - Start);
    end;
    if Has(K) then
      raise EMacroError.CreateFmt('Parameter "%s" is given twice', [K]);
    SetStr(K, V);
  end;
end;

(* ====================================================================== *)
(* TMacroContext / TMacroCommand                                          *)
(* ====================================================================== *)

constructor TMacroContext.Create;
begin
  inherited Create;
  Exported := TStringList.Create;
  FileIndex := 1;
end;

destructor TMacroContext.Destroy;
begin
  Exported.Free;
  inherited;
end;

function TMacroCommand.ParamIndex(const AName: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(Params) do
    if SameText(Params[I].Name, AName) then
    begin
      Result := I;
      Exit;
    end;
  Result := -1;
end;

function TMacroCommand.Describe(P: TMacroParams): string;
var
  I: Integer;
  S: string;
begin
  Result := Caption;
  if (P = nil) or (P.Count = 0) then Exit;
  S := '';
  for I := 0 to P.Count - 1 do
  begin
    if S <> '' then S := S + ', ';
    S := S + P.Names[I] + ' ' + P.Values[I];
  end;
  Result := Result + ' (' + S + ')';
end;

(* ====================================================================== *)
(* registry                                                               *)
(* ====================================================================== *)

function MacroCommandCount: Integer;
begin
  Result := GCommands.Count;
end;

function MacroCommandAt(Index: Integer): TMacroCommand;
begin
  Result := TMacroCommand(GCommands[Index]);
end;

function FindMacroCommand(const Id: string): TMacroCommand;
var
  I: Integer;
begin
  for I := 0 to GCommands.Count - 1 do
    if SameText(TMacroCommand(GCommands[I]).Id, Id) then
    begin
      Result := TMacroCommand(GCommands[I]);
      Exit;
    end;
  Result := nil;
end;

function RegisterMacroCommand(const Id, Caption, Category: string;
  const Params: array of TMacroParamDef; Exec: TMacroExecProc): TMacroCommand;
var
  I: Integer;
  Old: TMacroCommand;
begin
  if not ValidId(Id) then
    raise EMacroError.CreateFmt('Invalid macro command id "%s"', [Id]);
  Result := TMacroCommand.Create;
  Result.Id := Id;
  Result.Caption := Caption;
  Result.Category := Category;
  Result.Exec := Exec;
  SetLength(Result.Params, Length(Params));
  for I := 0 to High(Params) do
  begin
    Result.Params[I] := Params[I];
    Result.Params[I].Name := LowerCase(Params[I].Name);
    if Result.Params[I].Caption = '' then Result.Params[I].Caption := Params[I].Name;
  end;
  Old := FindMacroCommand(Id);
  if Old <> nil then
  begin
    Result.Dialog := Old.Dialog;
    GCommands[GCommands.IndexOf(Old)] := Result;  (* frees Old *)
  end
  else
    GCommands.Add(Result);
end;

(* ---- adjmacro: read-only queries ---- *)

function MacroQueryCount: Integer;
begin
  Result := GQueries.Count;
end;

function MacroQueryAt(Index: Integer): TMacroCommand;
begin
  Result := TMacroCommand(GQueries[Index]);
end;

function FindMacroQuery(const Id: string): TMacroCommand;
var
  I: Integer;
begin
  for I := 0 to GQueries.Count - 1 do
    if SameText(TMacroCommand(GQueries[I]).Id, Id) then
    begin
      Result := TMacroCommand(GQueries[I]);
      Exit;
    end;
  Result := nil;
end;

function RegisterMacroQuery(const Id, Caption, Category: string;
  const Params: array of TMacroParamDef; Query: TMacroQueryFunc): TMacroCommand;
var
  I: Integer;
  Old: TMacroCommand;
begin
  if not ValidId(Id) then
    raise EMacroError.CreateFmt('Invalid macro query id "%s"', [Id]);
  Result := TMacroCommand.Create;
  Result.Id := Id;
  Result.Caption := Caption;
  Result.Category := Category;
  Result.Query := Query;
  SetLength(Result.Params, Length(Params));
  for I := 0 to High(Params) do
  begin
    Result.Params[I] := Params[I];
    Result.Params[I].Name := LowerCase(Params[I].Name);
    if Result.Params[I].Caption = '' then Result.Params[I].Caption := Params[I].Name;
  end;
  Old := FindMacroQuery(Id);
  if Old <> nil then GQueries[GQueries.IndexOf(Old)] := Result  (* frees Old *)
  else GQueries.Add(Result);
end;

function RunMacroQuery(Doc: TImgDocument; const Id: string; P: TMacroParams): string;
var
  Cmd: TMacroCommand;
  R: TMacroParams;
begin
  if Doc = nil then raise EMacroError.Create('No document');
  Cmd := FindMacroQuery(Id);
  if Cmd = nil then raise EMacroError.CreateFmt('Unknown query "%s"', [Id]);
  R := ResolveMacroParams(Cmd, P);
  try
    Result := Cmd.Query(Cmd, Doc, R);
  finally
    R.Free;
  end;
end;
(* ---- end adjmacro ---- *)

procedure SetMacroCommandDialog(const Id: string; Dialog: TMacroDialogFunc);
var
  C: TMacroCommand;
begin
  C := FindMacroCommand(Id);
  if C <> nil then C.Dialog := Dialog;
end;

function MPBase(const AName, ACaption: string; AKind: TMacroParamKind;
  const Def: string): TMacroParamDef;
begin
  Result.Name := AName;
  Result.Caption := ACaption;
  Result.Kind := AKind;
  Result.Default := Def;
  Result.HasRange := False;
  Result.MinValue := 0;
  Result.MaxValue := 0;
  Result.Choices := '';
  Result.Optional := False;
end;

function MPInt(const AName, ACaption: string; Def, AMin, AMax: Integer): TMacroParamDef;
begin
  Result := MPBase(AName, ACaption, mtInt, IntToStr(Def));
  Result.HasRange := True;
  Result.MinValue := AMin;
  Result.MaxValue := AMax;
end;

function MPFloat(const AName, ACaption: string; Def, AMin, AMax: Double): TMacroParamDef;
begin
  Result := MPBase(AName, ACaption, mtFloat, MacroFloatStr(Def));
  Result.HasRange := True;
  Result.MinValue := AMin;
  Result.MaxValue := AMax;
end;

function MPBool(const AName, ACaption: string; Def: Boolean): TMacroParamDef;
begin
  if Def then
    Result := MPBase(AName, ACaption, mtBool, 'true')
  else
    Result := MPBase(AName, ACaption, mtBool, 'false');
end;

function MPStr(const AName, ACaption, Def: string; const Choices: string): TMacroParamDef;
begin
  Result := MPBase(AName, ACaption, mtString, Def);
  Result.Choices := Choices;
end;

function MPColor(const AName, ACaption: string; const Def: TPixel): TMacroParamDef;
begin
  Result := MPBase(AName, ACaption, mtColor, MacroColorStr(Def));
end;

function MPRect(const AName, ACaption: string): TMacroParamDef;
begin
  Result := MPBase(AName, ACaption, mtRect, '0,0,1,1');
end;

function MPOptional(const D: TMacroParamDef): TMacroParamDef;
begin
  Result := D;
  Result.Optional := True;
end;

function InChoices(const V, Choices: string): Boolean;
var
  L: TStringList;
  I: Integer;
begin
  L := TStringList.Create;
  try
    L.StrictDelimiter := True;
    L.Delimiter := '|';
    L.DelimitedText := Choices;
    Result := False;
    for I := 0 to L.Count - 1 do
      if SameText(L[I], V) then Result := True;
  finally
    L.Free;
  end;
end;

(* checks one value against its definition; returns the normalised text *)
function ValueError(Cmd: TMacroCommand; const D: TMacroParamDef; const V, What: string): EMacroError;
begin
  Result := EMacroError.CreateFmt('%s: parameter "%s" = "%s" %s', [Cmd.Id, D.Name, V, What]);
end;

function CheckValue(Cmd: TMacroCommand; const D: TMacroParamDef; const V: string): string;
var
  IV: Integer;
  FV: Double;
  BV: Boolean;
  CV: TPixel;
  RV: TIntRect;
  Rng: string;
begin
  Rng := '';
  if D.HasRange then
    Rng := Format('is out of range (%s..%s)', [MacroFloatStr(D.MinValue), MacroFloatStr(D.MaxValue)]);
  case D.Kind of
    mtInt:
      begin
        if not TryMacroInt(V, IV) then
          if TryMacroFloat(V, FV) and (Frac(FV) = 0) and (Abs(FV) < MaxInt) then
            IV := Trunc(FV)
          else
            raise ValueError(Cmd, D, V, 'is not a whole number');
        if D.HasRange and ((IV < D.MinValue) or (IV > D.MaxValue)) then raise ValueError(Cmd, D, V, Rng);
        Result := IntToStr(IV);
      end;
    mtFloat:
      begin
        if not TryMacroFloat(V, FV) then raise ValueError(Cmd, D, V, 'is not a number');
        (* a hair of tolerance for values that went through Single *)
        if D.HasRange and ((FV < D.MinValue - 1E-6 * Max(1, Abs(D.MinValue))) or
          (FV > D.MaxValue + 1E-6 * Max(1, Abs(D.MaxValue)))) then raise ValueError(Cmd, D, V, Rng);
        Result := Trim(V);
      end;
    mtBool:
      begin
        if not TryMacroBool(V, BV) then raise ValueError(Cmd, D, V, 'is not true or false');
        if BV then Result := 'true' else Result := 'false';
      end;
    mtColor:
      begin
        if not TryMacroColor(V, CV) then raise ValueError(Cmd, D, V, 'is not a colour (#RRGGBB or #RRGGBBAA)');
        Result := MacroColorStr(CV);
      end;
    mtRect:
      begin
        if not TryMacroRect(V, RV) then raise ValueError(Cmd, D, V, 'is not a rectangle (x,y,width,height)');
        Result := MacroRectStr(RV);
      end;
  else
    begin
      if (D.Choices <> '') and not InChoices(V, D.Choices) then
        raise ValueError(Cmd, D, V, 'is not one of ' + StringReplace(D.Choices, '|', ', ', [rfReplaceAll]));
      if D.Choices <> '' then Result := LowerCase(V) else Result := V;
    end;
  end;
end;

function ResolveMacroParams(Cmd: TMacroCommand; P: TMacroParams): TMacroParams;
var
  I, K: Integer;
begin
  Result := TMacroParams.Create;
  try
    if P <> nil then
      for I := 0 to P.Count - 1 do
        if Cmd.ParamIndex(P.Names[I]) < 0 then
          raise EMacroError.CreateFmt('%s: unknown parameter "%s"', [Cmd.Id, P.Names[I]]);
    for K := 0 to High(Cmd.Params) do
    begin
      if (P <> nil) and P.Has(Cmd.Params[K].Name) then
        Result.SetStr(Cmd.Params[K].Name, CheckValue(Cmd, Cmd.Params[K], P.Str(Cmd.Params[K].Name)))
      else if not Cmd.Params[K].Optional then
        Result.SetStr(Cmd.Params[K].Name, Cmd.Params[K].Default);
    end;
  except
    Result.Free;
    raise;
  end;
end;

procedure ExecuteMacroCommand(Doc: TImgDocument; const Id: string; P: TMacroParams;
  Ctx: TMacroContext);
var
  Cmd: TMacroCommand;
  R: TMacroParams;
  OwnCtx: Boolean;
begin
  if Doc = nil then raise EMacroError.Create('No document');
  Cmd := FindMacroCommand(Id);
  if Cmd = nil then raise EMacroError.CreateFmt('Unknown command "%s"', [Id]);
  R := ResolveMacroParams(Cmd, P);
  OwnCtx := Ctx = nil;
  if OwnCtx then Ctx := TMacroContext.Create;
  try
    Cmd.Exec(Cmd, Doc, R, Ctx);
    Doc.Changed;
  finally
    R.Free;
    if OwnCtx then Ctx.Free;
  end;
end;

procedure PlayMacro(Macro: TMacro; Doc: TImgDocument; Ctx: TMacroContext);
var
  I, N, Done: Integer;
  St: TMacroStep;
  Cmd: TMacroCommand;
  R, Edited: TMacroParams;
  OwnCtx, Ok: Boolean;
  E: EMacroStepError;
  Errors: TStringList;
begin
  if Doc = nil then raise EMacroError.Create('No document');
  (* catch unknown commands and bad parameters before anything changes *)
  Errors := TStringList.Create;
  try
    if not Macro.Validate(Errors) then
    begin
      E := EMacroStepError.Create(Errors[0]);
      E.StepIndex := Integer(NativeInt(Errors.Objects[0]));
      E.CommandId := Macro[E.StepIndex].CommandId;
      raise E;
    end;
  finally
    Errors.Free;
  end;
  OwnCtx := Ctx = nil;
  if OwnCtx then Ctx := TMacroContext.Create;
  N := 0;
  for I := 0 to Macro.Count - 1 do
    if Macro[I].Enabled then Inc(N);
  Done := 0;
  Doc.BeginUpdate;
  try
    for I := 0 to Macro.Count - 1 do
    begin
      St := Macro[I];
      if not St.Enabled then Continue;
      Cmd := FindMacroCommand(St.CommandId);
      if Assigned(Ctx.OnStep) then Ctx.OnStep(Ctx, Done, N, Cmd.Caption);
      Inc(Done);
      R := nil;
      try
        try
          R := ResolveMacroParams(Cmd, St.Params);
          if St.ShowDialog and Ctx.Interactive and (Assigned(Cmd.Dialog) or
            Assigned(DefaultMacroDialog)) then
          begin
            (* the dialog edits a copy; what it returns is validated again *)
            Edited := R.Clone;
            try
              if Assigned(Cmd.Dialog) then Ok := Cmd.Dialog(Cmd, Doc, Edited)
              else Ok := DefaultMacroDialog(Cmd, Doc, Edited);
              if not Ok then
                raise EMacroCancelled.CreateFmt('Step %d (%s) was cancelled', [I + 1, Cmd.Caption]);
              R.Free;
              R := nil;
              R := ResolveMacroParams(Cmd, Edited);
            finally
              Edited.Free;
            end;
          end;
          Cmd.Exec(Cmd, Doc, R, Ctx);
          Doc.Changed;
        except
          on EMacroCancelled do raise;
          on Ex: Exception do
          begin
            E := EMacroStepError.CreateFmt('Step %d (%s): %s', [I + 1, Cmd.Caption, Ex.Message]);
            E.StepIndex := I;
            E.CommandId := Cmd.Id;
            raise E;
          end;
        end;
      finally
        R.Free;
      end;
    end;
  finally
    Doc.EndUpdate;
    if OwnCtx then Ctx.Free;
  end;
end;

(* ====================================================================== *)
(* TMacroRecorder                                                         *)
(* ====================================================================== *)

function MacroRecorder: TMacroRecorder;
begin
  Result := GRecorder;
end;

constructor TMacroRecorder.Create;
begin
  inherited Create;
  FMacro := TMacro.Create;
end;

destructor TMacroRecorder.Destroy;
begin
  FMacro.Free;
  inherited;
end;

procedure TMacroRecorder.DoChange;
begin
  if Assigned(FOnChange) then FOnChange(Self);
end;

procedure TMacroRecorder.Start(const AName: string);
begin
  FMacro.Clear;
  FMacro.Name := AName;
  FRecording := True;
  DoChange;
end;

function TMacroRecorder.Stop: TMacro;
begin
  Result := nil;
  if not FRecording then Exit;
  FRecording := False;
  Result := FMacro;
  FMacro := TMacro.Create;
  DoChange;
end;

procedure TMacroRecorder.Cancel;
begin
  FRecording := False;
  FMacro.Clear;
  DoChange;
end;

procedure TMacroRecorder.Add(const CommandId: string; P: TMacroParams);
begin
  if not FRecording then Exit;
  FMacro.Add(CommandId, P);
  DoChange;
end;

procedure TMacroRecorder.AddMacro(M: TMacro);
var
  I: Integer;
begin
  if not FRecording or (M = nil) then Exit;
  for I := 0 to M.Count - 1 do
    if M[I].Enabled then
    begin
      FMacro.Add(M[I].CommandId, M[I].Params).ShowDialog := M[I].ShowDialog;
    end;
  DoChange;
end;

(* ====================================================================== *)
(* TMacroStep / TMacro                                                    *)
(* ====================================================================== *)

constructor TMacroStep.Create(const AId: string);
begin
  inherited Create;
  CommandId := AId;
  Params := TMacroParams.Create;
  Enabled := True;
end;

destructor TMacroStep.Destroy;
begin
  Params.Free;
  inherited;
end;

procedure TMacroStep.Assign(Src: TMacroStep);
begin
  CommandId := Src.CommandId;
  Params.Assign(Src.Params);
  ShowDialog := Src.ShowDialog;
  Enabled := Src.Enabled;
end;

function TMacroStep.Clone: TMacroStep;
begin
  Result := TMacroStep.Create(CommandId);
  Result.Assign(Self);
end;

function TMacroStep.Describe: string;
var
  Cmd: TMacroCommand;
begin
  Cmd := FindMacroCommand(CommandId);
  if Cmd = nil then
    Result := CommandId + ' (unknown command)'
  else
    Result := Cmd.Describe(Params);
  if ShowDialog then Result := Result + ' [dialog]';
  if not Enabled then Result := Result + ' [off]';
end;

function TMacroStep.Encode: string;
var
  F: string;
begin
  F := '';
  if ShowDialog then F := 'dialog';
  if not Enabled then
  begin
    if F <> '' then F := F + ',';
    F := F + 'off';
  end;
  Result := 'Step';
  if F <> '' then Result := Result + '[' + F + ']';
  Result := Result + ': ' + CommandId;
  if Params.Count > 0 then Result := Result + ' ' + Params.Encode;
end;

constructor TMacro.Create;
begin
  inherited Create;
  FSteps := TObjectList.Create(True);
end;

destructor TMacro.Destroy;
begin
  FSteps.Free;
  inherited;
end;

procedure TMacro.Clear;
begin
  FSteps.Clear;
  Name := '';
  Description := '';
end;

procedure TMacro.Assign(Src: TMacro);
var
  I: Integer;
begin
  if Src = Self then Exit;
  Clear;
  Name := Src.Name;
  Description := Src.Description;
  for I := 0 to Src.Count - 1 do Add(Src[I].Clone);
end;

function TMacro.Count: Integer;
begin
  Result := FSteps.Count;
end;

function TMacro.GetStep(I: Integer): TMacroStep;
begin
  Result := TMacroStep(FSteps[I]);
end;

function TMacro.Add(const CommandId: string; P: TMacroParams): TMacroStep;
begin
  Result := TMacroStep.Create(CommandId);
  if P <> nil then Result.Params.Assign(P);
  FSteps.Add(Result);
end;

function TMacro.Add(Step: TMacroStep): TMacroStep;
begin
  FSteps.Add(Step);
  Result := Step;
end;

procedure TMacro.Insert(Index: Integer; Step: TMacroStep);
begin
  FSteps.Insert(EnsureRange(Index, 0, FSteps.Count), Step);
end;

procedure TMacro.Delete(Index: Integer);
begin
  FSteps.Delete(Index);
end;

procedure TMacro.Move(FromIndex, ToIndex: Integer);
begin
  if (FromIndex = ToIndex) or (FromIndex < 0) or (ToIndex < 0) or
    (FromIndex >= Count) or (ToIndex >= Count) then Exit;
  FSteps.Move(FromIndex, ToIndex);
end;

function TMacro.Validate(Errors: TStrings): Boolean;
var
  I: Integer;
  Cmd: TMacroCommand;
  R: TMacroParams;
begin
  Result := True;
  for I := 0 to Count - 1 do
  begin
    if not Steps[I].Enabled then Continue;
    Cmd := FindMacroCommand(Steps[I].CommandId);
    if Cmd = nil then
    begin
      Result := False;
      if Errors <> nil then
        Errors.AddObject(Format('Step %d: unknown command "%s"', [I + 1, Steps[I].CommandId]),
          TObject(NativeInt(I)));
      Continue;
    end;
    try
      R := ResolveMacroParams(Cmd, Steps[I].Params);
      R.Free;
    except
      on E: Exception do
      begin
        Result := False;
        if Errors <> nil then
          Errors.AddObject(Format('Step %d: %s', [I + 1, E.Message]), TObject(NativeInt(I)));
      end;
    end;
  end;
end;

procedure TMacro.SaveToStrings(L: TStrings);
var
  I: Integer;
begin
  L.Clear;
  L.Add('; FMXPaint macro. One step per line: Step[flags]: command name=value ...');
  L.Add('; flags: dialog = show the dialog when played, off = skip the step');
  L.Add('FXMacro 1');
  L.Add('Name=' + StringReplace(Name, #10, ' ', [rfReplaceAll]));
  if Description <> '' then
    L.Add('Description=' + StringReplace(StringReplace(Description, #13, '', [rfReplaceAll]),
      #10, ' ', [rfReplaceAll]));
  for I := 0 to Count - 1 do L.Add(Steps[I].Encode);
end;

procedure TMacro.LoadFromStrings(L: TStrings);
var
  I, P, Q: Integer;
  Line, Head, Rest, Flags, Id, Lower: string;
  Seen: Boolean;
  St: TMacroStep;
  FL: TStringList;
  K: Integer;
begin
  Clear;
  Seen := False;
  for I := 0 to L.Count - 1 do
  begin
    Line := Trim(L[I]);
    {$IFDEF FPC}
    if (I = 0) and (Copy(Line, 1, 3) = #$EF#$BB#$BF) then System.Delete(Line, 1, 3);
    {$ENDIF}
    if (Line = '') or (Line[1] = ';') or (Line[1] = '#') then Continue;
    Lower := LowerCase(Line);
    if not Seen then
    begin
      if (Copy(Lower, 1, 7) <> 'fxmacro') then
        raise EMacroError.CreateFmt('Line %d: not an FMXPaint macro (expected "FXMacro 1")', [I + 1]);
      if StrToIntDef(Trim(Copy(Line, 8, MaxInt)), 0) <> 1 then
        raise EMacroError.CreateFmt('Line %d: unsupported macro version "%s"',
          [I + 1, Trim(Copy(Line, 8, MaxInt))]);
      Seen := True;
      Continue;
    end;
    if Copy(Lower, 1, 4) = 'step' then
    begin
      P := Pos(':', Line);
      if P = 0 then raise EMacroError.CreateFmt('Line %d: expected "Step: command ..."', [I + 1]);
      Head := Trim(Copy(Line, 5, P - 5));
      Rest := Trim(Copy(Line, P + 1, MaxInt));
      Flags := '';
      if Head <> '' then
      begin
        if (Head[1] <> '[') or (Head[Length(Head)] <> ']') then
          raise EMacroError.CreateFmt('Line %d: bad step flags "%s"', [I + 1, Head]);
        Flags := Copy(Head, 2, Length(Head) - 2);
      end;
      Q := 1;
      while (Q <= Length(Rest)) and (Rest[Q] > ' ') do Inc(Q);
      Id := LowerCase(Copy(Rest, 1, Q - 1));
      if not ValidId(Id) then
        raise EMacroError.CreateFmt('Line %d: bad command id "%s"', [I + 1, Id]);
      St := TMacroStep.Create(Id);
      try
        FL := TStringList.Create;
        try
          FL.StrictDelimiter := True;
          FL.Delimiter := ',';
          FL.DelimitedText := Flags;
          for K := 0 to FL.Count - 1 do
            if SameText(Trim(FL[K]), 'dialog') then St.ShowDialog := True
            else if SameText(Trim(FL[K]), 'off') then St.Enabled := False
            else if Trim(FL[K]) <> '' then
              raise EMacroError.CreateFmt('Line %d: unknown step flag "%s"', [I + 1, Trim(FL[K])]);
        finally
          FL.Free;
        end;
        try
          St.Params.Decode(Copy(Rest, Q, MaxInt));
        except
          on E: EMacroError do
            raise EMacroError.CreateFmt('Line %d: %s', [I + 1, E.Message]);
        end;
      except
        St.Free;
        raise;
      end;
      Add(St);
      Continue;
    end;
    P := Pos('=', Line);
    if P = 0 then raise EMacroError.CreateFmt('Line %d: cannot read "%s"', [I + 1, Copy(Line, 1, 40)]);
    Head := LowerCase(Trim(Copy(Line, 1, P - 1)));
    Rest := Trim(Copy(Line, P + 1, MaxInt));
    if Head = 'name' then Name := Rest
    else if Head = 'description' then Description := Rest;
    (* other header keys are ignored, so newer files still load *)
  end;
  if not Seen then raise EMacroError.Create('Not an FMXPaint macro (empty file)');
end;

procedure TMacro.SaveToFile(const FileName: string);
var
  L: TStringList;
begin
  L := TStringList.Create;
  try
    SaveToStrings(L);
    L.WriteBOM := False;
    L.SaveToFile(FileName, TEncoding.UTF8);
  finally
    L.Free;
  end;
end;

procedure TMacro.LoadFromFile(const FileName: string);
var
  L: TStringList;
begin
  L := TStringList.Create;
  try
    L.LoadFromFile(FileName, TEncoding.UTF8);
    LoadFromStrings(L);
    if Name = '' then Name := ChangeFileExt(ExtractFileName(FileName), '');
  finally
    L.Free;
  end;
end;

(* ====================================================================== *)
(* effects / tone conversions                                             *)
(* ====================================================================== *)

function EffectParamName(const Info: TFilterInfo; I: Integer): string;
begin
  Result := MacroSlug(Info.Params[I].Name);
end;

function EffectCommandId(FilterIndex: Integer): string;
begin
  Result := 'effect.' + MacroSlug(FilterInfo(FilterIndex).Name);
end;

procedure EffectToParams(FilterIndex: Integer; const Values: array of Single;
  const Color: TPixel; P: TMacroParams);
var
  Info: TFilterInfo;
  I: Integer;
  V: Single;
begin
  P.Clear;
  Info := FilterInfo(FilterIndex);
  for I := 0 to Info.ParamCount - 1 do
  begin
    if I <= High(Values) then V := Values[I] else V := Info.Params[I].DefValue;
    P.SetFloat(EffectParamName(Info, I), V);
  end;
  if Info.UsesColor then P.SetColor('color', Color);
end;

function ParamsToEffect(Cmd: TMacroCommand; P: TMacroParams; out FilterIndex: Integer;
  out Values: TFilterParamArray; out Color: TPixel): Boolean;
var
  Info: TFilterInfo;
  I: Integer;
begin
  Result := False;
  SetLength(Values, 0);
  Color := clBlackPx;
  FilterIndex := -1;
  if (Cmd = nil) or (Copy(Cmd.Id, 1, 7) <> 'effect.') or (Cmd.Data = '') then Exit;
  FilterIndex := FindFilter(Cmd.Data);
  if FilterIndex < 0 then Exit;
  Info := FilterInfo(FilterIndex);
  Values := FilterDefaults(FilterIndex);
  SetLength(Values, Info.ParamCount);
  for I := 0 to Info.ParamCount - 1 do
    Values[I] := P.Float(EffectParamName(Info, I), Info.Params[I].DefValue);
  if Info.UsesColor then Color := P.Color('color', clBlackPx);
  Result := True;
end;

function CurveToText(const Pts: TCurvePoints): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Pts) do
  begin
    if I > 0 then Result := Result + ' ';
    Result := Result + Format('%d,%d', [Pts[I].X, Pts[I].Y]);
  end;
end;

function TextToCurve(const S: string): TCurvePoints;
var
  L: TStringList;
  I, P, X, Y: Integer;
  T: string;
begin
  Result := nil;
  L := TStringList.Create;
  try
    L.Delimiter := ' ';
    L.StrictDelimiter := True;
    L.DelimitedText := Trim(S);
    for I := 0 to L.Count - 1 do
    begin
      T := Trim(L[I]);
      if T = '' then Continue;
      P := Pos(',', T);
      if (P = 0) or not TryMacroInt(Copy(T, 1, P - 1), X) or
        not TryMacroInt(Copy(T, P + 1, MaxInt), Y) or (X < 0) or (X > 255) or (Y < 0) or (Y > 255) then
        raise EMacroError.CreateFmt('Bad curve point "%s" (expected x,y with 0..255)', [T]);
      CurveAddPoint(Result, X, Y);
    end;
  finally
    L.Free;
  end;
end;

function LevelsToText(const L: TLevelsParams): string;
begin
  Result := Format('%d,%d,%s,%d,%d', [L.InBlack, L.InWhite, MacroFloatStr(L.Gamma),
    L.OutBlack, L.OutWhite]);
end;

function TextToLevels(const S: string): TLevelsParams;
var
  L: TStringList;
  G: Double;
  V: array[0..4] of Integer;
  I: Integer;
begin
  L := TStringList.Create;
  try
    L.Delimiter := ',';
    L.StrictDelimiter := True;
    L.DelimitedText := Trim(S);
    if L.Count <> 5 then
      raise EMacroError.CreateFmt('Bad levels "%s" (expected inblack,inwhite,gamma,outblack,outwhite)', [S]);
    for I := 0 to 4 do
      if I = 2 then
      begin
        if not TryMacroFloat(L[I], G) or (G < MinGamma - 1E-6) or (G > MaxGamma + 1E-6) then
          raise EMacroError.CreateFmt('Bad levels gamma "%s"', [L[I]]);
      end
      else if not TryMacroInt(L[I], V[I]) or (V[I] < 0) or (V[I] > 255) then
        raise EMacroError.CreateFmt('Bad levels value "%s"', [L[I]]);
    if V[0] >= V[1] then raise EMacroError.Create('Levels: input black must be below input white');
    Result.InBlack := V[0];
    Result.InWhite := V[1];
    Result.Gamma := G;
    Result.OutBlack := V[3];
    Result.OutWhite := V[4];
  finally
    L.Free;
  end;
end;

procedure CurveSetToParams(const S: TCurveSet; P: TMacroParams);
var
  C: TToneChannel;
begin
  P.Clear;
  for C := Low(TToneChannel) to High(TToneChannel) do
    if not CurveIsIdentity(S.Points[C]) then P.SetStr(ChannelKeys[C], CurveToText(S.Points[C]));
end;

procedure LevelsSetToParams(const S: TLevelsSet; P: TMacroParams);
var
  C: TToneChannel;
begin
  P.Clear;
  for C := Low(TToneChannel) to High(TToneChannel) do
    if not LevelsIsIdentity(S[C]) then P.SetStr(ChannelKeys[C], LevelsToText(S[C]));
end;

(* ====================================================================== *)
(* built-in commands                                                      *)
(* ====================================================================== *)

procedure NeedActive(Doc: TImgDocument; Editable: Boolean);
begin
  if Doc.Active = nil then raise EMacroError.Create('There is no active object');
  if Editable and Doc.Active.Locked then raise EMacroError.Create('The active object is locked');
end;

(* ---------- image ---------- *)

procedure ExecImageSize(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  W, H: Integer;
begin
  W := P.Int('width');
  H := P.Int('height');
  if P.Str('units') = 'percent' then
  begin
    W := Max(1, Round(Doc.Width * W / 100));
    H := Max(1, Round(Doc.Height * H / 100));
    if (W > MaxImageDim) or (H > MaxImageDim) then
      raise EMacroError.CreateFmt('Image size %d x %d is too large', [W, H]);
  end;
  if (W = Doc.Width) and (H = Doc.Height) then Exit;
  GuidesScale(Doc, W / Doc.Width, H / Doc.Height);
  Doc.ResizeImage(W, H);
end;

procedure ExecCanvasSize(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  W, H, A, OX, OY: Integer;
begin
  W := P.Int('width');
  H := P.Int('height');
  if P.Bool('relative') then
  begin
    W := Doc.Width + W;
    H := Doc.Height + H;
  end;
  if (W < 1) or (H < 1) or (W > MaxImageDim) or (H > MaxImageDim) then
    raise EMacroError.CreateFmt('Canvas size %d x %d is out of range', [W, H]);
  A := AnchorFromName(P.Str('anchor'));
  OX := ((W - Doc.Width) * (A mod 3)) div 2;
  OY := ((H - Doc.Height) * (A div 3)) div 2;
  if (W = Doc.Width) and (H = Doc.Height) then Exit;
  GuidesOffset(Doc, OX, OY);
  Doc.ResizeCanvas(W, H, OX, OY);
end;

procedure ExecRotate(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
begin
  case ((P.Int('angle') mod 360) + 360) mod 360 of
    0: ;
    90: begin GuidesRotate90(Doc, True, Doc.Width, Doc.Height); Doc.RotateImage90CW; end;
    180: begin GuidesRotate180(Doc, Doc.Width, Doc.Height); Doc.RotateImage180; end;
    270: begin GuidesRotate90(Doc, False, Doc.Width, Doc.Height); Doc.RotateImage90CCW; end;
  else
    raise EMacroError.CreateFmt('Rotate: angle %d is not a multiple of 90', [P.Int('angle')]);
  end;
end;

procedure ExecFlip(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
begin
  if P.Str('direction') = 'vertical' then
  begin
    GuidesFlip(Doc, False, Doc.Height);
    Doc.FlipImageVertical;
  end
  else
  begin
    GuidesFlip(Doc, True, Doc.Width);
    Doc.FlipImageHorizontal;
  end;
end;

procedure ExecCrop(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  R: TIntRect;
begin
  R := IntersectIntRect(P.Rect('rect'), IntRect(0, 0, Doc.Width, Doc.Height));
  if RectIsEmpty(R) then raise EMacroError.Create('Crop: the rectangle is outside the image');
  GuidesOffset(Doc, -R.Left, -R.Top);
  Doc.CropTo(R);
end;

procedure ExecCropToMask(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
begin
  if not Doc.HasSelection then raise EMacroError.Create('Crop to Mask needs a mask');
  if not RectIsEmpty(Doc.Mask.Bounds) then
    GuidesOffset(Doc, -Doc.Mask.Bounds.Left, -Doc.Mask.Bounds.Top);
  CropDocToMask(Doc);
end;

procedure ExecFlatten(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
begin
  if Doc.Count > 1 then Doc.Flatten;
end;

(* ---------- edit ---------- *)

(* hibit: Image > Bit Depth *)
procedure ExecBitDepth(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  D: Integer;
begin
  if P.Str('bits') = '8' then D := 8 else D := 16;
  if D <> Doc.BitDepth then
  try
    HiSetDocumentDepth(Doc, D);
  except
    on EOutOfMemory do
      raise EMacroError.Create('There is not enough memory to keep 16 bits per channel for this image; it stays at 8 bits.');
  end;
end;

procedure ExecFill(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  Obj: TImgObject;
  X, Y: Integer;
  Px: PPixel;
  M: Byte;
  HasSel: Boolean;
  C: TPixel;
begin
  NeedActive(Doc, True);
  Obj := Doc.Active;
  HasSel := Doc.HasSelection;
  C := P.Color('color');
  if HiDocIs16(Doc) then (* hibit: fill in 16 bits *)
  begin
    HiFillObject(Doc, Obj, C);
    Exit;
  end;
  for Y := 0 to Obj.Raster.Height - 1 do
  begin
    Px := Obj.Raster.PixelPtr(0, Y);
    for X := 0 to Obj.Raster.Width - 1 do
    begin
      if HasSel then M := Doc.Mask[X + Obj.Left, Y + Obj.Top] else M := 255;
      if M > 0 then BlendPixel(Px^, C, bmNormal, M);
      Inc(Px);
    end;
  end;
end;

procedure ExecClear(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  Obj: TImgObject;
  X, Y, DX, DY: Integer;
  Px: PPixel;
  M: Byte;
  HasSel, IsBg: Boolean;
  Bg: TPixel;
begin
  NeedActive(Doc, True);
  Obj := Doc.Active;
  HasSel := Doc.HasSelection;
  IsBg := Doc.ActiveIndex = 0;
  Bg := P.Color('background');
  if HiDocIs16(Doc) then (* hibit: clear in 16 bits *)
  begin
    HiClearObject(Doc, Obj, IsBg, Bg);
    Exit;
  end;
  for Y := 0 to Obj.Raster.Height - 1 do
  begin
    Px := Obj.Raster.PixelPtr(0, Y);
    DY := Y + Obj.Top;
    for X := 0 to Obj.Raster.Width - 1 do
    begin
      DX := X + Obj.Left;
      if HasSel then M := Doc.Mask[DX, DY] else M := 255;
      if M > 0 then
      begin
        if IsBg then BlendPixel(Px^, Bg, bmNormal, M)
        else Px^.A := (Px^.A * (255 - M)) div 255;
      end;
      Inc(Px);
    end;
  end;
end;

(* ---------- mask ---------- *)

procedure ExecMaskAll(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
begin
  Doc.SelectAll;
end;

procedure ExecMaskNone(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
begin
  Doc.SelectNone;
end;

procedure ExecMaskInvert(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
begin
  Doc.Mask.Invert;
end;

procedure ExecMaskModify(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  V: Integer;
begin
  if not Doc.HasSelection then raise EMacroError.Create(Cmd.Caption + ' needs a mask');
  V := P.Int('pixels');
  case Cmd.Tag of
    0: MaskFeather(Doc.Mask, V);
    1: MaskGrow(Doc.Mask, V);
    2: MaskShrink(Doc.Mask, V);
    3: MaskBorder(Doc.Mask, V);
    4: MaskSmooth(Doc.Mask, V);
  end;
end;

function MaskOpFromName(const S: string): TMaskOp;
begin
  if S = 'add' then Result := moAdd
  else if S = 'subtract' then Result := moSubtract
  else if S = 'intersect' then Result := moIntersect
  else Result := moReplace;
end;

procedure ExecMaskShape(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
begin
  if Cmd.Tag = 0 then
    MaskRect(Doc.Mask, P.Rect('rect'), MaskOpFromName(P.Str('mode')), P.Int('feather'))
  else
    MaskEllipse(Doc.Mask, P.Rect('rect'), MaskOpFromName(P.Str('mode')), P.Int('feather'));
end;

procedure ExecMaskFromAlpha(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
begin
  NeedActive(Doc, False);
  MaskFromAlpha(Doc.Mask, Doc.Active, MaskOpFromName(P.Str('mode')));
end;

procedure ExecObjFromMask(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
begin
  NeedActive(Doc, P.Bool('cut'));
  if CreateObjectFromMask(Doc, P.Bool('cut')) = nil then
    raise EMacroError.Create('Nothing to copy into a new object');
end;

(* ---------- objects ---------- *)

procedure ExecObjNew(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  N: string;
begin
  N := P.Str('name');
  if N = '' then N := Format('Object %d', [Doc.Count]);
  Doc.AddObject(N);
end;

(* the optional 'objects' parameter: indices (0 = bottom) or names *)
function MacroObjectList(Doc: TImgDocument; P: TMacroParams): TObjIndexArray;
begin
  try
    Result := ParseObjectList(Doc, P.Str('objects'));
  except
    on E: Exception do raise EMacroError.Create(E.Message);
  end;
end;

procedure ExecObjDuplicate(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
begin
  NeedActive(Doc, False);
  (* layers: several units (a multiple selection) *)
  if P.Str('objects') <> '' then
  begin
    DuplicateUnits(Doc, MacroObjectList(Doc, P));
    Exit;
  end;
  (* layers: a group is duplicated with its contents, a mask with its object *)
  if Doc.ActiveLayer.IsGroup or (Doc.ActiveLayer.LayerMask <> nil) or (Doc.ActiveLayer.Depth > 0) then
    DuplicateUnit(Doc, Doc.ActiveIndex)
  else
    Doc.DuplicateObject(Doc.ActiveIndex);
end;

procedure ExecObjDelete(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
begin
  if Doc.Count <= 1 then raise EMacroError.Create('The last object cannot be deleted');
  (* layers: several units (a multiple selection) *)
  if P.Str('objects') <> '' then
  begin
    if not DeleteUnits(Doc, MacroObjectList(Doc, P)) then
      raise EMacroError.Create('The last object cannot be deleted');
    Exit;
  end;
  (* layers: a group goes with its contents *)
  if Doc.ActiveLayer.IsGroup then
  begin
    if UnitStart(Doc, Doc.ActiveIndex) = 0 then
      if Doc.ActiveIndex = Doc.Count - 1 then
        raise EMacroError.Create('The last object cannot be deleted');
    DeleteGroup(Doc, Doc.ActiveIndex, True);
  end
  else
    Doc.DeleteObject(Doc.ActiveIndex);
end;

procedure ExecObjMergeDown(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
begin
  if Doc.ActiveIndex <= 0 then raise EMacroError.Create('Merge Down: there is no object below');
  Doc.MergeDown(Doc.ActiveIndex);
end;

procedure ExecObjSelect(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  W: string;
  I: Integer;
begin
  W := P.Str('which');
  I := Doc.ActiveIndex;
  if W = 'top' then I := Doc.Count - 1
  else if W = 'bottom' then I := 0
  else if W = 'up' then I := I + 1
  else if W = 'down' then I := I - 1
  else I := P.Int('index');
  if (I < 0) or (I >= Doc.Count) then
    raise EMacroError.CreateFmt('There is no object %d', [I]);
  Doc.ActiveIndex := I;
end;

procedure ExecObjArrange(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  I, T: Integer;
  W: string;
begin
  I := Doc.ActiveIndex;
  if I <= 0 then raise EMacroError.Create('The background object stays at the bottom');
  W := P.Str('to');
  (* layers: with groups, a unit moves among the units of its own group *)
  if Doc.HasLayerStructure or (GroupCount(Doc) > 0) then
  begin
    ArrangeUnit(Doc, I, W);
    Exit;
  end;
  if W = 'front' then T := Doc.Count - 1
  else if W = 'back' then T := 1
  else if W = 'forward' then T := I + 1
  else T := I - 1;
  T := EnsureRange(T, 1, Doc.Count - 1);
  if T <> I then Doc.MoveObject(I, T);
end;

function BlendFromName(const S: string; out B: TBlendMode): Boolean;
var
  M: TBlendMode;
begin
  Result := False;
  B := bmNormal;
  for M := Low(TBlendMode) to High(TBlendMode) do
    if SameText(MacroSlug(BlendModeName(M)), S) then
    begin
      B := M;
      Result := True;
    end;
end;

function BlendChoices: string;
var
  M: TBlendMode;
begin
  Result := '';
  for M := Low(TBlendMode) to High(TBlendMode) do
  begin
    if Result <> '' then Result := Result + '|';
    Result := Result + MacroSlug(BlendModeName(M));
  end;
end;

procedure ExecObjProps(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  Obj: TImgObject;
  B: TBlendMode;
begin
  NeedActive(Doc, False);
  Obj := Doc.ActiveLayer; (* layers: never the mask *)
  if P.Has('name') then Obj.Name := P.Str('name');
  if P.Has('opacity') then Obj.Opacity := P.Int('opacity');
  if P.Has('blend') then
  begin
    BlendFromName(P.Str('blend'), B);
    if (B = bmPassThrough) and not Obj.IsGroup then
      raise EMacroError.Create('Pass Through is for groups only');
    Obj.BlendMode := B;
  end;
  if P.Has('visible') then Obj.Visible := P.Bool('visible');
  if P.Has('locked') then Obj.Locked := P.Bool('locked');
end;

(* ---------- layers: groups, layer masks, clipping masks ---------- *)

(* object.merge: the listed units merged into one object *)
procedure ExecObjMergeList(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
begin
  (* fewer than two objects: nothing to merge, nothing happens *)
  MergeUnits(Doc, MacroObjectList(Doc, P));
end;

procedure ExecObjGroup(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  I: Integer;
begin
  NeedActive(Doc, False);
  I := Doc.ActiveIndex;
  case Cmd.Tag of
    0:
      if P.Str('objects') <> '' then
      begin
        (* several units (a multiple selection), by index or name *)
        if not GroupUnits(Doc, MacroObjectList(Doc, P), P.Str('name')) then
          raise EMacroError.Create('Group: nothing to group');
      end
      else if not GroupActive(Doc, P.Str('name')) then raise EMacroError.Create('Group: nothing to group');
    1:
      begin
        UngroupAt(Doc, I); (* nothing happens when the active object is not a group *)
      end;
    2: NewGroup(Doc, P.Str('name'));
    3:
      begin
        if not Doc.ActiveLayer.IsGroup then Exit;
        if P.Bool('contents') and (UnitStart(Doc, I) = 0) and (I = Doc.Count - 1) then
          raise EMacroError.Create('The last object cannot be deleted');
        DeleteGroup(Doc, I, P.Bool('contents'));
      end;
    4:
      begin
        if Doc.ActiveLayer.IsGroup then MergeGroup(Doc, I);
      end;
    5:
      (* nothing happens when there is no group to leave or enter *)
      if P.Str('to') = 'out' then MoveOutOfGroup(Doc, I)
      else if P.Str('objects') <> '' then
        MoveUnitsIntoGroup(Doc, MacroObjectList(Doc, P), AdjacentGroup(Doc, I))
      else MoveIntoGroup(Doc, I, AdjacentGroup(Doc, I));
  end;
end;

procedure ExecObjClip(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  I: Integer;
  V: Boolean;
  S: string;
begin
  NeedActive(Doc, False);
  I := Doc.ActiveIndex;
  S := P.Str('mode');
  if S = 'create' then V := True
  else if S = 'release' then V := False
  else V := not Doc.ActiveLayer.Clipped;
  if V and (I <= 0) then raise EMacroError.Create('There is no object below to clip to');
  SetClipped(Doc, I, V);
end;

procedure ExecObjLayerMask(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  I: Integer;
  S: string;
  Init: TMaskInit;
begin
  NeedActive(Doc, False);
  I := Doc.ActiveIndex;
  (* without a layer mask the mask commands do nothing *)
  if (Cmd.Tag <> 0) and (Doc.ActiveLayer.LayerMask = nil) then Exit;
  case Cmd.Tag of
    0:
      begin
        if Doc.ActiveLayer.LayerMask <> nil then raise EMacroError.Create('The active object already has a layer mask');
        S := P.Str('init');
        if S = 'hide' then Init := miHideAll
        else if S = 'selection' then Init := miFromSelection
        else if S = 'hide-selection' then Init := miHideSelection
        else Init := miRevealAll;
        if (Init in [miFromSelection, miHideSelection]) and not Doc.HasSelection then
          raise EMacroError.Create('There is no selection');
        AddLayerMask(Doc, I, Init);
      end;
    1: DeleteLayerMask(Doc, I);
    2:
      begin
        ApplyLayerMask(Doc, I); (* a group's mask cannot be applied: nothing happens *)
      end;
    3: SetMaskEnabled(Doc, I, P.Bool('on'));
    4: SetMaskLinked(Doc, I, P.Bool('on'));
    5: MaskToSelection(Doc, I);
  end;
end;

procedure RegisterLayerCommands;
var
  C: TMacroCommand;
begin
  C := RegisterMacroCommand('object.group', 'Group Objects', 'Object',
    [MPOptional(MPStr('name', 'Name', '')),
     MPOptional(MPStr('objects', 'Objects (indices or names, comma separated; empty = the active one)', ''))],
    ExecObjGroup);
  C.Tag := 0;
  C := RegisterMacroCommand('object.ungroup', 'Ungroup', 'Object', [], ExecObjGroup);
  C.Tag := 1;
  C := RegisterMacroCommand('object.new-group', 'New Group', 'Object',
    [MPOptional(MPStr('name', 'Name', ''))], ExecObjGroup);
  C.Tag := 2;
  C := RegisterMacroCommand('object.delete-group', 'Delete Group', 'Object',
    [MPBool('contents', 'With contents', True)], ExecObjGroup);
  C.Tag := 3;
  C := RegisterMacroCommand('object.merge-group', 'Merge Group', 'Object', [], ExecObjGroup);
  C.Tag := 4;
  C := RegisterMacroCommand('object.move-group', 'Move Into / Out of Group', 'Object',
    [MPStr('to', 'To', 'out', 'in|out'),
     MPOptional(MPStr('objects', 'Objects (indices or names; empty = the active one)', ''))], ExecObjGroup);
  C.Tag := 5;
  RegisterMacroCommand('object.merge', 'Merge Objects', 'Object',
    [MPStr('objects', 'Objects (indices or names, comma separated)', '')], ExecObjMergeList);
  RegisterMacroCommand('object.clipping-mask', 'Clipping Mask', 'Object',
    [MPStr('mode', 'Mode', 'create', 'create|release|toggle')], ExecObjClip);
  C := RegisterMacroCommand('object.mask-add', 'Add Layer Mask', 'Object',
    [MPStr('init', 'Start with', 'reveal', 'reveal|hide|selection|hide-selection')], ExecObjLayerMask);
  C.Tag := 0;
  C := RegisterMacroCommand('object.mask-delete', 'Delete Layer Mask', 'Object', [], ExecObjLayerMask);
  C.Tag := 1;
  C := RegisterMacroCommand('object.mask-apply', 'Apply Layer Mask', 'Object', [], ExecObjLayerMask);
  C.Tag := 2;
  C := RegisterMacroCommand('object.mask-enable', 'Enable Layer Mask', 'Object',
    [MPBool('on', 'Enabled', True)], ExecObjLayerMask);
  C.Tag := 3;
  C := RegisterMacroCommand('object.mask-link', 'Link Layer Mask', 'Object',
    [MPBool('on', 'Linked', True)], ExecObjLayerMask);
  C.Tag := 4;
  C := RegisterMacroCommand('object.mask-to-selection', 'Layer Mask to Selection', 'Object', [],
    ExecObjLayerMask);
  C.Tag := 5;
end;

(* ---------- end layers ---------- *)

procedure ExecObjTransform(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  Obj: TImgObject;
  T: TObjTransform;
  Q: TResampleQuality;
  S: string;
  W, H: Integer;
  A: Double;
begin
  NeedActive(Doc, True);
  Obj := Doc.Active;
  S := P.Str('quality');
  if S = 'nearest' then Q := rqNearest
  else if S = 'bilinear' then Q := rqBilinear
  else Q := rqBicubic;
  case Cmd.Tag of
    1: (* rotate quarter turn *)
      begin
        T := IdentityTransform(Obj.Left + Obj.Raster.Width / 2, Obj.Top + Obj.Raster.Height / 2);
        T.Angle := P.Int('angle');
        HiTransformObject(Doc, Obj, T, rqNearest); (* hibit: exact in 16 bits *)
      end;
    2: (* flip *)
      begin
        T := IdentityTransform(Obj.Left + Obj.Raster.Width / 2, Obj.Top + Obj.Raster.Height / 2);
        if P.Str('direction') = 'vertical' then T.ScaleY := -1 else T.ScaleX := -1;
        HiTransformObject(Doc, Obj, T, rqNearest); (* hibit: exact in 16 bits *)
      end;
  else
    begin
      W := P.Int('width');
      H := P.Int('height');
      A := P.Float('angle');
      if Abs(A) < 0.01 then
      begin
        if (W <> Obj.Raster.Width) or (H <> Obj.Raster.Height) then
        begin
          if HiDocIs16(Doc) then HiFxResizeObject(Doc, Obj, W, H, Q) (* hifx: 16-bit resample *)
          else ResizeObject(Obj, W, H, Q);
        end;
      end
      else
      begin
        T := IdentityTransform(Obj.Left + Obj.Raster.Width / 2, Obj.Top + Obj.Raster.Height / 2);
        T.ScaleX := W / Max(1, Obj.Raster.Width);
        T.ScaleY := H / Max(1, Obj.Raster.Height);
        T.Angle := A;
        HiTransformObject(Doc, Obj, T, Q); (* hibit / hifx: resampled at 16 bits *)
      end;
    end;
  end;
end;

procedure ExecObjAlignCenter(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  Obj: TImgObject;
begin
  NeedActive(Doc, True);
  Obj := Doc.Active;
  Obj.Left := (Doc.Width - Obj.Raster.Width) div 2;
  Obj.Top := (Doc.Height - Obj.Raster.Height) div 2;
end;

(* ---------- effects ---------- *)

procedure ExecEffect(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  Idx: Integer;
  V: TFilterParamArray;
  C: TPixel;
  Obj: TImgObject;
  I: Integer; (* adjmore *)
begin
  NeedActive(Doc, True);
  if not ParamsToEffect(Cmd, P, Idx, V, C) then
    raise EMacroError.CreateFmt('Effect "%s" is not available', [Cmd.Data]);
  Obj := Doc.Active;
  (* ---- adjmore: Shadows/Highlights with all its settings ---- *)
  if SameText(Cmd.Data, ShFilterName) and (Length(V) >= 3) then
  begin
    ShFilterOverride := ShFromFilterParams(V[0], V[1], V[2]);
    for I := 0 to High(ShExtraKeys) do
      if P.Has(ShExtraKeys[I]) then ShSetExtra(ShFilterOverride, I, P.Float(ShExtraKeys[I]));
    ShFilterOverrideOn := True;
  end;
  try
  (* ---- end adjmore ---- *)
  if not (HiDocIs16(Doc) and HiApplyFilter(Doc, Obj, Idx, V, C, Ctx.Progress)) then (* hibit: 16-bit effects *)
    ApplyFilter(Idx, Obj.Raster, Doc.Mask, Obj.Left, Obj.Top, V, C, Ctx.Progress);
  (* ---- adjmore ---- *)
  finally
    ShFilterOverrideOn := False;
  end;
  (* ---- end adjmore ---- *)
end;

(* ---------- tone and modes ---------- *)

procedure ApplyLutsToActive(Doc: TImgDocument; const L: TToneLuts);
var
  Obj: TImgObject;
  M: TMask;
begin
  NeedActive(Doc, True);
  Obj := Doc.Active;
  if Doc.HasSelection then M := Doc.Mask else M := nil;
  if not LutsAreIdentity(L) then ApplyToneLuts(Obj.Raster, M, Obj.Left, Obj.Top, L);
end;

procedure ExecCurves(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  S: TCurveSet;
  C: TToneChannel;
  L: TToneLuts;
  HL: THiLuts;
begin
  CurveSetReset(S);
  for C := Low(TToneChannel) to High(TToneChannel) do
    if P.Has(ChannelKeys[C]) then S.Points[C] := TextToCurve(P.Str(ChannelKeys[C]));
  if HiDocIs16(Doc) then (* hibit: full-precision tables *)
  begin
    NeedActive(Doc, True);
    HiCurveSetToLuts(S, HL);
    HiApplyLutsToObject(Doc, Doc.Active, HL);
    Exit;
  end;
  CurveSetToLuts(S, L);
  ApplyLutsToActive(Doc, L);
end;

procedure ExecLevels(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  S: TLevelsSet;
  C: TToneChannel;
  L: TToneLuts;
  HL: THiLuts;
begin
  LevelsSetReset(S);
  for C := Low(TToneChannel) to High(TToneChannel) do
    if P.Has(ChannelKeys[C]) then S[C] := TextToLevels(P.Str(ChannelKeys[C]));
  if HiDocIs16(Doc) then (* hibit: full-precision tables *)
  begin
    NeedActive(Doc, True);
    HiLevelsSetToLuts(S, HL);
    HiApplyLutsToObject(Doc, Doc.Active, HL);
    Exit;
  end;
  LevelsSetToLuts(S, L);
  ApplyLutsToActive(Doc, L);
end;

procedure ExecAutoTone(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  K: TAutoTone;
  S: string;
begin
  NeedActive(Doc, True);
  S := P.Str('kind');
  if S = 'levels' then K := atLevels
  else if S = 'contrast' then K := atContrast
  else K := atColor;
  if HiDocIs16(Doc) then HiAutoToneObject(Doc, K, P.Float('clip')) (* hibit *)
  else AutoToneObject(Doc, K, P.Float('clip'));
end;

procedure ExecMode(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  S: string;
  M: TBWMethod;
  D: TGifDither;
begin
  case Cmd.Tag of
    0: if HiDocIs16(Doc) then HiDocToGrayscale(Doc) else DocToGrayscale(Doc); (* hibit *)
    1: if HiDocIs16(Doc) then HiDocToSepia(Doc) else DocToSepia(Doc);
    2:
      begin
        S := P.Str('method');
        if S = 'threshold' then M := bwThreshold
        else if S = 'pattern' then M := bwOrdered
        else M := bwFloydSteinberg;
        DocToBlackWhite(Doc, P.Int('threshold'), M);
      end;
    3:
      begin
        S := P.Str('dither');
        if S = 'none' then D := gdNone
        else if S = 'pattern' then D := gdOrdered
        else D := gdFloydSteinberg;
        DocToIndexed(Doc, P.Int('colors'), D);
      end;
    4: if HiDocIs16(Doc) then HiDocToDuotone(Doc, P.Color('ink'), P.Color('paper'))
       else DocToDuotone(Doc, P.Color('ink'), P.Color('paper'));
  end;
  (* ---- greyadj: the document's colour mode: Grayscale makes it a
     greyscale document, RGB Color (5) / Sepia / Indexed / Duotone an RGB
     one; Black & White leaves it ---- *)
  if Cmd.Tag <> 2 then
    if Assigned(DocGreyModeHook) then DocGreyModeHook(Doc, Cmd.Tag = 0)
    else Doc.GreyMode := Cmd.Tag = 0;
  (* ---- end greyadj ---- *)
end;

(* ---------- file ---------- *)

function ExpandExportName(const Pattern, Base: string; N, W, H: Integer): string;
var
  I: Integer;
  C: Char;
begin
  Result := StringReplace(Pattern, '{name}', Base, [rfReplaceAll, rfIgnoreCase]);
  Result := StringReplace(Result, '{n}', IntToStr(N), [rfReplaceAll, rfIgnoreCase]);
  Result := StringReplace(Result, '{n:3}', Format('%.3d', [N]), [rfReplaceAll, rfIgnoreCase]);
  Result := StringReplace(Result, '{w}', IntToStr(W), [rfReplaceAll, rfIgnoreCase]);
  Result := StringReplace(Result, '{h}', IntToStr(H), [rfReplaceAll, rfIgnoreCase]);
  for I := 1 to Length(Result) do
  begin
    C := Result[I];
    if CharInSet(C, ['\', '/', ':', '*', '?', '"', '<', '>', '|']) or (C < ' ') then
      Result[I] := '_';
  end;
  if Result = '' then Result := 'untitled';
end;

procedure ExecExport(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  Dir, Src, Base, Ext, FN, Stem: string;
  K: Integer;
  R: TRaster;
begin
  Src := Ctx.SourceFile;
  if Src = '' then Src := Doc.FileName;
  Dir := P.Str('folder');
  if Dir = '' then Dir := Ctx.OutputDir;
  if Dir = '' then Dir := ExtractFilePath(Src);
  if Dir = '' then raise EMacroError.Create('Export: no folder given and the image has no file yet');
  Dir := IncludeTrailingPathDelimiter(Dir);
  if Src <> '' then Base := ChangeFileExt(ExtractFileName(Src), '') else Base := 'untitled';
  Ext := LowerCase(Trim(P.Str('format')));
  if (Ext <> '') and (Ext[1] <> '.') then Ext := '.' + Ext;
  if Ext = '.jpeg' then Ext := '.jpg';
  FN := Dir + ExpandExportName(P.Str('name'), Base, Ctx.FileIndex, Doc.Width, Doc.Height) + Ext;
  if FileExists(FN) and not P.Bool('overwrite') then
  begin
    Stem := ChangeFileExt(FN, '');
    K := 2;
    repeat
      FN := Stem + ' (' + IntToStr(K) + ')' + Ext;
      Inc(K);
    until not FileExists(FN);
  end;
  if not DirectoryExists(Dir) then
    if not ForceDirectories(Dir) then raise EMacroError.Create('Export: cannot create ' + Dir);
  if (Ext = '.fxp') or ((Ext <> '.jpg') and CanSaveExt(Ext)) then
    SaveImageFile(Doc, FN)
  else
  begin
    if not Assigned(Ctx.SaveRaster) then
      raise EMacroError.CreateFmt('Export: no encoder for %s files', [Ext]);
    R := TRaster.Create(Doc.Width, Doc.Height);
    try
      Doc.Composite(R);
      if not Ctx.SaveRaster(R, FN, P.Int('quality')) then
        raise EMacroError.CreateFmt('Export: could not write %s', [ExtractFileName(FN)]);
    finally
      R.Free;
    end;
  end;
  Ctx.Exported.Add(FN);
end;

(* ---------- registration ---------- *)

procedure RegisterEffects;
var
  I, J, N: Integer;
  Info: TFilterInfo;
  Defs: TMacroParamDefs;
  Cmd: TMacroCommand;
begin
  for I := 0 to FilterCount - 1 do
  begin
    Info := FilterInfo(I);
    N := Info.ParamCount;
    if Info.UsesColor then SetLength(Defs, N + 1) else SetLength(Defs, N);
    for J := 0 to N - 1 do
      Defs[J] := MPFloat(MacroSlug(Info.Params[J].Name), Info.Params[J].Name,
        Info.Params[J].DefValue, Info.Params[J].MinValue, Info.Params[J].MaxValue);
    if Info.UsesColor then Defs[N] := MPColor('color', 'Colour', clBlackPx);
    (* ---- adjmore: Shadows/Highlights takes Photoshop's other settings ---- *)
    if SameText(Info.Name, ShFilterName) then
    begin
      SetLength(Defs, N + Length(ShExtraKeys));
      for J := 0 to High(ShExtraKeys) do
        Defs[N + J] := MPOptional(MPFloat(ShExtraKeys[J], ShExtraCaptions[J], ShExtraDef[J],
          ShExtraMin[J], ShExtraMax[J]));
    end;
    (* ---- end adjmore ---- *)
    Cmd := RegisterMacroCommand(EffectCommandId(I), Info.Name, 'Effects/' + Info.Category,
      Defs, ExecEffect);
    Cmd.Data := Info.Name;
    Cmd.Tag := I;
  end;
end;

procedure RegisterBuiltins;
const
  ModTags: array[0..4] of string = ('feather', 'grow', 'shrink', 'border', 'smooth');
  ModCaps: array[0..4] of string = ('Feather Mask', 'Grow Mask', 'Shrink Mask', 'Border Mask', 'Smooth Mask');
  ModDefs: array[0..4] of Integer = (4, 4, 4, 4, 3);
var
  I: Integer;
  C: TMacroCommand;
begin
  (* image *)
  RegisterMacroCommand('image.size', 'Image Size', 'Image',
    [MPInt('width', 'Width', 800, 1, MaxImageDim), MPInt('height', 'Height', 600, 1, MaxImageDim),
     MPStr('units', 'Units', 'pixels', 'pixels|percent')], ExecImageSize);
  RegisterMacroCommand('image.canvas-size', 'Canvas Size', 'Image',
    [MPInt('width', 'Width', 800, -MaxImageDim, MaxImageDim),
     MPInt('height', 'Height', 600, -MaxImageDim, MaxImageDim),
     MPStr('anchor', 'Anchor', 'center', MacroAnchorChoices),
     MPBool('relative', 'Add to the current size', False)], ExecCanvasSize);
  RegisterMacroCommand('image.rotate', 'Rotate', 'Image',
    [MPInt('angle', 'Angle (clockwise)', 90, -270, 270)], ExecRotate);
  RegisterMacroCommand('image.flip', 'Flip', 'Image',
    [MPStr('direction', 'Direction', 'horizontal', 'horizontal|vertical')], ExecFlip);
  RegisterMacroCommand('image.crop', 'Crop', 'Image', [MPRect('rect', 'Rectangle')], ExecCrop);
  RegisterMacroCommand('image.crop-to-mask', 'Crop to Mask', 'Image', [], ExecCropToMask);
  RegisterMacroCommand('image.flatten', 'Flatten', 'Image', [], ExecFlatten);
  RegisterMacroCommand('image.bit-depth', 'Bits per Channel', 'Image',
    [MPStr('bits', 'Bits per channel', '16', '8|16')], ExecBitDepth);

  (* edit *)
  RegisterMacroCommand('edit.fill', 'Fill', 'Edit',
    [MPColor('color', 'Colour', clBlackPx)], ExecFill);
  RegisterMacroCommand('edit.clear', 'Clear', 'Edit',
    [MPColor('background', 'Background colour', clWhitePx)], ExecClear);

  (* mask *)
  RegisterMacroCommand('mask.all', 'Select All', 'Mask', [], ExecMaskAll);
  RegisterMacroCommand('mask.none', 'Select None', 'Mask', [], ExecMaskNone);
  RegisterMacroCommand('mask.invert', 'Invert Mask', 'Mask', [], ExecMaskInvert);
  for I := 0 to 4 do
  begin
    C := RegisterMacroCommand('mask.' + ModTags[I], ModCaps[I], 'Mask',
      [MPInt('pixels', 'Pixels', ModDefs[I], 1, 250)], ExecMaskModify);
    C.Tag := I;
  end;
  C := RegisterMacroCommand('mask.rect', 'Rectangle Mask', 'Mask',
    [MPRect('rect', 'Rectangle'), MPStr('mode', 'Mode', 'replace', 'replace|add|subtract|intersect'),
     MPInt('feather', 'Feather', 0, 0, 250)], ExecMaskShape);
  C.Tag := 0;
  C := RegisterMacroCommand('mask.ellipse', 'Ellipse Mask', 'Mask',
    [MPRect('rect', 'Rectangle'), MPStr('mode', 'Mode', 'replace', 'replace|add|subtract|intersect'),
     MPInt('feather', 'Feather', 0, 0, 250)], ExecMaskShape);
  C.Tag := 1;
  RegisterMacroCommand('mask.from-alpha', 'Mask from Object Alpha', 'Mask',
    [MPStr('mode', 'Mode', 'replace', 'replace|add|subtract|intersect')], ExecMaskFromAlpha);
  RegisterMacroCommand('mask.to-object', 'Create Object from Mask', 'Mask',
    [MPBool('cut', 'Cut', False)], ExecObjFromMask);

  (* objects *)
  RegisterMacroCommand('object.new', 'New Object', 'Object',
    [MPOptional(MPStr('name', 'Name', ''))], ExecObjNew);
  RegisterMacroCommand('object.duplicate', 'Duplicate Object', 'Object',
    [MPOptional(MPStr('objects', 'Objects (indices or names; empty = the active one)', ''))], ExecObjDuplicate);
  RegisterMacroCommand('object.delete', 'Delete Object', 'Object',
    [MPOptional(MPStr('objects', 'Objects (indices or names; empty = the active one)', ''))], ExecObjDelete);
  RegisterMacroCommand('object.merge-down', 'Merge Down', 'Object', [], ExecObjMergeDown);
  RegisterLayerCommands; (* layers *)
  RegisterMacroCommand('object.select', 'Select Object', 'Object',
    [MPStr('which', 'Which', 'top', 'top|bottom|up|down|index'),
     MPInt('index', 'Index (0 = background)', 0, 0, 100000)], ExecObjSelect);
  RegisterMacroCommand('object.arrange', 'Arrange Object', 'Object',
    [MPStr('to', 'To', 'forward', 'forward|backward|front|back')], ExecObjArrange);
  RegisterMacroCommand('object.properties', 'Object Properties', 'Object',
    [MPOptional(MPStr('name', 'Name', '')),
     MPOptional(MPInt('opacity', 'Opacity (0..255)', 255, 0, 255)),
     MPOptional(MPStr('blend', 'Blend mode', 'normal', BlendChoices)),
     MPOptional(MPBool('visible', 'Visible', True)),
     MPOptional(MPBool('locked', 'Locked', False))], ExecObjProps);
  RegisterMacroCommand('object.opacity', 'Object Opacity', 'Object',
    [MPInt('opacity', 'Opacity (0..255)', 255, 0, 255)], ExecObjProps);
  RegisterMacroCommand('object.blend', 'Object Blend Mode', 'Object',
    [MPStr('blend', 'Blend mode', 'normal', BlendChoices)], ExecObjProps);
  C := RegisterMacroCommand('object.transform', 'Transform Object', 'Object',
    [MPInt('width', 'Width', 100, 1, MaxImageDim), MPInt('height', 'Height', 100, 1, MaxImageDim),
     MPFloat('angle', 'Angle', 0, -360, 360),
     MPStr('quality', 'Quality', 'bicubic', 'nearest|bilinear|bicubic')], ExecObjTransform);
  C.Tag := 0;
  C := RegisterMacroCommand('object.rotate', 'Rotate Object', 'Object',
    [MPInt('angle', 'Angle', 90, -90, 90)], ExecObjTransform);
  C.Tag := 1;
  C := RegisterMacroCommand('object.flip', 'Flip Object', 'Object',
    [MPStr('direction', 'Direction', 'horizontal', 'horizontal|vertical')], ExecObjTransform);
  C.Tag := 2;
  RegisterMacroCommand('object.align-center', 'Align Center', 'Object', [], ExecObjAlignCenter);

  (* effects: one command per ImgFilters entry *)
  RegisterEffects;

  (* tone *)
  RegisterMacroCommand('tone.curves', 'Curves', 'Adjust',
    [MPOptional(MPStr('rgb', 'RGB', '')), MPOptional(MPStr('red', 'Red', '')),
     MPOptional(MPStr('green', 'Green', '')), MPOptional(MPStr('blue', 'Blue', '')),
     MPOptional(MPStr('alpha', 'Alpha', ''))], ExecCurves);
  RegisterMacroCommand('tone.levels', 'Levels', 'Adjust',
    [MPOptional(MPStr('rgb', 'RGB', '')), MPOptional(MPStr('red', 'Red', '')),
     MPOptional(MPStr('green', 'Green', '')), MPOptional(MPStr('blue', 'Blue', '')),
     MPOptional(MPStr('alpha', 'Alpha', ''))], ExecLevels);
  RegisterMacroCommand('tone.auto', 'Auto Enhance', 'Adjust',
    [MPStr('kind', 'Kind', 'color', 'levels|contrast|color'),
     MPFloat('clip', 'Clip %', DefaultAutoClip, 0, 10)], ExecAutoTone);

  (* image modes (all objects) *)
  C := RegisterMacroCommand('mode.grayscale', 'Grayscale', 'Mode', [], ExecMode);
  C.Tag := 0;
  C := RegisterMacroCommand('mode.rgb', 'RGB Color', 'Mode', [], ExecMode); (* greyadj *)
  C.Tag := 5;
  C := RegisterMacroCommand('mode.sepia', 'Sepia', 'Mode', [], ExecMode);
  C.Tag := 1;
  C := RegisterMacroCommand('mode.black-white', 'Black & White', 'Mode',
    [MPInt('threshold', 'Threshold', 128, 0, 255),
     MPStr('method', 'Method', 'diffusion', 'threshold|pattern|diffusion')], ExecMode);
  C.Tag := 2;
  C := RegisterMacroCommand('mode.indexed', 'Indexed Color', 'Mode',
    [MPInt('colors', 'Colours', 256, 2, 256),
     MPStr('dither', 'Dither', 'diffusion', 'none|pattern|diffusion')], ExecMode);
  C.Tag := 3;
  C := RegisterMacroCommand('mode.duotone', 'Duotone', 'Mode',
    [MPColor('ink', 'Ink', SepiaInk), MPColor('paper', 'Paper', SepiaPaper)], ExecMode);
  C.Tag := 4;

  (* file *)
  RegisterMacroCommand('file.export', 'Export', 'File',
    [MPStr('folder', 'Folder (empty = output / source folder)', ''),
     MPStr('name', 'Name ({name} {n} {n:3} {w} {h})', '{name}'),
     MPStr('format', 'Format (.png, .jpg, .fxp ...)', '.png'),
     MPInt('quality', 'Quality (JPEG)', 90, 1, 100),
     MPBool('overwrite', 'Overwrite', True)], ExecExport);
end;

initialization
  GFS := FormatSettings;
  GFS.DecimalSeparator := '.';
  GFS.ThousandSeparator := ',';
  GCommands := TObjectList.Create(True);
  GQueries := TObjectList.Create(True); (* adjmacro *)
  GRecorder := TMacroRecorder.Create;
  RegisterBuiltins;

finalization
  GRecorder.Free;
  GQueries.Free; (* adjmacro *)
  GCommands.Free;

end.
