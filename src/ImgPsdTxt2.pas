unit ImgPsdTxt2;

(*
  FMXPaint - text18: the document-level 'Txt2' block of a Photoshop file
  (the text engine's own data: one text object per type layer, addressed
  by the layer's TySh TextIndex), read and patched for the languages.

  Photoshop reads type from this block and trusts it over the TySh
  engine data (Patchy, docs/ps-compat.md and docs/txt2.md, MIT; Photoshop
  2026 probes): a language set only in the TySh does not reach
  Photoshop when the layer's object is in the block, and the languages
  the TySh has no number for (Chinese, Japanese, Estonian, Farsi, Thai,
  Korean...) exist only here, in the style sheets' /38 (the Adobe Text
  Engine's enumeration, ImgTextShape.TxsPsdTxt2LangTag).

  Syntax: the TySh engine data's PostScript-like syntax (<< /k v >>
  dictionaries, [ ] arrays, (\xfe\xff...) UTF-16BE strings, names,
  numbers, true / false); in the numbered format every key is a small
  integer and the body is a bare key / value sequence. Paths used here
  (Patchy's docs/txt2.md "Structure"):
    /0/5/0[]           the StyleSheetSet (entry /6: its style sheet)
    /1/1[i]            text object i: /0/0 its text (with a final CR),
                       /0/6/0[] its style runs (/1 the length, /0/0/6 the
                       run's sparse style sheet, /0/0/5 its parent
                       StyleSheetSet entry), /1/2 the cached layout
    /1/2               the document's default style sheet
  The old named format (Photoshop CS era: /DocumentObjects/TextObjects)
  is only counted.

  A run's language: its sheet's /38, else its parent sheet's, else the
  document default's, else 0. Tx2PatchLangs rewrites an object's runs for
  new languages (copies of a run's bytes, split where the language
  changes, the run length and /38 replaced or added in its sparse sheet),
  and empties the object's layout cache to [ ] (a stale cache is harmful,
  an empty one is read and rebuilt: Patchy's probes). Everything else
  keeps its bytes.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math;

type
  TTx2IntArray = array of Integer;
  TTx2StrArray = array of string;
  TTx2Kind = (t2Dict, t2Array, t2Scalar, t2String);
  TTx2Node = record
    Kind: TTx2Kind;
    Key: string;            (* a dictionary member's key, without the slash *)
    Parent, First, Last, Next, Count: Integer;
    VOfs, VEnd: Integer;    (* the value's bytes [VOfs, VEnd) *)
    Str: UnicodeString;     (* t2String: the decoded string *)
    Tok: string;            (* t2Scalar: the token *)
  end;
  TTx2NodeArray = array of TTx2Node;

  TTx2Block = class
  public
    Data: TBytes;
    Nodes: TTx2NodeArray;   (* node 0: the root dictionary *)
    NodeCount: Integer;
    Ok: Boolean;
    constructor Create(const D: TBytes; Ofs, Len: Integer);
    function Child(N: Integer; const Key: string): Integer;
    function Item(N, I: Integer): Integer;
    function IntOf(N: Integer; Def: Integer): Integer;
    (* True for the numbered format (Photoshop CC and later) *)
    function Numbered: Boolean;
    (* the text objects, -1 when the block cannot be read *)
    function ObjectCount: Integer;
    function ObjectNode(I: Integer): Integer;
    (* object I's text, the final CR removed and CR LF kept as they are *)
    function ObjectText(I: Integer; out S: UnicodeString): Boolean;
    (* object I's style runs: their lengths and languages (Txt2 numbers) *)
    function ObjectRuns(I: Integer; out Lens, Langs: TTx2IntArray): Boolean;
    function DefaultLang: Integer;
  end;

(* the block with object I's languages set: Tags holds one OpenType tag
   per character of the object's text (its final CR included; '' = none);
   a run keeps its language where the tag is that language's. Changed:
   any run was rewritten (the result is then the new block) *)
function Tx2PatchLangs(B: TTx2Block; I: Integer; const Tags: TTx2StrArray;
  out Changed: Boolean): TBytes;

implementation

uses
  ImgTextShape;

const
  MaxDepth = 200;

type
  TTx2Parser = record
    D: TBytes;
    P, E: Integer;
    Bad: Boolean;
  end;

function IsWs(B: Byte): Boolean;
begin
  Result := (B = 32) or (B = 9) or (B = 10) or (B = 13) or (B = 0) or (B = 12);
end;

procedure SkipWs(var R: TTx2Parser);
begin
  while (R.P < R.E) and IsWs(R.D[R.P]) do Inc(R.P);
end;

function AddNode(B: TTx2Block; Kind: TTx2Kind; Parent: Integer; const Key: string): Integer;
var
  N: Integer;
begin
  N := B.NodeCount;
  if N >= Length(B.Nodes) then SetLength(B.Nodes, N * 2 + 64);
  Inc(B.NodeCount);
  B.Nodes[N].Kind := Kind;
  B.Nodes[N].Key := Key;
  B.Nodes[N].Parent := Parent;
  B.Nodes[N].First := -1;
  B.Nodes[N].Last := -1;
  B.Nodes[N].Next := -1;
  B.Nodes[N].Count := 0;
  B.Nodes[N].Str := '';
  B.Nodes[N].Tok := '';
  B.Nodes[N].VOfs := 0;
  B.Nodes[N].VEnd := 0;
  if Parent >= 0 then
  begin
    if B.Nodes[Parent].First < 0 then B.Nodes[Parent].First := N
    else B.Nodes[B.Nodes[Parent].Last].Next := N;
    B.Nodes[Parent].Last := N;
    Inc(B.Nodes[Parent].Count);
  end;
  Result := N;
end;

(* a bare token (number, name, bool) starting at R.P *)
function ReadTok(var R: TTx2Parser): string;
var
  S, I: Integer;
begin
  S := R.P;
  if (R.P < R.E) and (R.D[R.P] = Ord('/')) then Inc(R.P);
  while (R.P < R.E) and not IsWs(R.D[R.P]) and not (R.D[R.P] in [Ord('('), Ord(')'), Ord('<'),
    Ord('>'), Ord('['), Ord(']'), Ord('/')]) do Inc(R.P);
  SetLength(Result, R.P - S);
  for I := 1 to R.P - S do Result[I] := Char(R.D[S + I - 1]);
end;

function ParseValue(B: TTx2Block; var R: TTx2Parser; Parent: Integer; const Key: string;
  Depth: Integer): Integer; forward;

procedure ParseMembers(B: TTx2Block; var R: TTx2Parser; N: Integer; Depth: Integer; Bare: Boolean);
var
  K: string;
begin
  while not R.Bad do
  begin
    SkipWs(R);
    if R.P >= R.E then
    begin
      if not Bare then R.Bad := True;
      Exit;
    end;
    if (not Bare) and (R.P + 1 < R.E) and (R.D[R.P] = Ord('>')) and (R.D[R.P + 1] = Ord('>')) then
    begin
      Inc(R.P, 2);
      Exit;
    end;
    if R.D[R.P] <> Ord('/') then
    begin
      R.Bad := True;
      Exit;
    end;
    K := ReadTok(R);
    Delete(K, 1, 1);
    SkipWs(R);
    if R.P >= R.E then
    begin
      R.Bad := True;
      Exit;
    end;
    ParseValue(B, R, N, K, Depth + 1);
  end;
end;

function ParseValue(B: TTx2Block; var R: TTx2Parser; Parent: Integer; const Key: string;
  Depth: Integer): Integer;
var
  N, S, Q, J: Integer;
  Raw: TBytes;
  U: UnicodeString;
  C: Byte;
begin
  Result := -1;
  if Depth > MaxDepth then
  begin
    R.Bad := True;
    Exit;
  end;
  SkipWs(R);
  if R.P >= R.E then
  begin
    R.Bad := True;
    Exit;
  end;
  S := R.P;
  C := R.D[R.P];
  if (C = Ord('<')) and (R.P + 1 < R.E) and (R.D[R.P + 1] = Ord('<')) then
  begin
    N := AddNode(B, t2Dict, Parent, Key);
    Inc(R.P, 2);
    ParseMembers(B, R, N, Depth, False);
  end
  else if C = Ord('[') then
  begin
    N := AddNode(B, t2Array, Parent, Key);
    Inc(R.P);
    while not R.Bad do
    begin
      SkipWs(R);
      if R.P >= R.E then
      begin
        R.Bad := True;
        Break;
      end;
      if R.D[R.P] = Ord(']') then
      begin
        Inc(R.P);
        Break;
      end;
      ParseValue(B, R, N, '', Depth + 1);
    end;
  end
  else if C = Ord('(') then
  begin
    N := AddNode(B, t2String, Parent, Key);
    Inc(R.P);
    SetLength(Raw, 0);
    Q := 0;
    while (R.P < R.E) and (R.D[R.P] <> Ord(')')) do
    begin
      if (R.D[R.P] = Ord('\')) and (R.P + 1 < R.E) then Inc(R.P);
      if Q >= Length(Raw) then SetLength(Raw, Q * 2 + 16);
      Raw[Q] := R.D[R.P];
      Inc(Q);
      Inc(R.P);
    end;
    if R.P >= R.E then R.Bad := True else Inc(R.P);
    if (Q >= 2) and (Raw[0] = $FE) and (Raw[1] = $FF) then
    begin
      SetLength(U, (Q - 2) div 2);
      for J := 1 to Length(U) do
        U[J] := WideChar(Raw[J * 2] shl 8 or Raw[J * 2 + 1]);
    end
    else
    begin
      SetLength(U, Q);
      for J := 1 to Q do U[J] := WideChar(Raw[J - 1]);
    end;
    B.Nodes[N].Str := U;
  end
  else if (C = Ord(')')) or (C = Ord('>')) or (C = Ord(']')) then
  begin
    R.Bad := True;
    Exit;
  end
  else
  begin
    N := AddNode(B, t2Scalar, Parent, Key);
    B.Nodes[N].Tok := ReadTok(R);
    if B.Nodes[N].Tok = '' then
    begin
      R.Bad := True;
      Exit;
    end;
  end;
  (* the value's span: from its first byte to after its last *)
  B.Nodes[N].VOfs := S;
  B.Nodes[N].VEnd := R.P;
  Result := N;
end;

{ TTx2Block }

constructor TTx2Block.Create(const D: TBytes; Ofs, Len: Integer);
var
  R: TTx2Parser;
  N: Integer;
begin
  inherited Create;
  Ok := False;
  if (Ofs < 0) or (Len <= 0) or (Ofs + Len > Length(D)) then Exit;
  Data := Copy(D, Ofs, Len);
  R.D := Data;
  R.P := 0;
  R.E := Length(Data);
  R.Bad := False;
  SetLength(Nodes, 0);
  NodeCount := 0;
  SkipWs(R);
  N := AddNode(Self, t2Dict, -1, '');
  Nodes[N].VOfs := R.P;
  (* the numbered format is a bare sequence; the named one may be one
     dictionary *)
  if (R.P + 1 < R.E) and (R.D[R.P] = Ord('<')) and (R.D[R.P + 1] = Ord('<')) then
  begin
    Inc(R.P, 2);
    ParseMembers(Self, R, N, 0, False);
  end
  else
    ParseMembers(Self, R, N, 0, True);
  Nodes[N].VEnd := R.P;
  SetLength(Nodes, NodeCount);
  Ok := not R.Bad;
end;

function TTx2Block.Child(N: Integer; const Key: string): Integer;
begin
  Result := -1;
  if (N < 0) or (N > High(Nodes)) or (Nodes[N].Kind <> t2Dict) then Exit;
  Result := Nodes[N].First;
  while (Result >= 0) and (Nodes[Result].Key <> Key) do Result := Nodes[Result].Next;
end;

function TTx2Block.Item(N, I: Integer): Integer;
begin
  Result := -1;
  if (N < 0) or (N > High(Nodes)) or (Nodes[N].Kind <> t2Array) or (I < 0) or (I >= Nodes[N].Count) then Exit;
  Result := Nodes[N].First;
  while (I > 0) and (Result >= 0) do
  begin
    Result := Nodes[Result].Next;
    Dec(I);
  end;
end;

function TTx2Block.IntOf(N: Integer; Def: Integer): Integer;
var
  V: Double;
begin
  Result := Def;
  if (N < 0) or (Nodes[N].Kind <> t2Scalar) then Exit;
  if not TryStrToInt(Nodes[N].Tok, Result) then
  begin
    Result := Def;
    if TryStrToFloat(Nodes[N].Tok, V) and (Abs(V) < 1E9) then Result := Round(V);
  end;
end;

function TTx2Block.Numbered: Boolean;
begin
  Result := Ok and (Child(0, '1') >= 0) and (Child(0, 'DocumentObjects') < 0);
end;

function TTx2Block.ObjectCount: Integer;
var
  N: Integer;
begin
  Result := -1;
  if not Ok then Exit;
  N := Child(Child(0, '1'), '1');
  if (N >= 0) and (Nodes[N].Kind = t2Array) then
  begin
    Result := Nodes[N].Count;
    Exit;
  end;
  N := Child(Child(0, 'DocumentObjects'), 'TextObjects');
  if (N >= 0) and (Nodes[N].Kind = t2Array) then Result := Nodes[N].Count;
end;

function TTx2Block.ObjectNode(I: Integer): Integer;
begin
  Result := -1;
  if Numbered then Result := Item(Child(Child(0, '1'), '1'), I);
end;

function TTx2Block.ObjectText(I: Integer; out S: UnicodeString): Boolean;
var
  N: Integer;
begin
  S := '';
  N := Child(Child(ObjectNode(I), '0'), '0');
  Result := (N >= 0) and (Nodes[N].Kind = t2String);
  if not Result then Exit;
  S := Nodes[N].Str;
  if (Length(S) > 0) and (S[Length(S)] = #13) then SetLength(S, Length(S) - 1);
end;

function TTx2Block.DefaultLang: Integer;
begin
  Result := IntOf(Child(Child(Child(0, '1'), '2'), '38'), 0);
end;

function TTx2Block.ObjectRuns(I: Integer; out Lens, Langs: TTx2IntArray): Boolean;
var
  RA, R, K, Sh, L, Par: Integer;
begin
  SetLength(Lens, 0);
  SetLength(Langs, 0);
  RA := Child(Child(Child(ObjectNode(I), '0'), '6'), '0');
  Result := (RA >= 0) and (Nodes[RA].Kind = t2Array);
  if not Result then Exit;
  SetLength(Lens, Nodes[RA].Count);
  SetLength(Langs, Nodes[RA].Count);
  R := Nodes[RA].First;
  K := 0;
  while R >= 0 do
  begin
    Lens[K] := IntOf(Child(R, '1'), 0);
    Sh := Child(Child(R, '0'), '0');
    L := IntOf(Child(Child(Sh, '6'), '38'), -1);
    if L < 0 then
    begin
      Par := IntOf(Child(Sh, '5'), 0);
      L := IntOf(Child(Child(Item(Child(Child(Child(0, '0'), '5'), '0'), Par), '6'), '38'), -1);
    end;
    if L < 0 then L := DefaultLang;
    Langs[K] := L;
    Inc(K);
    R := Nodes[R].Next;
  end;
end;

{ patching }

type
  TTx2Splice = record
    Ofs, Len: Integer;
    Data: TBytes;
  end;
  TTx2SpliceArray = array of TTx2Splice;

function StrBytes(const S: string): TBytes;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(S));
  for I := 1 to Length(S) do Result[I - 1] := Byte(Ord(S[I]));
end;

procedure AddSplice(var S: TTx2SpliceArray; Ofs, Len: Integer; const D: TBytes);
begin
  SetLength(S, Length(S) + 1);
  S[High(S)].Ofs := Ofs;
  S[High(S)].Len := Len;
  S[High(S)].Data := D;
end;

(* Src[From, Stop) with the splices (inside it, sorted, not overlapping) *)
function Spliced(const Src: TBytes; From, Stop: Integer; S: TTx2SpliceArray): TBytes;
var
  I, J, P, N: Integer;
  T: TTx2Splice;
begin
  Result := nil;
  for I := 1 to High(S) do
  begin
    T := S[I];
    J := I - 1;
    while (J >= 0) and (S[J].Ofs > T.Ofs) do
    begin
      S[J + 1] := S[J];
      Dec(J);
    end;
    S[J + 1] := T;
  end;
  N := Stop - From;
  for I := 0 to High(S) do N := N - S[I].Len + Length(S[I].Data);
  SetLength(Result, N);
  P := From;
  N := 0;
  for I := 0 to High(S) do
  begin
    if S[I].Ofs > P then
    begin
      Move(Src[P], Result[N], S[I].Ofs - P);
      Inc(N, S[I].Ofs - P);
    end;
    if Length(S[I].Data) > 0 then
    begin
      Move(S[I].Data[0], Result[N], Length(S[I].Data));
      Inc(N, Length(S[I].Data));
    end;
    P := S[I].Ofs + S[I].Len;
  end;
  if Stop > P then Move(Src[P], Result[N], Stop - P);
end;

(* the splice that sets key /K to V in dictionary N: the value replaced,
   or the pair added before the first greater numbered key (or the end) *)
procedure SetDictKey(B: TTx2Block; N: Integer; const K, V: string; var S: TTx2SpliceArray);
var
  C, Kn, Kc, At: Integer;
begin
  C := B.Child(N, K);
  if C >= 0 then
  begin
    AddSplice(S, B.Nodes[C].VOfs, B.Nodes[C].VEnd - B.Nodes[C].VOfs, StrBytes(V));
    Exit;
  end;
  At := B.Nodes[N].VEnd - 2; (* the closing '>>' *)
  Kn := StrToIntDef(K, MaxInt);
  C := B.Nodes[N].First;
  while C >= 0 do
  begin
    Kc := StrToIntDef(B.Nodes[C].Key, -1);
    if Kc > Kn then
    begin
      (* before the member's '/key' *)
      At := B.Nodes[C].VOfs - 1;
      while (At > B.Nodes[N].VOfs) and (B.Data[At] <> Ord('/')) do Dec(At);
      Break;
    end;
    C := B.Nodes[C].Next;
  end;
  AddSplice(S, At, 0, StrBytes('/' + K + ' ' + V + ' '));
end;

(* the end of array N's last item *)
function LastEnd(B: TTx2Block; N: Integer): Integer;
begin
  Result := B.Nodes[B.Nodes[N].Last].VEnd;
end;

(* the language number character C wants in a run of language Resolved *)
function WantAt(B: TTx2Block; const Tags: TTx2StrArray; C, Resolved: Integer): Integer;
var
  T: string;
begin
  if (C < 0) or (C > High(Tags)) then T := '' else T := Tags[C];
  (* the run's own language where it is this one (German 4 or 42...) *)
  if TxsPsdTxt2LangTag(Resolved) = TxsOtLangTag(T) then Result := Resolved
  else if T = '' then
  begin
    Result := B.DefaultLang;
    if TxsPsdTxt2LangTag(Result) <> '' then Result := 0;
  end
  else Result := TxsPsdTxt2LangIndex(T);
  if Result < 0 then Result := Resolved;
end;

function Tx2PatchLangs(B: TTx2Block; I: Integer; const Tags: TTx2StrArray;
  out Changed: Boolean): TBytes;
var
  Obj, RA, R, RunNode, Sh, Sparse, LenNode, K, Pos, Stop, J, J0, Want, Cache: Integer;
  Lens, Langs: TTx2IntArray;
  Whole, Sp: TTx2SpliceArray;
  Piece, Runs: TBytes;
  N: Integer;

begin
  Changed := False;
  Result := nil;
  Obj := B.ObjectNode(I);
  if not B.ObjectRuns(I, Lens, Langs) then Exit;
  RA := B.Child(B.Child(B.Child(Obj, '0'), '6'), '0');
  (* the runs' new bytes *)
  SetLength(Runs, 0);
  R := B.Nodes[RA].First;
  K := 0;
  Pos := 0;
  while R >= 0 do
  begin
    Stop := Pos + Max(Lens[K], 0);
    J := Pos;
    while J < Stop do
    begin
      J0 := J;
      Want := WantAt(B, Tags, J, Langs[K]);
      while (J < Stop) and (WantAt(B, Tags, J, Langs[K]) = Want) do Inc(J);
      (* the piece [J0, J): a copy of the run *)
      SetLength(Sp, 0);
      if (J0 <> Pos) or (J <> Stop) then
      begin
        LenNode := B.Child(R, '1');
        if LenNode >= 0 then
          AddSplice(Sp, B.Nodes[LenNode].VOfs, B.Nodes[LenNode].VEnd - B.Nodes[LenNode].VOfs,
            StrBytes(IntToStr(J - J0)));
        Changed := True;
      end;
      if Want <> Langs[K] then
      begin
        RunNode := B.Child(R, '0');
        Sh := B.Child(RunNode, '0');
        Sparse := B.Child(Sh, '6');
        if Sparse >= 0 then SetDictKey(B, Sparse, '38', IntToStr(Want), Sp)
        else if Sh >= 0 then SetDictKey(B, Sh, '6', '<< /38 ' + IntToStr(Want) + ' >>', Sp)
        else if RunNode >= 0 then SetDictKey(B, RunNode, '0', '<< /6 << /38 ' + IntToStr(Want) + ' >> >>', Sp);
        Changed := True;
      end;
      Piece := Spliced(B.Data, B.Nodes[R].VOfs, B.Nodes[R].VEnd, Sp);
      N := Length(Runs);
      if N > 0 then
      begin
        SetLength(Runs, N + 1);
        Runs[N] := 32;
        Inc(N);
      end;
      SetLength(Runs, N + Length(Piece));
      if Length(Piece) > 0 then Move(Piece[0], Runs[N], Length(Piece));
    end;
    if Stop = Pos then
    begin
      (* an empty run: kept *)
      Piece := Copy(B.Data, B.Nodes[R].VOfs, B.Nodes[R].VEnd - B.Nodes[R].VOfs);
      N := Length(Runs);
      if N > 0 then
      begin
        SetLength(Runs, N + 1);
        Runs[N] := 32;
        Inc(N);
      end;
      SetLength(Runs, N + Length(Piece));
      if Length(Piece) > 0 then Move(Piece[0], Runs[N], Length(Piece));
    end;
    Pos := Stop;
    Inc(K);
    R := B.Nodes[R].Next;
  end;
  if not Changed then Exit;
  SetLength(Whole, 0);
  if B.Nodes[RA].First >= 0 then
    AddSplice(Whole, B.Nodes[B.Nodes[RA].First].VOfs, LastEnd(B, RA) - B.Nodes[B.Nodes[RA].First].VOfs, Runs);
  (* the cached layout, emptied *)
  Cache := B.Child(B.Child(Obj, '1'), '2');
  if Cache >= 0 then AddSplice(Whole, B.Nodes[Cache].VOfs, B.Nodes[Cache].VEnd - B.Nodes[Cache].VOfs, StrBytes('[ ]'));
  Result := Spliced(B.Data, 0, Length(B.Data), Whole);
end;

end.
