unit ImgEngineData;

(*
  FMXPaint - Photoshop "EngineData" (the text engine's data inside a type
  layer's TySh block) and Photoshop descriptors.

  EngineData is a PostScript-like text structure:
    << /Key value /Key2 << ... >> /List [ 1 2.5 (string) /Name true ] >>
  Strings are bytes between ( and ), with \( \) \\ escaped; text strings
  are UTF-16 big-endian after a FE FF byte order mark. Numbers are written
  like 12, 1.0, .5 or -.59346.

  TEdNode is the parsed tree. Dicts keep their keys in file order, so a
  tree written back without changes gives the same structure (only the
  white space may differ: EdWrite uses Photoshop's layout of tabs and
  line breaks). Numbers keep their original spelling until they are set.

  Descriptors (the binary 'Objc' structures of Photoshop's action system)
  are only scanned here: PsdDescScan lists the items of one descriptor
  with the byte range of each value, so a caller can read a value or
  splice a new one in without rewriting the rest.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, Contnrs;

type
  TEdKind = (ekNull, ekDict, ekArray, ekNumber, ekBool, ekName, ekString);

  TEdNode = class
  private
    FKeys: TStringList;      (* dict keys, parallel to FItems *)
    FItems: TObjectList;     (* dict values / array elements (owned) *)
    function GetItem(I: Integer): TEdNode;
    function GetKey(I: Integer): string;
  public
    Kind: TEdKind;
    Num: Double;
    NumText: string;         (* original spelling; '' = format Num *)
    IsInt: Boolean;
    Bool: Boolean;
    Name: string;            (* ekName, without the slash *)
    Str: UnicodeString;      (* ekString, decoded *)
    StrRaw: Boolean;         (* ekString without a byte order mark: bytes as Latin-1 *)
    constructor Create(AKind: TEdKind);
    destructor Destroy; override;
    function Clone: TEdNode;
    function Count: Integer;
    property Items[I: Integer]: TEdNode read GetItem; default;
    property Keys[I: Integer]: string read GetKey;
    (* dicts *)
    function IndexOf(const Key: string): Integer;
    function Get(const Key: string): TEdNode;
    (* 'EngineDict/StyleRun/RunArray'; array elements by number: 'Children/0' *)
    function Path(const P: string): TEdNode;
    (* adds or replaces (the old value is freed); returns V *)
    function Put(const Key: string; V: TEdNode): TEdNode;
    procedure Remove(const Key: string);
    (* arrays *)
    function Add(V: TEdNode): TEdNode;
    procedure Clear;
    procedure Delete(I: Integer);
    (* typed reads with defaults *)
    function NumOf(const Key: string; Def: Double): Double;
    function IntOf(const Key: string; Def: Integer): Integer;
    function BoolOf(const Key: string; Def: Boolean): Boolean;
    function StrOf(const Key: string; const Def: UnicodeString): UnicodeString;
    (* typed writes (dicts) *)
    procedure SetNum(const Key: string; V: Double);
    procedure SetInt(const Key: string; V: Integer);
    procedure SetBool(const Key: string; V: Boolean);
    procedure SetStr(const Key: string; const V: UnicodeString);
    procedure SetNumArray(const Key: string; const V: array of Double);
  end;

function EdNum(V: Double): TEdNode;
function EdInt(V: Integer): TEdNode;
function EdBool(V: Boolean): TEdNode;
function EdStr(const V: UnicodeString): TEdNode;
function EdName(const V: string): TEdNode;
function EdDict: TEdNode;
function EdArray: TEdNode;

(* nil when the bytes are not EngineData *)
function EdParse(const B: TBytes; Ofs, Len: Integer): TEdNode;
(* Photoshop's layout: two line feeds, then the root dict *)
function EdWrite(Root: TEdNode): TBytes;
(* Photoshop's number spelling: 0, 12, 1.0, .5, -.59346 *)
function EdFormatNum(V: Double; IsInt: Boolean): string;

(* ---- descriptors ---- *)
type
  TPsdDescItem = record
    Key: string;          (* 4-char id or the long key *)
    TypeKey: string;      (* 'TEXT', 'tdta', 'enum', 'Objc', 'doub', 'UntF', 'long', 'bool', ... *)
    Ofs, Len: Integer;    (* the value's bytes (after the type key) *)
  end;
  TPsdDescItems = array of TPsdDescItem;

(* Scans the descriptor that starts at D[Ofs] (class name, class id, item
   count, items). Returns the offset just past it, or -1 when the bytes do
   not parse. *)
function PsdDescScan(const D: TBytes; Ofs, Lim: Integer; out Items: TPsdDescItems): Integer;
function PsdDescItemIndex(const Items: TPsdDescItems; const Key: string): Integer;
(* value readers for an item *)
function PsdDescText(const D: TBytes; const It: TPsdDescItem): UnicodeString;
function PsdDescEnum(const D: TBytes; const It: TPsdDescItem): string;
function PsdDescDoub(const D: TBytes; const It: TPsdDescItem): Double;
(* the bytes of a TEXT value (u32 count incl. the closing null, UTF-16BE) *)
function PsdDescTextBytes(const S: UnicodeString): TBytes;
(* the bytes of a tdta value (u32 length, data) *)
function PsdDescRawBytes(const B: TBytes): TBytes;

(* big-endian helpers *)
function EdBE32(const D: TBytes; P: Integer): Cardinal;
function EdBEDouble(const D: TBytes; P: Integer): Double;
procedure EdPutBEDouble(var D: TBytes; P: Integer; V: Double);

implementation

{ TEdNode }

constructor TEdNode.Create(AKind: TEdKind);
begin
  inherited Create;
  Kind := AKind;
  if AKind in [ekDict, ekArray] then
  begin
    FItems := TObjectList.Create(True);
    if AKind = ekDict then FKeys := TStringList.Create;
  end;
end;

destructor TEdNode.Destroy;
begin
  FItems.Free;
  FKeys.Free;
  inherited;
end;

function TEdNode.GetItem(I: Integer): TEdNode;
begin
  if (FItems = nil) or (I < 0) or (I >= FItems.Count) then Result := nil
  else Result := TEdNode(FItems[I]);
end;

function TEdNode.GetKey(I: Integer): string;
begin
  if (FKeys = nil) or (I < 0) or (I >= FKeys.Count) then Result := '' else Result := FKeys[I];
end;

function TEdNode.Count: Integer;
begin
  if FItems = nil then Result := 0 else Result := FItems.Count;
end;

function TEdNode.Clone: TEdNode;
var
  I: Integer;
begin
  Result := TEdNode.Create(Kind);
  Result.Num := Num;
  Result.NumText := NumText;
  Result.IsInt := IsInt;
  Result.Bool := Bool;
  Result.Name := Name;
  Result.Str := Str;
  Result.StrRaw := StrRaw;
  for I := 0 to Count - 1 do
  begin
    Result.FItems.Add(Items[I].Clone);
    if FKeys <> nil then Result.FKeys.Add(FKeys[I]);
  end;
end;

function TEdNode.IndexOf(const Key: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  if FKeys = nil then Exit;
  for I := 0 to FKeys.Count - 1 do
    if FKeys[I] = Key then
    begin
      Result := I;
      Exit;
    end;
end;

function TEdNode.Get(const Key: string): TEdNode;
var
  I: Integer;
begin
  Result := nil;
  if Self = nil then Exit;
  I := IndexOf(Key);
  if I >= 0 then Result := Items[I];
end;

function TEdNode.Path(const P: string): TEdNode;
var
  S, Part: string;
  K, N: Integer;
begin
  Result := Self;
  S := P;
  while (S <> '') and (Result <> nil) do
  begin
    K := Pos('/', S);
    if K > 0 then
    begin
      Part := Copy(S, 1, K - 1);
      System.Delete(S, 1, K);
    end
    else
    begin
      Part := S;
      S := '';
    end;
    if Part = '' then Continue;
    if Result.Kind = ekArray then
    begin
      N := StrToIntDef(Part, -1);
      Result := Result.Items[N];
    end
    else if Result.Kind = ekDict then
      Result := Result.Get(Part)
    else
      Result := nil;
  end;
end;

function TEdNode.Put(const Key: string; V: TEdNode): TEdNode;
var
  I: Integer;
begin
  Result := V;
  if FKeys = nil then
  begin
    V.Free;
    Result := nil;
    Exit;
  end;
  I := IndexOf(Key);
  if I >= 0 then FItems[I] := V (* frees the old value *)
  else
  begin
    FKeys.Add(Key);
    FItems.Add(V);
  end;
end;

procedure TEdNode.Remove(const Key: string);
var
  I: Integer;
begin
  I := IndexOf(Key);
  if I < 0 then Exit;
  FItems.Delete(I);
  FKeys.Delete(I);
end;

function TEdNode.Add(V: TEdNode): TEdNode;
begin
  Result := V;
  if FItems = nil then
  begin
    V.Free;
    Result := nil;
  end
  else FItems.Add(V);
end;

procedure TEdNode.Clear;
begin
  if FItems <> nil then FItems.Clear;
  if FKeys <> nil then FKeys.Clear;
end;

procedure TEdNode.Delete(I: Integer);
begin
  if (FItems = nil) or (I < 0) or (I >= FItems.Count) then Exit;
  FItems.Delete(I);
  if FKeys <> nil then FKeys.Delete(I);
end;

function TEdNode.NumOf(const Key: string; Def: Double): Double;
var
  N: TEdNode;
begin
  N := Get(Key);
  if (N <> nil) and (N.Kind = ekNumber) then Result := N.Num
  else if (N <> nil) and (N.Kind = ekBool) then Result := Ord(N.Bool)
  else Result := Def;
end;

function TEdNode.IntOf(const Key: string; Def: Integer): Integer;
var
  N: TEdNode;
begin
  N := Get(Key);
  if (N <> nil) and (N.Kind = ekNumber) and (Abs(N.Num) < 2e9) then Result := Round(N.Num)
  else Result := Def;
end;

function TEdNode.BoolOf(const Key: string; Def: Boolean): Boolean;
var
  N: TEdNode;
begin
  N := Get(Key);
  if (N <> nil) and (N.Kind = ekBool) then Result := N.Bool
  else if (N <> nil) and (N.Kind = ekNumber) then Result := N.Num <> 0
  else Result := Def;
end;

function TEdNode.StrOf(const Key: string; const Def: UnicodeString): UnicodeString;
var
  N: TEdNode;
begin
  N := Get(Key);
  if (N <> nil) and (N.Kind = ekString) then Result := N.Str else Result := Def;
end;

procedure TEdNode.SetNum(const Key: string; V: Double);
var
  N: TEdNode;
begin
  N := Get(Key);
  if (N <> nil) and (N.Kind = ekNumber) and not N.IsInt and (N.Num = V) then Exit;
  Put(Key, EdNum(V));
end;

procedure TEdNode.SetInt(const Key: string; V: Integer);
var
  N: TEdNode;
begin
  N := Get(Key);
  if (N <> nil) and (N.Kind = ekNumber) and N.IsInt and (N.Num = V) then Exit;
  Put(Key, EdInt(V));
end;

procedure TEdNode.SetBool(const Key: string; V: Boolean);
begin
  Put(Key, EdBool(V));
end;

procedure TEdNode.SetStr(const Key: string; const V: UnicodeString);
begin
  Put(Key, EdStr(V));
end;

procedure TEdNode.SetNumArray(const Key: string; const V: array of Double);
var
  A: TEdNode;
  I: Integer;
begin
  A := EdArray;
  for I := 0 to High(V) do A.Add(EdNum(V[I]));
  Put(Key, A);
end;

function EdNum(V: Double): TEdNode;
begin
  Result := TEdNode.Create(ekNumber);
  Result.Num := V;
end;

function EdInt(V: Integer): TEdNode;
begin
  Result := TEdNode.Create(ekNumber);
  Result.Num := V;
  Result.IsInt := True;
end;

function EdBool(V: Boolean): TEdNode;
begin
  Result := TEdNode.Create(ekBool);
  Result.Bool := V;
end;

function EdStr(const V: UnicodeString): TEdNode;
begin
  Result := TEdNode.Create(ekString);
  Result.Str := V;
end;

function EdName(const V: string): TEdNode;
begin
  Result := TEdNode.Create(ekName);
  Result.Name := V;
end;

function EdDict: TEdNode;
begin
  Result := TEdNode.Create(ekDict);
end;

function EdArray: TEdNode;
begin
  Result := TEdNode.Create(ekArray);
end;

(* ---------------- parser ---------------- *)

type
  TEdReader = record
    D: TBytes;
    P, E: Integer;
    Ok: Boolean;
  end;

function IsWS(B: Byte): Boolean; inline;
begin
  Result := (B = 32) or (B = 9) or (B = 10) or (B = 13) or (B = 0) or (B = 12);
end;

function IsDelim(B: Byte): Boolean; inline;
begin
  Result := IsWS(B) or (B = Ord('/')) or (B = Ord('[')) or (B = Ord(']')) or
    (B = Ord('<')) or (B = Ord('>')) or (B = Ord('(')) or (B = Ord(')'));
end;

procedure SkipWS(var R: TEdReader);
begin
  while (R.P < R.E) and IsWS(R.D[R.P]) do Inc(R.P);
end;

function ParseNumber(const T: string; out V: Double; out IsInt: Boolean): Boolean;
var
  I, Code: Integer;
  S: string;
  Ch: Char;
  HasDigit: Boolean;
begin
  Result := False;
  IsInt := True;
  HasDigit := False;
  if T = '' then Exit;
  for I := 1 to Length(T) do
  begin
    Ch := T[I];
    if (Ch >= '0') and (Ch <= '9') then HasDigit := True
    else if Ch = '.' then IsInt := False
    else if ((Ch = '-') or (Ch = '+')) and (I = 1) then
    else if (Ch = 'e') or (Ch = 'E') then IsInt := False
    else Exit;
  end;
  if not HasDigit then Exit;
  S := T;
  if (S[1] = '.') then S := '0' + S
  else if (Length(S) > 1) and ((S[1] = '-') or (S[1] = '+')) and (S[2] = '.') then
    S := S[1] + '0' + Copy(S, 2, MaxInt);
  Val(S, V, Code);
  Result := Code = 0;
end;

function ParseValue(var R: TEdReader; Depth: Integer): TEdNode; forward;

function ParseStringTok(var R: TEdReader): TEdNode;
var
  Buf: TBytes;
  N, I, Nest: Integer;
  B: Byte;
  U: UnicodeString;
begin
  (* R.D[R.P] = '(' *)
  Inc(R.P);
  SetLength(Buf, 0);
  N := 0;
  Nest := 0;
  while R.P < R.E do
  begin
    B := R.D[R.P];
    Inc(R.P);
    if B = Ord('\') then
    begin
      if R.P >= R.E then Break;
      B := R.D[R.P];
      Inc(R.P);
      case B of
        Ord('n'): B := 10;
        Ord('r'): B := 13;
        Ord('t'): B := 9;
        Ord('b'): B := 8;
        Ord('f'): B := 12;
      end;
    end
    else if B = Ord('(') then Inc(Nest)
    else if B = Ord(')') then
    begin
      if Nest = 0 then
      begin
        N := -N - 1; (* mark: closed *)
        Break;
      end;
      Dec(Nest);
    end;
    if N >= Length(Buf) then SetLength(Buf, N * 2 + 64);
    Buf[N] := B;
    Inc(N);
  end;
  if N >= 0 then
  begin
    R.Ok := False; (* unterminated *)
    Result := nil;
    Exit;
  end;
  N := -N - 1;
  Result := TEdNode.Create(ekString);
  if (N >= 2) and (Buf[0] = $FE) and (Buf[1] = $FF) then
  begin
    SetLength(U, (N - 2) div 2);
    for I := 0 to Length(U) - 1 do
      U[I + 1] := WideChar((Buf[2 + I * 2] shl 8) or Buf[3 + I * 2]);
    Result.Str := U;
  end
  else
  begin
    SetLength(U, N);
    for I := 0 to N - 1 do U[I + 1] := WideChar(Buf[I]);
    Result.Str := U;
    Result.StrRaw := True;
  end;
end;

function ReadToken(var R: TEdReader): string;
var
  S: Integer;
  I: Integer;
begin
  S := R.P;
  while (R.P < R.E) and not IsDelim(R.D[R.P]) do Inc(R.P);
  SetLength(Result, R.P - S);
  for I := 0 to R.P - S - 1 do Result[I + 1] := Char(R.D[S + I]);
end;

function ParseDict(var R: TEdReader; Depth: Integer): TEdNode;
var
  Key: string;
  V: TEdNode;
begin
  (* after '<<' *)
  Result := EdDict;
  while R.Ok do
  begin
    SkipWS(R);
    if R.P >= R.E then
    begin
      R.Ok := False;
      Break;
    end;
    if (R.D[R.P] = Ord('>')) and (R.P + 1 < R.E) and (R.D[R.P + 1] = Ord('>')) then
    begin
      Inc(R.P, 2);
      Exit;
    end;
    if R.D[R.P] <> Ord('/') then
    begin
      R.Ok := False;
      Break;
    end;
    Inc(R.P);
    Key := ReadToken(R);
    V := ParseValue(R, Depth + 1);
    if V = nil then
    begin
      R.Ok := False;
      Break;
    end;
    Result.FKeys.Add(Key);
    Result.FItems.Add(V);
  end;
  FreeAndNil(Result);
end;

function ParseArray(var R: TEdReader; Depth: Integer): TEdNode;
var
  V: TEdNode;
begin
  Result := EdArray;
  while R.Ok do
  begin
    SkipWS(R);
    if R.P >= R.E then
    begin
      R.Ok := False;
      Break;
    end;
    if R.D[R.P] = Ord(']') then
    begin
      Inc(R.P);
      Exit;
    end;
    V := ParseValue(R, Depth + 1);
    if V = nil then
    begin
      R.Ok := False;
      Break;
    end;
    Result.FItems.Add(V);
  end;
  FreeAndNil(Result);
end;

function ParseValue(var R: TEdReader; Depth: Integer): TEdNode;
var
  T: string;
  V: Double;
  IsI: Boolean;
  B: Byte;
begin
  Result := nil;
  if Depth > 200 then
  begin
    R.Ok := False;
    Exit;
  end;
  SkipWS(R);
  if R.P >= R.E then
  begin
    R.Ok := False;
    Exit;
  end;
  B := R.D[R.P];
  if (B = Ord('<')) and (R.P + 1 < R.E) and (R.D[R.P + 1] = Ord('<')) then
  begin
    Inc(R.P, 2);
    Result := ParseDict(R, Depth);
  end
  else if B = Ord('[') then
  begin
    Inc(R.P);
    Result := ParseArray(R, Depth);
  end
  else if B = Ord('(') then
    Result := ParseStringTok(R)
  else if B = Ord('/') then
  begin
    Inc(R.P);
    Result := EdName(ReadToken(R));
  end
  else
  begin
    T := ReadToken(R);
    if T = '' then
    begin
      R.Ok := False;
      Exit;
    end;
    if T = 'true' then Result := EdBool(True)
    else if T = 'false' then Result := EdBool(False)
    else if ParseNumber(T, V, IsI) then
    begin
      Result := TEdNode.Create(ekNumber);
      Result.Num := V;
      Result.IsInt := IsI;
      Result.NumText := T;
    end
    else
    begin
      Result := TEdNode.Create(ekNull);
      Result.Name := T;
    end;
  end;
end;

function EdParse(const B: TBytes; Ofs, Len: Integer): TEdNode;
var
  R: TEdReader;
begin
  Result := nil;
  if (Ofs < 0) or (Len <= 0) or (Ofs + Len > Length(B)) then Exit;
  R.D := B;
  R.P := Ofs;
  R.E := Ofs + Len;
  R.Ok := True;
  SkipWS(R);
  if not ((R.P + 1 < R.E) and (R.D[R.P] = Ord('<')) and (R.D[R.P + 1] = Ord('<'))) then Exit;
  Result := ParseValue(R, 0);
  if not R.Ok then FreeAndNil(Result);
end;

(* ---------------- writer ---------------- *)

type
  TEdOut = record
    D: TBytes;
    N: Integer;
  end;

procedure OutByte(var O: TEdOut; B: Byte);
begin
  if O.N >= Length(O.D) then SetLength(O.D, O.N * 2 + 4096);
  O.D[O.N] := B;
  Inc(O.N);
end;

procedure OutStr(var O: TEdOut; const S: string);
var
  I: Integer;
begin
  for I := 1 to Length(S) do OutByte(O, Byte(Ord(S[I]) and $FF));
end;

procedure OutTabs(var O: TEdOut; N: Integer);
var
  I: Integer;
begin
  for I := 1 to N do OutByte(O, 9);
end;

function EdFormatNum(V: Double; IsInt: Boolean): string;
var
  S: string;
  Neg: Boolean;
  I: Integer;
begin
  if IsInt then
  begin
    Result := IntToStr(Round(V));
    Exit;
  end;
  Neg := V < 0;
  V := Abs(V);
  S := FloatToStrF(V, ffFixed, 18, 5);
  for I := 1 to Length(S) do
    if S[I] = ',' then S[I] := '.';
  if Pos('.', S) > 0 then
  begin
    while (Length(S) > 0) and (S[Length(S)] = '0') do System.Delete(S, Length(S), 1);
    if (Length(S) > 0) and (S[Length(S)] = '.') then S := S + '0';
  end
  else S := S + '.0';
  if (Length(S) > 2) and (S[1] = '0') and (S[2] = '.') and (S <> '0.0') then System.Delete(S, 1, 1);
  if Neg and (S <> '0.0') then S := '-' + S;
  Result := S;
end;

procedure OutString(var O: TEdOut; N: TEdNode);
var
  I: Integer;
  C: Integer;

  procedure Esc(B: Byte);
  begin
    if (B = Ord('(')) or (B = Ord(')')) or (B = Ord('\')) then OutByte(O, Ord('\'));
    OutByte(O, B);
  end;

begin
  OutByte(O, Ord('('));
  if N.StrRaw then
  begin
    for I := 1 to Length(N.Str) do Esc(Byte(Ord(N.Str[I]) and $FF));
  end
  else
  begin
    OutByte(O, $FE);
    OutByte(O, $FF);
    for I := 1 to Length(N.Str) do
    begin
      C := Ord(N.Str[I]);
      Esc(Byte(C shr 8));
      Esc(Byte(C and $FF));
    end;
  end;
  OutByte(O, Ord(')'));
end;

function IsScalar(N: TEdNode): Boolean;
begin
  Result := not (N.Kind in [ekDict, ekArray]);
end;

function ArrayIsInline(N: TEdNode): Boolean;
var
  I: Integer;
begin
  Result := True;
  for I := 0 to N.Count - 1 do
    if not IsScalar(N[I]) then
    begin
      Result := False;
      Exit;
    end;
end;

procedure OutScalar(var O: TEdOut; N: TEdNode);
begin
  case N.Kind of
    ekNumber:
      if N.NumText <> '' then OutStr(O, N.NumText)
      else OutStr(O, EdFormatNum(N.Num, N.IsInt));
    ekBool: if N.Bool then OutStr(O, 'true') else OutStr(O, 'false');
    ekName: OutStr(O, '/' + N.Name);
    ekString: OutString(O, N);
  else
    OutStr(O, N.Name);
  end;
end;

procedure OutValue(var O: TEdOut; N: TEdNode; Indent: Integer; AfterKey: Boolean); forward;

procedure OutDict(var O: TEdOut; N: TEdNode; Indent: Integer);
var
  I: Integer;
  V: TEdNode;
begin
  OutTabs(O, Indent);
  OutStr(O, '<<');
  OutByte(O, 10);
  for I := 0 to N.Count - 1 do
  begin
    V := N[I];
    OutTabs(O, Indent + 1);
    OutStr(O, '/' + N.Keys[I]);
    if V.Kind = ekDict then
    begin
      OutByte(O, 10);
      OutDict(O, V, Indent + 1);
    end
    else
    begin
      OutByte(O, 32);
      OutValue(O, V, Indent + 1, True);
    end;
    OutByte(O, 10);
  end;
  OutTabs(O, Indent);
  OutStr(O, '>>');
end;

procedure OutValue(var O: TEdOut; N: TEdNode; Indent: Integer; AfterKey: Boolean);
var
  I: Integer;
begin
  if N.Kind = ekDict then
    OutDict(O, N, Indent)
  else if N.Kind = ekArray then
  begin
    if ArrayIsInline(N) then
    begin
      OutStr(O, '[');
      for I := 0 to N.Count - 1 do
      begin
        OutByte(O, 32);
        OutScalar(O, N[I]);
      end;
      OutStr(O, ' ]');
    end
    else
    begin
      OutStr(O, '[');
      OutByte(O, 10);
      for I := 0 to N.Count - 1 do
      begin
        if N[I].Kind = ekDict then OutDict(O, N[I], Indent)
        else
        begin
          OutTabs(O, Indent);
          OutValue(O, N[I], Indent, False);
        end;
        OutByte(O, 10);
      end;
      OutTabs(O, Indent);
      OutStr(O, ']');
    end;
  end
  else
    OutScalar(O, N);
end;

function EdWrite(Root: TEdNode): TBytes;
var
  O: TEdOut;
begin
  O.N := 0;
  SetLength(O.D, 8192);
  OutByte(O, 10);
  OutByte(O, 10);
  if Root <> nil then OutDict(O, Root, 0);
  OutByte(O, 10);
  SetLength(O.D, O.N);
  Result := O.D;
end;

(* ---------------- descriptors ---------------- *)

function EdBE32(const D: TBytes; P: Integer): Cardinal;
begin
  if (P < 0) or (P + 4 > Length(D)) then
  begin
    Result := 0;
    Exit;
  end;
  Result := (Cardinal(D[P]) shl 24) or (Cardinal(D[P + 1]) shl 16) or (Cardinal(D[P + 2]) shl 8) or D[P + 3];
end;

function EdBEDouble(const D: TBytes; P: Integer): Double;
var
  B: array[0..7] of Byte;
  I: Integer;
begin
  Result := 0;
  if (P < 0) or (P + 8 > Length(D)) then Exit;
  for I := 0 to 7 do B[I] := D[P + 7 - I];
  Move(B[0], Result, 8);
end;

procedure EdPutBEDouble(var D: TBytes; P: Integer; V: Double);
var
  B: array[0..7] of Byte;
  I: Integer;
begin
  if (P < 0) or (P + 8 > Length(D)) then Exit;
  Move(V, B[0], 8);
  for I := 0 to 7 do D[P + I] := B[7 - I];
end;

type
  TDescRd = record
    D: TBytes;
    P, Lim: Integer;
    Ok: Boolean;
  end;

function DU32(var R: TDescRd): Cardinal;
begin
  if R.P + 4 > R.Lim then
  begin
    R.Ok := False;
    Result := 0;
    Exit;
  end;
  Result := EdBE32(R.D, R.P);
  Inc(R.P, 4);
end;

procedure DSkip(var R: TDescRd; N: Int64);
begin
  if (N < 0) or (R.P + N > R.Lim) then
  begin
    R.Ok := False;
    R.P := R.Lim;
    Exit;
  end;
  Inc(R.P, Integer(N));
end;

function DKey4(var R: TDescRd): string;
var
  I: Integer;
begin
  Result := '';
  if R.P + 4 > R.Lim then
  begin
    R.Ok := False;
    Exit;
  end;
  SetLength(Result, 4);
  for I := 0 to 3 do Result[I + 1] := Char(R.D[R.P + I]);
  Inc(R.P, 4);
end;

(* a class / key id: u32 length, then that many bytes, or 0 then 4 bytes *)
function DId(var R: TDescRd): string;
var
  N: Cardinal;
  I: Integer;
begin
  N := DU32(R);
  if not R.Ok then
  begin
    Result := '';
    Exit;
  end;
  if N = 0 then N := 4;
  if (N > 100000) or (R.P + Integer(N) > R.Lim) then
  begin
    R.Ok := False;
    Result := '';
    Exit;
  end;
  SetLength(Result, N);
  for I := 0 to Integer(N) - 1 do Result[I + 1] := Char(R.D[R.P + I]);
  Inc(R.P, N);
end;

procedure DUnicode(var R: TDescRd);
var
  N: Cardinal;
begin
  N := DU32(R);
  if R.Ok then DSkip(R, Int64(N) * 2);
end;

procedure DSkipValue(var R: TDescRd; const T: string; Depth: Integer); forward;

procedure DSkipDescriptor(var R: TDescRd; Depth: Integer);
var
  N, I: Cardinal;
  T: string;
begin
  DUnicode(R);
  DId(R);
  N := DU32(R);
  if not R.Ok or (N > 100000) then
  begin
    R.Ok := False;
    Exit;
  end;
  for I := 1 to N do
  begin
    DId(R);
    T := DKey4(R);
    if not R.Ok then Exit;
    DSkipValue(R, T, Depth + 1);
    if not R.Ok then Exit;
  end;
end;

procedure DSkipValue(var R: TDescRd; const T: string; Depth: Integer);
var
  N, I: Cardinal;
  T2, Form: string;
begin
  if Depth > 64 then
  begin
    R.Ok := False;
    Exit;
  end;
  if (T = 'Objc') or (T = 'GlbO') then DSkipDescriptor(R, Depth)
  else if T = 'VlLs' then
  begin
    N := DU32(R);
    if not R.Ok or (N > 10000000) then
    begin
      R.Ok := False;
      Exit;
    end;
    for I := 1 to N do
    begin
      T2 := DKey4(R);
      if not R.Ok then Exit;
      DSkipValue(R, T2, Depth + 1);
      if not R.Ok then Exit;
    end;
  end
  else if T = 'doub' then DSkip(R, 8)
  else if T = 'UntF' then DSkip(R, 12)
  else if T = 'UnFl' then
  begin
    DSkip(R, 4);
    N := DU32(R);
    DSkip(R, Int64(N) * 8);
  end
  else if T = 'TEXT' then DUnicode(R)
  else if T = 'enum' then
  begin
    DId(R);
    DId(R);
  end
  else if T = 'long' then DSkip(R, 4)
  else if T = 'comp' then DSkip(R, 8)
  else if T = 'bool' then DSkip(R, 1)
  else if (T = 'type') or (T = 'GlbC') then
  begin
    DUnicode(R);
    DId(R);
  end
  else if (T = 'alis') or (T = 'tdta') or (T = 'Pth ') then
  begin
    N := DU32(R);
    DSkip(R, N);
  end
  else if T = 'ObAr' then
    R.Ok := False (* not used in type layers *)
  else if T = 'obj ' then
  begin
    N := DU32(R);
    for I := 1 to N do
    begin
      Form := DKey4(R);
      if not R.Ok then Exit;
      if Form = 'prop' then
      begin
        DUnicode(R);
        DId(R);
        DId(R);
      end
      else if Form = 'Clss' then
      begin
        DUnicode(R);
        DId(R);
      end
      else if Form = 'Enmr' then
      begin
        DUnicode(R);
        DId(R);
        DId(R);
        DId(R);
      end
      else if Form = 'rele' then
      begin
        DUnicode(R);
        DId(R);
        DSkip(R, 4);
      end
      else if Form = 'Idnt' then DSkip(R, 4)
      else if Form = 'indx' then DSkip(R, 4)
      else if Form = 'name' then
      begin
        DUnicode(R);
        DId(R);
        DUnicode(R);
      end
      else
      begin
        R.Ok := False;
        Exit;
      end;
    end;
  end
  else
    R.Ok := False;
end;

function PsdDescScan(const D: TBytes; Ofs, Lim: Integer; out Items: TPsdDescItems): Integer;
var
  R: TDescRd;
  N, I: Cardinal;
  K, T: string;
  Start: Integer;
begin
  SetLength(Items, 0);
  Result := -1;
  if Lim > Length(D) then Lim := Length(D);
  R.D := D;
  R.P := Ofs;
  R.Lim := Lim;
  R.Ok := True;
  DUnicode(R);
  DId(R);
  N := DU32(R);
  if not R.Ok or (N > 100000) then Exit;
  SetLength(Items, N);
  for I := 0 to N - 1 do
  begin
    K := DId(R);
    T := DKey4(R);
    if not R.Ok then Exit;
    Start := R.P;
    DSkipValue(R, T, 1);
    if not R.Ok then Exit;
    Items[I].Key := K;
    Items[I].TypeKey := T;
    Items[I].Ofs := Start;
    Items[I].Len := R.P - Start;
  end;
  Result := R.P;
end;

function PsdDescItemIndex(const Items: TPsdDescItems; const Key: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(Items) do
    if Items[I].Key = Key then
    begin
      Result := I;
      Exit;
    end;
  Result := -1;
end;

function PsdDescText(const D: TBytes; const It: TPsdDescItem): UnicodeString;
var
  N, I: Integer;
begin
  Result := '';
  if It.TypeKey <> 'TEXT' then Exit;
  N := Integer(EdBE32(D, It.Ofs));
  if (N < 0) or (It.Ofs + 4 + N * 2 > Length(D)) then Exit;
  SetLength(Result, N);
  for I := 0 to N - 1 do
    Result[I + 1] := WideChar((D[It.Ofs + 4 + I * 2] shl 8) or D[It.Ofs + 5 + I * 2]);
  while (Length(Result) > 0) and (Result[Length(Result)] = #0) do SetLength(Result, Length(Result) - 1);
end;

function PsdDescEnum(const D: TBytes; const It: TPsdDescItem): string;
var
  R: TDescRd;
begin
  Result := '';
  if It.TypeKey <> 'enum' then Exit;
  R.D := D;
  R.P := It.Ofs;
  R.Lim := It.Ofs + It.Len;
  R.Ok := True;
  DId(R);
  Result := DId(R);
  if not R.Ok then Result := '';
end;

function PsdDescDoub(const D: TBytes; const It: TPsdDescItem): Double;
begin
  if It.TypeKey = 'doub' then Result := EdBEDouble(D, It.Ofs)
  else if It.TypeKey = 'UntF' then Result := EdBEDouble(D, It.Ofs + 4)
  else if It.TypeKey = 'long' then Result := Integer(EdBE32(D, It.Ofs))
  else Result := 0;
end;

function PsdDescTextBytes(const S: UnicodeString): TBytes;
var
  N, I: Integer;
begin
  N := Length(S) + 1;
  SetLength(Result, 4 + N * 2);
  Result[0] := (N shr 24) and $FF;
  Result[1] := (N shr 16) and $FF;
  Result[2] := (N shr 8) and $FF;
  Result[3] := N and $FF;
  for I := 1 to Length(S) do
  begin
    Result[4 + (I - 1) * 2] := (Ord(S[I]) shr 8) and $FF;
    Result[5 + (I - 1) * 2] := Ord(S[I]) and $FF;
  end;
  Result[4 + (N - 1) * 2] := 0;
  Result[5 + (N - 1) * 2] := 0;
end;

function PsdDescRawBytes(const B: TBytes): TBytes;
var
  N: Integer;
begin
  N := Length(B);
  SetLength(Result, 4 + N);
  Result[0] := (N shr 24) and $FF;
  Result[1] := (N shr 16) and $FF;
  Result[2] := (N shr 8) and $FF;
  Result[3] := N and $FF;
  if N > 0 then Move(B[0], Result[4], N);
end;

end.
