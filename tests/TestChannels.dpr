program TestChannels;

(* Tests for ImgChannels: registry, load ops, edits, PGM round trip. *)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgMask, ImgChannels;

var
  Fails, Passes: Integer;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then
  begin
    Inc(Passes);
    WriteLn('PASS ', Msg);
  end
  else
  begin
    Inc(Fails);
    WriteLn('FAIL ', Msg);
  end;
end;

procedure TestRegistry;
var
  A, B: TImgDocument;
  LA: TChannelList;
  V: Cardinal;
begin
  A := TImgDocument.Create(50, 40, clWhitePx);
  B := TImgDocument.Create(50, 40, clWhitePx);
  Check(DocChannels(A, False) = nil, 'no list before use');
  LA := DocChannels(A);
  Check((LA <> nil) and (LA.Count = 0), 'list created');
  Check(DocChannels(A) = LA, 'same list returned');
  Check(DocChannels(B) <> LA, 'per-document lists');
  V := ChannelsVersion;
  MaskRect(A.Mask, IntRect(10, 10, 20, 20), moReplace);
  SaveSelectionAsChannel(A, 'Box');
  Check(ChannelsVersion <> V, 'version bumped');
  Check((LA.Count = 1) and (LA[0].Name = 'Box') and (LA[0].Mask[15, 15] = 255)
    and (LA[0].Mask[5, 5] = 0), 'selection saved');
  SaveSelectionAsChannel(A, 'Box');
  Check(LA[1].Name = 'Box 2', 'unique name');
  A.SelectNone;
  SaveSelectionAsChannel(A, 'All');
  Check(LA[2].Mask[0, 0] = 255, 'no selection saves whole image');
  Check(DocChannels(B).Count = 0, 'other document untouched');
  ReleaseDocChannels(A);
  Check(DocChannels(A, False) = nil, 'released');
  ReleaseDocChannels(B);
  A.Free; B.Free;
end;

procedure TestLoadOps;
var
  D: TImgDocument;
  L: TChannelList;
begin
  D := TImgDocument.Create(60, 40, clWhitePx);
  L := DocChannels(D);
  MaskRect(D.Mask, IntRect(0, 0, 30, 40), moReplace);   (* left half *)
  SaveSelectionAsChannel(D, 'Left');
  MaskRect(D.Mask, IntRect(0, 0, 60, 20), moReplace);   (* top half *)
  SaveSelectionAsChannel(D, 'Top');
  Check(L.Count = 2, 'two channels');

  D.SelectNone;
  LoadChannelToSelection(D, 0, moReplace);
  Check((D.Mask[5, 30] = 255) and (D.Mask[50, 5] = 0), 'replace');
  LoadChannelToSelection(D, 1, moAdd);
  Check((D.Mask[5, 30] = 255) and (D.Mask[50, 5] = 255) and (D.Mask[50, 30] = 0), 'add');
  LoadChannelToSelection(D, 1, moSubtract);
  Check((D.Mask[5, 30] = 255) and (D.Mask[5, 5] = 0) and (D.Mask[50, 5] = 0), 'subtract');
  LoadChannelToSelection(D, 0, moReplace);
  LoadChannelToSelection(D, 1, moIntersect);
  Check((D.Mask[5, 5] = 255) and (D.Mask[5, 30] = 0) and (D.Mask[50, 5] = 0), 'intersect');

  D.SelectNone;
  LoadChannelToSelection(D, 0, moSubtract);
  Check((D.Mask[50, 30] = 255) and (D.Mask[5, 5] = 0), 'subtract from no selection = whole minus channel');
  D.SelectNone;
  LoadChannelToSelection(D, 0, moAdd);
  Check((D.Mask[5, 5] = 255) and (D.Mask[50, 5] = 0), 'add to no selection = channel');

  (* channel of another size is scaled *)
  D.ResizeImage(120, 80);
  D.SelectNone;
  LoadChannelToSelection(D, 0, moReplace);
  Check((D.Mask.Width = 120) and (D.Mask[20, 70] = 255) and (D.Mask[100, 10] = 0), 'scaled to new doc size');
  ReleaseDocChannels(D);
  D.Free;
end;

procedure TestEdits;
var
  D: TImgDocument;
  L: TChannelList;
  C: TImgChannel;
begin
  D := TImgDocument.Create(30, 30, clWhitePx);
  L := DocChannels(D);
  MaskRect(D.Mask, IntRect(0, 0, 10, 10), moReplace);
  SaveSelectionAsChannel(D, 'A');
  C := DuplicateChannel(D, 0);
  Check((L.Count = 2) and (L[1] = C) and (C.Name = 'A copy') and (C.Mask[5, 5] = 255), 'duplicate');
  C.Mask[5, 5] := 7;
  Check(L[0].Mask[5, 5] = 255, 'duplicate is a deep copy');
  InvertChannel(D, 0);
  Check((L[0].Mask[5, 5] = 0) and (L[0].Mask[20, 20] = 255), 'invert');
  RenameChannel(D, 1, 'Sky');
  Check(L[1].Name = 'Sky', 'rename');
  RenameChannel(D, 1, 'A');
  Check(L[1].Name = 'A 2', 'rename to taken name made unique');
  RenameChannel(D, 1, '  ');
  Check(L[1].Name = 'A 2', 'empty rename ignored');
  DeleteChannel(D, 0);
  Check((L.Count = 1) and (L[0].Name = 'A 2'), 'delete');
  try
    DeleteChannel(D, 5);
    Check(False, 'bad index raises');
  except
    on E: EListError do Check(True, 'bad index raises');
  end;
  ReleaseDocChannels(D);
  D.Free;
end;

procedure TestFromPixels;
var
  R: TRaster;
  M: TMask;
  D: TImgDocument;
  C: TImgChannel;
begin
  R := TRaster.Create(4, 1);
  R[0, 0] := MakePixel(255, 0, 0);
  R[1, 0] := MakePixel(0, 255, 0);
  R[2, 0] := MakePixel(255, 255, 255, 128);
  R[3, 0] := MakePixel(0, 0, 0);
  M := TMask.Create(0, 0);
  MaskFromLuminance(M, R);
  Check((M.Width = 4) and (M[0, 0] = 76) and (M[1, 0] = 149) and (M[3, 0] = 0), 'luminance');
  Check(Abs(M[2, 0] - 127) <= 1, 'luminance weighted by alpha');
  MaskFromColorChannel(M, R, ccRed);
  Check((M[0, 0] = 255) and (M[1, 0] = 0), 'red channel');
  MaskFromColorChannel(M, R, ccGreen);
  Check((M[0, 0] = 0) and (M[1, 0] = 255), 'green channel');
  MaskFromColorChannel(M, R, ccAlpha);
  Check((M[2, 0] = 128) and (M[0, 0] = 255), 'alpha channel');
  M.Free;
  R.Free;
  D := TImgDocument.Create(10, 10, MakePixel(0, 0, 255));
  C := ChannelFromImage(D, ccBlue, 'Blue');
  Check((C.Mask.Width = 10) and (C.Mask[3, 3] = 255), 'channel from image');
  ReleaseDocChannels(D);
  D.Free;
end;

procedure TestPGM;
var
  M, M2: TMask;
  S: TMemoryStream;
  X, Y: Integer;
  Same: Boolean;
  Txt: AnsiString;
  FN: string;
  D: TImgDocument;
  C: TImgChannel;
begin
  M := TMask.Create(17, 9);
  for Y := 0 to 8 do
    for X := 0 to 16 do
      M[X, Y] := (X * 15 + Y * 7) and 255;
  S := TMemoryStream.Create;
  SaveMaskPGMToStream(M, S);
  S.Position := 0;
  M2 := LoadMaskPGMFromStream(S);
  Same := (M2.Width = 17) and (M2.Height = 9);
  if Same then
    for Y := 0 to 8 do
      for X := 0 to 16 do
        if M[X, Y] <> M2[X, Y] then Same := False;
  Check(Same, 'P5 round trip');
  M2.Free;

  S.Clear;
  Txt := 'P2'#10'# comment'#10'3 2'#10'15'#10'0 15 7'#10'15 0 3'#10;
  S.WriteBuffer(Txt[1], Length(Txt));
  S.Position := 0;
  M2 := LoadMaskPGMFromStream(S);
  Check((M2.Width = 3) and (M2[1, 0] = 255) and (M2[2, 0] = 119) and (M2[0, 1] = 255), 'P2 with maxval 15');
  M2.Free;

  S.Clear;
  Txt := 'P5 2 1 65535'#10#$FF#$FF#$80#$00;
  S.WriteBuffer(Txt[1], Length(Txt));
  S.Position := 0;
  M2 := LoadMaskPGMFromStream(S);
  Check((M2[0, 0] = 255) and (Abs(M2[1, 0] - 128) <= 1), 'P5 16-bit');
  M2.Free;

  S.Clear;
  Txt := 'P5 100 100 255'#10'abc';
  S.WriteBuffer(Txt[1], Length(Txt));
  S.Position := 0;
  try
    LoadMaskPGMFromStream(S).Free;
    Check(False, 'truncated rejected');
  except
    on E: EChannelFormat do Check(True, 'truncated rejected');
  end;
  S.Clear;
  Txt := 'P6 1 1 255'#10'abc';
  S.WriteBuffer(Txt[1], Length(Txt));
  S.Position := 0;
  try
    LoadMaskPGMFromStream(S).Free;
    Check(False, 'non-PGM rejected');
  except
    on E: EChannelFormat do Check(True, 'non-PGM rejected');
  end;
  S.Free;

  (* files *)
  D := TImgDocument.Create(17, 9, clWhitePx);
  AddChannel(D, 'Ramp', M);
  FN := IncludeTrailingPathDelimiter(GetTempDir) + 'fmx_chan_test.pgm';
  ExportChannelPGM(D, 0, FN);
  C := ImportChannelPGM(D, FN);
  Check((DocChannels(D).Count = 2) and (C.Name = 'fmx_chan_test') and (C.Mask[16, 8] = M[16, 8]), 'export/import file');
  DeleteFile(FN);
  ReleaseDocChannels(D);
  D.Free;
  M.Free;
end;

begin
  Fails := 0; Passes := 0;
  TestRegistry;
  TestLoadOps;
  TestEdits;
  TestFromPixels;
  TestPGM;
  WriteLn(Format('%d passed, %d failed', [Passes, Fails]));
  if Fails > 0 then Halt(1);
end.
