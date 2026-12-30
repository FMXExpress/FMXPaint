unit FPShapePaint;

(*
  FMXPaint - painting on a shape or fill layer (shapemask workstream).

  A shape or fill layer is drawn from its path and fill (ImgVecFill), so
  the painting tools refuse it (ImgShapeMask.ShapePaintRefused, from
  FPTools.CheckPaintable) and this prompt offers:
    Rasterize Shape            object.shape-rasterize: an ordinary layer
                               with the same pixels;
    Paint on New Layer Above   object.new: an empty object above it;
    Cancel.
  Both run as macro commands through the host, so they are one undo step
  and are recorded, as the smart object prompt (FPSmartObj) does. Painting
  the layer's mask stays allowed. Object > Shape > Rasterize Shape runs
  the same command.
*)

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.StdCtrls,
  ImgCore, ImgMacro, ImgShapeMask, ImgShapeMaskCmd, FPPlugins, FPDialogs, FPTools;

implementation

const
  mrRasterize = 101;
  mrNewLayer = 102;

type
  TShapePaintDlg = class(TFPDialog)
  public
    constructor CreatePrompt(const Msg: string);
  end;

constructor TShapePaintDlg.CreatePrompt(const Msg: string);
var
  L: TLabel;
  B: TButton;
begin
  inherited CreateDlg('Shape Layer', 470, 170);
  L := AddLabel(Msg, 16, 12, 438);
  L.WordWrap := True;
  L.Height := 72;
  B := AddButton('Rasterize Shape', 16, 120, 150, mrRasterize);
  B.Default := True;
  AddButton('Paint on New Layer Above', 176, 120, 190, mrNewLayer);
  B := AddButton('Cancel', 376, 120, 78, mrCancel);
  B.Cancel := True;
end;

procedure RunPlain(Host: TFPHost; const Id, UndoName: string);
begin
  try
    Host.RunCommand(Id, nil, UndoName);
  except
    on E: Exception do Host.SetStatus(E.Message);
  end;
end;

var
  PromptOpen: Boolean = False;

procedure ShowShapePrompt(const Msg: string);
var
  D: TShapePaintDlg;
  R: TModalResult;
  Host: TFPHost;
begin
  Host := FirstHost;
  if (Host = nil) or (Host.Doc = nil) or PromptOpen then Exit;
  PromptOpen := True;
  try
    D := TShapePaintDlg.CreatePrompt(Msg);
    try
      R := D.ShowModal;
    finally
      D.Free;
    end;
    if Host.Doc = nil then Exit;
    if R = mrRasterize then RunPlain(Host, ShapeRasterizeId, 'Rasterize Shape')
    else if R = mrNewLayer then RunPlain(Host, 'object.new', 'New Object');
    Host.DocChanged;
  finally
    PromptOpen := False;
  end;
end;

procedure PaintRefused(const Msg: string);
var
  M: string;
begin
  M := Msg;
  (* after the mouse event that asked *)
  TThread.ForceQueue(nil,
    procedure
    begin
      ShowShapePrompt(M);
    end);
end;

procedure CmdRasterize(Host: TFPHost);
begin
  if Host.Doc = nil then Exit;
  RunPlain(Host, ShapeRasterizeId, 'Rasterize Shape');
end;

initialization
  ShapePaintRefusedHook := PaintRefused;
  RegisterCommand('Object', 'Shape', 'Rasterize Shape', 0, fnDoc, CmdRasterize);

end.
