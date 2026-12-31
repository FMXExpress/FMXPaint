unit ImgAdjVecMask;

(*
  FMXPaint - the vector mask of a PSD adjustment layer (lab15).

  Photoshop stores, beside an adjustment's 'vmsk' path, a raster it
  rendered from that path (mask flag bit 3). That rendering has neither
  the vector mask's Density nor its Feather (mask parameters bits 2 and
  3), and when the layer also has a user mask (the "real" mask, channel
  -3) the rendering is the product of the two. FMXPaint used the
  rendering alone, or the user mask alone when there were both, so a
  soft or partly dense vector mask, or the path of a layer with both
  masks, was lost. Here the path is drawn (ImgPsdVector) with its Density
  and Feather and multiplied by the user mask with its own Density and
  Feather (ImgVecMask.VecMaskBuild, the same model as the vector masks of
  pixel layers), and the result becomes the adjustment's mask (its
  Raster). The path block then leaves the layer's kept blocks: the mask
  is now a raster one, saved as such.

  Checked against Photoshop 28's merged image of Patchy (MIT)
  test-fixtures/psd/adjustment-records/{rgb,rgb16,gray,cmyk,lab}.psd
  ("levels vector soft": density 60 %, feather 2 px; "levels both masks"
  / "levels both plain": a vector and a user mask).

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgAdjust;

(* builds A's mask from the layer's path (in Keep) times User (may be nil,
   not freed). VDens / VFeat: the vector mask's density (0..255) and
   feather. False (A unchanged) when Keep has no path. On success the
   path block is removed from Keep. *)
function PsdAdjVecMaskBuild(A: TAdjustmentObject; var Keep: TBytes; User: TLayerMask;
  VDens: Integer; VFeat: Double; DocW, DocH: Integer): Boolean;

implementation

uses
  ImgPsdLayers, ImgPsdVector, ImgVecMask;

function PsdAdjVecMaskBuild(A: TAdjustmentObject; var Keep: TBytes; User: TLayerMask;
  VDens: Integer; VFeat: Double; DocW, DocH: Integer): Boolean;
var
  Tmp: TImgObject;
  V: TVecShape;
  M: TLayerMask;
  MR: TIntRect;
  X, Y, I, Ofs, Len: Integer;
  G: Byte;
  Sig, Key: string;
  K: TBytes;
begin
  Result := False;
  if (A = nil) or (DocW <= 0) or (DocH <= 0) then Exit;
  Tmp := TImgObject.Create('', 1, 1);
  try
    Tmp.Left := 0;
    Tmp.Top := 0;
    if not PsdVecAttach(Tmp, Keep, DocW, DocH) then Exit;
    V := ObjVecShapeRaw(Tmp);
    if V = nil then Exit;
    V.IsMask := True;
    V.AnchorX := 0;
    V.AnchorY := 0;
    V.VDensity := EnsureRange(VDens, 0, 255);
    if IsNan(VFeat) or (VFeat < 0) then VFeat := 0;
    V.VFeather := Min(VFeat, 1000);
    V.UDensity := 255;
    V.UFeather := 0;
    if (User <> nil) and not User.Enabled then User := nil;
    M := VecMaskBuild(Tmp, V, User, IntRect(0, 0, DocW, DocH));
  finally
    Tmp.Free;
  end;
  try
    (* the adjustment's raster is its mask, white outside it *)
    MR := M.DocRect;
    if M.DefaultColor <> 255 then MR := UnionIntRect(MR, IntRect(0, 0, DocW, DocH));
    if RectIsEmpty(MR) then MR := IntRect(0, 0, DocW, DocH);
    A.Raster.SetSize(Max(1, RectWidth(MR)), Max(1, RectHeight(MR)));
    for Y := 0 to A.Raster.Height - 1 do
      for X := 0 to A.Raster.Width - 1 do
      begin
        G := M.ValueAt(X + MR.Left, Y + MR.Top);
        A.Raster[X, Y] := MakePixel(G, G, G, 255);
      end;
    A.Left := MR.Left;
    A.Top := MR.Top;
    A.MaskDensity := 255;
    A.MaskFeather := 0;
  finally
    M.Free;
  end;
  (* the path is in the raster now *)
  K := nil;
  I := 0;
  while PsdKeepBlock(Keep, I, Sig, Key, Ofs, Len) do
  begin
    Inc(I);
    if (Key = 'vmsk') or (Key = 'vsms') then Continue;
    PsdKeepAdd(K, Sig, Key, Keep, Ofs, Len);
  end;
  Keep := K;
  Result := True;
end;

end.
