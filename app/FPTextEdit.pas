unit FPTextEdit;

(*
  FMXPaint - editing live text objects (ImgTextLayer) in place.

  The Text tool: a click on empty canvas starts point text, a drag starts
  paragraph text in the dragged box, a click on a text object edits it.
  The Object Picker: a double-click on a text object edits it.

  While editing: a caret and selection on the canvas; typing, Backspace /
  Delete, arrows (Shift extends, Ctrl moves by word), Home / End (Ctrl:
  the whole text), Enter starts a paragraph (text4: Shift+Enter a new line in it), Ctrl+A / C / X / V, Ctrl+Z /
  Ctrl+Y undo inside the session, Ctrl+B / I / U toggle bold / italic /
  underline. Esc cancels the session, Ctrl+Enter, a click outside, another
  tool, another document or any menu command commits it.

  A commit is one undo step made of the registered macro commands
  (text.create / text.replace / text.set / text.model, see ImgTextCmds),
  recorded like any other command, so macros and the agent panel see the
  same steps as the history.

  The text options bar (AddTextOptions) shows the font, size, style,
  colour, alignment, tracking, kerning, ligatures, language (text17),
  leading, scale and anti-aliasing of the selection
  and changes them: for the selection while editing, for the whole active
  text object otherwise (one undo step), and for new text.

  FPTools and FPMain call the TextEdit* routines from marked blocks.
*)

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math, System.Character,
  FMX.Types, FMX.Controls, FMX.Graphics, FMX.StdCtrls, FMX.ListBox, FMX.Edit,
  FMX.SpinBox, FMX.EditBox, FMX.Objects, FMX.Layouts,
  ImgCore, ImgUndo, ImgMacro, ImgTextLayer, ImgTextCmds, FPCanvas, FPPlugins;

(* ---- set up by FPMain ---- *)
procedure TextEditAttach(AHost: TFPHost);
var
  (* switches the toolbox to the Text tool (FPMain.SelectTool) *)
  TextEditSelectTextTool: TProc = nil;

(* ---- FPTools hooks ---- *)
(* True when the mouse-down belongs to text editing (the tool controller
   then does nothing more with it) *)
function TextEditMouseDown(IsTextTool, IsPicker: Boolean; Doc: TImgDocument; View: TFPView;
  Undo: TUndoStack; const Primary: TPixel; Button: TMouseButton; Shift: TShiftState;
  const S: TPointF): Boolean;
function TextEditMouseMove(Shift: TShiftState; const S: TPointF): Boolean;
function TextEditMouseUp(Button: TMouseButton; Shift: TShiftState; const S: TPointF): Boolean;
function TextEditKeyDown(var Key: Word; KeyChar: Char; Shift: TShiftState): Boolean;
procedure TextEditDrawOverlay(ACanvas: TCanvas; View: TFPView);

(* ---- session ---- *)
function TextEditActive: Boolean;
procedure TextEditCommit;
procedure TextEditCancel;
(* an editing shortcut the editor took in KeyDown: the menu command with
   that shortcut, arriving just after, is to be dropped *)
function TextEditSwallowMenu(SC: TShortCut): Boolean;

(* ---- options bar ---- *)
function AddTextOptions(Bar: TControl; X: Single): Single;
(* text17: the bar shows the settings of the active text object again
   (FPMain calls it when the object list is refreshed: another object or
   document selected); nothing while text is being edited *)
procedure TextEditSyncBar;

(* the Objects palette line for a text object *)
function TextObjectInfo(Obj: TImgObject): string;

implementation

uses
  System.Math.Vectors, System.TypInfo, FMX.Platform, FMX.DialogService, System.Rtti,
  FPBridge, FPDialogs, FPTextRender,
  ImgTxGrapheme, (* rtl14 *)
  ImgTextShape; (* text17: the languages *)

type
  TTextOptionsBar = class;

  {$IFDEF LINUX}
  TTextSpinFix = class (* text17 *)
  public
    class procedure Painting(Sender: TObject; Canvas: TCanvas; const ARect: TRectF);
  end;
  {$ENDIF}

  TUndoSnap = record
    Data: string;
    Caret, Anchor: Integer;
  end;
  TUndoSnaps = array of TUndoSnap;

  TTextEditor = class
  private
    FHost: TFPHost;
    FDoc: TImgDocument;
    FView: TFPView;
    FUndo: TUndoStack;
    FObj: TImgTextObject;
    FOrig: TImgTextObject;      (* the object before the session (nil for new text) *)
    FIsNew: Boolean;
    FPrevActive: Integer;       (* new text: the active index before *)
    FFlow: TTxFlow;
    FCaret, FAnchor: Integer;
    FWantX: Single;
    FHasWantX: Boolean;
    FSelecting: Boolean;
    FCreating: Boolean;
    FCreateA, FCreateB: TPointF; (* document *)
    FCreateAS, FCreateBS: TPointF; (* screen *)
    FCreatePrimary: TPixel;
    FTimer: TTimer;
    FCaretOn: Boolean;
    FLocal, FRedo: TUndoSnaps;
    FPending: TTxStyle;         (* typing style set with an empty selection *)
    FPendingFields: TTxStyleFields;
    FSwallowSC: TShortCut;
    FSwallowTick: Cardinal;
    FWarned: TStringList;       (* missing fonts already reported *)
    procedure Blink(Sender: TObject);
    procedure Relayout;
    procedure Changed;
    procedure Snap;
    function Alive: Boolean;
    procedure DropSession;
    function SelStart: Integer;
    function SelLen: Integer;
    procedure Insert(const S: UnicodeString);
    procedure DeleteSel;
    procedure MoveCaret(NewPos: Integer; Extend: Boolean);
    function WordLeft(I: Integer): Integer;
    function WordRight(I: Integer): Integer;
    function HitIndex(const S: TPointF): Integer;
    function InsideObject(const S: TPointF): Boolean;
    procedure CopySel;
    procedure Paste;
    procedure LocalUndo;
    procedure LocalRedo;
    procedure ToggleStyle(F: TTxStyleField);
    procedure WarnMissingFonts;
    procedure RunSteps(Steps: TMacro; const UndoName: string);
    procedure ToScreen(X, Y: Single; out P: TPointF);
    procedure QuadPoly(L, T, R, B: Single; N: Integer; Closed: Boolean; out Poly: TPolygon);
  public
    Bar: TTextOptionsBar;
    NewStyle: TTxStyle;          (* for new text *)
    NewAlign: TTxJustify;
    NewAA: TTxAntiAlias;
    constructor Create;
    destructor Destroy; override;
    function Active: Boolean;
    procedure BeginEdit(ADoc: TImgDocument; AView: TFPView; AUndo: TUndoStack; Index: Integer;
      const ClickS: TPointF; HasClick: Boolean);
    procedure BeginNew(ADoc: TImgDocument; AView: TFPView; AUndo: TUndoStack; const P: TPointF;
      BoxW, BoxH: Double; const Primary: TPixel);
    procedure Commit;
    procedure Cancel;
    function MouseDown(Button: TMouseButton; Shift: TShiftState; const S: TPointF): Boolean;
    function MouseMove(Shift: TShiftState; const S: TPointF): Boolean;
    function MouseUp(Button: TMouseButton; Shift: TShiftState; const S: TPointF): Boolean;
    function KeyDown(var Key: Word; KeyChar: Char; Shift: TShiftState): Boolean;
    procedure DrawOverlay(ACanvas: TCanvas);
    (* the options bar's changes *)
    procedure ApplyStyle(const S: TTxStyle; F: TTxStyleFields);
    procedure ApplyPara(const P: TTxPara; F: TTxParaFields);
    procedure ApplyAA(A: TTxAntiAlias);
    (* the style / paragraph the bar shows *)
    procedure CurrentStyle(out S: TTxStyle; out P: TTxPara; out AA: TTxAntiAlias);
    procedure UpdateBar;
  end;

  TTextOptionsBar = class(TLayout)
  private
    FFilling: Boolean;
    FFont: TComboBox;
    FSize: TSpinBox;
    FBold, FItalic, FUnder: TSpeedButton;
    FColor: TRectangle;
    FColorBtn: TButton;
    FAlign: TComboBox;
    FTrack: TSpinBox;
    FKern: TComboBox;   (* textplus: Metrics / Optical / 0 *)
    FLiga: TSpeedButton; (* text15: the font's ligatures *)
    FDLig: TSpeedButton; (* text16: the font's discretionary ligatures *)
    FLang: TComboBox;    (* text17: the language; 'Default' first *)
    FLangExtra: Boolean; (* text17: the last item is a tag not listed *)
    FLead: TSpinBox;
    FHScale, FVScale: TSpinBox; (* text3: horizontal / vertical scale, % *)
    FAA: TComboBox;
    FColorValue: TPixel;
    procedure FontChange(Sender: TObject);
    procedure SizeChange(Sender: TObject);
    procedure StyleClick(Sender: TObject);
    procedure ColorClick(Sender: TObject);
    procedure AlignChange(Sender: TObject);
    procedure TrackChange(Sender: TObject);
    procedure KernChange(Sender: TObject);
    procedure LigaClick(Sender: TObject); (* text15 *)
    procedure DLigClick(Sender: TObject); (* text16 *)
    procedure LangChange(Sender: TObject); (* text17 *)
    procedure FillLang(const Lang: string); (* text17 *)
    procedure LeadChange(Sender: TObject);
    procedure ScaleChange(Sender: TObject);
    procedure AAChange(Sender: TObject);
    procedure CommitClick(Sender: TObject);
    procedure CancelClick(Sender: TObject);
    procedure Refocus;
  public
    destructor Destroy; override;
    procedure Fill(const S: TTxStyle; const P: TTxPara; AA: TTxAntiAlias);
  end;

const
  (* text17: short, for the compact bar (the hint says the rest) *)
  AlignItems: array[0..6] of string = ('Left', 'Right', 'Centre', 'Justify L',
    'Justify R', 'Justify C', 'Justify all');
  AAItems: array[TTxAntiAlias] of string = ('None', 'Sharp', 'Crisp', 'Strong', 'Smooth');

var
  GEditor: TTextEditor = nil;
  GHost: TFPHost = nil;

function Editor: TTextEditor;
begin
  if GEditor = nil then GEditor := TTextEditor.Create;
  Result := GEditor;
end;

procedure TextEditAttach(AHost: TFPHost);
begin
  GHost := AHost;
  InstallTextRasterizer;
  Editor.FHost := AHost;
end;

function TextObjectInfo(Obj: TImgObject): string;
begin
  if Obj is TImgTextObject then
  begin
    if TImgTextObject(Obj).IsStale then Result := 'text, painted over'
    else if TImgTextObject(Obj).Model.Warped then Result := 'text, warped'
    else Result := 'text';
  end
  else
    Result := 'text, as drawn';
end;

function IndexOfObj(D: TImgDocument; O: TImgObject): Integer;
var
  I: Integer;
begin
  Result := -1;
  if (D = nil) or (O = nil) then Exit;
  for I := 0 to D.Count - 1 do
    if D[I] = O then Exit(I);
end;

function IsWordChar(C: WideChar): Boolean;
begin
  Result := C.IsLetterOrDigit or (C = '_') or (C = '''');
end;

{ TTextEditor }

constructor TTextEditor.Create;
begin
  inherited Create;
  NewStyle := DefaultTxStyle;
  NewAlign := tjLeft;
  NewAA := taSmooth;
  FTimer := TTimer.Create(nil);
  FTimer.Interval := 530;
  FTimer.Enabled := False;
  FTimer.OnTimer := Blink;
  FWarned := TStringList.Create;
  FWarned.CaseSensitive := False;
end;

destructor TTextEditor.Destroy;
begin
  FTimer.Free;
  FFlow.Free;
  FOrig.Free;
  FWarned.Free;
  inherited;
end;

function TTextEditor.Active: Boolean;
begin
  Result := (FObj <> nil) and Alive;
end;

function TTextEditor.Alive: Boolean;
begin
  if FObj = nil then Exit(False);
  Result := IndexOfObj(FDoc, FObj) >= 0;
  if not Result then DropSession;
end;

(* the document changed under the session (undo from the history...):
   forget it without touching the document *)
procedure TTextEditor.DropSession;
begin
  FObj := nil;
  if IndexOfObj(FDoc, FOrig) >= 0 then FOrig := nil;
  FreeAndNil(FOrig);
  FreeAndNil(FFlow);
  FTimer.Enabled := False;
  FSelecting := False;
  FLocal := nil;
  FRedo := nil;
  if FView <> nil then FView.Repaint;
  UpdateBar;
end;

procedure TTextEditor.Blink(Sender: TObject);
begin
  FCaretOn := not FCaretOn;
  if FView <> nil then FView.Repaint;
end;

procedure TTextEditor.ToScreen(X, Y: Single; out P: TPointF);
var
  DX, DY: Double;
begin
  (* textplus: through the warp of warped text *)
  TxToDocWarped(FObj.Model, FFlow, X, Y, DX, DY);
  P := FView.DocToScreen(DX, DY);
end;

(* textplus: the outline of a rectangle in text coordinates on screen,
   each edge in N pieces (warped text bends them); Closed repeats the
   first point *)
procedure TTextEditor.QuadPoly(L, T, R, B: Single; N: Integer; Closed: Boolean; out Poly: TPolygon);
var
  I, K: Integer;
  F: Single;
begin
  if (FObj = nil) or not FObj.Model.Warped then N := 1;
  SetLength(Poly, 4 * N + Ord(Closed));
  K := 0;
  for I := 0 to N - 1 do
  begin
    F := I / N;
    ToScreen(L + (R - L) * F, T, Poly[K]);
    ToScreen(R, T + (B - T) * F, Poly[K + N]);
    ToScreen(R - (R - L) * F, B, Poly[K + 2 * N]);
    ToScreen(L, B - (B - T) * F, Poly[K + 3 * N]);
    Inc(K);
  end;
  if Closed then Poly[4 * N] := Poly[0];
end;

procedure TTextEditor.Relayout;
begin
  FreeAndNil(FFlow);
  if FObj <> nil then FFlow := LayoutText(FObj.Model, ActiveRasterizer);
end;

procedure TTextEditor.Snap;
var
  N: Integer;
begin
  N := Length(FLocal);
  SetLength(FLocal, N + 1);
  FLocal[N].Data := FObj.Model.ToText;
  FLocal[N].Caret := FCaret;
  FLocal[N].Anchor := FAnchor;
  FRedo := nil;
end;

(* the model changed: redraw the object and the caret *)
procedure TTextEditor.Changed;
begin
  FObj.Model.Normalize;
  FObj.Render;
  if FDoc.IsHiBit then FDoc.SyncHi;
  Relayout;
  FCaret := EnsureRange(FCaret, 0, FObj.Model.Len);
  FAnchor := EnsureRange(FAnchor, 0, FObj.Model.Len);
  FCaretOn := True;
  FTimer.Enabled := False;
  FTimer.Enabled := True;
  FDoc.Changed;
  if FView <> nil then FView.RefreshComposite;
  WarnMissingFonts;
  UpdateBar;
end;

procedure TTextEditor.WarnMissingFonts;
var
  L: TStringList;
  I: Integer;
  S, F: string;
begin
  if TextMissingFonts = '' then Exit;
  L := TStringList.Create;
  try
    L.Text := TextMissingFonts;
    S := '';
    for I := 0 to L.Count - 1 do
      if FWarned.IndexOf(L[I]) < 0 then
      begin
        FWarned.Add(L[I]);
        if S <> '' then S := S + ', ';
        S := S + L[I];
      end;
  finally
    L.Free;
  end;
  ClearMissingFonts;
  if S = '' then Exit;
  if ActiveRasterizer.HasFont(TextFallbackFamily) then F := TextFallbackFamily
  else F := 'The system''s default font';
  S := 'This text uses fonts that are not installed: ' + S + '.' + sLineBreak +
    F + ' is used in their place while you edit. The file keeps the original ' +
    'font names for the characters you do not change.';
  (* after the key or click that drew the text *)
  TThread.ForceQueue(nil,
    procedure
    begin
      TDialogService.ShowMessage(S);
    end);
end;

function TTextEditor.SelStart: Integer;
begin
  Result := Min(FCaret, FAnchor);
end;

function TTextEditor.SelLen: Integer;
begin
  Result := Abs(FCaret - FAnchor);
end;

procedure TTextEditor.BeginEdit(ADoc: TImgDocument; AView: TFPView; AUndo: TUndoStack;
  Index: Integer; const ClickS: TPointF; HasClick: Boolean);
var
  T: TImgTextObject;
  Ok: Boolean;
begin
  if Active then Commit;
  T := TextObjectAt(ADoc, Index);
  if T = nil then Exit;
  if T.Locked then
  begin
    if FHost <> nil then FHost.SetStatus('The text object is locked');
    Exit;
  end;
  if T.IsStale then
  begin
    Ok := False;
    TDialogService.MessageDialog('This text object has been painted on. Editing the text draws ' +
      'it again from the text and drops the painting. Edit it anyway?', TMsgDlgType.mtConfirmation,
      [TMsgDlgBtn.mbYes, TMsgDlgBtn.mbNo], TMsgDlgBtn.mbNo, 0,
      procedure(const R: TModalResult)
      begin
        Ok := R = mrYes;
      end);
    if not Ok then Exit;
  end;
  FDoc := ADoc;
  FView := AView;
  FUndo := AUndo;
  FIsNew := False;
  if FDoc.ActiveIndex <> Index then FDoc.ActiveIndex := Index;
  T.SyncPosition;
  FObj := T;
  FOrig := TImgTextObject(T.Clone);
  FLocal := nil;
  FRedo := nil;
  FPendingFields := [];
  Relayout;
  if HasClick then FCaret := HitIndex(ClickS) else FCaret := T.Model.Len;
  FAnchor := FCaret;
  FHasWantX := False;
  FCaretOn := True;
  FTimer.Enabled := True;
  if FHost <> nil then
  begin
    if T.FromPsd and not T.Rendered then
      FHost.SetStatus('Editing Photoshop text: it is drawn again here from the first change. ' +
        'Esc cancels, Ctrl+Enter or a click outside commits')
    else
      FHost.SetStatus('Editing text: Esc cancels, Ctrl+Enter or a click outside commits');
  end;
  FView.Repaint;
  UpdateBar;
end;

procedure TTextEditor.BeginNew(ADoc: TImgDocument; AView: TFPView; AUndo: TUndoStack;
  const P: TPointF; BoxW, BoxH: Double; const Primary: TPixel);
var
  M: TTxModel;
  S: TTxStyle;
begin
  if Active then Commit;
  FDoc := ADoc;
  FView := AView;
  FUndo := AUndo;
  S := NewStyle;
  S.Color := Primary;
  S.Color.A := 255;
  NewStyle.Color := S.Color;
  if BoxW > 0 then M := NewBoxTextModel('', S, P.X, P.Y, BoxW, BoxH)
  else M := NewPointTextModel('', S, P.X, P.Y);
  M.Paras[0].Align := NewAlign;
  M.AntiAlias := NewAA;
  FPrevActive := FDoc.ActiveIndex;
  FObj := TImgTextObject.CreateText('Text', M);
  FObj.Render;
  FDoc.AddObject(FObj);
  if FDoc.IsHiBit then FDoc.SyncHi;
  FIsNew := True;
  FOrig := nil;
  FLocal := nil;
  FRedo := nil;
  FPendingFields := [];
  FCaret := 0;
  FAnchor := 0;
  FHasWantX := False;
  Relayout;
  FCaretOn := True;
  FTimer.Enabled := True;
  if FHost <> nil then
    FHost.SetStatus('Type the text: Enter starts a paragraph, Esc cancels, Ctrl+Enter or a click ' +
      'outside commits');
  FView.RefreshComposite;
  UpdateBar;
end;

procedure TTextEditor.RunSteps(Steps: TMacro; const UndoName: string);
var
  I: Integer;
begin
  FUndo.Push(UndoName);
  try
    for I := 0 to Steps.Count - 1 do
      ExecuteMacroCommand(FDoc, Steps[I].CommandId, Steps[I].Params);
  except
    on E: Exception do
    begin
      FUndo.Undo;
      if FHost <> nil then FHost.SetStatus(E.Message);
      Exit;
    end;
  end;
  for I := 0 to Steps.Count - 1 do
    MacroRecorder.Add(Steps[I].CommandId, Steps[I].Params);
end;

procedure TTextEditor.Commit;
var
  Final: TTxModel;
  Steps: TMacro;
  P: TMacroParams;
  Idx, K: Integer;
  Before: TTxModel;
  Orig: TImgTextObject;
begin
  if not Active then Exit;
  FTimer.Enabled := False;
  FSelecting := False;
  Idx := IndexOfObj(FDoc, FObj);
  FObj.SyncPosition;
  Final := FObj.Model.Clone;
  (* the session ends before the document changes: views repainting in
     between must not see it *)
  Orig := FOrig;
  FOrig := nil;
  FObj := nil;
  FreeAndNil(FFlow);
  FLocal := nil;
  FRedo := nil;
  Steps := TMacro.Create;
  P := TMacroParams.Create;
  try
    Final.Normalize;
    if FIsNew then
    begin
      (* the temporary object goes; text.create makes the real one *)
      FDoc.DeleteObject(Idx);
      if (FPrevActive >= 0) and (FPrevActive < FDoc.Count) then FDoc.ActiveIndex := FPrevActive;
      if Final.Len > 0 then
      begin
        TextCreateParams(Final, P);
        Steps.Add(TextCmdCreate, P);
        FUndo.Push('Text');
        try
          ExecuteMacroCommand(FDoc, TextCmdCreate, P);
          Before := TImgTextObject(FDoc.ActiveLayer).Model;
          TextEditSteps(Before, Final, Steps);
          for K := 1 to Steps.Count - 1 do
            ExecuteMacroCommand(FDoc, Steps[K].CommandId, Steps[K].Params);
        except
          on E: Exception do
          begin
            FUndo.Undo;
            if FHost <> nil then FHost.SetStatus(E.Message);
            Steps.Clear;
          end;
        end;
        for K := 0 to Steps.Count - 1 do
          MacroRecorder.Add(Steps[K].CommandId, Steps[K].Params);
      end;
    end
    else if not Final.SameAs(Orig.Model) then
    begin
      TextEditSteps(Orig.Model, Final, Steps);
      (* back to the object as it was; the commands redo the edit *)
      FDoc.ReplaceObject(Idx, Orig);
      Orig := nil;
      FDoc.ActiveIndex := Idx;
      if FDoc.IsHiBit then FDoc.SyncHi;
      if Steps.Count > 0 then RunSteps(Steps, 'Edit Text');
    end;
  finally
    P.Free;
    Steps.Free;
    Final.Free;
    Orig.Free;
  end;
  FDoc.Changed;
  if FView <> nil then
  begin
    FView.InvalidateAll;
    FView.Repaint;
  end;
  if FHost <> nil then
  begin
    FHost.SetStatus('');
    FHost.DocChanged;
  end;
  UpdateBar;
end;

procedure TTextEditor.Cancel;
var
  Idx: Integer;
  Orig: TImgTextObject;
begin
  if not Active then Exit;
  FTimer.Enabled := False;
  FSelecting := False;
  Idx := IndexOfObj(FDoc, FObj);
  Orig := FOrig;
  FOrig := nil;
  FObj := nil;
  FreeAndNil(FFlow);
  FLocal := nil;
  FRedo := nil;
  if FIsNew then
  begin
    FDoc.DeleteObject(Idx);
    if (FPrevActive >= 0) and (FPrevActive < FDoc.Count) then FDoc.ActiveIndex := FPrevActive;
  end
  else
  begin
    FDoc.ReplaceObject(Idx, Orig);
    FDoc.ActiveIndex := Idx;
  end;
  if FDoc.IsHiBit then FDoc.SyncHi;
  FDoc.Changed;
  if FView <> nil then FView.InvalidateAll;
  if FHost <> nil then
  begin
    FHost.SetStatus('Text editing cancelled');
    FHost.DocChanged;
  end;
  UpdateBar;
end;

function TTextEditor.HitIndex(const S: TPointF): Integer;
var
  D: TPointF;
  X, Y: Double;
begin
  Result := 0;
  if (FFlow = nil) or (FObj = nil) then Exit;
  D := FView.ScreenToDoc(S);
  TxFromDocWarped(FObj.Model, FFlow, D.X, D.Y, X, Y);
  Result := FFlow.HitTest(X, Y);
end;

function TTextEditor.InsideObject(const S: TPointF): Boolean;
var
  D: TPointF;
  X, Y: Double;
  L, T, R, B, M: Single;
begin
  Result := False;
  if (FFlow = nil) or (FObj = nil) then Exit;
  D := FView.ScreenToDoc(S);
  TxFromDocWarped(FObj.Model, FFlow, D.X, D.Y, X, Y);
  M := 6 / Max(0.01, FView.Zoom * FObj.Model.Scale);
  if FObj.Model.IsBox then
  begin
    L := FObj.Model.BoxL;
    T := FObj.Model.BoxT;
    R := FObj.Model.BoxR;
    B := FObj.Model.BoxB;
  end
  else if not FFlow.Bounds(L, T, R, B) then
  begin
    L := 0; T := 0; R := 0; B := 0;
  end;
  Result := (X >= L - M) and (X <= R + M) and (Y >= T - M) and (Y <= B + M);
end;

procedure TTextEditor.MoveCaret(NewPos: Integer; Extend: Boolean);
begin
  FCaret := EnsureRange(NewPos, 0, FObj.Model.Len);
  if not Extend then FAnchor := FCaret;
  FCaretOn := True;
  FTimer.Enabled := False;
  FTimer.Enabled := True;
  FPendingFields := [];
  FView.Repaint;
  UpdateBar;
end;

function TTextEditor.WordLeft(I: Integer): Integer;
var
  T: UnicodeString;
begin
  T := FObj.Model.Text;
  Result := I;
  while (Result > 0) and not IsWordChar(T[Result]) do Dec(Result);
  while (Result > 0) and IsWordChar(T[Result]) do Dec(Result);
end;

function TTextEditor.WordRight(I: Integer): Integer;
var
  T: UnicodeString;
  N: Integer;
begin
  T := FObj.Model.Text;
  N := Length(T);
  Result := I;
  while (Result < N) and IsWordChar(T[Result + 1]) do Inc(Result);
  while (Result < N) and not IsWordChar(T[Result + 1]) and (T[Result + 1] <> #13) do Inc(Result);
end;

procedure TTextEditor.Insert(const S: UnicodeString);
var
  St, N, Kept: Integer;
begin
  Snap;
  St := SelStart;
  Kept := FObj.Model.Len - SelLen;
  FObj.Model.ReplaceRange(St, SelLen, S);
  (* the model turns line feeds into paragraph ends: count what went in *)
  N := FObj.Model.Len - Kept;
  if (FPendingFields <> []) and (N > 0) then FObj.Model.SetStyle(St, N, FPending, FPendingFields);
  FPendingFields := [];
  FCaret := St + N;
  FAnchor := FCaret;
  FHasWantX := False;
  Changed;
end;

procedure TTextEditor.DeleteSel;
begin
  if SelLen = 0 then Exit;
  Snap;
  FObj.Model.ReplaceRange(SelStart, SelLen, '');
  FCaret := SelStart;
  FAnchor := FCaret;
  FHasWantX := False;
  Changed;
end;

procedure TTextEditor.CopySel;
var
  Svc: IFMXClipboardService;
  S: string;
begin
  if SelLen = 0 then Exit;
  if not TPlatformServices.Current.SupportsPlatformService(IFMXClipboardService, Svc) then Exit;
  S := Copy(FObj.Model.Text, SelStart + 1, SelLen);
  S := StringReplace(S, #13, sLineBreak, [rfReplaceAll]);
  Svc.SetClipboard(S);
end;

procedure TTextEditor.Paste;
var
  Svc: IFMXClipboardService;
  V: TValue;
  S: string;
begin
  if not TPlatformServices.Current.SupportsPlatformService(IFMXClipboardService, Svc) then Exit;
  V := Svc.GetClipboard;
  if V.IsEmpty or not V.IsType<string> then Exit;
  S := V.AsString;
  S := StringReplace(S, #9, ' ', [rfReplaceAll]);
  if S <> '' then Insert(S);
end;

procedure TTextEditor.LocalUndo;
var
  N, R: Integer;
begin
  N := Length(FLocal);
  if N = 0 then Exit;
  R := Length(FRedo);
  SetLength(FRedo, R + 1);
  FRedo[R].Data := FObj.Model.ToText;
  FRedo[R].Caret := FCaret;
  FRedo[R].Anchor := FAnchor;
  FObj.Model.FromText(FLocal[N - 1].Data);
  FCaret := FLocal[N - 1].Caret;
  FAnchor := FLocal[N - 1].Anchor;
  SetLength(FLocal, N - 1);
  Changed;
end;

procedure TTextEditor.LocalRedo;
var
  N, R: Integer;
begin
  R := Length(FRedo);
  if R = 0 then Exit;
  N := Length(FLocal);
  SetLength(FLocal, N + 1);
  FLocal[N].Data := FObj.Model.ToText;
  FLocal[N].Caret := FCaret;
  FLocal[N].Anchor := FAnchor;
  FObj.Model.FromText(FRedo[R - 1].Data);
  FCaret := FRedo[R - 1].Caret;
  FAnchor := FRedo[R - 1].Anchor;
  SetLength(FRedo, R - 1);
  Changed;
end;

procedure TTextEditor.ToggleStyle(F: TTxStyleField);
var
  S: TTxStyle;
  P: TTxPara;
  AA: TTxAntiAlias;
begin
  CurrentStyle(S, P, AA);
  case F of
    sfBold: S.Bold := not S.Bold;
    sfItalic: S.Italic := not S.Italic;
    sfUnderline: S.Underline := not S.Underline;
  end;
  ApplyStyle(S, [F]);
end;

procedure TTextEditor.CurrentStyle(out S: TTxStyle; out P: TTxPara; out AA: TTxAntiAlias);
var
  M: TTxModel;
  I: Integer;
begin
  M := nil;
  if Active then M := FObj.Model
  else if (FHost <> nil) and (FHost.Doc <> nil) and (FHost.Doc.ActiveLayer is TImgTextObject) then
    M := TImgTextObject(FHost.Doc.ActiveLayer).Model;
  if M = nil then
  begin
    S := NewStyle;
    P := DefaultTxPara;
    P.Align := NewAlign;
    AA := NewAA;
    Exit;
  end;
  if Active then
  begin
    if SelLen > 0 then S := M.StyleAt(SelStart) else S := M.TypingStyleAt(FCaret);
    if FPendingFields <> [] then TxStyleCopyFields(S, FPending, FPendingFields);
    I := M.ParaIndexAt(Min(SelStart, Max(0, M.Len - 1)));
  end
  else
  begin
    S := M.StyleAt(0);
    I := 0;
  end;
  P := M.Paras[EnsureRange(I, 0, High(M.Paras))];
  AA := M.AntiAlias;
end;

procedure TTextEditor.UpdateBar;
var
  S: TTxStyle;
  P: TTxPara;
  AA: TTxAntiAlias;
begin
  if Bar = nil then Exit;
  CurrentStyle(S, P, AA);
  Bar.Fill(S, P, AA);
end;

procedure TTextEditor.ApplyStyle(const S: TTxStyle; F: TTxStyleFields);
var
  Prm: TMacroParams;
  T: TImgTextObject;
begin
  if Active then
  begin
    if SelLen = 0 then
    begin
      if FObj.Model.Len = 0 then
      begin
        Snap;
        FObj.Model.SetStyle(0, 0, S, F);
        Changed;
      end
      else
      begin
        TxStyleCopyFields(FPending, S, F);
        FPendingFields := FPendingFields + F;
        UpdateBar;
      end;
      Exit;
    end;
    Snap;
    FObj.Model.SetStyle(SelStart, SelLen, S, F);
    Changed;
    Exit;
  end;
  (* the Text tool with a text object selected: the whole object *)
  if (FHost <> nil) and (FHost.Doc <> nil) and (FHost.Doc.ActiveLayer is TImgTextObject) then
  begin
    T := TImgTextObject(FHost.Doc.ActiveLayer);
    if T.Locked then Exit;
    Prm := TMacroParams.Create;
    try
      if sfFamily in F then Prm.SetStr('font', S.Family);
      if sfSize in F then Prm.SetFloat('size', S.Size);
      if sfBold in F then Prm.SetBool('bold', S.Bold);
      if sfItalic in F then Prm.SetBool('italic', S.Italic);
      if sfUnderline in F then Prm.SetBool('underline', S.Underline);
      if sfColor in F then Prm.SetColor('color', S.Color);
      if sfTracking in F then Prm.SetInt('tracking', S.Tracking);
      if sfKernMode in F then Prm.SetStr('kerning', TxKernNames[S.KernMode]); (* textplus *)
      if sfLigatures in F then
      begin
        Prm.SetBool('ligatures', S.Ligatures); (* text15 *)
        Prm.SetBool('dligatures', S.DLigatures); (* text16 *)
      end;
      if sfLang in F then Prm.SetStr('lang', Trim(S.Lang)); (* text17 *)
      if sfHScale in F then Prm.SetFloat('hscale', S.HScale); (* text3 *)
      if sfVScale in F then Prm.SetFloat('vscale', S.VScale);
      if sfLeading in F then
      begin
        if S.AutoLeading then Prm.SetFloat('leading', 0) else Prm.SetFloat('leading', S.Leading);
      end;
      FHost.RunCommand(TextCmdSet, Prm, 'Text Settings');
    finally
      Prm.Free;
    end;
    WarnMissingFonts;
    Exit;
  end;
  TxStyleCopyFields(NewStyle, S, F);
end;

procedure TTextEditor.ApplyPara(const P: TTxPara; F: TTxParaFields);
var
  Prm: TMacroParams;
  T: TImgTextObject;
begin
  if Active then
  begin
    Snap;
    FObj.Model.SetPara(SelStart, SelLen, P, F);
    Changed;
    Exit;
  end;
  if (FHost <> nil) and (FHost.Doc <> nil) and (FHost.Doc.ActiveLayer is TImgTextObject) then
  begin
    T := TImgTextObject(FHost.Doc.ActiveLayer);
    if T.Locked then Exit;
    Prm := TMacroParams.Create;
    try
      if pfAlign in F then Prm.SetStr('align', TxJustifyNames[P.Align]);
      FHost.RunCommand(TextCmdSet, Prm, 'Text Settings');
    finally
      Prm.Free;
    end;
    Exit;
  end;
  if pfAlign in F then NewAlign := P.Align;
end;

procedure TTextEditor.ApplyAA(A: TTxAntiAlias);
var
  Prm: TMacroParams;
  T: TImgTextObject;
begin
  if Active then
  begin
    Snap;
    FObj.Model.AntiAlias := A;
    Changed;
    Exit;
  end;
  if (FHost <> nil) and (FHost.Doc <> nil) and (FHost.Doc.ActiveLayer is TImgTextObject) then
  begin
    T := TImgTextObject(FHost.Doc.ActiveLayer);
    if T.Locked then Exit;
    Prm := TMacroParams.Create;
    try
      Prm.SetStr('antialias', TxAntiAliasNames[A]);
      FHost.RunCommand(TextCmdSet, Prm, 'Text Settings');
    finally
      Prm.Free;
    end;
    Exit;
  end;
  NewAA := A;
end;

function TTextEditor.MouseDown(Button: TMouseButton; Shift: TShiftState; const S: TPointF): Boolean;
var
  I: Integer;
begin
  Result := False;
  if not Active then Exit;
  if (Button = TMouseButton.mbLeft) and InsideObject(S) then
  begin
    I := HitIndex(S);
    if ssDouble in Shift then
    begin
      FAnchor := WordLeft(Min(I + 1, FObj.Model.Len));
      if (I < FObj.Model.Len) and IsWordChar(FObj.Model.Text[I + 1]) then
        FAnchor := WordLeft(I + 1) else FAnchor := I;
      FCaret := I;
      while (FCaret < FObj.Model.Len) and IsWordChar(FObj.Model.Text[FCaret + 1]) do Inc(FCaret);
      FView.Repaint;
      UpdateBar;
    end
    else
    begin
      MoveCaret(I, ssShift in Shift);
      FSelecting := True;
    end;
    Exit(True);
  end;
  Commit;
end;

function TTextEditor.MouseMove(Shift: TShiftState; const S: TPointF): Boolean;
begin
  Result := False;
  if FCreating then
  begin
    FCreateB := FView.ScreenToDoc(S);
    FCreateBS := S;
    FView.Repaint;
    Exit(True);
  end;
  if FSelecting and Active then
  begin
    FCaret := HitIndex(S);
    FView.Repaint;
    Exit(True);
  end;
end;

function TTextEditor.MouseUp(Button: TMouseButton; Shift: TShiftState; const S: TPointF): Boolean;
var
  A, B: TPointF;
begin
  Result := False;
  if FCreating then
  begin
    FCreating := False;
    FCreateB := FView.ScreenToDoc(S);
    if Hypot(S.X - FCreateAS.X, S.Y - FCreateAS.Y) > 6 then
    begin
      A := PointF(Min(FCreateA.X, FCreateB.X), Min(FCreateA.Y, FCreateB.Y));
      B := PointF(Max(FCreateA.X, FCreateB.X), Max(FCreateA.Y, FCreateB.Y));
      BeginNew(FDoc, FView, FUndo, A, Max(1, B.X - A.X), Max(1, B.Y - A.Y), FCreatePrimary);
    end
    else
      BeginNew(FDoc, FView, FUndo, FCreateA, 0, 0, FCreatePrimary);
    Exit(True);
  end;
  if FSelecting then
  begin
    FSelecting := False;
    if Active then
    begin
      FCaret := HitIndex(S);
      UpdateBar;
      FView.Repaint;
    end;
    Exit(True);
  end;
end;

function TTextEditor.KeyDown(var Key: Word; KeyChar: Char; Shift: TShiftState): Boolean;
var
  Ctrl, Ext: Boolean;
  X, T, B: Single;
  L: Integer;
  SC: TShortCut;

  procedure Take(ASC: TShortCut);
  begin
    FSwallowSC := ASC;
    FSwallowTick := TThread.GetTickCount;
  end;

begin
  Result := False;
  if not Active then Exit;
  Result := True;
  (* a modifier on its own: wait for the key it goes with *)
  if (Key = vkShift) or (Key = vkControl) or (Key = vkMenu) or (Key = vkLWin) or
    (Key = vkRWin) or (Key = vkCapital) or (Key = vkNumLock) then Exit;
  Ctrl := (ssCtrl in Shift) and not (ssAlt in Shift);
  Ext := ssShift in Shift;
  SC := 0;
  if Key <> 0 then
  begin
    if ssCtrl in Shift then SC := SC or scCtrl;
    if ssShift in Shift then SC := SC or scShift;
    if ssAlt in Shift then SC := SC or scAlt;
    SC := SC or Key;
  end;
  case Key of
    vkEscape: Cancel;
    vkReturn:
      if Ctrl then Commit
      else if Ext then Insert(TxLineBreak) (* text4: Shift+Enter, a line break in the paragraph *)
      else Insert(#13);
    vkBack:
      begin
        Take(SC);
        if SelLen > 0 then DeleteSel
        else if FCaret > 0 then
        begin
          (* rtl14: Backspace takes the last mark alone (a whole emoji
             sequence, flag, CR LF); Delete the whole grapheme cluster *)
          if Ctrl then FAnchor := WordLeft(FCaret) else FAnchor := TxBackspaceStart(FObj.Model.Text, FCaret);
          DeleteSel;
        end;
      end;
    vkDelete:
      begin
        Take(SC);
        if SelLen > 0 then DeleteSel
        else if FCaret < FObj.Model.Len then
        begin
          if Ctrl then FAnchor := WordRight(FCaret) else FAnchor := TxDeleteEnd(FObj.Model.Text, FCaret); (* rtl14 *)
          DeleteSel;
        end;
      end;
    vkLeft:
      begin
        FHasWantX := False;
        if (SelLen > 0) and not Ext then MoveCaret(SelStart, False)
        else if Ctrl then MoveCaret(WordLeft(FCaret), Ext)
        else if FFlow <> nil then MoveCaret(FFlow.VisualMove(FCaret, -1), Ext) (* textplus: on screen *)
        else MoveCaret(TxPrevGrapheme(FObj.Model.Text, FCaret), Ext); (* rtl14 *)
      end;
    vkRight:
      begin
        FHasWantX := False;
        if (SelLen > 0) and not Ext then MoveCaret(SelStart + SelLen, False)
        else if Ctrl then MoveCaret(WordRight(FCaret), Ext)
        else if FFlow <> nil then MoveCaret(FFlow.VisualMove(FCaret, 1), Ext)
        else MoveCaret(TxNextGrapheme(FObj.Model.Text, FCaret), Ext); (* rtl14 *)
      end;
    vkUp, vkDown:
      if FFlow <> nil then
      begin
        FFlow.CaretPos(FCaret, X, T, B);
        if not FHasWantX then
        begin
          FWantX := X;
          FHasWantX := True;
        end;
        X := FWantX;
        if Key = vkUp then MoveCaret(FFlow.LineMove(FCaret, -1, X), Ext)
        else MoveCaret(FFlow.LineMove(FCaret, 1, X), Ext);
        FHasWantX := True;
      end;
    vkHome:
      begin
        FHasWantX := False;
        if Ctrl or (FFlow = nil) then MoveCaret(0, Ext)
        else
        begin
          L := FFlow.LineOfIndex(FCaret);
          MoveCaret(FFlow.LineStartIndex(L), Ext);
        end;
      end;
    vkEnd:
      begin
        FHasWantX := False;
        if Ctrl or (FFlow = nil) then MoveCaret(FObj.Model.Len, Ext)
        else
        begin
          L := FFlow.LineOfIndex(FCaret);
          MoveCaret(FFlow.LineEndIndex(L), Ext);
        end;
      end;
    vkTab: ;
  else
    if Ctrl and (Key <> 0) then
    begin
      Take(SC);
      case Key of
        vkA:
          begin
            FAnchor := 0;
            FCaret := FObj.Model.Len;
            FView.Repaint;
            UpdateBar;
          end;
        vkC: CopySel;
        vkX:
          begin
            CopySel;
            DeleteSel;
          end;
        vkV: Paste;
        vkZ: if ssShift in Shift then LocalRedo else LocalUndo;
        vkY: LocalRedo;
        vkB: ToggleStyle(sfBold);
        vkI: ToggleStyle(sfItalic);
        vkU: ToggleStyle(sfUnderline);
      else
        (* other shortcuts (save, zoom ...) go to the menus: commit first *)
        FSwallowSC := 0;
        Commit;
        Exit(False);
      end;
    end
    else if (KeyChar >= ' ') and not (Ctrl and (KeyChar < #128)) then
    begin
      Insert(KeyChar);
      if Key <> 0 then Take(SC);
    end
    else if (Key = 0) and (KeyChar < ' ') then
      (* the character twin of Enter, Backspace, Tab, Esc *)
    else if (Key <> 0) and (Shift * [ssCtrl, ssAlt, ssCommand] = []) then
      (* a printable key whose character follows as its own event *)
      Take(SC)
    else
      Result := False;
  end;
end;

procedure TTextEditor.DrawOverlay(ACanvas: TCanvas);
var
  I, L, A, B, G: Integer;
  X0, X1, Top, Bot, X, T, Bt: Single;
  P1, P2: TPointF;
  Poly: TPolygon;
  QL, QT, QR, QB: Single;
  Any: Boolean;
begin
  if FCreating then
  begin
    ACanvas.Stroke.Kind := TBrushKind.Solid;
    ACanvas.Stroke.Thickness := 1;
    ACanvas.Stroke.Dash := TStrokeDash.Solid;
    ACanvas.Stroke.Color := TAlphaColors.Black;
    ACanvas.DrawRect(RectF(Min(FCreateAS.X, FCreateBS.X), Min(FCreateAS.Y, FCreateBS.Y),
      Max(FCreateAS.X, FCreateBS.X), Max(FCreateAS.Y, FCreateBS.Y)), 0, 0, AllCorners, 1);
    ACanvas.Stroke.Color := TAlphaColors.White;
    ACanvas.Stroke.Dash := TStrokeDash.Dash;
    ACanvas.DrawRect(RectF(Min(FCreateAS.X, FCreateBS.X), Min(FCreateAS.Y, FCreateBS.Y),
      Max(FCreateAS.X, FCreateBS.X), Max(FCreateAS.Y, FCreateBS.Y)), 0, 0, AllCorners, 1);
    ACanvas.Stroke.Dash := TStrokeDash.Solid;
    Exit;
  end;
  if not Active or (FFlow = nil) or (FView = nil) then Exit;
  ACanvas.Stroke.Kind := TBrushKind.Solid;
  ACanvas.Fill.Kind := TBrushKind.Solid;
  ACanvas.Stroke.Thickness := 1;
  (* the frame: the box of paragraph text, the line boxes of point text *)
  Any := True;
  if FObj.Model.IsBox then
  begin
    QL := FObj.Model.BoxL; QT := FObj.Model.BoxT; QR := FObj.Model.BoxR; QB := FObj.Model.BoxB;
  end
  else
  begin
    Any := FFlow.Bounds(QL, QT, QR, QB);
    QL := QL - 2; QR := QR + 2;
  end;
  if Any then
  begin
    (* textplus: the edges sampled, so warped text gets a warped frame *)
    QuadPoly(QL, QT, QR, QB, 16, True, Poly);
    ACanvas.Stroke.Dash := TStrokeDash.Solid;
    ACanvas.Stroke.Color := $FF000000;
    ACanvas.DrawPolygon(Poly, 0.6);
    ACanvas.Stroke.Dash := TStrokeDash.Dash;
    ACanvas.Stroke.Color := $FFFFFFFF;
    ACanvas.DrawPolygon(Poly, 0.8);
    ACanvas.Stroke.Dash := TStrokeDash.Solid;
  end;
  (* the selection *)
  A := SelStart;
  B := SelStart + SelLen;
  if B > A then
  begin
    ACanvas.Fill.Color := $FF3399FF;
    for L := 0 to High(FFlow.Lines) do
    begin
      if (FFlow.Lines[L].Stop <= A) or (FFlow.Lines[L].Start >= B) then Continue;
      Top := FFlow.Lines[L].Baseline - FFlow.Lines[L].Ascent;
      Bot := FFlow.Lines[L].Baseline + FFlow.Lines[L].Descent;
      Any := False;
      (* textplus: a box per selected glyph, since right-to-left runs can
         split a selection on screen *)
      for I := 0 to FFlow.Lines[L].GlyphCount - 1 do
      begin
        G := FFlow.Lines[L].FirstGlyph + I;
        if (FFlow.Glyphs[G].Index >= A) and (FFlow.Glyphs[G].Index < B) then
        begin
          X0 := FFlow.Glyphs[G].X;
          X1 := FFlow.Glyphs[G].X + Max(FFlow.Glyphs[G].Adv, 3);
          QuadPoly(X0, Top, X1, Bot, 3, False, Poly);
          ACanvas.FillPolygon(Poly, 0.35);
          Any := True;
        end;
      end;
      if not Any then
      begin
        X0 := FFlow.Lines[L].X0;
        QuadPoly(X0, Top, X0 + 4, Bot, 3, False, Poly);
        ACanvas.FillPolygon(Poly, 0.35);
      end;
    end;
  end;
  (* the caret *)
  if FCaretOn or FSelecting then
  begin
    FFlow.CaretPos(FCaret, X, T, Bt);
    ToScreen(X, T, P1);
    ToScreen(X, Bt, P2);
    ACanvas.Stroke.Thickness := 3;
    ACanvas.Stroke.Color := $FFFFFFFF;
    ACanvas.DrawLine(P1, P2, 0.9);
    ACanvas.Stroke.Thickness := 1.5;
    ACanvas.Stroke.Color := $FF000000;
    ACanvas.DrawLine(P1, P2, 1);
    ACanvas.Stroke.Thickness := 1;
  end;
end;

{ TTextOptionsBar }

destructor TTextOptionsBar.Destroy;
begin
  if (GEditor <> nil) and (GEditor.Bar = Self) then GEditor.Bar := nil;
  inherited;
end;

procedure TTextOptionsBar.Refocus;
begin
  (* keys go back to the canvas (the text being edited) *)
  if (Root <> nil) and TextEditActive then Root.Focused := nil;
end;

(* text16: a spin box's value, its text written even where the value does
   not change (a new box keeps an empty text at its first value, shown so
   on Linux) *)
procedure SetSpin(S: TSpinBox; V: Double);
begin
  S.Value := S.Min;
  S.Value := S.Max;
  S.Value := V;
end;

procedure TTextOptionsBar.Fill(const S: TTxStyle; const P: TTxPara; AA: TTxAntiAlias);
var
  I: Integer;
begin
  FFilling := True;
  try
    I := FFont.Items.IndexOf(S.Family);
    if (I < 0) and (S.Family <> '') then
    begin
      FFont.Items.Add(S.Family);
      I := FFont.Items.IndexOf(S.Family);
    end;
    FFont.ItemIndex := I;
    SetSpin(FSize, S.Size); (* text16: SetSpin *)
    FBold.IsPressed := S.Bold;
    FItalic.IsPressed := S.Italic;
    FUnder.IsPressed := S.Underline;
    FColorValue := S.Color;
    FColor.Fill.Color := PixelToAlphaColor(MakePixel(S.Color.R, S.Color.G, S.Color.B, 255));
    FAlign.ItemIndex := Ord(P.Align);
    SetSpin(FTrack, S.Tracking);
    FKern.ItemIndex := Ord(S.KernMode);
    FLiga.IsPressed := S.Ligatures; (* text15 *)
    FDLig.IsPressed := S.DLigatures; (* text16 *)
    FillLang(S.Lang); (* text17 *)
    if S.AutoLeading then SetSpin(FLead, 0) else SetSpin(FLead, S.Leading);
    SetSpin(FHScale, Round(S.HScale * 1000) / 10);
    SetSpin(FVScale, Round(S.VScale * 1000) / 10);
    FAA.ItemIndex := Ord(AA);
  finally
    FFilling := False;
  end;
end;

procedure TTextOptionsBar.FontChange(Sender: TObject);
var
  S: TTxStyle;
begin
  if FFilling or (FFont.ItemIndex < 0) then Exit;
  S := DefaultTxStyle;
  S.Family := FFont.Items[FFont.ItemIndex];
  Editor.ApplyStyle(S, [sfFamily]);
  Refocus;
end;

procedure TTextOptionsBar.SizeChange(Sender: TObject);
var
  S: TTxStyle;
begin
  if FFilling then Exit;
  S := DefaultTxStyle;
  S.Size := Max(0.5, FSize.Value);
  Editor.ApplyStyle(S, [sfSize]);
end;

procedure TTextOptionsBar.StyleClick(Sender: TObject);
var
  S: TTxStyle;
begin
  if FFilling then Exit;
  S := DefaultTxStyle;
  S.Bold := FBold.IsPressed;
  S.Italic := FItalic.IsPressed;
  S.Underline := FUnder.IsPressed;
  if Sender = FBold then Editor.ApplyStyle(S, [sfBold])
  else if Sender = FItalic then Editor.ApplyStyle(S, [sfItalic])
  else Editor.ApplyStyle(S, [sfUnderline]);
  Refocus;
end;

procedure TTextOptionsBar.ColorClick(Sender: TObject);
var
  C: TPixel;
  S: TTxStyle;
begin
  C := FColorValue;
  C.A := 255;
  if not DlgPickColor(C, 'Text Colour') then Exit;
  S := DefaultTxStyle;
  S.Color := C;
  S.Color.A := 255;
  Editor.ApplyStyle(S, [sfColor]);
  Refocus;
end;

procedure TTextOptionsBar.AlignChange(Sender: TObject);
var
  P: TTxPara;
begin
  if FFilling or (FAlign.ItemIndex < 0) then Exit;
  P := DefaultTxPara;
  P.Align := TTxJustify(FAlign.ItemIndex);
  Editor.ApplyPara(P, [pfAlign]);
  Refocus;
end;

procedure TTextOptionsBar.TrackChange(Sender: TObject);
var
  S: TTxStyle;
begin
  if FFilling then Exit;
  S := DefaultTxStyle;
  S.Tracking := Round(FTrack.Value);
  Editor.ApplyStyle(S, [sfTracking]);
end;

(* textplus *)
procedure TTextOptionsBar.KernChange(Sender: TObject);
var
  S: TTxStyle;
begin
  if FFilling or (FKern.ItemIndex < 0) then Exit;
  S := DefaultTxStyle;
  S.KernMode := TTxKernMode(FKern.ItemIndex);
  Editor.ApplyStyle(S, [sfKernMode]);
  Refocus;
end;

(* text15: ligatures on or off (the discretionary ligatures kept) *)
procedure TTextOptionsBar.LigaClick(Sender: TObject);
var
  S: TTxStyle;
  P: TTxPara;
  AA: TTxAntiAlias;
begin
  if FFilling then Exit;
  Editor.CurrentStyle(S, P, AA);
  S.Ligatures := FLiga.IsPressed;
  Editor.ApplyStyle(S, [sfLigatures]);
  Refocus;
end;

(* text16: discretionary ligatures on or off (the standard ones kept) *)
procedure TTextOptionsBar.DLigClick(Sender: TObject);
var
  S: TTxStyle;
  P: TTxPara;
  AA: TTxAntiAlias;
begin
  if FFilling then Exit;
  Editor.CurrentStyle(S, P, AA);
  S.DLigatures := FDLig.IsPressed;
  Editor.ApplyStyle(S, [sfLigatures]);
  Refocus;
end;

(* ---- text17: the language ---- *)

(* selects the item of Lang (an OpenType tag; '' = Default); a tag not
   listed gets an item of its own at the end, until the next fill *)
procedure TTextOptionsBar.FillLang(const Lang: string);
var
  I: Integer;
  T: string;
begin
  if FLangExtra and (FLang.Count > TxsLangCount + 1) then FLang.Items.Delete(FLang.Count - 1);
  FLangExtra := False;
  T := Trim(Lang);
  if T = '' then
  begin
    FLang.ItemIndex := 0;
    Exit;
  end;
  I := TxsLangFind(T);
  if I >= 0 then
  begin
    FLang.ItemIndex := I + 1;
    Exit;
  end;
  FLang.Items.Add(T);
  FLangExtra := True;
  FLang.ItemIndex := FLang.Count - 1;
end;

procedure TTextOptionsBar.LangChange(Sender: TObject);
var
  S: TTxStyle;
begin
  if FFilling or (FLang.ItemIndex < 0) then Exit;
  S := DefaultTxStyle;
  if FLang.ItemIndex = 0 then S.Lang := ''
  else if FLang.ItemIndex <= TxsLangCount then S.Lang := TxsLangTag(FLang.ItemIndex - 1)
  else S.Lang := TxsOtLangTag(FLang.Items[FLang.ItemIndex]);
  Editor.ApplyStyle(S, [sfLang]);
  Refocus;
end;
(* ---- end text17 ---- *)

procedure TTextOptionsBar.LeadChange(Sender: TObject);
var
  S: TTxStyle;
begin
  if FFilling then Exit;
  S := DefaultTxStyle;
  S.AutoLeading := FLead.Value <= 0;
  if FLead.Value > 0 then S.Leading := FLead.Value else S.Leading := 0;
  Editor.ApplyStyle(S, [sfLeading]);
end;

(* text3 *)
procedure TTextOptionsBar.ScaleChange(Sender: TObject);
var
  S: TTxStyle;
begin
  if FFilling then Exit;
  S := DefaultTxStyle;
  if Sender = FHScale then
  begin
    S.HScale := Max(1, FHScale.Value) / 100;
    Editor.ApplyStyle(S, [sfHScale]);
  end
  else
  begin
    S.VScale := Max(1, FVScale.Value) / 100;
    Editor.ApplyStyle(S, [sfVScale]);
  end;
end;

procedure TTextOptionsBar.AAChange(Sender: TObject);
begin
  if FFilling or (FAA.ItemIndex < 0) then Exit;
  Editor.ApplyAA(TTxAntiAlias(FAA.ItemIndex));
  Refocus;
end;

procedure TTextOptionsBar.CommitClick(Sender: TObject);
begin
  TextEditCommit;
end;

procedure TTextOptionsBar.CancelClick(Sender: TObject);
begin
  TextEditCancel;
end;

function AddTextOptions(Bar: TControl; X: Single): Single;
var
  B: TTextOptionsBar;
  L: TStringList;
  CX: Single;
  I: Integer;
  A: TTxAntiAlias;

  function Lbl(const T: string; W: Single): TLabel;
  begin
    Result := TLabel.Create(B);
    Result.Parent := B;
    Result.SetBounds(CX, 9, W, 22);
    Result.Text := T;
    Result.WordWrap := False; (* round9: keep short labels on one line *)
    CX := CX + W + 2;
  end;

  function Spin(Min, Max, Inc: Double; Digits: Integer; W: Single; Ev: TNotifyEvent): TSpinBox;
  begin
    {$IFDEF LINUX}
    W := W + 10; (* text16: the Linux style's wider buttons (text17: narrowed, TextSpinPainting) *)
    {$ENDIF}
    Result := TSpinBox.Create(B);
    Result.Parent := B;
    Result.SetBounds(CX, 8, W, 24);
    Result.DecimalDigits := Digits;
    if Digits > 0 then
    try
      SetEnumProp(Result, 'ValueType', 'Float');
    except
      on Exception do ;
    end;
    Result.Min := Min;
    Result.Max := Max;
    Result.Increment := Inc;
    Result.OnChange := Ev;
    FixSpinBox(Result); (* text16: FPDialogs *)
    {$IFDEF LINUX}
    Result.OnPainting := TTextSpinFix.Painting; (* text17 *)
    {$ENDIF}
    CX := CX + W + 6;
  end;

  function Toggle(const T, Hint: string; Ev: TNotifyEvent): TSpeedButton;
  begin
    Result := TSpeedButton.Create(B);
    Result.Parent := B;
    Result.SetBounds(CX, 8, 26, 24);
    Result.Text := T;
    Result.StaysPressed := True;
    Result.Hint := Hint;
    Result.ShowHint := True;
    Result.OnClick := Ev;
    CX := CX + 27;
  end;

  function Btn(const T: string; W: Single; Ev: TNotifyEvent): TButton;
  begin
    Result := TButton.Create(B);
    Result.Parent := B;
    Result.SetBounds(CX, 8, W, 24);
    Result.Text := T;
    Result.OnClick := Ev;
    CX := CX + W + 4;
  end;

  (* text17: a line drawing on a button *)
  procedure Glyph(Bt: TButton; const Data, Hint: string);
  var
    P: TPath;
  begin
    Bt.Hint := Hint;
    Bt.ShowHint := True;
    P := TPath.Create(Bt);
    P.Parent := Bt;
    P.Align := TAlignLayout.Client;
    P.Margins.Rect := RectF(8, 7, 8, 7);
    P.HitTest := False;
    P.WrapMode := TPathWrapMode.Fit;
    P.Data.Data := Data;
    P.Fill.Kind := TBrushKind.None;
    P.Stroke.Color := $FF303030;
    P.Stroke.Thickness := 2;
  end;

begin
  B := TTextOptionsBar.Create(Bar);
  B.Parent := Bar;
  CX := 0;
  B.FFont := TComboBox.Create(B);
  B.FFont.Parent := B;
  B.FFont.SetBounds(CX, 8, 132, 24); (* text17: compact *)
  B.FFont.DropDownCount := 20;
  L := TStringList.Create;
  try
    FmxTextRasterizer.ListFamilies(L);
    if L.Count = 0 then
    begin
      L.Add('Arial');
      L.Add('Courier New');
      L.Add('Segoe UI');
      L.Add('Times New Roman');
      L.Add('Verdana');
    end;
    for I := 0 to L.Count - 1 do B.FFont.Items.Add(L[I]);
  finally
    L.Free;
  end;
  B.FFont.OnChange := B.FontChange;
  CX := CX + 136;
  B.FSize := Spin(0.5, 5000, 1, 1, 72, B.SizeChange);
  B.FSize.Hint := 'Size (px)';
  B.FSize.ShowHint := True;
  B.FBold := Toggle('B', 'Bold (Ctrl+B)', B.StyleClick);
  B.FBold.StyledSettings := B.FBold.StyledSettings - [TStyledSetting.Style];
  B.FBold.TextSettings.Font.Style := [TFontStyle.fsBold];
  B.FItalic := Toggle('I', 'Italic (Ctrl+I)', B.StyleClick);
  B.FItalic.StyledSettings := B.FItalic.StyledSettings - [TStyledSetting.Style];
  B.FItalic.TextSettings.Font.Style := [TFontStyle.fsItalic];
  B.FUnder := Toggle('U', 'Underline (Ctrl+U)', B.StyleClick);
  B.FUnder.StyledSettings := B.FUnder.StyledSettings - [TStyledSetting.Style];
  B.FUnder.TextSettings.Font.Style := [TFontStyle.fsUnderline];
  CX := CX + 4;
  B.FColorBtn := Btn('', 30, B.ColorClick);
  B.FColorBtn.Hint := 'Text colour';
  B.FColorBtn.ShowHint := True;
  B.FColor := TRectangle.Create(B.FColorBtn);
  B.FColor.Parent := B.FColorBtn;
  B.FColor.Align := TAlignLayout.Client;
  B.FColor.Margins.Rect := RectF(5, 5, 5, 5);
  B.FColor.HitTest := False;
  B.FColor.Stroke.Color := TAlphaColors.Gray;
  B.FAlign := TComboBox.Create(B);
  B.FAlign.Parent := B;
  B.FAlign.SetBounds(CX, 8, 90, 24);
  for I := 0 to High(AlignItems) do B.FAlign.Items.Add(AlignItems[I]);
  B.FAlign.Hint := 'Alignment (Justify L / R / C: the last line left, right, centred)';
  B.FAlign.ShowHint := True;
  B.FAlign.OnChange := B.AlignChange;
  CX := CX + 94;
  Lbl('Track', 34);
  B.FTrack := Spin(-1000, 10000, 10, 0, 62, B.TrackChange);
  B.FTrack.Hint := 'Tracking (1/1000 em)';
  B.FTrack.ShowHint := True;
  (* textplus: kerning (optical is drawn with the font's pairs, as metrics) *)
  B.FKern := TComboBox.Create(B);
  B.FKern.Parent := B;
  B.FKern.SetBounds(CX, 8, 72, 24);
  B.FKern.Items.Add('Metrics');
  B.FKern.Items.Add('Optical');
  B.FKern.Items.Add('0');
  B.FKern.Hint := 'Kerning';
  B.FKern.ShowHint := True;
  B.FKern.OnChange := B.KernChange;
  CX := CX + 76;
  B.FLiga := Toggle('fi', 'Ligatures', B.LigaClick); (* text15 *)
  B.FDLig := Toggle('st', 'Discretionary ligatures', B.DLigClick); (* text16 *)
  CX := CX + 4;
  (* text17: the language (the font's language forms: 'locl') *)
  B.FLang := TComboBox.Create(B);
  B.FLang.Parent := B;
  B.FLang.SetBounds(CX, 8, 96, 24);
  B.FLang.DropDownCount := 24;
  B.FLang.Items.Add('Default');
  for I := 0 to TxsLangCount - 1 do B.FLang.Items.Add(TxsLangName(I));
  B.FLang.ItemIndex := 0;
  B.FLang.Hint := 'Language (the font''s language forms)';
  B.FLang.ShowHint := True;
  B.FLang.OnChange := B.LangChange;
  CX := CX + 102;
  Lbl('Lead', 32);
  B.FLead := Spin(0, 10000, 1, 1, 70, B.LeadChange);
  B.FLead.Hint := 'Leading (px; 0 = auto)';
  B.FLead.ShowHint := True;
  (* text3: horizontal / vertical scale *)
  Lbl('H', 12);
  B.FHScale := Spin(1, 1000, 5, 0, 70, B.ScaleChange);
  B.FHScale.Hint := 'Horizontal scale (%)';
  B.FHScale.ShowHint := True;
  Lbl('V', 12);
  B.FVScale := Spin(1, 1000, 5, 0, 70, B.ScaleChange);
  B.FVScale.Hint := 'Vertical scale (%)';
  B.FVScale.ShowHint := True;
  Lbl('AA', 18);
  B.FAA := TComboBox.Create(B);
  B.FAA.Parent := B;
  B.FAA.SetBounds(CX, 8, 80, 24);
  for A := Low(TTxAntiAlias) to High(TTxAntiAlias) do B.FAA.Items.Add(AAItems[A]);
  B.FAA.Hint := 'Anti-aliasing';
  B.FAA.ShowHint := True;
  B.FAA.OnChange := B.AAChange;
  CX := CX + 84;
  (* text17: compact: a tick and a cross, drawn (fonts may lack them) *)
  Glyph(Btn('', 28, B.CommitClick), 'M0,5 L4,9 L11,0', 'Commit the text (Ctrl+Enter)');
  Glyph(Btn('', 28, B.CancelClick), 'M0,0 L10,10 M10,0 L0,10', 'Cancel the editing (Esc)');
  B.SetBounds(X, 0, CX, 40);
  Editor.Bar := B;
  Editor.UpdateBar;
  Result := X + CX;
end;

(* ---------- hooks ---------- *)

{$IFDEF LINUX}
(* text17: the Linux style's spin buttons, narrower for the compact bar,
   and the value's margins as FPDialogs.FixSpinBox sets them *)
function FindStyled(Obj: TFmxObject; const Name: string): TFmxObject;
var
  I: Integer;
begin
  Result := nil;
  if Obj = nil then Exit;
  if SameText(Obj.StyleName, Name) then Exit(Obj);
  for I := 0 to Obj.ChildrenCount - 1 do
  begin
    Result := FindStyled(Obj.Children[I], Name);
    if Result <> nil then Exit;
  end;
end;

class procedure TTextSpinFix.Painting(Sender: TObject; Canvas: TCanvas; const ARect: TRectF);
var
  C, Mi, Pl: TFmxObject;
  Changed: Boolean;
  W: Single;
begin
  if not (Sender is TControl) then Exit;
  C := FindStyled(TFmxObject(Sender), 'content');
  Mi := FindStyled(TFmxObject(Sender), 'minusbutton');
  Pl := FindStyled(TFmxObject(Sender), 'plusbutton');
  Changed := False;
  if (Mi is TControl) and (TControl(Mi).Width > 18) then
  begin
    TControl(Mi).Width := 18;
    Changed := True;
  end;
  if (Pl is TControl) and (TControl(Pl).Width > 18) then
  begin
    TControl(Pl).Width := 18;
    Changed := True;
  end;
  if C is TControl then
  begin
    if (Mi is TControl) and (TControl(Mi).Align = TAlignLayout.Left) and (TControl(C).Margins.Left > 2) then
    begin
      TControl(C).Margins.Left := 2;
      Changed := True;
    end;
    if (Pl is TControl) and (TControl(Pl).Align = TAlignLayout.Right) and (TControl(C).Margins.Right > 2) then
    begin
      TControl(C).Margins.Right := 2;
      Changed := True;
    end;
  end;
  (* the edit inside was placed by the style's first layout: a resize
     places it again in the content as it is now *)
  if Changed then
  begin
    W := TControl(Sender).Width;
    TControl(Sender).Width := W + 1;
    TControl(Sender).Width := W;
  end;
end;
{$ENDIF}

(* text17 *)
procedure TextEditSyncBar;
begin
  if (GEditor <> nil) and (GEditor.Bar <> nil) and not GEditor.Active then GEditor.UpdateBar;
end;

function TextEditActive: Boolean;
begin
  Result := (GEditor <> nil) and GEditor.Active;
end;

procedure TextEditCommit;
begin
  if TextEditActive then GEditor.Commit;
end;

procedure TextEditCancel;
begin
  if TextEditActive then GEditor.Cancel;
end;

function TextEditSwallowMenu(SC: TShortCut): Boolean;
begin
  Result := (GEditor <> nil) and (SC <> 0) and (GEditor.FSwallowSC = SC) and
    (TThread.GetTickCount - GEditor.FSwallowTick < 1000);
  if Result then GEditor.FSwallowSC := 0;
end;

function TextEditMouseDown(IsTextTool, IsPicker: Boolean; Doc: TImgDocument; View: TFPView;
  Undo: TUndoStack; const Primary: TPixel; Button: TMouseButton; Shift: TShiftState;
  const S: TPointF): Boolean;
var
  E: TTextEditor;
  P: TPointF;
  I: Integer;
begin
  Result := False;
  if (Doc = nil) or (View = nil) then Exit;
  E := Editor;
  if E.Active then
  begin
    if E.FDoc <> Doc then E.Commit
    else if E.MouseDown(Button, Shift, S) then Exit(True)
    else if IsTextTool then Exit(True); (* the click away committed the text; nothing more *)
  end;
  P := View.ScreenToDoc(S);
  if IsPicker and (ssDouble in Shift) and (Button = TMouseButton.mbLeft) then
  begin
    I := TextObjectIndexAt(Doc, P.X, P.Y);
    if I < 0 then Exit;
    if Assigned(TextEditSelectTextTool) then TextEditSelectTextTool();
    E.BeginEdit(Doc, View, Undo, I, S, True);
    Exit(True);
  end;
  if not IsTextTool then Exit;
  Result := True;
  if Button <> TMouseButton.mbLeft then Exit;
  I := TextObjectIndexAt(Doc, P.X, P.Y);
  if I >= 0 then
  begin
    E.BeginEdit(Doc, View, Undo, I, S, True);
    Exit;
  end;
  E.FDoc := Doc;
  E.FView := View;
  E.FUndo := Undo;
  E.FCreating := True;
  E.FCreateA := P;
  E.FCreateB := P;
  E.FCreateAS := S;
  E.FCreateBS := S;
  E.FCreatePrimary := Primary;
end;

function TextEditMouseMove(Shift: TShiftState; const S: TPointF): Boolean;
begin
  Result := (GEditor <> nil) and GEditor.MouseMove(Shift, S);
end;

function TextEditMouseUp(Button: TMouseButton; Shift: TShiftState; const S: TPointF): Boolean;
begin
  Result := (GEditor <> nil) and GEditor.MouseUp(Button, Shift, S);
end;

function TextEditKeyDown(var Key: Word; KeyChar: Char; Shift: TShiftState): Boolean;
begin
  Result := (GEditor <> nil) and GEditor.KeyDown(Key, KeyChar, Shift);
end;

procedure TextEditDrawOverlay(ACanvas: TCanvas; View: TFPView);
begin
  if (GEditor <> nil) and (GEditor.FView = View) then GEditor.DrawOverlay(ACanvas);
end;

(* ---------- Object > Text > Convert to Pixels ---------- *)

procedure CmdConvertToPixels(Host: TFPHost);
begin
  TextEditCommit;
  if (Host.Doc = nil) or not (Host.Doc.ActiveLayer is TImgTextObject) then
  begin
    Host.SetStatus('Select a text object first');
    Exit;
  end;
  Host.RunCommand(TextCmdToPixels, nil, 'Convert Text to Pixels');
end;

initialization
  RegisterCommand('Object', 'Text', 'Convert to Pixels', 0, fnDoc, CmdConvertToPixels);

finalization
  FreeAndNil(GEditor);
end.
