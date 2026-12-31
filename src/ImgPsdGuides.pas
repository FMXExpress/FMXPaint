unit ImgPsdGuides;

(*
  FMXPaint - guides in PSD files and artboards' own guides and presets
  (frame12).

  PSD image resource 1032 (grid and guides): u32 version (1), u32 grid
  cycle horizontal and vertical (1/32 pixel), u32 guide count, then per
  guide u32 location (1/32 pixel) and u8 direction (0 vertical, 1
  horizontal). Photoshop keeps every guide there, the artboards' too; an
  artboard ('artb' descriptor) lists the indices of its own guides in
  'guideIndeces'. Read: the guides an artboard lists become its own
  (TArtboard.Guides, counted from its rectangle's top-left, so they move
  with it); the others are the document's guides (ImgGuides.DocGuides).
  Written: the document's guides, then each artboard's (document
  positions), each artboard's 'guideIndeces' naming its own.
  (No Photoshop-made file with artboard guides was at hand: the layout
  follows the documented resource and the descriptor's key.)

  .fxp chunk 'ARTG' (late, after 'ARTB'): per artboard with a preset name
  or guides: u32 index, u32 n + n bytes preset name (UTF-8), u32 count,
  count x (u8 vertical, f64 position).

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgGuides, ImgArtboard;

const
  PsdGuideResource = 1032;

(* resource 1032's data (after its size); applied by PsdGuidesApply once
   the layers (artboards) are read *)
procedure PsdGuidesApply(Doc: TImgDocument; const Data: TBytes);
(* the whole resource entry ('8BIM', id, name, size, data) to write, and
   each artboard's WriteIdx set; empty when there are no guides *)
function PsdGuidesResource(Doc: TImgDocument): TBytes;

(* an artboard's guide in document coordinates *)
function ArtGuideDocPos(O: TImgObject; const G: TArtGuide): Double;

implementation

uses
  ImgFile;

function BU32(const D: TBytes; P: Integer): Cardinal;
begin
  Result := (Cardinal(D[P]) shl 24) or (Cardinal(D[P + 1]) shl 16) or (Cardinal(D[P + 2]) shl 8) or D[P + 3];
end;

function ArtGuideDocPos(O: TImgObject; const G: TArtGuide): Double;
var
  R: TIntRect;
begin
  R := ArtRect(O);
  if G.Vertical then Result := R.Left + G.Pos else Result := R.Top + G.Pos;
end;

function Owner(Doc: TImgDocument; Idx: Integer; out K: Integer): TArtboard;
var
  I, J: Integer;
  A: TArtboard;
begin
  Result := nil;
  K := -1;
  for I := 0 to Doc.Count - 1 do
  begin
    A := ObjArtboard(Doc[I]);
    if A = nil then Continue;
    for J := 0 to High(A.GuideIdx) do
      if A.GuideIdx[J] = Idx then
      begin
        Result := A;
        K := I;
        Exit;
      end;
  end;
end;

procedure PsdGuidesApply(Doc: TImgDocument; const Data: TBytes);
var
  N, I, K, P: Integer;
  Loc: Double;
  Vert: Boolean;
  A: TArtboard;
  R: TIntRect;
  L: TGuideList;
begin
  if Length(Data) < 16 then Exit;
  N := Integer(BU32(Data, 12));
  if (N < 0) or (16 + N * 5 > Length(Data)) then Exit;
  L := nil;
  for I := 0 to N - 1 do
  begin
    P := 16 + I * 5;
    Loc := Integer(BU32(Data, P)) / 32;
    Vert := Data[P + 4] = 0;
    A := Owner(Doc, I, K);
    if A <> nil then
    begin
      R := ArtRect(Doc[K]);
      SetLength(A.Guides, Length(A.Guides) + 1);
      A.Guides[High(A.Guides)].Vertical := Vert;
      if Vert then A.Guides[High(A.Guides)].Pos := Loc - R.Left
      else A.Guides[High(A.Guides)].Pos := Loc - R.Top;
    end
    else
    begin
      if L = nil then L := DocGuides(Doc);
      if Vert then L.Add(goVertical, Loc) else L.Add(goHorizontal, Loc);
    end;
  end;
  for I := 0 to Doc.Count - 1 do
  begin
    A := ObjArtboard(Doc[I]);
    if A <> nil then A.ReadGuides := Copy(A.Guides, 0, Length(A.Guides));
  end;
end;

procedure Put32(var B: TBytes; V: Cardinal);
var
  N: Integer;
begin
  N := Length(B);
  SetLength(B, N + 4);
  B[N] := (V shr 24) and $FF;
  B[N + 1] := (V shr 16) and $FF;
  B[N + 2] := (V shr 8) and $FF;
  B[N + 3] := V and $FF;
end;

procedure Put8(var B: TBytes; V: Byte);
begin
  SetLength(B, Length(B) + 1);
  B[High(B)] := V;
end;

procedure PutGuide(var B: TBytes; Vertical: Boolean; Pos: Double);
begin
  Put32(B, Cardinal(Round(Pos * 32)));
  if Vertical then Put8(B, 0) else Put8(B, 1);
end;

function PsdGuidesResource(Doc: TImgDocument): TBytes;
var
  L: TGuideList;
  N, I, J: Integer;
  A: TArtboard;
  D: TBytes;
begin
  Result := nil;
  D := nil;
  N := 0;
  L := DocGuides(Doc, False);
  if L <> nil then N := L.Count;
  for I := 0 to Doc.Count - 1 do
  begin
    A := ObjArtboard(Doc[I]);
    if A <> nil then
    begin
      A.WriteIdx := nil;
      Inc(N, Length(A.Guides));
    end;
  end;
  if N = 0 then Exit;
  Put32(D, 1);
  Put32(D, 576); (* the default grid: 18 pixels *)
  Put32(D, 576);
  Put32(D, Cardinal(N));
  N := 0;
  if L <> nil then
    for I := 0 to L.Count - 1 do
    begin
      PutGuide(D, L[I].Orientation = goVertical, L[I].Position);
      Inc(N);
    end;
  for I := 0 to Doc.Count - 1 do
  begin
    A := ObjArtboard(Doc[I]);
    if A = nil then Continue;
    SetLength(A.WriteIdx, Length(A.Guides));
    for J := 0 to High(A.Guides) do
    begin
      PutGuide(D, A.Guides[J].Vertical, ArtGuideDocPos(Doc[I], A.Guides[J]));
      A.WriteIdx[J] := N;
      Inc(N);
    end;
  end;
  (* the entry: signature, id, empty name (padded), size, data (padded) *)
  Put8(Result, Ord('8'));
  Put8(Result, Ord('B'));
  Put8(Result, Ord('I'));
  Put8(Result, Ord('M'));
  Put8(Result, PsdGuideResource shr 8);
  Put8(Result, PsdGuideResource and $FF);
  Put8(Result, 0);
  Put8(Result, 0);
  Put32(Result, Cardinal(Length(D)));
  N := Length(Result);
  SetLength(Result, N + Length(D));
  Move(D[0], Result[N], Length(D));
  if Odd(Length(Result)) then Put8(Result, 0);
end;

{ ---- .fxp ---- }

procedure WrU32(S: TStream; V: Cardinal);
var
  B: array[0..3] of Byte;
begin
  B[0] := V and $FF;
  B[1] := (V shr 8) and $FF;
  B[2] := (V shr 16) and $FF;
  B[3] := (V shr 24) and $FF;
  S.WriteBuffer(B, 4);
end;

function RdU32(const D: TBytes; P: Integer): Cardinal;
begin
  Result := Cardinal(D[P]) or (Cardinal(D[P + 1]) shl 8) or (Cardinal(D[P + 2]) shl 16) or
    (Cardinal(D[P + 3]) shl 24);
end;

procedure SaveArtGuideChunk(Doc: TImgDocument; Data: TStream);
var
  I, J: Integer;
  A: TArtboard;
  U: UTF8String;
  B: Byte;
  F: Double;
begin
  for I := 0 to Doc.Count - 1 do
  begin
    A := ObjArtboard(Doc[I]);
    if (A = nil) or ((A.PresetName = '') and (Length(A.Guides) = 0) and (A.ReadPreset = '')) then Continue;
    WrU32(Data, Cardinal(I));
    U := UTF8String(A.PresetName);
    WrU32(Data, Cardinal(Length(U)));
    if Length(U) > 0 then Data.WriteBuffer(U[1], Length(U));
    WrU32(Data, Cardinal(Length(A.Guides)));
    for J := 0 to High(A.Guides) do
    begin
      B := Ord(A.Guides[J].Vertical);
      Data.WriteBuffer(B, 1);
      F := A.Guides[J].Pos;
      Data.WriteBuffer(F, 8);
    end;
  end;
end;

procedure LoadArtGuideChunk(Doc: TImgDocument; const Data: TBytes; Ofs, Len: Integer);
var
  P, E, Idx, N, C, J: Integer;
  A: TArtboard;
  U: UTF8String;
  F: Double;
begin
  P := Ofs;
  E := Ofs + Len;
  while P + 12 <= E do
  begin
    Idx := Integer(RdU32(Data, P));
    N := Integer(RdU32(Data, P + 4));
    if (N < 0) or (P + 8 + N + 4 > E) then Exit;
    SetLength(U, N);
    if N > 0 then Move(Data[P + 8], U[1], N);
    P := P + 8 + N;
    C := Integer(RdU32(Data, P));
    Inc(P, 4);
    if (C < 0) or (P + C * 9 > E) then Exit;
    A := nil;
    if (Idx >= 0) and (Idx < Doc.Count) then A := ObjArtboard(Doc[Idx]);
    if A <> nil then
    begin
      A.PresetName := string(U);
      SetLength(A.Guides, C);
    end;
    for J := 0 to C - 1 do
    begin
      if A <> nil then
      begin
        A.Guides[J].Vertical := Data[P] <> 0;
        Move(Data[P + 1], F, 8);
        if IsNan(F) or IsInfinite(F) then F := 0;
        A.Guides[J].Pos := F;
      end;
      Inc(P, 9);
    end;
  end;
end;

initialization
  RegisterFxpLateChunk('ARTG', SaveArtGuideChunk, LoadArtGuideChunk); (* after 'ARTB' *)

end.
