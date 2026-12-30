unit ImgTextGeom;

(*
  FMXPaint - live text under geometry changes: scaling, rotating, skewing
  or flipping a text object, and Image Size / Canvas Size / crop / Rotate
  / Flip of the whole image, change the text's transform (Photoshop's
  TySh xx xy yx yy tx ty) and draw the text again, so it stays text
  instead of being resampled into pixels.

    - Image Size scales the transform (the font size stays; Photoshop
      also keeps the size in the EngineData and scales the transform);
    - Canvas Size and crop move it (only the translation changes, the
      pixels are not drawn again);
    - Rotate / Flip Image rotate or mirror the transform;
    - the object transform (handles, Object > Transform, object.transform,
      object.rotate, object.flip) multiplies the transform while the
      change is affine (scale, rotation, flips; text.transform also
      skews). Perspective and mesh warps still make pixels.
  Objects whose pixels were painted on ("stale") are resampled as before.

  ImgCore.DocGeometryHook and ImgTransform.ObjTransformHook are set here.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgTransform, ImgTextLayer;

(* applies the document map G to a live text object and draws it again;
   False (nothing done) when Obj is not live text *)
function TextApplyDocMap(Obj: TImgObject; G11, G12, G13, G21, G22, G23: Double): Boolean;
(* the map of an object transform (ImgTransform's TObjTransform) *)
procedure ObjTransformMap(const T: TObjTransform; out G11, G12, G13, G21, G22, G23: Double);

implementation

type
  TLiveList = array of TImgObject;

var
  GLiveDoc: TImgDocument = nil;
  GLive: TLiveList;

function IsLive(Obj: TImgObject): Boolean;
begin
  Result := (Obj is TImgTextObject) and not TImgTextObject(Obj).IsStale;
end;

function Snap(V: Double): Double;
begin
  if Abs(V) < 1E-12 then Result := 0
  else if Abs(V - 1) < 1E-12 then Result := 1
  else if Abs(V + 1) < 1E-12 then Result := -1
  else Result := V;
end;

procedure ObjTransformMap(const T: TObjTransform; out G11, G12, G13, G21, G22, G23: Double);
var
  Ang, CS, SN: Double;
begin
  (* as ImgXfBody's MakeMat: x' = P + (A B; C D)(x - P) *)
  Ang := T.Angle * Pi / 180;
  CS := Snap(Cos(Ang));
  SN := Snap(Sin(Ang));
  G11 := CS * T.ScaleX;
  G12 := -SN * T.ScaleY;
  G21 := SN * T.ScaleX;
  G22 := CS * T.ScaleY;
  G13 := T.PivotX - G11 * T.PivotX - G12 * T.PivotY;
  G23 := T.PivotY - G21 * T.PivotX - G22 * T.PivotY;
end;

function IndexIn(Doc: TImgDocument; O: TImgObject): Integer;
var
  I: Integer;
begin
  for I := 0 to Doc.Count - 1 do
    if Doc[I] = O then
    begin
      Result := I;
      Exit;
    end;
  Result := -1;
end;

procedure RenderMapped(T: TImgTextObject);
begin
  (* Left / Top were changed by the operation: the model already holds
     the new place *)
  T.RenderLeft := T.Left;
  T.RenderTop := T.Top;
  T.Render;
end;

function TextApplyDocMap(Obj: TImgObject; G11, G12, G13, G21, G22, G23: Double): Boolean;
var
  T: TImgTextObject;
begin
  Result := False;
  if not IsLive(Obj) then Exit;
  if Abs(G11 * G22 - G12 * G21) < 1E-9 then Exit; (* collapsed *)
  T := TImgTextObject(Obj);
  T.SyncPosition;
  TxComposeTransform(T.Model, G11, G12, G13, G21, G22, G23);
  RenderMapped(T);
  Result := True;
end;

function TransformHook(Doc: TImgDocument; Obj: TImgObject; const T: TObjTransform): Boolean;
var
  G11, G12, G13, G21, G22, G23: Double;
begin
  Result := False;
  if not IsLive(Obj) then Exit;
  ObjTransformMap(T, G11, G12, G13, G21, G22, G23);
  Result := TextApplyDocMap(Obj, G11, G12, G13, G21, G22, G23);
  if Result and (Doc <> nil) and Doc.IsHiBit then Doc.SyncHi;
end;

procedure GeometryHook(Doc: TImgDocument; Phase, Op, A, B, C, D: Integer);
var
  I, K: Integer;
  O: TImgObject;
  T: TImgTextObject;
  W, H: Double;
begin
  if Phase = 0 then
  begin
    (* which text objects are live before the operation changes them *)
    GLiveDoc := Doc;
    SetLength(GLive, 0);
    for I := 0 to Doc.Count - 1 do
    begin
      O := Doc[I];
      if not IsLive(O) then Continue;
      TImgTextObject(O).SyncPosition;
      SetLength(GLive, Length(GLive) + 1);
      GLive[High(GLive)] := O;
    end;
    Exit;
  end;
  if GLiveDoc <> Doc then Exit;
  GLiveDoc := nil;
  W := Doc.Width;
  H := Doc.Height;
  for K := 0 to High(GLive) do
  begin
    O := GLive[K];
    if IndexIn(Doc, O) < 0 then Continue;
    T := TImgTextObject(O);
    case Op of
      0: (* Image Size *)
        begin
          TxComposeTransform(T.Model, A / W, 0, 0, 0, B / H, 0);
          RenderMapped(T);
        end;
      1, 2:
        (* Canvas Size / crop: a move. The bottom object is cut to the new
           canvas, so it is drawn again there. *)
        if IndexIn(Doc, O) = 0 then
        begin
          if Op = 1 then TxComposeTransform(T.Model, 1, 0, C, 0, 1, D)
          else TxComposeTransform(T.Model, 1, 0, -A, 0, 1, -B);
          RenderMapped(T);
        end;
      3: begin TxComposeTransform(T.Model, 0, -1, H, 1, 0, 0); RenderMapped(T); end;
      4: begin TxComposeTransform(T.Model, 0, 1, 0, -1, 0, W); RenderMapped(T); end;
      5: begin TxComposeTransform(T.Model, -1, 0, W, 0, -1, H); RenderMapped(T); end;
      6: begin TxComposeTransform(T.Model, -1, 0, W, 0, 1, 0); RenderMapped(T); end;
      7: begin TxComposeTransform(T.Model, 1, 0, 0, 0, -1, H); RenderMapped(T); end;
    end;
  end;
  SetLength(GLive, 0);
end;

initialization
  DocGeometryHook := GeometryHook;
  ObjTransformHook := TransformHook;
end.
