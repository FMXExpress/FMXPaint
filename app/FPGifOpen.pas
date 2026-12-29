unit FPGifOpen;

(*
  FMXPaint - opening GIF files, large ones included.

  Registers the '.gif' loader with ImgFile. Small GIFs load exactly as
  before (one object per frame, frames after the first hidden), only with
  less peak memory: frame rasters are handed over instead of copied.

  When loading every frame would need more than GifLargeLimit bytes (1 GB,
  512 MB in a 32-bit build), the user picks what to load: every frame, the
  first frame only, every Nth frame or a range, with the memory each needs.
  Frames of such a subset are named after their number in the file and
  carry their delay (merged over skipped frames when the timing is kept)
  and the loop count as Animation name tags. The choice is remembered per
  file, so Revert loads the same frames.
  Outside an interactive open (thumbnails, previews) a large GIF quietly
  loads its first frame only.

  Saving .gif is not registered here: ImgFile's own writer stays in use.
*)

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.StdCtrls, FMX.ListBox, FMX.SpinBox,
  FMX.Platform,
  ImgCore, ImgGif, ImgFile, ImgAnim, FPDialogs;

var
  (* bytes of decoded frames above which the user is asked *)
  GifLargeLimit: Int64;
  (* ask for large GIFs even when no interactive open is detected (harness) *)
  GifOpenAlwaysAsk: Boolean = False;

(* the loader registered for '.gif' (public for tests and harnesses) *)
function LoadGifDocument(S: TStream): TImgDocument;

(* the large-GIF dialog; False on Cancel *)
function DlgGifLoadOptions(const FileTitle: string; const Info: TGifInfo;
  var Opts: TGifLoadOptions): Boolean;

implementation

type
  TRememberedChoice = record
    FileName: string;
    FileSize: Int64;
    Opts: TGifLoadOptions;
  end;

var
  GChoices: array of TRememberedChoice;

function MemText(Bytes: Int64): string;
begin
  if Bytes >= Int64(1024) * 1024 * 1024 then
    Result := Format('%.1f GB', [Bytes / (1024.0 * 1024 * 1024)])
  else
    Result := SizeText(Bytes);
end;

function FindChoice(const FN: string; Size: Int64; out Opts: TGifLoadOptions): Boolean;
var
  I: Integer;
begin
  Result := False;
  if FN = '' then Exit;
  for I := 0 to High(GChoices) do
    if SameText(GChoices[I].FileName, FN) and (GChoices[I].FileSize = Size) then
    begin
      Opts := GChoices[I].Opts;
      Exit(True);
    end;
end;

procedure RememberChoice(const FN: string; Size: Int64; const Opts: TGifLoadOptions);
var
  I: Integer;
begin
  if FN = '' then Exit;
  for I := 0 to High(GChoices) do
    if SameText(GChoices[I].FileName, FN) then
    begin
      GChoices[I].FileSize := Size;
      GChoices[I].Opts := Opts;
      Exit;
    end;
  I := Length(GChoices);
  SetLength(GChoices, I + 1);
  GChoices[I].FileName := FN;
  GChoices[I].FileSize := Size;
  GChoices[I].Opts := Opts;
end;

(* an interactive open shows the busy cursor (TMainForm.OpenFile) *)
function InteractiveOpen: Boolean;
var
  CS: IFMXCursorService;
begin
  Result := GifOpenAlwaysAsk;
  if Result then Exit;
  if TPlatformServices.Current.SupportsPlatformService(IFMXCursorService, CS) then
    Result := CS.GetCursor = crHourGlass;
end;

(* ---------- dialog ---------- *)

type
  TGifOpenDlg = class(TFPDialog)
  public
    FInfo: TGifInfo;
    FMode: TComboBox;
    FStep, FFrom, FTo: TSpinBox;
    FMerge: TCheckBox;
    FNeed, FCount: TLabel;
    procedure Build(const FileTitle: string; const Info: TGifInfo; const Opts: TGifLoadOptions);
    procedure Changed(Sender: TObject);
    function Options: TGifLoadOptions;
  end;

procedure TGifOpenDlg.Build(const FileTitle: string; const Info: TGifInfo;
  const Opts: TGifLoadOptions);
var
  L: TLabel;
  O: TGifLoadOptions;
  Every, First: Int64;
  Mode: Integer;
begin
  FInfo := Info;
  O := GifDefaultLoadOptions;
  Every := GifEstimateLoadBytes(Info, O);
  O.MaxFrames := 1;
  First := GifEstimateLoadBytes(Info, O);
  L := AddLabel(Format('%s: %d x %d px, %d frames, %.1f s per loop.',
    [FileTitle, Info.Width, Info.Height, Info.FrameCount, Info.TotalDurationMs / 1000]), 16, 12, 440);
  L.Height := 20;
  L := AddLabel(Format('Loading every frame needs about %s of memory. Choose what to load:',
    [MemText(Every)]), 16, 34, 440);
  L.Height := 20;
  AddLabel('Load:', 16, 70, 120);
  if Opts.MaxFrames = 1 then Mode := 1
  else if Opts.Step > 1 then Mode := 2
  else if (Opts.FirstFrame > 0) or (Opts.LastFrame >= 0) then Mode := 3
  else Mode := 0;
  FMode := AddCombo(140, 68, 300, [
    Format('All frames (%s)', [MemText(Every)]),
    Format('First frame only (%s)', [MemText(First)]),
    'Every Nth frame',
    'A range of frames'], Mode);
  AddLabel('Every Nth: N =', 16, 106, 120);
  FStep := AddSpin(140, 104, 90, 2, Max(2, Info.FrameCount), Max(2, Opts.Step));
  AddLabel('From frame:', 16, 140, 120);
  FFrom := AddSpin(140, 138, 90, 1, Max(1, Info.FrameCount), Opts.FirstFrame + 1);
  AddLabel('to:', 244, 140, 30);
  if Opts.LastFrame >= 0 then
    FTo := AddSpin(280, 138, 90, 1, Max(1, Info.FrameCount), Opts.LastFrame + 1)
  else
    FTo := AddSpin(280, 138, 90, 1, Max(1, Info.FrameCount), Max(1, Info.FrameCount));
  FMerge := AddCheck('Keep the timing (skipped frames add to the delay of the frame before)',
    16, 174, Opts.MergeDelays or (Mode <> 1), 440);
  AddLabel('Frames loaded:', 16, 208, 120);
  FCount := AddLabel('', 140, 208, 300);
  AddLabel('Memory:', 16, 230, 120);
  FNeed := AddLabel('', 140, 230, 300);
  FMode.OnChange := Changed;
  FStep.OnChange := Changed;
  FFrom.OnChange := Changed;
  FTo.OnChange := Changed;
  AddOkCancel('Open');
  Changed(nil);
end;

function TGifOpenDlg.Options: TGifLoadOptions;
begin
  Result := GifDefaultLoadOptions;
  Result.MaxTotalPixels := -1;
  case FMode.ItemIndex of
    1: Result.MaxFrames := 1;
    2:
      begin
        Result.Step := Max(2, Round(FStep.Value));
        Result.MergeDelays := FMerge.IsChecked;
      end;
    3:
      begin
        Result.FirstFrame := Max(0, Round(FFrom.Value) - 1);
        Result.LastFrame := Max(Result.FirstFrame, Round(FTo.Value) - 1);
        Result.MergeDelays := FMerge.IsChecked;
      end;
  end;
end;

procedure TGifOpenDlg.Changed(Sender: TObject);
var
  O: TGifLoadOptions;
  N: Integer;
begin
  FStep.Enabled := FMode.ItemIndex = 2;
  FFrom.Enabled := FMode.ItemIndex = 3;
  FTo.Enabled := FMode.ItemIndex = 3;
  FMerge.Enabled := FMode.ItemIndex in [2, 3];
  O := Options;
  N := GifSelectedFrames(FInfo.FrameCount, O);
  FCount.Text := Format('%d of %d', [N, FInfo.FrameCount]);
  FNeed.Text := 'about ' + MemText(GifEstimateLoadBytes(FInfo, O));
end;

function DlgGifLoadOptions(const FileTitle: string; const Info: TGifInfo;
  var Opts: TGifLoadOptions): Boolean;
var
  D: TGifOpenDlg;
begin
  D := TGifOpenDlg.CreateDlg('Open Large GIF', 470, 310);
  try
    D.Build(FileTitle, Info, Opts);
    Result := D.Execute;
    if Result then Opts := D.Options;
  finally
    D.Free;
  end;
end;

(* ---------- loader ---------- *)

(* the document ImgFile.DocFromGif builds, without copying the rasters *)
function DocFromAnimation(Anim: TGifAnimation; Subset: Boolean): TImgDocument;
var
  I: Integer;
  Obj: TImgObject;
  R: TRaster;

  (* a subset keeps the source frame numbers and, as name tags, the
     (possibly merged) delays and the loop count *)
  function FrameName(I: Integer): string;
  var
    T: TAnimTags;
  begin
    if Subset and (Anim.Frame(I).SourceIndex >= 0) then
    begin
      T.HasDelay := True;
      if Anim.Frame(I).DelayMs <= 0 then T.DelayMs := AnimDefaultDelayMs
      else T.DelayMs := EnsureRange(Anim.Frame(I).DelayMs, AnimMinDelayMs, AnimMaxDelayMs);
      T.HasLoop := I = 0;
      T.LoopCount := Anim.LoopCount;
      T.KeepBackground := False;
      Result := AnimBuildName('Frame ' + IntToStr(Anim.Frame(I).SourceIndex + 1), T);
    end
    else
      Result := 'Frame ' + IntToStr(I + 1);
  end;

begin
  if Anim.FrameCount = 0 then raise EImgFormat.Create('GIF: no images in file');
  Result := TImgDocument.Create(Max(1, Anim.Width), Max(1, Anim.Height), clTransparentPx);
  try
    R := Anim.ExtractRaster(0);
    Result[0].Raster.Free;
    Result[0].Raster := R;
    if (Anim.FrameCount > 1) or Subset then
    begin
      Result[0].Name := FrameName(0);
      for I := 1 to Anim.FrameCount - 1 do
      begin
        Obj := TImgObject.Create(FrameName(I), 0, 0);
        Obj.Raster.Free;
        Obj.Raster := Anim.ExtractRaster(I);
        Obj.Visible := False;
        Result.ActiveIndex := Result.Count - 1;
        Result.AddObject(Obj);
      end;
    end;
    Result.ActiveIndex := 0;
    Result.Modified := False;
  except
    Result.Free;
    raise;
  end;
end;

function LoadGifDocument(S: TStream): TImgDocument;
var
  Info: TGifInfo;
  Opts: TGifLoadOptions;
  Anim: TGifAnimation;
  FN: string;
  Start, Size: Int64;
  Subset: Boolean;
begin
  Start := S.Position;
  Opts := GifDefaultLoadOptions;
  Subset := False;
  if GifScan(S, Info) and (Info.DecodedBytes > GifLargeLimit) then
  begin
    FN := '';
    if S is TFileStream then FN := TFileStream(S).FileName;
    Size := S.Size - Start;
    if not FindChoice(FN, Size, Opts) then
    begin
      Opts := GifDefaultLoadOptions;
      Opts.MaxFrames := 1;
      if InteractiveOpen then
      begin
        (* suggest every Nth frame, with N just large enough to fit *)
        Opts.MaxFrames := 0;
        Opts.Step := 2;
        Opts.MergeDelays := True;
        while (Opts.Step < Info.FrameCount) and
          (GifEstimateLoadBytes(Info, Opts) > GifLargeLimit) do Inc(Opts.Step);
        if FN <> '' then FN := ExtractFileName(FN) else FN := 'GIF';
        if not DlgGifLoadOptions(FN, Info, Opts) then Abort;
        if S is TFileStream then RememberChoice(TFileStream(S).FileName, Size, Opts);
      end;
    end;
    Opts.MaxTotalPixels := -1;
    Subset := GifSelectedFrames(Info.FrameCount, Opts) < Info.FrameCount;
  end;
  S.Position := Start;
  Anim := TGifAnimation.Create;
  try
    Anim.LoadFromStreamEx(S, Opts);
    Result := DocFromAnimation(Anim, Subset);
  finally
    Anim.Free;
  end;
end;

initialization
  if SizeOf(Pointer) = 4 then
    GifLargeLimit := Int64(512) * 1024 * 1024
  else
    GifLargeLimit := Int64(1024) * 1024 * 1024;
  RegisterImageFormat('.gif', 'GIF image', LoadGifDocument, nil, nil);

end.
