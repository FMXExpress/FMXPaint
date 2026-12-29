unit ImgPsdAdjMore;

(*
  FMXPaint - Photoshop adjustment blocks of the newer adjustment types
  (smartadj workstream; ImgPsdLayers calls in here from marked hooks):

    'blwh' Black & White   u32 16 + descriptor: 'Rd  ' 'Yllw' 'Grn ' 'Cyn '
                           'Bl  ' 'Mgnt' (long, percent), 'useTint' (bool),
                           'tintColor' (RGBC: 'Rd  ' 'Grn ' 'Bl  ' doubles 0..255)
    'selc' Selective Color u16 version 1, u16 method (0 relative,
                           1 absolute), 10 records of 4 i16 (cyan, magenta,
                           yellow, black, percent): the first is unused,
                           then reds .. magentas, whites, neutrals, blacks
    'vibA' Vibrance        u32 16 + descriptor: 'vibrance', 'Strt' (long;
                           missing = 0); this program adds 'FMXv' (bool)
    'clrL' Color Lookup    u16 1, u32 16, descriptor: 'lookupType',
                           'Nm  ', 'Dthr', 'profile' (an ICC device link,
                           what Photoshop renders from), 'LUTFormat',
                           'LUT3DFileData' (the .cube / .3dl / .look file),
                           'LUT3DFileName'

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgAdjust, ImgAdjustMore, ImgPsdDesc;

(* True when Key is one of the blocks above (P / Exact then as
   ImgPsdLayers.PsdReadAdjustment); Handled = False for other keys *)
function PsdReadAdjustmentMore(const Key: string; const D: TBytes; Ofs, Len: Integer;
  out P: TAdjustParams; out Exact, Handled: Boolean): Boolean;
(* the block for a newer kind; False for the older kinds *)
function PsdWriteAdjustmentMore(const P: TAdjustParams; out Key: string; out D: TBytes): Boolean;
(* False when this program's version gives visibly different results from
   Photoshop's for these settings; Known = False for the older kinds *)
function PsdAdjustmentMoreMatches(const P: TAdjustParams; out Known: Boolean): Boolean;

implementation

function StripZ(const S: string): string;
begin
  Result := S;
  while (Result <> '') and (Result[Length(Result)] = #0) do Delete(Result, Length(Result), 1);
end;

function ReadDescBlock(const D: TBytes; Ofs, Len, Skip: Integer): TPsdDescNode;
var
  Used: Integer;
begin
  Result := nil;
  if Len < Skip + 4 then Exit;
  if PdU32(D, Ofs + Skip) <> 16 then Exit;
  Result := PsdDescParse(D, Ofs + Skip + 4, Len - Skip - 4, Used);
end;

function ColorOf(N: TPsdDescNode; const Def: TPixel): TPixel;
begin
  Result := Def;
  if N = nil then Exit;
  Result := MakePixel(EnsureRange(Round(N.GetDbl('Rd  ', Def.R)), 0, 255),
    EnsureRange(Round(N.GetDbl('Grn ', Def.G)), 0, 255),
    EnsureRange(Round(N.GetDbl('Bl  ', Def.B)), 0, 255), 255);
end;

function PsdReadAdjustmentMore(const Key: string; const D: TBytes; Ofs, Len: Integer;
  out P: TAdjustParams; out Exact, Handled: Boolean): Boolean;
const
  BWKeys: array[0..5] of string = ('Rd  ', 'Yllw', 'Grn ', 'Cyn ', 'Bl  ', 'Mgnt');
var
  Desc, N: TPsdDescNode;
  I, J, Q: Integer;
  Fmt: string;
begin
  Result := False;
  Exact := True;
  Handled := True;
  P := AdjustDefaults(akBlackWhite);
  if (Ofs < 0) or (Len < 0) or (Ofs + Len > Length(D)) then Exit;
  if Key = 'blwh' then
  begin
    Desc := ReadDescBlock(D, Ofs, Len, 0);
    if Desc = nil then Exit;
    try
      P := AdjustDefaults(akBlackWhite);
      for I := 0 to 5 do P.More.BW[I] := Integer(Desc.GetInt(BWKeys[I], P.More.BW[I]));
      P.More.BWTint := Desc.GetBool('useTint', False);
      P.More.BWTintColor := ColorOf(Desc.Find('tintColor'), P.More.BWTintColor);
      Result := True;
    finally
      Desc.Free;
    end;
  end
  else if Key = 'vibA' then
  begin
    Desc := ReadDescBlock(D, Ofs, Len, 0);
    if Desc = nil then Exit;
    try
      P := AdjustDefaults(akVibrance);
      P.More.Vibrance := EnsureRange(Integer(Desc.GetInt('vibrance', 0)), -100, 100);
      P.More.VibSaturation := EnsureRange(Integer(Desc.GetInt('Strt', 0)), -100, 100);
      (* Photoshop's vibrance formula is not published and this program's
         differs visibly: a Vibrance layer from Photoshop that changes
         something stays Photoshop's (kept for the round trip, its look is
         in the merged image). Layers this program wrote carry the extra
         key 'FMXv' (Photoshop ignores keys it does not use) and are read
         as live layers again. *)
      Result := MoreIsIdentity(mkVibrance, P.More) or Desc.GetBool('FMXv', False);
    finally
      Desc.Free;
    end;
  end
  else if Key = 'selc' then
  begin
    if Len < 4 + 10 * 8 then Exit;
    P := AdjustDefaults(akSelectiveColor);
    P.More.SelAbsolute := PdU16(D, Ofs + 2) <> 0;
    for I := 0 to 8 do
      for J := 0 to 3 do
      begin
        Q := Ofs + 4 + (I + 1) * 8 + J * 2;
        P.More.Sel[I][J] := EnsureRange(PdI16(D, Q), -100, 100);
      end;
    Result := True;
  end
  else if Key = 'clrL' then
  begin
    Desc := ReadDescBlock(D, Ofs, Len, 2);
    P := AdjustDefaults(akColorLookup);
    if Desc = nil then
    begin
      (* no descriptor at all (an empty layer): no table *)
      Exact := Len <= 6;
      Result := True;
      Exit;
    end;
    try
      P.More.LutName := ExtractFileName(StringReplace(StripZ(Desc.GetStr('Nm  ', '')), '/', '\',
        [rfReplaceAll]));
      P.More.LutProfile := Desc.GetRaw('profile');
      P.More.LutFile := Desc.GetRaw('LUT3DFileData');
      Fmt := Desc.GetEnum('LUTFormat', '');
      if Fmt = 'LUTFormatCUBE' then P.More.LutFormat := 'CUBE'
      else if Fmt = 'LUTFormat3DL' then P.More.LutFormat := '3DL'
      else if Fmt = 'LUTFormatLOOK' then P.More.LutFormat := 'LOOK'
      else P.More.LutFormat := '';
      MoreCompileLut(P.More);
      (* a name only (the table is not in the file) changes nothing here *)
      if not P.More.LutOk and ((Desc.Find('Nm  ') <> nil) or (Desc.Find('LUT3DFileName') <> nil)) and
        (StripZ(Desc.GetStr('Nm  ', '')) <> '') then Exact := False;
      Result := True;
    finally
      Desc.Free;
    end;
  end
  else
    Handled := False;
end;

function DescBlock(Desc: TPsdDescNode; PrefixVersion: Boolean): TBytes;
var
  O: TPdOut;
begin
  O.B := nil;
  O.N := 0;
  if PrefixVersion then PdW16(O, 1);
  PdW32(O, 16);
  PdWBytes(O, PsdDescWrite(Desc));
  Result := PdDone(O);
end;

function PsdWriteAdjustmentMore(const P: TAdjustParams; out Key: string; out D: TBytes): Boolean;
const
  BWKeys: array[0..5] of string = ('Rd  ', 'Yllw', 'Grn ', 'Cyn ', 'Bl  ', 'Mgnt');
var
  Desc, C: TPsdDescNode;
  I, J: Integer;
  O: TPdOut;
  M: TAdjustMore;
  Prof: TBytes;
begin
  Result := True;
  Key := '';
  D := nil;
  case P.Kind of
    akBlackWhite:
      begin
        Key := 'blwh';
        Desc := PsdDescNew('null', #0);
        try
          for I := 0 to 5 do Desc.SetInt(BWKeys[I], P.More.BW[I]);
          Desc.SetBool('useTint', P.More.BWTint);
          C := Desc.AddObj('tintColor', 'RGBC', #0);
          C.SetDbl('Rd  ', P.More.BWTintColor.R);
          C.SetDbl('Grn ', P.More.BWTintColor.G);
          C.SetDbl('Bl  ', P.More.BWTintColor.B);
          Desc.SetInt('bwPresetKind', 1);
          Desc.SetStr('blackAndWhitePresetFileName', #0);
          D := DescBlock(Desc, False);
        finally
          Desc.Free;
        end;
      end;
    akVibrance:
      begin
        Key := 'vibA';
        Desc := PsdDescNew('null', #0);
        try
          if P.More.Vibrance <> 0 then Desc.SetInt('vibrance', P.More.Vibrance);
          if P.More.VibSaturation <> 0 then Desc.SetInt('Strt', P.More.VibSaturation);
          Desc.SetBool('FMXv', True);
          D := DescBlock(Desc, False);
        finally
          Desc.Free;
        end;
      end;
    akSelectiveColor:
      begin
        Key := 'selc';
        O.B := nil;
        O.N := 0;
        PdW16(O, 1);
        PdW16(O, Ord(P.More.SelAbsolute));
        for J := 0 to 3 do PdW16(O, 0);
        for I := 0 to 8 do
          for J := 0 to 3 do PdW16(O, P.More.Sel[I][J] and $FFFF);
        D := PdDone(O);
      end;
    akColorLookup:
      begin
        Key := 'clrL';
        M := P.More;
        if not M.LutReady then MoreCompileLut(M);
        Desc := PsdDescNew('null', #0);
        try
          if M.LutOk or (Length(M.LutProfile) > 0) or (Length(M.LutFile) > 0) then
          begin
            Desc.SetEnum('lookupType', 'colorLookupType', '3DLUT');
            Desc.SetStr('Nm  ', M.LutName + #0);
            Desc.SetBool('Dthr', False);
            Prof := M.LutProfile;
            if (Length(Prof) = 0) and M.LutOk then Prof := MoreMakeDeviceLink(M, M.LutName);
            if Length(Prof) > 0 then Desc.SetRaw('profile', Prof);
            if M.LutFormat = 'CUBE' then Desc.SetEnum('LUTFormat', 'LUTFormatType', 'LUTFormatCUBE')
            else if M.LutFormat = '3DL' then Desc.SetEnum('LUTFormat', 'LUTFormatType', 'LUTFormat3DL')
            else if M.LutFormat = 'LOOK' then Desc.SetEnum('LUTFormat', 'LUTFormatType', 'LUTFormatLOOK');
            if Length(M.LutFile) > 0 then
            begin
              Desc.SetRaw('LUT3DFileData', M.LutFile);
              Desc.SetStr('LUT3DFileName', M.LutName + #0);
            end;
          end;
          D := DescBlock(Desc, True);
        finally
          Desc.Free;
        end;
      end;
  else
    Result := False;
  end;
end;

function PsdAdjustmentMoreMatches(const P: TAdjustParams; out Known: Boolean): Boolean;
var
  MK: TMoreKind;
begin
  Known := AdjustMoreKindOf(P.Kind, MK);
  Result := True;
  if not Known then Exit;
  case P.Kind of
    (* the formula of Photoshop is not published: only "no change" matches *)
    akSelectiveColor, akVibrance: Result := MoreIsIdentity(MK, P.More);
  end;
end;

end.
