unit ImgJson;

(*
  FMXPaint - small JSON document model (parse, build, write) and Base64.

  Used by the AI feature (model presets, the Replicate API, OpenAPI
  schemas). Deliberately small: one node class, values kept as Double /
  string / Boolean, object keys in their original order (duplicates: the
  last one wins on lookup).

  Strings: in Delphi a string is UTF-16; in Free Pascal it holds UTF-8
  bytes. JsonParseBytes / JsonToBytes convert at the edges, so callers
  always deal in the native string type.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, Contnrs;

type
  EJsonError = class(Exception);

  TJsonKind = (jkNull, jkBool, jkNumber, jkString, jkArray, jkObject);

  TJsonNode = class
  private
    FKind: TJsonKind;
    FStr: string;          (* jkString value, or the source text of a jkNumber *)
    FNum: Double;
    FBool: Boolean;
    FItems: TObjectList;   (* jkArray / jkObject children, owned *)
    FKeys: TStringList;    (* jkObject: Keys[i] names Items[i] *)
    function GetItem(I: Integer): TJsonNode;
    function GetKey(I: Integer): string;
    procedure EnsureContainer;
    procedure WriteTo(SB: TStringBuilder; Pretty: Boolean; Indent: Integer);
  public
    constructor Create(AKind: TJsonKind = jkNull);
    destructor Destroy; override;
    class function NewString(const S: string): TJsonNode;
    class function NewNumber(V: Double): TJsonNode;
    class function NewInt(V: Int64): TJsonNode;
    class function NewBool(V: Boolean): TJsonNode;
    class function NewObject: TJsonNode;
    class function NewArray: TJsonNode;
    function Clone: TJsonNode;
    procedure Clear;                       (* back to an empty container of the same kind *)
    function Count: Integer;
    function IndexOf(const Key: string): Integer;   (* -1; last duplicate wins *)
    (* nil when absent (or Self is not an object) *)
    function Find(const Key: string): TJsonNode;
    (* dotted path through objects ('urls.get'); nil when any part is missing *)
    function FindPath(const Path: string): TJsonNode;
    (* typed lookups with defaults (wrong kind = default) *)
    function GetStr(const Key: string; const Def: string = ''): string;
    function GetNum(const Key: string; Def: Double = 0): Double;
    function GetInt(const Key: string; Def: Int64 = 0): Int64;
    function GetBool(const Key: string; Def: Boolean = False): Boolean;
    function Has(const Key: string): Boolean;
    (* value as text: strings as is, numbers in their source form, true/false, '' for null *)
    function AsText: string;
    function AsNumber(Def: Double = 0): Double;
    function IsNull: Boolean;
    (* building: Add* append to an array (Key = '') or set a key of an
       object (an existing key is replaced). Returned node is owned by Self. *)
    function Add(const Key: string; Node: TJsonNode): TJsonNode; overload;
    function Add(Node: TJsonNode): TJsonNode; overload;
    function AddStr(const Key, Value: string): TJsonNode;
    function AddNum(const Key: string; Value: Double): TJsonNode;
    function AddInt(const Key: string; Value: Int64): TJsonNode;
    function AddBool(const Key: string; Value: Boolean): TJsonNode;
    function AddNull(const Key: string): TJsonNode;
    function AddObject(const Key: string): TJsonNode;
    function AddArray(const Key: string): TJsonNode;
    procedure Remove(const Key: string);
    procedure Delete(Index: Integer);
    function ToJson(Pretty: Boolean = False): string;
    property Kind: TJsonKind read FKind;
    property Items[I: Integer]: TJsonNode read GetItem; default;
    property Keys[I: Integer]: string read GetKey;
    property Str: string read FStr;
    property Num: Double read FNum;
    property Bool: Boolean read FBool;
  end;

(* raises EJsonError with the character position *)
function JsonParse(const S: string): TJsonNode;
function JsonParseBytes(const B: TBytes): TJsonNode;
(* nil instead of an exception *)
function JsonTryParse(const S: string): TJsonNode;
function JsonToBytes(Node: TJsonNode; Pretty: Boolean = False): TBytes;
function JsonQuote(const S: string): string;       (* '"..."' with escapes *)
function JsonNumStr(V: Double): string;            (* '.' decimal, shortest exact text *)

(* string <-> UTF-8 bytes (both compilers) *)
function Utf8Bytes(const S: string): TBytes;
function Utf8String(const B: TBytes): string; overload;
function Utf8String(const B: TBytes; Ofs, Len: Integer): string; overload;

(* RFC 4648 Base64 (standard alphabet, padded). Decode skips whitespace and
   accepts missing padding; raises EJsonError on other bad characters. *)
function B64Encode(const B: TBytes): string;
function B64Decode(const S: string): TBytes;

implementation

var
  GFS: TFormatSettings;

{ helpers }

function Utf8Bytes(const S: string): TBytes;
{$IFNDEF FPC}
begin
  Result := TEncoding.UTF8.GetBytes(S);
end;
{$ELSE}
begin
  SetLength(Result, Length(S));
  if Length(S) > 0 then Move(S[1], Result[0], Length(S));
end;
{$ENDIF}

function Utf8String(const B: TBytes; Ofs, Len: Integer): string;
begin
  if Len <= 0 then Exit('');
{$IFNDEF FPC}
  Result := TEncoding.UTF8.GetString(B, Ofs, Len);
{$ELSE}
  SetLength(Result, Len);
  Move(B[Ofs], Result[1], Len);
{$ENDIF}
end;

function Utf8String(const B: TBytes): string;
begin
  Result := Utf8String(B, 0, Length(B));
end;

function JsonNumStr(V: Double): string;
var
  I: Int64;
  P: Integer;
  Back: Double;
begin
  if IsNan(V) or IsInfinite(V) then Exit('null');
  if (Abs(V) < 9.0e15) and (Frac(V) = 0) then
  begin
    I := Trunc(V);
    Exit(IntToStr(I));
  end;
  for P := 6 to 17 do
  begin
    Result := FloatToStrF(V, ffGeneral, P, 0, GFS);
    Back := StrToFloat(Result, GFS);
    if Back = V then Break;
  end;
end;

function JsonQuote(const S: string): string;
var
  SB: TStringBuilder;
  I: Integer;
  C: Char;
begin
  SB := TStringBuilder.Create(Length(S) + 2);
  try
    SB.Append('"');
    for I := 1 to Length(S) do
    begin
      C := S[I];
      case C of
        '"': SB.Append('\"');
        '\': SB.Append('\\');
        #8: SB.Append('\b');
        #9: SB.Append('\t');
        #10: SB.Append('\n');
        #12: SB.Append('\f');
        #13: SB.Append('\r');
      else
        if Ord(C) < 32 then
          SB.Append('\u' + IntToHex(Ord(C), 4))
        else
          SB.Append(C);
      end;
    end;
    SB.Append('"');
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

{ TJsonNode }

constructor TJsonNode.Create(AKind: TJsonKind);
begin
  inherited Create;
  FKind := AKind;
  if FKind in [jkArray, jkObject] then EnsureContainer;
end;

destructor TJsonNode.Destroy;
begin
  FItems.Free;
  FKeys.Free;
  inherited;
end;

procedure TJsonNode.EnsureContainer;
begin
  if FItems = nil then FItems := TObjectList.Create(True);
  if (FKind = jkObject) and (FKeys = nil) then FKeys := TStringList.Create;
end;

class function TJsonNode.NewString(const S: string): TJsonNode;
begin
  Result := TJsonNode.Create(jkString);
  Result.FStr := S;
end;

class function TJsonNode.NewNumber(V: Double): TJsonNode;
begin
  Result := TJsonNode.Create(jkNumber);
  Result.FNum := V;
  Result.FStr := JsonNumStr(V);
end;

class function TJsonNode.NewInt(V: Int64): TJsonNode;
begin
  Result := TJsonNode.Create(jkNumber);
  Result.FNum := V;
  Result.FStr := IntToStr(V);
end;

class function TJsonNode.NewBool(V: Boolean): TJsonNode;
begin
  Result := TJsonNode.Create(jkBool);
  Result.FBool := V;
end;

class function TJsonNode.NewObject: TJsonNode;
begin
  Result := TJsonNode.Create(jkObject);
end;

class function TJsonNode.NewArray: TJsonNode;
begin
  Result := TJsonNode.Create(jkArray);
end;

function TJsonNode.Clone: TJsonNode;
var
  I: Integer;
begin
  Result := TJsonNode.Create(FKind);
  Result.FStr := FStr;
  Result.FNum := FNum;
  Result.FBool := FBool;
  for I := 0 to Count - 1 do
    if FKind = jkObject then
      Result.Add(FKeys[I], Items[I].Clone)
    else
      Result.Add(Items[I].Clone);
end;

procedure TJsonNode.Clear;
begin
  if FItems <> nil then FItems.Clear;
  if FKeys <> nil then FKeys.Clear;
end;

function TJsonNode.Count: Integer;
begin
  if FItems = nil then Result := 0 else Result := FItems.Count;
end;

function TJsonNode.GetItem(I: Integer): TJsonNode;
begin
  Result := TJsonNode(FItems[I]);
end;

function TJsonNode.GetKey(I: Integer): string;
begin
  if FKeys = nil then Result := '' else Result := FKeys[I];
end;

function TJsonNode.IndexOf(const Key: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  if (FKind <> jkObject) or (FKeys = nil) then Exit;
  for I := FKeys.Count - 1 downto 0 do
    if FKeys[I] = Key then Exit(I);
end;

function TJsonNode.Find(const Key: string): TJsonNode;
var
  I: Integer;
begin
  I := IndexOf(Key);
  if I < 0 then Result := nil else Result := Items[I];
end;

function TJsonNode.FindPath(const Path: string): TJsonNode;
var
  Rest, Part: string;
  P: Integer;
begin
  Result := Self;
  Rest := Path;
  while (Result <> nil) and (Rest <> '') do
  begin
    P := Pos('.', Rest);
    if P > 0 then
    begin
      Part := Copy(Rest, 1, P - 1);
      System.Delete(Rest, 1, P);
    end
    else
    begin
      Part := Rest;
      Rest := '';
    end;
    Result := Result.Find(Part);
  end;
end;

function TJsonNode.Has(const Key: string): Boolean;
begin
  Result := IndexOf(Key) >= 0;
end;

function TJsonNode.GetStr(const Key, Def: string): string;
var
  N: TJsonNode;
begin
  N := Find(Key);
  if (N = nil) or (N.Kind in [jkNull, jkArray, jkObject]) then Result := Def
  else Result := N.AsText;
end;

function TJsonNode.GetNum(const Key: string; Def: Double): Double;
var
  N: TJsonNode;
begin
  N := Find(Key);
  if N = nil then Result := Def else Result := N.AsNumber(Def);
end;

function TJsonNode.GetInt(const Key: string; Def: Int64): Int64;
var
  D: Double;
begin
  D := GetNum(Key, Def);
  if (D > 9.2e18) or (D < -9.2e18) then Result := Def else Result := Round(D);
end;

function TJsonNode.GetBool(const Key: string; Def: Boolean): Boolean;
var
  N: TJsonNode;
begin
  N := Find(Key);
  if N = nil then Exit(Def);
  case N.Kind of
    jkBool: Result := N.Bool;
    jkNumber: Result := N.Num <> 0;
    jkString: Result := SameText(N.Str, 'true') or (N.Str = '1');
  else
    Result := Def;
  end;
end;

function TJsonNode.AsText: string;
begin
  case FKind of
    jkString, jkNumber: Result := FStr;
    jkBool: if FBool then Result := 'true' else Result := 'false';
  else
    Result := '';
  end;
end;

function TJsonNode.AsNumber(Def: Double): Double;
var
  D: Double;
begin
  case FKind of
    jkNumber: Result := FNum;
    jkBool: if FBool then Result := 1 else Result := 0;
    jkString:
      if TryStrToFloat(Trim(FStr), D, GFS) then Result := D else Result := Def;
  else
    Result := Def;
  end;
end;

function TJsonNode.IsNull: Boolean;
begin
  Result := FKind = jkNull;
end;

function TJsonNode.Add(const Key: string; Node: TJsonNode): TJsonNode;
var
  I: Integer;
begin
  Result := Node;
  if FKind = jkObject then
  begin
    EnsureContainer;
    I := IndexOf(Key);
    if I >= 0 then
      FItems[I] := Node    (* frees the old node *)
    else
    begin
      FKeys.Add(Key);
      FItems.Add(Node);
    end;
  end
  else if FKind = jkArray then
  begin
    EnsureContainer;
    FItems.Add(Node);
  end
  else
  begin
    Node.Free;
    raise EJsonError.Create('JSON: cannot add to a scalar value');
  end;
end;

function TJsonNode.Add(Node: TJsonNode): TJsonNode;
begin
  Result := Add('', Node);
end;

function TJsonNode.AddStr(const Key, Value: string): TJsonNode;
begin
  Result := Add(Key, TJsonNode.NewString(Value));
end;

function TJsonNode.AddNum(const Key: string; Value: Double): TJsonNode;
begin
  Result := Add(Key, TJsonNode.NewNumber(Value));
end;

function TJsonNode.AddInt(const Key: string; Value: Int64): TJsonNode;
begin
  Result := Add(Key, TJsonNode.NewInt(Value));
end;

function TJsonNode.AddBool(const Key: string; Value: Boolean): TJsonNode;
begin
  Result := Add(Key, TJsonNode.NewBool(Value));
end;

function TJsonNode.AddNull(const Key: string): TJsonNode;
begin
  Result := Add(Key, TJsonNode.Create(jkNull));
end;

function TJsonNode.AddObject(const Key: string): TJsonNode;
begin
  Result := Add(Key, TJsonNode.NewObject);
end;

function TJsonNode.AddArray(const Key: string): TJsonNode;
begin
  Result := Add(Key, TJsonNode.NewArray);
end;

procedure TJsonNode.Remove(const Key: string);
var
  I: Integer;
begin
  repeat
    I := IndexOf(Key);
    if I >= 0 then Delete(I);
  until I < 0;
end;

procedure TJsonNode.Delete(Index: Integer);
begin
  if (Index < 0) or (Index >= Count) then Exit;
  FItems.Delete(Index);
  if FKeys <> nil then FKeys.Delete(Index);
end;

procedure TJsonNode.WriteTo(SB: TStringBuilder; Pretty: Boolean; Indent: Integer);
var
  I: Integer;
  Pad: string;
begin
  case FKind of
    jkNull: SB.Append('null');
    jkBool: if FBool then SB.Append('true') else SB.Append('false');
    jkNumber:
      if FStr <> '' then SB.Append(FStr) else SB.Append(JsonNumStr(FNum));
    jkString: SB.Append(JsonQuote(FStr));
    jkArray, jkObject:
      begin
        if FKind = jkArray then SB.Append('[') else SB.Append('{');
        if Count = 0 then
        begin
          if FKind = jkArray then SB.Append(']') else SB.Append('}');
          Exit;
        end;
        Pad := StringOfChar(' ', (Indent + 1) * 2);
        for I := 0 to Count - 1 do
        begin
          if I > 0 then SB.Append(',');
          if Pretty then
          begin
            SB.Append(#10);
            SB.Append(Pad);
          end;
          if FKind = jkObject then
          begin
            SB.Append(JsonQuote(FKeys[I]));
            if Pretty then SB.Append(': ') else SB.Append(':');
          end;
          Items[I].WriteTo(SB, Pretty, Indent + 1);
        end;
        if Pretty then
        begin
          SB.Append(#10);
          SB.Append(StringOfChar(' ', Indent * 2));
        end;
        if FKind = jkArray then SB.Append(']') else SB.Append('}');
      end;
  end;
end;

function TJsonNode.ToJson(Pretty: Boolean): string;
var
  SB: TStringBuilder;
begin
  SB := TStringBuilder.Create;
  try
    WriteTo(SB, Pretty, 0);
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

{ parser }

type
  TJsonParser = record
    S: string;
    P, N: Integer;
  end;

procedure ParseFail(var Ps: TJsonParser; const Msg: string);
begin
  raise EJsonError.CreateFmt('JSON: %s at position %d', [Msg, Ps.P]);
end;

procedure SkipWs(var Ps: TJsonParser);
begin
  while (Ps.P <= Ps.N) and ((Ps.S[Ps.P] = ' ') or (Ps.S[Ps.P] = #9) or
    (Ps.S[Ps.P] = #10) or (Ps.S[Ps.P] = #13)) do Inc(Ps.P);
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

(* appends code point CP in the native string encoding *)
procedure AppendCodePoint(SB: TStringBuilder; CP: Cardinal);
begin
{$IFDEF FPC}
  if CP < $80 then SB.Append(Char(CP))
  else if CP < $800 then
  begin
    SB.Append(Char($C0 or (CP shr 6)));
    SB.Append(Char($80 or (CP and $3F)));
  end
  else if CP < $10000 then
  begin
    SB.Append(Char($E0 or (CP shr 12)));
    SB.Append(Char($80 or ((CP shr 6) and $3F)));
    SB.Append(Char($80 or (CP and $3F)));
  end
  else
  begin
    SB.Append(Char($F0 or (CP shr 18)));
    SB.Append(Char($80 or ((CP shr 12) and $3F)));
    SB.Append(Char($80 or ((CP shr 6) and $3F)));
    SB.Append(Char($80 or (CP and $3F)));
  end;
{$ELSE}
  if CP < $10000 then SB.Append(Char(CP))
  else
  begin
    Dec(CP, $10000);
    SB.Append(Char($D800 + (CP shr 10)));
    SB.Append(Char($DC00 + (CP and $3FF)));
  end;
{$ENDIF}
end;

function Read4Hex(var Ps: TJsonParser): Cardinal;
var
  I, H: Integer;
begin
  Result := 0;
  if Ps.P + 3 > Ps.N then ParseFail(Ps, 'bad \u escape');
  for I := 0 to 3 do
  begin
    H := HexVal(Ps.S[Ps.P + I]);
    if H < 0 then ParseFail(Ps, 'bad \u escape');
    Result := Result * 16 + Cardinal(H);
  end;
  Inc(Ps.P, 4);
end;

function ParseString(var Ps: TJsonParser): string;
var
  SB: TStringBuilder;
  C: Char;
  CP, Lo: Cardinal;
  Start: Integer;
begin
  (* Ps.S[Ps.P] = '"' *)
  Inc(Ps.P);
  SB := TStringBuilder.Create;
  try
    while True do
    begin
      if Ps.P > Ps.N then ParseFail(Ps, 'unterminated string');
      (* fast run of plain characters *)
      Start := Ps.P;
      while (Ps.P <= Ps.N) and (Ps.S[Ps.P] <> '"') and (Ps.S[Ps.P] <> '\') do Inc(Ps.P);
      if Ps.P > Start then SB.Append(Copy(Ps.S, Start, Ps.P - Start));
      if Ps.P > Ps.N then ParseFail(Ps, 'unterminated string');
      C := Ps.S[Ps.P];
      Inc(Ps.P);
      if C = '"' then Break;
      (* escape *)
      if Ps.P > Ps.N then ParseFail(Ps, 'unterminated string');
      C := Ps.S[Ps.P];
      Inc(Ps.P);
      case C of
        '"': SB.Append('"');
        '\': SB.Append('\');
        '/': SB.Append('/');
        'b': SB.Append(#8);
        'f': SB.Append(#12);
        'n': SB.Append(#10);
        'r': SB.Append(#13);
        't': SB.Append(#9);
        'u':
          begin
            CP := Read4Hex(Ps);
            if (CP >= $D800) and (CP <= $DBFF) and (Ps.P + 1 <= Ps.N) and
              (Ps.S[Ps.P] = '\') and (Ps.S[Ps.P + 1] = 'u') then
            begin
              Inc(Ps.P, 2);
              Lo := Read4Hex(Ps);
              if (Lo >= $DC00) and (Lo <= $DFFF) then
                CP := $10000 + ((CP - $D800) shl 10) + (Lo - $DC00)
              else
              begin
                AppendCodePoint(SB, $FFFD);
                CP := Lo;
              end;
            end;
            if (CP >= $D800) and (CP <= $DFFF) then CP := $FFFD;
            AppendCodePoint(SB, CP);
          end;
      else
        ParseFail(Ps, 'bad escape');
      end;
    end;
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

function ParseValue(var Ps: TJsonParser; Depth: Integer): TJsonNode;
var
  C: Char;
  Start: Integer;
  Key, T: string;
  D: Double;
  Child: TJsonNode;
begin
  if Depth > 200 then ParseFail(Ps, 'nesting too deep');
  SkipWs(Ps);
  if Ps.P > Ps.N then ParseFail(Ps, 'unexpected end');
  C := Ps.S[Ps.P];
  case C of
    '{':
      begin
        Result := TJsonNode.NewObject;
        try
          Inc(Ps.P);
          SkipWs(Ps);
          if (Ps.P <= Ps.N) and (Ps.S[Ps.P] = '}') then
          begin
            Inc(Ps.P);
            Exit;
          end;
          while True do
          begin
            SkipWs(Ps);
            if (Ps.P > Ps.N) or (Ps.S[Ps.P] <> '"') then ParseFail(Ps, 'expected a key');
            Key := ParseString(Ps);
            SkipWs(Ps);
            if (Ps.P > Ps.N) or (Ps.S[Ps.P] <> ':') then ParseFail(Ps, 'expected ":"');
            Inc(Ps.P);
            Child := ParseValue(Ps, Depth + 1);
            Result.FKeys.Add(Key);
            Result.FItems.Add(Child);
            SkipWs(Ps);
            if Ps.P > Ps.N then ParseFail(Ps, 'unterminated object');
            if Ps.S[Ps.P] = ',' then
              Inc(Ps.P)
            else if Ps.S[Ps.P] = '}' then
            begin
              Inc(Ps.P);
              Break;
            end
            else
              ParseFail(Ps, 'expected "," or "}"');
          end;
        except
          Result.Free;
          raise;
        end;
      end;
    '[':
      begin
        Result := TJsonNode.NewArray;
        try
          Inc(Ps.P);
          SkipWs(Ps);
          if (Ps.P <= Ps.N) and (Ps.S[Ps.P] = ']') then
          begin
            Inc(Ps.P);
            Exit;
          end;
          while True do
          begin
            Child := ParseValue(Ps, Depth + 1);
            Result.FItems.Add(Child);
            SkipWs(Ps);
            if Ps.P > Ps.N then ParseFail(Ps, 'unterminated array');
            if Ps.S[Ps.P] = ',' then
              Inc(Ps.P)
            else if Ps.S[Ps.P] = ']' then
            begin
              Inc(Ps.P);
              Break;
            end
            else
              ParseFail(Ps, 'expected "," or "]"');
          end;
        except
          Result.Free;
          raise;
        end;
      end;
    '"':
      begin
        T := ParseString(Ps);
        Result := TJsonNode.NewString(T);
      end;
    't', 'f', 'n':
      begin
        if Copy(Ps.S, Ps.P, 4) = 'true' then
        begin
          Result := TJsonNode.NewBool(True);
          Inc(Ps.P, 4);
        end
        else if Copy(Ps.S, Ps.P, 5) = 'false' then
        begin
          Result := TJsonNode.NewBool(False);
          Inc(Ps.P, 5);
        end
        else if Copy(Ps.S, Ps.P, 4) = 'null' then
        begin
          Result := TJsonNode.Create(jkNull);
          Inc(Ps.P, 4);
        end
        else
        begin
          ParseFail(Ps, 'unexpected token');
          Result := nil;
        end;
      end;
  else
    if (C = '-') or ((C >= '0') and (C <= '9')) then
    begin
      Start := Ps.P;
      Inc(Ps.P);
      while (Ps.P <= Ps.N) and CharInSet(Ps.S[Ps.P], ['0'..'9', '.', 'e', 'E', '+', '-']) do
        Inc(Ps.P);
      T := Copy(Ps.S, Start, Ps.P - Start);
      if not TryStrToFloat(T, D, GFS) then ParseFail(Ps, 'bad number');
      Result := TJsonNode.Create(jkNumber);
      Result.FNum := D;
      Result.FStr := T;
    end
    else
    begin
      ParseFail(Ps, 'unexpected character');
      Result := nil;
    end;
  end;
end;

function JsonParse(const S: string): TJsonNode;
var
  Ps: TJsonParser;
begin
  Ps.S := S;
  Ps.P := 1;
  Ps.N := Length(S);
  (* UTF-8 byte order mark (FPC) / U+FEFF (Delphi) *)
{$IFDEF FPC}
  if (Ps.N >= 3) and (S[1] = #$EF) and (S[2] = #$BB) and (S[3] = #$BF) then Ps.P := 4;
{$ELSE}
  if (Ps.N >= 1) and (S[1] = #$FEFF) then Ps.P := 2;
{$ENDIF}
  Result := ParseValue(Ps, 0);
  SkipWs(Ps);
  if Ps.P <= Ps.N then
  begin
    Result.Free;
    ParseFail(Ps, 'trailing characters');
  end;
end;

function JsonParseBytes(const B: TBytes): TJsonNode;
begin
  Result := JsonParse(Utf8String(B));
end;

function JsonTryParse(const S: string): TJsonNode;
begin
  try
    Result := JsonParse(S);
  except
    on EJsonError do Result := nil;
  end;
end;

function JsonToBytes(Node: TJsonNode; Pretty: Boolean): TBytes;
begin
  Result := Utf8Bytes(Node.ToJson(Pretty));
end;

{ Base64 }

const
  B64Chars: string = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

function B64Encode(const B: TBytes): string;
var
  I, N, O: Integer;
  V: Cardinal;
begin
  N := Length(B);
  SetLength(Result, ((N + 2) div 3) * 4);
  I := 0;
  O := 1;
  while I + 2 < N do
  begin
    V := (Cardinal(B[I]) shl 16) or (Cardinal(B[I + 1]) shl 8) or B[I + 2];
    Result[O] := B64Chars[(V shr 18) and 63 + 1];
    Result[O + 1] := B64Chars[(V shr 12) and 63 + 1];
    Result[O + 2] := B64Chars[(V shr 6) and 63 + 1];
    Result[O + 3] := B64Chars[V and 63 + 1];
    Inc(I, 3);
    Inc(O, 4);
  end;
  if N - I = 1 then
  begin
    V := Cardinal(B[I]) shl 16;
    Result[O] := B64Chars[(V shr 18) and 63 + 1];
    Result[O + 1] := B64Chars[(V shr 12) and 63 + 1];
    Result[O + 2] := '=';
    Result[O + 3] := '=';
  end
  else if N - I = 2 then
  begin
    V := (Cardinal(B[I]) shl 16) or (Cardinal(B[I + 1]) shl 8);
    Result[O] := B64Chars[(V shr 18) and 63 + 1];
    Result[O + 1] := B64Chars[(V shr 12) and 63 + 1];
    Result[O + 2] := B64Chars[(V shr 6) and 63 + 1];
    Result[O + 3] := '=';
  end;
end;

function B64Decode(const S: string): TBytes;
var
  I, O, Bits, V: Integer;
  Acc: Cardinal;
  C: Char;
begin
  SetLength(Result, (Length(S) div 4) * 3 + 3);
  O := 0;
  Acc := 0;
  Bits := 0;
  for I := 1 to Length(S) do
  begin
    C := S[I];
    case C of
      'A'..'Z': V := Ord(C) - Ord('A');
      'a'..'z': V := Ord(C) - Ord('a') + 26;
      '0'..'9': V := Ord(C) - Ord('0') + 52;
      '+', '-': V := 62;
      '/', '_': V := 63;
      '=': Break;
      ' ', #9, #10, #13: Continue;
    else
      raise EJsonError.Create('Base64: bad character');
    end;
    Acc := (Acc shl 6) or Cardinal(V);
    Inc(Bits, 6);
    if Bits >= 8 then
    begin
      Dec(Bits, 8);
      Result[O] := Byte(Acc shr Bits);
      Inc(O);
    end;
  end;
  SetLength(Result, O);
end;

initialization
  GFS := FormatSettings;
  GFS.DecimalSeparator := '.';
  GFS.ThousandSeparator := ',';

end.
