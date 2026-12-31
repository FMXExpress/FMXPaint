unit ImgType1Font;

(*
  FMXPaint - pdf14: Type 1 font programs (Adobe "Adobe Type 1 Font
  Format", 1990), pure Pascal, for the PDF renderer.

  - PFB segments, PFA, and the clear / encrypted / trailer parts of a PDF
    /FontFile stream (/Length1, /Length2); the encrypted part may be
    binary or hexadecimal;
  - eexec decryption (r = 55665) and charstring decryption (r = 4330,
    /lenIV bytes skipped; lenIV -1 = not encrypted);
  - the clear text: /FontMatrix, /FontName, /Encoding (StandardEncoding or
    "dup code /name put" entries); the private part: /lenIV, /Subrs (dup
    i n RD ... NP) and /CharStrings (/name n RD ... ND; RD and -| both);
  - the Type 1 charstring interpreter: hsbw / sbw, the path operators,
    closepath, callsubr / return, div, the flex OtherSubrs 0..2 (the
    seven flex points become two curves) and hint replacement (3), pop,
    setcurrentpoint, seac (base and accent glyphs from the Standard
    encoding, placed at adx - asb, ady); hints are ignored.
  Outlines come out as TCurvePath in character space units (y up);
  FontMatrix (normally 0.001) maps them to text space.

  Compiles with Free Pascal ({$MODE DELPHI}) and Delphi 11+.
  pdf16: charstrings and Subrs whose ND / NP is missing keep the next
  entry.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgSvgRaster, ImgPdfGlyphs;

type
  TT1Bytes = array of TBytes;

  TType1Font = class
  private
    FOk: Boolean;
    FSubrs: TT1Bytes;
    FGlyphNames: TStringList;    (* sorted; Objects = index into FGlyphs *)
    FGlyphs: TT1Bytes;
    FEncoding: TGlyphNameArray;
    FHasEncoding: Boolean;
    FLenIV: Integer;
    FMatrix: array[0..5] of Double;
    FName: string;
    procedure ParseClear(const S: TBytes);
    procedure ParsePrivate(const D: TBytes);
    function Decrypt(const D: TBytes; R: Word; Skip: Integer): TBytes;
  public
    constructor Create;
    destructor Destroy; override;
    (* Len1 / Len2: the PDF /Length1 and /Length2 (0 = find them) *)
    function Load(const Data: TBytes; Len1, Len2: Integer): Boolean;
    function GlyphIndex(const GlyphName: string): Integer;
    function GlyphPathByName(const GlyphName: string; Path: TCurvePath; out Width: Double): Boolean;
    function GlyphPath(Index: Integer; Path: TCurvePath; out Width: Double): Boolean;
    function EncodingName(Code: Integer): string;
    procedure FontMatrix(out M: TAffine);
    function GlyphCount: Integer;
    function GlyphNameAt(I: Integer): string;
    property Loaded: Boolean read FOk;
    property HasEncoding: Boolean read FHasEncoding;
    property Name: string read FName;
  end;

implementation

constructor TType1Font.Create;
begin
  inherited Create;
  FGlyphNames := TStringList.Create;
  FGlyphNames.CaseSensitive := True;
  FMatrix[0] := 0.001; FMatrix[1] := 0; FMatrix[2] := 0;
  FMatrix[3] := 0.001; FMatrix[4] := 0; FMatrix[5] := 0;
  FLenIV := 4;
end;

destructor TType1Font.Destroy;
begin
  FGlyphNames.Free;
  inherited;
end;

function TType1Font.Decrypt(const D: TBytes; R: Word; Skip: Integer): TBytes;
var
  I: Integer;
  C: Byte;
  RR: Cardinal;
begin
  Result := nil;
  SetLength(Result, Max(0, Length(D) - Skip));
  RR := R;
  for I := 0 to High(D) do
  begin
    C := D[I];
    if I >= Skip then Result[I - Skip] := C xor Byte(RR shr 8);
    RR := ((C + RR) * 52845 + 22719) and $FFFF;
  end;
end;

function IsWhite(B: Byte): Boolean; inline;
begin
  Result := (B = 32) or (B = 9) or (B = 10) or (B = 13) or (B = 12) or (B = 0);
end;

function IsDelim(B: Byte): Boolean; inline;
begin
  Result := (B = Ord('/')) or (B = Ord('[')) or (B = Ord(']')) or (B = Ord('{')) or
    (B = Ord('}')) or (B = Ord('(')) or (B = Ord(')')) or (B = Ord('<')) or (B = Ord('>')) or
    (B = Ord('%'));
end;

type
  TT1Lex = record
    D: TBytes;
    P: Integer;
  end;

(* next token: names come back with their '/'; strings as '(' *)
function NextTok(var L: TT1Lex): string;
var
  Q, Depth: Integer;
begin
  Result := '';
  while L.P < Length(L.D) do
  begin
    if IsWhite(L.D[L.P]) then Inc(L.P)
    else if L.D[L.P] = Ord('%') then
    begin
      while (L.P < Length(L.D)) and (L.D[L.P] <> 10) and (L.D[L.P] <> 13) do Inc(L.P);
    end
    else
      Break;
  end;
  if L.P >= Length(L.D) then Exit;
  Q := L.P;
  if L.D[L.P] = Ord('(') then
  begin
    Depth := 0;
    while L.P < Length(L.D) do
    begin
      if L.D[L.P] = Ord('\') then Inc(L.P)
      else if L.D[L.P] = Ord('(') then Inc(Depth)
      else if L.D[L.P] = Ord(')') then
      begin
        Dec(Depth);
        if Depth = 0 then
        begin
          Inc(L.P);
          Break;
        end;
      end;
      Inc(L.P);
    end;
    Result := '(';
    Exit;
  end;
  if (L.D[L.P] = Ord('[')) or (L.D[L.P] = Ord(']')) or (L.D[L.P] = Ord('{')) or (L.D[L.P] = Ord('}')) then
  begin
    Result := Chr(L.D[L.P]);
    Inc(L.P);
    Exit;
  end;
  if L.D[L.P] = Ord('/') then Inc(L.P);
  while (L.P < Length(L.D)) and not IsWhite(L.D[L.P]) and not IsDelim(L.D[L.P]) do Inc(L.P);
  if L.P = Q then
  begin
    Inc(L.P);
    Result := Chr(L.D[Q]);
    Exit;
  end;
  SetLength(Result, L.P - Q);
  for Depth := 0 to L.P - Q - 1 do Result[Depth + 1] := Chr(L.D[Q + Depth]);
end;

function TokNum(const S: string; out V: Double): Boolean;
var
  FS: TFormatSettings;
begin
  FS := FormatSettings;
  FS.DecimalSeparator := '.';
  Result := TryStrToFloat(S, V, FS);
end;

function FindBytes(const D: TBytes; const S: string; From: Integer): Integer;
var
  I, J: Integer;
  Ok: Boolean;
begin
  Result := -1;
  for I := From to Length(D) - Length(S) do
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
  end;
end;

procedure TType1Font.ParseClear(const S: TBytes);
var
  L: TT1Lex;
  T, NameT: string;
  V: Double;
  I, Code: Integer;
begin
  L.D := S;
  L.P := 0;
  repeat
    T := NextTok(L);
    if T = '' then Break;
    if T = '/FontMatrix' then
    begin
      T := NextTok(L);
      if (T = '[') or (T = '{') then
        for I := 0 to 5 do
        begin
          T := NextTok(L);
          if TokNum(T, V) then FMatrix[I] := V;
        end;
    end
    else if T = '/FontName' then
    begin
      T := NextTok(L);
      if (T <> '') and (T[1] = '/') then FName := Copy(T, 2, MaxInt);
    end
    else if T = '/Encoding' then
    begin
      T := NextTok(L);
      if T = 'StandardEncoding' then
      begin
        PdfEncodingNames(peStandard, FEncoding);
        FHasEncoding := True;
      end
      else
      begin
        FHasEncoding := True;
        for I := 0 to 255 do FEncoding[I] := '';
        (* "dup code /name put" up to "readonly def" / "def" *)
        repeat
          T := NextTok(L);
          if (T = '') or (T = 'def') or (T = 'readonly') then Break;
          if T = 'dup' then
          begin
            T := NextTok(L);
            if TokNum(T, V) then
            begin
              Code := Round(V);
              NameT := NextTok(L);
              if (Code >= 0) and (Code <= 255) and (NameT <> '') and (NameT[1] = '/') then
                FEncoding[Code] := Copy(NameT, 2, MaxInt);
            end;
          end;
        until False;
      end;
    end
    else if T = 'eexec' then
      Break;
  until False;
end;

procedure TType1Font.ParsePrivate(const D: TBytes);
var
  L: TT1Lex;
  T, GName: string;
  V: Double;
  N, I, Idx, Len, SaveP: Integer;
  CS: TBytes;

  (* after "n RD" (or -|) one space, then n bytes *)
  function ReadBin(Len: Integer): TBytes;
  begin
    Result := nil;
    NextTok(L); (* RD / -| *)
    Inc(L.P);   (* the single space *)
    if (Len < 0) or (L.P + Len > Length(L.D)) then
    begin
      L.P := Length(L.D);
      Exit;
    end;
    Result := Copy(L.D, L.P, Len);
    Inc(L.P, Len);
  end;

begin
  L.D := D;
  L.P := 0;
  repeat
    T := NextTok(L);
    if T = '' then Break;
    if T = '/lenIV' then
    begin
      T := NextTok(L);
      if TokNum(T, V) then FLenIV := Round(V);
    end
    else if T = '/Subrs' then
    begin
      T := NextTok(L);
      if not TokNum(T, V) then Continue;
      N := Round(V);
      if (N < 0) or (N > 65535) then Continue;
      SetLength(FSubrs, N);
      repeat
        (* dup i n RD <bytes> NP *)
        T := NextTok(L);
        if T = '' then Break;
        if T = 'dup' then
        begin
          T := NextTok(L);
          if not TokNum(T, V) then Break;
          Idx := Round(V);
          T := NextTok(L);
          if not TokNum(T, V) then Break;
          Len := Round(V);
          CS := ReadBin(Len);
          if (Idx >= 0) and (Idx < N) then FSubrs[Idx] := CS;
          (* NP / | (pdf16: may be missing) *)
          SaveP := L.P;
          T := NextTok(L);
          if (T = 'dup') or (T = 'ND') or (T = '|-') or (T = 'def') or (T = '/CharStrings') then L.P := SaveP;
        end
        else if (T = 'def') or (T = 'ND') or (T = '|-') or (T = '/CharStrings') then
        begin
          if T = '/CharStrings' then Dec(L.P, Length(T));
          Break;
        end;
      until False;
    end
    else if T = '/CharStrings' then
    begin
      T := NextTok(L);
      if not TokNum(T, V) then Continue;
      repeat
        T := NextTok(L);
        if (T = '') or (T = 'end') then Break;
        if (Length(T) > 1) and (T[1] = '/') then
        begin
          GName := Copy(T, 2, MaxInt);
          T := NextTok(L);
          if not TokNum(T, V) then Continue;
          Len := Round(V);
          CS := ReadBin(Len);
          I := Length(FGlyphs);
          SetLength(FGlyphs, I + 1);
          FGlyphs[I] := CS;
          FGlyphNames.AddObject(GName, TObject(NativeInt(I)));
          (* ND / |- (pdf16: may be missing: keep the next glyph's name) *)
          SaveP := L.P;
          T := NextTok(L);
          if (T = 'end') or ((Length(T) > 1) and (T[1] = '/')) then L.P := SaveP;
        end;
      until False;
    end;
  until False;
  FGlyphNames.Sorted := True;
end;

function TType1Font.Load(const Data: TBytes; Len1, Len2: Integer): Boolean;
var
  D, Clear, Enc, Dec: TBytes;
  P, SegLen, I, E, HexN, NibCount: Integer;
  SegType: Byte;
  IsHex: Boolean;
  B, Nib: Integer;
begin
  Result := False;
  FOk := False;
  if Length(Data) < 16 then Exit;
  D := Data;
  (* PFB: 0x80 type length segments *)
  if D[0] = $80 then
  begin
    Clear := nil;
    Enc := nil;
    P := 0;
    while (P + 6 <= Length(D)) and (D[P] = $80) do
    begin
      SegType := D[P + 1];
      if SegType = 3 then Break;
      SegLen := D[P + 2] or (D[P + 3] shl 8) or (D[P + 4] shl 16) or (D[P + 5] shl 24);
      P := P + 6;
      if (SegLen < 0) or (P + SegLen > Length(D)) then SegLen := Length(D) - P;
      if (SegType = 1) and (Enc = nil) then
      begin
        I := Length(Clear);
        SetLength(Clear, I + SegLen);
        if SegLen > 0 then Move(D[P], Clear[I], SegLen);
      end
      else if SegType = 2 then
      begin
        I := Length(Enc);
        SetLength(Enc, I + SegLen);
        if SegLen > 0 then Move(D[P], Enc[I], SegLen);
      end;
      P := P + SegLen;
    end;
  end
  else
  begin
    E := -1;
    if (Len1 > 0) and (Len1 < Length(D)) then
    begin
      (* /Length1 normally ends after "eexec" and its line end *)
      E := Len1;
      I := FindBytes(D, 'eexec', Max(0, Len1 - 32));
      if (I >= 0) and (I < Len1 + 16) then
      begin
        E := I + 5;
        while (E < Length(D)) and IsWhite(D[E]) do Inc(E);
      end;
    end
    else
    begin
      I := FindBytes(D, 'eexec', 0);
      if I < 0 then Exit;
      E := I + 5;
      while (E < Length(D)) and IsWhite(D[E]) do Inc(E);
    end;
    Clear := Copy(D, 0, E);
    if (Len2 > 0) and (E + Len2 <= Length(D)) then Enc := Copy(D, E, Len2)
    else Enc := Copy(D, E, Length(D) - E);
  end;
  ParseClear(Clear);
  if Length(Enc) < 4 then Exit;
  (* hexadecimal when the first four bytes are hex digits *)
  IsHex := True;
  for I := 0 to 3 do
    if not (((Enc[I] >= 48) and (Enc[I] <= 57)) or ((Enc[I] >= 65) and (Enc[I] <= 70)) or
      ((Enc[I] >= 97) and (Enc[I] <= 102))) then IsHex := False;
  if IsHex then
  begin
    SetLength(Dec, Length(Enc) div 2 + 1);
    HexN := 0;
    NibCount := 0;
    B := 0;
    for I := 0 to High(Enc) do
    begin
      case Chr(Enc[I]) of
        '0'..'9': Nib := Enc[I] - Ord('0');
        'A'..'F': Nib := Enc[I] - Ord('A') + 10;
        'a'..'f': Nib := Enc[I] - Ord('a') + 10;
      else
        Continue;
      end;
      B := B * 16 + Nib;
      Inc(NibCount);
      if NibCount = 2 then
      begin
        Dec[HexN] := B;
        Inc(HexN);
        NibCount := 0;
        B := 0;
      end;
    end;
    SetLength(Dec, HexN);
    Enc := Dec;
  end;
  Dec := Decrypt(Enc, 55665, 4);
  ParsePrivate(Dec);
  FOk := Length(FGlyphs) > 0;
  Result := FOk;
end;

function TType1Font.GlyphCount: Integer;
begin
  Result := FGlyphNames.Count;
end;

function TType1Font.GlyphNameAt(I: Integer): string;
begin
  if (I >= 0) and (I < FGlyphNames.Count) then Result := FGlyphNames[I] else Result := '';
end;

function TType1Font.GlyphIndex(const GlyphName: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  if FGlyphNames.Find(GlyphName, I) then Result := Integer(NativeInt(FGlyphNames.Objects[I]));
end;

function TType1Font.EncodingName(Code: Integer): string;
begin
  if FHasEncoding and (Code >= 0) and (Code <= 255) then Result := FEncoding[Code] else Result := '';
end;

procedure TType1Font.FontMatrix(out M: TAffine);
begin
  M := Affine(FMatrix[0], FMatrix[1], FMatrix[2], FMatrix[3], FMatrix[4], FMatrix[5]);
end;

function TType1Font.GlyphPathByName(const GlyphName: string; Path: TCurvePath; out Width: Double): Boolean;
begin
  Result := GlyphPath(GlyphIndex(GlyphName), Path, Width);
end;

type
  TT1State = record
    Stack: array[0..63] of Double;
    SP: Integer;
    PS: array[0..31] of Double;   (* PostScript operand stack for othersubrs *)
    PSP: Integer;
    X, Y: Double;
    Width: Double;
    SBX: Double;
    Open: Boolean;
    Flex: Boolean;
    FlexPts: array[0..7, 0..1] of Double;
    NFlex: Integer;
    Done: Boolean;
    Steps: Integer;
    SeacArgs: array[0..4] of Double;
    IsSeac: Boolean;
  end;

function TType1Font.GlyphPath(Index: Integer; Path: TCurvePath; out Width: Double): Boolean;
var
  St: TT1State;

  procedure DoMove(DX, DY: Double);
  begin
    St.X := St.X + DX;
    St.Y := St.Y + DY;
    if St.Flex then
    begin
      if St.NFlex < 8 then
      begin
        St.FlexPts[St.NFlex, 0] := St.X;
        St.FlexPts[St.NFlex, 1] := St.Y;
        Inc(St.NFlex);
      end;
      Exit;
    end;
    if St.Open then Path.Close;
    Path.MoveTo(St.X, St.Y);
    St.Open := True;
  end;

  procedure EnsureOpen;
  begin
    if not St.Open then
    begin
      Path.MoveTo(St.X, St.Y);
      St.Open := True;
    end;
  end;

  procedure DoLine(DX, DY: Double);
  begin
    EnsureOpen;
    St.X := St.X + DX;
    St.Y := St.Y + DY;
    Path.LineTo(St.X, St.Y);
  end;

  procedure DoCurve(DX1, DY1, DX2, DY2, DX3, DY3: Double);
  var
    X1, Y1, X2, Y2: Double;
  begin
    EnsureOpen;
    X1 := St.X + DX1; Y1 := St.Y + DY1;
    X2 := X1 + DX2; Y2 := Y1 + DY2;
    St.X := X2 + DX3; St.Y := Y2 + DY3;
    Path.CubicTo(X1, Y1, X2, Y2, St.X, St.Y);
  end;

  procedure Run(const CS: TBytes; Depth: Integer);
  var
    D: TBytes;
    P, B0, Op, I, N, Oth: Integer;
    V, A, B: Double;
  begin
    if Depth > 10 then Exit;
    if FLenIV >= 0 then D := Decrypt(CS, 4330, FLenIV) else D := CS;
    P := 0;
    while (P < Length(D)) and not St.Done do
    begin
      Inc(St.Steps);
      if St.Steps > 100000 then
      begin
        St.Done := True;
        Exit;
      end;
      B0 := D[P];
      if B0 >= 32 then
      begin
        if B0 <= 246 then
        begin
          V := B0 - 139;
          Inc(P);
        end
        else if B0 <= 250 then
        begin
          if P + 1 < Length(D) then V := (B0 - 247) * 256 + D[P + 1] + 108 else V := 0;
          Inc(P, 2);
        end
        else if B0 <= 254 then
        begin
          if P + 1 < Length(D) then V := -(B0 - 251) * 256 - D[P + 1] - 108 else V := 0;
          Inc(P, 2);
        end
        else
        begin
          if P + 4 < Length(D) then
            V := Integer((Cardinal(D[P + 1]) shl 24) or (Cardinal(D[P + 2]) shl 16) or
              (Cardinal(D[P + 3]) shl 8) or D[P + 4])
          else
            V := 0;
          Inc(P, 5);
        end;
        if St.SP < 64 then
        begin
          St.Stack[St.SP] := V;
          Inc(St.SP);
        end;
        Continue;
      end;
      Inc(P);
      Op := B0;
      if Op = 12 then
      begin
        if P < Length(D) then Op := 1200 + D[P] else Op := 1200;
        Inc(P);
      end;
      case Op of
        13: (* hsbw *)
          begin
            if St.SP >= 2 then
            begin
              St.SBX := St.Stack[0];
              St.X := St.Stack[0];
              St.Y := 0;
              St.Width := St.Stack[1];
            end;
            St.SP := 0;
          end;
        1207: (* sbw *)
          begin
            if St.SP >= 4 then
            begin
              St.SBX := St.Stack[0];
              St.X := St.Stack[0];
              St.Y := St.Stack[1];
              St.Width := St.Stack[2];
            end;
            St.SP := 0;
          end;
        21: begin if St.SP >= 2 then DoMove(St.Stack[0], St.Stack[1]); St.SP := 0; end;
        22: begin if St.SP >= 1 then DoMove(St.Stack[0], 0); St.SP := 0; end;
        4: begin if St.SP >= 1 then DoMove(0, St.Stack[0]); St.SP := 0; end;
        5: begin if St.SP >= 2 then DoLine(St.Stack[0], St.Stack[1]); St.SP := 0; end;
        6: begin if St.SP >= 1 then DoLine(St.Stack[0], 0); St.SP := 0; end;
        7: begin if St.SP >= 1 then DoLine(0, St.Stack[0]); St.SP := 0; end;
        8:
          begin
            if St.SP >= 6 then
              DoCurve(St.Stack[0], St.Stack[1], St.Stack[2], St.Stack[3], St.Stack[4], St.Stack[5]);
            St.SP := 0;
          end;
        30: (* vhcurveto *)
          begin
            if St.SP >= 4 then DoCurve(0, St.Stack[0], St.Stack[1], St.Stack[2], St.Stack[3], 0);
            St.SP := 0;
          end;
        31: (* hvcurveto *)
          begin
            if St.SP >= 4 then DoCurve(St.Stack[0], 0, St.Stack[1], St.Stack[2], 0, St.Stack[3]);
            St.SP := 0;
          end;
        9: (* closepath *)
          begin
            if St.Open then Path.Close;
            St.Open := False;
            St.SP := 0;
          end;
        10: (* callsubr *)
          begin
            if St.SP < 1 then Continue;
            Dec(St.SP);
            N := Round(St.Stack[St.SP]);
            if (N >= 0) and (N < Length(FSubrs)) then Run(FSubrs[N], Depth + 1);
          end;
        11: Exit; (* return *)
        14: (* endchar *)
          begin
            if St.Open then Path.Close;
            St.Open := False;
            St.Done := True;
            St.SP := 0;
          end;
        1206: (* seac *)
          begin
            if St.SP >= 5 then
            begin
              for I := 0 to 4 do St.SeacArgs[I] := St.Stack[I];
              St.IsSeac := True;
            end;
            St.Done := True;
            St.SP := 0;
          end;
        1212: (* div *)
          if St.SP >= 2 then
          begin
            A := St.Stack[St.SP - 2];
            B := St.Stack[St.SP - 1];
            Dec(St.SP);
            if B <> 0 then St.Stack[St.SP - 1] := A / B else St.Stack[St.SP - 1] := 0;
          end;
        1216: (* callothersubr: args... n othersubr# *)
          begin
            if St.SP < 2 then
            begin
              St.SP := 0;
              Continue;
            end;
            Oth := Round(St.Stack[St.SP - 1]);
            N := Round(St.Stack[St.SP - 2]);
            Dec(St.SP, 2);
            if N > St.SP then N := St.SP;
            if N < 0 then N := 0;
            (* the arguments go to the PostScript stack (reversed, so pop
               gives them back in order) *)
            St.PSP := 0;
            for I := 0 to N - 1 do
              if St.PSP < 32 then
              begin
                St.PS[St.PSP] := St.Stack[St.SP - 1 - I];
                Inc(St.PSP);
              end;
            Dec(St.SP, N);
            case Oth of
              1: (* start flex *)
                begin
                  St.Flex := True;
                  St.NFlex := 0;
                end;
              2: ; (* add a flex point: done by rmoveto *)
              0: (* end flex: points 1..6 after the reference point *)
                begin
                  St.Flex := False;
                  if St.NFlex >= 7 then
                  begin
                    EnsureOpen;
                    Path.CubicTo(St.FlexPts[1, 0], St.FlexPts[1, 1], St.FlexPts[2, 0], St.FlexPts[2, 1],
                      St.FlexPts[3, 0], St.FlexPts[3, 1]);
                    Path.CubicTo(St.FlexPts[4, 0], St.FlexPts[4, 1], St.FlexPts[5, 0], St.FlexPts[5, 1],
                      St.FlexPts[6, 0], St.FlexPts[6, 1]);
                    St.X := St.FlexPts[6, 0];
                    St.Y := St.FlexPts[6, 1];
                  end;
                  (* pop pop setcurrentpoint get the end point *)
                  St.PSP := 2;
                  St.PS[0] := St.Y;
                  St.PS[1] := St.X;
                end;
              3: (* hint replacement: "3 pop" gives back the subr number *)
                begin
                  St.PSP := 1;
                  St.PS[0] := 3;
                end;
            end;
          end;
        1217: (* pop *)
          begin
            if St.PSP > 0 then
            begin
              Dec(St.PSP);
              V := St.PS[St.PSP];
            end
            else
              V := 0;
            if St.SP < 64 then
            begin
              St.Stack[St.SP] := V;
              Inc(St.SP);
            end;
          end;
        1233: (* setcurrentpoint *)
          begin
            if St.SP >= 2 then
            begin
              St.X := St.Stack[St.SP - 2];
              St.Y := St.Stack[St.SP - 1];
            end;
            St.SP := 0;
          end;
        1, 3, 1200, 1201, 1202: St.SP := 0; (* hints, dotsection *)
      else
        St.SP := 0;
      end;
    end;
  end;

var
  Names: TGlyphNameArray;
  BI, AI, I, CI: Integer;
  W, ADX, ADY: Double;
  Sub: TCurvePath;
  Args: array[0..4] of Double;
begin
  Result := False;
  Width := 0;
  if not FOk or (Index < 0) or (Index >= Length(FGlyphs)) then Exit;
  FillChar(St, SizeOf(St), 0);
  Run(FGlyphs[Index], 0);
  if St.Open then Path.Close;
  Width := St.Width;
  Result := True;
  if St.IsSeac then
  begin
    for I := 0 to 4 do Args[I] := St.SeacArgs[I];
    PdfEncodingNames(peStandard, Names);
    BI := Round(Args[3]);
    AI := Round(Args[4]);
    if (BI >= 0) and (BI <= 255) then GlyphPathByName(Names[BI], Path, W);
    if (AI >= 0) and (AI <= 255) then
    begin
      ADX := Args[1] - Args[0];
      ADY := Args[2];
      Sub := TCurvePath.Create;
      try
        GlyphPathByName(Names[AI], Sub, W);
        CI := 0;
        for I := 0 to Sub.NOps - 1 do
          case Sub.Ops[I] of
            0: begin Path.MoveTo(Sub.Coords[CI] + ADX, Sub.Coords[CI + 1] + ADY); Inc(CI, 2); end;
            1: begin Path.LineTo(Sub.Coords[CI] + ADX, Sub.Coords[CI + 1] + ADY); Inc(CI, 2); end;
            2:
              begin
                Path.CubicTo(Sub.Coords[CI] + ADX, Sub.Coords[CI + 1] + ADY, Sub.Coords[CI + 2] + ADX,
                  Sub.Coords[CI + 3] + ADY, Sub.Coords[CI + 4] + ADX, Sub.Coords[CI + 5] + ADY);
                Inc(CI, 6);
              end;
            3: Path.Close;
          end;
      finally
        Sub.Free;
      end;
    end;
  end;
end;

end.
