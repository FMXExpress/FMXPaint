unit ImgFrameSmart;

(*
  FMXPaint - the picture placed into a frame is a smart object (smart13
  workstream), as in Photoshop: Adobe's Frame tool help ("Place images
  into frames") says the image placed in a frame becomes a Smart Object,
  and a frame group ('frgb') in a Photoshop file holds a placed layer
  ('PlLd' / 'SoLd').

  FrameSmartContent turns what object.frame-place puts into a frame into a
  TSmartObject (ImgSmartObj) whose corners are the fitted rectangle:
    - a file: its bytes are embedded as the smart object's source when
      Photoshop can place that type (PNG, JPEG, PSD / PSB, TIFF, GIF,
      BMP) and FMXPaint decodes it; any other file is embedded as a PNG
      of its merged picture;
    - a layer: a smart object stays one (its filters, warp and source
      are kept; only its corners change); a pixel layer becomes a smart
      object of its own pixels (PNG), as Convert to Smart Object does.
  The picture is then drawn from the source onto the rectangle (a
  reduction filtered by ImgSmartPlace), so scaling the frame's content
  later loses nothing. Saved to PSD as any smart object ('SoLd' + the
  embedded file in 'lnk2'), so Photoshop reads a placed layer in the
  frame group; .fxp keeps it with the smart object chunk.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgWarp, ImgSmartObj;

(* Photoshop's file type for a file's bytes ('' when not a placeable type) *)
function FrameSmartFileType(const Data: TBytes): string;

(* a smart object of the file FileName (Name: the layer's name); nil when
   it cannot be read *)
function FrameSmartFromFile(const FileName, Name: string): TSmartObject;

(* O (detached; freed when replaced) as a smart object: O itself when it is
   one already *)
function FrameSmartFromLayer(O: TImgObject): TSmartObject;

(* the rectangle a W x H picture takes in R: 'fill' covers R, 'fit' fits
   inside it, 'none' keeps the size; centred on R (whole pixels) *)
procedure FrameSmartFitRect(W, H: Integer; const R: TIntRect; const Fit: string;
  out X0, Y0, X1, Y1: Integer);

(* S drawn onto the rectangle (document pixels); True when it rendered *)
function FrameSmartPlace(S: TSmartObject; X0, Y0, X1, Y1: Integer): Boolean;

implementation

uses
  ImgFile;

function FrameSmartFileType(const Data: TBytes): string;
begin
  Result := '';
  if Length(Data) < 8 then Exit;
  if (Data[0] = $89) and (Data[1] = Ord('P')) and (Data[2] = Ord('N')) and (Data[3] = Ord('G')) then
    Result := 'png '
  else if (Data[0] = $FF) and (Data[1] = $D8) then Result := 'JPEG'
  else if (Data[0] = Ord('8')) and (Data[1] = Ord('B')) and (Data[2] = Ord('P')) and (Data[3] = Ord('S')) then
  begin
    if (Data[4] = 0) and (Data[5] = 2) then Result := '8BPB' else Result := '8BPS';
  end
  else if ((Data[0] = Ord('I')) and (Data[1] = Ord('I')) and (Data[2] = 42)) or
    ((Data[0] = Ord('M')) and (Data[1] = Ord('M')) and (Data[3] = 42)) then Result := 'TIFF'
  else if (Data[0] = Ord('G')) and (Data[1] = Ord('I')) and (Data[2] = Ord('F')) then Result := 'GIFf'
  else if (Data[0] = Ord('B')) and (Data[1] = Ord('M')) then Result := 'BMPf';
end;

function ReadAll(const FileName: string): TBytes;
var
  F: TFileStream;
begin
  Result := nil;
  F := TFileStream.Create(FileName, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(Result, F.Size);
    if F.Size > 0 then F.ReadBuffer(Result[0], F.Size);
  finally
    F.Free;
  end;
end;

function FrameSmartFromFile(const FileName, Name: string): TSmartObject;
var
  Data: TBytes;
  Typ: string;
  Pic: TRaster;
  Src: TSmartSource;
  D: TImgDocument;
begin
  Result := nil;
  Data := ReadAll(FileName);
  Typ := FrameSmartFileType(Data);
  Pic := nil;
  if Typ <> '' then Pic := SmartDecodeSource(Data, Typ);
  if Pic = nil then
  begin
    (* a type Photoshop does not place (or FMXPaint cannot decode as a
       source): its merged picture, as PNG *)
    D := LoadImageFile(FileName);
    try
      Pic := TRaster.Create(D.Width, D.Height);
      D.Composite(Pic, False);
    finally
      D.Free;
    end;
    Data := SmartEncodePng(Pic);
    Typ := 'png ';
  end;
  if (Pic.Width = 0) or (Pic.Height = 0) then
  begin
    Pic.Free;
    Exit;
  end;
  Src := TSmartSource.Create;
  Src.Data := Data;
  Src.FileType := Typ;
  Src.FileName := ExtractFileName(FileName);
  if Typ = 'png ' then Src.FileName := ChangeFileExt(Src.FileName, '.png');
  Src.Picture := Pic;
  Result := TSmartObject.CreateSmart(Name, Src);
  Result.PsdKind := 2;
end;

function FrameSmartFromLayer(O: TImgObject): TSmartObject;
var
  Src: TSmartSource;
begin
  if O is TSmartObject then
  begin
    Result := TSmartObject(O);
    Exit;
  end;
  Result := nil;
  if (O.Raster.Width = 0) or (O.Raster.Height = 0) then Exit;
  Src := TSmartSource.Create;
  Src.Picture := O.Raster.Clone;
  Src.Data := SmartEncodePng(O.Raster);
  Src.FileType := 'png ';
  Src.FileName := O.Name + '.png';
  Result := TSmartObject.CreateFrom(O, Src);
  Result.PsdKeep := nil;
  Result.Live := True;
  O.Free;
end;

procedure FrameSmartFitRect(W, H: Integer; const R: TIntRect; const Fit: string;
  out X0, Y0, X1, Y1: Integer);
var
  SX, SY, S: Double;
  NW, NH: Integer;
begin
  NW := W;
  NH := H;
  if (Fit <> 'none') and (W > 0) and (H > 0) then
  begin
    SX := (R.Right - R.Left) / W;
    SY := (R.Bottom - R.Top) / H;
    if Fit = 'fit' then S := Min(SX, SY) else S := Max(SX, SY);
    NW := Max(1, Round(W * S));
    NH := Max(1, Round(H * S));
  end;
  X0 := (R.Left + R.Right - NW) div 2;
  Y0 := (R.Top + R.Bottom - NH) div 2;
  X1 := X0 + NW;
  Y1 := Y0 + NH;
end;

function FrameSmartPlace(S: TSmartObject; X0, Y0, X1, Y1: Integer): Boolean;
var
  Q: TWarpQuad;
  I: Integer;
  B: TIntRect;
  OX, OY, KX, KY: Double;
begin
  (* the warp and the corners: a scale and move of the present quad onto
     the rectangle (an upright quad becomes the rectangle itself) *)
  Q := S.Corners;
  B.Left := Floor(Min(Min(Q[0].X, Q[1].X), Min(Q[2].X, Q[3].X)));
  B.Top := Floor(Min(Min(Q[0].Y, Q[1].Y), Min(Q[2].Y, Q[3].Y)));
  B.Right := Ceil(Max(Max(Q[0].X, Q[1].X), Max(Q[2].X, Q[3].X)));
  B.Bottom := Ceil(Max(Max(Q[0].Y, Q[1].Y), Max(Q[2].Y, Q[3].Y)));
  if (B.Right > B.Left) and (B.Bottom > B.Top) then
  begin
    OX := B.Left; OY := B.Top;
    KX := (X1 - X0) / (B.Right - B.Left);
    KY := (Y1 - Y0) / (B.Bottom - B.Top);
    for I := 0 to 3 do
    begin
      Q[I].X := X0 + (Q[I].X - OX) * KX;
      Q[I].Y := Y0 + (Q[I].Y - OY) * KY;
    end;
  end
  else
    Q := RectQuad(X0, Y0, X1, Y1);
  S.Corners := Q;
  S.Left := X0;
  S.Top := Y0;
  S.RenderLeft := X0;
  S.RenderTop := Y0;
  (* the kept PSD blocks go stale with the new pixels (ImgPsdLayers) *)
  Result := S.Render;
  if Result then S.Live := True;
end;

end.
