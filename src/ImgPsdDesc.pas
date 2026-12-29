unit ImgPsdDesc;

(*
  FMXPaint - Photoshop "action descriptors" (the structured data of layer
  effects 'lfx2' / 'lmfx', fill layers, text...), read into a tree and
  written back.

  A descriptor (an object) is: unicode class name, class id, item count,
  then per item: key, 4-byte type, value. Ids and keys are written as a
  length followed by that many bytes, or a 0 length followed by a 4-byte
  code. Value types handled:
    'Objc' / 'GlbO' object, 'VlLs' list, 'doub' double, 'UntF' unit +
    double, 'UnFl' unit + doubles, 'TEXT' unicode string, 'enum' type id
    + value id, 'long' i32, 'comp' i64, 'bool', 'type' / 'GlbC' class,
    'alis' / 'tdta' / 'Pth ' raw bytes with a length, 'obj ' reference.
  Every item keeps how its key was spelled, so an unchanged tree writes
  back byte for byte.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Contnrs;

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

{ ---- reading ---- }

type
  TRd = record
    D: TBytes;
    P, Lim: Integer;
  end;

procedure Bad;
begin
  raise EPsdDesc.Create('PSD: damaged descriptor');
end;

procedure Need(var R: TRd; N: Integer);
begin
  if (N < 0) or (R.P + N > R.Lim) then Bad;
end;

function RU8(var R: TRd): Integer;
begin
  Need(R, 1);
  Result := R.D[R.P];
  Inc(R.P);
end;

function RU32(var R: TRd): Cardinal;
begin
  Need(R, 4);
  Result := (Cardinal(R.D[R.P]) shl 24) or (Cardinal(R.D[R.P + 1]) shl 16) or
    (Cardinal(R.D[R.P + 2]) shl 8) or Cardinal(R.D[R.P + 3]);
  Inc(R.P, 4);
end;

function RKey4(var R: TRd): string;
var
  I: Integer;
begin
  Need(R, 4);
  Result := '';
  for I := 0 to 3 do Result := Result + Char(R.D[R.P + I]);
  Inc(R.P, 4);
end;

function RId(var R: TRd; out IsLong: Boolean): string;
var
  N: Cardinal;
  I: Integer;
begin
  N := RU32(R);
  IsLong := N <> 0;
  if N = 0 then
  begin
    Result := RKey4(R);
    Exit;
  end;
  if N > 65536 then Bad;
  Need(R, N);
  Result := '';
  for I := 0 to Integer(N) - 1 do Result := Result + Char(R.D[R.P + I]);
  Inc(R.P, N);
end;

function RUni(var R: TRd): UnicodeString;
var
  N: Cardinal;
  I, W: Integer;
begin
  N := RU32(R);
  if N > 1 shl 24 then Bad;
  Need(R, Int64(N) * 2);
  SetLength(Result, N);
  for I := 1 to Integer(N) do
  begin
    W := (R.D[R.P] shl 8) or R.D[R.P + 1];
    Result[I] := WideChar(W);
    Inc(R.P, 2);
  end;
end;

function RF64(var R: TRd): Double;
var
  B: array[0..7] of Byte;
  I: Integer;
begin
  Need(R, 8);
  for I := 0 to 7 do B[7 - I] := R.D[R.P + I];
  Inc(R.P, 8);
  Move(B, Result, 8);
end;

function RRawLen(var R: TRd): TBytes;
var
  N: Cardinal;
begin
  N := RU32(R);
  Need(R, N);
  Result := Copy(R.D, R.P, N);
  Inc(R.P, N);
end;

function ReadValue(var R: TRd; const T: string): TPsdDesc; forward;

procedure ReadObjectBody(var R: TRd; O: TPsdDesc);
var
  N, I: Integer;
  K, T: string;
  L: Boolean;
  V: TPsdDesc;
begin
  O.Name := RUni(R);
  O.ClassId := RId(R, L);
  O.ClassLong := L;
  N := Integer(RU32(R));
  if (N < 0) or (N > 100000) then Bad;
  for I := 0 to N - 1 do
  begin
    K := RId(R, L);
    T := RKey4(R);
    V := ReadValue(R, T);
    V.Key := K;
    V.KeyLong := L;
    O.Add(V);
  end;
end;

(* a reference ('obj '): kept as raw bytes, measured by walking it *)
procedure SkipReference(var R: TRd);
var
  N, I: Integer;
  T: string;
  L: Boolean;
begin
  N := Integer(RU32(R));
  if (N < 0) or (N > 10000) then Bad;
  for I := 0 to N - 1 do
  begin
    T := RKey4(R);
    if T = 'prop' then
    begin
      RUni(R); RId(R, L); RId(R, L);
    end
    else if T = 'Clss' then
    begin
      RUni(R); RId(R, L);
    end
    else if T = 'Enmr' then
    begin
      RUni(R); RId(R, L); RId(R, L); RId(R, L);
    end
    else if T = 'rele' then
    begin
      RUni(R); RId(R, L); RU32(R);
    end
    else if T = 'Idnt' then RU32(R)
    else if T = 'indx' then RU32(R)
    else if T = 'name' then
    begin
      RUni(R); RId(R, L); RUni(R);
    end
    else Bad;
  end;
end;

function ReadValue(var R: TRd; const T: string): TPsdDesc;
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
      ReadObjectBody(R, Result);
    end
    else if T = 'VlLs' then
    begin
      Result := TPsdDesc.Create(dkList, T);
      N := Integer(RU32(R));
      if (N < 0) or (N > 1000000) then Bad;
      for I := 0 to N - 1 do
      begin
        V := ReadValue(R, RKey4(R));
        Result.Add(V);
      end;
    end
    else if T = 'doub' then
    begin
      Result := TPsdDesc.Create(dkDouble, T);
      Result.Num := RF64(R);
    end
    else if T = 'UntF' then
    begin
      Result := TPsdDesc.Create(dkUnitFloat, T);
      Result.ClassId := RKey4(R);
      Result.Num := RF64(R);
    end
    else if T = 'UnFl' then
    begin
      Result := TPsdDesc.Create(dkUnitFloats, T);
      Result.ClassId := RKey4(R);
      N := Integer(RU32(R));
      if (N < 0) or (N > 1000000) then Bad;
      SetLength(Result.Nums, N);
      for I := 0 to N - 1 do Result.Nums[I] := RF64(R);
    end
    else if T = 'TEXT' then
    begin
      Result := TPsdDesc.Create(dkText, T);
      Result.Name := RUni(R);
    end
    else if T = 'enum' then
    begin
      Result := TPsdDesc.Create(dkEnum, T);
      Result.ClassId := RId(R, L);
      Result.ClassLong := L;
      Result.EnumVal := RId(R, L);
      Result.EnumLong := L;
    end
    else if T = 'long' then
    begin
      Result := TPsdDesc.Create(dkLong, T);
      Result.Int := Integer(RU32(R));
    end
    else if T = 'comp' then
    begin
      Result := TPsdDesc.Create(dkLargeInt, T);
      Hi := RU32(R);
      Lo := RU32(R);
      Result.Int := Int64((UInt64(Hi) shl 32) or Lo);
    end
    else if T = 'bool' then
    begin
      Result := TPsdDesc.Create(dkBool, T);
      Result.Bool := RU8(R) <> 0;
    end
    else if (T = 'type') or (T = 'GlbC') then
    begin
      Result := TPsdDesc.Create(dkClass, T);
      Result.Name := RUni(R);
      Result.ClassId := RId(R, L);
      Result.ClassLong := L;
    end
    else if (T = 'alis') or (T = 'tdta') or (T = 'Pth ') then
    begin
      Result := TPsdDesc.Create(dkRawLen, T);
      Result.Raw := RRawLen(R);
    end
    else if T = 'obj ' then
    begin
      Result := TPsdDesc.Create(dkReference, T);
      Start := R.P;
      SkipReference(R);
      Result.Raw := Copy(R.D, Start, R.P - Start);
    end
    else Bad;
  except
    Result.Free;
    raise;
  end;
end;

function PsdReadDescriptor(const D: TBytes; var P: Integer; Lim: Integer): TPsdDesc;
var
  R: TRd;
begin
  R.D := D;
  R.P := P;
  R.Lim := Lim;
  if R.Lim > Length(D) then R.Lim := Length(D);
  Result := TPsdDesc.Create(dkObject, 'Objc');
  try
    ReadObjectBody(R, Result);
  except
    Result.Free;
    raise;
  end;
  P := R.P;
end;

{ ---- writing ---- }

type
  TWr = record
    B: TBytes;
    N: Integer;
  end;

procedure WByte(var W: TWr; V: Integer);
begin
  if W.N >= Length(W.B) then SetLength(W.B, Length(W.B) * 2 + 256);
  W.B[W.N] := V and $FF;
  Inc(W.N);
end;

procedure WU32(var W: TWr; V: Cardinal);
begin
  WByte(W, V shr 24);
  WByte(W, V shr 16);
  WByte(W, V shr 8);
  WByte(W, V);
end;

procedure WKey4(var W: TWr; const K: string);
var
  I: Integer;
begin
  for I := 1 to 4 do
    if I <= Length(K) then WByte(W, Ord(K[I])) else WByte(W, 32);
end;

procedure WId(var W: TWr; const K: string; IsLong: Boolean);
var
  I: Integer;
begin
  if (Length(K) = 4) and not IsLong then
  begin
    WU32(W, 0);
    WKey4(W, K);
    Exit;
  end;
  WU32(W, Length(K));
  for I := 1 to Length(K) do WByte(W, Ord(K[I]));
end;

procedure WUni(var W: TWr; const S: UnicodeString);
var
  I: Integer;
begin
  WU32(W, Length(S));
  for I := 1 to Length(S) do
  begin
    WByte(W, Ord(S[I]) shr 8);
    WByte(W, Ord(S[I]));
  end;
end;

procedure WF64(var W: TWr; V: Double);
var
  B: array[0..7] of Byte;
  I: Integer;
begin
  Move(V, B, 8);
  for I := 7 downto 0 do WByte(W, B[I]);
end;

procedure WBytes(var W: TWr; const B: TBytes);
var
  I: Integer;
begin
  for I := 0 to High(B) do WByte(W, B[I]);
end;

procedure WriteValue(var W: TWr; V: TPsdDesc); forward;

procedure WriteObjectBody(var W: TWr; O: TPsdDesc);
var
  I: Integer;
begin
  WUni(W, O.Name);
  WId(W, O.ClassId, O.ClassLong);
  WU32(W, O.Count);
  for I := 0 to O.Count - 1 do
  begin
    WId(W, O[I].Key, O[I].KeyLong);
    WKey4(W, O[I].OSType);
    WriteValue(W, O[I]);
  end;
end;

procedure WriteValue(var W: TWr; V: TPsdDesc);
var
  I: Integer;
begin
  case V.Kind of
    dkObject: WriteObjectBody(W, V);
    dkList:
      begin
        WU32(W, V.Count);
        for I := 0 to V.Count - 1 do
        begin
          WKey4(W, V[I].OSType);
          WriteValue(W, V[I]);
        end;
      end;
    dkDouble: WF64(W, V.Num);
    dkUnitFloat:
      begin
        WKey4(W, V.ClassId);
        WF64(W, V.Num);
      end;
    dkUnitFloats:
      begin
        WKey4(W, V.ClassId);
        WU32(W, Length(V.Nums));
        for I := 0 to High(V.Nums) do WF64(W, V.Nums[I]);
      end;
    dkText: WUni(W, V.Name);
    dkEnum:
      begin
        WId(W, V.ClassId, V.ClassLong);
        WId(W, V.EnumVal, V.EnumLong);
      end;
    dkLong: WU32(W, Cardinal(V.Int));
    dkLargeInt:
      begin
        WU32(W, Cardinal(UInt64(V.Int) shr 32));
        WU32(W, Cardinal(UInt64(V.Int) and $FFFFFFFF));
      end;
    dkBool: WByte(W, Ord(V.Bool));
    dkClass:
      begin
        WUni(W, V.Name);
        WId(W, V.ClassId, V.ClassLong);
      end;
    dkRawLen:
      begin
        WU32(W, Length(V.Raw));
        WBytes(W, V.Raw);
      end;
    dkReference: WBytes(W, V.Raw);
  end;
end;

function PsdWriteDescriptor(Desc: TPsdDesc): TBytes;
var
  W: TWr;
begin
  W.B := nil;
  W.N := 0;
  WriteObjectBody(W, Desc);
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
