unit ImgChannels;

(*
  FMXPaint - saved mask channels.

  A channel is a named copy of a selection mask that can be loaded back
  into the selection later (Replace / Add / Subtract / Intersect), edited
  (invert, rename, duplicate) and exchanged as 8-bit .pgm files.

  Channels are kept per document in a small registry keyed by the
  TImgDocument instance (DocChannels). They are not part of the undo
  history. Call ReleaseDocChannels when a document is closed so a new
  document at the same address does not inherit them.

  ChannelsVersion increases on every change made through this unit, so
  views can cheaply tell when to rebuild.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, Contnrs, ImgCore, ImgMask;

type
  EChannelFormat = class(Exception);

  TColorChannel = (ccRed, ccGreen, ccBlue, ccAlpha, ccLuminance);

  TImgChannel = class
  public
    Name: string;
    Mask: TMask;
    constructor Create(const AName: string; AWidth, AHeight: Integer);
    destructor Destroy; override;
    function Clone: TImgChannel;
  end;

  TChannelList = class(TObjectList)
  private
    function GetChannel(Index: Integer): TImgChannel;
  public
    constructor Create;
    function IndexOfName(const AName: string): Integer;
    (* AName, or 'AName 2', 'AName 3' ... whichever is free *)
    function UniqueName(const AName: string): string;
    property Channels[Index: Integer]: TImgChannel read GetChannel; default;
  end;

(* registry *)
function DocChannels(Doc: TImgDocument; CreateIfMissing: Boolean = True): TChannelList;
procedure ReleaseDocChannels(Doc: TImgDocument);
function ChannelsVersion: Cardinal;
procedure ChannelsTouched;   (* bump the version after a direct edit *)

(* operations; Index is the position in DocChannels(Doc) *)
function SaveSelectionAsChannel(Doc: TImgDocument; const AName: string): TImgChannel;
(* Combines the channel into Doc.Mask (scaled to the document size when it
   differs). With no selection, Subtract / Intersect start from the whole
   image and Add starts from nothing. Calls Doc.Changed. *)
procedure LoadChannelToSelection(Doc: TImgDocument; Index: Integer; Op: TMaskOp);
procedure DeleteChannel(Doc: TImgDocument; Index: Integer);
procedure RenameChannel(Doc: TImgDocument; Index: Integer; const NewName: string);
function DuplicateChannel(Doc: TImgDocument; Index: Integer): TImgChannel;
procedure InvertChannel(Doc: TImgDocument; Index: Integer);
(* channel computed from the document composite *)
function ChannelFromImage(Doc: TImgDocument; Source: TColorChannel; const AName: string): TImgChannel;
(* adds an existing mask (copied) as a channel *)
function AddChannel(Doc: TImgDocument; const AName: string; M: TMask): TImgChannel;

(* masks from pixels: Mask is resized to Src *)
procedure MaskFromLuminance(Mask: TMask; Src: TRaster);
procedure MaskFromColorChannel(Mask: TMask; Src: TRaster; Channel: TColorChannel);
(* bilinear resample of a mask to a new size *)
procedure ScaleMask(M: TMask; NewW, NewH: Integer);

(* .pgm: P5 binary (8 or 16 bit) and P2 ASCII are read; P5 8-bit is written *)
procedure SaveMaskPGM(M: TMask; const FileName: string);
procedure SaveMaskPGMToStream(M: TMask; S: TStream);
function LoadMaskPGM(const FileName: string): TMask;
function LoadMaskPGMFromStream(S: TStream): TMask;
procedure ExportChannelPGM(Doc: TImgDocument; Index: Integer; const FileName: string);
function ImportChannelPGM(Doc: TImgDocument; const FileName: string): TImgChannel;

function ColorChannelName(C: TColorChannel): string;

implementation

type
  TByteArr = array[0..MaxInt div 2] of Byte;
  PByteArr = ^TByteArr;

  TRegEntry = class
  public
    Doc: TImgDocument;
    List: TChannelList;
    destructor Destroy; override;
  end;

var
  GRegistry: TObjectList = nil;
  GVersion: Cardinal = 1;

destructor TRegEntry.Destroy;
begin
  List.Free;
  inherited;
end;

{ TImgChannel }

constructor TImgChannel.Create(const AName: string; AWidth, AHeight: Integer);
begin
  inherited Create;
  Name := AName;
  Mask := TMask.Create(AWidth, AHeight);
end;

destructor TImgChannel.Destroy;
begin
  Mask.Free;
  inherited;
end;

function TImgChannel.Clone: TImgChannel;
begin
  Result := TImgChannel.Create(Name, 0, 0);
  Result.Mask.Assign(Mask);
end;

{ TChannelList }

constructor TChannelList.Create;
begin
  inherited Create(True);
end;

function TChannelList.GetChannel(Index: Integer): TImgChannel;
begin
  Result := TImgChannel(Items[Index]);
end;

function TChannelList.IndexOfName(const AName: string): Integer;
var
  I: Integer;
begin
  for I := 0 to Count - 1 do
    if SameText(GetChannel(I).Name, AName) then Exit(I);
  Result := -1;
end;

function TChannelList.UniqueName(const AName: string): string;
var
  N: Integer;
  Base: string;
begin
  Base := Trim(AName);
  if Base = '' then Base := 'Channel';
  Result := Base;
  N := 2;
  while IndexOfName(Result) >= 0 do
  begin
    Result := Base + ' ' + IntToStr(N);
    Inc(N);
  end;
end;

(* ---------- registry ---------- *)

procedure ChannelsTouched;
begin
  Inc(GVersion);
end;

function ChannelsVersion: Cardinal;
begin
  Result := GVersion;
end;

function FindEntry(Doc: TImgDocument): Integer;
var
  I: Integer;
begin
  if GRegistry <> nil then
    for I := 0 to GRegistry.Count - 1 do
      if TRegEntry(GRegistry[I]).Doc = Doc then Exit(I);
  Result := -1;
end;

function DocChannels(Doc: TImgDocument; CreateIfMissing: Boolean): TChannelList;
var
  I: Integer;
  E: TRegEntry;
begin
  Result := nil;
  if Doc = nil then Exit;
  I := FindEntry(Doc);
  if I >= 0 then Exit(TRegEntry(GRegistry[I]).List);
  if not CreateIfMissing then Exit;
  if GRegistry = nil then GRegistry := TObjectList.Create(True);
  E := TRegEntry.Create;
  E.Doc := Doc;
  E.List := TChannelList.Create;
  GRegistry.Add(E);
  Result := E.List;
end;

procedure ReleaseDocChannels(Doc: TImgDocument);
var
  I: Integer;
begin
  I := FindEntry(Doc);
  if I >= 0 then
  begin
    GRegistry.Delete(I);
    ChannelsTouched;
  end;
end;

function ValidIndex(Doc: TImgDocument; Index: Integer): TChannelList;
begin
  Result := DocChannels(Doc, False);
  if (Result = nil) or (Index < 0) or (Index >= Result.Count) then
    raise EListError.CreateFmt('Channel index %d out of range', [Index]);
end;

(* ---------- operations ---------- *)

function AddChannel(Doc: TImgDocument; const AName: string; M: TMask): TImgChannel;
var
  L: TChannelList;
begin
  L := DocChannels(Doc);
  Result := TImgChannel.Create(L.UniqueName(AName), 0, 0);
  Result.Mask.Assign(M);
  L.Add(Result);
  ChannelsTouched;
end;

function SaveSelectionAsChannel(Doc: TImgDocument; const AName: string): TImgChannel;
var
  M: TMask;
begin
  M := Doc.Mask.Clone;
  try
    if not Doc.HasSelection then M.Fill(255);  (* no selection = whole image *)
    Result := AddChannel(Doc, AName, M);
  finally
    M.Free;
  end;
end;

procedure LoadChannelToSelection(Doc: TImgDocument; Index: Integer; Op: TMaskOp);
var
  L: TChannelList;
  Src: TMask;
begin
  L := ValidIndex(Doc, Index);
  Src := L[Index].Mask.Clone;
  try
    if (Src.Width <> Doc.Width) or (Src.Height <> Doc.Height) then
      ScaleMask(Src, Doc.Width, Doc.Height);
    if not Doc.HasSelection then
    begin
      if Op in [moSubtract, moIntersect] then Doc.Mask.Fill(255)
      else if Op = moAdd then Op := moReplace;
    end;
    CombineMask(Doc.Mask, Src, Op);
  finally
    Src.Free;
  end;
  Doc.Changed;
end;

procedure DeleteChannel(Doc: TImgDocument; Index: Integer);
begin
  ValidIndex(Doc, Index).Delete(Index);
  ChannelsTouched;
end;

procedure RenameChannel(Doc: TImgDocument; Index: Integer; const NewName: string);
var
  L: TChannelList;
  N: string;
begin
  L := ValidIndex(Doc, Index);
  N := Trim(NewName);
  if N = '' then Exit;
  if (L.IndexOfName(N) >= 0) and (L.IndexOfName(N) <> Index) then N := L.UniqueName(N);
  L[Index].Name := N;
  ChannelsTouched;
end;

function DuplicateChannel(Doc: TImgDocument; Index: Integer): TImgChannel;
var
  L: TChannelList;
begin
  L := ValidIndex(Doc, Index);
  Result := L[Index].Clone;
  Result.Name := L.UniqueName(L[Index].Name + ' copy');
  L.Insert(Index + 1, Result);
  ChannelsTouched;
end;

procedure InvertChannel(Doc: TImgDocument; Index: Integer);
begin
  ValidIndex(Doc, Index)[Index].Mask.Invert;
  ChannelsTouched;
end;

function ChannelFromImage(Doc: TImgDocument; Source: TColorChannel; const AName: string): TImgChannel;
var
  R: TRaster;
  M: TMask;
begin
  R := TRaster.Create(0, 0);
  M := TMask.Create(0, 0);
  try
    Doc.Composite(R, False);
    MaskFromColorChannel(M, R, Source);
    Result := AddChannel(Doc, AName, M);
  finally
    M.Free;
    R.Free;
  end;
end;

(* ---------- masks from pixels ---------- *)

procedure MaskFromColorChannel(Mask: TMask; Src: TRaster; Channel: TColorChannel);
var
  X, Y: Integer;
  Row: PPixelArray;
  D: PByteArr;
  P: TPixel;
begin
  Mask.SetSize(Src.Width, Src.Height);
  for Y := 0 to Src.Height - 1 do
  begin
    Row := Src.Scanline(Y);
    D := PByteArr(Mask.RowPtr(Y));
    for X := 0 to Src.Width - 1 do
    begin
      P := Row^[X];
      case Channel of
        ccRed: D^[X] := (P.R * P.A + 127) div 255;
        ccGreen: D^[X] := (P.G * P.A + 127) div 255;
        ccBlue: D^[X] := (P.B * P.A + 127) div 255;
        ccAlpha: D^[X] := P.A;
      else
        D^[X] := (Luminance(P) * P.A + 127) div 255;
      end;
    end;
  end;
end;

procedure MaskFromLuminance(Mask: TMask; Src: TRaster);
begin
  MaskFromColorChannel(Mask, Src, ccLuminance);
end;

procedure ScaleMask(M: TMask; NewW, NewH: Integer);
var
  Old: TMask;
  X, Y, X0, Y0, X1, Y1: Integer;
  FX, FY, SX, SY, A, B: Single;
  D, R0, R1: PByteArr;
begin
  if (NewW < 1) or (NewH < 1) then Exit;
  if (M.Width = NewW) and (M.Height = NewH) then Exit;
  if (M.Width = 0) or (M.Height = 0) then
  begin
    M.SetSize(NewW, NewH);
    M.Clear;
    Exit;
  end;
  Old := M.Clone;
  try
    M.SetSize(NewW, NewH);
    SX := Old.Width / NewW;
    SY := Old.Height / NewH;
    for Y := 0 to NewH - 1 do
    begin
      FY := (Y + 0.5) * SY - 0.5;
      if FY < 0 then FY := 0;
      Y0 := Trunc(FY);
      if Y0 > Old.Height - 1 then Y0 := Old.Height - 1;
      Y1 := Min(Y0 + 1, Old.Height - 1);
      FY := FY - Y0;
      R0 := PByteArr(Old.RowPtr(Y0));
      R1 := PByteArr(Old.RowPtr(Y1));
      D := PByteArr(M.RowPtr(Y));
      for X := 0 to NewW - 1 do
      begin
        FX := (X + 0.5) * SX - 0.5;
        if FX < 0 then FX := 0;
        X0 := Trunc(FX);
        if X0 > Old.Width - 1 then X0 := Old.Width - 1;
        X1 := Min(X0 + 1, Old.Width - 1);
        FX := FX - X0;
        A := R0^[X0] + (R0^[X1] - R0^[X0]) * FX;
        B := R1^[X0] + (R1^[X1] - R1^[X0]) * FX;
        D^[X] := ClampF255(A + (B - A) * FY);
      end;
    end;
  finally
    Old.Free;
  end;
end;

(* ---------- PGM ---------- *)

procedure SaveMaskPGMToStream(M: TMask; S: TStream);
var
  Hdr: AnsiString;
  Y: Integer;
begin
  Hdr := AnsiString(Format('P5'#10'# FMXPaint channel'#10'%d %d'#10'255'#10, [M.Width, M.Height]));
  S.WriteBuffer(Hdr[1], Length(Hdr));
  for Y := 0 to M.Height - 1 do
    S.WriteBuffer(M.RowPtr(Y)^, M.Width);
end;

procedure SaveMaskPGM(M: TMask; const FileName: string);
var
  F: TFileStream;
begin
  F := TFileStream.Create(FileName, fmCreate);
  try
    SaveMaskPGMToStream(M, F);
  finally
    F.Free;
  end;
end;

type
  TPgmReader = record
    Buf: TBytes;
    Pos: Integer;
  end;

procedure PgmSkipSpace(var R: TPgmReader);
begin
  while R.Pos < Length(R.Buf) do
  begin
    if R.Buf[R.Pos] = Ord('#') then
    begin
      while (R.Pos < Length(R.Buf)) and (R.Buf[R.Pos] <> 10) and (R.Buf[R.Pos] <> 13) do
        Inc(R.Pos);
    end
    else if R.Buf[R.Pos] in [9, 10, 13, 32] then Inc(R.Pos)
    else Break;
  end;
end;

function PgmInt(var R: TPgmReader): Integer;
var
  Digits: Integer;
begin
  PgmSkipSpace(R);
  Result := 0;
  Digits := 0;
  while (R.Pos < Length(R.Buf)) and (R.Buf[R.Pos] >= Ord('0')) and (R.Buf[R.Pos] <= Ord('9')) do
  begin
    if Result > 100000000 then raise EChannelFormat.Create('PGM: number too large');
    Result := Result * 10 + (R.Buf[R.Pos] - Ord('0'));
    Inc(R.Pos);
    Inc(Digits);
  end;
  if Digits = 0 then raise EChannelFormat.Create('PGM: number expected');
end;

function LoadMaskPGMFromStream(S: TStream): TMask;
var
  R: TPgmReader;
  W, H, MaxV, X, Y, V, Need: Integer;
  Binary: Boolean;
  D: PByteArr;
begin
  SetLength(R.Buf, S.Size - S.Position);
  if Length(R.Buf) > 0 then S.ReadBuffer(R.Buf[0], Length(R.Buf));
  R.Pos := 0;
  if (Length(R.Buf) < 2) or (R.Buf[0] <> Ord('P')) or not (R.Buf[1] in [Ord('2'), Ord('5')]) then
    raise EChannelFormat.Create('Not a PGM (P2/P5) file');
  Binary := R.Buf[1] = Ord('5');
  R.Pos := 2;
  W := PgmInt(R);
  H := PgmInt(R);
  MaxV := PgmInt(R);
  if (W < 1) or (H < 1) or (W > 30000) or (H > 30000) then
    raise EChannelFormat.Create('PGM: bad size');
  if (MaxV < 1) or (MaxV > 65535) then raise EChannelFormat.Create('PGM: bad maximum value');
  if Binary then
  begin
    Inc(R.Pos);   (* exactly one whitespace byte after maxval *)
    if MaxV > 255 then Need := W * H * 2 else Need := W * H;
    if Int64(Length(R.Buf)) - R.Pos < Need then raise EChannelFormat.Create('PGM: truncated');
  end
  else if Int64(Length(R.Buf)) - R.Pos < Int64(W) * H then
    raise EChannelFormat.Create('PGM: truncated');
  Result := TMask.Create(W, H);
  try
    for Y := 0 to H - 1 do
    begin
      D := PByteArr(Result.RowPtr(Y));
      for X := 0 to W - 1 do
      begin
        if Binary then
        begin
          if MaxV > 255 then
          begin
            V := (R.Buf[R.Pos] shl 8) or R.Buf[R.Pos + 1];
            Inc(R.Pos, 2);
          end
          else
          begin
            V := R.Buf[R.Pos];
            Inc(R.Pos);
          end;
        end
        else
          V := PgmInt(R);
        if V > MaxV then V := MaxV;
        if MaxV = 255 then D^[X] := V
        else D^[X] := (V * 255 + MaxV div 2) div MaxV;
      end;
    end;
  except
    Result.Free;
    raise;
  end;
end;

function LoadMaskPGM(const FileName: string): TMask;
var
  F: TFileStream;
begin
  F := TFileStream.Create(FileName, fmOpenRead or fmShareDenyWrite);
  try
    Result := LoadMaskPGMFromStream(F);
  finally
    F.Free;
  end;
end;

procedure ExportChannelPGM(Doc: TImgDocument; Index: Integer; const FileName: string);
begin
  SaveMaskPGM(ValidIndex(Doc, Index)[Index].Mask, FileName);
end;

function ImportChannelPGM(Doc: TImgDocument; const FileName: string): TImgChannel;
var
  M: TMask;
begin
  M := LoadMaskPGM(FileName);
  try
    Result := AddChannel(Doc, ChangeFileExt(ExtractFileName(FileName), ''), M);
  finally
    M.Free;
  end;
end;

function ColorChannelName(C: TColorChannel): string;
begin
  case C of
    ccRed: Result := 'Red';
    ccGreen: Result := 'Green';
    ccBlue: Result := 'Blue';
    ccAlpha: Result := 'Alpha';
  else
    Result := 'Luminance';
  end;
end;

initialization

finalization
  FreeAndNil(GRegistry);

end.
