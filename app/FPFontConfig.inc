(*
  FMXPaint - text4: a font's file through fontconfig (Linux), included by
  FPFontFiles. The library is loaded at run time (libfontconfig.so.1), so
  the program starts without it. The includer defines
    function FcLoadLib(const Name: string): NativeUInt;
    function FcSym(Lib: NativeUInt; const Name: string): Pointer;
  The family fontconfig answers with must be the one asked for (it
  substitutes another family when the font is missing), and the file must
  be a TrueType / OpenType font or collection (Type 1 files have no
  tables).
*)

type
  TFcInit = function: Pointer; cdecl;
  TFcNameParse = function(Name: PAnsiChar): Pointer; cdecl;
  TFcConfigSubstitute = function(Config, Pattern: Pointer; Kind: Integer): Integer; cdecl;
  TFcDefaultSubstitute = procedure(Pattern: Pointer); cdecl;
  TFcFontMatch = function(Config, Pattern: Pointer; out Res: Integer): Pointer; cdecl;
  TFcPatternGetString = function(Pattern: Pointer; Obj: PAnsiChar; N: Integer; out S: PAnsiChar): Integer; cdecl;
  TFcPatternGetInteger = function(Pattern: Pointer; Obj: PAnsiChar; N: Integer; out I: Integer): Integer; cdecl;
  TFcPatternDestroy = procedure(Pattern: Pointer); cdecl;

var
  FcTried: Boolean = False;
  FcConfig: Pointer = nil;
  FcNameParse: TFcNameParse = nil;
  FcConfigSubstitute: TFcConfigSubstitute = nil;
  FcDefaultSubstitute: TFcDefaultSubstitute = nil;
  FcFontMatch: TFcFontMatch = nil;
  FcPatternGetString: TFcPatternGetString = nil;
  FcPatternGetInteger: TFcPatternGetInteger = nil;
  FcPatternDestroy: TFcPatternDestroy = nil;

function FcReady: Boolean;
var
  Lib: NativeUInt;
  Init: TFcInit;
begin
  if not FcTried then
  begin
    FcTried := True;
    Lib := FcLoadLib('libfontconfig.so.1');
    if Lib = 0 then Lib := FcLoadLib('libfontconfig.so');
    if Lib <> 0 then
    begin
      Init := TFcInit(FcSym(Lib, 'FcInitLoadConfigAndFonts'));
      FcNameParse := TFcNameParse(FcSym(Lib, 'FcNameParse'));
      FcConfigSubstitute := TFcConfigSubstitute(FcSym(Lib, 'FcConfigSubstitute'));
      FcDefaultSubstitute := TFcDefaultSubstitute(FcSym(Lib, 'FcDefaultSubstitute'));
      FcFontMatch := TFcFontMatch(FcSym(Lib, 'FcFontMatch'));
      FcPatternGetString := TFcPatternGetString(FcSym(Lib, 'FcPatternGetString'));
      FcPatternGetInteger := TFcPatternGetInteger(FcSym(Lib, 'FcPatternGetInteger'));
      FcPatternDestroy := TFcPatternDestroy(FcSym(Lib, 'FcPatternDestroy'));
      if Assigned(Init) and Assigned(FcNameParse) and Assigned(FcConfigSubstitute) and
        Assigned(FcDefaultSubstitute) and Assigned(FcFontMatch) and Assigned(FcPatternGetString) and
        Assigned(FcPatternGetInteger) and Assigned(FcPatternDestroy) then FcConfig := Init();
    end;
  end;
  Result := FcConfig <> nil;
end;

(* a family name as fontconfig's pattern syntax wants it *)
function FcEscape(const S: string): string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to Length(S) do
  begin
    if (S[I] = '\') or (S[I] = '-') or (S[I] = ':') or (S[I] = ',') then Result := Result + '\';
    Result := Result + S[I];
  end;
end;

function FcFontFile(const Family: string; Bold, Italic: Boolean; out Path: string; out Index: Integer): Boolean;
var
  Pat, Match: Pointer;
  Res, K, Idx: Integer;
  S: PAnsiChar;
  Spec: UTF8String;
  Same: Boolean;
  Ext: string;
begin
  Result := False;
  Path := '';
  Index := 0;
  if (Family = '') or not FcReady then Exit;
  Spec := UTF8String(FcEscape(Family));
  if Bold then Spec := Spec + ':weight=200' else Spec := Spec + ':weight=80';
  if Italic then Spec := Spec + ':slant=100' else Spec := Spec + ':slant=0';
  Pat := FcNameParse(PAnsiChar(Spec));
  if Pat = nil then Exit;
  try
    FcConfigSubstitute(FcConfig, Pat, 0);
    FcDefaultSubstitute(Pat);
    Match := FcFontMatch(FcConfig, Pat, Res);
  finally
    FcPatternDestroy(Pat);
  end;
  if Match = nil then Exit;
  try
    Same := False;
    K := 0;
    while FcPatternGetString(Match, 'family', K, S) = 0 do
    begin
      if SameText(string(UTF8String(S)), Family) then Same := True;
      Inc(K);
    end;
    if not Same then Exit;
    if FcPatternGetString(Match, 'file', 0, S) <> 0 then Exit;
    Path := string(UTF8String(S));
    if FcPatternGetInteger(Match, 'index', 0, Idx) = 0 then Index := Idx;
    Ext := LowerCase(ExtractFileExt(Path));
    Result := (Ext = '.ttf') or (Ext = '.otf') or (Ext = '.ttc') or (Ext = '.otc');
    if not Result then Path := '';
  finally
    FcPatternDestroy(Match);
  end;
end;
