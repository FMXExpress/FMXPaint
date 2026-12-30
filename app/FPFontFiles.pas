unit FPFontFiles;

(*
  FMXPaint - text4: a font's raw OpenType tables on the platforms other
  than Windows, for the kerning and positioning of live text (the engine's
  ImgOtKern through TTxRasterizer.FontTable; Windows reads them with GDI
  GetFontData in FPTextRender).

    - macOS / iOS: Core Text. A CTFont is made from the family (as FMX's
      Core Text canvas makes its fonts), with the bold / italic traits,
      and CTFontCopyTable hands out the table. When Core Text answers
      with another family (it substitutes a missing one) there are no
      tables.
    - Android: FMX's Typeface does not expose tables, so the font file is
      read: the system fonts in /system/fonts (and /product/fonts) are
      indexed by their name tables (ImgFontFiles.TxFindFontFile) and the
      file of the family and style is read by the engine
      (TTxRasterizer.FontTable's default).
    - Linux (FMXLinux): the file fontconfig matches (FPFontConfig.inc,
      libfontconfig loaded at run time), else the same name-table index
      of the usual font directories.

  NOT COMPILED HERE: only the Windows build is compiled (where this unit
  is nearly empty); the macOS / iOS, Android and Linux parts were written
  against the platforms' documented APIs and reviewed, and the fontconfig
  code was run on Linux with Free Pascal (a copy of FPFontConfig.inc), but
  they have not been compiled with Delphi for those platforms.
*)

interface

uses
  System.SysUtils, System.Classes, ImgTextLayer;

(* the table Tag of the font through Core Text (macOS / iOS); False
   elsewhere or when the font or table is not there *)
function PlatformFontTable(const F: TTxFont; const Tag: string; out Data: TBytes): Boolean;
(* True when PlatformFontTable reads tables on this platform *)
function HasPlatformFontTables: Boolean;
(* installs the font file finder where the tables come from font files
   (Android, Linux); nothing elsewhere *)
procedure InstallFontFileHook;

implementation

{$IF DEFINED(MACOS)}
uses
  Macapi.CoreFoundation,
  {$IFDEF IOS}iOSapi.CoreText{$ELSE}Macapi.CoreText{$ENDIF};
{$ELSEIF DEFINED(ANDROID)}
uses
  ImgFontFiles;
{$ELSEIF DEFINED(LINUX)}
uses
  ImgFontFiles;
{$ENDIF}

{$IF DEFINED(MACOS)}
const
  CtItalicTrait = 1; (* kCTFontItalicTrait *)
  CtBoldTrait = 2;   (* kCTFontBoldTrait *)

function CfStr(const S: string): CFStringRef;
begin
  Result := CFStringCreateWithCharacters(nil, PChar(S), Length(S));
end;

function PlatformFontTable(const F: TTxFont; const Tag: string; out Data: TBytes): Boolean;
var
  Name, Fam: CFStringRef;
  Fnt, Fnt2: CTFontRef;
  D: CFDataRef;
  T, Traits: UInt32;
  N: CFIndex;
begin
  Result := False;
  SetLength(Data, 0);
  if (Length(Tag) <> 4) or (F.Family = '') then Exit;
  Name := CfStr(F.Family);
  if Name = nil then Exit;
  try
    Fnt := CTFontCreateWithName(Name, 100, nil);
    if Fnt = nil then Exit;
    try
      Traits := 0;
      if F.Bold then Traits := Traits or CtBoldTrait;
      if F.Italic then Traits := Traits or CtItalicTrait;
      if Traits <> 0 then
      begin
        Fnt2 := CTFontCreateCopyWithSymbolicTraits(Fnt, 100, nil, Traits, Traits);
        if Fnt2 <> nil then
        begin
          CFRelease(Fnt);
          Fnt := Fnt2;
        end;
      end;
      (* Core Text substitutes a missing family: no tables then *)
      Fam := CTFontCopyFamilyName(Fnt);
      if Fam = nil then Exit;
      try
        if CFStringCompare(Fam, Name, kCFCompareCaseInsensitive) <> kCFCompareEqualTo then Exit;
      finally
        CFRelease(Fam);
      end;
      T := (UInt32(Ord(Tag[1])) shl 24) or (UInt32(Ord(Tag[2])) shl 16) or (UInt32(Ord(Tag[3])) shl 8) or
        UInt32(Ord(Tag[4]));
      D := CTFontCopyTable(Fnt, T, 0);
      if D = nil then Exit;
      try
        N := CFDataGetLength(D);
        if N > 0 then
        begin
          SetLength(Data, N);
          Move(CFDataGetBytePtr(D)^, Data[0], N);
          Result := True;
        end;
      finally
        CFRelease(D);
      end;
    finally
      CFRelease(Fnt);
    end;
  finally
    CFRelease(Name);
  end;
end;

function HasPlatformFontTables: Boolean;
begin
  Result := True;
end;

procedure InstallFontFileHook;
begin
end;

{$ELSEIF DEFINED(ANDROID)}

function PlatformFontTable(const F: TTxFont; const Tag: string; out Data: TBytes): Boolean;
begin
  SetLength(Data, 0);
  Result := False;
end;

function HasPlatformFontTables: Boolean;
begin
  Result := False;
end;

procedure InstallFontFileHook;
begin
  (* /system/fonts and /product/fonts: ImgFontFiles' Android directories *)
  if not Assigned(TextFontFileHook) then TextFontFileHook := TxFindFontFile;
end;

{$ELSEIF DEFINED(LINUX)}

function FcLoadLib(const Name: string): NativeUInt;
begin
  Result := NativeUInt(LoadLibrary(PChar(Name)));
end;

function FcSym(Lib: NativeUInt; const Name: string): Pointer;
begin
  Result := GetProcAddress(HMODULE(Lib), PChar(Name));
end;

{$I FPFontConfig.inc}

(* fontconfig, else the name-table index of the font directories *)
function LinuxFontFile(const Family: string; Bold, Italic: Boolean; out Path: string; out Index: Integer): Boolean;
begin
  Result := FcFontFile(Family, Bold, Italic, Path, Index);
  if not Result then Result := TxFindFontFile(Family, Bold, Italic, Path, Index);
end;

function PlatformFontTable(const F: TTxFont; const Tag: string; out Data: TBytes): Boolean;
begin
  SetLength(Data, 0);
  Result := False;
end;

function HasPlatformFontTables: Boolean;
begin
  Result := False;
end;

procedure InstallFontFileHook;
begin
  if not Assigned(TextFontFileHook) then TextFontFileHook := LinuxFontFile;
end;

{$ELSE}

(* Windows: FPTextRender reads the tables with GDI *)
function PlatformFontTable(const F: TTxFont; const Tag: string; out Data: TBytes): Boolean;
begin
  SetLength(Data, 0);
  Result := False;
end;

function HasPlatformFontTables: Boolean;
begin
  Result := False;
end;

procedure InstallFontFileHook;
begin
end;

{$ENDIF}

end.
