unit FPPlugins;

(*
  FMXPaint - feature-module registry.

  Feature units (curves, image maps, print, batch, ...) never edit FPMain.
  Instead they register commands and panels from their initialization
  section, and talk to the application only through TFPHost.

  FPMain implements TFPHost and, at startup, turns every registered command
  into a menu item (enabled state from Needs) and every registered panel
  into a tab of the right-hand panel. FPHarness implements the same host
  in a small stand-alone window, so a feature can be built and tested on
  its own.
*)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

interface

uses
  System.SysUtils, System.Classes, System.UITypes,
  FMX.Types, FMX.Controls, FMX.Forms,
  ImgCore, ImgUndo, ImgMacro;

type
  TFPHost = class
  public
    (* the active document, or nil when no image is open *)
    function Doc: TImgDocument; virtual; abstract;
    (* undo stack of the active document (nil when Doc = nil). Call
       Undo.Push('Description') BEFORE changing the document. *)
    function Undo: TUndoStack; virtual; abstract;
    function MainForm: TCommonCustomForm; virtual; abstract;
    function PrimaryColor: TPixel; virtual; abstract;
    function SecondaryColor: TPixel; virtual; abstract;
    procedure SetPrimaryColor(const C: TPixel); virtual; abstract;
    (* call after changing Doc: repaints view, thumbnails, history, menus *)
    procedure DocChanged; virtual; abstract;
    (* opens Doc in a new image tab; the host takes ownership *)
    procedure OpenDocument(ADoc: TImgDocument; const Title: string); virtual; abstract;
    (* opens a file through the normal File > Open path *)
    procedure OpenFile(const FileName: string); virtual; abstract;
    procedure SetStatus(const Text: string); virtual; abstract;
    (* folder for settings of feature modules (created on demand) *)
    function SettingsDir: string; virtual; abstract;
    (* ---- adjustment layers: repaints the image after a change the
       document's caches already know about (an adjustment's parameters),
       without dropping those caches. Defaults to DocChanged. ---- *)
    procedure RefreshView; virtual;
    (* ---- macro-recordable commands (ImgMacro) ----
       Runs the registered command Id on Doc with parameters P (not freed;
       nil = defaults) as one undo step named UndoName, records it while a
       macro is being recorded and refreshes the view. Bad parameters or a
       failing command raise (Exception), after the document is restored.
       FPMain overrides this with its central command runner. *)
    function RunCommand(const Id: string; P: TMacroParams; const UndoName: string): Boolean; virtual;
    (* ---- agent: shows (and builds) the registered panel Caption;
       the default does nothing ---- *)
    procedure ShowPanel(const Caption: string); virtual;
    (* ---- smartplus ---- *)
    procedure AfterConstruction; override; (* the first host becomes FirstHost *)
    procedure BeforeDestruction; override;
    (* ---- end smartplus ---- *)
  end;

  (* what must be true for a command to be enabled *)
  TFPNeed = (fnNone, fnDoc, fnSelection, fnTwoObjects);

  TFPCommandProc = procedure(Host: TFPHost);

  TFPCommand = record
    Menu: string;      (* top menu: 'File','Edit','Image','Mask','Object','Effects','View','Web','Tools','Help' *)
    SubMenu: string;   (* optional submenu caption inside Menu, '' = directly in Menu *)
    Caption: string;
    ShortCut: TShortCut;
    Needs: TFPNeed;
    Proc: TFPCommandProc;
  end;

  (* builds the panel's content inside Parent (a tab sheet); called once *)
  TFPPanelFactory = function(Host: TFPHost; Parent: TFmxObject): TControl;
  (* optional notification when the active document or its pixels change *)
  TFPPanelNotify = procedure(Host: TFPHost; Panel: TControl);

  TFPPanel = record
    Caption: string;
    Factory: TFPPanelFactory;
    OnDocChanged: TFPPanelNotify;  (* may be nil *)
  end;

procedure RegisterCommand(const Menu, SubMenu, Caption: string; ShortCut: TShortCut;
  Needs: TFPNeed; Proc: TFPCommandProc);
procedure RegisterPanel(const Caption: string; Factory: TFPPanelFactory;
  OnDocChanged: TFPPanelNotify = nil);

function CommandCount: Integer;
function GetCommand(Index: Integer): TFPCommand;
function PanelCount: Integer;
function GetPanel(Index: Integer): TFPPanel;

(* True when the host state satisfies Need *)
function NeedSatisfied(Host: TFPHost; Need: TFPNeed): Boolean;

var
  (* agent: while True, a command that fails in the host's command runner
     raises (after the document is restored) instead of showing a message,
     so the agent can tell the model *)
  HostCommandErrorsRaise: Boolean = False;
  (* ---- smartplus: the first host made (the main window's), for code that
     runs outside a command, such as a tool's prompt; nil when none ---- *)
  FirstHost: TFPHost = nil;
  (* ---- end smartplus ---- *)

implementation

(* ---- smartplus ---- *)
procedure TFPHost.AfterConstruction;
begin
  inherited AfterConstruction;
  if FirstHost = nil then FirstHost := Self;
end;

procedure TFPHost.BeforeDestruction;
begin
  if FirstHost = Self then FirstHost := nil;
  inherited BeforeDestruction;
end;
(* ---- end smartplus ---- *)

procedure TFPHost.RefreshView;
begin
  DocChanged;
end;

function TFPHost.RunCommand(const Id: string; P: TMacroParams; const UndoName: string): Boolean;
var
  Cmd: TMacroCommand;
  R: TMacroParams;
begin
  Result := False;
  if (Doc = nil) or (Undo = nil) then Exit;
  Cmd := FindMacroCommand(Id);
  if Cmd = nil then raise EMacroError.CreateFmt('Unknown command "%s"', [Id]);
  R := ResolveMacroParams(Cmd, P);
  try
    Undo.Push(UndoName);
    try
      ExecuteMacroCommand(Doc, Id, R);
    except
      Undo.Undo;
      raise;
    end;
    MacroRecorder.Add(Id, R);
    DocChanged;
    Result := True;
  finally
    R.Free;
  end;
end;

procedure TFPHost.ShowPanel(const Caption: string);
begin
end;

var
  GCommands: array of TFPCommand;
  GPanels: array of TFPPanel;

procedure RegisterCommand(const Menu, SubMenu, Caption: string; ShortCut: TShortCut;
  Needs: TFPNeed; Proc: TFPCommandProc);
var
  N: Integer;
begin
  N := Length(GCommands);
  SetLength(GCommands, N + 1);
  GCommands[N].Menu := Menu;
  GCommands[N].SubMenu := SubMenu;
  GCommands[N].Caption := Caption;
  GCommands[N].ShortCut := ShortCut;
  GCommands[N].Needs := Needs;
  GCommands[N].Proc := Proc;
end;

procedure RegisterPanel(const Caption: string; Factory: TFPPanelFactory;
  OnDocChanged: TFPPanelNotify);
var
  N: Integer;
begin
  N := Length(GPanels);
  SetLength(GPanels, N + 1);
  GPanels[N].Caption := Caption;
  GPanels[N].Factory := Factory;
  GPanels[N].OnDocChanged := OnDocChanged;
end;

function CommandCount: Integer;
begin
  Result := Length(GCommands);
end;

function GetCommand(Index: Integer): TFPCommand;
begin
  Result := GCommands[Index];
end;

function PanelCount: Integer;
begin
  Result := Length(GPanels);
end;

function GetPanel(Index: Integer): TFPPanel;
begin
  Result := GPanels[Index];
end;

function NeedSatisfied(Host: TFPHost; Need: TFPNeed): Boolean;
var
  D: TImgDocument;
begin
  if Need = fnNone then Exit(True);
  D := Host.Doc;
  if D = nil then Exit(False);
  case Need of
    fnSelection: Result := D.HasSelection;
    fnTwoObjects: Result := D.Count > 1;
  else
    Result := True;
  end;
end;

end.
