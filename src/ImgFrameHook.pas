unit ImgFrameHook;

(*
  FMXPaint - the compositors' hooks for Photoshop frames (frame12).

  A frame (ImgFrame) is a group with a vector mask (the frame's shape) and
  maybe a stroke along it. The group's layers are cut to the shape by the
  vector mask as for any group; the stroke is drawn over the group's
  result, past the mask (an outside stroke lies outside the shape). The
  compositors call these hooks; ImgFrame sets them in its initialization,
  so the compositors need not use it (nil: no frame drawing linked in).

    FramePrepareHook(Doc)
        builds every frame's stroke before rendering starts (called from
        ImgVecMask.VecMasksPrepare, which every compositor calls first);
    FrameStroke8Hook(O, Buf, BL, BT) / FrameStroke16Hook(O, Buf16, BL, BT)
        draws frame O's stroke over Buf (Buf pixel (x, y) is document
        (x + BL, y + BT)) after the group O was drawn into it;
    FrameBoundsHook(O, R)
        R grown by the area frame O's stroke covers (the 16-bit compositor
        draws a group only inside its layers' bounds).

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, ImgCore;

type
  TFramePrepare = procedure(Doc: TImgDocument);
  TFrameStroke8 = procedure(O: TImgObject; Buf: TRaster; BL, BT: Integer);
  TFrameStroke16 = procedure(O: TImgObject; Buf: TObject; BL, BT: Integer);
  TFrameBounds = function(O: TImgObject; const R: TIntRect): TIntRect;

var
  FramePrepareHook: TFramePrepare = nil;
  FrameStroke8Hook: TFrameStroke8 = nil;
  FrameStroke16Hook: TFrameStroke16 = nil;
  FrameBoundsHook: TFrameBounds = nil;

(* the hooks, safe to call for any object (nothing happens unless O is a
   frame with a stroke and ImgFrame is linked in) *)
procedure FrameStroke8(O: TImgObject; Buf: TRaster; BL, BT: Integer);
procedure FrameStroke16(O: TImgObject; Buf: TObject; BL, BT: Integer);
function FrameBounds(O: TImgObject; const R: TIntRect): TIntRect;

implementation

procedure FrameStroke8(O: TImgObject; Buf: TRaster; BL, BT: Integer);
begin
  if (O.Frame <> nil) and Assigned(FrameStroke8Hook) then FrameStroke8Hook(O, Buf, BL, BT);
end;

procedure FrameStroke16(O: TImgObject; Buf: TObject; BL, BT: Integer);
begin
  if (O.Frame <> nil) and Assigned(FrameStroke16Hook) then FrameStroke16Hook(O, Buf, BL, BT);
end;

function FrameBounds(O: TImgObject; const R: TIntRect): TIntRect;
begin
  if (O.Frame <> nil) and Assigned(FrameBoundsHook) then Result := FrameBoundsHook(O, R)
  else Result := R;
end;

end.
