unit ImgHeifOrient;

(*
  Reads the display transform of a HEIF/HEIC file's primary image: its
  coded size (ispe) and the transformative properties irot and imir, in the
  order they are associated with the item (ipma), which is the order a
  reader must apply them. clap (clean aperture) is only noted.

  Used when the pixels come from an operating-system decoder (Windows WIC),
  so FMXPaint knows how the picture must be turned whatever that decoder
  does. EXIF orientation inside a HEIF file is deliberately ignored:
  irot/imir are authoritative.

  irot: angle * 90 degrees anti-clockwise.
  imir: bit 0 = 0 mirrors top<->bottom, 1 mirrors left<->right (the meaning
  libheif, Apple and the current HEIF edition use).

  A small bounds-checked box walker: never raises on bad input, it returns
  False instead.
*)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

interface

uses
  SysUtils, ImgCore;

type
  THeifOpKind = (hoRotateCCW, hoMirror);

  THeifOp = record
    Kind: THeifOpKind;
    Value: Integer;   (* hoRotateCCW: quarter turns 1..3; hoMirror: 0 = top/bottom, 1 = left/right *)
  end;

  THeifOpArray = array of THeifOp;

  THeifTransform = record
    PrimaryItem: Cardinal;
    IspeW, IspeH: Integer;  (* coded size before transforms, 0 when absent *)
    HasClap: Boolean;
    Ops: THeifOpArray;      (* in application order *)
  end;

  THeifApplied = (haUnknown, haApplied, haNotApplied);

(* Parses the meta box of a HEIF file held in Data. *)
function ReadHeifTransform(const Data: TBytes; out T: THeifTransform): Boolean;

(* Net quarter turns (0..3) of all rotations, for the size test below. *)
function HeifQuarterTurns(const T: THeifTransform): Integer;

(* Did a decoder that produced a DecW x DecH picture already apply T?
   Decidable only when T turns the picture by 90/270 degrees and it is not
   square: then a portrait/landscape swap against ispe means "applied". *)
function HeifTransformApplied(const T: THeifTransform; DecW, DecH: Integer): THeifApplied;

(* Applies T's operations to R in order. *)
procedure ApplyHeifTransform(R: TRaster; const T: THeifTransform);

implementation

function U8(const D: TBytes; P: Int64; out V: Cardinal): Boolean;
begin
  Result := (P >= 0) and (P < Length(D));
  if Result then V := D[P] else V := 0;
end;

function U16(const D: TBytes; P: Int64; out V: Cardinal): Boolean;
begin
  Result := (P >= 0) and (P + 2 <= Length(D));
  if Result then V := (Cardinal(D[P]) shl 8) or D[P + 1] else V := 0;
end;

function U32(const D: TBytes; P: Int64; out V: Cardinal): Boolean;
begin
  Result := (P >= 0) and (P + 4 <= Length(D));
  if Result then
    V := (Cardinal(D[P]) shl 24) or (Cardinal(D[P + 1]) shl 16) or (Cardinal(D[P + 2]) shl 8) or D[P + 3]
  else
    V := 0;
end;

function TypeAt(const D: TBytes; P: Int64): string;
begin
  if (P < 0) or (P + 4 > Length(D)) then Exit('');
  Result := Char(D[P]) + Char(D[P + 1]) + Char(D[P + 2]) + Char(D[P + 3]);
end;

(* Box header at P inside [.., Limit): returns its type, the content start
   and the box end. False when the header does not fit. *)
function BoxAt(const D: TBytes; P, Limit: Int64; out BoxType: string;
  out Content, BoxEnd: Int64): Boolean;
var
  S32, Hi, Lo: Cardinal;
  Size: Int64;
begin
  Result := False;
  BoxType := '';
  Content := 0;
  BoxEnd := 0;
  if (P < 0) or (P + 8 > Limit) then Exit;
  if not U32(D, P, S32) then Exit;
  BoxType := TypeAt(D, P + 4);
  Content := P + 8;
  if S32 = 1 then
  begin
    if not U32(D, P + 8, Hi) or not U32(D, P + 12, Lo) then Exit;
    if Hi <> 0 then Exit;   (* > 4 GB boxes are not ours to walk *)
    Size := Lo;
    Content := P + 16;
  end
  else if S32 = 0 then
    Size := Limit - P
  else
    Size := S32;
  if (Size < Content - P) or (P + Size > Limit) then Exit;
  BoxEnd := P + Size;
  Result := True;
end;

(* finds the first child box of the given type in [P, Limit) *)
function FindBox(const D: TBytes; P, Limit: Int64; const Want: string;
  out Content, BoxEnd: Int64): Boolean;
var
  T: string;
  C, E: Int64;
  Guard: Integer;
begin
  Result := False;
  Content := 0;
  BoxEnd := 0;
  Guard := 0;
  while (P < Limit) and (Guard < 100000) do
  begin
    Inc(Guard);
    if not BoxAt(D, P, Limit, T, C, E) then Exit;
    if T = Want then
    begin
      Content := C;
      BoxEnd := E;
      Exit(True);
    end;
    P := E;
  end;
end;

procedure AddOp(var T: THeifTransform; K: THeifOpKind; V: Integer);
var
  N: Integer;
begin
  N := Length(T.Ops);
  SetLength(T.Ops, N + 1);
  T.Ops[N].Kind := K;
  T.Ops[N].Value := V;
end;

function ReadHeifTransform(const Data: TBytes; out T: THeifTransform): Boolean;
var
  MetaC, MetaE, C, E, IprpC, IprpE, IpcoC, IpcoE, IpmaC, IpmaE, P: Int64;
  Ver, Flags, V, EntryCount, ItemID, AssocCount, Idx: Cardinal;
  I, J, K, PropCount: Integer;
  PropStart, PropEnd: array of Int64;
  PropType: array of string;
  BT: string;
  PC, PE: Int64;
begin
  T.PrimaryItem := 0;
  T.IspeW := 0;
  T.IspeH := 0;
  T.HasClap := False;
  SetLength(T.Ops, 0);
  Result := False;
  try
    if not FindBox(Data, 0, Length(Data), 'meta', MetaC, MetaE) then Exit;
    Inc(MetaC, 4); (* FullBox version + flags *)
    (* primary item *)
    if not FindBox(Data, MetaC, MetaE, 'pitm', C, E) then Exit;
    if not U8(Data, C, Ver) then Exit;
    if Ver = 0 then
    begin
      if not U16(Data, C + 4, V) then Exit;
    end
    else if not U32(Data, C + 4, V) then Exit;
    T.PrimaryItem := V;
    (* property container and associations *)
    if not FindBox(Data, MetaC, MetaE, 'iprp', IprpC, IprpE) then Exit;
    if not FindBox(Data, IprpC, IprpE, 'ipco', IpcoC, IpcoE) then Exit;
    PropCount := 0;
    P := IpcoC;
    while (P < IpcoE) and (PropCount < 65535) do
    begin
      if not BoxAt(Data, P, IpcoE, BT, PC, PE) then Break;
      SetLength(PropStart, PropCount + 1);
      SetLength(PropEnd, PropCount + 1);
      SetLength(PropType, PropCount + 1);
      PropStart[PropCount] := PC;
      PropEnd[PropCount] := PE;
      PropType[PropCount] := BT;
      Inc(PropCount);
      P := PE;
    end;
    (* several ipma boxes are allowed; walk them all *)
    P := IprpC;
    while P < IprpE do
    begin
      if not FindBox(Data, P, IprpE, 'ipma', IpmaC, IpmaE) then Break;
      P := IpmaE;
      if not U8(Data, IpmaC, Ver) then Exit;
      if not U32(Data, IpmaC, Flags) then Exit;
      Flags := Flags and $FFFFFF;
      C := IpmaC + 4;
      if not U32(Data, C, EntryCount) then Exit;
      Inc(C, 4);
      for I := 1 to Integer(EntryCount and $FFFFF) do
      begin
        if Ver < 1 then
        begin
          if not U16(Data, C, ItemID) then Exit;
          Inc(C, 2);
        end
        else
        begin
          if not U32(Data, C, ItemID) then Exit;
          Inc(C, 4);
        end;
        if not U8(Data, C, AssocCount) then Exit;
        Inc(C);
        for J := 1 to Integer(AssocCount) do
        begin
          if (Flags and 1) <> 0 then
          begin
            if not U16(Data, C, Idx) then Exit;
            Inc(C, 2);
            Idx := Idx and $7FFF;
          end
          else
          begin
            if not U8(Data, C, Idx) then Exit;
            Inc(C);
            Idx := Idx and $7F;
          end;
          if (ItemID <> T.PrimaryItem) or (Idx = 0) or (Integer(Idx) > PropCount) then Continue;
          K := Integer(Idx) - 1;
          if PropType[K] = 'ispe' then
          begin
            (* FullBox: version/flags, width, height *)
            if U32(Data, PropStart[K] + 4, V) then T.IspeW := Integer(V and $7FFFFFFF);
            if U32(Data, PropStart[K] + 8, V) then T.IspeH := Integer(V and $7FFFFFFF);
          end
          else if PropType[K] = 'irot' then
          begin
            if U8(Data, PropStart[K], V) and ((V and 3) <> 0) then AddOp(T, hoRotateCCW, V and 3);
          end
          else if PropType[K] = 'imir' then
          begin
            if U8(Data, PropStart[K], V) then AddOp(T, hoMirror, V and 1);
          end
          else if PropType[K] = 'clap' then
            T.HasClap := True;
        end;
      end;
    end;
    Result := T.PrimaryItem <> 0;
  except
    Result := False;
  end;
end;

function HeifQuarterTurns(const T: THeifTransform): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to High(T.Ops) do
    if T.Ops[I].Kind = hoRotateCCW then Result := (Result + T.Ops[I].Value) mod 4;
end;

function HeifTransformApplied(const T: THeifTransform; DecW, DecH: Integer): THeifApplied;
begin
  Result := haUnknown;
  if Length(T.Ops) = 0 then Exit(haApplied); (* nothing to do either way *)
  if (HeifQuarterTurns(T) and 1) = 0 then Exit;
  if (T.IspeW <= 0) or (T.IspeH <= 0) or (T.IspeW = T.IspeH) or (DecW = DecH) then Exit;
  (* compare orientation, not exact size: clap may have cropped *)
  if (DecW > DecH) = (T.IspeW > T.IspeH) then
    Result := haNotApplied
  else
    Result := haApplied;
end;

procedure ApplyHeifTransform(R: TRaster; const T: THeifTransform);
var
  I: Integer;
begin
  for I := 0 to High(T.Ops) do
    case T.Ops[I].Kind of
      hoRotateCCW:
        case T.Ops[I].Value of
          1: R.Rotate90CCW;
          2: R.Rotate180;
          3: R.Rotate90CW;
        end;
      hoMirror:
        if T.Ops[I].Value = 0 then R.FlipVertical else R.FlipHorizontal;
    end;
end;

end.
