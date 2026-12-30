unit ImgPsdDesc;

(*
  FMXPaint - Photoshop "action descriptors" as a tree (read and write).

  Photoshop stores most of its newer layer data (smart objects and their
  smart filters, Black & White, Vibrance, Color Lookup, ...) as
  descriptors: a class with named, typed items. This unit parses one into
  a tree of TPsdDescNode objects, lets code read and change it, and writes
  it back byte for byte (items this unit does not understand, such as
  references, are kept as raw bytes).

  Layout (big-endian), from Adobe's published file format notes:
    descriptor = unicode name (u32 count + UTF-16 chars), class id, u32
                 item count, items;
    id         = u32 length; 0 = a 4-character key follows, else that many
                 characters;
    item       = id, 4-character type, value:
      'Objc' / 'GlbO' descriptor        'VlLs' u32 count + typed values
      'doub' f64                        'UntF' 4-char unit + f64
      'UnFl' unit + u32 count + f64s    'TEXT' unicode string
      'enum' type id + value id         'long' i32     'comp' i64
      'bool' u8                         'type' / 'GlbC' name + class id
      'alis' / 'tdta' / 'Pth ' u32 length + bytes
      'obj ' reference (kept raw)


  The unit has two trees over the same format. TPsdDescNode (PsdDescParse /
  PsdDescWrite) is used by smart objects, smart filters and the newer
  adjustments. TPsdDesc (PsdReadDescriptor / PsdWriteDescriptor) is used by
  layer effects ('lfx2' / 'lmfx' / 'lfxs'); it also keeps how each key was
  spelled (length + text or a 4-byte code), so an unchanged tree writes
  back byte for byte. Both share the big-endian helpers below.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, Contnrs;

type
  TPsdDescNode = class
  private
    FItems: TObjectList;
    function GetItem(I: Integer): TPsdDescNode;
  public
    Key: string;          (* item key ('' for list members) *)
    Typ: string;          (* 'Objc', 'long', 'doub', 'UntF', 'TEXT', ... *)
    (* 'Objc' / 'GlbO' / 'type' / 'GlbC' *)
    Name: string;         (* unicode name of the class *)
    ClassId: string;
    (* values *)
    IntVal: Int64;        (* 'long' / 'comp' / 'bool' (0 / 1) *)
    DblVal: Double;       (* 'doub' / 'UntF' *)
    Units: string;        (* 'UntF' / 'UnFl': '#Pxl', '#Prc', '#Ang', ... *)
    Str: string;          (* 'TEXT'; 'enum': the value *)
    EnumType: string;     (* 'enum' *)
    Doubles: array of Double; (* 'UnFl' *)
    Raw: TBytes;          (* 'tdta' / 'alis' / 'Pth ' data, 'obj ' raw value *)
    constructor Create(const AKey, ATyp: string);
    destructor Destroy; override;
    function Count: Integer;
    property Items[I: Integer]: TPsdDescNode read GetItem; default;
    procedure Add(N: TPsdDescNode);
    procedure Insert(Index: Integer; N: TPsdDescNode);
    procedure Delete(Index: Integer);
    (* takes the item out without freeing it *)
    function Extract(Index: Integer): TPsdDescNode;
    procedure Exchange(A, B: Integer);
    function IndexOf(const AKey: string): Integer;
    function Find(const AKey: string): TPsdDescNode;
    function Clone: TPsdDescNode;
    (* typed reads of a member (Def when missing or of another type) *)
    function GetInt(const AKey: string; Def: Int64): Int64;
    function GetDbl(const AKey: string; Def: Double): Double;
    function GetBool(const AKey: string; Def: Boolean): Boolean;
    function GetStr(const AKey: string; const Def: string): string;
    function GetEnum(const AKey: string; const Def: string): string;
    function GetRaw(const AKey: string): TBytes;
    (* sets or adds a member *)
    procedure SetInt(const AKey: string; V: Int64);
    procedure SetDbl(const AKey: string; V: Double);
    procedure SetUnit(const AKey, AUnits: string; V: Double);
    procedure SetBool(const AKey: string; V: Boolean);
    procedure SetStr(const AKey, V: string);
    procedure SetEnum(const AKey, AType, V: string);
    procedure SetRaw(const AKey: string; const V: TBytes);
    (* a new 'Objc' member (replacing one with that key) *)
    function AddObj(const AKey, AClassId: string; const AName: string = ''): TPsdDescNode;
  end;

(* Parses the descriptor at D[Ofs] (no version prefix). Returns nil when it
   is malformed. Used is the number of bytes read. *)
function PsdDescParse(const D: TBytes; Ofs, Len: Integer; out Used: Integer): TPsdDescNode;
(* Writes Node (an 'Objc') as a descriptor without version prefix *)
function PsdDescWrite(Node: TPsdDescNode): TBytes;
(* a new empty descriptor of class AClassId *)
function PsdDescNew(const AClassId: string; const AName: string = ''): TPsdDescNode;

(* big-endian helpers shared with the users of this unit *)
function PdU32(const D: TBytes; P: Integer): Cardinal;
function PdU16(const D: TBytes; P: Integer): Integer;
function PdI16(const D: TBytes; P: Integer): Integer;
function PdF64(const D: TBytes; P: Integer): Double;
function PdKey(const D: TBytes; P: Integer): string;

type
  TPdOut = record
    B: TBytes;
    N: Integer;
  end;

procedure PdW8(var O: TPdOut; V: Integer);
procedure PdW16(var O: TPdOut; V: Integer);
procedure PdW32(var O: TPdOut; V: Cardinal);
procedure PdW64(var O: TPdOut; V: Int64);
procedure PdWF64(var O: TPdOut; V: Double);
procedure PdWKey(var O: TPdOut; const K: string);
procedure PdWBytes(var O: TPdOut; const D: TBytes);
procedure PdWUni(var O: TPdOut; const S: string);
function PdDone(var O: TPdOut): TBytes;

(* ---- the second tree (layer effects) ---- *)

type
  EPsdDesc = class(Exception);

  TPsdDescKind = (dkObject, dkList, dkDouble, dkUnitFloat, dkUnitFloats, dkText, dkEnum,
    dkLong, dkLargeInt, dkBool, dkClass, dkRawLen, dkReference);

  TPsdDesc = class
  private
    FItems: TObjectList;
    function GetItem(I: Integer): TPsdDesc;
  public
    Kind: TPsdDescKind;
    OSType: string;          (* the 4-byte type ('Objc', 'GlbO', 'doub'...) *)
    Key: string;             (* key inside the parent object ('' in a list) *)
    KeyLong: Boolean;        (* key written with its length (not as a 4-byte code) *)
    Name: UnicodeString;     (* object / class: the unicode name; text: the string *)
    ClassId: string;         (* object / class: class id; enum: type id; unit float: unit *)
    ClassLong: Boolean;
    EnumVal: string;         (* enum: value id *)
    EnumLong: Boolean;
    Num: Double;
    Int: Int64;
    Bool: Boolean;
    Nums: array of Double;   (* 'UnFl' *)
    Raw: TBytes;             (* raw data types and references *)
    constructor Create(AKind: TPsdDescKind; const AType: string);
    destructor Destroy; override;
    function Clone: TPsdDesc;
    function Count: Integer;
    procedure Add(D: TPsdDesc);
    procedure Delete(I: Integer);
    function IndexOf(const AKey: string): Integer;
    function Find(const AKey: string): TPsdDesc;
    property Items[I: Integer]: TPsdDesc read GetItem; default;
    (* typed reads of an object's items (a missing or mistyped item gives Def) *)
    function GetBool(const AKey: string; Def: Boolean): Boolean;
    function GetNum(const AKey: string; Def: Double): Double;  (* doub / UntF / long *)
    function GetUnit(const AKey: string): string;
    function GetEnum(const AKey: string; const Def: string): string;
    function GetText(const AKey: string; const Def: UnicodeString): UnicodeString;
    function GetObj(const AKey: string): TPsdDesc;              (* nil if none *)
    function GetList(const AKey: string): TPsdDesc;             (* nil if none *)
    (* writes of an object's items: an item that exists keeps its place *)
    function Ensure(const AKey: string; AKind: TPsdDescKind; const AType: string): TPsdDesc;
    procedure SetBool(const AKey: string; V: Boolean);
    procedure SetDouble(const AKey: string; V: Double);
    procedure SetUnit(const AKey, AUnit: string; V: Double);
    procedure SetLong(const AKey: string; V: Integer);
    procedure SetEnum(const AKey, AType, AValue: string);
    procedure SetText(const AKey: string; const V: UnicodeString);
    function SetObj(const AKey, AClass: string): TPsdDesc;  (* replaces any old value *)
    function SetList(const AKey: string): TPsdDesc;         (* replaces any old value *)
    procedure Remove(const AKey: string);
  end;

(* the object at D[P] (no type code before it: class name, id, items);
   raises EPsdDesc on damaged data *)
function PsdReadDescriptor(const D: TBytes; var P: Integer; Lim: Integer): TPsdDesc;
(* the object's bytes (class name, id, items) *)
function PsdWriteDescriptor(Desc: TPsdDesc): TBytes;
(* a new object (kind dkObject, type 'Objc') with an empty name *)
function NewPsdObject(const AClass: string): TPsdDesc;
(* a list item that is an object *)
function NewPsdListObject(const AClass: string): TPsdDesc;


implementation

(* ====================================================================== *)
(* bytes                                                                   *)
(* ====================================================================== *)

function PdU32(const D: TBytes; P: Integer): Cardinal;
begin
  Result := (Cardinal(D[P]) shl 24) or (Cardinal(D[P + 1]) shl 16) or (Cardinal(D[P + 2]) shl 8) or
    Cardinal(D[P + 3]);
end;

function PdU16(const D: TBytes; P: Integer): Integer;
begin
  Result := (D[P] shl 8) or D[P + 1];
end;

function PdI16(const D: TBytes; P: Integer): Integer;
begin
  Result := PdU16(D, P);
  if Result >= 32768 then Dec(Result, 65536);
end;

function PdF64(const D: TBytes; P: Integer): Double;
var
  B: array[0..7] of Byte;
  I: Integer;
  V: Double;
begin
  for I := 0 to 7 do B[7 - I] := D[P + I];
  Move(B[0], V, 8);
  Result := V;
end;

function PdKey(const D: TBytes; P: Integer): string;
begin
  Result := Chr(D[P]) + Chr(D[P + 1]) + Chr(D[P + 2]) + Chr(D[P + 3]);
end;

procedure PdW8(var O: TPdOut; V: Integer);
begin
  if O.N >= Length(O.B) then SetLength(O.B, Max(256, Length(O.B) * 2));
  O.B[O.N] := V and $FF;
  Inc(O.N);
end;

procedure PdW16(var O: TPdOut; V: Integer);
begin
  PdW8(O, V shr 8);
  PdW8(O, V);
end;

procedure PdW32(var O: TPdOut; V: Cardinal);
begin
  PdW8(O, V shr 24);
  PdW8(O, V shr 16);
  PdW8(O, V shr 8);
  PdW8(O, V);
end;

procedure PdW64(var O: TPdOut; V: Int64);
begin
  PdW32(O, Cardinal(V shr 32));
  PdW32(O, Cardinal(V and $FFFFFFFF));
end;

procedure PdWF64(var O: TPdOut; V: Double);
var
  B: array[0..7] of Byte;
  I: Integer;
begin
  Move(V, B[0], 8);
  for I := 7 downto 0 do PdW8(O, B[I]);
end;

procedure PdWKey(var O: TPdOut; const K: string);
var
  I: Integer;
  S: string;
begin
  S := Copy(K + '    ', 1, 4);
  for I := 1 to 4 do PdW8(O, Ord(S[I]));
end;

procedure PdWBytes(var O: TPdOut; const D: TBytes);
var
  I: Integer;
begin
  for I := 0 to High(D) do PdW8(O, D[I]);
end;

(* unicode string: u32 count of UTF-16 units (with the terminating 0 when
   the string has one) *)
procedure PdWUni(var O: TPdOut; const S: string);
var
  U: UnicodeString;
  I: Integer;
begin
  U := UnicodeString(S);
  PdW32(O, Length(U));
  for I := 1 to Length(U) do PdW16(O, Ord(U[I]));
end;

function PdDone(var O: TPdOut): TBytes;
begin
  SetLength(O.B, O.N);
  Result := O.B;
end;

(* ====================================================================== *)
(* nodes                                                                   *)
(* ====================================================================== *)

constructor TPsdDescNode.Create(const AKey, ATyp: string);
begin
  inherited Create;
  Key := AKey;
  Typ := ATyp;
  FItems := nil;
end;

destructor TPsdDescNode.Destroy;
begin
  FItems.Free;
  inherited;
end;

function TPsdDescNode.Count: Integer;
begin
  if FItems = nil then Result := 0 else Result := FItems.Count;
end;

function TPsdDescNode.GetItem(I: Integer): TPsdDescNode;
begin
  Result := TPsdDescNode(FItems[I]);
end;

procedure TPsdDescNode.Add(N: TPsdDescNode);
begin
  if FItems = nil then FItems := TObjectList.Create(True);
  FItems.Add(N);
end;

procedure TPsdDescNode.Insert(Index: Integer; N: TPsdDescNode);
begin
  if FItems = nil then FItems := TObjectList.Create(True);
  FItems.Insert(Index, N);
end;

procedure TPsdDescNode.Delete(Index: Integer);
begin
  FItems.Delete(Index);
end;

function TPsdDescNode.Extract(Index: Integer): TPsdDescNode;
begin
  FItems.OwnsObjects := False;
  try
    Result := TPsdDescNode(FItems[Index]);
    FItems.Delete(Index);
  finally
    FItems.OwnsObjects := True;
  end;
end;

procedure TPsdDescNode.Exchange(A, B: Integer);
begin
  FItems.Exchange(A, B);
end;

function TPsdDescNode.IndexOf(const AKey: string): Integer;
var
  I: Integer;
begin
  for I := 0 to Count - 1 do
    if Items[I].Key = AKey then Exit(I);
  Result := -1;
end;

function TPsdDescNode.Find(const AKey: string): TPsdDescNode;
var
  I: Integer;
begin
  I := IndexOf(AKey);
  if I >= 0 then Result := Items[I] else Result := nil;
end;

function TPsdDescNode.Clone: TPsdDescNode;
var
  I: Integer;
begin
  Result := TPsdDescNode.Create(Key, Typ);
  Result.Name := Name;
  Result.ClassId := ClassId;
  Result.IntVal := IntVal;
  Result.DblVal := DblVal;
  Result.Units := Units;
  Result.Str := Str;
  Result.EnumType := EnumType;
  Result.Doubles := Copy(Doubles);
  Result.Raw := Copy(Raw);
  for I := 0 to Count - 1 do Result.Add(Items[I].Clone);
end;

function TPsdDescNode.GetInt(const AKey: string; Def: Int64): Int64;
var
  N: TPsdDescNode;
begin
  N := Find(AKey);
  Result := Def;
  if N = nil then Exit;
  if (N.Typ = 'long') or (N.Typ = 'comp') or (N.Typ = 'bool') then Result := N.IntVal
  else if (N.Typ = 'doub') or (N.Typ = 'UntF') then Result := Round(N.DblVal);
end;

function TPsdDescNode.GetDbl(const AKey: string; Def: Double): Double;
var
  N: TPsdDescNode;
begin
  N := Find(AKey);
  Result := Def;
  if N = nil then Exit;
  if (N.Typ = 'doub') or (N.Typ = 'UntF') then Result := N.DblVal
  else if (N.Typ = 'long') or (N.Typ = 'comp') then Result := N.IntVal;
end;

function TPsdDescNode.GetBool(const AKey: string; Def: Boolean): Boolean;
var
  N: TPsdDescNode;
begin
  N := Find(AKey);
  if (N <> nil) and (N.Typ = 'bool') then Result := N.IntVal <> 0 else Result := Def;
end;

function TPsdDescNode.GetStr(const AKey: string; const Def: string): string;
var
  N: TPsdDescNode;
begin
  N := Find(AKey);
  if (N <> nil) and (N.Typ = 'TEXT') then Result := N.Str else Result := Def;
end;

function TPsdDescNode.GetEnum(const AKey: string; const Def: string): string;
var
  N: TPsdDescNode;
begin
  N := Find(AKey);
  if (N <> nil) and (N.Typ = 'enum') then Result := N.Str else Result := Def;
end;

function TPsdDescNode.GetRaw(const AKey: string): TBytes;
var
  N: TPsdDescNode;
begin
  N := Find(AKey);
  if (N <> nil) and ((N.Typ = 'tdta') or (N.Typ = 'alis')) then Result := N.Raw else Result := nil;
end;

function Member(Owner: TPsdDescNode; const AKey, ATyp: string): TPsdDescNode;
var
  I: Integer;
begin
  I := Owner.IndexOf(AKey);
  if I >= 0 then
  begin
    Result := Owner[I];
    if Result.Typ <> ATyp then
    begin
      Owner.Delete(I);
      Result := TPsdDescNode.Create(AKey, ATyp);
      Owner.Insert(I, Result);
    end;
  end
  else
  begin
    Result := TPsdDescNode.Create(AKey, ATyp);
    Owner.Add(Result);
  end;
end;

procedure TPsdDescNode.SetInt(const AKey: string; V: Int64);
begin
  Member(Self, AKey, 'long').IntVal := V;
end;

procedure TPsdDescNode.SetDbl(const AKey: string; V: Double);
begin
  Member(Self, AKey, 'doub').DblVal := V;
end;

procedure TPsdDescNode.SetUnit(const AKey, AUnits: string; V: Double);
var
  N: TPsdDescNode;
begin
  N := Member(Self, AKey, 'UntF');
  N.Units := AUnits;
  N.DblVal := V;
end;

procedure TPsdDescNode.SetBool(const AKey: string; V: Boolean);
begin
  Member(Self, AKey, 'bool').IntVal := Ord(V);
end;

procedure TPsdDescNode.SetStr(const AKey, V: string);
begin
  Member(Self, AKey, 'TEXT').Str := V;
end;

procedure TPsdDescNode.SetEnum(const AKey, AType, V: string);
var
  N: TPsdDescNode;
begin
  N := Member(Self, AKey, 'enum');
  N.EnumType := AType;
  N.Str := V;
end;

procedure TPsdDescNode.SetRaw(const AKey: string; const V: TBytes);
begin
  Member(Self, AKey, 'tdta').Raw := Copy(V);
end;

function TPsdDescNode.AddObj(const AKey, AClassId: string; const AName: string): TPsdDescNode;
var
  I: Integer;
begin
  Result := TPsdDescNode.Create(AKey, 'Objc');
  Result.ClassId := AClassId;
  Result.Name := AName;
  I := IndexOf(AKey);
  if I >= 0 then
  begin
    Delete(I);
    Insert(I, Result);
  end
  else
    Add(Result);
end;

function PsdDescNew(const AClassId: string; const AName: string): TPsdDescNode;
begin
  Result := TPsdDescNode.Create('', 'Objc');
  Result.ClassId := AClassId;
  Result.Name := AName;
end;

(* ====================================================================== *)
(* reading                                                                 *)
(* ====================================================================== *)

type
  EPdBad = class(Exception);

  TPdIn = record
    D: TBytes;
    P, E: Integer;
    Depth: Integer;
  end;

procedure Need(var R: TPdIn; N: Int64);
begin
  if (N < 0) or (R.P + N > R.E) then raise EPdBad.Create('descriptor truncated');
end;

function RU32(var R: TPdIn): Cardinal;
begin
  Need(R, 4);
  Result := PdU32(R.D, R.P);
  Inc(R.P, 4);
end;

function RF64(var R: TPdIn): Double;
begin
  Need(R, 8);
  Result := PdF64(R.D, R.P);
  Inc(R.P, 8);
end;

function RKey4(var R: TPdIn): string;
begin
  Need(R, 4);
  Result := PdKey(R.D, R.P);
  Inc(R.P, 4);
end;

(* id: u32 length (0 = 4 characters) *)
function RId(var R: TPdIn): string;
var
  N: Cardinal;
  I: Integer;
begin
  N := RU32(R);
  if N = 0 then N := 4;
  if N > 1024 then raise EPdBad.Create('descriptor id too long');
  Need(R, N);
  SetLength(Result, N);
  for I := 1 to Integer(N) do Result[I] := Chr(R.D[R.P + I - 1]);
  Inc(R.P, N);
end;

function RUni(var R: TPdIn): string;
var
  N: Cardinal;
  I: Integer;
  U: UnicodeString;
begin
  N := RU32(R);
  if N > 1000000 then raise EPdBad.Create('descriptor text too long');
  Need(R, Int64(N) * 2);
  SetLength(U, N);
  for I := 1 to Integer(N) do U[I] := WideChar(PdU16(R.D, R.P + (I - 1) * 2));
  Inc(R.P, N * 2);
  Result := string(U);
end;

function RBlob(var R: TPdIn): TBytes;
var
  N: Cardinal;
begin
  N := RU32(R);
  Need(R, N);
  Result := Copy(R.D, R.P, N);
  Inc(R.P, N);
end;

procedure ReadDescBody(var R: TPdIn; Node: TPsdDescNode); forward;

procedure ReadValue(var R: TPdIn; Node: TPsdDescNode);
var
  I, N: Integer;
  C: Cardinal;
  Start: Integer;
  Sub: TPsdDescNode;
  T: string;
begin
  T := Node.Typ;
  if (T = 'Objc') or (T = 'GlbO') then ReadDescBody(R, Node)
  else if T = 'VlLs' then
  begin
    C := RU32(R);
    if C > 10000000 then raise EPdBad.Create('descriptor list too long');
    for I := 0 to Integer(C) - 1 do
    begin
      Sub := TPsdDescNode.Create('', RKey4(R));
      Node.Add(Sub);
      ReadValue(R, Sub);
    end;
  end
  else if T = 'doub' then Node.DblVal := RF64(R)
  else if T = 'UntF' then
  begin
    Node.Units := RKey4(R);
    Node.DblVal := RF64(R);
  end
  else if T = 'UnFl' then
  begin
    Node.Units := RKey4(R);
    C := RU32(R);
    if C > 10000000 then raise EPdBad.Create('descriptor list too long');
    SetLength(Node.Doubles, C);
    for I := 0 to Integer(C) - 1 do Node.Doubles[I] := RF64(R);
  end
  else if T = 'TEXT' then Node.Str := RUni(R)
  (* ---- smartui: an object array ('ObAr', a custom warp's 'meshPoints'):
     u32 version 16, the class (name, id), u32 count, then per member its
     key, 'UnFl', units, u32 count, f64s. Read as a node of 'UnFl'
     members (IntVal = the version). ---- *)
  else if T = 'ObAr' then
  begin
    Node.IntVal := RU32(R);
    Node.Name := RUni(R);
    Node.ClassId := RId(R);
    C := RU32(R);
    if C > 100000 then raise EPdBad.Create('descriptor object array too long');
    for I := 0 to Integer(C) - 1 do
    begin
      T := RId(R); (* the member key, then its type: in this order *)
      Sub := TPsdDescNode.Create(T, RKey4(R));
      Node.Add(Sub);
      ReadValue(R, Sub);
    end;
  end
  (* ---- end smartui ---- *)
  else if T = 'enum' then
  begin
    Node.EnumType := RId(R);
    Node.Str := RId(R);
  end
  else if T = 'long' then Node.IntVal := Integer(RU32(R))
  else if T = 'comp' then
  begin
    Node.IntVal := Int64(RU32(R)) shl 32;
    Node.IntVal := Node.IntVal or RU32(R);
  end
  else if T = 'bool' then
  begin
    Need(R, 1);
    Node.IntVal := Ord(R.D[R.P] <> 0);
    Inc(R.P);
  end
  else if (T = 'type') or (T = 'GlbC') then
  begin
    Node.Name := RUni(R);
    Node.ClassId := RId(R);
  end
  else if (T = 'alis') or (T = 'tdta') or (T = 'Pth ') then Node.Raw := RBlob(R)
  else if T = 'obj ' then
  begin
    (* a reference: kept as raw bytes *)
    Start := R.P;
    C := RU32(R);
    if C > 1000 then raise EPdBad.Create('descriptor reference too long');
    for I := 0 to Integer(C) - 1 do
    begin
      T := RKey4(R);
      if T = 'prop' then begin RUni(R); RId(R); RId(R); end
      else if T = 'Clss' then begin RUni(R); RId(R); end
      else if T = 'Enmr' then begin RUni(R); RId(R); RId(R); RId(R); end
      else if T = 'rele' then begin RUni(R); RId(R); RU32(R); end
      else if (T = 'Idnt') or (T = 'indx') then RU32(R)
      else if T = 'name' then begin RUni(R); RId(R); RUni(R); end
      else raise EPdBad.Create('unknown reference form');
    end;
    N := R.P - Start;
    Node.Raw := Copy(R.D, Start, N);
  end
  else
    raise EPdBad.Create('unknown descriptor type ' + T);
end;

procedure ReadDescBody(var R: TPdIn; Node: TPsdDescNode);
var
  C: Cardinal;
  I: Integer;
  K: string;
  Sub: TPsdDescNode;
begin
  Inc(R.Depth);
  if R.Depth > 64 then raise EPdBad.Create('descriptor nested too deeply');
  Node.Name := RUni(R);
  Node.ClassId := RId(R);
  C := RU32(R);
  if C > 1000000 then raise EPdBad.Create('descriptor too long');
  for I := 0 to Integer(C) - 1 do
  begin
    K := RId(R);
    Sub := TPsdDescNode.Create(K, RKey4(R));
    Node.Add(Sub);
    ReadValue(R, Sub);
  end;
  Dec(R.Depth);
end;

function PsdDescParse(const D: TBytes; Ofs, Len: Integer; out Used: Integer): TPsdDescNode;
var
  R: TPdIn;
begin
  Used := 0;
  Result := nil;
  if (Ofs < 0) or (Len <= 0) or (Ofs + Len > Length(D)) then Exit;
  R.D := D;
  R.P := Ofs;
  R.E := Ofs + Len;
  R.Depth := 0;
  Result := TPsdDescNode.Create('', 'Objc');
  try
    ReadDescBody(R, Result);
    Used := R.P - Ofs;
  except
    on E: Exception do
      FreeAndNil(Result);
  end;
end;

(* ====================================================================== *)
(* writing                                                                 *)
(* ====================================================================== *)

procedure WId(var O: TPdOut; const S: string);
var
  I: Integer;
begin
  if Length(S) = 4 then
  begin
    PdW32(O, 0);
    PdWKey(O, S);
  end
  else
  begin
    PdW32(O, Length(S));
    for I := 1 to Length(S) do PdW8(O, Ord(S[I]));
  end;
end;

procedure WDescBody(var O: TPdOut; Node: TPsdDescNode); forward;

procedure WValue(var O: TPdOut; Node: TPsdDescNode);
var
  I: Integer;
  T: string;
begin
  T := Node.Typ;
  if (T = 'Objc') or (T = 'GlbO') then WDescBody(O, Node)
  else if T = 'VlLs' then
  begin
    PdW32(O, Node.Count);
    for I := 0 to Node.Count - 1 do
    begin
      PdWKey(O, Node[I].Typ);
      WValue(O, Node[I]);
    end;
  end
  else if T = 'doub' then PdWF64(O, Node.DblVal)
  else if T = 'UntF' then
  begin
    PdWKey(O, Node.Units);
    PdWF64(O, Node.DblVal);
  end
  else if T = 'UnFl' then
  begin
    PdWKey(O, Node.Units);
    PdW32(O, Length(Node.Doubles));
    for I := 0 to High(Node.Doubles) do PdWF64(O, Node.Doubles[I]);
  end
  else if T = 'TEXT' then PdWUni(O, Node.Str)
  (* ---- smartui: an object array ---- *)
  else if T = 'ObAr' then
  begin
    if Node.IntVal = 0 then PdW32(O, 16) else PdW32(O, Cardinal(Node.IntVal));
    PdWUni(O, Node.Name);
    WId(O, Node.ClassId);
    PdW32(O, Node.Count);
    for I := 0 to Node.Count - 1 do
    begin
      WId(O, Node[I].Key);
      PdWKey(O, Node[I].Typ);
      WValue(O, Node[I]);
    end;
  end
  (* ---- end smartui ---- *)
  else if T = 'enum' then
  begin
    WId(O, Node.EnumType);
    WId(O, Node.Str);
  end
  else if T = 'long' then PdW32(O, Cardinal(Integer(Node.IntVal)))
  else if T = 'comp' then PdW64(O, Node.IntVal)
  else if T = 'bool' then PdW8(O, Ord(Node.IntVal <> 0))
  else if (T = 'type') or (T = 'GlbC') then
  begin
    PdWUni(O, Node.Name);
    WId(O, Node.ClassId);
  end
  else if (T = 'alis') or (T = 'tdta') or (T = 'Pth ') then
  begin
    PdW32(O, Length(Node.Raw));
    PdWBytes(O, Node.Raw);
  end
  else if T = 'obj ' then PdWBytes(O, Node.Raw);
end;

procedure WDescBody(var O: TPdOut; Node: TPsdDescNode);
var
  I: Integer;
begin
  PdWUni(O, Node.Name);
  WId(O, Node.ClassId);
  PdW32(O, Node.Count);
  for I := 0 to Node.Count - 1 do
  begin
    WId(O, Node[I].Key);
    PdWKey(O, Node[I].Typ);
    WValue(O, Node[I]);
  end;
end;

function PsdDescWrite(Node: TPsdDescNode): TBytes;
var
  O: TPdOut;
begin
  O.B := nil;
  O.N := 0;
  WDescBody(O, Node);
  Result := PdDone(O);
end;

(* ====================================================================== *)
(* the second tree: TPsdDesc                                               *)
(* ====================================================================== *)

{ ---- reading ---- }

type
  TDkRd = record
    D: TBytes;
    P, Lim: Integer;
  end;

procedure DkBad;
begin
  raise EPsdDesc.Create('PSD: damaged descriptor');
end;

procedure DkNeed(var R: TDkRd; N: Integer);
begin
  if (N < 0) or (R.P + N > R.Lim) then DkBad;
end;

function DkRU8(var R: TDkRd): Integer;
begin
  DkNeed(R, 1);
  Result := R.D[R.P];
  Inc(R.P);
end;

function DkRU32(var R: TDkRd): Cardinal;
begin
  DkNeed(R, 4);
  Result := (Cardinal(R.D[R.P]) shl 24) or (Cardinal(R.D[R.P + 1]) shl 16) or
    (Cardinal(R.D[R.P + 2]) shl 8) or Cardinal(R.D[R.P + 3]);
  Inc(R.P, 4);
end;

function DkRKey4(var R: TDkRd): string;
var
  I: Integer;
begin
  DkNeed(R, 4);
  Result := '';
  for I := 0 to 3 do Result := Result + Char(R.D[R.P + I]);
  Inc(R.P, 4);
end;

function DkRId(var R: TDkRd; out IsLong: Boolean): string;
var
  N: Cardinal;
  I: Integer;
begin
  N := DkRU32(R);
  IsLong := N <> 0;
  if N = 0 then
  begin
    Result := DkRKey4(R);
    Exit;
  end;
  if N > 65536 then DkBad;
  DkNeed(R, N);
  Result := '';
  for I := 0 to Integer(N) - 1 do Result := Result + Char(R.D[R.P + I]);
  Inc(R.P, N);
end;

function DkRUni(var R: TDkRd): UnicodeString;
var
  N: Cardinal;
  I, W: Integer;
begin
  N := DkRU32(R);
  if N > 1 shl 24 then DkBad;
  DkNeed(R, Int64(N) * 2);
  SetLength(Result, N);
  for I := 1 to Integer(N) do
  begin
    W := (R.D[R.P] shl 8) or R.D[R.P + 1];
    Result[I] := WideChar(W);
    Inc(R.P, 2);
  end;
end;

function DkRF64(var R: TDkRd): Double;
var
  B: array[0..7] of Byte;
  I: Integer;
begin
  DkNeed(R, 8);
  for I := 0 to 7 do B[7 - I] := R.D[R.P + I];
  Inc(R.P, 8);
  Move(B, Result, 8);
end;

function DkRRaw(var R: TDkRd): TBytes;
var
  N: Cardinal;
begin
  N := DkRU32(R);
  DkNeed(R, N);
  Result := Copy(R.D, R.P, N);
  Inc(R.P, N);
end;

function DkReadValue(var R: TDkRd; const T: string): TPsdDesc; forward;

procedure DkReadObject(var R: TDkRd; O: TPsdDesc);
var
  N, I: Integer;
  K, T: string;
  L: Boolean;
  V: TPsdDesc;
begin
  O.Name := DkRUni(R);
  O.ClassId := DkRId(R, L);
  O.ClassLong := L;
  N := Integer(DkRU32(R));
  if (N < 0) or (N > 100000) then DkBad;
  for I := 0 to N - 1 do
  begin
    K := DkRId(R, L);
    T := DkRKey4(R);
    V := DkReadValue(R, T);
    V.Key := K;
    V.KeyLong := L;
    O.Add(V);
  end;
end;

(* a reference ('obj '): kept as raw bytes, measured by walking it *)
procedure DkSkipRef(var R: TDkRd);
var
  N, I: Integer;
  T: string;
  L: Boolean;
begin
  N := Integer(DkRU32(R));
  if (N < 0) or (N > 10000) then DkBad;
  for I := 0 to N - 1 do
  begin
    T := DkRKey4(R);
    if T = 'prop' then
    begin
      DkRUni(R); DkRId(R, L); DkRId(R, L);
    end
    else if T = 'Clss' then
    begin
      DkRUni(R); DkRId(R, L);
    end
    else if T = 'Enmr' then
    begin
      DkRUni(R); DkRId(R, L); DkRId(R, L); DkRId(R, L);
    end
    else if T = 'rele' then
    begin
      DkRUni(R); DkRId(R, L); DkRU32(R);
    end
    else if T = 'Idnt' then DkRU32(R)
    else if T = 'indx' then DkRU32(R)
    else if T = 'name' then
    begin
      DkRUni(R); DkRId(R, L); DkRUni(R);
    end
    else DkBad;
  end;
end;

function DkReadValue(var R: TDkRd; const T: string): TPsdDesc;
var
  N, I, Start: Integer;
  V: TPsdDesc;
  L: Boolean;
  Hi, Lo: Cardinal;
begin
  Result := nil;
  try
    if (T = 'Objc') or (T = 'GlbO') then
    begin
      Result := TPsdDesc.Create(dkObject, T);
      DkReadObject(R, Result);
    end
    else if T = 'VlLs' then
    begin
      Result := TPsdDesc.Create(dkList, T);
      N := Integer(DkRU32(R));
      if (N < 0) or (N > 1000000) then DkBad;
      for I := 0 to N - 1 do
      begin
        V := DkReadValue(R, DkRKey4(R));
        Result.Add(V);
      end;
    end
    else if T = 'doub' then
    begin
      Result := TPsdDesc.Create(dkDouble, T);
      Result.Num := DkRF64(R);
    end
    else if T = 'UntF' then
    begin
      Result := TPsdDesc.Create(dkUnitFloat, T);
      Result.ClassId := DkRKey4(R);
      Result.Num := DkRF64(R);
    end
    else if T = 'UnFl' then
    begin
      Result := TPsdDesc.Create(dkUnitFloats, T);
      Result.ClassId := DkRKey4(R);
      N := Integer(DkRU32(R));
      if (N < 0) or (N > 1000000) then DkBad;
      SetLength(Result.Nums, N);
      for I := 0 to N - 1 do Result.Nums[I] := DkRF64(R);
    end
    else if T = 'TEXT' then
    begin
      Result := TPsdDesc.Create(dkText, T);
      Result.Name := DkRUni(R);
    end
    else if T = 'enum' then
    begin
      Result := TPsdDesc.Create(dkEnum, T);
      Result.ClassId := DkRId(R, L);
      Result.ClassLong := L;
      Result.EnumVal := DkRId(R, L);
      Result.EnumLong := L;
    end
    else if T = 'long' then
    begin
      Result := TPsdDesc.Create(dkLong, T);
      Result.Int := Integer(DkRU32(R));
    end
    else if T = 'comp' then
    begin
      Result := TPsdDesc.Create(dkLargeInt, T);
      Hi := DkRU32(R);
      Lo := DkRU32(R);
      Result.Int := Int64((UInt64(Hi) shl 32) or Lo);
    end
    else if T = 'bool' then
    begin
      Result := TPsdDesc.Create(dkBool, T);
      Result.Bool := DkRU8(R) <> 0;
    end
    else if (T = 'type') or (T = 'GlbC') then
    begin
      Result := TPsdDesc.Create(dkClass, T);
      Result.Name := DkRUni(R);
      Result.ClassId := DkRId(R, L);
      Result.ClassLong := L;
    end
    else if (T = 'alis') or (T = 'tdta') or (T = 'Pth ') then
    begin
      Result := TPsdDesc.Create(dkRawLen, T);
      Result.Raw := DkRRaw(R);
    end
    else if T = 'obj ' then
    begin
      Result := TPsdDesc.Create(dkReference, T);
      Start := R.P;
      DkSkipRef(R);
      Result.Raw := Copy(R.D, Start, R.P - Start);
    end
    else DkBad;
  except
    Result.Free;
    raise;
  end;
end;

function PsdReadDescriptor(const D: TBytes; var P: Integer; Lim: Integer): TPsdDesc;
var
  R: TDkRd;
begin
  R.D := D;
  R.P := P;
  R.Lim := Lim;
  if R.Lim > Length(D) then R.Lim := Length(D);
  Result := TPsdDesc.Create(dkObject, 'Objc');
  try
    DkReadObject(R, Result);
  except
    Result.Free;
    raise;
  end;
  P := R.P;
end;

{ ---- writing ---- }





procedure DkWId(var W: TPdOut; const K: string; IsLong: Boolean);
var
  I: Integer;
begin
  if (Length(K) = 4) and not IsLong then
  begin
    PdW32(W, 0);
    PdWKey(W, K);
    Exit;
  end;
  PdW32(W, Length(K));
  for I := 1 to Length(K) do PdW8(W, Ord(K[I]));
end;

procedure DkWUni(var W: TPdOut; const S: UnicodeString);
var
  I: Integer;
begin
  PdW32(W, Length(S));
  for I := 1 to Length(S) do
  begin
    PdW8(W, Ord(S[I]) shr 8);
    PdW8(W, Ord(S[I]));
  end;
end;



procedure DkWriteValue(var W: TPdOut; V: TPsdDesc); forward;

procedure DkWriteObject(var W: TPdOut; O: TPsdDesc);
var
  I: Integer;
begin
  DkWUni(W, O.Name);
  DkWId(W, O.ClassId, O.ClassLong);
  PdW32(W, O.Count);
  for I := 0 to O.Count - 1 do
  begin
    DkWId(W, O[I].Key, O[I].KeyLong);
    PdWKey(W, O[I].OSType);
    DkWriteValue(W, O[I]);
  end;
end;

procedure DkWriteValue(var W: TPdOut; V: TPsdDesc);
var
  I: Integer;
begin
  case V.Kind of
    dkObject: DkWriteObject(W, V);
    dkList:
      begin
        PdW32(W, V.Count);
        for I := 0 to V.Count - 1 do
        begin
          PdWKey(W, V[I].OSType);
          DkWriteValue(W, V[I]);
        end;
      end;
    dkDouble: PdWF64(W, V.Num);
    dkUnitFloat:
      begin
        PdWKey(W, V.ClassId);
        PdWF64(W, V.Num);
      end;
    dkUnitFloats:
      begin
        PdWKey(W, V.ClassId);
        PdW32(W, Length(V.Nums));
        for I := 0 to High(V.Nums) do PdWF64(W, V.Nums[I]);
      end;
    dkText: DkWUni(W, V.Name);
    dkEnum:
      begin
        DkWId(W, V.ClassId, V.ClassLong);
        DkWId(W, V.EnumVal, V.EnumLong);
      end;
    dkLong: PdW32(W, Cardinal(V.Int));
    dkLargeInt:
      begin
        PdW32(W, Cardinal(UInt64(V.Int) shr 32));
        PdW32(W, Cardinal(UInt64(V.Int) and $FFFFFFFF));
      end;
    dkBool: PdW8(W, Ord(V.Bool));
    dkClass:
      begin
        DkWUni(W, V.Name);
        DkWId(W, V.ClassId, V.ClassLong);
      end;
    dkRawLen:
      begin
        PdW32(W, Length(V.Raw));
        PdWBytes(W, V.Raw);
      end;
    dkReference: PdWBytes(W, V.Raw);
  end;
end;

function PsdWriteDescriptor(Desc: TPsdDesc): TBytes;
var
  W: TPdOut;
begin
  W.B := nil;
  W.N := 0;
  DkWriteObject(W, Desc);
  Result := Copy(W.B, 0, W.N);
end;

function NewPsdObject(const AClass: string): TPsdDesc;
begin
  Result := TPsdDesc.Create(dkObject, 'Objc');
  Result.ClassId := AClass;
  Result.ClassLong := Length(AClass) <> 4;
end;

function NewPsdListObject(const AClass: string): TPsdDesc;
begin
  Result := NewPsdObject(AClass);
end;

{ TPsdDesc }

constructor TPsdDesc.Create(AKind: TPsdDescKind; const AType: string);
begin
  inherited Create;
  Kind := AKind;
  OSType := AType;
  FItems := TObjectList.Create(True);
end;

destructor TPsdDesc.Destroy;
begin
  FItems.Free;
  inherited;
end;

function TPsdDesc.Clone: TPsdDesc;
var
  I: Integer;
begin
  Result := TPsdDesc.Create(Kind, OSType);
  Result.Key := Key;
  Result.KeyLong := KeyLong;
  Result.Name := Name;
  Result.ClassId := ClassId;
  Result.ClassLong := ClassLong;
  Result.EnumVal := EnumVal;
  Result.EnumLong := EnumLong;
  Result.Num := Num;
  Result.Int := Int;
  Result.Bool := Bool;
  Result.Nums := Copy(Nums, 0, Length(Nums));
  Result.Raw := Copy(Raw, 0, Length(Raw));
  for I := 0 to Count - 1 do Result.Add(Items[I].Clone);
end;

function TPsdDesc.GetItem(I: Integer): TPsdDesc;
begin
  Result := TPsdDesc(FItems[I]);
end;

function TPsdDesc.Count: Integer;
begin
  Result := FItems.Count;
end;

procedure TPsdDesc.Add(D: TPsdDesc);
begin
  FItems.Add(D);
end;

procedure TPsdDesc.Delete(I: Integer);
begin
  FItems.Delete(I);
end;

function TPsdDesc.IndexOf(const AKey: string): Integer;
var
  I: Integer;
begin
  for I := 0 to Count - 1 do
    if Items[I].Key = AKey then
    begin
      Result := I;
      Exit;
    end;
  Result := -1;
end;

function TPsdDesc.Find(const AKey: string): TPsdDesc;
var
  I: Integer;
begin
  I := IndexOf(AKey);
  if I < 0 then Result := nil else Result := Items[I];
end;

function TPsdDesc.GetBool(const AKey: string; Def: Boolean): Boolean;
var
  V: TPsdDesc;
begin
  V := Find(AKey);
  if (V <> nil) and (V.Kind = dkBool) then Result := V.Bool else Result := Def;
end;

function TPsdDesc.GetNum(const AKey: string; Def: Double): Double;
var
  V: TPsdDesc;
begin
  V := Find(AKey);
  Result := Def;
  if V = nil then Exit;
  case V.Kind of
    dkDouble, dkUnitFloat: Result := V.Num;
    dkLong, dkLargeInt: Result := V.Int;
  end;
end;

function TPsdDesc.GetUnit(const AKey: string): string;
var
  V: TPsdDesc;
begin
  V := Find(AKey);
  if (V <> nil) and (V.Kind = dkUnitFloat) then Result := V.ClassId else Result := '';
end;

function TPsdDesc.GetEnum(const AKey: string; const Def: string): string;
var
  V: TPsdDesc;
begin
  V := Find(AKey);
  if (V <> nil) and (V.Kind = dkEnum) then Result := V.EnumVal else Result := Def;
end;

function TPsdDesc.GetText(const AKey: string; const Def: UnicodeString): UnicodeString;
var
  V: TPsdDesc;
begin
  V := Find(AKey);
  if (V <> nil) and (V.Kind = dkText) then Result := V.Name else Result := Def;
end;

function TPsdDesc.GetObj(const AKey: string): TPsdDesc;
begin
  Result := Find(AKey);
  if (Result <> nil) and (Result.Kind <> dkObject) then Result := nil;
end;

function TPsdDesc.GetList(const AKey: string): TPsdDesc;
begin
  Result := Find(AKey);
  if (Result <> nil) and (Result.Kind <> dkList) then Result := nil;
end;

function TPsdDesc.Ensure(const AKey: string; AKind: TPsdDescKind; const AType: string): TPsdDesc;
var
  I: Integer;
begin
  I := IndexOf(AKey);
  if (I >= 0) and (Items[I].Kind = AKind) and (Items[I].OSType = AType) then
  begin
    Result := Items[I];
    Exit;
  end;
  Result := TPsdDesc.Create(AKind, AType);
  Result.Key := AKey;
  Result.KeyLong := Length(AKey) <> 4;
  if I >= 0 then
  begin
    Result.KeyLong := Items[I].KeyLong;
    FItems.Delete(I);
    FItems.Insert(I, Result);
  end
  else
    FItems.Add(Result);
end;

procedure TPsdDesc.SetBool(const AKey: string; V: Boolean);
begin
  Ensure(AKey, dkBool, 'bool').Bool := V;
end;

procedure TPsdDesc.SetDouble(const AKey: string; V: Double);
begin
  Ensure(AKey, dkDouble, 'doub').Num := V;
end;

procedure TPsdDesc.SetUnit(const AKey, AUnit: string; V: Double);
var
  D: TPsdDesc;
begin
  D := Ensure(AKey, dkUnitFloat, 'UntF');
  D.ClassId := AUnit;
  D.Num := V;
end;

procedure TPsdDesc.SetLong(const AKey: string; V: Integer);
begin
  Ensure(AKey, dkLong, 'long').Int := V;
end;

procedure TPsdDesc.SetEnum(const AKey, AType, AValue: string);
var
  D: TPsdDesc;
begin
  D := Ensure(AKey, dkEnum, 'enum');
  if D.ClassId <> AType then
  begin
    D.ClassId := AType;
    D.ClassLong := Length(AType) <> 4;
  end;
  if D.EnumVal <> AValue then
  begin
    D.EnumVal := AValue;
    D.EnumLong := Length(AValue) <> 4;
  end;
end;

procedure TPsdDesc.SetText(const AKey: string; const V: UnicodeString);
begin
  Ensure(AKey, dkText, 'TEXT').Name := V;
end;

function TPsdDesc.SetObj(const AKey, AClass: string): TPsdDesc;
var
  I: Integer;
begin
  Result := NewPsdObject(AClass);
  Result.Key := AKey;
  Result.KeyLong := Length(AKey) <> 4;
  I := IndexOf(AKey);
  if I >= 0 then
  begin
    Result.KeyLong := Items[I].KeyLong;
    FItems.Delete(I);
    FItems.Insert(I, Result);
  end
  else
    FItems.Add(Result);
end;

function TPsdDesc.SetList(const AKey: string): TPsdDesc;
var
  I: Integer;
begin
  Result := TPsdDesc.Create(dkList, 'VlLs');
  Result.Key := AKey;
  Result.KeyLong := Length(AKey) <> 4;
  I := IndexOf(AKey);
  if I >= 0 then
  begin
    Result.KeyLong := Items[I].KeyLong;
    FItems.Delete(I);
    FItems.Insert(I, Result);
  end
  else
    FItems.Add(Result);
end;

procedure TPsdDesc.Remove(const AKey: string);
var
  I: Integer;
begin
  I := IndexOf(AKey);
  if I >= 0 then FItems.Delete(I);
end;

end.
