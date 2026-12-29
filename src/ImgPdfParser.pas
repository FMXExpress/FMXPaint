unit ImgPdfParser;

(*
  FMXPaint - PDF object parser (ISO 32000-1, read side), pure Pascal.

  - Lexer and object parser for every PDF object type, with a nesting
    limit so hostile input cannot exhaust the stack.
  - Cross-reference tables and cross-reference streams, hybrid files
    (/XRefStm), incremental updates (/Prev chains with loop detection),
    object streams (/Type /ObjStm).
  - Broken or missing xref data is recovered by scanning the whole file for
    "N G obj" headers and trailer dictionaries.
  - Stream filters: FlateDecode, LZWDecode (with EarlyChange), ASCIIHexDecode,
    ASCII85Decode, RunLengthDecode, with TIFF (2) and PNG (10..15) predictors.
    Image-only filters (DCTDecode, JPXDecode, CCITTFaxDecode, JBIG2Decode)
    are left for the caller and reported.
  - Standard security handler with an empty user password: RC4 40..128 bit
    (R2..R4), AES-128 (AESV2) and AES-256 (R5, R6). Other handlers and real
    passwords raise EPdfEncrypted.

  Every read is bounds-checked; corrupt input raises EImgFormat (or is
  skipped where a reader can carry on). Objects returned by Resolve/GetObj
  belong to the file's cache and must not be freed by the caller.

  Compiles with Free Pascal ({$MODE DELPHI}) and Delphi 11+.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, Math, Contnrs, ImgGif, ImgZlib, ImgPdfCrypt;

type
  EPdfEncrypted = class(EImgFormat);

  TPdfKind = (pkNull, pkBool, pkNumber, pkString, pkName, pkArray, pkDict,
    pkStream, pkRef, pkKeyword);

  TPdfObj = class
  public
    Kind: TPdfKind;
    Num: Double;          (* pkNumber; pkBool: 0 / 1 *)
    Str: string;          (* pkName (without '/'), pkKeyword *)
    Bytes: TBytes;        (* pkString data *)
    RefNum, RefGen: Integer;
    Items: TObjectList;   (* pkArray (owned) *)
    Keys: TStringList;    (* pkDict / pkStream: Objects[] = values (owned) *)
    StreamOfs, StreamLen: Integer; (* pkStream: raw data in the file buffer *)
    OwnData: TBytes;      (* pkStream built in memory (inline images) *)
    HasOwnData: Boolean;
    ObjNum, ObjGen: Integer; (* indirect object number, for decryption *)
    constructor Create(AKind: TPdfKind);
    destructor Destroy; override;
    function Get(const Key: string): TPdfObj;   (* dict lookup, no resolving; nil if missing *)
    function Count: Integer;
    function Item(I: Integer): TPdfObj;
    function AsInt: Integer;
    function AsNum: Double;
    function IsName(const N: string): Boolean;
    procedure DictAdd(const Key: string; V: TPdfObj);
  end;

  TPdfStreamData = record
    Data: TBytes;
    ImageFilter: string;   (* '' or DCTDecode, JPXDecode, CCITTFaxDecode, JBIG2Decode *)
    ImageParms: TPdfObj;   (* DecodeParms of that filter (cache-owned) or nil *)
  end;

  TPdfToken = (ptEOF, ptNumber, ptString, ptName, ptArrOpen, ptArrClose,
    ptDictOpen, ptDictClose, ptKeyword, ptBraceOpen, ptBraceClose);

  TPdfLexer = record
    Data: TBytes;
    Pos, Limit: Integer;
    Tok: TPdfToken;
    TokNum: Double;
    TokIsInt: Boolean;
    TokStr: string;
    TokBytes: TBytes;
    TokStart: Integer;
  end;

  TXrefEntry = record
    Kind: Byte;       (* 0 = none / free, 1 = offset, 2 = in object stream *)
    Ofs: Int64;       (* kind 1: byte offset; kind 2: object stream number *)
    Gen: Integer;     (* kind 1: generation; kind 2: index in the stream *)
  end;
  TXrefArray = array of TXrefEntry;
  TPdfObjArray = array of TPdfObj;
  TBoolArray = array of Boolean;

  TPdfFile = class
  private
    FData: TBytes;
    FXref: TXrefArray;
    FCache: TPdfObjArray;
    FLoading: TBoolArray;
    FTrailer: TPdfObj;
    FOrphans: TObjectList;      (* objects owned by the file but not in the cache *)
    FRecovered: Boolean;
    FScanned: Boolean;
    FScanXref: TXrefArray;      (* from the full-file scan *)
    FHeaderOfs: Integer;
    FWarnings: TStringList;
    (* object stream cache *)
    FStmNum: Integer;
    FStmData: TBytes;
    FStmOfs: array of Integer;
    FStmNums: array of Integer;
    FStmFirst: Integer;
    (* encryption *)
    FEncrypted: Boolean;
    FCryptKey: TBytes;
    FCryptAES: Boolean;
    FCryptV5: Boolean;
    FCryptStmIdentity: Boolean;
    FEncryptNum: Integer;
    procedure EnsureSize(N: Integer);
    procedure SetEntry(Num: Integer; Kind: Byte; Ofs: Int64; Gen: Integer);
    procedure LoadXref;
    procedure ParseXrefChain(StartOfs: Int64);
    function ParseXrefTableAt(var L: TPdfLexer): TPdfObj;
    function ParseXrefStreamAt(Ofs: Int64): TPdfObj;
    procedure Reconstruct;
    procedure ScanObjects;
    function LoadObject(Num: Integer): TPdfObj;
    function ParseIndirectAt(Ofs: Int64; ExpectNum: Integer; out Obj: TPdfObj): Boolean;
    function LoadFromObjStm(StmNum, Index, Num: Integer): TPdfObj;
    procedure ReadStreamBody(var L: TPdfLexer; Dict: TPdfObj);
    procedure SetupEncryption;
    function DecryptBytes(const D: TBytes; ObjNum, ObjGen: Integer): TBytes;
    function MergeTrailer(T: TPdfObj): Boolean;
    (* GetObj that gives nil for damaged objects (encryption errors still raise) *)
    function GetObjOrNil(Num: Integer): TPdfObj;
  public
    constructor Create(const AData: TBytes);
    destructor Destroy; override;
    function GetObj(Num: Integer): TPdfObj;
    (* follows references (up to a depth limit); nil stays nil *)
    function Resolve(O: TPdfObj): TPdfObj;
    function DictGet(D: TPdfObj; const Key: string): TPdfObj; (* resolved *)
    function DictInt(D: TPdfObj; const Key: string; Def: Integer): Integer;
    function DictNum(D: TPdfObj; const Key: string; Def: Double): Double;
    function DictName(D: TPdfObj; const Key: string): string;
    (* raw (still encoded) bytes of a stream *)
    function RawStream(S: TPdfObj): TBytes;
    (* decrypted and filtered data; stops at the first image filter *)
    function DecodeStream(S: TPdfObj; MaxOut: Integer = -1): TPdfStreamData;
    function Root: TPdfObj;
    (* takes ownership of O (freed with the file) *)
    procedure Adopt(O: TPdfObj);
    procedure Warn(const S: string);
    property Trailer: TPdfObj read FTrailer;
    property Data: TBytes read FData;
    property Recovered: Boolean read FRecovered;
    property Encrypted: Boolean read FEncrypted;
    property Warnings: TStringList read FWarnings;
  end;

(* ---- lexer / parser, also used for content streams ---- *)
procedure LexInit(var L: TPdfLexer; const Data: TBytes; Ofs, Limit: Integer);
procedure LexNext(var L: TPdfLexer);
(* Parses one object starting at the current token (L.Tok must be read).
   Keywords other than true/false/null come back as pkKeyword objects.
   On return the lexer is positioned on the token after the object. *)
function ParseObj(var L: TPdfLexer; Depth: Integer = 0): TPdfObj;
function IsPdfWhite(B: Byte): Boolean; inline;
function IsPdfDelim(B: Byte): Boolean; inline;

(* ---- filters (exposed for tests) ---- *)
function PdfDecodeFlate(const D: TBytes): TBytes;
function PdfDecodeLZW(const D: TBytes; EarlyChange: Integer): TBytes;
function PdfDecodeAsciiHex(const D: TBytes): TBytes;
function PdfDecodeAscii85(const D: TBytes): TBytes;
function PdfDecodeRunLength(const D: TBytes): TBytes;
function PdfApplyPredictor(const D: TBytes; Predictor, Colors, Bpc, Columns: Integer): TBytes;

function PdfBytesToStr(const B: TBytes): string;
function PdfStrToBytes(const S: string): TBytes;

const
  PdfMaxDepth = 48;
  PdfMaxObjects = 8 * 1000 * 1000;

implementation

const
  PadBytes: array[0..31] of Byte = (
    $28, $BF, $4E, $5E, $4E, $75, $8A, $41, $64, $00, $4E, $56, $FF, $FA, $01, $08,
    $2E, $2E, $00, $B6, $D0, $68, $3E, $80, $2F, $0C, $A9, $FE, $64, $53, $69, $7A);

procedure PdfFail(const Msg: string);
begin
  raise EImgFormat.Create('PDF: ' + Msg);
end;

function PdfBytesToStr(const B: TBytes): string;
var
  I: Integer;
begin
  SetLength(Result, Length(B));
  for I := 0 to High(B) do Result[I + 1] := Char(B[I]);
end;

function PdfStrToBytes(const S: string): TBytes;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(S));
  for I := 1 to Length(S) do Result[I - 1] := Byte(Ord(S[I]) and $FF);
end;

{ TPdfObj }

constructor TPdfObj.Create(AKind: TPdfKind);
begin
  inherited Create;
  Kind := AKind;
  ObjNum := -1;
  if AKind = pkArray then Items := TObjectList.Create(True);
  if AKind in [pkDict, pkStream] then
  begin
    Keys := TStringList.Create;
    Keys.CaseSensitive := True;
  end;
end;

destructor TPdfObj.Destroy;
var
  I: Integer;
begin
  Items.Free;
  if Keys <> nil then
  begin
    for I := 0 to Keys.Count - 1 do Keys.Objects[I].Free;
    Keys.Free;
  end;
  inherited;
end;

function TPdfObj.Get(const Key: string): TPdfObj;
var
  I: Integer;
begin
  Result := nil;
  if (Self = nil) or (Keys = nil) then Exit;
  for I := 0 to Keys.Count - 1 do
    if Keys[I] = Key then
    begin
      Result := TPdfObj(Keys.Objects[I]);
      Exit;
    end;
end;

function TPdfObj.Count: Integer;
begin
  if (Self = nil) or (Items = nil) then Result := 0 else Result := Items.Count;
end;

function TPdfObj.Item(I: Integer): TPdfObj;
begin
  if (Self = nil) or (Items = nil) or (I < 0) or (I >= Items.Count) then Result := nil
  else Result := TPdfObj(Items[I]);
end;

function TPdfObj.AsInt: Integer;
begin
  if (Self = nil) or not (Kind in [pkNumber, pkBool]) then Result := 0
  else if Num > MaxInt then Result := MaxInt
  else if Num < -MaxInt then Result := -MaxInt
  else Result := Trunc(Num);
end;

function TPdfObj.AsNum: Double;
begin
  if (Self = nil) or (Kind <> pkNumber) then Result := 0 else Result := Num;
end;

function TPdfObj.IsName(const N: string): Boolean;
begin
  Result := (Self <> nil) and (Kind = pkName) and (Str = N);
end;

procedure TPdfObj.DictAdd(const Key: string; V: TPdfObj);
var
  I: Integer;
begin
  for I := 0 to Keys.Count - 1 do
    if Keys[I] = Key then
    begin
      Keys.Objects[I].Free;   (* later duplicate key wins *)
      Keys.Objects[I] := V;
      Exit;
    end;
  Keys.AddObject(Key, V);
end;

(* ====================================================================== *)
(* lexer                                                                  *)
(* ====================================================================== *)

function IsPdfWhite(B: Byte): Boolean;
begin
  Result := (B = 0) or (B = 9) or (B = 10) or (B = 12) or (B = 13) or (B = 32);
end;

function IsPdfDelim(B: Byte): Boolean;
begin
  case B of
    Ord('('), Ord(')'), Ord('<'), Ord('>'), Ord('['), Ord(']'), Ord('{'), Ord('}'),
    Ord('/'), Ord('%'): Result := True;
  else
    Result := False;
  end;
end;

procedure LexInit(var L: TPdfLexer; const Data: TBytes; Ofs, Limit: Integer);
begin
  L.Data := Data;
  if Limit > Length(Data) then Limit := Length(Data);
  if Ofs < 0 then Ofs := 0;
  if Ofs > Limit then Ofs := Limit;
  L.Pos := Ofs;
  L.Limit := Limit;
  L.Tok := ptEOF;
end;

function HexVal(B: Byte): Integer;
begin
  case B of
    Ord('0')..Ord('9'): Result := B - Ord('0');
    Ord('a')..Ord('f'): Result := B - Ord('a') + 10;
    Ord('A')..Ord('F'): Result := B - Ord('A') + 10;
  else
    Result := -1;
  end;
end;

procedure SkipWhite(var L: TPdfLexer);
begin
  while L.Pos < L.Limit do
  begin
    if IsPdfWhite(L.Data[L.Pos]) then
      Inc(L.Pos)
    else if L.Data[L.Pos] = Ord('%') then
    begin
      while (L.Pos < L.Limit) and (L.Data[L.Pos] <> 10) and (L.Data[L.Pos] <> 13) do Inc(L.Pos);
    end
    else
      Break;
  end;
end;

procedure AddTokByte(var L: TPdfLexer; var N: Integer; B: Byte);
begin
  if N >= Length(L.TokBytes) then SetLength(L.TokBytes, N * 2 + 16);
  L.TokBytes[N] := B;
  Inc(N);
end;

procedure LexNext(var L: TPdfLexer);
var
  B: Byte;
  N, Depth, V, H1, H2, K: Integer;
  S: string;
  IntPart, Frac, Scale: Double;
  Neg, HasDigit, HasDot: Boolean;
begin
  SkipWhite(L);
  L.TokStart := L.Pos;
  if L.Pos >= L.Limit then
  begin
    L.Tok := ptEOF;
    Exit;
  end;
  B := L.Data[L.Pos];
  case B of
    Ord('['):
      begin L.Tok := ptArrOpen; Inc(L.Pos); end;
    Ord(']'):
      begin L.Tok := ptArrClose; Inc(L.Pos); end;
    Ord('{'):
      begin L.Tok := ptBraceOpen; Inc(L.Pos); end;
    Ord('}'):
      begin L.Tok := ptBraceClose; Inc(L.Pos); end;
    Ord('<'):
      begin
        if (L.Pos + 1 < L.Limit) and (L.Data[L.Pos + 1] = Ord('<')) then
        begin
          L.Tok := ptDictOpen;
          Inc(L.Pos, 2);
          Exit;
        end;
        (* hex string *)
        Inc(L.Pos);
        N := 0;
        SetLength(L.TokBytes, 0);
        H1 := -1;
        while (L.Pos < L.Limit) and (L.Data[L.Pos] <> Ord('>')) do
        begin
          V := HexVal(L.Data[L.Pos]);
          Inc(L.Pos);
          if V < 0 then Continue;
          if H1 < 0 then H1 := V
          else
          begin
            AddTokByte(L, N, (H1 shl 4) or V);
            H1 := -1;
          end;
        end;
        if H1 >= 0 then AddTokByte(L, N, H1 shl 4);
        if L.Pos < L.Limit then Inc(L.Pos);
        SetLength(L.TokBytes, N);
        L.Tok := ptString;
      end;
    Ord('>'):
      begin
        Inc(L.Pos);
        if (L.Pos < L.Limit) and (L.Data[L.Pos] = Ord('>')) then
        begin
          Inc(L.Pos);
          L.Tok := ptDictClose;
        end
        else
        begin
          L.Tok := ptKeyword;   (* stray '>' *)
          L.TokStr := '>';
        end;
      end;
    Ord('('):
      begin
        Inc(L.Pos);
        N := 0;
        SetLength(L.TokBytes, 0);
        Depth := 1;
        while L.Pos < L.Limit do
        begin
          B := L.Data[L.Pos];
          Inc(L.Pos);
          if B = Ord('\') then
          begin
            if L.Pos >= L.Limit then Break;
            B := L.Data[L.Pos];
            Inc(L.Pos);
            case B of
              Ord('n'): AddTokByte(L, N, 10);
              Ord('r'): AddTokByte(L, N, 13);
              Ord('t'): AddTokByte(L, N, 9);
              Ord('b'): AddTokByte(L, N, 8);
              Ord('f'): AddTokByte(L, N, 12);
              13:
                if (L.Pos < L.Limit) and (L.Data[L.Pos] = 10) then Inc(L.Pos);
              10: ;
              Ord('0')..Ord('7'):
                begin
                  V := B - Ord('0');
                  K := 1;
                  while (K < 3) and (L.Pos < L.Limit) and (L.Data[L.Pos] >= Ord('0')) and
                    (L.Data[L.Pos] <= Ord('7')) do
                  begin
                    V := V * 8 + L.Data[L.Pos] - Ord('0');
                    Inc(L.Pos);
                    Inc(K);
                  end;
                  AddTokByte(L, N, V and $FF);
                end;
            else
              AddTokByte(L, N, B);
            end;
          end
          else if B = Ord('(') then
          begin
            Inc(Depth);
            AddTokByte(L, N, B);
          end
          else if B = Ord(')') then
          begin
            Dec(Depth);
            if Depth = 0 then Break;
            AddTokByte(L, N, B);
          end
          else
            AddTokByte(L, N, B);
        end;
        SetLength(L.TokBytes, N);
        L.Tok := ptString;
      end;
    Ord('/'):
      begin
        Inc(L.Pos);
        S := '';
        while (L.Pos < L.Limit) and not IsPdfWhite(L.Data[L.Pos]) and not IsPdfDelim(L.Data[L.Pos]) do
        begin
          B := L.Data[L.Pos];
          Inc(L.Pos);
          if (B = Ord('#')) and (L.Pos + 1 < L.Limit) then
          begin
            H1 := HexVal(L.Data[L.Pos]);
            H2 := HexVal(L.Data[L.Pos + 1]);
            if (H1 >= 0) and (H2 >= 0) then
            begin
              B := (H1 shl 4) or H2;
              Inc(L.Pos, 2);
            end;
          end;
          S := S + Char(B);
        end;
        L.TokStr := S;
        L.Tok := ptName;
      end;
    Ord('0')..Ord('9'), Ord('+'), Ord('-'), Ord('.'):
      begin
        Neg := False;
        HasDigit := False;
        HasDot := False;
        IntPart := 0;
        Frac := 0;
        Scale := 1;
        (* PDF allows several leading signs in sloppy writers: take the last *)
        while (L.Pos < L.Limit) and ((L.Data[L.Pos] = Ord('-')) or (L.Data[L.Pos] = Ord('+'))) do
        begin
          Neg := L.Data[L.Pos] = Ord('-');
          Inc(L.Pos);
        end;
        while L.Pos < L.Limit do
        begin
          B := L.Data[L.Pos];
          if (B >= Ord('0')) and (B <= Ord('9')) then
          begin
            HasDigit := True;
            if HasDot then
            begin
              Scale := Scale / 10;
              Frac := Frac + (B - Ord('0')) * Scale;
            end
            else if IntPart < 1E300 then
              IntPart := IntPart * 10 + (B - Ord('0'));
            Inc(L.Pos);
          end
          else if (B = Ord('.')) and not HasDot then
          begin
            HasDot := True;
            Inc(L.Pos);
          end
          else
            Break;
        end;
        L.TokNum := IntPart + Frac;
        if Neg then L.TokNum := -L.TokNum;
        L.TokIsInt := not HasDot;
        if not HasDigit then L.TokNum := 0;
        L.Tok := ptNumber;
      end;
  else
    (* keyword (or junk such as ')') *)
    S := '';
    if (B = Ord(')')) then
    begin
      Inc(L.Pos);
      S := ')';
    end
    else
      while (L.Pos < L.Limit) and not IsPdfWhite(L.Data[L.Pos]) and not IsPdfDelim(L.Data[L.Pos]) do
      begin
        S := S + Char(L.Data[L.Pos]);
        Inc(L.Pos);
        if Length(S) > 256 then Break;
      end;
    if S = '' then
    begin
      S := Char(B);
      Inc(L.Pos);
    end;
    L.TokStr := S;
    L.Tok := ptKeyword;
  end;
end;

function ParseObj(var L: TPdfLexer; Depth: Integer): TPdfObj;
var
  Save: Integer;
  SaveTok: TPdfToken;
  N1, N2: Double;
  Key: string;
  V: TPdfObj;
begin
  Result := nil;
  if Depth > PdfMaxDepth then PdfFail('objects nested too deeply');
  case L.Tok of
    ptEOF:
      Result := TPdfObj.Create(pkNull);
    ptNumber:
      begin
        N1 := L.TokNum;
        if L.TokIsInt and (N1 >= 0) then
        begin
          (* look ahead for "N G R" *)
          Save := L.Pos;
          SaveTok := L.Tok;
          LexNext(L);
          if (L.Tok = ptNumber) and L.TokIsInt and (L.TokNum >= 0) then
          begin
            N2 := L.TokNum;
            LexNext(L);
            if (L.Tok = ptKeyword) and (L.TokStr = 'R') then
            begin
              Result := TPdfObj.Create(pkRef);
              if N1 > MaxInt then N1 := MaxInt;
              if N2 > 65535 then N2 := 65535;
              Result.RefNum := Trunc(N1);
              Result.RefGen := Trunc(N2);
              LexNext(L);
              Exit;
            end;
          end;
          L.Pos := Save;
          L.Tok := SaveTok;
          L.TokNum := N1;
          L.TokIsInt := True;
        end;
        Result := TPdfObj.Create(pkNumber);
        Result.Num := N1;
        LexNext(L);
      end;
    ptString:
      begin
        Result := TPdfObj.Create(pkString);
        Result.Bytes := Copy(L.TokBytes, 0, Length(L.TokBytes));
        LexNext(L);
      end;
    ptName:
      begin
        Result := TPdfObj.Create(pkName);
        Result.Str := L.TokStr;
        LexNext(L);
      end;
    ptArrOpen:
      begin
        Result := TPdfObj.Create(pkArray);
        try
          LexNext(L);
          while not (L.Tok in [ptArrClose, ptEOF]) do
          begin
            if (L.Tok = ptKeyword) and ((L.TokStr = 'endobj') or (L.TokStr = 'stream') or
              (L.TokStr = 'obj')) then Break;
            if L.Tok in [ptDictClose, ptBraceClose] then
            begin
              LexNext(L);
              Continue;
            end;
            Result.Items.Add(ParseObj(L, Depth + 1));
          end;
          if L.Tok = ptArrClose then LexNext(L);
        except
          Result.Free;
          raise;
        end;
      end;
    ptDictOpen:
      begin
        Result := TPdfObj.Create(pkDict);
        try
          LexNext(L);
          while not (L.Tok in [ptDictClose, ptEOF]) do
          begin
            if L.Tok <> ptName then
            begin
              if (L.Tok = ptKeyword) and ((L.TokStr = 'endobj') or (L.TokStr = 'stream') or
                (L.TokStr = 'obj')) then Break;
              (* junk where a key should be: skip it *)
              V := ParseObj(L, Depth + 1);
              V.Free;
              Continue;
            end;
            Key := L.TokStr;
            LexNext(L);
            if L.Tok = ptDictClose then
            begin
              Result.DictAdd(Key, TPdfObj.Create(pkNull));
              Break;
            end;
            V := ParseObj(L, Depth + 1);
            if V.Kind = pkKeyword then
            begin
              V.Free;
              V := TPdfObj.Create(pkNull);
            end;
            Result.DictAdd(Key, V);
          end;
          if L.Tok = ptDictClose then LexNext(L);
        except
          Result.Free;
          raise;
        end;
      end;
    ptKeyword:
      begin
        if L.TokStr = 'true' then
        begin
          Result := TPdfObj.Create(pkBool);
          Result.Num := 1;
        end
        else if L.TokStr = 'false' then
          Result := TPdfObj.Create(pkBool)
        else if L.TokStr = 'null' then
          Result := TPdfObj.Create(pkNull)
        else
        begin
          Result := TPdfObj.Create(pkKeyword);
          Result.Str := L.TokStr;
        end;
        LexNext(L);
      end;
    ptBraceOpen, ptBraceClose, ptArrClose, ptDictClose:
      begin
        (* PostScript calculator braces or stray closers: skip as a keyword *)
        Result := TPdfObj.Create(pkKeyword);
        if L.Tok = ptBraceOpen then Result.Str := '{'
        else if L.Tok = ptBraceClose then Result.Str := '}'
        else if L.Tok = ptArrClose then Result.Str := ']'
        else Result.Str := '>>';
        LexNext(L);
      end;
  end;
end;

(* ====================================================================== *)
(* filters                                                                *)
(* ====================================================================== *)

type
  TByteBuf = record
    B: TBytes;
    N: Integer;
  end;

procedure BufAdd(var Buf: TByteBuf; V: Byte); inline;
begin
  if Buf.N >= Length(Buf.B) then SetLength(Buf.B, Buf.N * 2 + 1024);
  Buf.B[Buf.N] := V;
  Inc(Buf.N);
end;

function BufDone(var Buf: TByteBuf): TBytes;
begin
  SetLength(Buf.B, Buf.N);
  Result := Buf.B;
end;

function PdfDecodeFlate(const D: TBytes): TBytes;
var
  Ofs: Integer;
begin
  if Length(D) = 0 then
  begin
    Result := nil;
    Exit;
  end;
  (* zlib header normally; some writers emit raw deflate *)
  if (Length(D) >= 2) and ((D[0] and $0F) = 8) and (((D[0] shl 8) or D[1]) mod 31 = 0) then
  begin
    try
      Result := ZDecompressBuf(D, 0, Length(D), -1, False);
    except
      (* checksum or tail damage: retry as raw deflate after the header *)
      Ofs := 2;
      Result := ZDecompressBuf(D, Ofs, Length(D) - Ofs, -1, True);
    end;
  end
  else
    Result := ZDecompressBuf(D, 0, Length(D), -1, True);
end;

function PdfDecodeLZW(const D: TBytes; EarlyChange: Integer): TBytes;
var
  Buf: TByteBuf;
  Prefix: array[0..4095] of Integer;
  Suffix: array[0..4095] of Byte;
  Stack: array[0..4095] of Byte;
  BitPos, TotalBits, CodeLen, NextCode, Code, Old, I, SP, C: Integer;
  FirstCh: Byte;
  function ReadCode: Integer;
  var
    K, V: Integer;
  begin
    if BitPos + CodeLen > TotalBits then
    begin
      ReadCode := 257;
      Exit;
    end;
    V := 0;
    for K := 0 to CodeLen - 1 do
      V := (V shl 1) or ((D[(BitPos + K) shr 3] shr (7 - ((BitPos + K) and 7))) and 1);
    Inc(BitPos, CodeLen);
    ReadCode := V;
  end;
begin
  Buf.N := 0;
  SetLength(Buf.B, Length(D) * 3 + 64);
  for I := 0 to 255 do
  begin
    Prefix[I] := -1;
    Suffix[I] := I;
  end;
  BitPos := 0;
  TotalBits := Length(D) * 8;
  CodeLen := 9;
  NextCode := 258;
  Old := -1;
  while True do
  begin
    Code := ReadCode;
    if Code = 257 then Break;
    if Code = 256 then
    begin
      CodeLen := 9;
      NextCode := 258;
      Old := -1;
      Continue;
    end;
    if Old < 0 then
    begin
      if Code > 255 then Break; (* corrupt *)
      BufAdd(Buf, Code);
      Old := Code;
      Continue;
    end;
    if Code < NextCode then
      C := Code
    else if Code = NextCode then
      C := Old
    else
      Break; (* corrupt *)
    (* output string for C *)
    SP := 0;
    I := C;
    while (I >= 0) and (SP < 4096) do
    begin
      Stack[SP] := Suffix[I];
      Inc(SP);
      I := Prefix[I];
    end;
    FirstCh := Stack[SP - 1];
    while SP > 0 do
    begin
      Dec(SP);
      BufAdd(Buf, Stack[SP]);
    end;
    if Code = NextCode then BufAdd(Buf, FirstCh);
    if NextCode < 4096 then
    begin
      Prefix[NextCode] := Old;
      Suffix[NextCode] := FirstCh;
      Inc(NextCode);
    end;
    Old := Code;
    if NextCode + EarlyChange >= 4096 then CodeLen := 12
    else if NextCode + EarlyChange >= 2048 then CodeLen := 12
    else if NextCode + EarlyChange >= 1024 then CodeLen := 11
    else if NextCode + EarlyChange >= 512 then CodeLen := 10
    else CodeLen := 9;
    if Buf.N > MaxInflateSize then PdfFail('LZW data too large');
  end;
  Result := BufDone(Buf);
end;

function PdfDecodeAsciiHex(const D: TBytes): TBytes;
var
  Buf: TByteBuf;
  I, V, H: Integer;
begin
  Buf.N := 0;
  SetLength(Buf.B, Length(D) div 2 + 1);
  H := -1;
  for I := 0 to High(D) do
  begin
    if D[I] = Ord('>') then Break;
    V := HexVal(D[I]);
    if V < 0 then Continue;
    if H < 0 then H := V
    else
    begin
      BufAdd(Buf, (H shl 4) or V);
      H := -1;
    end;
  end;
  if H >= 0 then BufAdd(Buf, H shl 4);
  Result := BufDone(Buf);
end;

function PdfDecodeAscii85(const D: TBytes): TBytes;
var
  Buf: TByteBuf;
  I, N, K: Integer;
  Acc: UInt64;
  C: Byte;
begin
  Buf.N := 0;
  SetLength(Buf.B, Length(D) + 4);
  Acc := 0;
  N := 0;
  I := 0;
  (* optional "<~" prefix *)
  while (I < Length(D)) and IsPdfWhite(D[I]) do Inc(I);
  if (I + 1 < Length(D)) and (D[I] = Ord('<')) and (D[I + 1] = Ord('~')) then Inc(I, 2);
  while I < Length(D) do
  begin
    C := D[I];
    Inc(I);
    if IsPdfWhite(C) then Continue;
    if C = Ord('~') then Break;
    if (C = Ord('z')) and (N = 0) then
    begin
      for K := 1 to 4 do BufAdd(Buf, 0);
      Continue;
    end;
    if (C < 33) or (C > 117) then Continue;
    Acc := Acc * 85 + UInt64(C - 33);
    Inc(N);
    if N = 5 then
    begin
      BufAdd(Buf, (Acc shr 24) and $FF);
      BufAdd(Buf, (Acc shr 16) and $FF);
      BufAdd(Buf, (Acc shr 8) and $FF);
      BufAdd(Buf, Acc and $FF);
      Acc := 0;
      N := 0;
    end;
  end;
  if N > 1 then
  begin
    for K := N to 4 do Acc := Acc * 85 + 84;
    for K := 0 to N - 2 do BufAdd(Buf, (Acc shr (24 - 8 * K)) and $FF);
  end;
  Result := BufDone(Buf);
end;

function PdfDecodeRunLength(const D: TBytes): TBytes;
var
  Buf: TByteBuf;
  I, L, K: Integer;
begin
  Buf.N := 0;
  SetLength(Buf.B, Length(D) * 2 + 16);
  I := 0;
  while I < Length(D) do
  begin
    L := D[I];
    Inc(I);
    if L = 128 then Break;
    if L < 128 then
    begin
      for K := 0 to L do
      begin
        if I >= Length(D) then Break;
        BufAdd(Buf, D[I]);
        Inc(I);
      end;
    end
    else
    begin
      if I >= Length(D) then Break;
      for K := 0 to 256 - L do BufAdd(Buf, D[I]);
      Inc(I);
    end;
  end;
  Result := BufDone(Buf);
end;

function Paeth(A, B, C: Integer): Integer;
var
  P, PA, PB, PC: Integer;
begin
  P := A + B - C;
  PA := Abs(P - A); PB := Abs(P - B); PC := Abs(P - C);
  if (PA <= PB) and (PA <= PC) then Result := A
  else if PB <= PC then Result := B
  else Result := C;
end;

function PdfApplyPredictor(const D: TBytes; Predictor, Colors, Bpc, Columns: Integer): TBytes;
var
  Bpp, RowBytes, Rows, R, I, SrcPos, FT, A, B, C, X: Integer;
  Prev, Cur: TBytes;
  Buf: TByteBuf;
  Bits, Mask, V, Acc: Integer;
begin
  if Predictor <= 1 then
  begin
    Result := D;
    Exit;
  end;
  if Colors < 1 then Colors := 1;
  if Colors > 32 then Colors := 32;
  if not (Bpc in [1, 2, 4, 8, 16]) then Bpc := 8;
  if Columns < 1 then Columns := 1;
  if Int64(Columns) * Colors * Bpc > 8 * 64 * 1024 * 1024 then PdfFail('predictor row too long');
  Bpp := Max(1, (Colors * Bpc + 7) div 8);
  RowBytes := (Columns * Colors * Bpc + 7) div 8;
  Buf.N := 0;
  if Predictor = 2 then
  begin
    (* TIFF predictor *)
    Result := Copy(D, 0, Length(D));
    Rows := Length(Result) div RowBytes;
    for R := 0 to Rows - 1 do
    begin
      if Bpc = 8 then
      begin
        for I := Colors to RowBytes - 1 do
          Result[R * RowBytes + I] := Byte(Result[R * RowBytes + I] + Result[R * RowBytes + I - Colors]);
      end
      else if Bpc = 16 then
      begin
        I := Colors * 2;
        while I + 1 < RowBytes do
        begin
          V := ((Result[R * RowBytes + I] shl 8) or Result[R * RowBytes + I + 1]) +
            ((Result[R * RowBytes + I - Colors * 2] shl 8) or Result[R * RowBytes + I - Colors * 2 + 1]);
          Result[R * RowBytes + I] := (V shr 8) and $FF;
          Result[R * RowBytes + I + 1] := V and $FF;
          Inc(I, 2);
        end;
      end
      else
      begin
        (* sub-byte samples: decode, accumulate, re-pack *)
        Mask := (1 shl Bpc) - 1;
        SetLength(Cur, Columns * Colors);
        for X := 0 to Columns * Colors - 1 do
        begin
          Bits := X * Bpc;
          V := (Result[R * RowBytes + Bits shr 3] shr (8 - Bpc - (Bits and 7))) and Mask;
          if X >= Colors then V := (V + Cur[X - Colors]) and Mask;
          Cur[X] := V;
        end;
        for I := 0 to RowBytes - 1 do Result[R * RowBytes + I] := 0;
        for X := 0 to Columns * Colors - 1 do
        begin
          Bits := X * Bpc;
          Acc := Result[R * RowBytes + Bits shr 3];
          Acc := Acc or (Cur[X] shl (8 - Bpc - (Bits and 7)));
          Result[R * RowBytes + Bits shr 3] := Acc;
        end;
      end;
    end;
    Exit;
  end;
  (* PNG predictors: each row starts with its filter type *)
  SetLength(Prev, RowBytes);
  SetLength(Cur, RowBytes);
  FillChar(Prev[0], RowBytes, 0);
  SetLength(Buf.B, (Length(D) div (RowBytes + 1) + 1) * RowBytes);
  SrcPos := 0;
  while SrcPos < Length(D) do
  begin
    FT := D[SrcPos];
    Inc(SrcPos);
    for I := 0 to RowBytes - 1 do
    begin
      if SrcPos + I < Length(D) then Cur[I] := D[SrcPos + I] else Cur[I] := 0;
    end;
    Inc(SrcPos, RowBytes);
    for I := 0 to RowBytes - 1 do
    begin
      if I >= Bpp then A := Cur[I - Bpp] else A := 0;
      B := Prev[I];
      if I >= Bpp then C := Prev[I - Bpp] else C := 0;
      case FT of
        1: Cur[I] := Byte(Cur[I] + A);
        2: Cur[I] := Byte(Cur[I] + B);
        3: Cur[I] := Byte(Cur[I] + (A + B) div 2);
        4: Cur[I] := Byte(Cur[I] + Paeth(A, B, C));
      end;
    end;
    for I := 0 to RowBytes - 1 do BufAdd(Buf, Cur[I]);
    Move(Cur[0], Prev[0], RowBytes);
  end;
  Result := BufDone(Buf);
end;

(* ====================================================================== *)
(* TPdfFile                                                               *)
(* ====================================================================== *)

constructor TPdfFile.Create(const AData: TBytes);
var
  I: Integer;
begin
  inherited Create;
  FData := AData;
  FOrphans := TObjectList.Create(True);
  FWarnings := TStringList.Create;
  FStmNum := -1;
  FEncryptNum := -1;
  FTrailer := TPdfObj.Create(pkDict);
  if Length(FData) < 8 then PdfFail('file is too short');
  (* the header may be preceded by junk (allowed within the first 1 KB) *)
  FHeaderOfs := -1;
  for I := 0 to Min(Length(FData) - 5, 1024) do
    if (FData[I] = Ord('%')) and (FData[I + 1] = Ord('P')) and (FData[I + 2] = Ord('D')) and
      (FData[I + 3] = Ord('F')) and (FData[I + 4] = Ord('-')) then
    begin
      FHeaderOfs := I;
      Break;
    end;
  if FHeaderOfs < 0 then PdfFail('not a PDF file (no %PDF- header)');
  LoadXref;
  SetupEncryption;
end;

destructor TPdfFile.Destroy;
var
  I: Integer;
begin
  for I := 0 to High(FCache) do FCache[I].Free;
  FTrailer.Free;
  FOrphans.Free;
  FWarnings.Free;
  inherited;
end;

procedure TPdfFile.Warn(const S: string);
begin
  if FWarnings.Count < 200 then FWarnings.Add(S);
end;

procedure TPdfFile.Adopt(O: TPdfObj);
begin
  if O <> nil then FOrphans.Add(O);
end;

procedure TPdfFile.EnsureSize(N: Integer);
var
  Old, I: Integer;
begin
  if N <= Length(FXref) then Exit;
  if N > PdfMaxObjects then PdfFail('too many objects');
  Old := Length(FXref);
  SetLength(FXref, N);
  SetLength(FCache, N);
  SetLength(FLoading, N);
  for I := Old to N - 1 do
  begin
    FXref[I].Kind := 0;
    FCache[I] := nil;
    FLoading[I] := False;
  end;
end;

procedure TPdfFile.SetEntry(Num: Integer; Kind: Byte; Ofs: Int64; Gen: Integer);
begin
  if (Num < 0) or (Num >= PdfMaxObjects) then Exit;
  EnsureSize(Num + 1);
  if FXref[Num].Kind <> 0 then Exit;   (* newer section already defined it *)
  FXref[Num].Kind := Kind;
  FXref[Num].Ofs := Ofs;
  FXref[Num].Gen := Gen;
end;

function TPdfFile.MergeTrailer(T: TPdfObj): Boolean;
var
  I: Integer;
  K: string;
  V: TPdfObj;
begin
  Result := False;
  if (T = nil) or (T.Keys = nil) then Exit;
  for I := 0 to T.Keys.Count - 1 do
  begin
    K := T.Keys[I];
    if (K = 'Prev') or (K = 'XRefStm') or (K = 'Length') or (K = 'Filter') or
      (K = 'DecodeParms') or (K = 'W') or (K = 'Index') or (K = 'Type') then Continue;
    if FTrailer.Get(K) = nil then
    begin
      V := TPdfObj(T.Keys.Objects[I]);
      T.Keys.Objects[I] := TPdfObj.Create(pkNull);
      FTrailer.DictAdd(K, V);
      Result := True;
    end;
  end;
end;

function FindBackwards(const D: TBytes; const S: string; FromPos, MinPos: Integer): Integer;
var
  I, J: Integer;
  Ok: Boolean;
begin
  Result := -1;
  I := Min(FromPos, Length(D) - Length(S));
  while I >= MinPos do
  begin
    Ok := True;
    for J := 1 to Length(S) do
      if D[I + J - 1] <> Ord(S[J]) then
      begin
        Ok := False;
        Break;
      end;
    if Ok then
    begin
      Result := I;
      Exit;
    end;
    Dec(I);
  end;
end;

function FindForward(const D: TBytes; const S: string; FromPos, MaxPos: Integer): Integer;
var
  I, J: Integer;
  Ok: Boolean;
  First: Byte;
begin
  Result := -1;
  if Length(S) = 0 then Exit;
  First := Ord(S[1]);
  if MaxPos > Length(D) - Length(S) then MaxPos := Length(D) - Length(S);
  I := Max(FromPos, 0);
  while I <= MaxPos do
  begin
    if D[I] = First then
    begin
      Ok := True;
      for J := 2 to Length(S) do
        if D[I + J - 1] <> Ord(S[J]) then
        begin
          Ok := False;
          Break;
        end;
      if Ok then
      begin
        Result := I;
        Exit;
      end;
    end;
    Inc(I);
  end;
end;

procedure TPdfFile.LoadXref;
var
  P: Integer;
  L: TPdfLexer;
  Start: Int64;
  Ok: Boolean;
begin
  Ok := False;
  try
    P := FindBackwards(FData, 'startxref', Length(FData) - 9, Max(0, Length(FData) - 4096));
    if P >= 0 then
    begin
      LexInit(L, FData, P + 9, Length(FData));
      LexNext(L);
      if L.Tok = ptNumber then
      begin
        Start := Trunc(L.TokNum);
        ParseXrefChain(Start);
        Ok := (FTrailer.Get('Root') <> nil);
      end;
    end;
  except
    on E: EPdfEncrypted do raise;
    on E: Exception do Ok := False;
  end;
  if Ok then
  begin
    (* validate: the catalog must load *)
    try
      Ok := (Root <> nil) and (Root.Kind = pkDict);
    except
      Ok := False;
    end;
  end;
  if not Ok then
  begin
    Warn('cross-reference data is damaged; the file was recovered by scanning');
    Reconstruct;
  end;
end;

procedure TPdfFile.ParseXrefChain(StartOfs: Int64);
var
  Visited: array of Int64;
  NV, I, Guard: Integer;
  Ofs, XS: Int64;
  L: TPdfLexer;
  T: TPdfObj;
  Seen: Boolean;
  procedure TryOffsets(var O: Int64);
  begin
    (* some writers count offsets from the %PDF header *)
    if (O >= 0) and (O < Length(FData)) then Exit;
    O := O + FHeaderOfs;
  end;
begin
  NV := 0;
  Visited := nil;
  Ofs := StartOfs;
  Guard := 0;
  while (Ofs >= 0) and (Guard < 512) do
  begin
    Inc(Guard);
    TryOffsets(Ofs);
    if (Ofs < 0) or (Ofs >= Length(FData)) then PdfFail('xref offset out of range');
    Seen := False;
    for I := 0 to NV - 1 do
      if Visited[I] = Ofs then Seen := True;
    if Seen then Break;
    SetLength(Visited, NV + 1);
    Visited[NV] := Ofs;
    Inc(NV);
    LexInit(L, FData, Ofs, Length(FData));
    LexNext(L);
    if (L.Tok = ptKeyword) and (L.TokStr = 'xref') then
    begin
      T := ParseXrefTableAt(L);
      try
        (* hybrid file: the xref stream is read right after its table *)
        XS := -1;
        if (T.Get('XRefStm') <> nil) and (T.Get('XRefStm').Kind = pkNumber) then
          XS := Trunc(T.Get('XRefStm').Num);
        if XS > 0 then
        begin
          try
            ParseXrefStreamAt(XS).Free;
          except
            on E: EPdfEncrypted do raise;
            on E: Exception do Warn('damaged /XRefStm section');
          end;
        end;
        MergeTrailer(T);
        if (T.Get('Prev') <> nil) and (T.Get('Prev').Kind = pkNumber) then
          Ofs := Trunc(T.Get('Prev').Num)
        else
          Ofs := -1;
      finally
        T.Free;
      end;
    end
    else
    begin
      T := ParseXrefStreamAt(Ofs);
      try
        MergeTrailer(T);
        if (T.Get('Prev') <> nil) and (T.Get('Prev').Kind = pkNumber) then
          Ofs := Trunc(T.Get('Prev').Num)
        else
          Ofs := -1;
      finally
        T.Free;
      end;
    end;
  end;
end;

function TPdfFile.ParseXrefTableAt(var L: TPdfLexer): TPdfObj;
var
  First, Cnt, I, Guard: Integer;
  Ofs: Int64;
  Gen: Integer;
  Typ: string;
  P: Integer;
begin
  LexNext(L);
  Guard := 0;
  while (L.Tok = ptNumber) and (Guard < 100000) do
  begin
    Inc(Guard);
    First := Trunc(Min(L.TokNum, PdfMaxObjects));
    LexNext(L);
    if L.Tok <> ptNumber then PdfFail('bad xref subsection');
    Cnt := Trunc(Min(L.TokNum, PdfMaxObjects));
    if Int64(First) + Cnt > PdfMaxObjects then PdfFail('bad xref subsection');
    (* entries are fixed 20-byte lines, but read them as tokens to tolerate
       sloppy line endings *)
    P := L.Pos;
    for I := 0 to Cnt - 1 do
    begin
      LexInit(L, FData, P, Length(FData));
      LexNext(L);
      if L.Tok <> ptNumber then PdfFail('bad xref entry');
      Ofs := Trunc(L.TokNum);
      LexNext(L);
      if L.Tok <> ptNumber then PdfFail('bad xref entry');
      Gen := Trunc(Min(L.TokNum, 65535));
      LexNext(L);
      if L.Tok <> ptKeyword then PdfFail('bad xref entry');
      Typ := L.TokStr;
      P := L.Pos;
      (* a broken first subsection "0 N" that really starts at 1 *)
      if (Typ = 'n') and (Ofs > 0) then
        SetEntry(First + I, 1, Ofs, Gen)
      else if Typ <> 'f' then
        PdfFail('bad xref entry type');
    end;
    LexInit(L, FData, P, Length(FData));
    LexNext(L);
  end;
  if not ((L.Tok = ptKeyword) and (L.TokStr = 'trailer')) then PdfFail('xref trailer missing');
  LexNext(L);
  Result := ParseObj(L);
  if Result.Kind <> pkDict then
  begin
    Result.Free;
    PdfFail('bad trailer');
  end;
end;

function GetBE(const D: TBytes; P, N: Integer): Int64;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to N - 1 do
    if P + I < Length(D) then Result := (Result shl 8) or D[P + I];
end;

function TPdfFile.ParseXrefStreamAt(Ofs: Int64): TPdfObj;
var
  S: TPdfObj;
  WArr, Idx: TPdfObj;
  W: array[0..2] of Integer;
  D: TBytes;
  RowLen, Row, Rows, Seg, First, Cnt, I, Typ, Gen: Integer;
  F2: Int64;
  Sd: TPdfStreamData;
begin
  if not ParseIndirectAt(Ofs, -1, S) then PdfFail('xref stream not found');
  if (S.Kind <> pkStream) or not S.Get('Type').IsName('XRef') then
  begin
    S.Free;
    PdfFail('bad xref stream');
  end;
  try
    WArr := S.Get('W');
    if (WArr = nil) or (WArr.Kind <> pkArray) or (WArr.Count < 3) then PdfFail('bad /W');
    for I := 0 to 2 do
    begin
      W[I] := WArr.Item(I).AsInt;
      if (W[I] < 0) or (W[I] > 8) then PdfFail('bad /W');
    end;
    RowLen := W[0] + W[1] + W[2];
    if RowLen = 0 then PdfFail('bad /W');
    (* xref streams are never encrypted *)
    Sd := DecodeStream(S);
    D := Sd.Data;
    Rows := Length(D) div RowLen;
    Idx := S.Get('Index');
    Row := 0;
    Seg := 0;
    while True do
    begin
      if (Idx <> nil) and (Idx.Kind = pkArray) then
      begin
        if Seg * 2 + 1 >= Idx.Count then Break;
        First := Idx.Item(Seg * 2).AsInt;
        Cnt := Idx.Item(Seg * 2 + 1).AsInt;
      end
      else
      begin
        if Seg > 0 then Break;
        First := 0;
        Cnt := S.Get('Size').AsInt;
      end;
      Inc(Seg);
      if (First < 0) or (Cnt < 0) or (Int64(First) + Cnt > PdfMaxObjects) then PdfFail('bad /Index');
      for I := 0 to Cnt - 1 do
      begin
        if Row >= Rows then Break;
        if W[0] = 0 then Typ := 1 else Typ := GetBE(D, Row * RowLen, W[0]);
        F2 := GetBE(D, Row * RowLen + W[0], W[1]);
        Gen := GetBE(D, Row * RowLen + W[0] + W[1], W[2]);
        case Typ of
          1: if F2 > 0 then SetEntry(First + I, 1, F2, Gen);
          2: SetEntry(First + I, 2, F2, Gen);
        end;
        Inc(Row);
      end;
    end;
    Result := S;
  except
    S.Free;
    raise;
  end;
end;

(* Scans the file for "N G obj" headers (later definitions win) *)
procedure TPdfFile.ScanObjects;
var
  I, J, K, NumEnd, NumStart, GenStart, GenEnd, Num, Gen: Integer;
  Cnt: Integer;
  function IsDigit(B: Byte): Boolean;
  begin
    IsDigit := (B >= Ord('0')) and (B <= Ord('9'));
  end;
begin
  if FScanned then Exit;
  FScanned := True;
  SetLength(FScanXref, 0);
  Cnt := 0;
  I := FindForward(FData, 'obj', 0, Length(FData));
  while I >= 0 do
  begin
    (* "obj" must be followed by a delimiter or whitespace or end *)
    if ((I + 3 >= Length(FData)) or IsPdfWhite(FData[I + 3]) or IsPdfDelim(FData[I + 3])) and
      (I > 0) and (IsPdfWhite(FData[I - 1])) then
    begin
      J := I - 1;
      while (J >= 0) and IsPdfWhite(FData[J]) do Dec(J);
      K := J;
      while (J >= 0) and IsDigit(FData[J]) do Dec(J);
      if (K > J) and (K - J <= 5) and (J >= 0) and IsPdfWhite(FData[J]) then
      begin
        GenStart := J + 1;
        Gen := 0;
        for GenEnd := GenStart to K do Gen := Gen * 10 + FData[GenEnd] - Ord('0');
        while (J >= 0) and IsPdfWhite(FData[J]) do Dec(J);
        NumEnd := J;
        while (J >= 0) and IsDigit(FData[J]) do Dec(J);
        NumStart := J + 1;
        if (NumEnd >= NumStart) and (NumEnd - NumStart < 8) and
          ((J < 0) or IsPdfWhite(FData[J]) or IsPdfDelim(FData[J])) then
        begin
          Num := 0;
          for K := NumStart to NumEnd do Num := Num * 10 + FData[K] - Ord('0');
          if Num < PdfMaxObjects then
          begin
            if Num >= Length(FScanXref) then
            begin
              K := Length(FScanXref);
              SetLength(FScanXref, Max(Num + 1, K * 2 + 64));
              for J := K to High(FScanXref) do FScanXref[J].Kind := 0;
            end;
            FScanXref[Num].Kind := 1;
            FScanXref[Num].Ofs := NumStart;
            FScanXref[Num].Gen := Gen;
            Inc(Cnt);
          end;
        end;
      end;
    end;
    I := FindForward(FData, 'obj', I + 3, Length(FData));
  end;
  if Cnt = 0 then SetLength(FScanXref, 0);
end;

procedure TPdfFile.Reconstruct;
var
  I, P, N, K: Integer;
  L: TPdfLexer;
  T, O, Typ: TPdfObj;
  Sd: TPdfStreamData;
  HL: TPdfLexer;
  Nums: array of Integer;
begin
  FRecovered := True;
  (* forget what the damaged xref said *)
  for I := 0 to High(FCache) do FreeAndNil(FCache[I]);
  SetLength(FXref, 0);
  SetLength(FCache, 0);
  SetLength(FLoading, 0);
  FStmNum := -1;
  FTrailer.Free;
  FTrailer := TPdfObj.Create(pkDict);
  ScanObjects;
  EnsureSize(Length(FScanXref));
  for I := 0 to High(FScanXref) do
    if FScanXref[I].Kind = 1 then
    begin
      FXref[I] := FScanXref[I];
    end;
  (* trailers: newest last in the file, so walk backwards and merge *)
  P := FindBackwards(FData, 'trailer', Length(FData) - 7, 0);
  while P >= 0 do
  begin
    LexInit(L, FData, P + 7, Length(FData));
    LexNext(L);
    if L.Tok = ptDictOpen then
    begin
      try
        T := ParseObj(L);
        try
          if T.Kind = pkDict then MergeTrailer(T);
        finally
          T.Free;
        end;
      except
        on E: EImgFormat do ;
      end;
    end;
    P := FindBackwards(FData, 'trailer', P - 1, 0);
  end;
  (* object streams and xref streams found by the scan *)
  for I := High(FXref) downto 0 do
  begin
    if FXref[I].Kind <> 1 then Continue;
    O := GetObjOrNil(I);
    if (O = nil) or (O.Kind <> pkStream) then Continue;
    Typ := O.Get('Type');
    if Typ.IsName('XRef') then
      MergeTrailer(O)
    else if Typ.IsName('ObjStm') then
    begin
      try
        Sd := DecodeStream(O);
        N := O.Get('N').AsInt;
        if (N <= 0) or (N > 100000) then Continue;
        SetLength(Nums, N);
        LexInit(HL, Sd.Data, 0, Length(Sd.Data));
        LexNext(HL);
        for K := 0 to N - 1 do
        begin
          if HL.Tok <> ptNumber then Break;
          Nums[K] := Trunc(Min(HL.TokNum, PdfMaxObjects - 1));
          LexNext(HL);
          if HL.Tok <> ptNumber then Break;
          LexNext(HL);
          if (Nums[K] >= 0) and ((Nums[K] >= Length(FXref)) or (FXref[Nums[K]].Kind = 0)) then
            SetEntry(Nums[K], 2, I, K);
        end;
      except
        on E: EPdfEncrypted do raise;
        on E: Exception do ;
      end;
    end;
  end;
  (* no trailer with a /Root: look for the catalog *)
  if FTrailer.Get('Root') = nil then
    for I := 0 to High(FXref) do
    begin
      if FXref[I].Kind = 0 then Continue;
      O := GetObjOrNil(I);
      if (O <> nil) and (O.Kind = pkDict) and O.Get('Type').IsName('Catalog') then
      begin
        T := TPdfObj.Create(pkRef);
        T.RefNum := I;
        T.RefGen := 0;
        FTrailer.DictAdd('Root', T);
        Break;
      end;
    end;
  if FTrailer.Get('Root') = nil then PdfFail('no document catalog found');
end;

function TPdfFile.ParseIndirectAt(Ofs: Int64; ExpectNum: Integer; out Obj: TPdfObj): Boolean;
var
  L: TPdfLexer;
  Num, Gen: Integer;
begin
  Result := False;
  Obj := nil;
  if (Ofs < 0) or (Ofs >= Length(FData)) then Exit;
  LexInit(L, FData, Ofs, Length(FData));
  LexNext(L);
  if (L.Tok <> ptNumber) or not L.TokIsInt then Exit;
  Num := Trunc(Min(L.TokNum, MaxInt));
  if (ExpectNum >= 0) and (Num <> ExpectNum) then Exit;
  LexNext(L);
  if L.Tok <> ptNumber then Exit;
  Gen := Trunc(Min(L.TokNum, 65535));
  LexNext(L);
  if not ((L.Tok = ptKeyword) and (L.TokStr = 'obj')) then Exit;
  LexNext(L);
  Obj := ParseObj(L);
  Obj.ObjNum := Num;
  Obj.ObjGen := Gen;
  if (Obj.Kind = pkDict) and (L.Tok = ptKeyword) and (L.TokStr = 'stream') then
  begin
    try
      ReadStreamBody(L, Obj);
    except
      Obj.Free;
      Obj := nil;
      raise;
    end;
  end;
  Result := True;
end;

procedure TPdfFile.ReadStreamBody(var L: TPdfLexer; Dict: TPdfObj);
var
  P, Len, E, Q: Integer;
  LenObj: TPdfObj;
  Ok: Boolean;
begin
  (* L.Pos is right after "stream" *)
  P := L.Pos;
  if (P < Length(FData)) and (FData[P] = 13) then Inc(P);
  if (P < Length(FData)) and (FData[P] = 10) then Inc(P);
  Len := -1;
  LenObj := Dict.Get('Length');
  if LenObj <> nil then
  begin
    if LenObj.Kind = pkRef then
    begin
      try
        if (LenObj.RefNum >= 0) and (LenObj.RefNum < Length(FLoading)) and FLoading[LenObj.RefNum] then
          LenObj := nil
        else
          LenObj := Resolve(LenObj);
      except
        on E: EPdfEncrypted do raise;
        on E: Exception do LenObj := nil;
      end;
    end;
    if (LenObj <> nil) and (LenObj.Kind = pkNumber) then Len := LenObj.AsInt;
  end;
  Ok := False;
  if (Len >= 0) and (Int64(P) + Len <= Length(FData)) then
  begin
    (* "endstream" should follow (after optional EOL) *)
    Q := P + Len;
    while (Q < Length(FData)) and IsPdfWhite(FData[Q]) and (Q < P + Len + 4) do Inc(Q);
    Ok := (Q + 9 <= Length(FData)) and (FindForward(FData, 'endstream', Q, Q) = Q);
  end;
  if not Ok then
  begin
    E := FindForward(FData, 'endstream', P, Length(FData));
    if E < 0 then
    begin
      (* truncated file: take everything *)
      E := Length(FData);
      Warn('stream without endstream (truncated file)');
    end;
    Len := E - P;
    (* drop the EOL before endstream *)
    if (Len > 0) and (FData[P + Len - 1] = 10) then Dec(Len);
    if (Len > 0) and (FData[P + Len - 1] = 13) then Dec(Len);
    if Len < 0 then Len := 0;
  end;
  Dict.Kind := pkStream;
  Dict.StreamOfs := P;
  Dict.StreamLen := Len;
end;

function TPdfFile.LoadFromObjStm(StmNum, Index, Num: Integer): TPdfObj;
var
  S: TPdfObj;
  N, I, Ofs: Integer;
  L: TPdfLexer;
  Sd: TPdfStreamData;
begin
  Result := nil;
  if FStmNum <> StmNum then
  begin
    FStmNum := -1;
    if (StmNum < 0) or (StmNum >= Length(FXref)) or (FXref[StmNum].Kind <> 1) then Exit;
    S := GetObj(StmNum);
    if (S = nil) or (S.Kind <> pkStream) then Exit;
    Sd := DecodeStream(S);
    FStmData := Sd.Data;
    N := S.Get('N').AsInt;
    FStmFirst := S.Get('First').AsInt;
    if (N < 0) or (N > 1000000) or (FStmFirst < 0) then Exit;
    SetLength(FStmOfs, N);
    SetLength(FStmNums, N);
    LexInit(L, FStmData, 0, Min(Length(FStmData), FStmFirst));
    LexNext(L);
    for I := 0 to N - 1 do
    begin
      if L.Tok <> ptNumber then
      begin
        SetLength(FStmOfs, I);
        SetLength(FStmNums, I);
        Break;
      end;
      FStmNums[I] := Trunc(Min(L.TokNum, MaxInt));
      LexNext(L);
      FStmOfs[I] := Trunc(Min(L.TokNum, MaxInt));
      LexNext(L);
    end;
    FStmNum := StmNum;
  end;
  (* the index is a hint; check the object number *)
  if (Index < 0) or (Index >= Length(FStmNums)) or (FStmNums[Index] <> Num) then
  begin
    Index := -1;
    for I := 0 to High(FStmNums) do
      if FStmNums[I] = Num then
      begin
        Index := I;
        Break;
      end;
    if Index < 0 then Exit;
  end;
  Ofs := FStmFirst + FStmOfs[Index];
  if (Ofs < 0) or (Ofs >= Length(FStmData)) then Exit;
  LexInit(L, FStmData, Ofs, Length(FStmData));
  LexNext(L);
  Result := ParseObj(L);
  Result.ObjNum := Num;
  Result.ObjGen := 0;
  (* objects inside an object stream are not decrypted separately and
     cannot be streams *)
  if Result.Kind = pkStream then Result.Kind := pkDict;
end;

function TPdfFile.LoadObject(Num: Integer): TPdfObj;
var
  E: TXrefEntry;
begin
  Result := nil;
  E := FXref[Num];
  case E.Kind of
    1:
      begin
        if not ParseIndirectAt(E.Ofs, Num, Result) then
          if (FHeaderOfs = 0) or not ParseIndirectAt(E.Ofs + FHeaderOfs, Num, Result) then
          begin
            (* wrong offset: use the scanned position *)
            ScanObjects;
            if (Num < Length(FScanXref)) and (FScanXref[Num].Kind = 1) and
              (FScanXref[Num].Ofs <> E.Ofs) then
              ParseIndirectAt(FScanXref[Num].Ofs, Num, Result);
          end;
      end;
    2:
      Result := LoadFromObjStm(E.Ofs, E.Gen, Num);
  end;
end;

function TPdfFile.GetObjOrNil(Num: Integer): TPdfObj;
begin
  try
    Result := GetObj(Num);
  except
    on E: EPdfEncrypted do raise;
    on E: Exception do Result := nil;
  end;
end;

function TPdfFile.GetObj(Num: Integer): TPdfObj;
begin
  Result := nil;
  if (Num < 0) or (Num >= PdfMaxObjects) then Exit;
  if (Num >= Length(FXref)) or (FXref[Num].Kind = 0) then
  begin
    (* not in the xref: maybe the scan knows it *)
    if FRecovered then Exit;
    ScanObjects;
    if (Num < Length(FScanXref)) and (FScanXref[Num].Kind = 1) then
    begin
      EnsureSize(Num + 1);
      FXref[Num] := FScanXref[Num];
    end
    else
      Exit;
  end;
  if FCache[Num] <> nil then
  begin
    Result := FCache[Num];
    Exit;
  end;
  if FLoading[Num] then Exit; (* reference loop *)
  FLoading[Num] := True;
  try
    Result := LoadObject(Num);
  finally
    FLoading[Num] := False;
  end;
  if Result <> nil then
  begin
    if FCache[Num] <> nil then
    begin
      Result.Free;
      Result := FCache[Num];
    end
    else
      FCache[Num] := Result;
  end;
end;

function TPdfFile.Resolve(O: TPdfObj): TPdfObj;
var
  Guard: Integer;
begin
  Result := O;
  Guard := 0;
  while (Result <> nil) and (Result.Kind = pkRef) and (Guard < 32) do
  begin
    Result := GetObj(Result.RefNum);
    Inc(Guard);
  end;
  if (Result <> nil) and (Result.Kind = pkRef) then Result := nil;
end;

function TPdfFile.DictGet(D: TPdfObj; const Key: string): TPdfObj;
begin
  D := Resolve(D);
  if (D = nil) or not (D.Kind in [pkDict, pkStream]) then
    Result := nil
  else
    Result := Resolve(D.Get(Key));
end;

function TPdfFile.DictInt(D: TPdfObj; const Key: string; Def: Integer): Integer;
var
  V: TPdfObj;
begin
  V := DictGet(D, Key);
  if (V <> nil) and (V.Kind in [pkNumber, pkBool]) then Result := V.AsInt else Result := Def;
end;

function TPdfFile.DictNum(D: TPdfObj; const Key: string; Def: Double): Double;
var
  V: TPdfObj;
begin
  V := DictGet(D, Key);
  if (V <> nil) and (V.Kind = pkNumber) then Result := V.Num else Result := Def;
end;

function TPdfFile.DictName(D: TPdfObj; const Key: string): string;
var
  V: TPdfObj;
begin
  V := DictGet(D, Key);
  if (V <> nil) and (V.Kind = pkName) then Result := V.Str else Result := '';
end;

function TPdfFile.Root: TPdfObj;
begin
  Result := Resolve(FTrailer.Get('Root'));
end;

function TPdfFile.RawStream(S: TPdfObj): TBytes;
begin
  Result := nil;
  if (S = nil) or (S.Kind <> pkStream) then Exit;
  if S.HasOwnData then
  begin
    Result := S.OwnData;
    Exit;
  end;
  if (S.StreamOfs < 0) or (S.StreamLen <= 0) or (Int64(S.StreamOfs) + S.StreamLen > Length(FData)) then Exit;
  SetLength(Result, S.StreamLen);
  Move(FData[S.StreamOfs], Result[0], S.StreamLen);
end;

(* ---------------------------------------------------------------- crypto *)

function IntToLE4(V: Integer): TBytes;
begin
  Result := nil;
  SetLength(Result, 4);
  Result[0] := V and $FF;
  Result[1] := (V shr 8) and $FF;
  Result[2] := (V shr 16) and $FF;
  Result[3] := (V shr 24) and $FF;
end;

function PadArray: TBytes;
begin
  Result := nil;
  SetLength(Result, 32);
  Move(PadBytes[0], Result[0], 32);
end;

function SameBytes(const A, B: TBytes; N: Integer): Boolean;
var
  I: Integer;
begin
  Result := (Length(A) >= N) and (Length(B) >= N);
  if not Result then Exit;
  for I := 0 to N - 1 do
    if A[I] <> B[I] then
    begin
      Result := False;
      Exit;
    end;
end;

(* ISO 32000-2 algorithm 2.B (R6) with an empty password *)
function Hash2B(const Salt, UData: TBytes): TBytes;
var
  K, K1, E, Blk: TBytes;
  Round, I, Sum, Last: Integer;
begin
  K := SHA256Bytes(ConcatBytes(Salt, UData));
  Round := 0;
  while True do
  begin
    Blk := ConcatBytes(K, UData);   (* password is empty *)
    SetLength(K1, Length(Blk) * 64);
    for I := 0 to 63 do Move(Blk[0], K1[I * Length(Blk)], Length(Blk));
    E := AesCbcEncryptNoPad(CopyBytes(K, 0, 16), CopyBytes(K, 16, 16), K1);
    Sum := 0;
    for I := 0 to 15 do Inc(Sum, E[I]);
    case Sum mod 3 of
      0: K := SHA256Bytes(E);
      1: K := SHA384Bytes(E);
    else
      K := SHA512Bytes(E);
    end;
    Inc(Round);
    Last := E[Length(E) - 1];
    if (Round >= 64) and (Last <= Round - 32) then Break;
    if Round > 2000 then Break;
  end;
  Result := CopyBytes(K, 0, 32);
end;

procedure TPdfFile.SetupEncryption;
var
  Enc, CF, StdCF, IdArr, O, U, UE, IdObj: TPdfObj;
  V, R, KeyLen, P, I, J: Integer;
  Filter, CFM, StmF: string;
  Buf, H, Key, Test, Tmp, X: TBytes;
  EncMeta: Boolean;
  Ok: Boolean;
begin
  Enc := FTrailer.Get('Encrypt');
  if Enc = nil then Exit;
  if Enc.Kind = pkRef then FEncryptNum := Enc.RefNum;
  Enc := Resolve(Enc);
  if (Enc = nil) or (Enc.Kind <> pkDict) then Exit;
  FEncrypted := True;
  Filter := DictName(Enc, 'Filter');
  if Filter <> 'Standard' then
    raise EPdfEncrypted.Create('PDF: this file is encrypted with the "' + Filter +
      '" security handler, which is not supported');
  V := DictInt(Enc, 'V', 0);
  R := DictInt(Enc, 'R', 0);
  KeyLen := DictInt(Enc, 'Length', 40) div 8;
  if V = 1 then KeyLen := 5;
  if (KeyLen < 5) or (KeyLen > 16) then KeyLen := 16;
  P := DictInt(Enc, 'P', 0);
  O := DictGet(Enc, 'O');
  U := DictGet(Enc, 'U');
  if (O = nil) or (U = nil) or (O.Kind <> pkString) or (U.Kind <> pkString) then
    raise EPdfEncrypted.Create('PDF: damaged encryption dictionary');
  EncMeta := True;
  if (DictGet(Enc, 'EncryptMetadata') <> nil) and (DictGet(Enc, 'EncryptMetadata').Kind = pkBool) then
    EncMeta := DictGet(Enc, 'EncryptMetadata').Num <> 0;
  FCryptAES := False;
  FCryptStmIdentity := False;
  if V >= 4 then
  begin
    StmF := DictName(Enc, 'StmF');
    if (StmF = '') or (StmF = 'Identity') then
      FCryptStmIdentity := True
    else
    begin
      CF := DictGet(Enc, 'CF');
      StdCF := DictGet(CF, StmF);
      CFM := DictName(StdCF, 'CFM');
      if (CFM = 'AESV2') or (CFM = 'AESV3') then FCryptAES := True
      else if CFM = 'None' then FCryptStmIdentity := True;
      if (StdCF <> nil) and (DictInt(StdCF, 'Length', 0) > 0) and (V = 4) then
      begin
        KeyLen := DictInt(StdCF, 'Length', 16);
        if KeyLen > 16 then KeyLen := KeyLen div 8;  (* some writers use bits *)
        if (KeyLen < 5) or (KeyLen > 16) then KeyLen := 16;
      end;
    end;
  end;
  if (V = 5) or (R >= 5) then
  begin
    (* AES-256 *)
    FCryptV5 := True;
    FCryptAES := True;
    if Length(U.Bytes) < 48 then raise EPdfEncrypted.Create('PDF: damaged encryption dictionary');
    UE := DictGet(Enc, 'UE');
    if (UE = nil) or (UE.Kind <> pkString) or (Length(UE.Bytes) < 32) then
      raise EPdfEncrypted.Create('PDF: damaged encryption dictionary');
    if R >= 6 then
    begin
      H := Hash2B(CopyBytes(U.Bytes, 32, 8), nil);
      Ok := SameBytes(H, U.Bytes, 32);
      if Ok then H := Hash2B(CopyBytes(U.Bytes, 40, 8), nil);
    end
    else
    begin
      H := SHA256Bytes(CopyBytes(U.Bytes, 32, 8));
      Ok := SameBytes(H, U.Bytes, 32);
      if Ok then H := SHA256Bytes(CopyBytes(U.Bytes, 40, 8));
    end;
    if not Ok then
      raise EPdfEncrypted.Create('PDF: this file is protected by a password; ' +
        'only files that open without a password are supported');
    SetLength(Tmp, 16);
    FillChar(Tmp[0], 16, 0);
    FCryptKey := AesCbcDecryptIV(H, Tmp, CopyBytes(UE.Bytes, 0, 32));
    Exit;
  end;
  if not (R in [2, 3, 4]) then
    raise EPdfEncrypted.Create(Format('PDF: unsupported encryption revision %d', [R]));
  (* algorithm 2 *)
  Buf := PadArray;
  Buf := ConcatBytes(Buf, CopyBytes(O.Bytes, 0, 32));
  Buf := ConcatBytes(Buf, IntToLE4(P));
  IdArr := DictGet(FTrailer, 'ID');
  X := nil;
  if (IdArr <> nil) and (IdArr.Kind = pkArray) and (IdArr.Count > 0) then
  begin
    IdObj := Resolve(IdArr.Item(0));
    if (IdObj <> nil) and (IdObj.Kind = pkString) then X := IdObj.Bytes;
  end;
  Buf := ConcatBytes(Buf, X);
  if (R >= 4) and not EncMeta then Buf := ConcatBytes(Buf, IntToLE4(-1));
  H := MD5Bytes(Buf);
  if R >= 3 then
    for I := 1 to 50 do H := MD5Bytes(CopyBytes(H, 0, KeyLen));
  Key := CopyBytes(H, 0, KeyLen);
  (* check the empty user password (algorithms 4 / 5) *)
  if R = 2 then
  begin
    Test := RC4Crypt(Key, PadArray);
    Ok := SameBytes(Test, U.Bytes, 32);
  end
  else
  begin
    Test := MD5Bytes(ConcatBytes(PadArray, X));
    Test := RC4Crypt(Key, Test);
    for I := 1 to 19 do
    begin
      SetLength(Tmp, Length(Key));
      for J := 0 to High(Key) do Tmp[J] := Key[J] xor I;
      Test := RC4Crypt(Tmp, Test);
    end;
    Ok := SameBytes(Test, U.Bytes, 16);
  end;
  if not Ok then
    raise EPdfEncrypted.Create('PDF: this file is protected by a password; ' +
      'only files that open without a password are supported');
  FCryptKey := Key;
end;

function TPdfFile.DecryptBytes(const D: TBytes; ObjNum, ObjGen: Integer): TBytes;
var
  K: TBytes;
  N: Integer;
begin
  if FCryptV5 then
  begin
    Result := AesCbcDecrypt(FCryptKey, D, True);
    Exit;
  end;
  N := Length(FCryptKey);
  K := ConcatBytes(FCryptKey, nil);
  SetLength(K, N + 5);
  K[N] := ObjNum and $FF;
  K[N + 1] := (ObjNum shr 8) and $FF;
  K[N + 2] := (ObjNum shr 16) and $FF;
  K[N + 3] := ObjGen and $FF;
  K[N + 4] := (ObjGen shr 8) and $FF;
  if FCryptAES then
  begin
    SetLength(K, N + 9);
    K[N + 5] := $73; K[N + 6] := $41; K[N + 7] := $6C; K[N + 8] := $54; (* "sAlT" *)
  end;
  K := CopyBytes(MD5Bytes(K), 0, Min(N + 5, 16));
  if FCryptAES then
    Result := AesCbcDecrypt(K, D, True)
  else
    Result := RC4Crypt(K, D);
end;

(* ---------------------------------------------------------------- streams *)

function TPdfFile.DecodeStream(S: TPdfObj; MaxOut: Integer): TPdfStreamData;
var
  D: TBytes;
  Filters, Parms, F, Pm: TPdfObj;
  I, NF: Integer;
  FName: string;
  function FilterAt(K: Integer): TPdfObj;
  begin
    if Filters = nil then FilterAt := nil
    else if Filters.Kind = pkName then
    begin
      if K = 0 then FilterAt := Filters else FilterAt := nil;
    end
    else FilterAt := Resolve(Filters.Item(K));
  end;
  function ParmAt(K: Integer): TPdfObj;
  begin
    if Parms = nil then ParmAt := nil
    else if Parms.Kind = pkDict then
    begin
      if K = 0 then ParmAt := Parms else ParmAt := nil;
    end
    else if Parms.Kind = pkArray then ParmAt := Resolve(Parms.Item(K))
    else ParmAt := nil;
  end;
begin
  Result.Data := nil;
  Result.ImageFilter := '';
  Result.ImageParms := nil;
  if (S = nil) or (S.Kind <> pkStream) then Exit;
  D := RawStream(S);
  if FEncrypted and not S.HasOwnData and (S.ObjNum >= 0) and (S.ObjNum <> FEncryptNum) and
    not FCryptStmIdentity and not S.Get('Type').IsName('XRef') then
    D := DecryptBytes(D, S.ObjNum, S.ObjGen);
  Filters := Resolve(S.Get('Filter'));
  if Filters = nil then Filters := Resolve(S.Get('F'));  (* inline image abbreviation *)
  Parms := Resolve(S.Get('DecodeParms'));
  if Parms = nil then Parms := Resolve(S.Get('DP'));
  if (Filters <> nil) and not (Filters.Kind in [pkName, pkArray]) then Filters := nil;
  if Filters = nil then NF := 0
  else if Filters.Kind = pkName then NF := 1
  else NF := Filters.Count;
  for I := 0 to NF - 1 do
  begin
    F := FilterAt(I);
    if (F = nil) or (F.Kind <> pkName) then Continue;
    FName := F.Str;
    Pm := ParmAt(I);
    if (FName = 'FlateDecode') or (FName = 'Fl') then
    begin
      D := PdfDecodeFlate(D);
      if DictInt(Pm, 'Predictor', 1) > 1 then
        D := PdfApplyPredictor(D, DictInt(Pm, 'Predictor', 1), DictInt(Pm, 'Colors', 1),
          DictInt(Pm, 'BitsPerComponent', 8), DictInt(Pm, 'Columns', 1));
    end
    else if (FName = 'LZWDecode') or (FName = 'LZW') then
    begin
      D := PdfDecodeLZW(D, DictInt(Pm, 'EarlyChange', 1));
      if DictInt(Pm, 'Predictor', 1) > 1 then
        D := PdfApplyPredictor(D, DictInt(Pm, 'Predictor', 1), DictInt(Pm, 'Colors', 1),
          DictInt(Pm, 'BitsPerComponent', 8), DictInt(Pm, 'Columns', 1));
    end
    else if (FName = 'ASCIIHexDecode') or (FName = 'AHx') then
      D := PdfDecodeAsciiHex(D)
    else if (FName = 'ASCII85Decode') or (FName = 'A85') then
      D := PdfDecodeAscii85(D)
    else if (FName = 'RunLengthDecode') or (FName = 'RL') then
      D := PdfDecodeRunLength(D)
    else if (FName = 'DCTDecode') or (FName = 'DCT') or (FName = 'JPXDecode') or
      (FName = 'CCITTFaxDecode') or (FName = 'CCF') or (FName = 'JBIG2Decode') then
    begin
      if FName = 'DCT' then FName := 'DCTDecode';
      if FName = 'CCF' then FName := 'CCITTFaxDecode';
      Result.ImageFilter := FName;
      Result.ImageParms := Pm;
      Break;
    end
    else if FName = 'Crypt' then
      (* identity crypt filter: nothing to do *)
    else
      PdfFail('unsupported filter ' + FName);
    if (MaxOut >= 0) and (Length(D) > MaxOut) then SetLength(D, MaxOut);
  end;
  Result.Data := D;
end;

end.
