unit ImgUndo;

(*
  FMXPaint - unlimited multi-level undo / redo.

  Model
  - Push(Description) is called BEFORE a command modifies the document. It
    records a snapshot of the current state and discards any redo states.
  - The state after the newest command is captured lazily by the first
    Undo, so Redo can return to it.
  - Undo / Redo / RevertTo restore through Doc.AssignFrom, so the UI's
    document instance and its OnChange handler stay valid, then call
    Doc.Changed.

  Memory
  - Snapshots do not hold full document clones. Every raster (and the
    selection mask) is stored in a reference-counted shared buffer. When a
    snapshot is taken, each object's raster is looked up by size plus a
    cheap 64-bit hash of its data; a candidate is confirmed with a byte
    compare, so a hash collision can never restore the wrong pixels.
    Unchanged objects therefore cost nothing in later snapshots.
  - MemoryUsed counts every shared buffer once. When it exceeds the cap
    given to Create, the oldest snapshots are dropped (the newest one is
    always kept).
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, Contnrs, ImgCore;

type
  (* A reference-counted copy of a raster or of a selection mask *)
  TUndoBuffer = class
  public
    Raster: TRaster;
    Mask: TMask;
    Hi: TRasterHi;           (* hibit *)
    Width, Height: Integer;
    Hash: UInt64;
    RefCount: Integer;
    destructor Destroy; override;
    function Bytes: Int64;
  end;

  TUndoObjectState = record
    Name: string;
    Left, Top: Integer;
    Opacity: Byte;
    Visible: Boolean;
    Locked: Boolean;
    BlendMode: TBlendMode;
    Buffer: TUndoBuffer;
    (* ---- adjustment layers: for objects of a subclass (TImgObject.Clone is
       virtual), a pixel-less clone that Restore clones back; nil otherwise ---- *)
    Proto: TImgObject;
    HiBuffer: TUndoBuffer;   (* hibit: nil when the object had no Hi *)
    (* ---- layers: depth, clipping, PSD data, layer mask (pixel-less
       clone + its pixels in a shared buffer) ---- *)
    Depth: Integer;
    Clipped: Boolean;
    PsdKind: Byte;
    PsdKeep: TBytes;
    TextGammaBlend: Boolean;
    LMask: TLayerMask;
    LMBuffer: TUndoBuffer;
  end;

  (* ---- undo extensions ----
     A feature unit that keeps extra per-document state outside
     TImgDocument (guides, ...) registers a Capture / Restore pair. Capture
     returns an object the snapshot owns (nil = nothing to keep); Restore
     gets it back (possibly nil) after the document itself was restored. *)
  TUndoExtCapture = function(Doc: TImgDocument): TObject;
  TUndoExtRestore = procedure(Doc: TImgDocument; Data: TObject);
  TUndoExtraArray = array of TObject;

  TUndoSnapshot = class
  public
    Extras: TUndoExtraArray;  (* one per registered undo extension *)
    Description: string;
    Width, Height: Integer;
    ActiveIndex: Integer;
    FileName: string;
    Modified: Boolean;
    DPI: Integer;
    IccProfile: TBytes;          (* colour management: document profile *)
    BitDepth: Integer;       (* hibit *)
    TextGamma: Single;       (* layers: how the document mixes *)
    LabBlend: Boolean;
    CmykBlend: Boolean;      (* labmix *)
    CmykBlendIcc: TBytes;    (* labmix: shared with the document *)
    LinearBlend: Boolean;    (* compose32 *)
    LinearScale: Double;     (* compose2 *)
    Objects: array of TUndoObjectState;
    MaskBuffer: TUndoBuffer;
  end;

  TUndoStack = class
  private
    FDoc: TImgDocument;
    FMaxBytes: Int64;
    FItems: TObjectList;     (* TUndoSnapshot: state before command I; owns nothing else *)
    FTop: TUndoSnapshot;     (* state after the newest command, captured on first Undo *)
    FIndex: Integer;         (* number of commands currently applied *)
    FPool: TList;            (* all live TUndoBuffer *)
    FMemory: Int64;
    FOnChange: TNotifyEvent;
    function Capture(const Desc: string): TUndoSnapshot;
    procedure Restore(Snap: TUndoSnapshot);
    procedure ReleaseSnapshot(Snap: TUndoSnapshot);
    function AcquireRaster(R: TRaster): TUndoBuffer;
    function AcquireMask(M: TMask): TUndoBuffer;
    function AcquireHi(R: TRasterHi): TUndoBuffer;  (* hibit *)
    procedure ReleaseBuffer(B: TUndoBuffer);
    procedure DeleteItem(Index: Integer);
    procedure EnforceCap;
    procedure DoChange;
    function GetItem(Index: Integer): TUndoSnapshot;
  public
    constructor Create(ADoc: TImgDocument; AMaxBytes: Int64 = 768 * 1024 * 1024);
    destructor Destroy; override;
    procedure SetDocument(ADoc: TImgDocument); (* clears history *)
    procedure Push(const Description: string);  (* call BEFORE modifying the doc: snapshot current state *)
    procedure Undo;
    procedure Redo;
    function CanUndo: Boolean;
    function CanRedo: Boolean;
    function UndoDescription: string;
    function RedoDescription: string;
    procedure Clear;
    function Count: Integer;
    function Description(Index: Integer): string;  (* history list, 0 = oldest *)
    procedure RevertTo(Index: Integer);             (* jump to the state before command Index *)
    function MemoryUsed: Int64;
    (* extras *)
    function CurrentIndex: Integer;   (* commands applied: Undo goes to CurrentIndex-1; equals Count when nothing is undone *)
    procedure DiscardLast;            (* forget the newest Push (e.g. a cancelled command); doc untouched *)
    property MaxBytes: Int64 read FMaxBytes write FMaxBytes;
    property Document: TImgDocument read FDoc;
    property OnChange: TNotifyEvent read FOnChange write FOnChange; (* history list changed *)
  end;

procedure RegisterUndoExtension(Capture: TUndoExtCapture; Restore: TUndoExtRestore);

(* 64-bit FNV-style hash over a block of memory, word at a time *)
function HashMemory(P: Pointer; Size: Integer): UInt64;

implementation

type
  TUndoExtension = record
    Capture: TUndoExtCapture;
    Restore: TUndoExtRestore;
  end;
  TUndoExtensionArray = array of TUndoExtension;

var
  GUndoExt: TUndoExtensionArray;

procedure RegisterUndoExtension(Capture: TUndoExtCapture; Restore: TUndoExtRestore);
var
  N: Integer;
begin
  N := Length(GUndoExt);
  SetLength(GUndoExt, N + 1);
  GUndoExt[N].Capture := Capture;
  GUndoExt[N].Restore := Restore;
end;

type
  TCardArr = array[0..(MaxInt div 4) - 1] of Cardinal;
  PCardArr = ^TCardArr;
  TByteArr = array[0..MaxInt - 1] of Byte;
  PByteArr = ^TByteArr;

function HashMemory(P: Pointer; Size: Integer): UInt64;
const
  Prime: UInt64 = $100000001B3;
var
  I, N: Integer;
  C: PCardArr;
  B: PByteArr;
begin
  Result := UInt64($CBF29CE484222325);
  if (P = nil) or (Size <= 0) then Exit;
  C := PCardArr(P);
  N := Size div 4;
  for I := 0 to N - 1 do
    Result := (Result xor C^[I]) * Prime;
  B := PByteArr(P);
  for I := N * 4 to Size - 1 do
    Result := (Result xor B^[I]) * Prime;
  Result := Result xor UInt64(Size);
end;

function RasterBytes(R: TRaster): Integer;
begin
  Result := R.Width * R.Height * SizeOf(TPixel);
end;

function RasterPtr(R: TRaster): Pointer;
begin
  if (R.Width > 0) and (R.Height > 0) then Result := R.PixelPtr(0, 0) else Result := nil;
end;

function MaskPtr(M: TMask): Pointer;
begin
  if (M.Width > 0) and (M.Height > 0) then Result := M.RowPtr(0) else Result := nil;
end;

{ TUndoBuffer }

destructor TUndoBuffer.Destroy;
begin
  Raster.Free;
  Mask.Free;
  Hi.Free;
  inherited;
end;

function TUndoBuffer.Bytes: Int64;
begin
  Result := 64;
  if Raster <> nil then Inc(Result, Int64(Width) * Height * SizeOf(TPixel));
  if Mask <> nil then Inc(Result, Int64(Width) * Height);
  if Hi <> nil then Inc(Result, Hi.DataBytes);
end;

{ TUndoStack }

constructor TUndoStack.Create(ADoc: TImgDocument; AMaxBytes: Int64);
begin
  inherited Create;
  FDoc := ADoc;
  FMaxBytes := AMaxBytes;
  FItems := TObjectList.Create(False);
  FPool := TList.Create;
end;

destructor TUndoStack.Destroy;
begin
  Clear;
  FItems.Free;
  FPool.Free;
  inherited;
end;

procedure TUndoStack.DoChange;
begin
  if Assigned(FOnChange) then FOnChange(Self);
end;

function TUndoStack.GetItem(Index: Integer): TUndoSnapshot;
begin
  Result := TUndoSnapshot(FItems[Index]);
end;

function TUndoStack.AcquireRaster(R: TRaster): TUndoBuffer;
var
  I, N: Integer;
  H: UInt64;
  B: TUndoBuffer;
begin
  N := RasterBytes(R);
  H := HashMemory(RasterPtr(R), N);
  for I := 0 to FPool.Count - 1 do
  begin
    B := TUndoBuffer(FPool[I]);
    if (B.Raster <> nil) and (B.Hash = H) and (B.Width = R.Width) and (B.Height = R.Height) and
      ((N = 0) or CompareMem(RasterPtr(B.Raster), RasterPtr(R), N)) then
    begin
      Inc(B.RefCount);
      Exit(B);
    end;
  end;
  B := TUndoBuffer.Create;
  B.Raster := R.Clone;
  B.Width := R.Width;
  B.Height := R.Height;
  B.Hash := H;
  B.RefCount := 1;
  FPool.Add(B);
  Inc(FMemory, B.Bytes);
  Result := B;
end;

function TUndoStack.AcquireMask(M: TMask): TUndoBuffer;
var
  I, N: Integer;
  H: UInt64;
  B: TUndoBuffer;
begin
  N := M.Width * M.Height;
  H := HashMemory(MaskPtr(M), N);
  for I := 0 to FPool.Count - 1 do
  begin
    B := TUndoBuffer(FPool[I]);
    if (B.Mask <> nil) and (B.Hash = H) and (B.Width = M.Width) and (B.Height = M.Height) and
      ((N = 0) or CompareMem(MaskPtr(B.Mask), MaskPtr(M), N)) then
    begin
      Inc(B.RefCount);
      Exit(B);
    end;
  end;
  B := TUndoBuffer.Create;
  B.Mask := M.Clone;
  B.Width := M.Width;
  B.Height := M.Height;
  B.Hash := H;
  B.RefCount := 1;
  FPool.Add(B);
  Inc(FMemory, B.Bytes);
  Result := B;
end;

(* hibit: same sharing scheme for the 16-bit companion rasters *)
function TUndoStack.AcquireHi(R: TRasterHi): TUndoBuffer;
var
  I: Integer;
  N: Int64;
  H: UInt64;
  B: TUndoBuffer;
begin
  N := R.DataBytes;
  H := HashMemory(R.DataPtr, Integer(N));
  for I := 0 to FPool.Count - 1 do
  begin
    B := TUndoBuffer(FPool[I]);
    if (B.Hi <> nil) and (B.Hash = H) and (B.Width = R.HiWidth) and (B.Height = R.HiHeight) and
      ((N = 0) or CompareMem(B.Hi.DataPtr, R.DataPtr, Integer(N))) then
    begin
      Inc(B.RefCount);
      Exit(B);
    end;
  end;
  B := TUndoBuffer.Create;
  B.Hi := R.CloneHi;
  B.Width := R.HiWidth;
  B.Height := R.HiHeight;
  B.Hash := H;
  B.RefCount := 1;
  FPool.Add(B);
  Inc(FMemory, B.Bytes);
  Result := B;
end;

procedure TUndoStack.ReleaseBuffer(B: TUndoBuffer);
begin
  if B = nil then Exit;
  Dec(B.RefCount);
  if B.RefCount <= 0 then
  begin
    Dec(FMemory, B.Bytes);
    FPool.Remove(B);
    B.Free;
  end;
end;

procedure TUndoStack.ReleaseSnapshot(Snap: TUndoSnapshot);
var
  I: Integer;
begin
  if Snap = nil then Exit;
  for I := 0 to High(Snap.Objects) do
  begin
    ReleaseBuffer(Snap.Objects[I].Buffer);
    Snap.Objects[I].Proto.Free; (* adjustment layers *)
    Snap.Objects[I].LMask.Free; (* layers *)
    ReleaseBuffer(Snap.Objects[I].LMBuffer);
    ReleaseBuffer(Snap.Objects[I].HiBuffer); (* hibit *)
  end;
  ReleaseBuffer(Snap.MaskBuffer);
  Dec(FMemory, 256 + Length(Snap.Objects) * 64);
  for I := 0 to High(Snap.Extras) do Snap.Extras[I].Free;
  Snap.Free;
end;

function TUndoStack.Capture(const Desc: string): TUndoSnapshot;
var
  I: Integer;
  Obj: TImgObject;
  Keep: TRaster;
  KeepHi: TRasterHi; (* hibit: the clone must not copy the 16-bit data *)
  KeepLM: TLayerMask; (* layers *)
begin
  Result := TUndoSnapshot.Create;
  Result.Description := Desc;
  Result.Width := FDoc.Width;
  Result.Height := FDoc.Height;
  Result.ActiveIndex := FDoc.ActiveIndex;
  Result.FileName := FDoc.FileName;
  Result.Modified := FDoc.Modified;
  Result.DPI := FDoc.DPI;
  Result.IccProfile := Copy(FDoc.IccProfile, 0, Length(FDoc.IccProfile)); (* colour management *)
  Result.BitDepth := FDoc.BitDepth;
  Result.TextGamma := FDoc.TextGamma; (* layers *)
  Result.LabBlend := FDoc.LabBlend;
  Result.CmykBlend := FDoc.CmykBlend; (* labmix *)
  Result.CmykBlendIcc := FDoc.CmykBlendIcc; (* labmix *)
  Result.LinearBlend := FDoc.LinearBlend; (* compose32 *)
  Result.LinearScale := FDoc.LinearScale; (* compose2 *)
  SetLength(Result.Objects, FDoc.Count);
  for I := 0 to FDoc.Count - 1 do
  begin
    Obj := FDoc[I];
    Result.Objects[I].Name := Obj.Name;
    Result.Objects[I].Left := Obj.Left;
    Result.Objects[I].Top := Obj.Top;
    Result.Objects[I].Opacity := Obj.Opacity;
    Result.Objects[I].Visible := Obj.Visible;
    Result.Objects[I].Locked := Obj.Locked;
    Result.Objects[I].BlendMode := Obj.BlendMode;
    Result.Objects[I].Buffer := AcquireRaster(Obj.Raster);
    (* ---- adjustment layers: keep the subclass and its parameters; the
       pixels stay in the shared buffer ---- *)
    Result.Objects[I].Proto := nil;
    if Obj.ClassType <> TImgObject then
    begin
      Keep := Obj.Raster;
      KeepHi := Obj.Hi;
      KeepLM := Obj.LayerMask;
      Obj.Raster := TRaster.Create(0, 0);
      Obj.Hi := nil;
      Obj.LayerMask := nil;
      try
        Result.Objects[I].Proto := Obj.Clone;
      finally
        Obj.Raster.Free;
        Obj.Raster := Keep;
        Obj.Hi := KeepHi;
        Obj.LayerMask := KeepLM;
      end;
    end;
    (* ---- layers ---- *)
    Result.Objects[I].Depth := Obj.Depth;
    Result.Objects[I].Clipped := Obj.Clipped;
    Result.Objects[I].PsdKind := Obj.PsdKind;
    Result.Objects[I].PsdKeep := Obj.PsdKeep;
    Result.Objects[I].TextGammaBlend := Obj.TextGammaBlend;
    Result.Objects[I].LMask := nil;
    Result.Objects[I].LMBuffer := nil;
    if Obj.LayerMask <> nil then
    begin
      Result.Objects[I].LMBuffer := AcquireRaster(Obj.LayerMask.Raster);
      Keep := Obj.LayerMask.Raster;
      Obj.LayerMask.Raster := TRaster.Create(0, 0);
      try
        Result.Objects[I].LMask := TLayerMask(Obj.LayerMask.Clone);
      finally
        Obj.LayerMask.Raster.Free;
        Obj.LayerMask.Raster := Keep;
      end;
    end;
    (* ---- end layers ---- *)
    (* ---- end adjustment layers ---- *)
    if Obj.Hi <> nil then Result.Objects[I].HiBuffer := AcquireHi(Obj.Hi)
    else Result.Objects[I].HiBuffer := nil;
  end;
  Result.MaskBuffer := AcquireMask(FDoc.Mask);
  Inc(FMemory, 256 + Length(Result.Objects) * 64);
  SetLength(Result.Extras, Length(GUndoExt));
  for I := 0 to High(GUndoExt) do
    Result.Extras[I] := GUndoExt[I].Capture(FDoc);
end;

procedure TUndoStack.Restore(Snap: TUndoSnapshot);
var
  Tmp: TImgDocument;
  I: Integer;
  Obj: TImgObject;
  Borrowed: array of TImgObject;
begin
  if (Snap = nil) or (FDoc = nil) then Exit;
  (* Build a temporary document whose objects borrow the shared rasters
     (no copy), let AssignFrom deep-copy it, then hand the rasters back. *)
  Tmp := TImgDocument.Create(Snap.Width, Snap.Height, clTransparentPx);
  SetLength(Borrowed, Length(Snap.Objects));
  try
    for I := 0 to High(Snap.Objects) do
    begin
      if Snap.Objects[I].Proto <> nil then
      begin
        (* ---- adjustment layers ---- *)
        Obj := Snap.Objects[I].Proto.Clone;
        if I = 0 then Tmp.ReplaceObject(0, Obj)
        else
        begin
          Tmp.ActiveIndex := I - 1;
          Tmp.AddObject(Obj);
        end;
      end
      else if I = 0 then
        Obj := Tmp[0]
      else
      begin
        Obj := TImgObject.Create('', 0, 0);
        Tmp.ActiveIndex := I - 1;
        Tmp.AddObject(Obj);
      end;
      Obj.Raster.Free;
      Obj.Raster := Snap.Objects[I].Buffer.Raster;
      if Snap.Objects[I].HiBuffer <> nil then Obj.Hi := Snap.Objects[I].HiBuffer.Hi; (* hibit *)
      Borrowed[I] := Obj;
      Obj.Name := Snap.Objects[I].Name;
      Obj.Left := Snap.Objects[I].Left;
      Obj.Top := Snap.Objects[I].Top;
      Obj.Opacity := Snap.Objects[I].Opacity;
      Obj.Visible := Snap.Objects[I].Visible;
      Obj.Locked := Snap.Objects[I].Locked;
      Obj.BlendMode := Snap.Objects[I].BlendMode;
      (* ---- layers ---- *)
      Obj.Depth := Snap.Objects[I].Depth;
      Obj.Clipped := Snap.Objects[I].Clipped;
      Obj.PsdKind := Snap.Objects[I].PsdKind;
      Obj.PsdKeep := Snap.Objects[I].PsdKeep;
      Obj.TextGammaBlend := Snap.Objects[I].TextGammaBlend;
      FreeAndNil(Obj.LayerMask);
      if Snap.Objects[I].LMask <> nil then
      begin
        Obj.LayerMask := TLayerMask(Snap.Objects[I].LMask.Clone);
        Obj.LayerMask.Raster.Free;
        Obj.LayerMask.Raster := Snap.Objects[I].LMBuffer.Raster; (* borrowed *)
      end;
      (* ---- end layers ---- *)
    end;
    Tmp.Mask.Assign(Snap.MaskBuffer.Mask);
    Tmp.ActiveIndex := Snap.ActiveIndex;
    Tmp.FileName := Snap.FileName;
    Tmp.Modified := Snap.Modified;
    Tmp.DPI := Snap.DPI;
    Tmp.IccProfile := Snap.IccProfile; (* colour management *)
    Tmp.BitDepth := Snap.BitDepth;
    Tmp.TextGamma := Snap.TextGamma; (* layers *)
    Tmp.LabBlend := Snap.LabBlend;
    Tmp.CmykBlend := Snap.CmykBlend; (* labmix *)
    Tmp.CmykBlendIcc := Snap.CmykBlendIcc; (* labmix *)
    Tmp.LinearBlend := Snap.LinearBlend; (* compose32 *)
    Tmp.LinearScale := Snap.LinearScale; (* compose2 *)
    Tmp.HiWarned := FDoc.HiWarned;
    Tmp.HiPrecisionLost := FDoc.HiPrecisionLost;
    FDoc.AssignFrom(Tmp);
  finally
    for I := 0 to High(Borrowed) do
      if Borrowed[I] <> nil then
      begin
        Borrowed[I].Raster := nil;
        Borrowed[I].Hi := nil;
        if Borrowed[I].LayerMask <> nil then Borrowed[I].LayerMask.Raster := nil; (* layers *)
      end;
    Tmp.Free;
  end;
  for I := 0 to High(GUndoExt) do
    if I <= High(Snap.Extras) then GUndoExt[I].Restore(FDoc, Snap.Extras[I])
    else GUndoExt[I].Restore(FDoc, nil);
  FDoc.Changed;
end;

procedure TUndoStack.DeleteItem(Index: Integer);
var
  Snap: TUndoSnapshot;
begin
  Snap := GetItem(Index);
  FItems.Delete(Index);
  ReleaseSnapshot(Snap);
end;

procedure TUndoStack.EnforceCap;
begin
  (* drop the oldest snapshots; always keep the newest undo step *)
  while (FMemory > FMaxBytes) and (FItems.Count > 1) and (FIndex > 1) do
  begin
    DeleteItem(0);
    Dec(FIndex);
  end;
end;

procedure TUndoStack.SetDocument(ADoc: TImgDocument);
begin
  Clear;
  FDoc := ADoc;
end;

procedure TUndoStack.Push(const Description: string);
begin
  if FDoc = nil then Exit;
  while FItems.Count > FIndex do DeleteItem(FItems.Count - 1);
  ReleaseSnapshot(FTop);
  FTop := nil;
  FItems.Add(Capture(Description));
  FIndex := FItems.Count;
  EnforceCap;
  DoChange;
end;

procedure TUndoStack.Undo;
begin
  if not CanUndo then Exit;
  if (FIndex = FItems.Count) and (FTop = nil) then FTop := Capture('');
  Dec(FIndex);
  Restore(GetItem(FIndex));
  DoChange;
end;

procedure TUndoStack.Redo;
begin
  if not CanRedo then Exit;
  Inc(FIndex);
  if FIndex = FItems.Count then Restore(FTop)
  else Restore(GetItem(FIndex));
  DoChange;
end;

procedure TUndoStack.RevertTo(Index: Integer);
begin
  if FDoc = nil then Exit;
  if Index < 0 then Index := 0;
  if Index > FItems.Count then Index := FItems.Count;
  if Index = FIndex then Exit;
  if (FIndex = FItems.Count) and (FTop = nil) then FTop := Capture('');
  FIndex := Index;
  if FIndex = FItems.Count then Restore(FTop)
  else Restore(GetItem(FIndex));
  DoChange;
end;

procedure TUndoStack.DiscardLast;
begin
  if FItems.Count = 0 then Exit;
  if FIndex <> FItems.Count then Exit; (* only valid right after Push *)
  DeleteItem(FItems.Count - 1);
  FIndex := FItems.Count;
  ReleaseSnapshot(FTop);
  FTop := nil;
  DoChange;
end;

function TUndoStack.CanUndo: Boolean;
begin
  Result := (FDoc <> nil) and (FIndex > 0);
end;

function TUndoStack.CanRedo: Boolean;
begin
  Result := (FDoc <> nil) and (FIndex < FItems.Count) and
    ((FIndex + 1 < FItems.Count) or (FTop <> nil));
end;

function TUndoStack.UndoDescription: string;
begin
  if FIndex > 0 then Result := GetItem(FIndex - 1).Description else Result := '';
end;

function TUndoStack.RedoDescription: string;
begin
  if CanRedo then Result := GetItem(FIndex).Description else Result := '';
end;

procedure TUndoStack.Clear;
begin
  while FItems.Count > 0 do DeleteItem(FItems.Count - 1);
  ReleaseSnapshot(FTop);
  FTop := nil;
  FIndex := 0;
  FMemory := 0;
  DoChange;
end;

function TUndoStack.Count: Integer;
begin
  Result := FItems.Count;
end;

function TUndoStack.CurrentIndex: Integer;
begin
  Result := FIndex;
end;

function TUndoStack.Description(Index: Integer): string;
begin
  if (Index >= 0) and (Index < FItems.Count) then Result := GetItem(Index).Description
  else Result := '';
end;

function TUndoStack.MemoryUsed: Int64;
begin
  Result := FMemory;
end;

end.
