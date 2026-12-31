unit FPLayerFx;

(*
  FMXPaint - layer effects (UI for ImgLayerFx).

  Object > Layer Effects > Layer Effects...   the dialog: a list of the
      effects in Photoshop's order, each with a check box that turns it on
      or off, and a page of settings for the one selected; "Blending
      Options" holds fill opacity, Scale Effects, "Blend interior effects
      as group", the master switch (its check box) and the global light.
      The document shows the changes while the dialog is open (Preview).
  Object > Layer Effects > Copy Effects / Paste Effects / Clear Effects
      (also on the right-click menu of an Objects-palette row).

  OK, Paste and Clear run the macro commands object.layer-fx (the effects
  as JSON, with the global light) and object.clear-fx through the host, so
  each is one undo step and is recorded in a macro.

  Several effects of one kind (from a PSD file) are kept; the dialog edits
  the first of each kind.
  ---- shapeedit ---- contours (shadows, glows, satin, the bevel's gloss
  and its own contour) have a small curve editor with presets
  (FPContourEdit); gradients (overlay, gradient stroke, gradient glows)
  a gradient editor with any number of colour and opacity stops
  (FPGradEdit); the bevel its texture (pattern, scale, depth, invert,
  link). The page scrolls.
*)

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.StdCtrls, FMX.ListBox,
  FMX.Layouts, FMX.SpinBox, FMX.EditBox, FMX.Objects, FMX.Menus,
  ImgCore, ImgMacro, ImgLayerFx, ImgLayerFxCmd, FPBridge, FPPlugins, FPDialogs,
  ImgChanBlend, (* compose2 *)
  FPGradEdit, FPContourEdit; (* shapeedit *)

(* the dialog for the active object; False when cancelled or impossible *)
function LayerFxDialog(Host: TFPHost): Boolean;
procedure LayerFxCopy(Host: TFPHost);
procedure LayerFxPaste(Host: TFPHost);
procedure LayerFxClear(Host: TFPHost);
(* effects were copied in this session *)
function LayerFxCanPaste: Boolean;
(* the menu of an Objects-palette row, at a screen point; Obj (the row's
   object) becomes the active one *)
procedure PopupLayerFxMenu(Host: TFPHost; Obj: TImgObject; const ScreenPt: TPointF);

implementation

uses
  ImgShapeEdit, FPShapeProps; (* shapeedit: NewPatternId, Shape Properties *)

var
  GFxClip: string = '';

type
  (* what a control on a page changes *)
  TFxField = (fdNone, fdMode, fdOpacity, fdColor, fdAngle, fdGlobal, fdDistance, fdSpread,
    fdSize, fdNoise, fdRange, fdJitter, fdKnockout, fdTechnique, fdSource, fdStyle, fdDepth,
    fdUp, fdSoften, fdAltitude, fdHiMode, fdHiColor, fdHiOpacity, fdShMode, fdShColor,
    fdShOpacity, fdInvert, fdGradStyle, fdReverse, fdAlign, fdScale, fdPosition, fdFill,
    fdGradA, fdGradB, fdUseGradient, fdPatAngle, fdLink,
    (* blending options *)
    fdFillOp, fdFxScale, fdInterior, fdGAngle, fdGAlt,
    fdKnockOpt, fdBlendClips, fdTransShapes, (* blendopt *)
    fdChan0, fdChan1, fdChan2, fdChan3, (* compose2: the channel checkboxes *)
    (* shapeedit *)
    fdUseShape, fdUseTexture, fdTexScale, fdTexDepth, fdTexInvert, fdTexLink,
    fdGlossAA); (* bevel12 *)

  TModeArray = array of TBlendMode;

  TLayerFxDlg = class(TFPDialog)
  private
    FHost: TFPHost;
    FDoc: TImgDocument;
    FObj: TImgObject;
    FOrig: TLayerFx;          (* the object's effects before the dialog (nil = none) *)
    FFx: TLayerFx;            (* the edited copy *)
    FCreated: TList;          (* effects added here (dropped on OK while still off) *)
    FOrigAngle, FOrigAlt: Double;
    FList: TListBox;
    FScroll: TVertScrollBox; (* shapeedit *)
    FTexLabel: TLabel;       (* shapeedit: the bevel texture's name *)
    FPage: TLayout;
    FPreview: TCheckBox;
    FTimer: TTimer;
    FModes: TModeArray;
    FCur: Integer;            (* -1 blending options, else an index into FxPanelOrder *)
    FY: Single;
    FFilling: Boolean;
    function Cur: TLayerEffect;
    function EffectOf(K: TFxKind; Create: Boolean): TLayerEffect;
    procedure ListChange(Sender: TObject);
    procedure ListCheck(Sender: TObject);
    procedure PreviewClick(Sender: TObject);
    procedure TimerTick(Sender: TObject);
    procedure Schedule;
    procedure Attach(UseEdited: Boolean);
    procedure BuildPage;
    function ModeIndex(M: TBlendMode): Integer;
    function GetValue(F: TFxField): Double;
    procedure SetValue(F: TFxField; V: Double);
    function GetColor(F: TFxField): TPixel;
    procedure SetColor(F: TFxField; const C: TPixel);
    procedure Header(const AText: string);
    procedure AddSlider(const ACaption: string; F: TFxField; AMin, AMax: Double);
    procedure AddChoice(const ACaption: string; F: TFxField; const Items: array of string);
    procedure AddModeChoice(const ACaption: string; F: TFxField);
    procedure AddToggle(const ACaption: string; F: TFxField);
    procedure AddChannels; (* compose2 *)
    procedure AddColor(const ACaption: string; F: TFxField);
    procedure AddPatternRow;
    procedure TrackChange(Sender: TObject);
    procedure SpinChange(Sender: TObject);
    procedure ComboChange(Sender: TObject);
    procedure CheckChange(Sender: TObject);
    procedure ColorClick(Sender: TObject);
    procedure PatternClick(Sender: TObject);
    procedure UpdateChecks;
    (* ---- shapeedit ---- *)
    procedure AddContourRow(const ACaption: string; Gloss: Boolean);
    procedure AddGradientRow(const ACaption: string);
    procedure AddTextureRow;
    procedure ContourChange(Sender: TObject);
    procedure GradientChange(Sender: TObject);
    procedure TextureClick(Sender: TObject);
    procedure Touched(E: TLayerEffect);
    procedure SetToggle(F: TFxField; V: Boolean);
    (* ---- end shapeedit ---- *)
  public
    constructor CreateFor(Host: TFPHost);
    destructor Destroy; override;
    function ResultJson: string;
  end;

const
  RowH = 30;
  LblW = 150;
  TrackX = 155;
  TrackW = 230;
  SpinX = 395;
  SpinW = 80;

{ TLayerFxDlg }

constructor TLayerFxDlg.CreateFor(Host: TFPHost);
var
  I: Integer;
  M: TBlendMode;
  It: TListBoxItem;
begin
  inherited CreateDlg('Layer Effects', 720, 560);
  FHost := Host;
  FDoc := Host.Doc;
  FObj := FDoc.ActiveLayer;
  FOrig := ObjFx(FObj);
  if FOrig <> nil then FFx := FOrig.Clone else FFx := TLayerFx.Create;
  FCreated := TList.Create;
  FOrigAngle := FDoc.FxGlobalAngle;
  FOrigAlt := FDoc.FxGlobalAltitude;
  SetLength(FModes, 0);
  for M := Low(TBlendMode) to High(TBlendMode) do
    if not (M in [bmPassThrough, bmDissolve]) then
    begin
      SetLength(FModes, Length(FModes) + 1);
      FModes[High(FModes)] := M;
    end;
  FList := TListBox.Create(Self);
  FList.Parent := Self;
  FList.SetBounds(10, 10, 190, ClientHeight - 60);
  FList.ShowCheckboxes := True;
  It := TListBoxItem.Create(FList);
  It.Text := 'Blending Options';
  FList.AddObject(It);
  for I := 0 to High(FxPanelOrder) do
  begin
    It := TListBoxItem.Create(FList);
    It.Text := FxKindNames[FxPanelOrder[I]];
    FList.AddObject(It);
  end;
  (* ---- shapeedit ---- the page scrolls *)
  FScroll := TVertScrollBox.Create(Self);
  FScroll.Parent := Self;
  FScroll.SetBounds(215, 10, ClientWidth - 225, ClientHeight - 60);
  FPage := TLayout.Create(Self);
  FPage.Parent := FScroll;
  FPage.SetBounds(0, 0, ClientWidth - 250, ClientHeight - 60);
  (* ---- end shapeedit ---- *)
  FPreview := AddCheck('Preview', 10, ClientHeight - 36, True, 100);
  FPreview.OnChange := PreviewClick;
  FTimer := TTimer.Create(Self);
  FTimer.Enabled := False;
  FTimer.Interval := 150;
  FTimer.OnTimer := TimerTick;
  AddOkCancel;
  FCur := -1;
  UpdateChecks;
  FList.OnChange := ListChange;
  FList.OnChangeCheck := ListCheck;
  FList.ItemIndex := 0;
  BuildPage;
  Attach(True);
end;

destructor TLayerFxDlg.Destroy;
begin
  FCreated.Free;
  FFx.Free;
  inherited;
end;

(* the effects the document shows: the edited ones or the original *)
procedure TLayerFxDlg.Attach(UseEdited: Boolean);
begin
  if UseEdited then FObj.LayerFx := FFx else FObj.LayerFx := FOrig;
  FHost.DocChanged;
end;

procedure TLayerFxDlg.UpdateChecks;
var
  I: Integer;
  E: TLayerEffect;
begin
  FFilling := True;
  try
    FList.ListItems[0].IsChecked := FFx.Master;
    for I := 0 to High(FxPanelOrder) do
    begin
      E := EffectOf(FxPanelOrder[I], False);
      FList.ListItems[I + 1].IsChecked := (E <> nil) and E.Enabled;
    end;
  finally
    FFilling := False;
  end;
end;

function TLayerFxDlg.EffectOf(K: TFxKind; Create: Boolean): TLayerEffect;
begin
  Result := FFx.FirstOf(K);
  if (Result = nil) and Create then
  begin
    Result := FFx.AddNew(K);
    Result.Enabled := False;
    FCreated.Add(Result);
  end;
end;

function TLayerFxDlg.Cur: TLayerEffect;
begin
  if FCur < 0 then Result := nil else Result := EffectOf(FxPanelOrder[FCur], True);
end;

procedure TLayerFxDlg.ListChange(Sender: TObject);
begin
  if FFilling then Exit;
  FCur := FList.ItemIndex - 1;
  BuildPage;
end;

procedure TLayerFxDlg.ListCheck(Sender: TObject);
var
  I: Integer;
  E: TLayerEffect;
begin
  if FFilling then Exit;
  for I := 0 to FList.Count - 1 do
    if FList.ListItems[I] = Sender then
    begin
      if I = 0 then FFx.Master := FList.ListItems[0].IsChecked
      else
      begin
        E := EffectOf(FxPanelOrder[I - 1], True);
        E.Enabled := FList.ListItems[I].IsChecked;
      end;
      FFx.DropCache;
      Schedule;
      Break;
    end;
end;

procedure TLayerFxDlg.PreviewClick(Sender: TObject);
begin
  Attach(FPreview.IsChecked);
end;

procedure TLayerFxDlg.Schedule;
begin
  FTimer.Enabled := False;
  FTimer.Enabled := True;
end;

procedure TLayerFxDlg.TimerTick(Sender: TObject);
begin
  FTimer.Enabled := False;
  if FPreview.IsChecked then Attach(True);
end;

function TLayerFxDlg.ModeIndex(M: TBlendMode): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to High(FModes) do
    if FModes[I] = M then Exit(I);
end;

function TLayerFxDlg.GetValue(F: TFxField): Double;
var
  E: TLayerEffect;
begin
  Result := 0;
  case F of
    fdFillOp: Exit(Round(FFx.FillOpacity * 100 / 255));
    fdFxScale: Exit(FFx.ScaleFx);
    fdInterior: Exit(Ord(FFx.BlendInterior));
    (* ---- blendopt ---- *)
    fdKnockOpt: Exit(FFx.Knockout);
    fdBlendClips: Exit(Ord(not FFx.ClipsOver));
    fdTransShapes: Exit(Ord(FFx.TransShapes));
    (* ---- end blendopt ---- *)
    fdChan0..fdChan3: Exit(Ord((FFx.ChanOff and (Cardinal(1) shl (Ord(F) - Ord(fdChan0)))) = 0)); (* compose2 *)
    fdGAngle: Exit(FDoc.FxGlobalAngle);
    fdGAlt: Exit(FDoc.FxGlobalAltitude);
  end;
  E := Cur;
  if E = nil then Exit;
  case F of
    fdMode: Result := ModeIndex(E.Mode);
    fdOpacity: Result := E.Opacity;
    fdAngle: Result := E.EffAngle(FDoc);
    fdAltitude: Result := E.EffAltitude(FDoc);
    fdGlobal: Result := Ord(E.UseGlobal);
    fdDistance: Result := E.Distance;
    fdSpread: Result := E.Spread;
    fdSize: Result := E.Size;
    fdNoise: Result := E.Noise;
    fdRange: Result := E.Range;
    fdJitter: Result := E.Jitter;
    fdKnockout: Result := Ord(E.Knockout);
    fdTechnique: Result := E.Technique;
    fdSource: Result := E.Source;
    fdStyle: Result := E.BevelStyle;
    fdDepth: Result := E.Depth;
    fdUp: Result := Ord(not E.Up);
    fdSoften: Result := E.Soften;
    fdHiMode: Result := ModeIndex(E.HiMode);
    fdHiOpacity: Result := E.HiOpacity;
    fdShMode: Result := ModeIndex(E.ShMode);
    fdShOpacity: Result := E.ShOpacity;
    fdInvert: Result := Ord(E.Invert);
    fdGradStyle: Result := E.GradStyle;
    fdReverse: Result := Ord(E.Reverse);
    fdAlign: Result := Ord(E.Align);
    fdScale: Result := E.Scale;
    fdPosition: Result := E.Position;
    fdFill: Result := E.FillType;
    fdUseGradient: Result := Ord(E.UseGradient);
    fdPatAngle: Result := E.PatAngle;
    fdLink: Result := Ord(E.Link);
    (* ---- shapeedit ---- *)
    fdUseShape: Result := Ord(E.UseShape);
    fdUseTexture: Result := Ord(E.UseTexture);
    fdTexScale: Result := E.TexScale;
    fdTexDepth: Result := E.TexDepth;
    fdTexInvert: Result := Ord(E.TexInvert);
    fdTexLink: Result := Ord(E.TexLink);
    (* ---- end shapeedit ---- *)
    fdGlossAA: Result := Ord(E.GlossAA); (* bevel12 *)
  end;
end;

procedure TLayerFxDlg.SetValue(F: TFxField; V: Double);
var
  E: TLayerEffect;
begin
  case F of
    fdFillOp: FFx.FillOpacity := EnsureRange(Round(V * 255 / 100), 0, 255);
    fdFxScale: FFx.ScaleFx := V;
    fdInterior: FFx.BlendInterior := V <> 0;
    (* ---- blendopt ---- *)
    fdKnockOpt: FFx.Knockout := EnsureRange(Round(V), 0, 2);
    fdBlendClips: FFx.ClipsOver := V = 0;
    fdTransShapes: FFx.TransShapes := V <> 0;
    (* ---- end blendopt ---- *)
    (* ---- compose2 ---- checked = the channel blends *)
    fdChan0..fdChan3:
      if V <> 0 then FFx.ChanOff := FFx.ChanOff and not (Cardinal(1) shl (Ord(F) - Ord(fdChan0)))
      else FFx.ChanOff := FFx.ChanOff or (Cardinal(1) shl (Ord(F) - Ord(fdChan0)));
    (* ---- end compose2 ---- *)
    fdGAngle: FDoc.FxGlobalAngle := V;
    fdGAlt: FDoc.FxGlobalAltitude := V;
  else
    begin
      E := Cur;
      if E = nil then Exit;
      case F of
        fdMode: E.Mode := FModes[EnsureRange(Round(V), 0, High(FModes))];
        fdOpacity: E.Opacity := V;
        fdAngle: if E.UseGlobal then FDoc.FxGlobalAngle := V else E.Angle := V;
        fdAltitude: if E.UseGlobal then FDoc.FxGlobalAltitude := V else E.Altitude := V;
        fdGlobal:
          begin
            (* the effect keeps the angle it showed *)
            if V = 0 then
            begin
              E.Angle := E.EffAngle(FDoc);
              E.Altitude := E.EffAltitude(FDoc);
            end;
            E.UseGlobal := V <> 0;
          end;
        fdDistance: E.Distance := V;
        fdSpread: E.Spread := V;
        fdSize: E.Size := V;
        fdNoise: E.Noise := V;
        fdRange: E.Range := V;
        fdJitter: E.Jitter := V;
        fdKnockout: E.Knockout := V <> 0;
        fdTechnique: E.Technique := Round(V);
        fdSource: E.Source := Round(V);
        fdStyle: E.BevelStyle := Round(V);
        fdDepth: E.Depth := V;
        fdUp: E.Up := V = 0;
        fdSoften: E.Soften := V;
        fdHiMode: E.HiMode := FModes[EnsureRange(Round(V), 0, High(FModes))];
        fdHiOpacity: E.HiOpacity := V;
        fdShMode: E.ShMode := FModes[EnsureRange(Round(V), 0, High(FModes))];
        fdShOpacity: E.ShOpacity := V;
        fdInvert: E.Invert := V <> 0;
        fdGradStyle: E.GradStyle := Round(V);
        fdReverse: E.Reverse := V <> 0;
        fdAlign: E.Align := V <> 0;
        fdScale: E.Scale := V;
        fdPosition: E.Position := Round(V);
        fdFill: E.FillType := Round(V);
        fdUseGradient: E.UseGradient := V <> 0;
        fdPatAngle: E.PatAngle := V;
        fdLink: E.Link := V <> 0;
        (* ---- shapeedit ---- *)
        fdUseShape: E.UseShape := V <> 0;
        fdUseTexture: E.UseTexture := V <> 0;
        fdTexScale: E.TexScale := V;
        fdTexDepth: E.TexDepth := V;
        fdTexInvert: E.TexInvert := V <> 0;
        fdTexLink: E.TexLink := V <> 0;
        (* ---- end shapeedit ---- *)
        fdGlossAA: E.GlossAA := V <> 0; (* bevel12 *)
      end;
      (* changing a setting turns the effect on, as in Photoshop *)
      if not E.Enabled then
      begin
        E.Enabled := True;
        UpdateChecks;
      end;
    end;
  end;
  FFx.DropCache;
  Schedule;
end;

function TLayerFxDlg.GetColor(F: TFxField): TPixel;
var
  E: TLayerEffect;
begin
  Result := MakePixel(0, 0, 0);
  E := Cur;
  if E = nil then Exit;
  case F of
    fdColor: Result := E.Color;
    fdHiColor: Result := E.HiColor;
    fdShColor: Result := E.ShColor;
    fdGradA: if Length(E.Gradient.Stops) > 0 then Result := E.Gradient.Stops[0].Color;
    fdGradB: if Length(E.Gradient.Stops) > 0 then Result := E.Gradient.Stops[High(E.Gradient.Stops)].Color;
  end;
end;

procedure TLayerFxDlg.SetColor(F: TFxField; const C: TPixel);
var
  E: TLayerEffect;
  P: TPixel;
begin
  E := Cur;
  if E = nil then Exit;
  P := C;
  P.A := 255;
  case F of
    fdColor: E.Color := P;
    fdHiColor: E.HiColor := P;
    fdShColor: E.ShColor := P;
    fdGradA, fdGradB:
      begin
        if Length(E.Gradient.Stops) < 2 then E.Gradient := FxGradientDefault(P, P);
        E.Gradient.Noise := False;
        if F = fdGradA then E.Gradient.Stops[0].Color := P
        else E.Gradient.Stops[High(E.Gradient.Stops)].Color := P;
        E.Gradient.Name := 'Custom';
      end;
  end;
  if not E.Enabled then
  begin
    E.Enabled := True;
    UpdateChecks;
  end;
  FFx.DropCache;
  Schedule;
end;

{ ---- page rows ---- }

procedure TLayerFxDlg.Header(const AText: string);
var
  L: TLabel;
begin
  L := TLabel.Create(FPage);
  L.Parent := FPage;
  L.SetBounds(0, FY, FPage.Width, 24);
  L.Text := AText;
  L.StyledSettings := L.StyledSettings - [TStyledSetting.Style, TStyledSetting.Size];
  L.TextSettings.Font.Style := [TFontStyle.fsBold];
  L.TextSettings.Font.Size := 14;
  FY := FY + 32;
end;

procedure TLayerFxDlg.AddSlider(const ACaption: string; F: TFxField; AMin, AMax: Double);
var
  L: TLabel;
  T: TTrackBar;
  S: TSpinBox;
  V: Double;
begin
  V := EnsureRange(GetValue(F), AMin, AMax);
  L := TLabel.Create(FPage);
  L.Parent := FPage;
  L.SetBounds(0, FY, LblW, 22);
  L.Text := ACaption;
  T := TTrackBar.Create(FPage);
  T.Parent := FPage;
  T.SetBounds(TrackX, FY + 2, TrackW, 20);
  T.Min := AMin;
  T.Max := AMax;
  T.Value := V;
  T.Tag := Ord(F);
  S := TSpinBox.Create(FPage);
  S.Parent := FPage;
  S.SetBounds(SpinX, FY, SpinW, 24);
  S.Min := AMin;
  S.Max := AMax;
  S.Value := Round(V);
  S.Tag := Ord(F);
  T.TagObject := S;
  S.TagObject := T;
  T.OnChange := TrackChange;
  S.OnChange := SpinChange;
  FY := FY + RowH;
end;

procedure TLayerFxDlg.AddChoice(const ACaption: string; F: TFxField; const Items: array of string);
var
  L: TLabel;
  C: TComboBox;
  I: Integer;
begin
  L := TLabel.Create(FPage);
  L.Parent := FPage;
  L.SetBounds(0, FY, LblW, 22);
  L.Text := ACaption;
  C := TComboBox.Create(FPage);
  C.Parent := FPage;
  C.SetBounds(TrackX, FY, TrackW, 24);
  for I := 0 to High(Items) do C.Items.Add(Items[I]);
  C.ItemIndex := EnsureRange(Round(GetValue(F)), 0, C.Items.Count - 1);
  C.Tag := Ord(F);
  C.OnChange := ComboChange;
  FY := FY + RowH;
end;

procedure TLayerFxDlg.AddModeChoice(const ACaption: string; F: TFxField);
var
  Names: array of string;
  I: Integer;
begin
  SetLength(Names, Length(FModes));
  for I := 0 to High(FModes) do Names[I] := BlendModeName(FModes[I]);
  AddChoice(ACaption, F, Names);
end;

procedure TLayerFxDlg.AddToggle(const ACaption: string; F: TFxField);
var
  C: TCheckBox;
begin
  C := TCheckBox.Create(FPage);
  C.Parent := FPage;
  C.SetBounds(TrackX, FY, TrackW + SpinW, 22);
  C.Text := ACaption;
  C.IsChecked := GetValue(F) <> 0;
  C.Tag := Ord(F);
  C.OnChange := CheckChange;
  FY := FY + RowH;
end;

(* ---- compose2 ---- Advanced Blending's channel checkboxes, on one row *)
procedure TLayerFxDlg.AddChannels;
var
  L: TLabel;
  C: TCheckBox;
  I: Integer;
begin
  L := TLabel.Create(FPage);
  L.Parent := FPage;
  L.SetBounds(0, FY, LblW, 22);
  L.Text := 'Channels';
  for I := 0 to DocChanCount(FDoc) - 1 do
  begin
    C := TCheckBox.Create(FPage);
    C.Parent := FPage;
    C.SetBounds(TrackX + I * 52, FY, 50, 22);
    C.Text := DocChanName(FDoc, I);
    C.IsChecked := GetValue(TFxField(Ord(fdChan0) + I)) <> 0;
    C.Tag := Ord(fdChan0) + I;
    C.OnChange := CheckChange;
  end;
  FY := FY + RowH;
end;
(* ---- end compose2 ---- *)

procedure TLayerFxDlg.AddColor(const ACaption: string; F: TFxField);
var
  L: TLabel;
  R: TRectangle;
begin
  L := TLabel.Create(FPage);
  L.Parent := FPage;
  L.SetBounds(0, FY, LblW, 22);
  L.Text := ACaption;
  R := TRectangle.Create(FPage);
  R.Parent := FPage;
  R.SetBounds(TrackX, FY, 60, 22);
  R.Fill.Color := PixelToAlphaColor(GetColor(F));
  R.Stroke.Color := TAlphaColors.Gray;
  R.Cursor := crHandPoint;
  R.HitTest := True;
  R.Tag := Ord(F);
  R.OnClick := ColorClick;
  FY := FY + RowH;
end;

procedure TLayerFxDlg.AddPatternRow;
var
  L: TLabel;
  B: TButton;
  E: TLayerEffect;
begin
  E := Cur;
  L := TLabel.Create(FPage);
  L.Parent := FPage;
  L.SetBounds(0, FY, LblW, 22);
  L.Text := 'Pattern';
  L := TLabel.Create(FPage);
  L.Parent := FPage;
  L.SetBounds(TrackX, FY, TrackW, 22);
  if (E <> nil) and (E.Pattern <> nil) then
  begin
    if E.PatternName <> '' then L.Text := E.PatternName
    else L.Text := Format('%d x %d', [E.Pattern.Width, E.Pattern.Height]);
  end
  else
    L.Text := 'none';
  B := TButton.Create(FPage);
  B.Parent := FPage;
  B.SetBounds(SpinX - 60, FY - 2, SpinW + 60, 26);
  B.Text := 'From Selection';
  B.OnClick := PatternClick;
  FY := FY + RowH;
end;

procedure TLayerFxDlg.BuildPage;
var
  E: TLayerEffect;
begin
  FFilling := True;
  try
    FPage.DeleteChildren;
    FTexLabel := nil; (* shapeedit *)
    FY := 0;
    if FCur < 0 then
    begin
      Header('Blending Options');
      AddSlider('Fill opacity (%)', fdFillOp, 0, 100);
      AddSlider('Scale effects (%)', fdFxScale, 1, 1000);
      AddToggle('Blend interior effects as group', fdInterior);
      (* ---- blendopt ---- Advanced Blending (ImgBlendOpts) *)
      AddChoice('Knockout', fdKnockOpt, ['None', 'Shallow', 'Deep']);
      AddToggle('Blend clipped layers as group', fdBlendClips);
      AddToggle('Transparency shapes layer', fdTransShapes);
      (* ---- end blendopt ---- *)
      AddChannels; (* compose2 *)
      Header('Global Light');
      AddSlider('Angle', fdGAngle, -180, 180);
      AddSlider('Altitude', fdGAlt, 0, 90);
      Exit;
    end;
    E := Cur;
    Header(FxKindNames[E.Kind]);
    case E.Kind of
      fxDropShadow, fxInnerShadow:
        begin
          AddModeChoice('Blend mode', fdMode);
          AddColor('Colour', fdColor);
          AddSlider('Opacity (%)', fdOpacity, 0, 100);
          AddSlider('Angle', fdAngle, -180, 180);
          AddToggle('Use global light', fdGlobal);
          AddSlider('Distance (px)', fdDistance, 0, 1000);
          if E.Kind = fxDropShadow then AddSlider('Spread (%)', fdSpread, 0, 100)
          else AddSlider('Choke (%)', fdSpread, 0, 100);
          AddSlider('Size (px)', fdSize, 0, 250);
          AddSlider('Noise (%)', fdNoise, 0, 100);
          if E.Kind = fxDropShadow then AddToggle('Layer knocks out drop shadow', fdKnockout);
          AddContourRow('Contour', False); (* shapeedit *)
        end;
      fxOuterGlow, fxInnerGlow:
        begin
          AddModeChoice('Blend mode', fdMode);
          AddSlider('Opacity (%)', fdOpacity, 0, 100);
          AddSlider('Noise (%)', fdNoise, 0, 100);
          AddColor('Colour', fdColor);
          AddToggle('Use a gradient', fdUseGradient);
          AddGradientRow('Gradient'); (* shapeedit *)
          AddChoice('Technique', fdTechnique, ['Softer', 'Precise']);
          if E.Kind = fxInnerGlow then
          begin
            AddChoice('Source', fdSource, ['Edge', 'Center']);
            AddSlider('Choke (%)', fdSpread, 0, 100);
          end
          else
            AddSlider('Spread (%)', fdSpread, 0, 100);
          AddSlider('Size (px)', fdSize, 0, 250);
          AddSlider('Range (%)', fdRange, 1, 100);
          AddSlider('Jitter (%)', fdJitter, 0, 100);
          AddContourRow('Contour', False); (* shapeedit *)
        end;
      fxBevel:
        begin
          AddChoice('Style', fdStyle, ['Outer Bevel', 'Inner Bevel', 'Emboss', 'Pillow Emboss', 'Stroke Emboss']);
          AddChoice('Technique', fdTechnique, ['Smooth', 'Chisel Hard', 'Chisel Soft']);
          AddSlider('Depth (%)', fdDepth, 1, 1000);
          AddChoice('Direction', fdUp, ['Up', 'Down']);
          AddSlider('Size (px)', fdSize, 0, 250);
          AddSlider('Soften (px)', fdSoften, 0, 16);
          AddSlider('Angle', fdAngle, -180, 180);
          AddSlider('Altitude', fdAltitude, 0, 90);
          AddToggle('Use global light', fdGlobal);
          AddModeChoice('Highlight mode', fdHiMode);
          AddColor('Highlight colour', fdHiColor);
          AddSlider('Highlight opacity (%)', fdHiOpacity, 0, 100);
          AddModeChoice('Shadow mode', fdShMode);
          AddColor('Shadow colour', fdShColor);
          AddSlider('Shadow opacity (%)', fdShOpacity, 0, 100);
          (* ---- shapeedit ---- gloss contour, the bevel's contour, texture *)
          AddContourRow('Gloss contour', True);
          AddToggle('Anti-aliased gloss', fdGlossAA); (* bevel12 *)
          Header('Contour');
          AddToggle('Use the contour', fdUseShape);
          AddContourRow('Contour', False);
          AddSlider('Range (%)', fdRange, 1, 100);
          Header('Texture');
          AddToggle('Use the texture', fdUseTexture);
          AddTextureRow;
          AddSlider('Scale (%)', fdTexScale, 1, 1000);
          AddSlider('Depth (%)', fdTexDepth, -1000, 1000);
          AddToggle('Invert', fdTexInvert);
          AddToggle('Link with layer', fdTexLink);
          (* ---- end shapeedit ---- *)
        end;
      fxSatin:
        begin
          AddModeChoice('Blend mode', fdMode);
          AddColor('Colour', fdColor);
          AddSlider('Opacity (%)', fdOpacity, 0, 100);
          AddSlider('Angle', fdAngle, -180, 180);
          AddSlider('Distance (px)', fdDistance, 1, 250);
          AddSlider('Size (px)', fdSize, 0, 250);
          AddToggle('Invert', fdInvert);
          AddContourRow('Contour', False); (* shapeedit *)
        end;
      fxColorOverlay:
        begin
          AddModeChoice('Blend mode', fdMode);
          AddColor('Colour', fdColor);
          AddSlider('Opacity (%)', fdOpacity, 0, 100);
        end;
      fxGradientOverlay:
        begin
          AddModeChoice('Blend mode', fdMode);
          AddSlider('Opacity (%)', fdOpacity, 0, 100);
          AddGradientRow('Gradient'); (* shapeedit *)
          AddToggle('Reverse', fdReverse);
          AddChoice('Style', fdGradStyle, ['Linear', 'Radial', 'Angle', 'Reflected', 'Diamond']);
          AddToggle('Align with layer', fdAlign);
          AddSlider('Angle', fdAngle, -180, 180);
          AddSlider('Scale (%)', fdScale, 10, 150);
        end;
      fxPatternOverlay:
        begin
          AddModeChoice('Blend mode', fdMode);
          AddSlider('Opacity (%)', fdOpacity, 0, 100);
          AddPatternRow;
          AddSlider('Angle', fdPatAngle, -180, 180);
          AddSlider('Scale (%)', fdScale, 1, 1000);
          AddToggle('Link with layer', fdLink);
        end;
      fxStroke:
        begin
          AddSlider('Size (px)', fdSize, 1, 250);
          AddChoice('Position', fdPosition, ['Outside', 'Inside', 'Center']);
          AddModeChoice('Blend mode', fdMode);
          AddSlider('Opacity (%)', fdOpacity, 0, 100);
          AddChoice('Fill type', fdFill, ['Color', 'Gradient', 'Pattern']);
          AddColor('Colour', fdColor);
          AddGradientRow('Gradient'); (* shapeedit *)
          AddChoice('Gradient style', fdGradStyle, ['Linear', 'Radial', 'Angle', 'Reflected', 'Shape Burst']);
          AddSlider('Gradient angle', fdAngle, -180, 180);
          AddPatternRow;
          AddSlider('Scale (%)', fdScale, 1, 1000);
        end;
    end;
  finally
    FPage.Height := FY + 10; (* shapeedit: the scroll box's extent *)
    FFilling := False;
  end;
end;

{ ---- shapeedit: contours, gradients, the bevel's texture ---- }

procedure TLayerFxDlg.Touched(E: TLayerEffect);
begin
  if not E.Enabled then
  begin
    E.Enabled := True;
    UpdateChecks;
  end;
  FFx.DropCache;
  Schedule;
end;

(* ticks a toggle of the page without rebuilding it (its sender may be
   the control being dragged) *)
procedure TLayerFxDlg.SetToggle(F: TFxField; V: Boolean);
var
  I: Integer;
  Was: Boolean;
begin
  Was := FFilling;
  FFilling := True;
  try
    for I := 0 to FPage.ChildrenCount - 1 do
      if (FPage.Children[I] is TCheckBox) and (TCheckBox(FPage.Children[I]).Tag = Ord(F)) then
        TCheckBox(FPage.Children[I]).IsChecked := V;
  finally
    FFilling := Was;
  end;
end;

procedure TLayerFxDlg.AddContourRow(const ACaption: string; Gloss: Boolean);
var
  L: TLabel;
  C: TFPContourEdit;
  E: TLayerEffect;
begin
  E := Cur;
  L := TLabel.Create(FPage);
  L.Parent := FPage;
  L.SetBounds(0, FY, LblW, 22);
  L.Text := ACaption;
  C := TFPContourEdit.Create(FPage);
  C.Parent := FPage;
  C.Position.X := TrackX;
  C.Position.Y := FY;
  if Gloss then C.Contour := E.Gloss else C.Contour := E.Contour;
  C.Tag := Ord(Gloss);
  C.OnChange := ContourChange;
  FY := FY + C.Height + 8;
end;

procedure TLayerFxDlg.ContourChange(Sender: TObject);
var
  E: TLayerEffect;
  C: TFPContourEdit;
begin
  if FFilling then Exit;
  E := Cur;
  if E = nil then Exit;
  C := TFPContourEdit(Sender);
  if C.Tag = 1 then E.Gloss := C.Contour
  else
  begin
    E.Contour := C.Contour;
    (* a bevel's contour is drawn once it is switched on *)
    if (E.Kind = fxBevel) and not FxContourIsLinear(E.Contour) and not E.UseShape then
    begin
      E.UseShape := True;
      SetToggle(fdUseShape, True);
    end;
  end;
  Touched(E);
end;

procedure TLayerFxDlg.AddGradientRow(const ACaption: string);
var
  L: TLabel;
  G: TFPGradientEdit;
  E: TLayerEffect;
begin
  E := Cur;
  L := TLabel.Create(FPage);
  L.Parent := FPage;
  L.SetBounds(0, FY + 14, LblW, 22);
  L.Text := ACaption;
  G := TFPGradientEdit.Create(FPage);
  G.Parent := FPage;
  G.Position.X := TrackX;
  G.Position.Y := FY;
  G.Method := E.Method;
  G.Gradient := E.Gradient;
  G.OnChange := GradientChange;
  FY := FY + G.Height + 6;
end;

procedure TLayerFxDlg.GradientChange(Sender: TObject);
var
  E: TLayerEffect;
begin
  if FFilling then Exit;
  E := Cur;
  if E = nil then Exit;
  E.Gradient := CopyGradient(TFPGradientEdit(Sender).Gradient);
  E.Gradient.Noise := False;
  if E.Kind in [fxOuterGlow, fxInnerGlow] then E.UseGradient := True;
  if E.Kind = fxStroke then E.FillType := 1;
  Touched(E);
end;

procedure TLayerFxDlg.AddTextureRow;
var
  L: TLabel;
  B: TButton;
  E: TLayerEffect;
begin
  E := Cur;
  L := TLabel.Create(FPage);
  L.Parent := FPage;
  L.SetBounds(0, FY, LblW, 22);
  L.Text := 'Pattern';
  L := TLabel.Create(FPage);
  L.Parent := FPage;
  L.SetBounds(TrackX, FY, TrackW, 22);
  FTexLabel := L;
  if (E <> nil) and (E.TexPattern <> nil) then
  begin
    if E.TexPatternName <> '' then L.Text := E.TexPatternName
    else L.Text := Format('%d x %d', [E.TexPattern.Width, E.TexPattern.Height]);
  end
  else
    L.Text := 'none';
  B := TButton.Create(FPage);
  B.Parent := FPage;
  B.SetBounds(SpinX - 60, FY - 2, SpinW + 60, 26);
  B.Text := 'From Selection';
  B.OnClick := TextureClick;
  FY := FY + RowH;
end;

(* the texture: the active object's pixels inside the selection (or all of
   them), at most 512 pixels a side *)
procedure TLayerFxDlg.TextureClick(Sender: TObject);
var
  E: TLayerEffect;
  R: TIntRect;
  P: TRaster;
begin
  E := Cur;
  if (E = nil) or (FObj.Raster = nil) then Exit;
  if FDoc.HasSelection then R := FDoc.Mask.Bounds else R := FObj.DocRect;
  R := IntersectIntRect(R, FObj.DocRect);
  if RectIsEmpty(R) then Exit;
  if RectWidth(R) > 512 then R.Right := R.Left + 512;
  if RectHeight(R) > 512 then R.Bottom := R.Top + 512;
  P := TRaster.Create(RectWidth(R), RectHeight(R));
  P.CopyRect(FObj.Raster, IntRect(R.Left - FObj.Left, R.Top - FObj.Top, R.Right - FObj.Left,
    R.Bottom - FObj.Top), 0, 0);
  E.TexPattern.Free;
  E.TexPattern := P;
  E.TexPatternId := NewPatternId;
  E.TexPatternName := 'From ' + FObj.Name;
  E.UseTexture := True;
  SetToggle(fdUseTexture, True);
  if FTexLabel <> nil then FTexLabel.Text := E.TexPatternName;
  Touched(E);
end;

{ ---- events ---- }

procedure TLayerFxDlg.TrackChange(Sender: TObject);
var
  T: TTrackBar;
begin
  if FFilling then Exit;
  T := TTrackBar(Sender);
  FFilling := True;
  try
    if T.TagObject is TSpinBox then TSpinBox(T.TagObject).Value := Round(T.Value);
  finally
    FFilling := False;
  end;
  SetValue(TFxField(T.Tag), Round(T.Value));
end;

procedure TLayerFxDlg.SpinChange(Sender: TObject);
var
  S: TSpinBox;
begin
  if FFilling then Exit;
  S := TSpinBox(Sender);
  FFilling := True;
  try
    if S.TagObject is TTrackBar then TTrackBar(S.TagObject).Value := S.Value;
  finally
    FFilling := False;
  end;
  SetValue(TFxField(S.Tag), S.Value);
end;

procedure TLayerFxDlg.ComboChange(Sender: TObject);
begin
  if FFilling then Exit;
  SetValue(TFxField(TComboBox(Sender).Tag), TComboBox(Sender).ItemIndex);
end;

procedure TLayerFxDlg.CheckChange(Sender: TObject);
begin
  if FFilling then Exit;
  SetValue(TFxField(TCheckBox(Sender).Tag), Ord(TCheckBox(Sender).IsChecked));
end;

procedure TLayerFxDlg.ColorClick(Sender: TObject);
var
  C: TPixel;
  F: TFxField;
begin
  F := TFxField(TRectangle(Sender).Tag);
  C := GetColor(F);
  if not DlgPickColor(C) then Exit;
  TRectangle(Sender).Fill.Color := PixelToAlphaColor(C);
  SetColor(F, C);
end;

(* the pattern: the active object's pixels inside the selection (or all of
   them), at most 512 pixels a side *)
procedure TLayerFxDlg.PatternClick(Sender: TObject);
var
  E: TLayerEffect;
  R: TIntRect;
  P: TRaster;
begin
  E := Cur;
  if (E = nil) or (FObj.Raster = nil) then Exit;
  if FDoc.HasSelection then R := FDoc.Mask.Bounds else R := FObj.DocRect;
  R := IntersectIntRect(R, FObj.DocRect);
  if RectIsEmpty(R) then Exit;
  if RectWidth(R) > 512 then R.Right := R.Left + 512;
  if RectHeight(R) > 512 then R.Bottom := R.Top + 512;
  P := TRaster.Create(RectWidth(R), RectHeight(R));
  P.CopyRect(FObj.Raster, IntRect(R.Left - FObj.Left, R.Top - FObj.Top, R.Right - FObj.Left,
    R.Bottom - FObj.Top), 0, 0);
  E.Pattern.Free;
  E.Pattern := P;
  E.PatternId := NewPatternId; (* shapeedit: PSD files find patterns by id *)
  E.PatternName := 'From ' + FObj.Name;
  if E.Kind = fxStroke then E.FillType := 2;
  E.Enabled := True;
  UpdateChecks;
  FFx.DropCache;
  Schedule;
  TButton(Sender).Text := 'Set';
end;

function TLayerFxDlg.ResultJson: string;
var
  I: Integer;
begin
  (* effects added here and never turned on are dropped *)
  for I := FFx.Count - 1 downto 0 do
    if (FCreated.IndexOf(FFx[I]) >= 0) and not FFx[I].Enabled then FFx.Delete(I);
  if (FFx.Count = 0) and (FFx.FillOpacity >= 255) and
    (FFx.Knockout = 0) and not FFx.ClipsOver and FFx.TransShapes and (FFx.ChanOff = 0) then Result := '' (* blendopt; compose2: ChanOff *)
  else Result := LayerFxToJson(FFx, False);
end;

{ ---- commands ---- }

function RunFx(Host: TFPHost; const Json: string; const UndoName: string; WithLight: Boolean;
  Angle, Alt: Double): Boolean;
var
  P: TMacroParams;
begin
  P := TMacroParams.Create;
  try
    P.SetStr('fx', Json);
    if WithLight then
    begin
      P.SetFloat('global-angle', Angle);
      P.SetFloat('global-altitude', Alt);
    end;
    Result := Host.RunCommand('object.layer-fx', P, UndoName);
  finally
    P.Free;
  end;
end;

function CanHaveFx(Host: TFPHost): Boolean;
var
  O: TImgObject;
begin
  Result := False;
  if Host.Doc = nil then Exit;
  O := Host.Doc.ActiveLayer;
  if O = nil then Exit;
  if O.IsAdjustment and not O.IsGroup then
  begin
    Host.SetStatus('An adjustment object cannot have layer effects');
    Exit;
  end;
  Result := True;
end;

function LayerFxDialog(Host: TFPHost): Boolean;
var
  Dlg: TLayerFxDlg;
  Json: string;
  Angle, Alt: Double;
  Ok: Boolean;
begin
  Result := False;
  if not CanHaveFx(Host) then Exit;
  Dlg := TLayerFxDlg.CreateFor(Host);
  try
    try
      Ok := Dlg.Execute;
      Json := Dlg.ResultJson;
      Angle := Host.Doc.FxGlobalAngle;
      Alt := Host.Doc.FxGlobalAltitude;
    finally
      (* the document gets its own effects back; the command applies the new ones *)
      Dlg.FObj.LayerFx := Dlg.FOrig;
      Host.Doc.FxGlobalAngle := Dlg.FOrigAngle;
      Host.Doc.FxGlobalAltitude := Dlg.FOrigAlt;
    end;
    if Ok then
    begin
      if Json = '' then Result := Host.RunCommand('object.clear-fx', nil, 'Clear Layer Effects')
      else Result := RunFx(Host, Json, 'Layer Effects', True, Angle, Alt);
    end
    else
      Host.DocChanged;
  finally
    Dlg.Free;
  end;
end;

procedure LayerFxCopy(Host: TFPHost);
begin
  if (Host.Doc = nil) or (Host.Doc.ActiveLayer = nil) then Exit;
  if ObjFx(Host.Doc.ActiveLayer) = nil then
  begin
    Host.SetStatus('The active object has no layer effects');
    Exit;
  end;
  GFxClip := ObjectFxJson(Host.Doc.ActiveLayer);
  Host.SetStatus('Layer effects copied');
end;

procedure LayerFxPaste(Host: TFPHost);
begin
  if GFxClip = '' then
  begin
    Host.SetStatus('No layer effects were copied');
    Exit;
  end;
  if CanHaveFx(Host) then RunFx(Host, GFxClip, 'Paste Layer Effects', False, 0, 0);
end;

procedure LayerFxClear(Host: TFPHost);
begin
  if not CanHaveFx(Host) then Exit;
  if ObjFx(Host.Doc.ActiveLayer) = nil then Exit;
  Host.RunCommand('object.clear-fx', nil, 'Clear Layer Effects');
end;

function LayerFxCanPaste: Boolean;
begin
  Result := GFxClip <> '';
end;

{ ---- the row menu ---- }

type
  TFxMenuSink = class(TComponent)
  public
    Host: TFPHost;
    Menu: TPopupMenu;
    ItemDlg, ItemCopy, ItemPaste, ItemClear: TMenuItem;
    procedure DlgClick(Sender: TObject);
    procedure CopyClick(Sender: TObject);
    procedure PasteClick(Sender: TObject);
    procedure ClearClick(Sender: TObject);
    (* ---- shapeedit ---- *)
    procedure ShapeClick(Sender: TObject);
  public
    ItemShape: TMenuItem;
    (* ---- end shapeedit ---- *)
  end;

var
  GSink: TFxMenuSink = nil;

procedure TFxMenuSink.DlgClick(Sender: TObject);
begin
  LayerFxDialog(Host);
end;

procedure TFxMenuSink.CopyClick(Sender: TObject);
begin
  LayerFxCopy(Host);
end;

procedure TFxMenuSink.PasteClick(Sender: TObject);
begin
  LayerFxPaste(Host);
end;

procedure TFxMenuSink.ClearClick(Sender: TObject);
begin
  LayerFxClear(Host);
end;

(* ---- shapeedit ---- *)
procedure TFxMenuSink.ShapeClick(Sender: TObject);
begin
  ShapePropertiesDialog(Host);
end;
(* ---- end shapeedit ---- *)

function SinkItem(const AText: string; Handler: TNotifyEvent): TMenuItem;
begin
  Result := TMenuItem.Create(GSink.Menu);
  Result.Text := AText;
  Result.OnClick := Handler;
  GSink.Menu.AddObject(Result);
end;

procedure PopupLayerFxMenu(Host: TFPHost; Obj: TImgObject; const ScreenPt: TPointF);
var
  HasFx: Boolean;
  I: Integer;
begin
  if Host.Doc = nil then Exit;
  for I := 0 to Host.Doc.Count - 1 do
    if Host.Doc[I] = Obj then
    begin
      if Host.Doc.ActiveIndex <> I then
      begin
        Host.Doc.ActiveIndex := I;
        Host.DocChanged;
      end;
      Break;
    end;
  if GSink = nil then
  begin
    GSink := TFxMenuSink.Create(nil);
    GSink.Menu := TPopupMenu.Create(GSink);
    GSink.ItemDlg := SinkItem('Layer Effects...', GSink.DlgClick);
    GSink.ItemCopy := SinkItem('Copy Effects', GSink.CopyClick);
    GSink.ItemPaste := SinkItem('Paste Effects', GSink.PasteClick);
    GSink.ItemClear := SinkItem('Clear Effects', GSink.ClearClick);
    (* ---- shapeedit ---- *)
    SinkItem('-', nil);
    GSink.ItemShape := SinkItem('Shape Properties...', GSink.ShapeClick);
    (* ---- end shapeedit ---- *)
  end;
  GSink.Host := Host;
  GSink.Menu.Parent := Host.MainForm;
  HasFx := (Host.Doc.ActiveLayer <> nil) and (ObjFx(Host.Doc.ActiveLayer) <> nil);
  GSink.ItemCopy.Enabled := HasFx;
  GSink.ItemClear.Enabled := HasFx;
  GSink.ItemPaste.Enabled := GFxClip <> '';
  GSink.ItemShape.Enabled := ShapePropertiesAvailable(Host); (* shapeedit *)
  GSink.Menu.Popup(ScreenPt.X, ScreenPt.Y);
end;

initialization

finalization
  FreeAndNil(GSink);
end.
