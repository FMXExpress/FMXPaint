unit ImgArtboardPresets;

(*
  FMXPaint - the user's own artboard size presets (frame12).

  ImgSmartUiCmd's built-in presets come first; these follow them in the
  list (ArtboardPresetCount / Name / Size / Find). A preset is a name and a
  size in pixels. The app keeps them in a text file (one "name=WxH" per
  line) in its settings folder: ArtboardPresetsLoad / Save.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes;

function UserPresetCount: Integer;
function UserPresetName(I: Integer): string;
function UserPresetSize(I: Integer; out W, H: Integer): Boolean;
function UserPresetFind(const Name: string): Integer;
(* adds a preset or changes the size of the one with that name; False
   when the name is empty or the size out of range *)
function UserPresetSet(const Name: string; W, H: Integer): Boolean;
function UserPresetDelete(const Name: string): Boolean;
procedure UserPresetsClear;
(* the file the app keeps them in ('' = none): loaded now, saved on every
   change *)
procedure ArtboardPresetsLoad(const FileName: string);
procedure ArtboardPresetsSave;
function ArtboardPresetsFile: string;

implementation

type
  TUserPreset = record
    Name: string;
    W, H: Integer;
  end;

var
  GPresets: array of TUserPreset;
  GFile: string = '';

function UserPresetCount: Integer;
begin
  Result := Length(GPresets);
end;

function UserPresetName(I: Integer): string;
begin
  if (I >= 0) and (I < Length(GPresets)) then Result := GPresets[I].Name else Result := '';
end;

function UserPresetSize(I: Integer; out W, H: Integer): Boolean;
begin
  Result := (I >= 0) and (I < Length(GPresets));
  W := 0;
  H := 0;
  if not Result then Exit;
  W := GPresets[I].W;
  H := GPresets[I].H;
end;

function UserPresetFind(const Name: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to High(GPresets) do
    if SameText(Trim(Name), GPresets[I].Name) then
    begin
      Result := I;
      Exit;
    end;
end;

function CleanName(const S: string): string;
var
  I: Integer;
begin
  Result := Trim(S);
  for I := 1 to Length(Result) do
    if (Result[I] = '=') or (Result[I] < ' ') then Result[I] := ' ';
  Result := Trim(Result);
end;

function UserPresetSet(const Name: string; W, H: Integer): Boolean;
var
  I: Integer;
  N: string;
begin
  N := CleanName(Name);
  Result := (N <> '') and (W >= 1) and (H >= 1) and (W <= 300000) and (H <= 300000);
  if not Result then Exit;
  I := UserPresetFind(N);
  if I < 0 then
  begin
    I := Length(GPresets);
    SetLength(GPresets, I + 1);
  end;
  GPresets[I].Name := N;
  GPresets[I].W := W;
  GPresets[I].H := H;
  ArtboardPresetsSave;
end;

function UserPresetDelete(const Name: string): Boolean;
var
  I, J: Integer;
begin
  I := UserPresetFind(Name);
  Result := I >= 0;
  if not Result then Exit;
  for J := I to High(GPresets) - 1 do GPresets[J] := GPresets[J + 1];
  SetLength(GPresets, Length(GPresets) - 1);
  ArtboardPresetsSave;
end;

procedure UserPresetsClear;
begin
  GPresets := nil;
end;

procedure ArtboardPresetsLoad(const FileName: string);
var
  L: TStringList;
  I, P, X, W, H: Integer;
  S, N, Sz: string;
begin
  GFile := FileName;
  GPresets := nil;
  if (FileName = '') or not FileExists(FileName) then Exit;
  L := TStringList.Create;
  try
    try
      L.LoadFromFile(FileName);
    except
      on E: Exception do Exit;
    end;
    for I := 0 to L.Count - 1 do
    begin
      S := L[I];
      P := LastDelimiter('=', S);
      if P <= 1 then Continue;
      N := CleanName(Copy(S, 1, P - 1));
      Sz := LowerCase(Trim(Copy(S, P + 1, MaxInt)));
      X := Pos('x', Sz);
      if X <= 1 then Continue;
      W := StrToIntDef(Copy(Sz, 1, X - 1), 0);
      H := StrToIntDef(Copy(Sz, X + 1, MaxInt), 0);
      if (N <> '') and (W >= 1) and (H >= 1) and (UserPresetFind(N) < 0) then
      begin
        SetLength(GPresets, Length(GPresets) + 1);
        GPresets[High(GPresets)].Name := N;
        GPresets[High(GPresets)].W := W;
        GPresets[High(GPresets)].H := H;
      end;
    end;
  finally
    L.Free;
  end;
end;

procedure ArtboardPresetsSave;
var
  L: TStringList;
  I: Integer;
begin
  if GFile = '' then Exit;
  L := TStringList.Create;
  try
    for I := 0 to High(GPresets) do
      L.Add(Format('%s=%dx%d', [GPresets[I].Name, GPresets[I].W, GPresets[I].H]));
    try
      L.SaveToFile(GFile);
    except
      on E: Exception do ; (* a read-only settings folder: kept for this session *)
    end;
  finally
    L.Free;
  end;
end;

function ArtboardPresetsFile: string;
begin
  Result := GFile;
end;

end.
