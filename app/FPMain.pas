unit FPMain;

(*
  FMXPaint - main window.
  Menu, toolbox, property bar, colour swatches, image tabs, Objects
  palette, Undo History and status bar. Built entirely in code.
*)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  System.IOUtils, System.IniFiles, System.Generics.Collections,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.StdCtrls, FMX.Menus,
  FMX.ListBox, FMX.Layouts, FMX.Edit, FMX.SpinBox, FMX.Colors, FMX.Objects,
  FMX.TabControl, FMX.Dialogs, FMX.DialogService, FMX.Platform, FMX.Surfaces,
  FMX.Memo, FMX.Clipboard,
  System.Generics.Defaults, FMX.TextLayout, (* ui20: thumbnail cache comparer, tab header width *)
  ImgCore, ImgFilters, ImgMask, ImgPaint, ImgUndo, ImgFile, ImgGif, ImgTransform,
  ImgBrushPresets, ImgChannels, ImgWebP, ImgAvif, FPBridge, FPCanvas, FPTools, FPDialogs, FPBrushPanel, FPPlugins,
  ImgMacro, FPMacro,
  ImgGuides, FPGuides,
  ImgIcc, FPColour,
  ImgHiBit, FPHiBit, (* hibit *)
  FPMixing; (* layers: Lab mixing, text gamma *)

type
  TDocTab = class
  public
    Doc: TImgDocument;
    Undo: TUndoStack;
    View: TFPView;
    Tab: TTabItem;
    Title: string;
    KnownW, KnownH: Integer; (* size the view last fitted; a feature module may resize the doc *)
    destructor Destroy; override;
  end;

  (* ---- ui20 ---- an image tab's header with a close button at its right
     end: a click on the x (or a middle click anywhere on the header) asks
     OnCloseRequest to close the tab, without activating it first *)
  TDocTabItem = class(TTabItem)
  private
    FHot, FDown: Boolean;
    FTextObj: TControl;
    FOnCloseRequest: TNotifyEvent;
    function CloseRect: TRectF;
    procedure RequestClose;
    procedure FitWidth;
  protected
    function GetDefaultStyleLookupName: string; override;
    procedure ApplyStyle; override;
    procedure FreeStyle; override;
    procedure DoTextChanged; override;
    procedure AfterPaint; override;
    procedure MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Single); override;
    procedure MouseMove(Shift: TShiftState; X, Y: Single); override;
    procedure MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Single); override;
    procedure DoMouseLeave; override;
  public
    constructor Create(AOwner: TComponent); override;
    property OnCloseRequest: TNotifyEvent read FOnCloseRequest write FOnCloseRequest;
  end;
  (* ---- end ui20 ---- *)

  (* what a command needs before its menu item / button is enabled *)
  TCmdNeed = (cnDoc, cnSelection, cnMergeDown, cnTwoObjects, cnForward, cnBackward,
    cnTransform, cnRevert, cnRepeat);

  TCmdState = record
    Ctl: TControl;
    Need: TCmdNeed;
  end;

  (* cached Objects-palette thumbnail of one object (keyed by instance) *)
  TThumbCache = class
  public
    Bmp: TBitmap;
    Hash: Cardinal;
    constructor Create;
    destructor Destroy; override;
  end;

  (* one row of the Objects palette *)
  TObjRow = record
    Obj: TImgObject;
    Item: TListBoxItem;
    Img: TImage;
    NameLbl, InfoLbl: TLabel;
    Eye, Lock: TCheckBox;
    Shown: Cardinal;     (* hash of the bitmap the row shows *)
    HasShown: Boolean;
    (* ---- layers: group disclosure, clip arrow, layer-mask thumbnail ---- *)
    Disclose: TPath;
    MaskBox: TRectangle;
    MaskImg: TImage;
    MaskShown: Cardinal;
    HasMaskShown: Boolean;
    SelMark: TRectangle;   (* one of several selected rows *)
    (* ---- end layers ---- *)
  end;

  (* a menu item made from a command registered through FPPlugins *)
  TPlugItem = record
    Item: TMenuItem;
    Need: TFPNeed;
  end;

  TMainForm = class(TForm)
  private
    (* feature modules (FPPlugins): host, menu items, right-panel tabs *)
    FHost: TFPHost;
    FPlugItems: array of TPlugItem;
    FPanelTabs: array of TTabItem;
    FPanelCtls: array of TControl;
    FPanelDirty: array of Boolean;
    FPanelItems: array of TMenuItem;
    FPanelOn: TStringList;     (* Name=0/1 from settings.ini, read before the menu exists *)
    FNeedPanels: Boolean;
    FMenu: TMainMenu;
    FHandlers: array of TNotifyEvent;
    FPropBar: TRectangle;
    FPropX: Single;
    FPropVal: array[0..40] of TLabel;
    FSizeTrack: TTrackBar;
    FToolPanel: TRectangle;
    FToolScroll: TVertScrollBox; (* layout21: the toolbox's content, scrolls on short windows *)
    FToolContentH: Single;       (* layout21 *)
    FToolBtns: array[TFPTool] of TSpeedButton;
    FPrimarySw, FSecondarySw: TRectangle;
    FComboColor: TComboColorBox;
    FRightPanel: TRectangle;
    FSplitter: TSplitter;
    FObjPanel: TLayout;
    FObjList: TListBox;
    FObjOpacity: TTrackBar;
    FObjOpacityLbl: TLabel;
    (* ---- blendopt ---- the Fill slider: previews while dragged, runs
       object.fill-opacity once released *)
    FObjFill: TTrackBar;
    FObjFillLbl: TLabel;
    FFillDragObj: TImgObject;
    FFillDragOrig: Byte;
    (* ---- end blendopt ---- *)
    FObjBlend: TComboBox;
    FHistList: TListBox;
    FBottomTabs: TTabControl;
    FHistTab, FBrushTab: TTabItem;
    FBrushPanel: TBrushPanel;
    FBrushItem: TMenuItem;
    (* Objects palette thumbnails *)
    FThumbSize: Integer;
    FThumbs: TObjectDictionary<TImgObject, TThumbCache>;
    FObjRows: array of TObjRow;
    FObjKey: string;
    FLastThumb: Cardinal;
    FThumbItems: array[0..2] of TMenuItem;
    FMaskRow: TRectangle;
    FMaskImg: TImage;
    FMaskInfo: TLabel;
    FMaskTxt: TLayout;
    FMaskHash: Cardinal;
    FMaskShown: Boolean;
    (* drag to reorder Objects-palette rows (list index, top object first) *)
    FRowPress: Integer;        (* row pressed with the left button, -1 = none *)
    FRowPressAt: TPointF;      (* where, in absolute coordinates *)
    FRowGrabY: Single;         (* pointer offset inside the pressed row *)
    FRowDragging: Boolean;
    FRowGap: Integer;          (* insertion gap 0..rows, -1 = outside the list *)
    FRowLastAbs: TPointF;
    FRowCapture: TControl;
    FRowLine: TRectangle;
    FRowGhost: TImage;
    FRowScroll: TTimer;
    FRowSettle: Boolean;       (* dropped: the list's own reselection is ignored until the next press *)
    (* ---- layers ---- *)
    FBlendMap: array of TBlendMode;  (* merge-mode combo item -> mode *)
    FBlendForGroup: Boolean;         (* the combo lists Pass Through *)
    FMaskViewItem, FMaskEditItem: TMenuItem;
    FSelObjs: TList<TImgObject>;     (* rows selected with Ctrl / Shift besides the active one *)
    FSelDoc: TImgDocument;           (* the document FSelObjs belongs to *)
    FClipLine: TRectangle;           (* Alt-hover: the line a click would clip across *)
    FClipGapRow: Integer;            (* that line is above this row, -1 = none *)
    FRowClickKeep: Boolean;          (* the list's reselection after this click is ignored *)
    FListPrevActive: TImgObject;     (* active object before the list's last reselection *)
    FListPrevTick: Cardinal;         (* when that reselection happened *)
    FRowDownTick: Cardinal;          (* the last row press, to drop its echo from the list *)
    FRowDownRow: Integer;
    (* ---- end layers ---- *)
    (* a shortcut was handled from a bare key code: skip its character twin *)
    FKeyTwin: Boolean;
    FShowBrushes: Boolean;
    FTabs: TTabControl;
    FStatus: TStatusBar;
    FLblSize, FLblZoom, FLblPos, FLblColor, FLblMem, FLblMsg: TLabel;
    FColorDot: TRectangle;
    FProgress: TProgressBar;
    FDocs: TObjectList<TDocTab>;
    FTools: TToolController;
    FUiTimer: TTimer;
    FNeedObj, FNeedHist, FNeedStatus: Boolean;
    FFillingObj, FFillingHist, FFillingProp: Boolean;
    FOpacitySession: TImgObject;
    FBusy: Boolean;
    FLastProgress: Integer;
    FUntitled: Integer;
    FRecent: TStringList;
    FRecentMenu: TMenuItem;
    FUndoItem, FRedoItem: TMenuItem;
    FGridItem, FObjPalItem, FHistItem, FHistItem2: TMenuItem;
    (* --- colour management --- *)
    FMonitorItem: TMenuItem;
    FColourParams: TColourProfileParams;   (* last Assign / Convert choice *)
    (* --- end colour management --- *)
    FLastFilter: Integer;
    FLastParams: TSingleArray;
    FLastColor: TPixel;
    FBgKind, FNewW, FNewH: Integer;
    FCmds: array of TCmdState;
    FWebPQuality: Integer;
    FAvifQuality: Integer;
    FNeedCmds: Boolean;
    FXformQuality: TResampleQuality;
    (* ---- rulers, guides and grid (guides workstream) ---- *)
    FRulerItem, FGuideShowItem, FGuideLockItem, FGuideSnapItem, FGridSnapItem: TMenuItem;
    FEditKeySC: TShortCut;     (* last editing key typed into a text field ... *)
    FEditKeyTick: Cardinal;    (* ... and when (menu shortcuts run after KeyDown) *)
    procedure SyncGuideMenu;
    procedure GuidePrefsApply;
    procedure ViewGuideEdit(Sender: TObject; const Desc: string);
    procedure ViewGuidesChanged(Sender: TObject);
    procedure ViewRulerMenu(Sender: TObject; Button: TMouseButton; Shift: TShiftState; const S: TPointF);
    procedure ViewGuideStatus(Sender: TObject; const Desc: string);
    procedure RulerUnitsChanged(Sender: TObject);
    procedure MarqueeOptionsChanged(Sender: TObject);
    procedure CmdRulers(Sender: TObject);
    procedure CmdShowGuides(Sender: TObject);
    procedure CmdLockGuides(Sender: TObject);
    procedure CmdSnapToGuides(Sender: TObject);
    procedure CmdSnapToGrid(Sender: TObject);
    procedure CmdNewGuide(Sender: TObject);
    procedure CmdClearGuides(Sender: TObject);
    procedure CmdGuideSettings(Sender: TObject);
    (* ---- end rulers, guides and grid ---- *)
    (* construction *)
    procedure BuildMenu;
    procedure BuildToolbox;
    procedure BuildPropBar;
    procedure BuildRightPanel;
    procedure BuildStatusBar;
    (* ---- layout21: the toolbox scrolls, the status bar fits its width ---- *)
    procedure ToolPanelResize(Sender: TObject);
    procedure StatusResize(Sender: TObject);
    (* ---- end layout21 ---- *)
    function AddMenu(Parent: TFmxObject; const ACaption: string; Handler: TNotifyEvent;
      AShortCut: TShortCut = 0): TMenuItem;
    procedure MenuDispatch(Sender: TObject);
    function Need(C: TControl; ANeed: TCmdNeed): TControl;
    function NeedItem(It: TMenuItem; ANeed: TCmdNeed): TMenuItem;
    procedure UpdateCommandStates;
    (* feature modules *)
    procedure AddPluginItems(Parent: TMenuItem; const MenuName: string);
    procedure AddPluginTopMenus;
    procedure PluginDispatch(Sender: TObject);
    procedure BuildPluginPanels;
    procedure EnsurePanel(I: Integer);
    procedure NotifyPanels;
    procedure BottomTabsChange(Sender: TObject);
    procedure CmdTogglePanel(Sender: TObject);
    (* property bar helpers *)
    function PBLabel(const S: string; W: Single = 0): TLabel;
    function PBTrack(const ACaption: string; AMin, AMax, AValue: Single; ATag: Integer; W: Single = 90): TTrackBar;
    function PBCombo(const ACaption: string; const Items: array of string; Index, ATag: Integer; W: Single = 110): TComboBox;
    function PBCheck(const ACaption: string; Checked: Boolean; ATag: Integer): TCheckBox;
    function PBButton(const ACaption: string; ATag: Integer): TButton;
    procedure PropChange(Sender: TObject);
    procedure SetPropVal(ATag: Integer; const S: string);
    (* documents *)
    function Current: TDocTab;
    function CurDoc: TImgDocument;
    function TabOfDoc(D: TImgDocument): TDocTab;
    function AddDocument(D: TImgDocument; const ATitle: string): TDocTab;
    procedure ActivateTab(T: TDocTab);
    function CloseTab(T: TDocTab): Boolean;
    function ConfirmSave(T: TDocTab): Boolean;
    function SaveTab(T: TDocTab; SaveAs: Boolean): Boolean;
    procedure OpenFile(const FN: string);
    procedure OpenCommandLineFiles;
    procedure AddRecent(const FN: string);
    procedure LoadRecent;
    procedure SaveRecent;
    procedure RebuildRecentMenu;
    function RecentFileName: string;
    function SettingsFileName: string;
    procedure LoadSettings;
    procedure SaveSettings;
    procedure LayoutRightPanel;
    function ObjStructureKey(D: TImgDocument): string;
    procedure RebuildObjRows(D: TImgDocument);
    procedure UpdateThumbs;
    procedure PruneThumbs;
    procedure BrushPresetApply(Sender: TObject; P: TBrushPreset);
    function BrushPresetCurrent(Sender: TObject; out K: TToolKind; out S: TBrushSettings): Boolean;
    procedure BrushPresetMsg(Sender: TObject; const S: string);
    (* events *)
    procedure TabsChange(Sender: TObject);
    procedure TabCloseRequest(Sender: TObject); (* ui20 *)
    procedure ForgetDocThumbs(D: TImgDocument); (* ui20 *)
    procedure DocChanged(Sender: TObject);
    procedure UndoChanged(Sender: TObject);
    procedure UiTick(Sender: TObject);
    procedure ViewMouseDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; const S: TPointF);
    procedure ViewMouseMove(Sender: TObject; Shift: TShiftState; const S: TPointF);
    procedure ViewMouseUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState; const S: TPointF);
    procedure ViewZoomChanged(Sender: TObject);
    procedure ToolStatus(Sender: TObject; const Msg: string);
    procedure ToolColors(Sender: TObject);
    procedure ToolActiveChanged(Sender: TObject);
    function ToolTextRequest(Sender: TObject; var P: TTextParams): Boolean;
    procedure ToolShapeLayer(Sender: TObject; const Kind: string; const R: TIntRect;
      const Pts: TFPointArray); (* shapeedit *)
    procedure ToolBtnClick(Sender: TObject);
    procedure PrimaryClick(Sender: TObject);
    procedure SecondaryClick(Sender: TObject);
    procedure SwapClick(Sender: TObject);
    procedure ResetColorsClick(Sender: TObject);
    procedure ComboColorChange(Sender: TObject);
    procedure ObjListChange(Sender: TObject);
    procedure ObjEyeChange(Sender: TObject);
    procedure ObjLockChange(Sender: TObject);
    procedure ObjListDblClick(Sender: TObject);
    procedure ObjAdjustBtnClick(Sender: TObject); (* adjustment layers *)
    procedure ObjRowMouseDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
    procedure ObjRowMouseMove(Sender: TObject; Shift: TShiftState; X, Y: Single);
    procedure ObjRowMouseUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
    procedure ObjRowScrollTick(Sender: TObject);
    function ObjRowAt(const AbsPt: TPointF): Integer;
    function ObjRowGapAt(const AbsPt: TPointF): Integer;
    procedure ObjRowDragStart;
    procedure ObjRowDragTrack(const AbsPt: TPointF);
    procedure ObjRowDragEnd(Drop: Boolean);
    procedure ReassignObjRows(D: TImgDocument);
    procedure ObjOpacityChange(Sender: TObject);
    procedure ObjFillTracking(Sender: TObject); (* blendopt *)
    procedure ObjFillChange(Sender: TObject); (* blendopt *)
    procedure ObjBlendChange(Sender: TObject);
    procedure HistListChange(Sender: TObject);
    procedure FormCloseQuery(Sender: TObject; var CanClose: Boolean);
    procedure FilterProgress(Percent: Integer);
    (* refresh *)
    procedure RefreshAll;
    procedure RefreshObjects;
    procedure RefreshHistory;
    procedure RefreshStatus;
    procedure RefreshSwatches;
    procedure RefreshTitle;
    procedure SelectTool(T: TFPTool);
    procedure Msg(const S: string);
    procedure BeginBusy(const S: string);
    procedure EndBusy;
    procedure ShowError(const S: string);
    function RequireDoc: Boolean;
    function RequirePaintable: Boolean;
    procedure RunFilter(Index: Integer; const P: TSingleArray; const C: TPixel);
    function ClipboardRaster: TRaster;
    function SelectionRaster(out R: TIntRect): TRaster;
    procedure ClearSelection(const Desc: string);
    procedure MaskCommand(const Desc: string; Op: Integer);
    procedure MoveActive(Delta: Integer; Absolute: Boolean);
    function RequireTransformable: Boolean;
    procedure TransformActive(const Desc: string; SX, SY, Angle: Single; Q: TResampleQuality);
  private
    (* ---- macro recording (ImgMacro / FPMacro) ---- *)
    FLblRec: TLabel;
    (* the one place recordable commands run: validates P, pushes undo,
       executes the ImgMacro command on the current document and records it
       while a macro is being recorded. P is not freed. False (and a status
       message) when the command reported a problem. *)
    function RunCmd(const Id: string; P: TMacroParams; const UndoName: string;
      Busy: Boolean = False): Boolean;
    procedure RecorderChanged(Sender: TObject);
    procedure BuildRecIndicator;
    (* menu commands *)
    procedure CmdNew(Sender: TObject);
    procedure CmdOpen(Sender: TObject);
    procedure CmdSave(Sender: TObject);
    procedure CmdSaveAs(Sender: TObject);
    procedure CmdRevert(Sender: TObject);
    procedure CmdExportWeb(Sender: TObject);
    (* ---- PDF / SVG import and export (FPPdfSvg) ---- *)
    procedure CmdExportPdf(Sender: TObject);
    procedure CmdExportSvg(Sender: TObject);
    procedure ExportPdfSvgCopy(const Ext, Filter: string);
    function OpenPdfSvgFile(const FN: string): Boolean;
    (* ---- end PDF / SVG ---- *)
    procedure CmdClose(Sender: TObject);
    procedure CmdExit(Sender: TObject);
    procedure CmdRecent(Sender: TObject);
    procedure CmdUndo(Sender: TObject);
    procedure CmdRedo(Sender: TObject);
    procedure CmdHistoryPanel(Sender: TObject);
    procedure CmdCut(Sender: TObject);
    procedure CmdCopy(Sender: TObject);
    procedure CmdPaste(Sender: TObject);
    procedure CmdPasteNew(Sender: TObject);
    procedure CmdClear(Sender: TObject);
    procedure CmdFillPrimary(Sender: TObject);
    procedure CmdImageSize(Sender: TObject);
    procedure CmdCanvasSize(Sender: TObject);
    procedure CmdRotCW(Sender: TObject);
    procedure CmdRotCCW(Sender: TObject);
    procedure CmdRot180(Sender: TObject);
    procedure CmdFlipH(Sender: TObject);
    procedure CmdFlipV(Sender: TObject);
    procedure CmdCropToMask(Sender: TObject);
    procedure CmdFlatten(Sender: TObject);
    procedure CmdImageInfo(Sender: TObject);
    (* --- colour management --- *)
    procedure CmdAssignProfile(Sender: TObject);
    procedure CmdConvertProfile(Sender: TObject);
    procedure CmdColourSettings(Sender: TObject);
    procedure CmdMonitorProfile(Sender: TObject);
    procedure ColourRefreshViews;
    procedure ColourMonitorMoved;   (* colour management: monitor profile changed *)
    (* --- end colour management --- *)
    procedure CmdSelectAll(Sender: TObject);
    procedure CmdSelectNone(Sender: TObject);
    procedure CmdInvertMask(Sender: TObject);
    procedure CmdFeather(Sender: TObject);
    procedure CmdGrow(Sender: TObject);
    procedure CmdShrink(Sender: TObject);
    procedure CmdBorder(Sender: TObject);
    procedure CmdSmooth(Sender: TObject);
    procedure CmdMaskFromAlpha(Sender: TObject);
    procedure CmdObjFromMask(Sender: TObject);
    procedure CmdCutObjFromMask(Sender: TObject);
    procedure CmdObjNew(Sender: TObject);
    procedure CmdObjDuplicate(Sender: TObject);
    procedure CmdObjDelete(Sender: TObject);
    procedure CmdObjMergeDown(Sender: TObject);
    procedure CmdObjCombineAll(Sender: TObject);
    procedure CmdObjForward(Sender: TObject);
    procedure CmdObjBackward(Sender: TObject);
    procedure CmdObjToFront(Sender: TObject);
    procedure CmdObjToBack(Sender: TObject);
    procedure CmdObjProps(Sender: TObject);
    procedure CmdObjAlignCenter(Sender: TObject);
    (* ---- layers: groups, layer masks, clipping masks ---- *)
    procedure CmdLayerItem(Sender: TObject);
    (* ---- fxpsd: layer effects ---- *)
    procedure CmdLayerFx(Sender: TObject);
    procedure CmdMaskProperties(Sender: TObject); (* maskfeather *)
    procedure CmdShapeProperties(Sender: TObject); (* shapeedit *)
    procedure CmdLayerFxCopy(Sender: TObject);
    procedure CmdLayerFxPaste(Sender: TObject);
    procedure CmdLayerFxClear(Sender: TObject);
    (* ---- end fxpsd ---- *)
    procedure CmdMaskEditToggle(Sender: TObject);
    procedure CmdMaskViewToggle(Sender: TObject);
    procedure ObjDiscloseClick(Sender: TObject);
    procedure ObjMaskThumbDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
    procedure FillBlendCombo(ForGroup: Boolean);
    function BlendComboIndex(M: TBlendMode): Integer;
    procedure LayerDrop(D: TImgDocument; FromRow, Gap: Integer);
    function LayerSelCount(D: TImgDocument): Integer;
    function LayerSelList(D: TImgDocument): string;
    procedure LayerSelClear;
    function LayerRunOnSelection(const Id, UndoName: string): Boolean;
    function LayerRowClick(Row: Integer; Shift: TShiftState; const AbsPt: TPointF): Boolean;
    function LayerClipGapAt(const AbsPt: TPointF): Integer;
    function LayerClipTarget(D: TImgDocument; GapRow: Integer): Integer;
    procedure LayerClipHover(const AbsPt: TPointF; Shift: TShiftState);
    procedure ObjRowMouseLeave(Sender: TObject);
    (* ---- end layers ---- *)
    procedure CmdObjTransform(Sender: TObject);
    procedure CmdObjRotCW(Sender: TObject);
    procedure CmdObjRotCCW(Sender: TObject);
    procedure CmdObjFlipH(Sender: TObject);
    procedure CmdObjFlipV(Sender: TObject);
    procedure CmdEffect(Sender: TObject);
    procedure CmdEffectsGallery(Sender: TObject);
    procedure CmdRepeatEffect(Sender: TObject);
    procedure CmdZoomIn(Sender: TObject);
    procedure CmdZoomOut(Sender: TObject);
    procedure CmdZoomFit(Sender: TObject);
    procedure CmdZoom100(Sender: TObject);
    procedure CmdShowGrid(Sender: TObject);
    procedure CmdShowObjects(Sender: TObject);
    procedure CmdShowHistory(Sender: TObject);
    procedure CmdShowBrushes(Sender: TObject);
    procedure CmdThumbSize(Sender: TObject);
    procedure CmdAbout(Sender: TObject);
  public
    function TextInputFocused: Boolean;
    procedure ForwardEditShortcut(SC: TShortCut);
    procedure KeyDown(var Key: Word; var KeyChar: System.WideChar; Shift: TShiftState); override;
    procedure KeyUp(var Key: Word; var KeyChar: System.WideChar; Shift: TShiftState); override;
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
  end;

var
  MainForm: TMainForm;

implementation

uses
  ImgStartLog, (* start20: start-up timing log *)
  FPAdjust, (* adjustment layers *)
  FPPdfSvg, (* PDF / SVG import and export *)
  ImgBlend, ImgLayers, ImgPsdLayers, (* layers: groups, masks, clipping, PSD *)
  ImgMaskCmd, (* maskcmd: layer masks as commands *)
  ImgBlendOpts, ImgBlendOptsCmd, (* blendopt: fill opacity, knockout *)
  FPTextEdit, (* ---- livetext: editing text objects ---- *)
  (* ---- fxpsd ---- *)
  ImgLayerFx, FPLayerFx,
  (* ---- end fxpsd ---- *)
  FPMaskProps, (* maskfeather: mask density and feather *)
  FPShapeProps, (* shapeedit: a shape's fill and stroke *)
  ImgShadowHigh, FPShadowHigh, (* adjmore: Shadows/Highlights *)
  FPMenuNative, (* chat21: greyed native menu items *)
  FPAgent, FPMarkdown; (* chat21: the agent's prompt bar and column; answer selection *)

type
  (* TFPHost for the feature modules: forwards to the main form *)
  TMainHost = class(TFPHost)
  private
    F: TMainForm;
  public
    constructor Create(AForm: TMainForm);
    function Doc: TImgDocument; override;
    function Undo: TUndoStack; override;
    function MainForm: TCommonCustomForm; override;
    function PrimaryColor: TPixel; override;
    function SecondaryColor: TPixel; override;
    procedure SetPrimaryColor(const C: TPixel); override;
    procedure DocChanged; override;
    procedure OpenDocument(ADoc: TImgDocument; const Title: string); override;
    procedure OpenFile(const FileName: string); override;
    procedure SetStatus(const Text: string); override;
    function SettingsDir: string; override;
    procedure RefreshView; override; (* adjustment layers *)
    function RunCommand(const Id: string; P: TMacroParams; const UndoName: string): Boolean; override;
    (* ---- agent ---- *)
    procedure ShowPanel(const Caption: string); override;
    (* ---- end agent ---- *)
  end;

procedure SaveWebPFile(Doc: TImgDocument; const FileName: string; Quality: Integer); forward;
procedure SaveAvifFile(Doc: TImgDocument; const FileName: string; Quality: Integer); forward;

const
  AppTitle = 'FMXPaint';

  ToolGlyphs: array[TFPTool] of string = (
    'M5,2 L5,19 L9,15 L12,22 L15,21 L12,14 L18,14 Z',
    'M3,5 L7,5 M10,5 L14,5 M17,5 L21,5 L21,8 M21,11 L21,13 M21,16 L21,19 L17,19 M14,19 L10,19 M7,19 L3,19 L3,16 M3,13 L3,11 M3,8 L3,5',
    'M2,12 C2,7 7,5 12,5 C17,5 22,7 22,12 C22,17 17,19 12,19 C7,19 2,17 2,12 Z M10,12 L14,12',
    'M12,4 C20,4 22,10 16,13 C11,16 4,15 4,10 C4,6 8,4 12,4 M8,14 L6,21',
    'M3,18 L8,4 L20,8 L16,20 Z',
    'M3,21 L15,9 M17,2 L17,7 M14.5,4.5 L19.5,4.5 M20,10 L22,10 M12,1 L12,3',
    'M4,4 L10,4 L10,10 L4,10 Z M14,4 L20,4 L20,10 L14,10 Z M4,14 L10,14 L10,20 L4,20 Z M14,14 L20,14 L20,20 L14,20 Z',
    'M3,21 C6,14 10,12 12,15 C14,18 18,10 21,3',
    'M6,2 L6,18 L22,18 M2,6 L18,6 L18,22',
    'M7,21 L4,12 L6,11 L9,15 L9,4 L11,4 L11,12 M11,3 L13,3 L13,12 M13,4 L15,4 L15,12 M15,6 L17,6 L17,16 L15,21 Z',
    'M10,3 C14,3 17,6 17,10 C17,14 14,17 10,17 C6,17 3,14 3,10 C3,6 6,3 10,3 Z M15,15 L21,21 M7,10 L13,10 M10,7 L10,13',
    'M3,21 L5,15 L14,6 L18,10 L9,19 Z M14,6 L17,3 L21,7 L18,10',
    'M14,3 L21,10 L12,19 L5,12 Z M5,12 L2,22 L12,19',
    'M4,14 L12,6 L16,10 L8,18 Z M14,4 L18,8 M19,2 L20,2 M21,5 L22,5 M19,8 L20,8 M22,1 L23,1',
    'M3,15 L12,6 L19,13 L13,19 L7,19 Z M8,10 L15,17',
    'M3,3 L13,3 L13,13 L3,13 Z M10,10 L21,10 L21,21 L10,21 Z',
    (* healing brush: a plaster; spot healing: a small plaster and a sparkle *)
    'M3.5,14.5 L14.5,3.5 C16.5,1.5 20.5,1.5 21.5,3.5 C22.5,5.5 22.5,7.5 20.5,9.5 L9.5,20.5 C7.5,22.5 3.5,22.5 2.5,20.5 C1.5,18.5 1.5,16.5 3.5,14.5 Z M8.5,9.5 L14.5,15.5 M9.5,8.5 L15.5,14.5 M11,12 L13,12',
    'M3,15 L10,8 C11.5,6.5 14.5,6.5 15.5,8 C16.5,9.5 16.5,11 15,12.5 L8,19.5 C6.5,21 3.5,21 2.5,19.5 C1.5,18 1.5,16.5 3,15 Z M6.5,11.5 L11.5,16.5 M19,1 L19,7 M16,4 L22,4 M20,14 L20,18 M18,16 L22,16',
    'M12,22 L12,12 M9,12 L9,3 L15,3 L15,12 Z M5,22 C8,17 16,17 19,22',
    'M12,3 C16,9 19,12 19,15 C19,19 16,21 12,21 C8,21 5,19 5,15 C5,12 8,9 12,3 Z',
    'M12,2 L20,22 L4,22 Z M12,9 L12,18',
    'M12,7 C15,7 17,9 17,12 C17,15 15,17 12,17 C9,17 7,15 7,12 C7,9 9,7 12,7 Z M12,1 L12,4 M12,20 L12,23 M1,12 L4,12 M20,12 L23,12 M4,4 L6,6 M18,18 L20,20 M4,20 L6,18 M18,6 L20,4',
    'M15,3 C9,3 4,7 4,13 C4,18 8,21 13,21 C17,21 20,19 21,15 C14,17 10,12 15,3 Z',
    'M5,19 L19,5 M8,21 L21,8 M3,16 L16,3',
    'M4,8 L17,8 M13,4 L17,8 L13,12 M20,16 L7,16 M11,12 L7,16 L11,20',
    'M4,11 L11,4 L18,11 L11,18 Z M18,11 C21,14 22,17 20,19 C18,17 18,14 18,11',
    'M3,3 L21,3 L21,21 L3,21 Z M3,21 L21,3 M3,14 L14,3 M10,21 L21,10',
    'M4,20 L20,4',
    'M4,6 L20,6 L20,18 L4,18 Z',
    'M2,12 C2,7 7,5 12,5 C17,5 22,7 22,12 C22,17 17,19 12,19 C7,19 2,17 2,12 Z',
    'M12,3 L21,10 L17,21 L7,21 L3,10 Z',
    'M5,4 L19,4 M12,4 L12,20 M8,20 L16,20');

  FilledGlyphs: set of TFPTool = [ltRectShape, ltEllipseShape, ltPolygonShape, ltFill, ltBlur];

  PT_SIZE = 1; PT_HARD = 2; PT_BOPAC = 3; PT_FLOW = 4; PT_SHAPE = 5; PT_SPACING = 6;
  PT_TOL = 10; PT_CONTIG = 11; PT_MERGED = 12; PT_MASKOP = 13; PT_FEATHER = 14;
  PT_GRADKIND = 20; PT_REPEATS = 21; PT_LINEW = 22; PT_FILLED = 23; PT_OPAC = 24;
  PT_CROPOK = 30; PT_CROPCANCEL = 31; PT_RESETCLONE = 32;
  PT_SHAPELAYER = 33; (* shapeedit *)

  ThumbSizes: array[0..2] of Integer = (32, 48, 72);
  ThumbThrottleMs = 250;

  (* palette button glyphs (vector: the Unicode arrows and crosses used
     before are missing from Wine's fonts and showed as boxes) *)
  GlyphPlus = 'M12,4 L12,20 M4,12 L20,12';
  GlyphDup = 'M3,8 L14,8 L14,21 L3,21 Z M8,8 L8,3 L21,3 L21,16 L14,16';
  GlyphDelete = 'M5,5 L19,19 M19,5 L5,19';
  GlyphUp = 'M12,5 L20,18 L4,18 Z';
  GlyphDown = 'M4,6 L20,6 L12,19 Z';
  GlyphProps = 'M3,10 L7,10 L7,14 L3,14 Z M10,10 L14,10 L14,14 L10,14 Z M17,10 L21,10 L21,14 L17,14 Z';
  GlyphMerge = 'M12,3 L12,15 M6,10 L12,16 L18,10 M4,21 L20,21';
  (* adjustment layers: a half-filled disc *)
  GlyphAdjust = 'M12,2 A10,10 0 0 0 12,22 Z M12,2 A10,10 0 0 1 12,22';
  GlyphSwap = 'M4,8 L17,8 M13,4 L17,8 L13,12 M20,16 L7,16 M11,12 L7,16 L11,20';

(* ---------- TDocTab ---------- *)

destructor TDocTab.Destroy;
begin
  (* Clear inside the undo destructor fires OnChange; nobody should hear it *)
  if Undo <> nil then Undo.OnChange := nil;
  Undo.Free;
  Doc.Free;
  inherited;
end;

(* ---- ui20 ---------- TDocTabItem ---------- *)

const
  TabCloseSize = 16;     (* the x's hover box *)
  TabCloseGap = 5;       (* from the header's right edge *)
  TabTextPad = 9;        (* around the title *)
  TabHeaderHeight = 24;

constructor TDocTabItem.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  (* sized here: the title's width plus the x; the style's own auto size
     leaves the header 0 px tall once AutoSize is off *)
  AutoSize := False;
  Height := TabHeaderHeight;
end;

function TDocTabItem.GetDefaultStyleLookupName: string;
begin
  Result := 'tabitemstyle';
end;

procedure TDocTabItem.ApplyStyle;
var
  O: TFmxObject;
begin
  inherited;
  FTextObj := nil;
  O := FindStyleResource('text');
  if O is TControl then
  begin
    FTextObj := TControl(O);
    (* the style's wide margins give way to a fixed pad; the title stays
       clear of the x *)
    FTextObj.Margins.Left := TabTextPad;
    FTextObj.Margins.Right := TabTextPad + TabCloseSize + TabCloseGap - 4;
  end;
  FitWidth;
end;

procedure TDocTabItem.FreeStyle;
begin
  FTextObj := nil;
  inherited;
end;

procedure TDocTabItem.DoTextChanged;
begin
  inherited;
  FitWidth;
end;

procedure TDocTabItem.FitWidth;
var
  TL: TTextLayout;
  W: Single;
begin
  TL := TTextLayoutManager.DefaultTextLayout.Create;
  try
    TL.BeginUpdate;
    TL.Font.Assign(ResultingTextSettings.Font);
    TL.WordWrap := False;
    TL.MaxSize := PointF(10000, 1000);
    TL.Text := Text;
    TL.EndUpdate;
    W := TL.TextWidth;
  finally
    TL.Free;
  end;
  (* the style's own padding around its text object, about 12 px a side *)
  W := Ceil(W) + 2 * TabTextPad + TabCloseSize + TabCloseGap - 4 + 24;
  if Abs(Width - W) > 0.5 then Width := W;
  if Abs(Height - TabHeaderHeight) > 0.5 then Height := TabHeaderHeight;
end;

function TDocTabItem.CloseRect: TRectF;
var
  Y: Single;
begin
  Y := (Height - TabCloseSize) / 2;
  Result := RectF(Width - TabCloseGap - TabCloseSize, Y, Width - TabCloseGap, Y + TabCloseSize);
end;

procedure TDocTabItem.AfterPaint;
var
  R: TRectF;
  C: TPointF;
  D: Single;
begin
  inherited;
  R := CloseRect;
  if FHot then
  begin
    Canvas.Fill.Kind := TBrushKind.Solid;
    if FDown then Canvas.Fill.Color := $FFB8B8B8 else Canvas.Fill.Color := $FFD6D6D6;
    Canvas.FillRect(R, 3, 3, AllCorners, AbsoluteOpacity);
  end;
  C := R.CenterPoint;
  D := 3.5;
  Canvas.Stroke.Kind := TBrushKind.Solid;
  Canvas.Stroke.Thickness := 1.4;
  Canvas.Stroke.Cap := TStrokeCap.Round;
  if FHot then Canvas.Stroke.Color := $FF202020 else Canvas.Stroke.Color := $FF707070;
  Canvas.DrawLine(PointF(C.X - D, C.Y - D), PointF(C.X + D, C.Y + D), AbsoluteOpacity);
  Canvas.DrawLine(PointF(C.X + D, C.Y - D), PointF(C.X - D, C.Y + D), AbsoluteOpacity);
end;

procedure TDocTabItem.RequestClose;
var
  Me: TDocTabItem;
begin
  (* closing frees this header: do it once the mouse event has returned *)
  Me := Self;
  TThread.ForceQueue(nil,
    procedure
    begin
      if Assigned(Me.FOnCloseRequest) then Me.FOnCloseRequest(Me);
    end);
end;

procedure TDocTabItem.MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Single);
begin
  if Button = TMouseButton.mbMiddle then
  begin
    RequestClose;
    Exit;
  end;
  if (Button = TMouseButton.mbLeft) and CloseRect.Contains(PointF(X, Y)) then
  begin
    (* not inherited: the x does not switch tabs *)
    FDown := True;
    FHot := True;
    Capture;
    Repaint;
    Exit;
  end;
  inherited;
end;

procedure TDocTabItem.MouseMove(Shift: TShiftState; X, Y: Single);
var
  H: Boolean;
begin
  inherited;
  H := CloseRect.Contains(PointF(X, Y));
  if H <> FHot then
  begin
    FHot := H;
    (* the hint belongs to the x, not the whole header *)
    if H then Hint := 'Close (Ctrl+W); middle-click closes too' else Hint := '';
    ShowHint := H;
    Repaint;
  end;
end;

procedure TDocTabItem.MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Single);
begin
  if FDown then
  begin
    FDown := False;
    ReleaseCapture;
    Repaint;
    if (Button = TMouseButton.mbLeft) and CloseRect.Contains(PointF(X, Y)) then RequestClose;
    Exit;
  end;
  inherited;
end;

procedure TDocTabItem.DoMouseLeave;
begin
  inherited;
  if FHot and not FDown then
  begin
    FHot := False;
    Repaint;
  end;
end;

(* ---- end ui20 ---- *)

(* ---------- TThumbCache ---------- *)

constructor TThumbCache.Create;
begin
  inherited Create;
  Bmp := TBitmap.Create;
end;

destructor TThumbCache.Destroy;
begin
  Bmp.Free;
  inherited;
end;

(* ---------- construction ---------- *)

constructor TMainForm.Create(AOwner: TComponent);
begin
  StartMark('TMainForm.Create: begin'); (* start20 *)
  inherited CreateNew(AOwner);
  StartMark('TMainForm.Create: CreateNew'); (* start20 *)
  TDialogService.PreferredMode := TDialogService.TPreferredMode.Sync;
  Caption := AppTitle;
  Width := 1280;
  Height := 820;
  Position := TFormPosition.ScreenCenter;
  OnCloseQuery := FormCloseQuery;
  FDocs := TObjectList<TDocTab>.Create(True);
  FTools := TToolController.Create;
  FTools.OnStatus := ToolStatus;
  FTools.OnColorsChanged := ToolColors;
  FTools.OnActiveChanged := ToolActiveChanged;
  FTools.OnTextRequest := ToolTextRequest;
  FTools.OnShapeLayer := ToolShapeLayer; (* shapeedit *)
  FRecent := TStringList.Create;
  FLastFilter := -1;
  FLastColor := MakePixel(255, 200, 0);
  FBgKind := 0; FNewW := 800; FNewH := 600;
  FXformQuality := rqBicubic;
  (* ---- ui20 ---- keyed by identity: a key may be an object that undo or a
     closed image has freed, and the default comparer would call its virtual
     GetHashCode (the access violation when closing images) *)
  FThumbs := TObjectDictionary<TImgObject, TThumbCache>.Create([doOwnsValues],
    TEqualityComparer<TImgObject>.Construct(
      function(const L, R: TImgObject): Boolean
      begin
        Result := Pointer(L) = Pointer(R);
      end,
      function(const V: TImgObject): Integer
      var
        U: UInt64;
      begin
        U := UInt64(NativeUInt(Pointer(V)));
        Result := Integer(Cardinal(U shr 4) xor Cardinal(U shr 36));
      end));
  (* ---- end ui20 ---- *)
  FThumbSize := 48;
  FRowPress := -1;
  FRowGap := -1;
  FShowBrushes := True;
  FPanelOn := TStringList.Create;
  FWebPQuality := 100;
  FAvifQuality := 85;
  FColourParams.Intent := iiRelative; (* colour management: Convert default *)
  FHost := TMainHost.Create(Self);
  HiBitAttach(FHost); (* hibit: keeps 16-bit images in step, tool warning *)
  MixingAttach(FHost); (* layers: text gamma preference for PSD files *)
  (* ---- livetext ---- *)
  TextEditAttach(FHost);
  TextEditSelectTextTool := procedure
    begin
      SelectTool(ltText);
    end;
  (* ---- end livetext ---- *)
  StartMark('TMainForm.Create: fields and hooks'); (* start20 *)
  LoadRecent;
  LoadSettings;
  LoadGuidePrefs(SettingsFileName); (* rulers, guides, grid, marquee options *)
  StartMark('TMainForm.Create: settings loaded'); (* start20 *)
  BuildMenu;
  StartMark('TMainForm.Create: BuildMenu'); (* start20 *)
  BuildStatusBar;
  BuildRecIndicator;
  BuildPropBar;
  AgentBuildUi(FHost, Self); (* chat21: prompt bar (bottom) + agent column (far right) *)
  StartMark('TMainForm.Create: status bar, prop bar'); (* start20 *)
  BuildToolbox;
  StartMark('TMainForm.Create: BuildToolbox'); (* start20 *)
  BuildRightPanel;
  StartMark('TMainForm.Create: BuildRightPanel'); (* start20 *)
  FTabs := TTabControl.Create(Self);
  FTabs.Parent := Self;
  FTabs.Align := TAlignLayout.Client;
  FTabs.OnChange := TabsChange;
  FUiTimer := TTimer.Create(Self);
  FUiTimer.Interval := 90;
  FUiTimer.OnTimer := UiTick;
  FUiTimer.Enabled := True;
  SelectTool(ltPaint);
  RefreshSwatches;
  StartMark('TMainForm.Create: tabs, tool, swatches'); (* start20 *)
  AddDocument(TImgDocument.Create(800, 600, clWhitePx), '');
  StartMark('TMainForm.Create: first document'); (* start20 *)
  OpenCommandLineFiles;
  UpdateCommandStates;
  (* ---- start20: the palette, history and status refreshes the first
     document asked for are done now, so the first paint of the window
     already shows them; left to the first UiTick they changed the layout
     just after that paint and the whole window was painted again ---- *)
  UiTick(nil);
  StartMark('TMainForm.Create: done'); (* start20 *)
end;

(* files passed on the command line (Explorer "Open with", drag onto the exe) *)
procedure TMainForm.OpenCommandLineFiles;
var
  I: Integer;
begin
  for I := 1 to ParamCount do
    if FileExists(ParamStr(I)) then
    try
      OpenFile(ParamStr(I));
    except
      on E: Exception do ShowError(ExtractFileName(ParamStr(I)) + ': ' + E.Message);
    end;
end;

destructor TMainForm.Destroy;
begin
  MacroRecorder.OnChange := nil;
  FUiTimer.Enabled := False;
  FTools.Detach;
  FDocs.Free;
  FTools.Free;
  FRecent.Free;
  inherited;
  (* after inherited: the palette rows (and their images) are gone by now *)
  FThumbs.Free;
  FSelObjs.Free; (* layers: selected rows *)
  (* feature panels are gone too; nothing can call the host any more *)
  FHost.Free;
  FPanelOn.Free;
end;

function TMainForm.AddMenu(Parent: TFmxObject; const ACaption: string; Handler: TNotifyEvent;
  AShortCut: TShortCut): TMenuItem;
var
  N: Integer;
begin
  Result := TMenuItem.Create(Self);
  Result.Text := ACaption;
  if Assigned(Handler) then
  begin
    N := Length(FHandlers);
    SetLength(FHandlers, N + 1);
    FHandlers[N] := Handler;
    Result.Tag := N;
    Result.OnClick := MenuDispatch;
  end
  else
    Result.Tag := -1;
  if AShortCut <> 0 then Result.ShortCut := AShortCut;
  Result.Parent := Parent;
end;

(* ---- editing keys in text fields (guides workstream) ---- *)

(* the shortcut a key press forms when it is one a focused text field uses
   for editing (Delete, Backspace, Ctrl+A/C/V/X/Z/Y), else 0 *)
function EditingShortcutOf(Key: Word; Shift: TShiftState): TShortCut;
begin
  Result := 0;
  if (Shift * [ssShift, ssAlt, ssCtrl] = []) and ((Key = vkDelete) or (Key = vkBack)) then
    Result := Key
  else if (Shift * [ssShift, ssAlt, ssCtrl] = [ssCtrl]) and ((Key = vkA) or (Key = vkC) or
    (Key = vkV) or (Key = vkX) or (Key = vkZ) or (Key = vkY)) then
    Result := scCtrl or Key;
end;

procedure TMainForm.MenuDispatch(Sender: TObject);
var
  I: Integer;
begin
  if FBusy then Exit;
  I := TMenuItem(Sender).Tag;
  if (I < 0) or (I > High(FHandlers)) then Exit;
  (* ---- livetext: an editing shortcut the text being edited took; any
     other command commits the text first ---- *)
  if TextEditSwallowMenu(TMenuItem(Sender).ShortCut) then Exit;
  TextEditCommit;
  (* ---- end livetext ---- *)
  (* a shortcut typed into a text field edits the text, not the image: the
     menu command arrives just after KeyDown recorded the key *)
  if (FEditKeySC <> 0) and (TMenuItem(Sender).ShortCut = FEditKeySC) and
    (TThread.GetTickCount - FEditKeyTick < 1000) and (TextInputFocused or
    ((Focused <> nil) and (Focused.GetObject is TMdView))) then (* chat21 *)
  begin
    ForwardEditShortcut(FEditKeySC);
    FEditKeySC := 0;
    Exit;
  end;
  try
    FHandlers[I](Sender);
  except
    on E: Exception do
    begin
      EndBusy;
      ShowError(E.Message);
    end;
  end;
  UpdateCommandStates;
end;

function TMainForm.Need(C: TControl; ANeed: TCmdNeed): TControl;
var
  N: Integer;
begin
  N := Length(FCmds);
  SetLength(FCmds, N + 1);
  FCmds[N].Ctl := C;
  FCmds[N].Need := ANeed;
  Result := C;
end;

function TMainForm.NeedItem(It: TMenuItem; ANeed: TCmdNeed): TMenuItem;
begin
  Need(It, ANeed);
  Result := It;
end;

(* ---- start20: native menu changes in one batch ----
   Under FMX on Windows, each change of a live menu item's Text rebuilds
   the whole native menu (about 37 ms under Wine; so does each item added
   to a live submenu), while Enabled changes are applied in place. An item
   taken out of its parent and put back at its place (TFmxObject.Parent /
   InsertObject) does not touch the native menu at all: changes made to it
   meanwhile are invisible until the native menu is rebuilt. So a batch
   takes each item out while its caption (or a submenu while its items)
   changes, puts it back, and rebuilds the native menu once at the end
   (RecreateOSMenu), only if something changed. On Linux (FMXLinux)
   captions change in place, so nothing is taken out there.
   Measured and rejected: TMenuItem.BeginUpdate, and overriding
   DoTextChanged / SetText, do not hold the rebuilds back; taking the
   TMainMenu itself off the form and back duplicates the native menu bar
   under FMX on Windows. *)
const
{$IFDEF MSWINDOWS}
  MenuTextRebuilds = True;   (* a Text change rebuilds the native menu *)
{$ELSE}
  MenuTextRebuilds = False;
{$ENDIF}

type
  TMenuOut = record
    Item: TMenuItem;     (* the item taken out, nil when none *)
    Host: TFmxObject;    (* its parent *)
    Index: Integer;      (* its place there *)
  end;

var
  GMenuDirty: Boolean = False; (* the native menu needs its rebuild *)

(* takes P out of its parent *)
procedure MenuTakeOut(P: TMenuItem; var O: TMenuOut);
begin
  O.Item := nil;
  if (P = nil) or (P.Parent = nil) then Exit;
  O.Host := P.Parent;
  O.Index := P.Index;
  O.Item := P;
  P.Parent := nil;
end;

(* puts it back at its place (the native menu is not told) *)
procedure MenuPutBack(var O: TMenuOut);
begin
  if O.Item = nil then Exit;
  O.Host.InsertObject(O.Index, O.Item);
  O.Item := nil;
  GMenuDirty := True;
end;

(* a live item's caption, held for the batch's rebuild on Windows *)
procedure MenuSetText(It: TMenuItem; const S: string);
var
  O: TMenuOut;
begin
  O.Item := nil;
  if MenuTextRebuilds then MenuTakeOut(It, O);
  try
    It.Text := S;
  finally
    MenuPutBack(O);
  end;
end;

(* the batch's one native rebuild, when anything was held *)
procedure MenuBatchDone(F: TMainForm);
begin
  if not GMenuDirty then Exit;
  GMenuDirty := False;
  if (F.FMenu <> nil) and (F.FMenu.Parent <> nil) then F.FMenu.RecreateOSMenu;
  MenuSyncGrey(F, F.FMenu); (* chat21: the rebuilt native items greyed again *)
end;
(* ---- end start20 ---- *)

procedure TMainForm.UpdateCommandStates;
var
  T: TDocTab;
  D: TImgDocument;
  HasDoc, HasSel, CanXf, E: Boolean;
  AI, N, I: Integer;
  US, RS: string; (* start20 *)
  T0: Double; (* start20 *)

  procedure SetEn(C: TControl; Value: Boolean);
  begin
    if C.Enabled <> Value then C.Enabled := Value;
  end;

begin
  FNeedCmds := False;
  if FUndoItem = nil then Exit;
  T0 := StartLogMs; (* start20 *)
  T := Current;
  HasDoc := T <> nil;
  D := nil;
  HasSel := False;
  CanXf := False;
  AI := -1;
  N := 0;
  if HasDoc then
  begin
    D := T.Doc;
    HasSel := D.HasSelection;
    CanXf := (D.Active <> nil) and not D.Active.Locked;
    AI := D.ActiveIndex;
    N := D.Count;
  end;
  (* Undo / Redo keep the step name in the caption *)
  if HasDoc and T.Undo.CanUndo then US := '&Undo ' + T.Undo.UndoDescription else US := '&Undo';
  if HasDoc and T.Undo.CanRedo then RS := '&Redo ' + T.Undo.RedoDescription else RS := '&Redo';
  if FUndoItem.Text <> US then MenuSetText(FUndoItem, US); (* start20: see MenuTakeOut *)
  SetEn(FUndoItem, HasDoc and T.Undo.CanUndo);
  if FRedoItem.Text <> RS then MenuSetText(FRedoItem, RS); (* start20 *)
  SetEn(FRedoItem, HasDoc and T.Undo.CanRedo);
  for I := 0 to High(FCmds) do
  begin
    case FCmds[I].Need of
      cnSelection: E := HasSel;
      cnMergeDown: E := (AI > 0) and not D[AI - 1].IsAdjustment; (* nothing merges into an adjustment *)
      cnTwoObjects: E := N > 1;
      cnForward: E := (AI > 0) and (AI < N - 1);
      cnBackward: E := AI > 1;
      cnTransform: E := CanXf;
      cnRevert: E := HasDoc and (D.FileName <> '');
      cnRepeat: E := FLastFilter >= 0;
    else
      E := True;
    end;
    SetEn(FCmds[I].Ctl, HasDoc and E);
  end;
  for I := 0 to High(FPlugItems) do
    SetEn(FPlugItems[I].Item, NeedSatisfied(FHost, FPlugItems[I].Need));
  (* ---- labmix ---- Image > Mode > Working Space: the current one checked *)
  for I := 0 to High(FPlugItems) do MixingCheckItem(FHost, FPlugItems[I].Item, GetCommand(FPlugItems[I].Item.Tag));
  (* ---- end labmix ---- *)
  MenuBatchDone(Self); (* start20: one native rebuild for the captions *)
  MenuSyncGrey(Self, FMenu); (* chat21: disabled items greyed in the native menu (FPMenuNative) *)
  if StartLogOn then (* start20: FMXPAINT_STARTLOG=1 also times these updates *)
  begin
    StartMark(Format('UpdateCommandStates %.1f ms', [StartLogMs - T0]));
    StartLogFlush;
  end;
end;

procedure TMainForm.BuildMenu;
var
  M, Sub: TMenuItem;
  Cats: TStringList;
  I, CI: Integer;
  Info: TFilterInfo;
  CatItems: array of TMenuItem;
  It: TMenuItem;
begin
  FMenu := TMainMenu.Create(Self);
  (* ---- start20: the menu gets its form only once it is complete. A
     TMainMenu on a form rebuilds the whole native menu for every item
     added or changed, which made start-up quadratic in the ~700 items
     (about 6 s under Wine); off the form, the items are plain objects and
     the native menu is built once. ---- *)

  M := AddMenu(FMenu, '&File', nil);
  AddMenu(M, '&New...', CmdNew, scCtrl or Ord('N'));
  AddMenu(M, '&Open...', CmdOpen, scCtrl or Ord('O'));
  FRecentMenu := AddMenu(M, 'Open &Recent', nil);
  AddMenu(M, '-', nil);
  NeedItem(AddMenu(M, '&Save', CmdSave, scCtrl or Ord('S')), cnDoc);
  NeedItem(AddMenu(M, 'Save &As...', CmdSaveAs, scCtrl or scShift or Ord('S')), cnDoc);
  NeedItem(AddMenu(M, 'Re&vert', CmdRevert), cnRevert);
  AddMenu(M, '-', nil);
  NeedItem(AddMenu(M, 'Export for &Web...', CmdExportWeb, scCtrl or scAlt or Ord('S')), cnDoc);
  (* ---- PDF / SVG export (FPPdfSvg) ---- *)
  NeedItem(AddMenu(M, 'Export as P&DF...', CmdExportPdf), cnDoc);
  NeedItem(AddMenu(M, 'Export as S&VG...', CmdExportSvg), cnDoc);
  (* ---- end PDF / SVG ---- *)
  AddPluginItems(M, 'File');
  AddMenu(M, '-', nil);
  NeedItem(AddMenu(M, '&Close', CmdClose, scCtrl or Ord('W')), cnDoc);
  AddMenu(M, 'E&xit', CmdExit);
  RebuildRecentMenu;

  M := AddMenu(FMenu, '&Edit', nil);
  FUndoItem := AddMenu(M, '&Undo', CmdUndo, scCtrl or Ord('Z'));
  FRedoItem := AddMenu(M, '&Redo', CmdRedo, scCtrl or Ord('Y'));
  FHistItem := AddMenu(M, 'Undo &History Panel', CmdHistoryPanel);
  FHistItem.IsChecked := True;
  AddMenu(M, '-', nil);
  NeedItem(AddMenu(M, 'Cu&t', CmdCut, scCtrl or Ord('X')), cnSelection);
  NeedItem(AddMenu(M, '&Copy', CmdCopy, scCtrl or Ord('C')), cnSelection);
  NeedItem(AddMenu(M, '&Paste as New Object', CmdPaste, scCtrl or Ord('V')), cnDoc);
  AddMenu(M, 'Paste into New &Image', CmdPasteNew, scCtrl or scShift or Ord('V'));
  AddMenu(M, '-', nil);
  NeedItem(AddMenu(M, 'Cl&ear', CmdClear, vkDelete), cnDoc);
  NeedItem(AddMenu(M, '&Fill with Primary Colour', CmdFillPrimary, scShift or vkBack), cnDoc);
  AddPluginItems(M, 'Edit');

  M := NeedItem(AddMenu(FMenu, '&Image', nil), cnDoc);
  AddMenu(M, 'Image &Size...', CmdImageSize, scCtrl or scAlt or Ord('I'));
  AddMenu(M, '&Canvas Size...', CmdCanvasSize, scCtrl or scAlt or Ord('C'));
  AddMenu(M, '-', nil);
  AddMenu(M, 'Rotate 90'#$B0' Clockwise', CmdRotCW);
  AddMenu(M, 'Rotate 90'#$B0' Counter-clockwise', CmdRotCCW);
  AddMenu(M, 'Rotate 180'#$B0, CmdRot180);
  AddMenu(M, 'Flip &Horizontal', CmdFlipH);
  AddMenu(M, 'Flip &Vertical', CmdFlipV);
  AddMenu(M, '-', nil);
  NeedItem(AddMenu(M, 'Crop to &Mask', CmdCropToMask), cnSelection);
  AddMenu(M, '&Flatten', CmdFlatten);
  AddMenu(M, '-', nil);
  AddMenu(M, 'Image &Info...', CmdImageInfo);
  (* --- colour management --- *)
  Sub := AddMenu(M, 'Colour &Profile', nil);
  AddMenu(Sub, '&Assign Profile...', CmdAssignProfile);
  AddMenu(Sub, '&Convert to Profile...', CmdConvertProfile);
  AddMenu(Sub, '-', nil);
  AddMenu(Sub, 'Colour &Settings...', CmdColourSettings);
  (* --- end colour management --- *)
  AddPluginItems(M, 'Image');

  M := NeedItem(AddMenu(FMenu, '&Mask', nil), cnDoc);
  AddMenu(M, 'Select &All', CmdSelectAll, scCtrl or Ord('A'));
  NeedItem(AddMenu(M, 'Select &None', CmdSelectNone, scCtrl or Ord('D')), cnSelection);
  AddMenu(M, '&Invert', CmdInvertMask, scCtrl or scShift or Ord('I'));
  AddMenu(M, '-', nil);
  NeedItem(AddMenu(M, '&Feather...', CmdFeather), cnSelection);
  NeedItem(AddMenu(M, '&Grow...', CmdGrow), cnSelection);
  NeedItem(AddMenu(M, 'S&hrink...', CmdShrink), cnSelection);
  NeedItem(AddMenu(M, '&Border...', CmdBorder), cnSelection);
  NeedItem(AddMenu(M, 'S&mooth...', CmdSmooth), cnSelection);
  AddMenu(M, '-', nil);
  AddMenu(M, 'Mask from Object &Alpha', CmdMaskFromAlpha);
  NeedItem(AddMenu(M, '&Create Object from Mask', CmdObjFromMask, scCtrl or Ord('J')), cnSelection);
  NeedItem(AddMenu(M, 'Cu&t Object from Mask', CmdCutObjFromMask, scCtrl or scShift or Ord('J')), cnSelection);
  AddPluginItems(M, 'Mask');

  M := NeedItem(AddMenu(FMenu, '&Object', nil), cnDoc);
  AddMenu(M, '&New Object', CmdObjNew, scCtrl or scShift or Ord('N'));
  AddMenu(M, '&Duplicate', CmdObjDuplicate);
  NeedItem(AddMenu(M, 'De&lete', CmdObjDelete), cnTwoObjects);
  AddMenu(M, '-', nil);
  NeedItem(AddMenu(M, '&Merge Down', CmdObjMergeDown, scCtrl or Ord('E')), cnMergeDown);
  NeedItem(AddMenu(M, '&Combine All', CmdObjCombineAll, scCtrl or scShift or Ord('E')), cnTwoObjects);
  AddMenu(M, '-', nil);
  NeedItem(AddMenu(M, 'Bring &Forward', CmdObjForward, scCtrl or $DD), cnForward);
  NeedItem(AddMenu(M, 'Send &Backward', CmdObjBackward, scCtrl or $DB), cnBackward);
  NeedItem(AddMenu(M, 'Bring to F&ront', CmdObjToFront, scCtrl or scShift or $DD), cnForward);
  NeedItem(AddMenu(M, 'Send to Bac&k', CmdObjToBack, scCtrl or scShift or $DB), cnBackward);
  AddMenu(M, '-', nil);
  NeedItem(AddMenu(M, '&Transform...', CmdObjTransform, scCtrl or Ord('T')), cnTransform);
  NeedItem(AddMenu(M, 'Rotate Object 90'#$B0' Clockwise', CmdObjRotCW), cnTransform);
  NeedItem(AddMenu(M, 'Rotate Object 90'#$B0' Counter-clockwise', CmdObjRotCCW), cnTransform);
  NeedItem(AddMenu(M, 'Flip Object Hori&zontal', CmdObjFlipH), cnTransform);
  NeedItem(AddMenu(M, 'Flip Object &Vertical', CmdObjFlipV), cnTransform);
  (* ---- layers: groups, layer masks, clipping masks ---- *)
  AddMenu(M, '-', nil);
  AddMenu(M, '&Group', CmdLayerItem, scCtrl or Ord('G')).TagFloat := 0;
  AddMenu(M, '&Ungroup', CmdLayerItem, scCtrl or scShift or Ord('G')).TagFloat := 1;
  AddMenu(M, 'New Gro&up', CmdLayerItem).TagFloat := 2;
  AddMenu(M, 'Delete Group, Keep Contents', CmdLayerItem).TagFloat := 3;
  AddMenu(M, 'Merge Group', CmdLayerItem).TagFloat := 4;
  AddMenu(M, 'Move into Group', CmdLayerItem).TagFloat := 5;
  AddMenu(M, 'Move out of Group', CmdLayerItem).TagFloat := 6;
  AddMenu(M, 'Create / Release &Clipping Mask', CmdLayerItem, scCtrl or scAlt or Ord('G')).TagFloat := 7;
  Sub := AddMenu(M, 'La&yer Mask', nil);
  AddMenu(Sub, '&Reveal All', CmdLayerItem).TagFloat := 8;
  AddMenu(Sub, '&Hide All', CmdLayerItem).TagFloat := 9;
  AddMenu(Sub, 'Reveal &Selection', CmdLayerItem).TagFloat := 10;
  AddMenu(Sub, 'Hide S&election', CmdLayerItem).TagFloat := 11;
  AddMenu(Sub, '-', nil);
  FMaskEditItem := AddMenu(Sub, '&Edit Mask (Paint on the Mask)', CmdMaskEditToggle, scCtrl or $DC);
  FMaskViewItem := AddMenu(Sub, '&View Mask Alone', CmdMaskViewToggle);
  AddMenu(Sub, 'E&nable / Disable', CmdLayerItem).TagFloat := 12;
  AddMenu(Sub, '&Link / Unlink', CmdLayerItem).TagFloat := 13;
  AddMenu(Sub, 'Load as Selec&tion', CmdLayerItem).TagFloat := 14;
  (* ---- maskcmd ---- *)
  AddMenu(Sub, 'Mask from Selecti&on', CmdLayerItem).TagFloat := 18;
  AddMenu(Sub, '&Invert Mask', CmdLayerItem).TagFloat := 17;
  AddMenu(Sub, 'Rese&t Mask', CmdLayerItem).TagFloat := 19;
  (* ---- end maskcmd ---- *)
  (* ---- maskfeather ---- *)
  AddMenu(Sub, '-', nil);
  AddMenu(Sub, 'Mask &Properties...', CmdMaskProperties);
  (* ---- end maskfeather ---- *)
  AddMenu(Sub, '-', nil);
  AddMenu(Sub, '&Apply', CmdLayerItem).TagFloat := 15;
  AddMenu(Sub, '&Delete', CmdLayerItem).TagFloat := 16;
  (* ---- end layers ---- *)
  (* ---- fxpsd ---- *)
  Sub := AddMenu(M, 'Layer E&ffects', nil);
  AddMenu(Sub, 'Layer &Effects...', CmdLayerFx);
  AddMenu(Sub, '-', nil);
  AddMenu(Sub, '&Copy Effects', CmdLayerFxCopy);
  AddMenu(Sub, '&Paste Effects', CmdLayerFxPaste);
  AddMenu(Sub, 'C&lear Effects', CmdLayerFxClear);
  (* ---- end fxpsd ---- *)
  (* ---- shapeedit ---- *)
  AddMenu(M, 'S&hape Properties...', CmdShapeProperties);
  (* ---- end shapeedit ---- *)
  AddMenu(M, '-', nil);
  AddMenu(M, '&Properties...', CmdObjProps);
  NeedItem(AddMenu(M, '&Align Center', CmdObjAlignCenter), cnTransform);
  AddPluginItems(M, 'Object');

  M := NeedItem(AddMenu(FMenu, 'Effe&cts', nil), cnDoc);
  AddMenu(M, '&Effects Gallery...', CmdEffectsGallery, scCtrl or scShift or Ord('F')); (* layers: Ctrl+G groups *)
  NeedItem(AddMenu(M, '&Repeat Last Effect', CmdRepeatEffect, scCtrl or Ord('F')), cnRepeat);
  AddMenu(M, '-', nil);
  Cats := TStringList.Create;
  try
    for I := 0 to FilterCount - 1 do
    begin
      Info := FilterInfo(I);
      CI := Cats.IndexOf(Info.Category);
      if CI < 0 then
      begin
        CI := Cats.Add(Info.Category);
        SetLength(CatItems, Cats.Count);
        CatItems[CI] := AddMenu(M, Info.Category, nil);
      end;
      Sub := CatItems[CI];
      if (Info.ParamCount > 0) or Info.UsesColor then
        It := AddMenu(Sub, Info.Name + '...', CmdEffect)
      else
        It := AddMenu(Sub, Info.Name, CmdEffect);
      It.TagFloat := I;
    end;
  finally
    Cats.Free;
  end;
  AddPluginItems(M, 'Effects');

  M := AddMenu(FMenu, '&View', nil);
  NeedItem(AddMenu(M, 'Zoom &In', CmdZoomIn, scCtrl or $BB), cnDoc);
  NeedItem(AddMenu(M, 'Zoom &Out', CmdZoomOut, scCtrl or $BD), cnDoc);
  NeedItem(AddMenu(M, 'Zoom to &Fit', CmdZoomFit, scCtrl or Ord('0')), cnDoc);
  NeedItem(AddMenu(M, '&Actual Pixels (100%)', CmdZoom100, scCtrl or Ord('1')), cnDoc);
  AddMenu(M, '-', nil);
  FGridItem := AddMenu(M, 'Show &Grid', CmdShowGrid, scCtrl or $DE);
  (* ---- rulers, guides and grid (guides workstream) ---- *)
  FGridItem.IsChecked := GuidePrefs.ShowGrid;
  FGridSnapItem := AddMenu(M, 'Snap to Gr&id', CmdSnapToGrid);
  FRulerItem := AddMenu(M, '&Rulers', CmdRulers, scCtrl or Ord('R'));
  Sub := AddMenu(M, 'G&uides', nil);
  FGuideShowItem := AddMenu(Sub, '&Show Guides', CmdShowGuides, scCtrl or $BA);
  FGuideLockItem := AddMenu(Sub, '&Lock Guides', CmdLockGuides);
  FGuideSnapItem := AddMenu(Sub, 'S&nap to Guides', CmdSnapToGuides);
  AddMenu(Sub, '-', nil);
  NeedItem(AddMenu(Sub, '&New Guide...', CmdNewGuide), cnDoc);
  NeedItem(AddMenu(Sub, '&Clear Guides', CmdClearGuides), cnDoc);
  AddMenu(M, 'Rulers, Guides && Grid Se&ttings...', CmdGuideSettings);
  SyncGuideMenu;
  (* ---- end rulers, guides and grid ---- *)
  FObjPalItem := AddMenu(M, 'Show &Objects Palette', CmdShowObjects);
  FObjPalItem.IsChecked := True;
  FHistItem2 := AddMenu(M, 'Show &History', CmdShowHistory);
  FHistItem2.IsChecked := True;
  FBrushItem := AddMenu(M, '&Brush Presets', CmdShowBrushes);
  FBrushItem.IsChecked := FShowBrushes;
  (* --- colour management --- *)
  FMonitorItem := AddMenu(M, 'Use &Monitor Colour Profile', CmdMonitorProfile);
  FMonitorItem.IsChecked := ColourSettings.UseMonitorProfile;
  (* --- end colour management --- *)
  Sub := AddMenu(M, 'Object &Thumbnails', nil);
  for I := 0 to 2 do
  begin
    case I of
      0: FThumbItems[I] := AddMenu(Sub, '&Small (32)', CmdThumbSize);
      1: FThumbItems[I] := AddMenu(Sub, '&Medium (48)', CmdThumbSize);
    else
      FThumbItems[I] := AddMenu(Sub, '&Large (72)', CmdThumbSize);
    end;
    FThumbItems[I].TagFloat := ThumbSizes[I];
    FThumbItems[I].IsChecked := ThumbSizes[I] = FThumbSize;
  end;
  if PanelCount > 0 then
  begin
    Sub := AddMenu(M, '&Panels', nil);
    SetLength(FPanelItems, PanelCount);
    for I := 0 to PanelCount - 1 do
    begin
      FPanelItems[I] := AddMenu(Sub, GetPanel(I).Caption, CmdTogglePanel);
      FPanelItems[I].TagFloat := I;
      (* Histogram and Channels show by default; the rest via View > Panels *)
      if FPanelOn.Values[GetPanel(I).Caption] <> '' then
        FPanelItems[I].IsChecked := FPanelOn.Values[GetPanel(I).Caption] = '1'
      else
        FPanelItems[I].IsChecked := SameText(GetPanel(I).Caption, 'Histogram') or
          SameText(GetPanel(I).Caption, 'Channels');
    end;
  end;
  AddPluginItems(M, 'View');

  AddPluginTopMenus;

  M := AddMenu(FMenu, '&Help', nil);
  AddMenu(M, '&About FMXPaint...', CmdAbout);
  AddPluginItems(M, 'Help');
  FMenu.Parent := Self; (* start20: now the native menu is built, once *)
end;

procedure TMainForm.BuildStatusBar;

  function L(X, W: Single): TLabel;
  begin
    Result := TLabel.Create(Self);
    Result.Parent := FStatus;
    Result.SetBounds(X, 2, W, 20);
    Result.Text := '';
  end;

begin
  FStatus := TStatusBar.Create(Self);
  FStatus.Parent := Self;
  FStatus.Align := TAlignLayout.Bottom;
  FStatus.Height := 24;
  FLblSize := L(8, 120);
  FLblZoom := L(130, 70);
  FLblPos := L(205, 100);
  FColorDot := TRectangle.Create(Self);
  FColorDot.Parent := FStatus;
  FColorDot.SetBounds(310, 5, 14, 14);
  FLblColor := L(330, 170);
  FLblMem := L(505, 140);
  FProgress := TProgressBar.Create(Self);
  FProgress.Parent := FStatus;
  FProgress.SetBounds(650, 5, 140, 14);
  FProgress.Min := 0;
  FProgress.Max := 100;
  FProgress.Visible := False;
  FLblMsg := L(800, 460);
  (* ---- layout21: lay the labels out to the bar's width (StatusResize) ---- *)
  FLblMsg.WordWrap := False;
  FLblMsg.Trimming := TTextTrimming.Character;
  FLblColor.WordWrap := False;
  FLblMem.WordWrap := False;
  FStatus.OnResize := StatusResize;
  (* ---- end layout21 ---- *)
end;

procedure TMainForm.BuildToolbox;
var
  T: TFPTool;
  I: Integer;
  B: TSpeedButton;
  P: TPath;
  Y: Single;
  SwapBtn, ResetBtn: TSpeedButton;
begin
  FToolPanel := TRectangle.Create(Self);
  FToolPanel.Parent := Self;
  FToolPanel.Align := TAlignLayout.Left;
  FToolPanel.Width := 76;
  FToolPanel.Fill.Color := $FFE4E6EA;
  FToolPanel.Stroke.Kind := TBrushKind.None;
  I := 0;
  for T := Low(TFPTool) to High(TFPTool) do
  begin
    B := TSpeedButton.Create(Self);
    B.Parent := FToolPanel;
    B.SetBounds(4 + (I mod 2) * 35, 4 + (I div 2) * 33, 33, 31);
    B.StaysPressed := True;
    B.GroupName := 'lumtools';
    B.Tag := Ord(T);
    B.Hint := ToolHint(T);
    B.ShowHint := True;
    B.OnClick := ToolBtnClick;
    P := TPath.Create(Self);
    P.Parent := B;
    P.HitTest := False;
    P.SetBounds(6, 5, 21, 21);
    P.WrapMode := TPathWrapMode.Fit;
    P.Data.Data := ToolGlyphs[T];
    P.Stroke.Kind := TBrushKind.Solid;
    P.Stroke.Color := $FF263238;
    P.Stroke.Thickness := 1.6;
    if T in FilledGlyphs then
    begin
      P.Fill.Kind := TBrushKind.Solid;
      P.Fill.Color := $FF5C8DD6;
    end
    else
      P.Fill.Kind := TBrushKind.None;
    FToolBtns[T] := B;
    Inc(I);
  end;
  Y := 4 + ((I + 1) div 2) * 33 + 8;
  FSecondarySw := TRectangle.Create(Self);
  FSecondarySw.Parent := FToolPanel;
  FSecondarySw.SetBounds(30, Y + 18, 34, 34);
  FSecondarySw.Stroke.Color := TAlphaColors.Black;
  FSecondarySw.Hint := 'Secondary colour - click to change';
  FSecondarySw.ShowHint := True;
  FSecondarySw.OnClick := SecondaryClick;
  FPrimarySw := TRectangle.Create(Self);
  FPrimarySw.Parent := FToolPanel;
  FPrimarySw.SetBounds(8, Y, 34, 34);
  FPrimarySw.Stroke.Color := TAlphaColors.Black;
  FPrimarySw.Hint := 'Primary colour - click to change';
  FPrimarySw.ShowHint := True;
  FPrimarySw.OnClick := PrimaryClick;
  SwapBtn := TSpeedButton.Create(Self);
  SwapBtn.Parent := FToolPanel;
  SwapBtn.SetBounds(46, Y - 2, 22, 20);
  SwapBtn.Text := '';
  P := TPath.Create(Self);
  P.Parent := SwapBtn;
  P.HitTest := False;
  P.SetBounds(4, 3, 14, 14);
  P.WrapMode := TPathWrapMode.Fit;
  P.Data.Data := GlyphSwap;
  P.Stroke.Color := $FF263238;
  P.Stroke.Thickness := 1.4;
  P.Fill.Kind := TBrushKind.None;
  SwapBtn.Hint := 'Swap colours (X)';
  SwapBtn.ShowHint := True;
  SwapBtn.OnClick := SwapClick;
  ResetBtn := TSpeedButton.Create(Self);
  ResetBtn.Parent := FToolPanel;
  ResetBtn.SetBounds(4, Y + 38, 22, 20);
  ResetBtn.Text := 'D';
  ResetBtn.Hint := 'Default colours (black / white)';
  ResetBtn.ShowHint := True;
  ResetBtn.OnClick := ResetColorsClick;
  FComboColor := TComboColorBox.Create(Self);
  FComboColor.Parent := FToolPanel;
  FComboColor.SetBounds(4, Y + 62, 68, 24);
  FComboColor.Hint := 'Quick primary colour';
  FComboColor.ShowHint := True;
  FComboColor.OnChange := ComboColorChange;
  (* ---- layout21: the content moves into a vertical scroll box, so on a
     short window the toolbox ends above the prompt bar and the status bar
     (it used to paint past its own bottom edge, over them) and the rest of
     its tools are a scroll away; the panel widens by the scroll bar while
     one is needed, so it never covers the second column of buttons *)
  FToolContentH := Y + 62 + 24 + 6;
  FToolScroll := TVertScrollBox.Create(Self);
  FToolScroll.Parent := FToolPanel;
  FToolScroll.Align := TAlignLayout.Client;
  while FToolPanel.ChildrenCount > 1 do
  begin
    if FToolPanel.Children[0] = FToolScroll then
      FToolPanel.Children[1].Parent := FToolScroll
    else
      FToolPanel.Children[0].Parent := FToolScroll;
  end;
  FToolPanel.OnResize := ToolPanelResize;
  (* ---- end layout21 ---- *)
end;

(* ---- layout21 ---- *)
procedure TMainForm.ToolPanelResize(Sender: TObject);
var
  W: Single;
begin
  if FToolScroll = nil then Exit;
  W := 76;
  if FToolPanel.Height < FToolContentH then W := 76 + 12;
  if Abs(FToolPanel.Width - W) > 0.5 then FToolPanel.Width := W;
end;

(* the status bar's fields from the left; the message takes what is left,
   and on a narrow window the undo memory and then the colour readout give
   way to it (they used to sit at fixed places past the window's edge) *)
procedure TMainForm.StatusResize(Sender: TObject);
const
  MinMsg = 200;
var
  W, X: Single;
  ShowMem, ShowColor: Boolean;
begin
  if (FStatus = nil) or (FLblMsg = nil) then Exit;
  W := FStatus.Width;
  ShowColor := True;
  ShowMem := True;
  (* fixed part: size 8..128, zoom 130..200, pos 205..305, colour 310..500,
     memory 505..645, progress 650..790, message from 800 *)
  if W - 800 < MinMsg then ShowMem := False;
  if W - 800 + 145 < MinMsg then ShowColor := False;
  FLblMem.Visible := ShowMem;
  FColorDot.Visible := ShowColor;
  FLblColor.Visible := ShowColor;
  X := 310;
  if ShowColor then X := 505;
  if ShowMem then X := X + 145;
  FProgress.Position.X := X;
  X := X + 150;
  FLblMsg.SetBounds(X, 2, Max(40, W - X - 8), 20);
end;
(* ---- end layout21 ---- *)

procedure TMainForm.BuildPropBar;
begin
  FPropBar := TRectangle.Create(Self);
  FPropBar.Parent := Self;
  FPropBar.Align := TAlignLayout.Top;
  FPropBar.Height := 40;
  FPropBar.Fill.Color := $FFF0F1F4;
  FPropBar.Stroke.Kind := TBrushKind.None;
end;

procedure TMainForm.BuildRightPanel;
var
  Bar: TLayout;
  L: TLabel;
  M: TBlendMode;
  K: TToolKind;
  Txt: TLayout;

  function Btn(const Glyph, AHint: string; X: Single; Handler: TNotifyEvent;
    Filled: Boolean = False): TSpeedButton;
  var
    P: TPath;
  begin
    Result := TSpeedButton.Create(Self);
    Result.Parent := Bar;
    Result.SetBounds(X, 2, 34, 24);
    Result.Text := '';
    Result.Hint := AHint;
    Result.ShowHint := True;
    Result.OnClick := Handler;
    P := TPath.Create(Self);
    P.Parent := Result;
    P.HitTest := False;
    P.SetBounds(10, 5, 14, 14);
    P.WrapMode := TPathWrapMode.Fit;
    P.Data.Data := Glyph;
    P.Stroke.Color := $FF263238;
    P.Stroke.Thickness := 1.5;
    if Filled then
    begin
      P.Fill.Kind := TBrushKind.Solid;
      P.Fill.Color := $FF37474F;
    end
    else
      P.Fill.Kind := TBrushKind.None;
  end;

begin
  FRightPanel := TRectangle.Create(Self);
  FRightPanel.Parent := Self;
  FRightPanel.Align := TAlignLayout.Right;
  FRightPanel.Width := 264;
  FRightPanel.Fill.Color := $FFE4E6EA;
  FRightPanel.Stroke.Kind := TBrushKind.None;
  FSplitter := TSplitter.Create(Self);
  FSplitter.Parent := Self;
  FSplitter.Align := TAlignLayout.Right;
  FSplitter.Width := 4;

  (* Undo History and Brushes share a tab control at the bottom *)
  FBottomTabs := TTabControl.Create(Self);
  FBottomTabs.Parent := FRightPanel;
  FBottomTabs.Align := TAlignLayout.Bottom;
  FBottomTabs.Height := 300;
  FBottomTabs.Margins.Rect := RectF(2, 2, 2, 2);
  FHistTab := TTabItem.Create(FBottomTabs);
  FHistTab.Parent := FBottomTabs;
  FHistTab.Text := 'Undo History';
  FBrushTab := TTabItem.Create(FBottomTabs);
  FBrushTab.Parent := FBottomTabs;
  FBrushTab.Text := 'Brushes';
  FHistList := TListBox.Create(Self);
  FHistList.Parent := FHistTab;
  FHistList.Align := TAlignLayout.Client;
  FHistList.Margins.Rect := RectF(2, 2, 2, 2);
  FHistList.OnChange := HistListChange;
  FBrushPanel := TBrushPanel.Create(Self);
  FBrushPanel.Parent := FBrushTab;
  FBrushPanel.Align := TAlignLayout.Client;
  for K := Low(TToolKind) to High(TToolKind) do
    FBrushPanel.ToolGlyph[K] := ToolGlyphs[KindToFPTool(K)];
  FBrushPanel.OnApply := BrushPresetApply;
  FBrushPanel.OnCurrentBrush := BrushPresetCurrent;
  FBrushPanel.OnMessage := BrushPresetMsg;
  FBrushPanel.SetColor(FTools.Primary);
  FBrushPanel.LoadPresets;
  (* start20: the Brushes tab builds its rows (a rendered preview per
     preset) when it is first shown, in BottomTabsChange *)
  BuildPluginPanels;
  FBottomTabs.ActiveTab := FHistTab;
  FBottomTabs.OnChange := BottomTabsChange;

  (* objects palette *)
  FObjPanel := TLayout.Create(Self);
  FObjPanel.Parent := FRightPanel;
  FObjPanel.Align := TAlignLayout.Client;
  L := TLabel.Create(Self);
  L.Parent := FObjPanel;
  L.Align := TAlignLayout.Top;
  L.Height := 22;
  L.Text := '  Objects';
  (* ---- adjustment layers: 'New adjustment layer' button in the header ---- *)
  L.HitTest := True;
  Bar := TLayout.Create(Self);
  Bar.Parent := L;
  Bar.Align := TAlignLayout.Right;
  Bar.Width := 40;
  Need(Btn(GlyphAdjust, 'New adjustment layer', 2, ObjAdjustBtnClick, True), cnDoc).Height := 20;
  (* ---- end adjustment layers ---- *)
  Bar := TLayout.Create(Self);
  Bar.Parent := FObjPanel;
  Bar.Align := TAlignLayout.Bottom;
  Bar.Height := 28;
  Need(Btn(GlyphPlus, 'New object', 4, CmdObjNew), cnDoc);
  Need(Btn(GlyphDup, 'Duplicate object', 40, CmdObjDuplicate), cnDoc);
  Need(Btn(GlyphDelete, 'Delete object', 76, CmdObjDelete), cnTwoObjects);
  Need(Btn(GlyphUp, 'Bring forward', 112, CmdObjForward, True), cnForward);
  Need(Btn(GlyphDown, 'Send backward', 148, CmdObjBackward, True), cnBackward);
  Need(Btn(GlyphProps, 'Object properties', 184, CmdObjProps, True), cnDoc);
  Need(Btn(GlyphMerge, 'Merge down', 220, CmdObjMergeDown), cnMergeDown);
  Bar := TLayout.Create(Self);
  Bar.Parent := FObjPanel;
  Bar.Align := TAlignLayout.Bottom;
  Bar.Height := 84; (* blendopt: 56 + the Fill row *)
  L := TLabel.Create(Self);
  L.Parent := Bar;
  L.SetBounds(6, 2, 60, 22);
  L.Text := 'Opacity';
  FObjOpacity := TTrackBar.Create(Self);
  FObjOpacity.Parent := Bar;
  FObjOpacity.SetBounds(66, 4, 140, 20);
  FObjOpacity.Min := 0;
  FObjOpacity.Max := 100;
  FObjOpacity.Frequency := 1;
  FObjOpacity.Value := 100;
  FObjOpacity.OnChange := ObjOpacityChange;
  FObjOpacityLbl := TLabel.Create(Self);
  FObjOpacityLbl.Parent := Bar;
  FObjOpacityLbl.SetBounds(212, 2, 44, 22);
  FObjOpacityLbl.Text := '100%';
  L := TLabel.Create(Self);
  L.Parent := Bar;
  L.SetBounds(6, 30, 60, 22);
  L.Text := 'Merge';
  FObjBlend := TComboBox.Create(Self);
  FObjBlend.Parent := Bar;
  FObjBlend.SetBounds(66, 28, 140, 24);
  FillBlendCombo(False); (* layers: Photoshop's order, Pass Through for groups *)
  FObjBlend.OnChange := ObjBlendChange;
  (* ---- blendopt ---- fill opacity (ImgBlendOpts) *)
  L := TLabel.Create(Self);
  L.Parent := Bar;
  L.SetBounds(6, 58, 60, 22);
  L.Text := 'Fill';
  FObjFill := TTrackBar.Create(Self);
  FObjFill.Parent := Bar;
  FObjFill.SetBounds(66, 60, 140, 20);
  FObjFill.Min := 0;
  FObjFill.Max := 100;
  FObjFill.Frequency := 1;
  FObjFill.Value := 100;
  FObjFill.Hint := 'Fill opacity: fades the object''s own pixels, not its layer effects';
  FObjFill.ShowHint := True;
  FObjFill.Tracking := False; (* OnChange once released; OnTracking while dragged *)
  FObjFill.OnTracking := ObjFillTracking;
  FObjFill.OnChange := ObjFillChange;
  FObjFillLbl := TLabel.Create(Self);
  FObjFillLbl.Parent := Bar;
  FObjFillLbl.SetBounds(212, 58, 44, 22);
  FObjFillLbl.Text := '100%';
  (* ---- end blendopt ---- *)
  (* the selection mask, shown under the object rows while a mask exists *)
  FMaskRow := TRectangle.Create(Self);
  FMaskRow.Parent := FObjPanel;
  FMaskRow.Align := TAlignLayout.Bottom;
  FMaskRow.Height := FThumbSize + 8;
  FMaskRow.Margins.Rect := RectF(4, 0, 4, 2);
  FMaskRow.Fill.Color := $FFF4F5F7;
  FMaskRow.Stroke.Color := $FFC8CCD2;
  FMaskRow.Visible := False;
  FMaskRow.Hint := 'Selection mask (white = selected)';
  FMaskRow.ShowHint := True;
  FMaskImg := TImage.Create(Self);
  FMaskImg.Parent := FMaskRow;
  FMaskImg.HitTest := False;
  FMaskImg.Align := TAlignLayout.Left;
  FMaskImg.Width := FThumbSize;
  FMaskImg.Margins.Rect := RectF(26, 4, 6, 4);
  FMaskImg.WrapMode := TImageWrapMode.Center;
  Txt := TLayout.Create(Self);
  Txt.Parent := FMaskRow;
  Txt.Align := TAlignLayout.Client;
  Txt.HitTest := False;
  Txt.Padding.Rect := RectF(0, Max(0, (FThumbSize + 8 - 36) / 2), 0, 0);
  FMaskTxt := Txt;
  L := TLabel.Create(Self);
  L.Parent := Txt;
  L.HitTest := False;
  L.Position.Y := 0;
  L.Align := TAlignLayout.Top;
  L.Height := 18;
  L.Text := 'Mask';
  L.StyledSettings := L.StyledSettings - [TStyledSetting.Style];
  L.TextSettings.Font.Style := [TFontStyle.fsBold];
  FMaskInfo := TLabel.Create(Self);
  FMaskInfo.Parent := Txt;
  FMaskInfo.HitTest := False;
  FMaskInfo.Position.Y := 40;
  FMaskInfo.Align := TAlignLayout.Top;
  FMaskInfo.Height := 16;
  FMaskInfo.StyledSettings := FMaskInfo.StyledSettings - [TStyledSetting.Size, TStyledSetting.FontColor];
  FMaskInfo.TextSettings.Font.Size := 10;
  FMaskInfo.TextSettings.FontColor := $FF606060;
  FObjList := TListBox.Create(Self);
  FObjList.Parent := FObjPanel;
  FObjList.Align := TAlignLayout.Client;
  FObjList.Margins.Rect := RectF(4, 0, 4, 4);
  FObjList.ItemHeight := FThumbSize + 8;
  FObjList.OnChange := ObjListChange;
  FObjList.OnDblClick := ObjListDblClick;
  (* rows are reordered by dragging; a press on the list outside the row
     children arrives here, a press on a row at the row *)
  FObjList.OnMouseDown := ObjRowMouseDown;
  FObjList.OnMouseMove := ObjRowMouseMove;
  FObjList.OnMouseUp := ObjRowMouseUp;
  (* drag feedback lives on the form so it is drawn above every panel *)
  FRowLine := TRectangle.Create(Self);
  FRowLine.Parent := Self;
  FRowLine.HitTest := False;
  FRowLine.Visible := False;
  FRowLine.Height := 3;
  FRowLine.Fill.Color := $FF1E6FD9;
  FRowLine.Stroke.Kind := TBrushKind.None;
  FRowGhost := TImage.Create(Self);
  FRowGhost.Parent := Self;
  FRowGhost.HitTest := False;
  FRowGhost.Visible := False;
  FRowGhost.Opacity := 0.6;
  FRowGhost.WrapMode := TImageWrapMode.Stretch;
  FRowScroll := TTimer.Create(Self);
  FRowScroll.Enabled := False;
  FRowScroll.Interval := 40;
  FRowScroll.OnTimer := ObjRowScrollTick;
  LayoutRightPanel;
end;

procedure TMainForm.LayoutRightPanel;
var
  ObjOn, HistOn, BrushOn, PanOn, AnyOn: Boolean;
  I: Integer;
  First: TTabItem;
begin
  if FBottomTabs = nil then Exit;
  ObjOn := (FObjPalItem = nil) or FObjPalItem.IsChecked;
  HistOn := (FHistItem = nil) or FHistItem.IsChecked;
  BrushOn := FShowBrushes;
  FHistTab.Visible := HistOn;
  FBrushTab.Visible := BrushOn;
  PanOn := False;
  for I := 0 to High(FPanelTabs) do
  begin
    FPanelTabs[I].Visible := (I <= High(FPanelItems)) and FPanelItems[I].IsChecked;
    PanOn := PanOn or FPanelTabs[I].Visible;
  end;
  AnyOn := HistOn or BrushOn or PanOn;
  FBottomTabs.Visible := AnyOn;
  if AnyOn and ((FBottomTabs.ActiveTab = nil) or not FBottomTabs.ActiveTab.Visible) then
  begin
    First := nil;
    for I := 0 to FBottomTabs.TabCount - 1 do
      if (First = nil) and FBottomTabs.Tabs[I].Visible then First := FBottomTabs.Tabs[I];
    if First <> nil then FBottomTabs.ActiveTab := First;
  end;
  if FObjPanel <> nil then FObjPanel.Visible := ObjOn;
  if ObjOn then
  begin
    FBottomTabs.Align := TAlignLayout.Bottom;
    FBottomTabs.Height := 300;
  end
  else
    FBottomTabs.Align := TAlignLayout.Client;
  FRightPanel.Visible := ObjOn or AnyOn;
  FSplitter.Visible := FRightPanel.Visible;
end;

(* ---------- property bar ---------- *)

function TMainForm.PBLabel(const S: string; W: Single): TLabel;
begin
  Result := TLabel.Create(FPropBar);
  Result.Parent := FPropBar;
  if W <= 0 then W := Max(20, Length(S) * 7 + 6);
  Result.SetBounds(FPropX, 9, W, 22);
  Result.Text := S;
  FPropX := FPropX + W + 2;
end;

function TMainForm.PBTrack(const ACaption: string; AMin, AMax, AValue: Single; ATag: Integer; W: Single): TTrackBar;
begin
  PBLabel(ACaption);
  Result := TTrackBar.Create(FPropBar);
  Result.Parent := FPropBar;
  Result.SetBounds(FPropX, 11, W, 20);
  Result.Min := AMin;
  Result.Max := AMax;
  Result.Frequency := 1;
  Result.Value := AValue;
  Result.Tag := ATag;
  Result.OnChange := PropChange;
  FPropX := FPropX + W + 2;
  FPropVal[ATag] := PBLabel('', 40);
  FPropX := FPropX + 8;
end;

function TMainForm.PBCombo(const ACaption: string; const Items: array of string; Index, ATag: Integer; W: Single): TComboBox;
var
  I: Integer;
begin
  PBLabel(ACaption);
  Result := TComboBox.Create(FPropBar);
  Result.Parent := FPropBar;
  Result.SetBounds(FPropX, 8, W, 24);
  for I := 0 to High(Items) do Result.Items.Add(Items[I]);
  Result.ItemIndex := Index;
  Result.Tag := ATag;
  Result.OnChange := PropChange;
  FPropX := FPropX + W + 10;
end;

function TMainForm.PBCheck(const ACaption: string; Checked: Boolean; ATag: Integer): TCheckBox;
var
  W: Single;
begin
  W := Length(ACaption) * 7 + 30;
  Result := TCheckBox.Create(FPropBar);
  Result.Parent := FPropBar;
  Result.SetBounds(FPropX, 9, W, 22);
  Result.Text := ACaption;
  Result.IsChecked := Checked;
  Result.Tag := ATag;
  Result.OnChange := PropChange;
  FPropX := FPropX + W + 8;
end;

function TMainForm.PBButton(const ACaption: string; ATag: Integer): TButton;
var
  W: Single;
begin
  W := Length(ACaption) * 7 + 24;
  Result := TButton.Create(FPropBar);
  Result.Parent := FPropBar;
  Result.SetBounds(FPropX, 6, W, 28);
  Result.Text := ACaption;
  Result.Tag := ATag;
  Result.OnClick := PropChange;
  FPropX := FPropX + W + 8;
end;

procedure TMainForm.SetPropVal(ATag: Integer; const S: string);
begin
  if (ATag >= 0) and (ATag <= High(FPropVal)) and (FPropVal[ATag] <> nil) then
    FPropVal[ATag].Text := S;
end;

procedure TMainForm.SelectTool(T: TFPTool);
var
  B: TBrushSettings;
  L: TLabel;
  I: Integer;
  K: TGradientKind;
  GK: array of string;
  Shapes: array of string;
  S: TBrushShape;
begin
  FTools.Tool := T;
  FToolBtns[T].IsPressed := True;
  FFillingProp := True;
  try
    while FPropBar.ChildrenCount > 0 do FPropBar.Children[0].Free;
    for I := 0 to High(FPropVal) do FPropVal[I] := nil;
    FSizeTrack := nil;
    FPropX := 8;
    L := PBLabel(ToolName(T), 120);
    L.StyledSettings := L.StyledSettings - [TStyledSetting.Style];
    L.TextSettings.Font.Style := [TFontStyle.fsBold];
    B := FTools.Brushes[T];
    case T of
      ltPaint, ltAirbrush, ltEraser, ltClone, ltHeal, ltSpotHeal, ltSmudge, ltBlur, ltSharpen,
      ltLighten, ltDarken, ltTint, ltColorReplace:
        begin
          FSizeTrack := PBTrack('Size', 1, 300, B.Size, PT_SIZE);
          PBTrack('Hardness', 0, 100, B.Hardness * 100, PT_HARD, 70);
          PBTrack('Opacity', 1, 100, Round(B.Opacity * 100 / 255), PT_BOPAC, 70);
          if T in [ltAirbrush, ltSmudge, ltBlur, ltSharpen, ltLighten, ltDarken, ltTint, ltClone] then
            PBTrack('Flow', 1, 100, Round(B.Flow * 100 / 255), PT_FLOW, 70);
          SetLength(Shapes, 0);
          for S := Low(TBrushShape) to High(TBrushShape) do
          begin
            SetLength(Shapes, Length(Shapes) + 1);
            Shapes[High(Shapes)] := BrushShapeName(S);
          end;
          PBCombo('Shape', Shapes, Ord(B.Shape), PT_SHAPE, 100);
          PBTrack('Spacing', 1, 100, Round(B.Spacing * 100), PT_SPACING, 60);
          if T in [ltClone, ltHeal] then PBLabel('Alt-click or Ctrl-click sets the source');
          if T = ltSpotHeal then PBLabel('Paint over a blemish; it is healed on release');
        end;
      ltMaskPaint:
        begin
          FSizeTrack := PBTrack('Size', 1, 300, B.Size, PT_SIZE);
          PBTrack('Hardness', 0, 100, B.Hardness * 100, PT_HARD, 70);
          PBLabel('Paint adds to the mask, Alt or right button removes');
        end;
      ltMaskRect, ltMaskEllipse:
        begin
          PBCombo('Mode', ['New', 'Add', 'Subtract', 'Intersect'], Ord(FTools.Options.MaskOp), PT_MASKOP, 90);
          PBTrack('Feather', 0, 100, FTools.Options.Feather, PT_FEATHER, 70);
          (* fixed ratio / fixed size (FPGuides) *)
          if CurDoc <> nil then I := CurDoc.DPI else I := 96;
          FPropX := AddMarqueeOptions(FPropBar, FPropX, I, MarqueeOptionsChanged);
          PBLabel('Start with Shift/Alt: add/subtract; then Shift: square, Alt: from centre');
        end;
      ltMaskLasso, ltMaskPolygon:
        begin
          PBCombo('Mode', ['New', 'Add', 'Subtract', 'Intersect'], Ord(FTools.Options.MaskOp), PT_MASKOP, 90);
          PBTrack('Feather', 0, 100, FTools.Options.Feather, PT_FEATHER, 90);
          PBLabel('Shift = add, Alt = subtract');
        end;
      ltMagicWand:
        begin
          PBCombo('Mode', ['New', 'Add', 'Subtract', 'Intersect'], Ord(FTools.Options.MaskOp), PT_MASKOP, 90);
          PBTrack('Tolerance', 0, 255, FTools.Options.Tolerance, PT_TOL, 100);
          PBCheck('Contiguous', FTools.Options.Contiguous, PT_CONTIG);
        end;
      ltColorRange:
        begin
          PBCombo('Mode', ['New', 'Add', 'Subtract', 'Intersect'], Ord(FTools.Options.MaskOp), PT_MASKOP, 90);
          PBTrack('Tolerance', 0, 255, FTools.Options.Tolerance, PT_TOL, 100);
        end;
      ltFill:
        begin
          PBTrack('Tolerance', 0, 255, FTools.Options.Tolerance, PT_TOL, 100);
          PBTrack('Opacity', 1, 100, Round(FTools.Options.Opacity * 100 / 255), PT_OPAC, 80);
          PBCheck('Sample all objects', FTools.Options.SampleMerged, PT_MERGED);
        end;
      ltGradient:
        begin
          SetLength(GK, 0);
          for K := Low(TGradientKind) to High(TGradientKind) do
          begin
            SetLength(GK, Length(GK) + 1);
            GK[High(GK)] := GradientKindName(K);
          end;
          PBCombo('Type', GK, Ord(FTools.Options.GradientKind), PT_GRADKIND, 120);
          PBTrack('Repeats', 1, 20, FTools.Options.Repeats, PT_REPEATS, 80);
          PBTrack('Opacity', 1, 100, Round(FTools.Options.Opacity * 100 / 255), PT_OPAC, 80);
          PBLabel('Primary to secondary; right-drag reverses');
        end;
      ltLine:
        begin
          PBTrack('Width', 1, 100, FTools.Options.LineWidth, PT_LINEW, 100);
          PBTrack('Opacity', 1, 100, Round(FTools.Options.Opacity * 100 / 255), PT_OPAC, 80);
        end;
      ltRectShape, ltEllipseShape, ltPolygonShape:
        begin
          PBTrack('Line width', 1, 100, FTools.Options.LineWidth, PT_LINEW, 100);
          PBCheck('Filled', FTools.Options.Filled, PT_FILLED);
          PBTrack('Opacity', 1, 100, Round(FTools.Options.Opacity * 100 / 255), PT_OPAC, 80);
          PBCheck('Shape layer', FTools.Options.ShapeLayer, PT_SHAPELAYER); (* shapeedit *)
        end;
      ltCrop:
        begin
          PBButton('Crop', PT_CROPOK);
          PBButton('Cancel', PT_CROPCANCEL);
          if CurDoc <> nil then I := CurDoc.DPI else I := 96;
          FPropX := AddMarqueeOptions(FPropBar, FPropX, I, MarqueeOptionsChanged);
          PBLabel('Drag a rectangle; Enter or double-click crops');
        end;
      ltPicker: PBLabel('Drag to move, handles resize (Shift keeps aspect, Alt from centre), ' +
        'knob or outside a corner rotates (Shift snaps 15'#$B0'), arrows nudge');
      ltHand: PBLabel('Drag to scroll. Space-drag or middle button works with any tool');
      ltZoom: PBLabel('Click zooms in, Alt-click or right-click zooms out, drag a box to zoom to it');
      ltEyedropper: PBLabel('Left click: primary colour, right click: secondary colour');
      (* ---- livetext ---- *)
      ltText: FPropX := AddTextOptions(FPropBar, FPropX);
      (* ---- end livetext ---- *)
    end;
  finally
    FFillingProp := False;
  end;
  (* fill in the value labels *)
  for I := 0 to FPropBar.ChildrenCount - 1 do
    if FPropBar.Children[I] is TTrackBar then
      PropChange(FPropBar.Children[I]);
end;

procedure TMainForm.PropChange(Sender: TObject);
var
  T: TFPTool;
  Tag: Integer;
  V: Single;
  Idx: Integer;
  Chk: Boolean;
begin
  T := FTools.Tool;
  Tag := TFmxObject(Sender).Tag;
  V := 0; Idx := -1; Chk := False;
  if Sender is TTrackBar then V := TTrackBar(Sender).Value
  else if Sender is TComboBox then Idx := TComboBox(Sender).ItemIndex
  else if Sender is TCheckBox then Chk := TCheckBox(Sender).IsChecked;
  case Tag of
    PT_SIZE: begin SetPropVal(Tag, IntToStr(Round(V))); if not FFillingProp then FTools.SetBrushSize(V); end;
    PT_HARD: begin SetPropVal(Tag, Format('%d%%', [Round(V)])); FTools.Brushes[T].Hardness := V / 100; end;
    PT_BOPAC: begin SetPropVal(Tag, Format('%d%%', [Round(V)])); FTools.Brushes[T].Opacity := EnsureRange(Round(V * 2.55), 1, 255); end;
    PT_FLOW: begin SetPropVal(Tag, Format('%d%%', [Round(V)])); FTools.Brushes[T].Flow := EnsureRange(Round(V * 2.55), 1, 255); end;
    PT_SHAPE: if Idx >= 0 then FTools.Brushes[T].Shape := TBrushShape(Idx);
    PT_SPACING: begin SetPropVal(Tag, Format('%d%%', [Round(V)])); FTools.Brushes[T].Spacing := Max(0.01, V / 100); end;
    PT_TOL: begin SetPropVal(Tag, IntToStr(Round(V))); FTools.Options.Tolerance := Round(V); end;
    PT_CONTIG: FTools.Options.Contiguous := Chk;
    PT_MERGED: FTools.Options.SampleMerged := Chk;
    PT_MASKOP: if Idx >= 0 then FTools.Options.MaskOp := TMaskOp(Idx);
    PT_FEATHER: begin SetPropVal(Tag, IntToStr(Round(V))); FTools.Options.Feather := Round(V); end;
    PT_GRADKIND: if Idx >= 0 then FTools.Options.GradientKind := TGradientKind(Idx);
    PT_REPEATS: begin SetPropVal(Tag, IntToStr(Round(V))); FTools.Options.Repeats := Max(1, Round(V)); end;
    PT_LINEW: begin SetPropVal(Tag, IntToStr(Round(V))); FTools.Options.LineWidth := Max(1, V); end;
    PT_FILLED: FTools.Options.Filled := Chk;
    PT_SHAPELAYER: FTools.Options.ShapeLayer := Chk; (* shapeedit *)
    PT_OPAC: begin SetPropVal(Tag, Format('%d%%', [Round(V)])); FTools.Options.Opacity := EnsureRange(Round(V * 2.55), 1, 255); end;
    PT_CROPOK: if not FFillingProp then FTools.CommitCrop;
    PT_CROPCANCEL: if not FFillingProp then FTools.Cancel;
  end;
end;

(* ---------- documents ---------- *)

function TMainForm.Current: TDocTab;
begin
  Result := nil;
  if (FTabs <> nil) and (FTabs.ActiveTab <> nil) and (FTabs.ActiveTab.TagObject is TDocTab) then
    Result := TDocTab(FTabs.ActiveTab.TagObject);
end;

function TMainForm.CurDoc: TImgDocument;
var
  T: TDocTab;
begin
  T := Current;
  if T <> nil then Result := T.Doc else Result := nil;
end;

function TMainForm.TabOfDoc(D: TImgDocument): TDocTab;
var
  T: TDocTab;
begin
  for T in FDocs do
    if T.Doc = D then Exit(T);
  Result := nil;
end;

function TMainForm.AddDocument(D: TImgDocument; const ATitle: string): TDocTab;
begin
  Result := TDocTab.Create;
  Result.Doc := D;
  if ATitle <> '' then Result.Title := ATitle
  else if D.FileName <> '' then Result.Title := ExtractFileName(D.FileName)
  else
  begin
    Inc(FUntitled);
    Result.Title := Format('Untitled-%d', [FUntitled]);
  end;
  Result.Undo := TUndoStack.Create(D);
  Result.Undo.OnChange := UndoChanged;
  D.OnChange := DocChanged;
  (* ---- ui20 ---- a header with a close button *)
  Result.Tab := TDocTabItem.Create(FTabs);
  TDocTabItem(Result.Tab).OnCloseRequest := TabCloseRequest;
  (* ---- end ui20 ---- *)
  Result.Tab.Parent := FTabs;
  Result.Tab.Text := Result.Title;
  Result.Tab.TagObject := Result;
  Result.View := TFPView.Create(Result.Tab);
  Result.View.Parent := Result.Tab;
  Result.View.Align := TAlignLayout.Client;
  Result.View.OnViewMouseDown := ViewMouseDown;
  Result.View.OnViewMouseMove := ViewMouseMove;
  Result.View.OnViewMouseUp := ViewMouseUp;
  Result.View.OnZoomChanged := ViewZoomChanged;
  Result.View.OnGuideEdit := ViewGuideEdit;
  Result.View.OnGuidesChanged := ViewGuidesChanged;
  Result.View.OnRulerMenu := ViewRulerMenu;
  Result.View.OnGuideStatus := ViewGuideStatus;
  Result.View.SetDocument(D);
  if FGridItem <> nil then Result.View.ShowGrid := FGridItem.IsChecked;
  FDocs.Add(Result);
  FTabs.ActiveTab := Result.Tab;
  ActivateTab(Result);
  Result.View.RequestFit;
  Result.KnownW := D.Width;
  Result.KnownH := D.Height;
end;

procedure TMainForm.ActivateTab(T: TDocTab);
begin
  if T = nil then
  begin
    FTools.Detach;
    RefreshAll;
    Exit;
  end;
  FOpacitySession := nil;
  FTools.Attach(T.Doc, T.View, T.Undo);
  FNeedPanels := True;
  RefreshAll;
end;

procedure TMainForm.TabsChange(Sender: TObject);
begin
  ActivateTab(Current);
end;

function TMainForm.ConfirmSave(T: TDocTab): Boolean;
var
  R: TModalResult;
begin
  Result := True;
  if (T = nil) or not T.Doc.Modified then Exit;
  R := mrCancel;
  TDialogService.MessageDialog('Save changes to "' + T.Title + '"?',
    TMsgDlgType.mtConfirmation, [TMsgDlgBtn.mbYes, TMsgDlgBtn.mbNo, TMsgDlgBtn.mbCancel],
    TMsgDlgBtn.mbYes, 0,
    procedure(const AResult: TModalResult)
    begin
      R := AResult;
    end);
  case R of
    mrYes: Result := SaveTab(T, False);
    mrNo: Result := True;
  else
    Result := False;
  end;
end;

(* ---- ui20 ---- closes any tab, the active one or not. T leaves FDocs
   and the neighbour is made active BEFORE the header is freed, so the tab
   control's OnChange (and the RefreshAll it runs) never sees a half-freed
   tab, and the thumbnail cache forgets T's objects while they still exist. *)
function TMainForm.CloseTab(T: TDocTab): Boolean;
var
  Idx: Integer;
  WasActive: Boolean;
  Next: TDocTab;
begin
  Result := False;
  if (T = nil) or (FDocs.IndexOf(T) < 0) then Exit;
  WasActive := Current = T;
  if T.Doc.Modified and not WasActive then
  begin
    (* show the image the save question is about *)
    FTabs.ActiveTab := T.Tab;
    WasActive := Current = T;
  end;
  if not ConfirmSave(T) then Exit;
  Idx := FDocs.IndexOf(T);
  if Idx < 0 then Exit;
  if WasActive then
  begin
    if Idx + 1 < FDocs.Count then Next := FDocs[Idx + 1]
    else if Idx > 0 then Next := FDocs[Idx - 1]
    else Next := nil;
    FTools.Detach;
  end
  else
    Next := Current;
  T.Doc.OnChange := nil;
  ForgetDocThumbs(T.Doc);
  ReleaseDocChannels(T.Doc);
  FDocs.Extract(T);
  T.Tab.TagObject := nil;
  if (Next <> nil) and (FTabs.ActiveTab <> Next.Tab) then
    FTabs.ActiveTab := Next.Tab; (* OnChange activates it *)
  T.Tab.Free;
  T.Free; (* frees doc + undo *)
  if Next <> nil then
  begin
    if FTabs.ActiveTab <> Next.Tab then FTabs.ActiveTab := Next.Tab;
    ActivateTab(Next);
  end
  else
    ActivateTab(nil);
  Result := True;
end;

procedure TMainForm.TabCloseRequest(Sender: TObject);
var
  T: TDocTab;
begin
  for T in FDocs do
    if T.Tab = Sender then
    begin
      CloseTab(T);
      Exit;
    end;
end;

procedure TMainForm.ForgetDocThumbs(D: TImgDocument);
var
  I: Integer;
begin
  for I := 0 to D.Count - 1 do FThumbs.Remove(D[I]);
end;
(* ---- end ui20 ---- *)

function TMainForm.SaveTab(T: TDocTab; SaveAs: Boolean): Boolean;
var
  SD: TSaveDialog;
  FN, Ext: string;
  Q: Integer;
  R: TModalResult;
begin
  Result := False;
  if T = nil then Exit;
  FN := T.Doc.FileName;
  Ext := LowerCase(ExtractFileExt(FN));
  if SaveAs or (FN = '') or not (CanSaveExt(Ext) or IsFmxImageExt(Ext)) then
  begin
    SD := TSaveDialog.Create(nil);
    try
      SD.Title := 'Save Image As';
      SD.Filter := SaveFilter;
      SD.FilterIndex := 1;
      if FN <> '' then SD.FileName := ChangeFileExt(ExtractFileName(FN), '.fxp')
      else SD.FileName := T.Title + '.fxp';
      SD.Options := SD.Options + [TOpenOption.ofOverwritePrompt];
      if not SD.Execute then Exit;
      FN := SD.FileName;
      (* the system dialog appends the selected filter's extension when it
         does not know the typed one ("photo.avif" -> "photo.avif.fxp");
         keep the image extension the user typed *)
      if (LowerCase(ExtractFileExt(FN)) = '.fxp') and
        (CanSaveExt(ExtractFileExt(ChangeFileExt(FN, ''))) or
         IsFmxImageExt(ExtractFileExt(ChangeFileExt(FN, '')))) then
        FN := ChangeFileExt(FN, '');
      if ExtractFileExt(FN) = '' then
      begin
        Ext := ExtFromFilter(SD.Filter, SD.FilterIndex);
        if Ext = '' then Ext := '.fxp';
        FN := FN + Ext;
      end;
    finally
      SD.Free;
    end;
  end;
  Ext := LowerCase(ExtractFileExt(FN));
  (* .fxp and .psd keep objects; GIF, WebP and TIFF keep them as frames/pages
     only through their own export commands *)
  if (T.Doc.Count > 1) and (Ext <> '.fxp') and (Ext <> '.psd') and SaveAs and
    not IsPdfSvgExt(Ext) (* PDF / SVG: their options dialog offers objects as pages / images *) then
  begin
    R := mrNo;
    TDialogService.MessageDialog('This format does not keep objects. The saved file will be flattened ' +
      '(the open image keeps its objects). Continue?', TMsgDlgType.mtWarning,
      [TMsgDlgBtn.mbYes, TMsgDlgBtn.mbNo], TMsgDlgBtn.mbYes, 0,
      procedure(const AResult: TModalResult)
      begin
        R := AResult;
      end);
    if R <> mrYes then Exit;
  end;
  Q := 90;
  if ((Ext = '.jpg') or (Ext = '.jpeg')) and SaveAs then
    if not DlgNumber('JPEG Quality', 'Quality (1-100)', 1, 100, Q) then Exit;
  if Ext = '.webp' then
  begin
    Q := FWebPQuality;
    if SaveAs and not DlgNumber('WebP Quality', 'Quality (1-100, 100 = lossless)', 1, 100, Q) then Exit;
    FWebPQuality := Q;
  end;
  if Ext = '.avif' then
  begin
    Q := FAvifQuality;
    if SaveAs and not DlgNumber('AVIF Quality', 'Quality (1-100, 100 = lossless)', 1, 100, Q) then Exit;
    FAvifQuality := Q;
  end;
  if not HiBitSaveOptions(T.Doc, Ext, SaveAs) then Exit; (* hibit: bits per channel *)
  (* ---- PDF / SVG options (FPPdfSvg) ---- *)
  if IsPdfSvgExt(Ext) and SaveAs and not AskPdfSvgExportOptions(T.Doc, Ext) then Exit;
  (* ---- end PDF / SVG ---- *)
  BeginBusy('Saving ' + ExtractFileName(FN) + '...');
  ColourBeforeSave(T.Doc, Ext); (* colour management *)
  try
    (* ---- PDF / SVG (FPPdfSvg) ---- *)
    if IsPdfSvgExt(Ext) then
    begin
      SavePdfSvgFile(T.Doc, FN);
      T.Doc.FileName := FN;
      T.Doc.Modified := False;
    end
    else
    (* ---- end PDF / SVG ---- *)
    if Ext = '.webp' then
      SaveWebPFile(T.Doc, FN, Q)
    else if Ext = '.avif' then
      SaveAvifFile(T.Doc, FN, Q)
    else
      SaveDocument(T.Doc, FN, Q);
    ColourAfterSave(T.Doc, FN, Ext); (* colour management *)
  finally
    AvifSaveIccProfile := nil; (* colour management *)
    EndBusy;
  end;
  T.Title := ExtractFileName(FN);
  AddRecent(FN);
  Msg('Saved ' + FN);
  FNeedStatus := True;
  RefreshTitle;
  Result := True;
end;

procedure TMainForm.OpenFile(const FN: string);
var
  D: TImgDocument;
  Note: string;
begin
  (* ---- PDF / SVG import: own dialog, may give several documents (FPPdfSvg) ---- *)
  if IsPdfSvgExt(ExtractFileExt(FN)) then
  begin
    OpenPdfSvgFile(FN);
    Exit;
  end;
  (* ---- end PDF / SVG ---- *)
  PsdLastModeNote := ''; (* layers: set again by the PSD reader *)
  PsdLastUsedPreview := False;
  BeginBusy('Opening ' + ExtractFileName(FN) + '...');
  try
    D := LoadDocument(FN);
  finally
    EndBusy;
  end;
  (* --- colour management: open policy --- *)
  try
    Note := ColourOnOpen(D);
  except
    D.Free;
    raise;
  end;
  (* --- end colour management --- *)
  AddDocument(D, ExtractFileName(FN));
  AddRecent(FN);
  (* layers: what the PSD reader converted or showed as Photoshop drew it *)
  if PsdLastModeNote <> '' then
  begin
    if Note <> '' then Note := Note + ', ';
    Note := Note + PsdLastModeNote;
  end;
  if PsdLastUsedPreview then
  begin
    if Note <> '' then Note := Note + ', ';
    Note := Note + 'showing Photoshop''s preview (the editable layers are in the hidden group)';
  end;
  if Note <> '' then
    Msg(Format('Opened %s (%d x %d), %s', [FN, D.Width, D.Height, Note]))
  else
    Msg(Format('Opened %s (%d x %d)', [FN, D.Width, D.Height]));
end;

function TMainForm.RecentFileName: string;
begin
  Result := System.IOUtils.TPath.Combine(System.IOUtils.TPath.Combine(System.IOUtils.TPath.GetHomePath, 'FMXPaint'), 'recent.txt');
end;

function TMainForm.SettingsFileName: string;
begin
  Result := System.IOUtils.TPath.Combine(ExtractFilePath(RecentFileName), 'settings.ini');
end;

procedure TMainForm.LoadSettings;
var
  Ini: TMemIniFile;
  V: Integer;
begin
  try
    if not FileExists(SettingsFileName) then Exit;
    Ini := TMemIniFile.Create(SettingsFileName);
    try
      V := Ini.ReadInteger('Palette', 'ThumbnailSize', FThumbSize);
      if (V = 32) or (V = 48) or (V = 72) then FThumbSize := V;
      FShowBrushes := Ini.ReadBool('Palette', 'ShowBrushPresets', FShowBrushes);
      Ini.ReadSectionValues('Panels', FPanelOn);
      ColourLoadSettings(Ini); (* colour management *)
    finally
      Ini.Free;
    end;
  except
    (* defaults *)
  end;
end;

procedure TMainForm.SaveSettings;
var
  Ini: TMemIniFile;
  I: Integer;
begin
  try
    ForceDirectories(ExtractFilePath(SettingsFileName));
    Ini := TMemIniFile.Create(SettingsFileName);
    try
      Ini.WriteInteger('Palette', 'ThumbnailSize', FThumbSize);
      Ini.WriteBool('Palette', 'ShowBrushPresets', FShowBrushes);
      for I := 0 to High(FPanelItems) do
        Ini.WriteBool('Panels', GetPanel(I).Caption, FPanelItems[I].IsChecked);
      ColourSaveSettings(Ini); (* colour management *)
      Ini.UpdateFile;
    finally
      Ini.Free;
    end;
  except
    (* not fatal *)
  end;
end;

procedure TMainForm.LoadRecent;
begin
  try
    if FileExists(RecentFileName) then FRecent.LoadFromFile(RecentFileName);
  except
    FRecent.Clear;
  end;
end;

procedure TMainForm.SaveRecent;
begin
  try
    ForceDirectories(ExtractFilePath(RecentFileName));
    FRecent.SaveToFile(RecentFileName);
  except
    (* not fatal *)
  end;
end;

procedure TMainForm.AddRecent(const FN: string);
var
  I: Integer;
begin
  I := FRecent.IndexOf(FN);
  if I >= 0 then FRecent.Delete(I);
  FRecent.Insert(0, FN);
  while FRecent.Count > 10 do FRecent.Delete(FRecent.Count - 1);
  SaveRecent;
  RebuildRecentMenu;
end;

procedure TMainForm.RebuildRecentMenu;
var
  I, Changes: Integer;
  It: TMenuItem;
  S: string;
  T0: Double; (* start20 *)
  MOut: TMenuOut;
begin
  if FRecentMenu = nil then Exit;
  T0 := StartLogMs;
  (* ---- start20: the items are kept and only what changed is assigned;
     on Windows the submenu is taken out while it changes and the native
     menu is rebuilt once at the end (see MenuTakeOut); elsewhere it is
     rebuilt once after any change, as the code before did. The "(empty)"
     line is the one item with Tag -1 (no handler). ---- *)
  Changes := 0;
  if FRecent.Count = 0 then
  begin
    if (FRecentMenu.ItemsCount <> 1) or (FRecentMenu.Items[0].Tag >= 0) then Changes := 2;
  end
  else
  begin
    if (FRecentMenu.ItemsCount > 0) and (FRecentMenu.Items[0].Tag < 0) then Changes := 2;
    Inc(Changes, Abs(FRecent.Count - FRecentMenu.ItemsCount));
    for I := 0 to FRecent.Count - 1 do
      if (I < FRecentMenu.ItemsCount)
        and (FRecentMenu.Items[I].Text <> Format('&%d  %s', [(I + 1) mod 10, FRecent[I]])) then
        Inc(Changes);
  end;
  MOut.Item := nil;
  if MenuTextRebuilds and (Changes > 0) then MenuTakeOut(FRecentMenu, MOut);
  try
    if FRecent.Count = 0 then
    begin
      if Changes > 0 then
      begin
        while FRecentMenu.ItemsCount > 0 do FRecentMenu.Items[0].Free;
        It := AddMenu(FRecentMenu, '(empty)', nil);
        It.Enabled := False;
      end;
    end
    else
    begin
      if (FRecentMenu.ItemsCount > 0) and (FRecentMenu.Items[0].Tag < 0) then
        FRecentMenu.Items[0].Free;
      while FRecentMenu.ItemsCount > FRecent.Count do
        FRecentMenu.Items[FRecentMenu.ItemsCount - 1].Free;
      for I := 0 to FRecent.Count - 1 do
      begin
        S := Format('&%d  %s', [(I + 1) mod 10, FRecent[I]]);
        if I < FRecentMenu.ItemsCount then
        begin
          It := FRecentMenu.Items[I];
          if It.Text <> S then It.Text := S;
        end
        else
          It := AddMenu(FRecentMenu, S, CmdRecent);
        It.TagString := FRecent[I];
      end;
    end;
  finally
    MenuPutBack(MOut);
  end;
  if Changes > 0 then GMenuDirty := True;
  MenuBatchDone(Self);
  if StartLogOn then
  begin
    StartMark(Format('RebuildRecentMenu %.1f ms (%d changes)', [StartLogMs - T0, Changes]));
    StartLogFlush;
  end;
  (* ---- end start20 ---- *)
end;

(* ---------- events ---------- *)

procedure TMainForm.DocChanged(Sender: TObject);
var
  T: TDocTab;
begin
  T := TabOfDoc(TImgDocument(Sender));
  if T = nil then Exit;
  T.View.InvalidateAll;
  if T = Current then
  begin
    FNeedObj := True;
    FNeedStatus := True;
    FNeedCmds := True;
    FNeedPanels := True;
  end;
end;

procedure TMainForm.UndoChanged(Sender: TObject);
begin
  FNeedHist := True;
  if (Current <> nil) and (Sender = Current.Undo) then UpdateCommandStates;
end;

procedure TMainForm.UiTick(Sender: TObject);
var
  Elapsed: Cardinal;
begin
  if FBusy then Exit;
  (* palette thumbnails follow a drag at most every ThumbThrottleMs; the
     release (StrokeEnd), undo / redo and tab switches refresh at once *)
  Elapsed := TThread.GetTickCount - FLastThumb;
  if FNeedObj then
  begin
    if not FTools.Dragging or (Elapsed >= ThumbThrottleMs) then RefreshObjects;
  end
  else if FTools.Dragging and (Elapsed >= ThumbThrottleMs) then
    UpdateThumbs;
  if not FTools.Dragging then
  begin
    FBrushPanel.SetColor(FTools.Primary);
    FBrushPanel.CheckModified;
  end;
  if FNeedHist then RefreshHistory;
  if FNeedStatus then
  begin
    RefreshStatus;
    RefreshTitle;
  end;
  if FNeedCmds then UpdateCommandStates;
  if FNeedPanels and not FTools.Dragging then NotifyPanels;
  (* --- colour management: the profile of the monitor the window is on --- *)
  if ColourPollMonitor(Self) then ColourMonitorMoved;
  (* --- end colour management --- *)
end;

procedure TMainForm.ViewMouseDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; const S: TPointF);
begin
  if FBusy then Exit;
  FOpacitySession := nil;
  if (Current <> nil) and (Sender = Current.View) then
  try
    FTools.MouseDown(Button, Shift, S);
  except
    on E: Exception do ShowError(E.Message);
  end;
end;

procedure TMainForm.ViewMouseMove(Sender: TObject; Shift: TShiftState; const S: TPointF);
var
  D: TImgDocument;
  P: TPointF;
  X, Y: Integer;
  C: TPixel;
begin
  if (Current = nil) or (Sender <> Current.View) then Exit;
  D := Current.Doc;
  P := Current.View.ScreenToDoc(S);
  X := Floor(P.X); Y := Floor(P.Y);
  if (X >= 0) and (Y >= 0) and (X < D.Width) and (Y < D.Height) then
  begin
    FLblPos.Text := Format('%d, %d', [X, Y]);
    C := CompositePixelAt(D, X, Y);
    FColorDot.Fill.Color := PixelToAlphaColor(C);
    FLblColor.Text := Format('R%d G%d B%d A%d', [C.R, C.G, C.B, C.A]);
  end
  else
    FLblPos.Text := '';
  if not FBusy then
  try
    FTools.MouseMove(Shift, S);
  except
    on E: Exception do ShowError(E.Message);
  end;
end;

procedure TMainForm.ViewMouseUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState; const S: TPointF);
begin
  if (Current = nil) or (Sender <> Current.View) then Exit;
  try
    FTools.MouseUp(Button, Shift, S);
  except
    on E: Exception do ShowError(E.Message);
  end;
  (* macro recording: tools act by hand and are not recorded *)
  (* ---- smartplus: the selection tools (rectangle .. colour range) are recorded ---- *)
  if MacroRecorder.Recording and (FTools.Tool in [ltMaskPaint..ltCrop, ltPaint..ltText]) then
    Msg('(painting is not recorded)');
  FNeedStatus := True;
  (* end of a stroke / drag: thumbnails catch up immediately *)
  if not FBusy and not FTools.Dragging then
  begin
    if FNeedObj then RefreshObjects else UpdateThumbs;
  end;
end;

procedure TMainForm.ViewZoomChanged(Sender: TObject);
begin
  FNeedStatus := True;
end;

procedure TMainForm.ToolStatus(Sender: TObject; const Msg: string);
begin
  FLblMsg.Text := Msg;
end;

procedure TMainForm.ToolColors(Sender: TObject);
begin
  RefreshSwatches;
end;

procedure TMainForm.ToolActiveChanged(Sender: TObject);
begin
  FOpacitySession := nil;
  FNeedObj := True;
  FNeedCmds := True;
end;

(* ---- shapeedit ---- the shape tools with "Shape layer": a new vector
   shape layer (object.shape-new), filled with the primary colour, or
   stroked with it (centred, the tool's line width) when not filled *)
procedure TMainForm.ToolShapeLayer(Sender: TObject; const Kind: string; const R: TIntRect;
  const Pts: TFPointArray);
var
  MP: TMacroParams;
  Col, Style, S: string;
  I: Integer;
begin
  if CurDoc = nil then Exit;
  Col := Format('"#%.2X%.2X%.2X"', [FTools.Primary.R, FTools.Primary.G, FTools.Primary.B]);
  if FTools.Options.Filled then
    Style := '{"fill":{"type":"solid","color":' + Col + '},"stroke":{"enabled":false}}'
  else
    Style := '{"fill":{"type":"none","color":' + Col + '},"stroke":{"enabled":true,"width":' +
      FloatToStr(RoundTo(FTools.Options.LineWidth, -2), TFormatSettings.Invariant) +
      ',"align":"center","content":{"type":"solid","color":' + Col + '}}}';
  MP := TMacroParams.Create;
  try
    MP.SetStr('kind', Kind);
    if Kind = 'polygon' then
    begin
      S := '';
      for I := 0 to High(Pts) do
      begin
        if I > 0 then S := S + ' ';
        S := S + FloatToStr(RoundTo(Pts[I].X, -2), TFormatSettings.Invariant) + ',' +
          FloatToStr(RoundTo(Pts[I].Y, -2), TFormatSettings.Invariant);
      end;
      MP.SetStr('points', S);
    end
    else
      MP.SetRect('rect', R);
    MP.SetStr('style', Style);
    if FTools.Options.Opacity < 255 then MP.SetFloat('opacity', RoundTo(FTools.Options.Opacity * 100 / 255, -1));
    FHost.RunCommand('object.shape-new', MP, 'New Shape Layer');
  finally
    MP.Free;
  end;
end;
(* ---- end shapeedit ---- *)

function TMainForm.ToolTextRequest(Sender: TObject; var P: TTextParams): Boolean;
begin
  Result := DlgText(P);
end;

procedure TMainForm.ToolBtnClick(Sender: TObject);
begin
  SelectTool(TFPTool(TSpeedButton(Sender).Tag));
end;

procedure TMainForm.PrimaryClick(Sender: TObject);
var
  C: TPixel;
begin
  C := FTools.Primary;
  if DlgPickColor(C, 'Primary Colour') then
  begin
    FTools.Primary := C;
    RefreshSwatches;
  end;
end;

procedure TMainForm.SecondaryClick(Sender: TObject);
var
  C: TPixel;
begin
  C := FTools.Secondary;
  if DlgPickColor(C, 'Secondary Colour') then
  begin
    FTools.Secondary := C;
    RefreshSwatches;
  end;
end;

procedure TMainForm.SwapClick(Sender: TObject);
var
  C: TPixel;
begin
  C := FTools.Primary;
  FTools.Primary := FTools.Secondary;
  FTools.Secondary := C;
  RefreshSwatches;
end;

procedure TMainForm.ResetColorsClick(Sender: TObject);
begin
  FTools.Primary := clBlackPx;
  FTools.Secondary := clWhitePx;
  RefreshSwatches;
end;

procedure TMainForm.ComboColorChange(Sender: TObject);
begin
  if FFillingProp then Exit;
  FTools.Primary := AlphaColorToPx(FComboColor.Color);
  FTools.Primary.A := 255;
  RefreshSwatches;
end;

procedure TMainForm.RefreshSwatches;
begin
  FPrimarySw.Fill.Color := PixelToAlphaColor(FTools.Primary);
  FSecondarySw.Fill.Color := PixelToAlphaColor(FTools.Secondary);
  FFillingProp := True;
  try
    FComboColor.Color := PixelToAlphaColor(FTools.Primary);
  finally
    FFillingProp := False;
  end;
end;

procedure TMainForm.ObjListChange(Sender: TObject);
var
  D: TImgDocument;
begin
  (* while a row is dragged the list may move its highlight; the active
     object stays, and the drop re-syncs the list *)
  if FFillingObj or FRowDragging then Exit;
  (* layers: after an Alt / Ctrl / Shift click the active object stays *)
  if FRowClickKeep then
  begin
    FRowClickKeep := False;
    FNeedObj := True;
    Exit;
  end;
  if FRowSettle then
  begin
    FRowSettle := False;
    (* the list selects the row under the drop point after the button is
       up: keep the moved object active instead *)
    if (FObjList.Selected <> nil) and FObjList.Selected.AbsoluteRect.Contains(FRowLastAbs) then
    begin
      FNeedObj := True;
      Exit;
    end;
  end;
  D := CurDoc;
  if (D = nil) or (FObjList.Selected = nil) then Exit;
  if D.ActiveIndex <> FObjList.Selected.Tag then
  begin
    (* layers: the list box can select the row before the row's MouseDown
       runs; a Ctrl / Shift / Alt click then puts this one back *)
    FListPrevActive := D.ActiveLayer;
    FListPrevTick := TThread.GetTickCount;
    D.ActiveIndex := FObjList.Selected.Tag;
    FOpacitySession := nil;
    if (D.Active <> nil) and D.Active.IsAdjustment then Msg(AdjustActiveHint); (* adjustment layers *)
    Current.View.Repaint;
    FNeedObj := True;
    FNeedCmds := True;
    (* only the highlight moves: re-render the two affected thumbnails now *)
    UpdateThumbs;
  end;
end;

procedure TMainForm.ObjEyeChange(Sender: TObject);
var
  D: TImgDocument;
  I: Integer;
begin
  if FFillingObj then Exit;
  D := CurDoc;
  if D = nil then Exit;
  I := TCheckBox(Sender).Tag;
  if (I < 0) or (I >= D.Count) then Exit;
  if TCheckBox(Sender).IsChecked then Current.Undo.Push('Show Object')
  else Current.Undo.Push('Hide Object');
  D[I].Visible := TCheckBox(Sender).IsChecked;
  D.Changed;
end;

procedure TMainForm.ObjLockChange(Sender: TObject);
var
  D: TImgDocument;
  I: Integer;
begin
  if FFillingObj then Exit;
  D := CurDoc;
  if D = nil then Exit;
  I := TCheckBox(Sender).Tag;
  if (I < 0) or (I >= D.Count) then Exit;
  if TCheckBox(Sender).IsChecked then Current.Undo.Push('Lock Object')
  else Current.Undo.Push('Unlock Object');
  D[I].Locked := TCheckBox(Sender).IsChecked;
  D.Changed;
end;

procedure TMainForm.ObjListDblClick(Sender: TObject);
begin
  (* adjustment layers: double-click opens the adjustment's dialog *)
  if (CurDoc <> nil) and (CurDoc.Active <> nil) and CurDoc.Active.IsAdjustment then
  begin
    EditActiveAdjustment(FHost);
    Exit;
  end;
  CmdObjProps(Sender);
end;

(* ---- fxpsd: layer effects ---- *)
procedure TMainForm.CmdLayerFx(Sender: TObject);
begin
  if not RequireDoc then Exit;
  LayerFxDialog(FHost);
end;

(* ---- shapeedit ---- the fill and stroke of the active shape layer *)
procedure TMainForm.CmdShapeProperties(Sender: TObject);
begin
  if not RequireDoc then Exit;
  ShapePropertiesDialog(FHost);
end;
(* ---- end shapeedit ---- *)

(* ---- maskfeather ---- Density and Feather of the active layer mask *)
procedure TMainForm.CmdMaskProperties(Sender: TObject);
begin
  if not RequireDoc then Exit;
  if MaskPropertiesDialog(FHost) then
  begin
    FNeedObj := True;
    FNeedHist := True;
  end;
end;
(* ---- end maskfeather ---- *)

procedure TMainForm.CmdLayerFxCopy(Sender: TObject);
begin
  if not RequireDoc then Exit;
  LayerFxCopy(FHost);
end;

procedure TMainForm.CmdLayerFxPaste(Sender: TObject);
begin
  if not RequireDoc then Exit;
  LayerFxPaste(FHost);
end;

procedure TMainForm.CmdLayerFxClear(Sender: TObject);
begin
  if not RequireDoc then Exit;
  LayerFxClear(FHost);
end;
(* ---- end fxpsd ---- *)

(* ---- adjustment layers: Objects-palette button ---- *)
procedure TMainForm.ObjAdjustBtnClick(Sender: TObject);
begin
  if not RequireDoc then Exit;
  PopupNewAdjustmentMenu(FHost, TControl(Sender));
end;
(* ---- end adjustment layers ---- *)

(* ---------- Objects palette: drag rows to reorder ---------- *)

function TMainForm.ObjRowAt(const AbsPt: TPointF): Integer;
var
  I: Integer;
begin
  if not FObjList.AbsoluteRect.Contains(AbsPt) then Exit(-1);
  for I := 0 to High(FObjRows) do
    if FObjRows[I].Item.AbsoluteRect.Contains(AbsPt) then Exit(I);
  Result := -1;
end;

function TMainForm.ObjRowGapAt(const AbsPt: TPointF): Integer;
var
  I: Integer;
  R: TRectF;
begin
  (* gap I is the line above row I; Length(FObjRows) is below the last row *)
  if not FObjList.AbsoluteRect.Contains(AbsPt) then Exit(-1);
  for I := 0 to High(FObjRows) do
  begin
    R := FObjRows[I].Item.AbsoluteRect;
    if AbsPt.Y < (R.Top + R.Bottom) / 2 then Exit(I);
  end;
  Result := Length(FObjRows);
end;

procedure TMainForm.ObjRowMouseDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
var
  P: TPointF;
  Row: Integer;
begin
  if FRowDragging then Exit;
  FRowSettle := False;
  FRowPress := -1;
  (* ---- fxpsd ---- right-click: the row's layer-effects menu *)
  if (Button = TMouseButton.mbRight) and not FBusy and (CurDoc <> nil) and (Sender is TControl) then
  begin
    Row := ObjRowAt(TControl(Sender).LocalToAbsolute(PointF(X, Y)));
    if Row >= 0 then
    begin
      FNeedObj := True;
      PopupLayerFxMenu(FHost, FObjRows[Row].Obj, TControl(Sender).LocalToScreen(PointF(X, Y)));
    end;
    Exit;
  end;
  (* ---- end fxpsd ---- *)
  if (Button <> TMouseButton.mbLeft) or (ssDouble in Shift) or FBusy then Exit;
  if (CurDoc = nil) or not (Sender is TControl) then Exit;
  P := TControl(Sender).LocalToAbsolute(PointF(X, Y));
  Row := ObjRowAt(P);
  if Row < 0 then Exit;
  (* layers: one press can reach both the row and the list; a Ctrl-click
     toggles, so the second delivery must not undo the first *)
  if (Shift * [ssCtrl, ssShift, ssAlt] <> []) and (Row = FRowDownRow) and
    (TThread.GetTickCount - FRowDownTick < 60) then Exit;
  FRowDownRow := Row;
  FRowDownTick := TThread.GetTickCount;
  (* layers: Alt-click between rows clips; Ctrl / Shift-click select rows *)
  if LayerRowClick(Row, Shift, P) then Exit;
  (* layers: a click on the row (not its mask thumbnail) edits the pixels *)
  if CurDoc.MaskTarget then
  begin
    CurDoc.MaskTarget := False;
    FNeedObj := True;
    Msg('Editing the object''s pixels');
  end;
  FRowPress := Row;
  FRowPressAt := P;
  FRowLastAbs := P;
  FRowGrabY := P.Y - FObjRows[Row].Item.AbsoluteRect.Top;
  FRowCapture := TControl(Sender);
  (* moves and the release keep coming here while the pointer is elsewhere *)
  if FRowCapture.Root <> nil then FRowCapture.Root.Captured := FRowCapture;
end;

procedure TMainForm.ObjRowMouseMove(Sender: TObject; Shift: TShiftState; X, Y: Single);
var
  P: TPointF;
begin
  (* layers: Alt held over the line between two rows shows the clip line *)
  if (FRowPress < 0) and (Sender is TControl) then
    LayerClipHover(TControl(Sender).LocalToAbsolute(PointF(X, Y)), Shift);
  if (FRowPress < 0) or not (Sender is TControl) then Exit;
  P := TControl(Sender).LocalToAbsolute(PointF(X, Y));
  if not FRowDragging then
  begin
    if not (ssLeft in Shift) then
    begin
      FRowPress := -1;
      Exit;
    end;
    if Abs(P.Y - FRowPressAt.Y) <= 4 then Exit;
    ObjRowDragStart;
  end;
  ObjRowDragTrack(P);
end;

procedure TMainForm.ObjRowMouseUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
begin
  (* released after Esc: the list's reselection is judged at this point *)
  if FRowSettle and (FRowPress < 0) and (Sender is TControl) then
    FRowLastAbs := TControl(Sender).LocalToAbsolute(PointF(X, Y));
  if FRowPress < 0 then Exit;
  if not FRowDragging then
  begin
    (* a plain click: the list has already selected the row *)
    FRowPress := -1;
    if (FRowCapture <> nil) and (FRowCapture.Root <> nil) and
      (FRowCapture.Root.Captured <> nil) and
      (FRowCapture.Root.Captured.GetObject = FRowCapture) then
      FRowCapture.Root.Captured := nil;
    FRowCapture := nil;
    Exit;
  end;
  if Sender is TControl then
    ObjRowDragTrack(TControl(Sender).LocalToAbsolute(PointF(X, Y)));
  ObjRowDragEnd(True);
end;

procedure TMainForm.ObjRowDragStart;
var
  Item: TListBoxItem;
  Bmp: TBitmap;
  R: TRectF;
begin
  if (FRowPress < 0) or (FRowPress > High(FObjRows)) then Exit;
  Item := FObjRows[FRowPress].Item;
  FRowDragging := True;
  R := Item.AbsoluteRect;
  Bmp := Item.MakeScreenshot;
  try
    FRowGhost.Bitmap.Assign(Bmp);
  finally
    Bmp.Free;
  end;
  FRowGhost.SetBounds(R.Left, R.Top, R.Width, R.Height);
  FRowGhost.Visible := True;
  FRowGhost.BringToFront;
  FRowLine.Visible := False;
  FRowLine.BringToFront;
  FRowScroll.Enabled := True;
  Msg('Drag to the new place in the stack and release; Esc cancels');
end;

procedure TMainForm.ObjRowDragTrack(const AbsPt: TPointF);
var
  L, R: TRectF;
  Y: Single;
  N: Integer;
begin
  if not FRowDragging then Exit;
  FRowLastAbs := AbsPt;
  L := FObjList.AbsoluteRect;
  FRowGhost.Position.Point := PointF(L.Left, AbsPt.Y - FRowGrabY);
  FRowGap := ObjRowGapAt(AbsPt);
  N := Length(FObjRows);
  if (FRowGap < 0) or (N = 0) then
  begin
    FRowLine.Visible := False;
    Exit;
  end;
  if FRowGap < N then Y := FObjRows[FRowGap].Item.AbsoluteRect.Top
  else
  begin
    R := FObjRows[N - 1].Item.AbsoluteRect;
    Y := R.Bottom;
  end;
  Y := EnsureRange(Y, L.Top + 1, L.Bottom - 2);
  FRowLine.SetBounds(L.Left + 2, Y - 1.5, L.Width - 4, 3);
  FRowLine.Visible := True;
end;

procedure TMainForm.ReassignObjRows(D: TImgDocument);
var
  I, Di: Integer;
  C: TThumbCache;
begin
  if (D = nil) or (Length(FObjRows) <> D.Count) then Exit;
  FFillingObj := True;
  try
    for I := 0 to High(FObjRows) do
    begin
      Di := D.Count - 1 - I;
      FObjRows[I].Obj := D[Di];
      FObjRows[I].Item.Tag := Di;
      FObjRows[I].Eye.Tag := Di;
      FObjRows[I].Lock.Tag := Di;
      (* the cached thumbnail travels with its object *)
      FObjRows[I].HasShown := False;
      if FThumbs.TryGetValue(D[Di], C) and not C.Bmp.IsEmpty then
      begin
        FObjRows[I].Img.Bitmap.Assign(C.Bmp);
        FObjRows[I].Shown := C.Hash;
        FObjRows[I].HasShown := True;
      end;
    end;
  finally
    FFillingObj := False;
  end;
  FObjKey := ObjStructureKey(D);
end;

procedure TMainForm.ObjRowScrollTick(Sender: TObject);
const
  Edge = 20;
var
  L: TRectF;
  DY, MaxY, ContentH: Single;
  VP: TPointF;
begin
  if not FRowDragging or (Length(FObjRows) = 0) then Exit;
  L := FObjList.AbsoluteRect;
  if (FRowLastAbs.X < L.Left) or (FRowLastAbs.X > L.Right) then Exit;
  DY := 0;
  if FRowLastAbs.Y < L.Top + Edge then
    DY := -Min(24, 4 + (L.Top + Edge - FRowLastAbs.Y) / 2)
  else if FRowLastAbs.Y > L.Bottom - Edge then
    DY := Min(24, 4 + (FRowLastAbs.Y - (L.Bottom - Edge)) / 2);
  if DY = 0 then Exit;
  ContentH := FObjRows[High(FObjRows)].Item.AbsoluteRect.Bottom -
    FObjRows[0].Item.AbsoluteRect.Top;
  MaxY := Max(0, ContentH - L.Height);
  VP := FObjList.ViewportPosition;
  VP.Y := EnsureRange(VP.Y + DY, 0, MaxY);
  if SameValue(VP.Y, FObjList.ViewportPosition.Y) then Exit;
  FObjList.ViewportPosition := VP;
  ObjRowDragTrack(FRowLastAbs);
end;

procedure TMainForm.ObjRowDragEnd(Drop: Boolean);
var
  D: TImgDocument;
  N, FromRow, ToRow, Gap: Integer;
  WasDragging: Boolean;
begin
  WasDragging := FRowDragging;
  FromRow := FRowPress;
  Gap := FRowGap;
  FRowDragging := False;
  FRowPress := -1;
  FRowGap := -1;
  FRowScroll.Enabled := False;
  FRowGhost.Visible := False;
  FRowLine.Visible := False;
  FRowGhost.Bitmap.SetSize(0, 0);
  if (FRowCapture <> nil) and (FRowCapture.Root <> nil) and
      (FRowCapture.Root.Captured <> nil) and
      (FRowCapture.Root.Captured.GetObject = FRowCapture) then
      FRowCapture.Root.Captured := nil;
  FRowCapture := nil;
  if not WasDragging then Exit;
  (* the list may still select the row under the pointer once the button
     is up (later than this handler); that is ignored until the next press
     or key in the palette *)
  FRowSettle := True;
  D := CurDoc;
  N := Length(FObjRows);
  if Drop and (D <> nil) and (Gap >= 0) and (FromRow >= 0) and (FromRow < N) and
    ((N = D.Count) or (GroupCount(D) > 0)) then (* layers: collapsed groups hide rows *)
  begin
    (* gaps count rows top first; the row leaves its old place first *)
    if Gap > FromRow then ToRow := Gap - 1 else ToRow := Gap;
    (* layers: with groups (or collapsed rows) whole units move *)
    if (ToRow <> FromRow) and ((GroupCount(D) > 0) or (Length(FObjRows) <> D.Count) or
      (LayerSelCount(D) > 1)) then
    begin
      LayerDrop(D, FromRow, Gap);
      FNeedCmds := True;
      FNeedHist := True;
      FNeedObj := True; (* rebuilt later: this runs inside a row's handler *)
      FRightPanel.Repaint;
      Exit;
    end;
    if ToRow <> FromRow then
    begin
      Current.Undo.Push('Move Object');
      (* list row I shows document object Count - 1 - I *)
      D.MoveObject(N - 1 - FromRow, N - 1 - ToRow);
      D.ActiveIndex := N - 1 - ToRow;
      (* this runs inside a row's mouse handler: the rows must not be freed
         here, so they are pointed at their new objects instead *)
      ReassignObjRows(D);
      FOpacitySession := nil;
      Current.View.InvalidateAll;
      Msg('Moved ' + D.Active.Name);
    end
    else Msg('');
  end
  else if Drop then Msg('Move cancelled');
  FNeedCmds := True;
  FNeedHist := True;
  (* the Wine GDI+ canvas keeps traces of the ghost without a full repaint *)
  FRightPanel.Repaint;
  RefreshObjects;
end;

procedure TMainForm.ObjOpacityChange(Sender: TObject);
var
  D: TImgDocument;
  V: Byte;
begin
  FObjOpacityLbl.Text := Format('%d%%', [Round(FObjOpacity.Value)]);
  if FFillingObj then Exit;
  D := CurDoc;
  if (D = nil) or (D.ActiveLayer = nil) then Exit; (* layers: never the mask *)
  V := EnsureRange(Round(FObjOpacity.Value * 2.55), 0, 255);
  if V = D.ActiveLayer.Opacity then Exit;
  if FOpacitySession <> D.ActiveLayer then
  begin
    Current.Undo.Push('Object Opacity');
    FOpacitySession := D.ActiveLayer;
  end;
  D.ActiveLayer.Opacity := V;
  D.Modified := True;
  Current.View.InvalidateAll;
  FNeedStatus := True;
end;

(* ---- blendopt ---- the Fill slider *)
procedure TMainForm.ObjFillTracking(Sender: TObject);
var
  D: TImgDocument;
  O: TImgObject;
  B: TBlendOptions;
begin
  FObjFillLbl.Text := Format('%d%%', [Round(FObjFill.Value)]);
  if FFillingObj then Exit;
  D := CurDoc;
  if (D = nil) or (D.ActiveLayer = nil) then Exit;
  O := D.ActiveLayer;
  if O.IsAdjustment and not O.IsGroup then Exit;
  (* a preview: no undo, not recorded; ObjFillChange puts it back and runs
     the command *)
  if FFillDragObj <> O then
  begin
    FFillDragObj := O;
    FFillDragOrig := ObjFillOpacity(O);
  end;
  B := GetBlendOptions(O);
  B.Fill := EnsureRange(Round(FObjFill.Value * 2.55), 0, 255);
  SetBlendOptions(O, B);
  Current.View.InvalidateAll;
end;

procedure TMainForm.ObjFillChange(Sender: TObject);
var
  D: TImgDocument;
  O: TImgObject;
  B: TBlendOptions;
  V: Integer;
begin
  FObjFillLbl.Text := Format('%d%%', [Round(FObjFill.Value)]);
  if FFillingObj then Exit;
  D := CurDoc;
  if (D = nil) or (D.ActiveLayer = nil) then Exit;
  O := D.ActiveLayer;
  if FFillDragObj = O then
  begin
    B := GetBlendOptions(O);
    B.Fill := FFillDragOrig;
    SetBlendOptions(O, B);
  end;
  FFillDragObj := nil;
  if O.IsAdjustment and not O.IsGroup then Exit;
  V := EnsureRange(Round(FObjFill.Value * 2.55), 0, 255);
  if V <> ObjFillOpacity(O) then
    RunCmd(FillOpacityId, MacroParams(['fill', IntToStr(V)]), 'Fill Opacity');
  Current.View.InvalidateAll;
  FNeedStatus := True;
end;
(* ---- end blendopt ---- *)

procedure TMainForm.ObjBlendChange(Sender: TObject);
var
  D: TImgDocument;
begin
  if FFillingObj then Exit;
  D := CurDoc;
  (* layers: the combo lists modes in Photoshop's order; the mask never has one *)
  if (D = nil) or (D.ActiveLayer = nil) or (FObjBlend.ItemIndex < 0) or
    (FObjBlend.ItemIndex > High(FBlendMap)) then Exit;
  if FBlendMap[FObjBlend.ItemIndex] = D.ActiveLayer.BlendMode then Exit;
  Current.Undo.Push('Object Merge Mode');
  D.ActiveLayer.BlendMode := FBlendMap[FObjBlend.ItemIndex];
  D.Changed;
end;

procedure TMainForm.HistListChange(Sender: TObject);
begin
  if FFillingHist or (Current = nil) or (FHistList.Selected = nil) then Exit;
  if FTools.Busy then Exit;
  TextEditCommit; (* ---- livetext ---- *)
  FTools.Cancel;
  Current.Undo.RevertTo(FHistList.Selected.Tag);
  FNeedHist := True;
  RefreshObjects;
end;

procedure TMainForm.FormCloseQuery(Sender: TObject; var CanClose: Boolean);
var
  T: TDocTab;
begin
  CanClose := not FBusy;
  if not CanClose then Exit;
  for T in FDocs do
    if T.Doc.Modified then
    begin
      FTabs.ActiveTab := T.Tab;
      if not ConfirmSave(T) then
      begin
        CanClose := False;
        Exit;
      end;
    end;
  if CanClose then FTools.Detach;
end;

procedure TMainForm.FilterProgress(Percent: Integer);
begin
  if Abs(Percent - FLastProgress) < 4 then Exit;
  FLastProgress := Percent;
  FProgress.Value := Percent;
  Application.ProcessMessages;
end;

(* ---------- keyboard ---------- *)

(* The menu took a text-editing shortcut that was typed into a focused text
   field: do what the field would have done, so Ctrl+A/C/X/V still work in
   number boxes and edits instead of acting on the image *)
procedure TMainForm.ForwardEditShortcut(SC: TShortCut);
var
  O: TFmxObject;
begin
  if Focused = nil then Exit;
  O := Focused.GetObject;
  while (O <> nil) and not ((O is TCustomEdit) or (O is TCustomMemo)) do
  begin
    if O is TCommonCustomForm then
    begin
      O := nil; (* chat21: TMdView below *)
      Break;
    end;
    O := O.Parent;
  end;
  if O = nil then
  begin
    (* ---- chat21: an agent answer (TMdView) selects and copies ---- *)
    if Focused.GetObject is TMdView then
      case SC of
        scCtrl or vkA: TMdView(Focused.GetObject).SelectAll;
        scCtrl or vkC: TMdView(Focused.GetObject).CopySelection;
      end;
    (* ---- end chat21 ---- *)
    Exit;
  end;
  if O is TCustomEdit then
    case SC of
      scCtrl or vkA: TCustomEdit(O).SelectAll;
      scCtrl or vkC: TCustomEdit(O).CopyToClipboard;
      scCtrl or vkX: TCustomEdit(O).CutToClipboard;
      scCtrl or vkV: TCustomEdit(O).PasteFromClipboard;
    end
  else
    case SC of
      scCtrl or vkA: TCustomMemo(O).SelectAll;
      scCtrl or vkC: TCustomMemo(O).CopyToClipboard;
      scCtrl or vkX: TCustomMemo(O).CutToClipboard;
      scCtrl or vkV: TCustomMemo(O).PasteFromClipboard;
    end;
end;

function TMainForm.TextInputFocused: Boolean;
var
  O: TFmxObject;
begin
  (* keys belong to a text input (also a spin / number / combo edit, which
     are TCustomEdit descendants) or to a part of one *)
  Result := False;
  if Focused = nil then Exit;
  O := Focused.GetObject;
  while O <> nil do
  begin
    if (O is TCustomEdit) or (O is TCustomMemo) then Exit(True);
    if O is TCommonCustomForm then Break;
    O := O.Parent;
  end;
end;

(* virtual key of a shortcut character, for key events that carry only
   KeyChar (FMX reports most printable keys that way on some platforms) *)
function ShortcutKeyOf(C: Char): Word;
begin
  case C of
    'a'..'z': Result := Ord(C) - 32;
    'A'..'Z': Result := Ord(C);
    '[': Result := $DB;
    ']': Result := $DD;
    '+', '=': Result := $BB;
    '-': Result := $BD;
  else
    Result := 0;
  end;
end;

procedure TMainForm.KeyDown(var Key: Word; var KeyChar: System.WideChar; Shift: TShiftState);
var
  T: TDocTab;
  NewTool: Integer;
  SK: Word;
  Handled: Boolean;

  procedure Done;
  begin
    (* a bare key code may be followed by its character as a second event *)
    FKeyTwin := KeyChar = #0;
    Key := 0;
    KeyChar := #0;
    Handled := True;
  end;

begin
  FRowSettle := False;
  (* guides workstream: remember editing keys typed into a text field;
     chat21: and Ctrl+A / Ctrl+C in an agent answer (TMdView), whose other
     keys stay the image's *)
  if TextInputFocused or ((Focused <> nil) and (Focused.GetObject is TMdView) and
    ((EditingShortcutOf(Key, Shift) = scCtrl or vkA) or ((EditingShortcutOf(Key, Shift) = scCtrl or vkC) and
    TMdView(Focused.GetObject).HasSelection))) then
  begin
    FEditKeySC := EditingShortcutOf(Key, Shift);
    FEditKeyTick := TThread.GetTickCount;
  end;
  if FRowDragging and (Key = vkEscape) then
  begin
    ObjRowDragEnd(False);
    Msg('Move cancelled');
    Key := 0; KeyChar := #0;
    Exit;
  end;
  T := Current;
  if not TextInputFocused and not FBusy and (T <> nil) then
  begin
    if (Key = 0) and (KeyChar <> #0) and FKeyTwin then
    begin
      (* the character of a shortcut already handled through its key code *)
      FKeyTwin := False;
      KeyChar := #0;
      Exit;
    end;
    FKeyTwin := False;
    if FTools.KeyDown(Key, KeyChar, Shift) then
    begin
      Key := 0; KeyChar := #0;
      Exit;
    end;
    if ((Key = vkSpace) or ((Key = 0) and (KeyChar = ' '))) and (Shift * [ssCtrl, ssAlt] = []) then
    begin
      T.View.SpaceDown := True;
      Key := 0; KeyChar := #0;
      Exit;
    end;
    if (Shift * [ssCtrl, ssAlt, ssCommand] = []) then
    begin
      if Key <> 0 then SK := Key else SK := ShortcutKeyOf(KeyChar);
      NewTool := -1;
      Handled := False;
      case SK of
        vkB: NewTool := Ord(ltPaint);
        vkE: NewTool := Ord(ltEraser);
        vkM: if FTools.Tool = ltMaskRect then NewTool := Ord(ltMaskEllipse) else NewTool := Ord(ltMaskRect);
        vkG: NewTool := Ord(ltGradient);
        vkT: NewTool := Ord(ltText);
        vkV: NewTool := Ord(ltPicker);
        vkI: NewTool := Ord(ltEyedropper);
        vkW: NewTool := Ord(ltMagicWand);
        vkL: NewTool := Ord(ltMaskLasso);
        vkH: NewTool := Ord(ltHand);
        vkZ: NewTool := Ord(ltZoom);
        vkC: NewTool := Ord(ltCrop);
        vkK: NewTool := Ord(ltFill);
        vkA: NewTool := Ord(ltAirbrush);
        vkS: NewTool := Ord(ltClone);
        vkJ: if FTools.Tool = ltSpotHeal then NewTool := Ord(ltHeal) else NewTool := Ord(ltSpotHeal);
        vkN: NewTool := Ord(ltLine);
        vkR: NewTool := Ord(ltRectShape);
        vkO: NewTool := Ord(ltEllipseShape);
        vkP: NewTool := Ord(ltPolygonShape);
        vkX:
          begin
            SwapClick(nil);
            Done;
          end;
        vkAdd, $BB:
          begin
            T.View.ZoomIn;
            Done;
          end;
        vkSubtract, $BD:
          begin
            T.View.ZoomOut;
            Done;
          end;
        $DB, $DD:
          if FTools.IsBrushTool then
          begin
            if SK = $DB then FTools.SetBrushSize(Max(1, FTools.CurrentBrush.Size / 1.25))
            else FTools.SetBrushSize(Max(FTools.CurrentBrush.Size + 1, FTools.CurrentBrush.Size * 1.25));
            if FSizeTrack <> nil then
            begin
              FFillingProp := True;
              try
                FSizeTrack.Value := FTools.CurrentBrush.Size;
              finally
                FFillingProp := False;
              end;
              SetPropVal(PT_SIZE, IntToStr(Round(FTools.CurrentBrush.Size)));
            end;
            Done;
          end;
      end;
      if NewTool >= 0 then
      begin
        SelectTool(TFPTool(NewTool));
        Done;
      end;
      if Handled then Exit;
    end;
  end;
  inherited KeyDown(Key, KeyChar, Shift);
end;

procedure TMainForm.KeyUp(var Key: Word; var KeyChar: System.WideChar; Shift: TShiftState);
var
  T: TDocTab;
begin
  FKeyTwin := False;
  if (Key = vkSpace) or (KeyChar = ' ') then
  begin
    T := Current;
    if T <> nil then T.View.SpaceDown := False;
  end;
  inherited KeyUp(Key, KeyChar, Shift);
end;

(* ---------- refresh ---------- *)

procedure TMainForm.RefreshAll;
begin
  FNeedPanels := True;
  FNeedObj := True;
  FNeedHist := True;
  FNeedStatus := True;
  FNeedCmds := True;
  UiTick(nil);
  (* UiTick skips while busy; the command states must still follow the tab *)
  UpdateCommandStates;
end;

function TMainForm.ObjStructureKey(D: TImgDocument): string;
var
  I: Integer;
  SB: TStringBuilder;
begin
  if D = nil then Exit('');
  SB := TStringBuilder.Create;
  try
    SB.Append(IntToHex(NativeUInt(D), 16)).Append(':').Append(FThumbSize).Append(':');
    for I := 0 to D.Count - 1 do
    begin
      SB.Append(IntToHex(NativeUInt(D[I]), 16)).Append(',');
      (* layers: rows depend on depth, collapse, clipping and the mask *)
      SB.Append(D[I].Depth).Append(Ord(D[I].Clipped)).Append(Ord(D[I].LayerMask <> nil));
      if D[I].IsGroup then SB.Append('g').Append(Ord(TImgGroup(D[I]).Collapsed));
      SB.Append(';');
    end;
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

procedure TMainForm.PruneThumbs;
var
  Live: TList<TImgObject>;
  Gone: TList<TImgObject>;
  T: TDocTab;
  I: Integer;
  O: TImgObject;
begin
  (* drop cached thumbnails of objects that no open image holds any more *)
  Live := TList<TImgObject>.Create;
  Gone := TList<TImgObject>.Create;
  try
    for T in FDocs do
      for I := 0 to T.Doc.Count - 1 do Live.Add(T.Doc[I]);
    for O in FThumbs.Keys do
      if not Live.Contains(O) then Gone.Add(O);
    for O in Gone do FThumbs.Remove(O);
  finally
    Gone.Free;
    Live.Free;
  end;
end;

procedure TMainForm.RebuildObjRows(D: TImgDocument);
var
  I, N: Integer;
  Item: TListBoxItem;
  Txt: TLayout;
  Obj: TImgObject;
  C: TThumbCache;
  R: ^TObjRow;
  RowH: Single;
  Ind: TLayout;  (* layers *)
  Pth: TPath;
begin
  FObjKey := ObjStructureKey(D);
  RowH := FThumbSize + 8;
  FObjList.BeginUpdate;
  try
    FObjList.Clear;
    SetLength(FObjRows, 0);
    FObjList.ItemHeight := RowH;
    if D = nil then Exit;
    SetLength(FObjRows, D.Count);
    N := 0;
    for I := D.Count - 1 downto 0 do
    begin
      Obj := D[I];
      if IsHiddenByCollapse(D, I) then Continue; (* layers: inside a collapsed group *)
      R := @FObjRows[N];
      Inc(N);
      R^.Obj := Obj;
      R^.HasShown := False;
      R^.Disclose := nil;
      R^.MaskBox := nil;
      R^.MaskImg := nil;
      R^.HasMaskShown := False;
      R^.SelMark := nil;
      Item := TListBoxItem.Create(FObjList);
      Item.Height := RowH;
      Item.Tag := I;
      Item.Text := '';
      Item.OnDblClick := ObjListDblClick;
      Item.OnMouseDown := ObjRowMouseDown;
      Item.OnMouseMove := ObjRowMouseMove;
      Item.OnMouseUp := ObjRowMouseUp;
      FObjList.AddObject(Item);
      R^.Item := Item;
      (* ---- layers: the mark of a row selected besides the active one;
         Alt-hover between rows ---- *)
      Item.OnMouseLeave := ObjRowMouseLeave;
      R^.SelMark := TRectangle.Create(Item);
      R^.SelMark.Parent := Item;
      R^.SelMark.Align := TAlignLayout.Contents;
      R^.SelMark.HitTest := False;
      R^.SelMark.Fill.Color := $401E6FD9;
      R^.SelMark.Stroke.Color := $FF1E6FD9;
      R^.SelMark.Stroke.Thickness := 1;
      R^.SelMark.Visible := False;
      (* ---- end layers ---- *)
      R^.Eye := TCheckBox.Create(Item);
      R^.Eye.Parent := Item;
      R^.Eye.Align := TAlignLayout.Left;
      R^.Eye.Width := 22;
      R^.Eye.Margins.Rect := RectF(2, (RowH - 22) / 2, 0, (RowH - 22) / 2);
      R^.Eye.Tag := I;
      R^.Eye.Hint := 'Visible';
      R^.Eye.ShowHint := True;
      R^.Eye.OnChange := ObjEyeChange;
      (* ---- layers: indentation, group disclosure, clip arrow ---- *)
      if (Obj.Depth > 0) or Obj.Clipped or (GroupCount(D) > 0) then
      begin
        Ind := TLayout.Create(Item);
        Ind.Parent := Item;
        Ind.Align := TAlignLayout.Left;
        Ind.HitTest := False;
        Ind.Width := Obj.Depth * 14 + 2;
        (* drawn shapes: the Wine fonts lack the arrow characters *)
        Pth := TPath.Create(Item);
        Pth.Parent := Item;
        Pth.Align := TAlignLayout.Left;
        Pth.Width := 16;
        Pth.Margins.Rect := RectF(3, (RowH - 10) / 2, 3, (RowH - 10) / 2);
        Pth.WrapMode := TPathWrapMode.Fit;
        Pth.HitTest := False;
        Pth.Fill.Color := $FF404040;
        Pth.Stroke.Color := $FF404040;
        Pth.Stroke.Thickness := 1.5;
        if Obj.IsGroup then
        begin
          Pth.Stroke.Kind := TBrushKind.None;
          if TImgGroup(Obj).Collapsed then Pth.Data.Data := 'M0,0 L8,5 L0,10 Z'
          else Pth.Data.Data := 'M0,0 L10,0 L5,8 Z';
          Pth.HitTest := True;
          Pth.Cursor := crHandPoint;
          Pth.Tag := I;
          Pth.Hint := 'Show or hide the group''s contents';
          Pth.ShowHint := True;
          Pth.OnClick := ObjDiscloseClick;
          R^.Disclose := Pth;
        end
        else if Obj.Clipped then
        begin
          (* clipped to the object below: a bent arrow *)
          Pth.Fill.Kind := TBrushKind.None;
          Pth.Data.Data := 'M1,0 L1,7 L9,7 M6,4 L9,7 L6,10';
        end
        else
          Pth.Opacity := 0; (* keeps the indentation *)
      end;
      (* ---- end layers ---- *)
      R^.Img := TImage.Create(Item);
      R^.Img.Parent := Item;
      R^.Img.Align := TAlignLayout.Left;
      R^.Img.Width := FThumbSize;
      R^.Img.Margins.Rect := RectF(2, 4, 4, 4);
      R^.Img.HitTest := False;
      R^.Img.WrapMode := TImageWrapMode.Center;
      if FThumbs.TryGetValue(Obj, C) and not C.Bmp.IsEmpty then
      begin
        R^.Img.Bitmap.Assign(C.Bmp);
        R^.Shown := C.Hash;
        R^.HasShown := True;
      end;
      (* ---- layers: the layer-mask thumbnail (click: paint on the mask;
         Shift-click: enable / disable; Alt-click: view the mask alone) ---- *)
      if Obj.LayerMask <> nil then
      begin
        R^.MaskBox := TRectangle.Create(Item);
        R^.MaskBox.Parent := Item;
        R^.MaskBox.Align := TAlignLayout.Left;
        R^.MaskBox.Width := FThumbSize + 2;
        R^.MaskBox.Margins.Rect := RectF(0, 3, 4, 3);
        R^.MaskBox.Fill.Kind := TBrushKind.None;
        R^.MaskBox.Stroke.Color := $FF1E78D6;
        R^.MaskBox.Stroke.Thickness := 2;
        R^.MaskBox.Stroke.Kind := TBrushKind.None;
        R^.MaskBox.Tag := I;
        R^.MaskBox.Hint := 'Layer mask: click to paint on it, Shift-click to turn it off or on, ' +
          'Alt-click to view it alone';
        R^.MaskBox.ShowHint := True;
        R^.MaskBox.OnMouseDown := ObjMaskThumbDown;
        R^.MaskImg := TImage.Create(Item);
        R^.MaskImg.Parent := R^.MaskBox;
        R^.MaskImg.Align := TAlignLayout.Client;
        R^.MaskImg.HitTest := False;
        R^.MaskImg.WrapMode := TImageWrapMode.Center;
      end;
      (* ---- end layers ---- *)
      R^.Lock := TCheckBox.Create(Item);
      R^.Lock.Parent := Item;
      R^.Lock.Align := TAlignLayout.Right;
      R^.Lock.Width := 50;
      R^.Lock.Margins.Rect := RectF(0, (RowH - 22) / 2, 2, (RowH - 22) / 2);
      R^.Lock.Text := 'Lock';
      R^.Lock.Tag := I;
      R^.Lock.OnChange := ObjLockChange;
      Txt := TLayout.Create(Item);
      Txt.Parent := Item;
      Txt.Align := TAlignLayout.Client;
      Txt.HitTest := False;
      Txt.Padding.Rect := RectF(0, Max(0, (RowH - 36) / 2), 0, 0);
      R^.NameLbl := TLabel.Create(Item);
      R^.NameLbl.Parent := Txt;
      R^.NameLbl.Align := TAlignLayout.Top;
      R^.NameLbl.Height := 18;
      R^.NameLbl.HitTest := False;
      R^.NameLbl.WordWrap := False;
      R^.NameLbl.Trimming := TTextTrimming.Character;
      R^.InfoLbl := TLabel.Create(Item);
      R^.InfoLbl.Parent := Txt;
      R^.InfoLbl.Align := TAlignLayout.Top;
      R^.InfoLbl.Height := 16;
      R^.InfoLbl.HitTest := False;
      R^.InfoLbl.WordWrap := False;
      R^.InfoLbl.Trimming := TTextTrimming.Character;
      R^.InfoLbl.StyledSettings := R^.InfoLbl.StyledSettings - [TStyledSetting.Size, TStyledSetting.FontColor];
      R^.InfoLbl.TextSettings.Font.Size := 10;
      R^.InfoLbl.TextSettings.FontColor := $FF606060;
    end;
    SetLength(FObjRows, N); (* layers: rows inside collapsed groups are left out *)
  finally
    FObjList.EndUpdate;
  end;
  PruneThumbs;
end;

procedure TMainForm.RefreshObjects;
var
  D: TImgDocument;
  I: Integer;
  Obj: TImgObject;
  S: string;
begin
  FNeedObj := False;
  TextEditSyncBar; (* ---- text17: the text bar follows the active object ---- *)
  D := CurDoc;
  FFillingObj := True;
  try
    if ObjStructureKey(D) <> FObjKey then
    begin
      (* the rows (and the captured one) are about to be freed *)
      if FRowPress >= 0 then ObjRowDragEnd(False);
      RebuildObjRows(D);
    end;
    if D = nil then Exit;
    (* names, flags and the selection change in place; no rebuild *)
    for I := 0 to High(FObjRows) do
    begin
      Obj := FObjRows[I].Obj;
      (* FMX labels take '&' as an accelerator marker: double it *)
      S := StringReplace(Obj.Name, '&', '&&', [rfReplaceAll]);
      if FObjRows[I].NameLbl.Text <> S then FObjRows[I].NameLbl.Text := S;
      S := Format('%d%%  %s', [Round(Obj.Opacity * 100 / 255), BlendModeName(Obj.BlendMode)]);
      (* layers: what the row is *)
      if Obj.Clipped then S := S + '  clipped';
      case Obj.PsdKind of
        PsdKindText: S := S + '  ' + TextObjectInfo(Obj); (* ---- livetext ---- *)
        PsdKindSmart: S := S + '  smart object, as drawn';
        PsdKindFill: S := S + '  fill';
        PsdKindPreview: S := S + '  appearance';
      end;
      if (Obj.LayerMask <> nil) and not Obj.LayerMask.Enabled then S := S + '  mask off';
      if Obj.Artboard <> nil then S := S + '  artboard'; (* shapemask *)
      if LayerFxActive(Obj) then S := S + '  fx'; (* fxpsd *)
      if FObjRows[I].InfoLbl.Text <> S then FObjRows[I].InfoLbl.Text := S;
      if FObjRows[I].MaskBox <> nil then
      begin
        if D.MaskTarget and (Obj = D.ActiveLayer) then FObjRows[I].MaskBox.Stroke.Kind := TBrushKind.Solid
        else FObjRows[I].MaskBox.Stroke.Kind := TBrushKind.None;
      end;
      if FObjRows[I].Disclose <> nil then
      begin
        if TImgGroup(Obj).Collapsed then S := 'M0,0 L8,5 L0,10 Z' else S := 'M0,0 L10,0 L5,8 Z';
        if FObjRows[I].Disclose.Data.Data <> S then FObjRows[I].Disclose.Data.Data := S;
      end;
      if FObjRows[I].Eye.IsChecked <> Obj.Visible then FObjRows[I].Eye.IsChecked := Obj.Visible;
      if FObjRows[I].Lock.IsChecked <> Obj.Locked then FObjRows[I].Lock.IsChecked := Obj.Locked;
      if Obj.Visible then FObjRows[I].NameLbl.Opacity := 1 else FObjRows[I].NameLbl.Opacity := 0.55;
      if (Obj = D.Active) and (FObjList.ItemIndex <> FObjRows[I].Item.Index) then
        FObjList.ItemIndex := FObjRows[I].Item.Index;
      (* layers: rows selected besides the active one *)
      if FObjRows[I].SelMark <> nil then
        FObjRows[I].SelMark.Visible := (FSelDoc = D) and (FSelObjs <> nil) and
          FSelObjs.Contains(Obj) and (Obj <> D.ActiveLayer);
    end;
    if D.Active <> nil then
    begin
      FObjOpacity.Value := Round(D.ActiveLayer.Opacity * 100 / 255);
      FObjOpacityLbl.Text := Format('%d%%', [Round(FObjOpacity.Value)]);
      (* ---- blendopt ---- *)
      FObjFill.Value := Round(ObjFillOpacity(D.ActiveLayer) * 100 / 255);
      FObjFillLbl.Text := Format('%d%%', [Round(FObjFill.Value)]);
      FObjFill.Enabled := not (D.ActiveLayer.IsAdjustment and not D.ActiveLayer.IsGroup);
      (* ---- end blendopt ---- *)
      (* layers: Pass Through is offered for groups only *)
      if D.ActiveLayer.IsGroup <> FBlendForGroup then FillBlendCombo(D.ActiveLayer.IsGroup);
      FObjBlend.ItemIndex := BlendComboIndex(D.ActiveLayer.BlendMode);
      if FMaskEditItem <> nil then FMaskEditItem.IsChecked := D.MaskTarget and (D.ActiveLayer.LayerMask <> nil);
      if FMaskViewItem <> nil then FMaskViewItem.IsChecked := D.MaskView;
    end;
  finally
    FFillingObj := False;
  end;
  UpdateThumbs;
end;

procedure TMainForm.UpdateThumbs;
var
  D: TImgDocument;
  I: Integer;
  Th: TRaster;
  H: Cardinal;
  C: TThumbCache;
  R: TIntRect;
  HasSel: Boolean;
begin
  FLastThumb := TThread.GetTickCount;
  D := CurDoc;
  HasSel := (D <> nil) and D.HasSelection;
  if FMaskRow.Visible <> HasSel then
  begin
    FMaskRow.Visible := HasSel;
    (* the GDI+ canvas (Wine) leaves a stale strip without a full repaint *)

    FRightPanel.Repaint;
  end;
  if D = nil then Exit;
  (* only rows whose picture changed get a new bitmap *)
  for I := 0 to High(FObjRows) do
  begin
    (* layers: groups show a folder, PSD text / smart objects a badge *)
    if FObjRows[I].Obj.IsGroup then
      Th := MakeGroupThumb(D.Width, D.Height, FThumbSize, FObjRows[I].Obj = D.ActiveLayer, FObjRows[I].Obj.Visible)
    else
    begin
      Th := MakeObjectThumb(FObjRows[I].Obj, D.Width, D.Height, FThumbSize,
        (FObjRows[I].Obj = D.ActiveLayer) and not D.MaskTarget);
      DrawPsdKindBadge(Th, FObjRows[I].Obj.PsdKind);
    end;
    try
      H := RasterHash(Th);
      if not FThumbs.TryGetValue(FObjRows[I].Obj, C) then
      begin
        C := TThumbCache.Create;
        C.Hash := not H;
        FThumbs.Add(FObjRows[I].Obj, C);
      end;
      if (C.Hash <> H) or C.Bmp.IsEmpty then
      begin
        RasterToBitmap(Th, C.Bmp);
        C.Hash := H;
      end;
    finally
      Th.Free;
    end;
    if not FObjRows[I].HasShown or (FObjRows[I].Shown <> C.Hash) then
    begin
      FObjRows[I].Img.Bitmap.Assign(C.Bmp);
      FObjRows[I].Shown := C.Hash;
      FObjRows[I].HasShown := True;
    end;
    (* layers: the layer-mask thumbnail *)
    if (FObjRows[I].MaskImg <> nil) and (FObjRows[I].Obj.LayerMask <> nil) then
    begin
      Th := MakeLayerMaskThumb(FObjRows[I].Obj.LayerMask, D.Width, D.Height, FThumbSize,
        D.MaskTarget and (FObjRows[I].Obj = D.ActiveLayer));
      try
        H := RasterHash(Th);
        if not FObjRows[I].HasMaskShown or (FObjRows[I].MaskShown <> H) then
        begin
          RasterToBitmap(Th, FObjRows[I].MaskImg.Bitmap);
          FObjRows[I].MaskShown := H;
          FObjRows[I].HasMaskShown := True;
        end;
      finally
        Th.Free;
      end;
    end;
  end;
  if HasSel then
  begin
    Th := MakeMaskThumb(D.Mask, D.Width, D.Height, FThumbSize);
    try
      H := RasterHash(Th);
      if not FMaskShown or (H <> FMaskHash) then
      begin
        RasterToBitmap(Th, FMaskImg.Bitmap);
        FMaskHash := H;
        FMaskShown := True;
        R := D.Mask.Bounds;
        FMaskInfo.Text := Format('%d x %d at %d, %d', [RectWidth(R), RectHeight(R), R.Left, R.Top]);
      end;
    finally
      Th.Free;
    end;
  end;
end;

procedure TMainForm.RefreshHistory;
var
  U: TUndoStack;
  I: Integer;
  Item: TListBoxItem;
begin
  FNeedHist := False;
  FFillingHist := True;
  FHistList.BeginUpdate;
  try
    FHistList.Clear;
    if Current = nil then Exit;
    U := Current.Undo;
    for I := 0 to U.Count do
    begin
      Item := TListBoxItem.Create(FHistList);
      if I = 0 then Item.Text := 'Original'
      else Item.Text := Format('%d. %s', [I, U.Description(I - 1)]);
      Item.Tag := I;
      if I > U.CurrentIndex then Item.Opacity := 0.45;
      FHistList.AddObject(Item);
    end;
    if (U.CurrentIndex >= 0) and (U.CurrentIndex < FHistList.Count) then
      FHistList.ItemIndex := U.CurrentIndex;
  finally
    FHistList.EndUpdate;
    FFillingHist := False;
  end;
  UpdateCommandStates;
  if FHistList.Selected <> nil then FHistList.ScrollToItem(FHistList.Selected);
  FNeedStatus := True;
end;

procedure TMainForm.RefreshStatus;
var
  T: TDocTab;
begin
  FNeedStatus := False;
  T := Current;
  if T = nil then
  begin
    FLblSize.Text := '';
    FLblZoom.Text := '';
    FLblMem.Text := '';
    Exit;
  end;
  FLblSize.Text := Format('%d x %d px', [T.Doc.Width, T.Doc.Height]);
  FLblZoom.Text := Format('%d%%', [Round(T.View.Zoom * 100)]);
  FLblMem.Text := 'Undo: ' + SizeText(T.Undo.MemoryUsed);
end;

procedure TMainForm.RefreshTitle;
var
  T: TDocTab;
  S: string;
begin
  for T in FDocs do
  begin
    S := T.Title;
    if T.Doc.Modified then S := S + ' *';
    if T.Tab.Text <> S then T.Tab.Text := S;
  end;
  T := Current;
  if T = nil then S := AppTitle
  else
  begin
    S := AppTitle + ' - ' + T.Title;
    if T.Doc.Modified then S := S + ' *';
    S := S + HiBitTitleSuffix(T.Doc); (* hibit *)
  end;
  if Caption <> S then Caption := S;
end;

procedure TMainForm.Msg(const S: string);
begin
  FLblMsg.Text := S;
end;

procedure TMainForm.BeginBusy(const S: string);
var
  CS: IFMXCursorService;
begin
  FBusy := True;
  FLastProgress := -100;
  Msg(S);
  FProgress.Value := 0;
  FProgress.Visible := True;
  if TPlatformServices.Current.SupportsPlatformService(IFMXCursorService, CS) then
    CS.SetCursor(crHourGlass);
  Application.ProcessMessages;
end;

procedure TMainForm.EndBusy;
var
  CS: IFMXCursorService;
begin
  if not FBusy then Exit;
  FBusy := False;
  FProgress.Visible := False;
  if TPlatformServices.Current.SupportsPlatformService(IFMXCursorService, CS) then
    CS.SetCursor(crDefault);
end;

procedure TMainForm.ShowError(const S: string);
begin
  TDialogService.MessageDialog(S, TMsgDlgType.mtError, [TMsgDlgBtn.mbOK], TMsgDlgBtn.mbOK, 0,
    procedure(const AResult: TModalResult)
    begin
    end);
end;

function TMainForm.RequireDoc: Boolean;
begin
  Result := CurDoc <> nil;
  if Result then FTools.Cancel;
end;

function TMainForm.RequirePaintable: Boolean;
begin
  Result := RequireDoc;
  if not Result then Exit;
  Result := CanPaintActive(CurDoc);
  if not Result then Msg('The active object is hidden or locked');
end;

(* ---------- File ---------- *)

procedure TMainForm.CmdNew(Sender: TObject);
var
  W, H, Bg: Integer;
  C: TPixel;
  D: TImgDocument;
begin
  W := FNewW; H := FNewH; Bg := FBgKind;
  if not DlgNewImage(W, H, Bg) then Exit;
  FNewW := W; FNewH := H; FBgKind := Bg;
  case Bg of
    1: C := clTransparentPx;
    2: C := FTools.Primary;
  else
    C := clWhitePx;
  end;
  D := TImgDocument.Create(W, H, C);
  ColourTagNew(D); (* colour management: new images use the working space *)
  AddDocument(D, '');
end;

procedure TMainForm.CmdOpen(Sender: TObject);
var
  OD: TOpenDialog;
  I: Integer;
begin
  OD := TOpenDialog.Create(nil);
  try
    OD.Title := 'Open Image';
    OD.Filter := OpenFilter;
    OD.Options := OD.Options + [TOpenOption.ofAllowMultiSelect, TOpenOption.ofFileMustExist];
    if not OD.Execute then Exit;
    for I := 0 to OD.Files.Count - 1 do
      try
        OpenFile(OD.Files[I]);
      except
        on E: Exception do ShowError('Could not open ' + OD.Files[I] + ':'#13#10 + E.Message);
      end;
  finally
    OD.Free;
  end;
end;

procedure TMainForm.CmdRecent(Sender: TObject);
var
  FN: string;
begin
  FN := TMenuItem(Sender).TagString;
  if not FileExists(FN) then
  begin
    ShowError('File not found: ' + FN);
    FRecent.Delete(FRecent.IndexOf(FN));
    SaveRecent;
    RebuildRecentMenu;
    Exit;
  end;
  OpenFile(FN);
end;

procedure TMainForm.CmdSave(Sender: TObject);
begin
  if RequireDoc then SaveTab(Current, False);
end;

procedure TMainForm.CmdSaveAs(Sender: TObject);
begin
  if RequireDoc then SaveTab(Current, True);
end;

procedure TMainForm.CmdRevert(Sender: TObject);
var
  T: TDocTab;
  D: TImgDocument;
  R: TModalResult;
begin
  if not RequireDoc then Exit;
  T := Current;
  if (T.Doc.FileName = '') or not FileExists(T.Doc.FileName) then
  begin
    Msg('This image has not been saved yet');
    Exit;
  end;
  R := mrNo;
  TDialogService.MessageDialog('Revert to the saved version of "' + T.Title + '"?',
    TMsgDlgType.mtConfirmation, [TMsgDlgBtn.mbYes, TMsgDlgBtn.mbNo], TMsgDlgBtn.mbNo, 0,
    procedure(const AResult: TModalResult)
    begin
      R := AResult;
    end);
  if R <> mrYes then Exit;
  D := LoadDocument(T.Doc.FileName);
  try
    ColourOnOpen(D); (* colour management *)
    T.Undo.Push('Revert');
    T.Doc.AssignFrom(D);
    T.Doc.Changed;
    T.Doc.Modified := False;
  finally
    D.Free;
  end;
  T.View.InvalidateAll;
  FNeedStatus := True;
end;

procedure TMainForm.CmdExportWeb(Sender: TObject);
begin
  if RequireDoc then DlgExportWeb(CurDoc);
end;

(* ---- PDF / SVG import and export (FPPdfSvg) ---- *)

function TMainForm.OpenPdfSvgFile(const FN: string): Boolean;
var
  Docs: TDocumentArray;
  Titles: TTitleArray;
  I: Integer;
begin
  Result := ImportPdfSvgFile(FN, Docs, Titles);
  if not Result then Exit;
  for I := 0 to High(Docs) do AddDocument(Docs[I], Titles[I]);
  AddRecent(FN);
  if Length(Docs) = 1 then
    Msg(Format('Opened %s (%d x %d)', [FN, Docs[0].Width, Docs[0].Height]))
  else
    Msg(Format('Opened %d pages of %s', [Length(Docs), FN]));
end;

(* saves a copy: the open image keeps its own file name *)
procedure TMainForm.ExportPdfSvgCopy(const Ext, Filter: string);
var
  SD: TSaveDialog;
  FN: string;
begin
  if not RequireDoc then Exit;
  SD := TSaveDialog.Create(nil);
  try
    SD.Title := 'Export as ' + UpperCase(Copy(Ext, 2, MaxInt));
    SD.Filter := Filter;
    SD.DefaultExt := Copy(Ext, 2, MaxInt);
    if CurDoc.FileName <> '' then SD.FileName := ChangeFileExt(ExtractFileName(CurDoc.FileName), Ext)
    else SD.FileName := Current.Title + Ext;
    SD.FileName := ChangeFileExt(SD.FileName, Ext);
    SD.Options := SD.Options + [TOpenOption.ofOverwritePrompt];
    if not SD.Execute then Exit;
    FN := SD.FileName;
  finally
    SD.Free;
  end;
  if not IsPdfSvgExt(ExtractFileExt(FN)) then FN := FN + Ext;
  if not AskPdfSvgExportOptions(CurDoc, ExtractFileExt(FN)) then Exit;
  BeginBusy('Exporting ' + ExtractFileName(FN) + '...');
  try
    SavePdfSvgFile(CurDoc, FN);
  finally
    EndBusy;
  end;
  Msg('Exported ' + FN);
end;

procedure TMainForm.CmdExportPdf(Sender: TObject);
begin
  ExportPdfSvgCopy('.pdf', 'PDF document (*.pdf)|*.pdf');
end;

procedure TMainForm.CmdExportSvg(Sender: TObject);
begin
  ExportPdfSvgCopy('.svg', 'SVG drawing (*.svg)|*.svg|SVG drawing, compressed (*.svgz)|*.svgz');
end;

(* ---- end PDF / SVG ---- *)

procedure TMainForm.CmdClose(Sender: TObject);
begin
  if Current <> nil then CloseTab(Current);
end;

procedure TMainForm.CmdExit(Sender: TObject);
begin
  Close;
end;

(* ---------- Edit ---------- *)

procedure TMainForm.CmdUndo(Sender: TObject);
begin
  if not RequireDoc then Exit;
  if Current.Undo.CanUndo then
  begin
    Msg('Undo ' + Current.Undo.UndoDescription);
    Current.Undo.Undo;
    RefreshObjects;
  end;
end;

procedure TMainForm.CmdRedo(Sender: TObject);
begin
  if not RequireDoc then Exit;
  if Current.Undo.CanRedo then
  begin
    Msg('Redo ' + Current.Undo.RedoDescription);
    Current.Undo.Redo;
    RefreshObjects;
  end;
end;

procedure TMainForm.CmdHistoryPanel(Sender: TObject);
begin
  CmdShowHistory(Sender);
end;

function TMainForm.SelectionRaster(out R: TIntRect): TRaster;
var
  D: TImgDocument;
  Obj: TImgObject;
  X, Y: Integer;
  P: PPixel;
  M: Byte;
  HasSel: Boolean;
begin
  Result := nil;
  D := CurDoc;
  Obj := D.Active;
  if Obj = nil then Exit;
  HasSel := D.HasSelection;
  if HasSel then R := IntersectIntRect(D.Mask.Bounds, Obj.DocRect)
  else R := IntersectIntRect(Obj.DocRect, IntRect(0, 0, D.Width, D.Height));
  if RectIsEmpty(R) then Exit;
  Result := TRaster.Create(RectWidth(R), RectHeight(R));
  Result.CopyRect(Obj.Raster, IntRect(R.Left - Obj.Left, R.Top - Obj.Top,
    R.Right - Obj.Left, R.Bottom - Obj.Top), 0, 0);
  if HasSel then
    for Y := 0 to Result.Height - 1 do
    begin
      P := Result.PixelPtr(0, Y);
      for X := 0 to Result.Width - 1 do
      begin
        M := D.Mask[R.Left + X, R.Top + Y];
        if M < 255 then P^.A := (P^.A * M) div 255;
        Inc(P);
      end;
    end;
end;

procedure TMainForm.CmdCopy(Sender: TObject);
var
  R: TIntRect;
  Ras: TRaster;
  Bmp: TBitmap;
  Surf: TBitmapSurface;
  Svc: IFMXExtendedClipboardService;
begin
  if not RequireDoc then Exit;
  if not TPlatformServices.Current.SupportsPlatformService(IFMXExtendedClipboardService, Svc) then
  begin
    Msg('Clipboard images are not supported on this platform');
    Exit;
  end;
  Ras := SelectionRaster(R);
  if Ras = nil then
  begin
    Msg('Nothing to copy');
    Exit;
  end;
  Bmp := TBitmap.Create;
  Surf := TBitmapSurface.Create;
  try
    RasterToBitmap(Ras, Bmp);
    Surf.Assign(Bmp);
    Svc.SetImage(Surf);
    Msg(Format('Copied %d x %d', [Ras.Width, Ras.Height]));
  finally
    Surf.Free;
    Bmp.Free;
    Ras.Free;
  end;
end;

procedure TMainForm.ClearSelection(const Desc: string);
var
  P: TMacroParams;
begin
  P := TMacroParams.Create;
  try
    P.SetColor('background', FTools.Secondary);
    RunCmd('edit.clear', P, Desc);
  finally
    P.Free;
  end;
end;

procedure TMainForm.CmdCut(Sender: TObject);
begin
  if not RequirePaintable then Exit;
  CmdCopy(Sender);
  ClearSelection('Cut');
end;

function TMainForm.ClipboardRaster: TRaster;
var
  Svc: IFMXExtendedClipboardService;
  Surf: TBitmapSurface;
  Bmp: TBitmap;
begin
  Result := nil;
  if not TPlatformServices.Current.SupportsPlatformService(IFMXExtendedClipboardService, Svc) then Exit;
  if not Svc.HasImage then Exit;
  Surf := Svc.GetImage;
  if Surf = nil then Exit;
  Bmp := TBitmap.Create;
  try
    Bmp.Assign(Surf);
    Result := BitmapToRaster(Bmp);
  finally
    Bmp.Free;
    Surf.Free;
  end;
end;

procedure TMainForm.CmdPaste(Sender: TObject);
var
  R: TRaster;
  D: TImgDocument;
  Obj: TImgObject;
begin
  if not RequireDoc then Exit;
  R := ClipboardRaster;
  if R = nil then
  begin
    Msg('The clipboard holds no image');
    Exit;
  end;
  D := CurDoc;
  try
    Current.Undo.Push('Paste');
    Obj := TImgObject.Create(Format('Pasted %d', [D.Count]), 0, 0);
    Obj.Raster.Assign(R);
    Obj.Left := (D.Width - R.Width) div 2;
    Obj.Top := (D.Height - R.Height) div 2;
    D.ActiveIndex := D.Count - 1;
    D.AddObject(Obj);
    SelectTool(ltPicker);
  finally
    R.Free;
  end;
end;

procedure TMainForm.CmdPasteNew(Sender: TObject);
var
  R: TRaster;
  D: TImgDocument;
begin
  R := ClipboardRaster;
  if R = nil then
  begin
    Msg('The clipboard holds no image');
    Exit;
  end;
  try
    D := TImgDocument.Create(R.Width, R.Height, clTransparentPx);
    D[0].Raster.Assign(R);
    D.Modified := True;
    AddDocument(D, '');
  finally
    R.Free;
  end;
end;

procedure TMainForm.CmdClear(Sender: TObject);
begin
  if RequirePaintable then ClearSelection('Clear');
end;

procedure TMainForm.CmdFillPrimary(Sender: TObject);
var
  P: TMacroParams;
begin
  if not RequirePaintable then Exit;
  P := TMacroParams.Create;
  try
    P.SetColor('color', FTools.Primary);
    RunCmd('edit.fill', P, 'Fill');
  finally
    P.Free;
  end;
end;

(* ---------- Image ---------- *)

procedure TMainForm.CmdImageSize(Sender: TObject);
var
  W, H: Integer;
  P: TMacroParams;
begin
  if not RequireDoc then Exit;
  if not DlgResize(CurDoc, W, H) then Exit;
  P := TMacroParams.Create;
  try
    P.SetInt('width', W);
    P.SetInt('height', H);
    RunCmd('image.size', P, 'Image Size', True);
  finally
    P.Free;
  end;
  Current.View.ZoomFit;
end;

procedure TMainForm.CmdCanvasSize(Sender: TObject);
var
  W, H, OX, OY: Integer;
  P: TMacroParams;
begin
  if not RequireDoc then Exit;
  if not DlgCanvasSize(CurDoc, W, H, OX, OY) then Exit;
  P := TMacroParams.Create;
  try
    P.SetInt('width', W);
    P.SetInt('height', H);
    (* the anchor, not the offsets, so a replay fits other image sizes *)
    P.SetStr('anchor', AnchorName(DlgCanvasLastAnchor));
    RunCmd('image.canvas-size', P, 'Canvas Size');
  finally
    P.Free;
  end;
  Current.View.ZoomFit;
end;

procedure TMainForm.CmdRotCW(Sender: TObject);
begin
  if not RequireDoc then Exit;
  RunCmd('image.rotate', MacroParams(['angle', '90']), 'Rotate 90 CW');
end;

procedure TMainForm.CmdRotCCW(Sender: TObject);
begin
  if not RequireDoc then Exit;
  RunCmd('image.rotate', MacroParams(['angle', '-90']), 'Rotate 90 CCW');
end;

procedure TMainForm.CmdRot180(Sender: TObject);
begin
  if not RequireDoc then Exit;
  RunCmd('image.rotate', MacroParams(['angle', '180']), 'Rotate 180');
end;

procedure TMainForm.CmdFlipH(Sender: TObject);
begin
  if not RequireDoc then Exit;
  RunCmd('image.flip', MacroParams(['direction', 'horizontal']), 'Flip Horizontal');
end;

procedure TMainForm.CmdFlipV(Sender: TObject);
begin
  if not RequireDoc then Exit;
  RunCmd('image.flip', MacroParams(['direction', 'vertical']), 'Flip Vertical');
end;

procedure TMainForm.CmdCropToMask(Sender: TObject);
begin
  if not RequireDoc then Exit;
  if not CurDoc.HasSelection then
  begin
    Msg('Crop to Mask needs a mask');
    Exit;
  end;
  RunCmd('image.crop-to-mask', nil, 'Crop to Mask');
  Current.View.ZoomFit;
end;

procedure TMainForm.CmdFlatten(Sender: TObject);
begin
  if not RequireDoc then Exit;
  RunCmd('image.flatten', nil, 'Flatten');
end;

procedure TMainForm.CmdImageInfo(Sender: TObject);
begin
  if RequireDoc then DlgImageInfo(CurDoc, Current.Undo.MemoryUsed, Current.Undo.Count);
end;

(* ---------- colour management: Image > Colour Profile, View > monitor profile ---------- *)

procedure TMainForm.CmdAssignProfile(Sender: TObject);
var
  P: TColourProfileParams;
begin
  if not RequireDoc then Exit;
  P := FColourParams;
  P.Profile := CurDoc.IccProfile;
  if not DlgColourProfile(CurDoc, False, P) then Exit;
  FColourParams.Intent := P.Intent;
  FColourParams.BPC := P.BPC;
  if IccSameProfile(P.Profile, CurDoc.IccProfile) then Exit;
  Current.Undo.Push('Assign Profile');
  ColourAssign(CurDoc, P);
  Msg('Profile assigned: ' + P.Name);
end;

procedure TMainForm.CmdConvertProfile(Sender: TObject);
var
  P: TColourProfileParams;
begin
  if not RequireDoc then Exit;
  P := FColourParams;
  if Length(P.Profile) = 0 then P.Profile := ColourWorkingProfile;
  if not DlgColourProfile(CurDoc, True, P) then Exit;
  FColourParams := P;
  if IccSameProfile(P.Profile, CurDoc.IccProfile) then Exit;
  Current.Undo.Push('Convert to Profile');
  BeginBusy('Converting colours...');
  try
    ColourConvert(CurDoc, P);
  finally
    EndBusy;
  end;
  Msg('Converted to ' + P.Name);
end;

procedure TMainForm.ColourRefreshViews;
var
  I: Integer;
begin
  ColourDisplayChanged;
  for I := 0 to FDocs.Count - 1 do
    FDocs[I].View.InvalidateAll;
  if FMonitorItem <> nil then FMonitorItem.IsChecked := ColourSettings.UseMonitorProfile;
end;

procedure TMainForm.ColourMonitorMoved;
var
  I: Integer;
begin
  for I := 0 to FDocs.Count - 1 do
    FDocs[I].View.InvalidateAll;
  if ColourMonitorProfileAvailable then
    Msg('Display uses ' + ColourMonitorProfileName + ' (' + ColourMonitorDevice + ')')
  else
    Msg('No profile for monitor ' + ColourMonitorDevice + '; the display is treated as sRGB');
end;

procedure TMainForm.CmdColourSettings(Sender: TObject);
var
  S: TColourSettings;
begin
  S := ColourSettings;
  if not DlgColourSettings(S) then Exit;
  ColourSettings := S;
  ColourRefreshViews;
  SaveSettings;
end;

procedure TMainForm.CmdMonitorProfile(Sender: TObject);
begin
  ColourSettings.UseMonitorProfile := not ColourSettings.UseMonitorProfile;
  ColourRefreshViews;
  if ColourSettings.UseMonitorProfile then
  begin
    if ColourMonitorProfileAvailable then Msg('Display uses ' + ColourMonitorProfileName)
    else Msg('No monitor profile found; the display is treated as sRGB');
  end
  else
    Msg('Display treated as sRGB');
  SaveSettings;
end;

(* ---------- Mask ---------- *)

procedure TMainForm.CmdSelectAll(Sender: TObject);
begin
  if not RequireDoc then Exit;
  RunCmd('mask.all', nil, 'Mask All');
end;

procedure TMainForm.CmdSelectNone(Sender: TObject);
begin
  if not RequireDoc then Exit;
  if not CurDoc.HasSelection then Exit;
  RunCmd('mask.none', nil, 'Mask None');
end;

procedure TMainForm.CmdInvertMask(Sender: TObject);
begin
  if not RequireDoc then Exit;
  RunCmd('mask.invert', nil, 'Invert Mask');
end;

procedure TMainForm.MaskCommand(const Desc: string; Op: Integer);
const
  Defaults: array[0..4] of Integer = (4, 4, 4, 4, 3);
  Prompts: array[0..4] of string = ('Feather radius (px)', 'Grow by (px)', 'Shrink by (px)',
    'Border width (px)', 'Smooth radius (px)');
  Ids: array[0..4] of string = ('mask.feather', 'mask.grow', 'mask.shrink', 'mask.border',
    'mask.smooth');
var
  V: Integer;
begin
  if not RequireDoc then Exit;
  if not CurDoc.HasSelection then
  begin
    Msg(Desc + ' needs a mask');
    Exit;
  end;
  V := Defaults[Op];
  if not DlgNumber(Desc, Prompts[Op], 1, 250, V) then Exit;
  RunCmd(Ids[Op], MacroParams(['pixels', IntToStr(V)]), Desc, True);
end;

procedure TMainForm.CmdFeather(Sender: TObject);
begin
  MaskCommand('Feather Mask', 0);
end;

procedure TMainForm.CmdGrow(Sender: TObject);
begin
  MaskCommand('Grow Mask', 1);
end;

procedure TMainForm.CmdShrink(Sender: TObject);
begin
  MaskCommand('Shrink Mask', 2);
end;

procedure TMainForm.CmdBorder(Sender: TObject);
begin
  MaskCommand('Border Mask', 3);
end;

procedure TMainForm.CmdSmooth(Sender: TObject);
begin
  MaskCommand('Smooth Mask', 4);
end;

procedure TMainForm.CmdMaskFromAlpha(Sender: TObject);
begin
  if not RequireDoc then Exit;
  RunCmd('mask.from-alpha', nil, 'Mask from Object');
end;

procedure TMainForm.CmdObjFromMask(Sender: TObject);
begin
  if not RequireDoc then Exit;
  if RunCmd('mask.to-object', MacroParams(['cut', 'false']), 'Create Object from Mask') then
    SelectTool(ltPicker);
end;

procedure TMainForm.CmdCutObjFromMask(Sender: TObject);
begin
  if not RequirePaintable then Exit;
  if RunCmd('mask.to-object', MacroParams(['cut', 'true']), 'Cut Object from Mask') then
    SelectTool(ltPicker);
end;

(* ---------- Object ---------- *)

procedure TMainForm.CmdObjNew(Sender: TObject);
begin
  if not RequireDoc then Exit;
  RunCmd('object.new', nil, 'New Object');
end;

procedure TMainForm.CmdObjDuplicate(Sender: TObject);
begin
  if not RequireDoc then Exit;
  if LayerRunOnSelection('object.duplicate', 'Duplicate Objects') then Exit; (* layers: several rows *)
  RunCmd('object.duplicate', nil, 'Duplicate Object');
end;

procedure TMainForm.CmdObjDelete(Sender: TObject);
begin
  if not RequireDoc then Exit;
  if CurDoc.Count <= 1 then
  begin
    Msg('The last object cannot be deleted');
    Exit;
  end;
  if LayerRunOnSelection('object.delete', 'Delete Objects') then Exit; (* layers: several rows *)
  RunCmd('object.delete', nil, 'Delete Object');
end;

procedure TMainForm.CmdObjMergeDown(Sender: TObject);
begin
  if not RequireDoc then Exit;
  if LayerRunOnSelection('object.merge', 'Merge Objects') then Exit; (* layers: several rows *)
  if CurDoc.ActiveIndex <= 0 then Exit;
  RunCmd('object.merge-down', nil, 'Merge Down');
end;

procedure TMainForm.CmdObjCombineAll(Sender: TObject);
begin
  if not RequireDoc then Exit;
  if CurDoc.Count <= 1 then Exit;
  RunCmd('image.flatten', nil, 'Combine All Objects');
end;

procedure TMainForm.MoveActive(Delta: Integer; Absolute: Boolean);
var
  D: TImgDocument;
  I, Target: Integer;
  Where: string;
begin
  if not RequireDoc then Exit;
  D := CurDoc;
  I := D.ActiveIndex;
  if I <= 0 then
  begin
    Msg('The background object stays at the bottom');
    Exit;
  end;
  if Absolute then
  begin
    if Delta > 0 then Target := D.Count - 1 else Target := 1;
  end
  else
    Target := I + Delta;
  Target := EnsureRange(Target, 1, D.Count - 1);
  if Target = I then Exit;
  if Absolute then
  begin
    if Delta > 0 then Where := 'front' else Where := 'back';
  end
  else if Delta > 0 then Where := 'forward'
  else Where := 'backward';
  RunCmd('object.arrange', MacroParams(['to', Where]), 'Arrange Object');
end;

procedure TMainForm.CmdObjForward(Sender: TObject);
begin
  MoveActive(1, False);
end;

procedure TMainForm.CmdObjBackward(Sender: TObject);
begin
  MoveActive(-1, False);
end;

procedure TMainForm.CmdObjToFront(Sender: TObject);
begin
  MoveActive(1, True);
end;

procedure TMainForm.CmdObjToBack(Sender: TObject);
begin
  MoveActive(-1, True);
end;

procedure TMainForm.CmdObjProps(Sender: TObject);
var
  Obj: TImgObject;
  N: string;
  Op: Byte;
  B: TBlendMode;
  V, L: Boolean;
  P: TMacroParams;
begin
  if not RequireDoc then Exit;
  Obj := CurDoc.ActiveLayer; (* layers: never the mask *)
  if Obj = nil then Exit;
  B := Obj.BlendMode;
  if not DlgObjectProps(Obj, N, Op, B, V, L) then Exit;
  P := TMacroParams.Create;
  try
    P.SetStr('name', N);
    P.SetInt('opacity', Op);
    P.SetStr('blend', MacroSlug(BlendModeName(B)));
    P.SetBool('visible', V);
    P.SetBool('locked', L);
    RunCmd('object.properties', P, 'Object Properties');
  finally
    P.Free;
  end;
end;

procedure TMainForm.CmdObjAlignCenter(Sender: TObject);
var
  Obj: TImgObject;
begin
  if not RequireDoc then Exit;
  Obj := CurDoc.Active;
  if (Obj = nil) or Obj.Locked then Exit;
  RunCmd('object.align-center', nil, 'Align Center');
end;

function TMainForm.RequireTransformable: Boolean;
begin
  Result := RequireDoc and (CurDoc.Active <> nil);
  if not Result then Exit;
  Result := not CurDoc.Active.Locked;
  if not Result then Msg('The active object is locked');
end;

procedure TMainForm.TransformActive(const Desc: string; SX, SY, Angle: Single; Q: TResampleQuality);
const
  QNames: array[TResampleQuality] of string = ('nearest', 'bilinear', 'bicubic');
var
  Obj: TImgObject;
  P: TMacroParams;
  Id: string;
begin
  if not RequireTransformable then Exit;
  Obj := CurDoc.Active;
  P := TMacroParams.Create;
  try
    (* quarter turns and flips have their own commands (lossless) *)
    if (SX = -1) and (SY = 1) and (Angle = 0) then
    begin
      Id := 'object.flip';
      P.SetStr('direction', 'horizontal');
    end
    else if (SX = 1) and (SY = -1) and (Angle = 0) then
    begin
      Id := 'object.flip';
      P.SetStr('direction', 'vertical');
    end
    else if (SX = 1) and (SY = 1) and (Abs(Angle) = 90) then
    begin
      Id := 'object.rotate';
      P.SetInt('angle', Round(Angle));
    end
    else
    begin
      Id := 'object.transform';
      P.SetInt('width', Max(1, Round(Obj.Raster.Width * SX)));
      P.SetInt('height', Max(1, Round(Obj.Raster.Height * SY)));
      P.SetFloat('angle', Angle);
      P.SetStr('quality', QNames[Q]);
    end;
    if not RunCmd(Id, P, Desc, True) then Exit;
  finally
    P.Free;
  end;
  Msg(Format('%s: %d x %d', [Desc, Obj.Raster.Width, Obj.Raster.Height]));
end;

procedure TMainForm.CmdObjTransform(Sender: TObject);
const
  QNames: array[TResampleQuality] of string = ('nearest', 'bilinear', 'bicubic');
var
  Obj: TImgObject;
  W, H: Integer;
  A: Single;
  Q: TResampleQuality;
  P: TMacroParams;
begin
  if not RequireTransformable then Exit;
  Obj := CurDoc.Active;
  W := Obj.Raster.Width;
  H := Obj.Raster.Height;
  A := 0;
  Q := FXformQuality;
  if not DlgTransform(Obj, W, H, A, Q) then Exit;
  FXformQuality := Q;
  if (W = Obj.Raster.Width) and (H = Obj.Raster.Height) and (Abs(A) < 0.01) then Exit;
  (* angle 0 is a plain resize to the exact pixel size *)
  P := TMacroParams.Create;
  try
    P.SetInt('width', W);
    P.SetInt('height', H);
    if Abs(A) < 0.01 then P.SetFloat('angle', 0) else P.SetFloat('angle', A);
    P.SetStr('quality', QNames[Q]);
    if not RunCmd('object.transform', P, 'Transform Object', True) then Exit;
  finally
    P.Free;
  end;
  if Abs(A) < 0.01 then
    Msg(Format('Object resized to %d x %d', [Obj.Raster.Width, Obj.Raster.Height]))
  else
    Msg(Format('%s: %d x %d', ['Transform Object', Obj.Raster.Width, Obj.Raster.Height]));
end;

(* quarter turns and flips land on whole pixels, so nearest keeps them lossless *)
procedure TMainForm.CmdObjRotCW(Sender: TObject);
begin
  TransformActive('Rotate Object 90 CW', 1, 1, 90, rqNearest);
end;

procedure TMainForm.CmdObjRotCCW(Sender: TObject);
begin
  TransformActive('Rotate Object 90 CCW', 1, 1, -90, rqNearest);
end;

procedure TMainForm.CmdObjFlipH(Sender: TObject);
begin
  TransformActive('Flip Object Horizontal', -1, 1, 0, rqNearest);
end;

procedure TMainForm.CmdObjFlipV(Sender: TObject);
begin
  TransformActive('Flip Object Vertical', 1, -1, 0, rqNearest);
end;

(* ---------- Effects ---------- *)

procedure TMainForm.RunFilter(Index: Integer; const P: TSingleArray; const C: TPixel);
var
  Info: TFilterInfo;
  MP: TMacroParams;
begin
  if not RequirePaintable then Exit;
  Info := FilterInfo(Index);
  MP := TMacroParams.Create;
  try
    EffectToParams(Index, P, C, MP);
    if not RunCmd(EffectCommandId(Index), MP, 'Effect: ' + Info.Name, True) then Exit;
  finally
    MP.Free;
  end;
  FLastFilter := Index;
  FLastParams := Copy(P);
  FLastColor := C;
  Msg('Applied ' + Info.Name);
  if (CurDoc.Active <> nil) and CurDoc.Active.IsAdjustment then Msg('Applied ' + Info.Name + ' to the adjustment layer''s mask'); (* adjustment layers *)
end;

procedure TMainForm.CmdEffect(Sender: TObject);
var
  Idx, I: Integer;
  Info: TFilterInfo;
  P: TSingleArray;
  C: TPixel;
  ShMP: TMacroParams; (* adjmore *)
begin
  if not RequirePaintable then Exit;
  Idx := Round(TMenuItem(Sender).TagFloat);
  Info := FilterInfo(Idx);
  (* ---- adjmore: Shadows/Highlights has its own dialog (ten settings) ---- *)
  if SameText(Info.Name, ShFilterName) then
  begin
    ShMP := TMacroParams.Create;
    try
      if DlgShadowHighEffect(CurDoc, ShMP) and
        RunCmd(EffectCommandId(Idx), ShMP, 'Effect: ' + Info.Name, True) then
        Msg('Applied ' + Info.Name);
    finally
      ShMP.Free;
    end;
    Exit;
  end;
  (* ---- end adjmore ---- *)
  C := FLastColor;
  if (Info.ParamCount > 0) or Info.UsesColor then
  begin
    if Info.UsesColor then C := FTools.Primary;
    if not DlgEffectsGallery(CurDoc, Idx, P, C) then Exit;
  end
  else
  begin
    SetLength(P, Info.ParamCount);
    for I := 0 to Info.ParamCount - 1 do P[I] := Info.Params[I].DefValue;
  end;
  RunFilter(Idx, P, C);
end;

procedure TMainForm.CmdEffectsGallery(Sender: TObject);
var
  Idx: Integer;
  P: TSingleArray;
  C: TPixel;
begin
  if not RequirePaintable then Exit;
  Idx := FLastFilter;
  if Idx < 0 then Idx := 0;
  C := FTools.Primary;
  if DlgEffectsGallery(CurDoc, Idx, P, C) then RunFilter(Idx, P, C);
end;

procedure TMainForm.CmdRepeatEffect(Sender: TObject);
begin
  if FLastFilter < 0 then
  begin
    Msg('No effect applied yet');
    Exit;
  end;
  RunFilter(FLastFilter, FLastParams, FLastColor);
end;

(* ---------- View ---------- *)

procedure TMainForm.CmdZoomIn(Sender: TObject);
begin
  if Current <> nil then Current.View.ZoomIn;
end;

procedure TMainForm.CmdZoomOut(Sender: TObject);
begin
  if Current <> nil then Current.View.ZoomOut;
end;

procedure TMainForm.CmdZoomFit(Sender: TObject);
begin
  if Current <> nil then Current.View.ZoomFit;
end;

procedure TMainForm.CmdZoom100(Sender: TObject);
begin
  if Current <> nil then Current.View.ZoomActual;
end;

procedure TMainForm.CmdShowGrid(Sender: TObject);
var
  T: TDocTab;
begin
  FGridItem.IsChecked := not FGridItem.IsChecked;
  for T in FDocs do T.View.ShowGrid := FGridItem.IsChecked;
  GuidePrefs.ShowGrid := FGridItem.IsChecked;
  SaveGuidePrefs(SettingsFileName);
end;

procedure TMainForm.CmdShowObjects(Sender: TObject);
begin
  FObjPalItem.IsChecked := not FObjPalItem.IsChecked;
  LayoutRightPanel;
end;

procedure TMainForm.CmdShowHistory(Sender: TObject);
begin
  FHistItem.IsChecked := not FHistItem.IsChecked;
  FHistItem2.IsChecked := FHistItem.IsChecked;
  LayoutRightPanel;
  if FHistItem.IsChecked then FBottomTabs.ActiveTab := FHistTab;
end;

procedure TMainForm.CmdShowBrushes(Sender: TObject);
begin
  FShowBrushes := not FShowBrushes;
  FBrushItem.IsChecked := FShowBrushes;
  LayoutRightPanel;
  if FShowBrushes then FBottomTabs.ActiveTab := FBrushTab;
  SaveSettings;
end;

procedure TMainForm.CmdThumbSize(Sender: TObject);
var
  I: Integer;
begin
  FThumbSize := Round(TMenuItem(Sender).TagFloat);
  for I := 0 to High(FThumbItems) do
    FThumbItems[I].IsChecked := ThumbSizes[I] = FThumbSize;
  SaveSettings;
  FThumbs.Clear;
  FObjKey := '';
  FMaskShown := False;
  FMaskRow.Height := FThumbSize + 8;
  FMaskImg.Width := FThumbSize;
  FMaskTxt.Padding.Rect := RectF(0, Max(0, (FThumbSize + 8 - 36) / 2), 0, 0);
  RefreshObjects;
end;

(* ---------- brush presets ---------- *)

procedure TMainForm.BrushPresetApply(Sender: TObject; P: TBrushPreset);
var
  T: TFPTool;
begin
  T := KindToFPTool(P.Tool);
  FTools.ApplyBrush(T, ClampBrushSettings(P.Settings));
  SelectTool(T);
end;

function TMainForm.BrushPresetCurrent(Sender: TObject; out K: TToolKind; out S: TBrushSettings): Boolean;
begin
  Result := FPToolToKind(FTools.Tool, K);
  S := FTools.Brushes[FTools.Tool];
end;

procedure TMainForm.BrushPresetMsg(Sender: TObject; const S: string);
begin
  Msg(S);
end;

procedure TMainForm.CmdAbout(Sender: TObject);
begin
  DlgAbout;
end;

(* WebP keeps the quality choice: 100 writes lossless VP8L, lower values lossy VP8 *)
procedure SaveWebPFile(Doc: TImgDocument; const FileName: string; Quality: Integer);
var
  FS: TFileStream;
begin
  FS := TFileStream.Create(FileName, fmCreate);
  try
    SaveWebP(Doc, FS, Quality >= 100, Quality);
  finally
    FS.Free;
  end;
  Doc.FileName := FileName;
  Doc.Modified := False;
end;

(* AVIF: Quality 100 is lossless 4:4:4. The native encoder is single-threaded,
   so the speed preset drops as the picture grows to keep a save to seconds:
   up to 2 MP speed 6, up to 6 MP speed 8, larger speed 10. *)
procedure SaveAvifFile(Doc: TImgDocument; const FileName: string; Quality: Integer);
var
  FS: TFileStream;
  MP: Double;
  Speed: Integer;
begin
  MP := Doc.Width * Doc.Height / 1e6;
  if MP <= 2 then Speed := 6
  else if MP <= 6 then Speed := 8
  else Speed := 10;
  FS := TFileStream.Create(FileName, fmCreate);
  try
    SaveAvif(Doc, FS, Quality, Speed, False);
  finally
    FS.Free;
  end;
  Doc.FileName := FileName;
  Doc.Modified := False;
end;

(* ---------- feature modules (FPPlugins) ---------- *)

constructor TMainHost.Create(AForm: TMainForm);
begin
  inherited Create;
  F := AForm;
end;

function TMainHost.Doc: TImgDocument;
begin
  Result := F.CurDoc;
end;

function TMainHost.Undo: TUndoStack;
begin
  if F.Current <> nil then Result := F.Current.Undo else Result := nil;
end;

function TMainHost.MainForm: TCommonCustomForm;
begin
  Result := F;
end;

function TMainHost.PrimaryColor: TPixel;
begin
  Result := F.FTools.Primary;
end;

function TMainHost.SecondaryColor: TPixel;
begin
  Result := F.FTools.Secondary;
end;

procedure TMainHost.SetPrimaryColor(const C: TPixel);
begin
  F.FTools.Primary := C;
  F.RefreshSwatches;
end;

procedure TMainHost.DocChanged;
var
  T: TDocTab;
begin
  T := F.Current;
  if T <> nil then
  begin
    T.View.InvalidateAll;
    (* Straighten, crop and similar commands change the canvas size *)
    if (T.KnownW <> T.Doc.Width) or (T.KnownH <> T.Doc.Height) then
    begin
      T.KnownW := T.Doc.Width;
      T.KnownH := T.Doc.Height;
      T.View.ZoomFit;
    end;
  end;
  F.RefreshAll;
end;

procedure TMainHost.OpenDocument(ADoc: TImgDocument; const Title: string);
begin
  if ADoc <> nil then F.AddDocument(ADoc, Title);
end;

procedure TMainHost.OpenFile(const FileName: string);
begin
  F.OpenFile(FileName);
end;

procedure TMainHost.SetStatus(const Text: string);
begin
  F.Msg(Text);
end;

(* ---- adjustment layers ---- *)
procedure TMainHost.RefreshView;
begin
  if F.Current <> nil then F.Current.View.RefreshComposite;
end;
(* ---- end adjustment layers ---- *)

function TMainHost.SettingsDir: string;
begin
  (* %APPDATA%\FMXPaint on Windows, the same folder as settings.ini (the
     8BF plug-in scan reads plugins.ini from here before any host exists) *)
  Result := ExtractFilePath(F.SettingsFileName);
  ForceDirectories(Result);
end;

function TMainHost.RunCommand(const Id: string; P: TMacroParams; const UndoName: string): Boolean;
begin
  Result := (F.Current <> nil) and F.RunCmd(Id, P, UndoName, True);
  if Result then DocChanged;
end;

(* ---- agent ---- *)
procedure TMainHost.ShowPanel(const Caption: string);
var
  I: Integer;
begin
  for I := 0 to High(F.FPanelItems) do
    if SameText(GetPanel(I).Caption, Caption) then
    begin
      if not F.FPanelItems[I].IsChecked then
        F.CmdTogglePanel(F.FPanelItems[I])
      else
      begin
        F.FBottomTabs.ActiveTab := F.FPanelTabs[I];
        F.BottomTabsChange(F.FBottomTabs);
      end;
      Exit;
    end;
end;
(* ---- end agent ---- *)

(* ---------- macro-recordable commands: the central runner ---------- *)

function TMainForm.RunCmd(const Id: string; P: TMacroParams; const UndoName: string;
  Busy: Boolean): Boolean;
var
  T: TDocTab;
  Cmd: TMacroCommand;
  R: TMacroParams;
  Ctx: TMacroContext;
begin
  Result := False;
  TextEditCommit; (* ---- livetext: the text being edited first ---- *)
  T := Current;
  if T = nil then Exit;
  Cmd := FindMacroCommand(Id);
  if Cmd = nil then raise EMacroError.CreateFmt('Unknown command "%s"', [Id]);
  R := ResolveMacroParams(Cmd, P);
  Ctx := TMacroContext.Create;
  try
    Ctx.SourceFile := T.Doc.FileName;
    Ctx.Progress := FilterProgress;
    Ctx.SaveRaster := MacroSaveRaster;
    if Busy then BeginBusy(UndoName + '...');
    try
      T.Undo.Push(UndoName);
      try
        Cmd.Exec(Cmd, T.Doc, R, Ctx);
      except
        on E: EMacroError do
        begin
          (* a problem the command reports (nothing to copy, locked ...) *)
          T.Undo.Undo;
          (* ---- agent ---- *)
          if HostCommandErrorsRaise then raise;
          (* ---- end agent ---- *)
          EndBusy;
          Msg(E.Message);
          Exit;
        end;
        on Exception do
        begin
          T.Undo.Undo;
          raise;
        end;
      end;
      T.Doc.Changed;
    finally
      if Busy then EndBusy;
    end;
    MacroRecorder.Add(Id, R);
    Result := True;
  finally
    Ctx.Free;
    R.Free;
  end;
end;

procedure TMainForm.BuildRecIndicator;
begin
  FLblRec := TLabel.Create(Self);
  FLblRec.Parent := FStatus;
  FLblRec.Align := TAlignLayout.Right;
  FLblRec.Width := 230;
  FLblRec.StyledSettings := FLblRec.StyledSettings - [TStyledSetting.FontColor, TStyledSetting.Style];
  FLblRec.TextSettings.FontColor := $FFD01818;
  FLblRec.TextSettings.Font.Style := [TFontStyle.fsBold];
  FLblRec.Visible := False;
  MacroRecorder.OnChange := RecorderChanged;
end;

procedure TMainForm.RecorderChanged(Sender: TObject);
begin
  if FLblRec = nil then Exit;
  FLblRec.Visible := MacroRecorder.Recording;
  if MacroRecorder.Recording then
    FLblRec.Text := Format(#$25CF' REC  %s (%d steps)', [MacroRecorder.Macro.Name,
      MacroRecorder.Macro.Count]);
end;

procedure TMainForm.AddPluginItems(Parent: TMenuItem; const MenuName: string);
var
  I, J, P: Integer;
  C: TFPCommand;
  Subs: TStringList;
  Owner, It, Found: TMenuItem;
  Path, Part, Key: string;
  Started: Boolean;
begin
  Started := False;
  Subs := TStringList.Create;
  try
    for I := 0 to CommandCount - 1 do
    begin
      C := GetCommand(I);
      if not SameText(C.Menu, MenuName) then Continue;
      if not Started then
      begin
        Started := True;
        if (Parent.ItemsCount > 0) and (Parent.Items[Parent.ItemsCount - 1].Text <> '-') then
          AddMenu(Parent, '-', nil);
      end;
      (* SubMenu may name a path: 'Plug-in Filters|Distort' *)
      Owner := Parent;
      Path := C.SubMenu;
      Key := '';
      while Path <> '' do
      begin
        P := Pos('|', Path);
        if P > 0 then
        begin
          Part := Copy(Path, 1, P - 1);
          Delete(Path, 1, P);
        end
        else
        begin
          Part := Path;
          Path := '';
        end;
        if Part = '' then Continue;
        Key := Key + '|' + LowerCase(Part);
        J := Subs.IndexOf(Key);
        if J >= 0 then
          Found := TMenuItem(Subs.Objects[J])
        else
        begin
          Found := AddMenu(Owner, Part, nil);
          Subs.AddObject(Key, Found);
        end;
        Owner := Found;
      end;
      It := TMenuItem.Create(Self);
      It.Text := C.Caption;
      It.Tag := I;
      It.OnClick := PluginDispatch;
      if C.ShortCut <> 0 then It.ShortCut := C.ShortCut;
      It.Parent := Owner;
      J := Length(FPlugItems);
      SetLength(FPlugItems, J + 1);
      FPlugItems[J].Item := It;
      FPlugItems[J].Need := C.Needs;
    end;
  finally
    Subs.Free;
  end;
end;

procedure TMainForm.AddPluginTopMenus;
const
  Builtin: array[0..7] of string = ('File', 'Edit', 'Image', 'Mask', 'Object', 'Effects', 'View', 'Help');
var
  Names: TStringList;
  I, K: Integer;
  Known: Boolean;
  M: TMenuItem;
  N: string;
begin
  (* menus FPMain does not have itself (Web, Tools, ...), in registration
     order, Web and Tools first *)
  Names := TStringList.Create;
  try
    Names.Add('Web');
    Names.Add('Tools');
    for I := 0 to CommandCount - 1 do
    begin
      N := GetCommand(I).Menu;
      Known := False;
      for K := 0 to High(Builtin) do
        if SameText(N, Builtin[K]) then Known := True;
      if not Known and (Names.IndexOf(N) < 0) then Names.Add(N);
    end;
    for I := 0 to Names.Count - 1 do
    begin
      Known := False;
      for K := 0 to CommandCount - 1 do
        if SameText(GetCommand(K).Menu, Names[I]) then Known := True;
      if not Known then Continue;
      M := AddMenu(FMenu, '&' + Names[I], nil);
      AddPluginItems(M, Names[I]);
    end;
  finally
    Names.Free;
  end;
end;

procedure TMainForm.PluginDispatch(Sender: TObject);
var
  I: Integer;
  C: TFPCommand;
begin
  if FBusy then Exit;
  I := TMenuItem(Sender).Tag;
  if (I < 0) or (I >= CommandCount) then Exit;
  C := GetCommand(I);
  TextEditCommit; (* ---- livetext ---- *)
  if not NeedSatisfied(FHost, C.Needs) then Exit;
  try
    C.Proc(FHost);
  except
    on E: Exception do
    begin
      EndBusy;
      ShowError(E.Message);
    end;
  end;
  RefreshAll;
end;

procedure TMainForm.BuildPluginPanels;
var
  I: Integer;
begin
  SetLength(FPanelTabs, PanelCount);
  SetLength(FPanelCtls, PanelCount);
  SetLength(FPanelDirty, PanelCount);
  for I := 0 to PanelCount - 1 do
  begin
    FPanelTabs[I] := TTabItem.Create(FBottomTabs);
    FPanelTabs[I].Parent := FBottomTabs;
    FPanelTabs[I].Text := GetPanel(I).Caption;
    FPanelTabs[I].Tag := I;
    FPanelCtls[I] := nil;
    FPanelDirty[I] := True;
  end;
end;

procedure TMainForm.EnsurePanel(I: Integer);
var
  P: TFPPanel;
begin
  if (I < 0) or (I > High(FPanelTabs)) or (FPanelCtls[I] <> nil) then Exit;
  P := GetPanel(I);
  (* built on first show: the Browser scans folders, others render thumbnails *)
  try
    FPanelCtls[I] := P.Factory(FHost, FPanelTabs[I]);
  except
    on E: Exception do
    begin
      FPanelCtls[I] := nil;
      ShowError(P.Caption + ' panel: ' + E.Message);
      Exit;
    end;
  end;
  if FPanelCtls[I] <> nil then
  begin
    if FPanelCtls[I].Parent = nil then FPanelCtls[I].Parent := FPanelTabs[I];
    if FPanelCtls[I].Align = TAlignLayout.None then FPanelCtls[I].Align := TAlignLayout.Client;
  end;
  FPanelDirty[I] := True;
end;

procedure TMainForm.NotifyPanels;
var
  I: Integer;
  P: TFPPanel;
  Active: TTabItem;
begin
  FNeedPanels := False;
  Active := nil;
  if (FBottomTabs <> nil) and FBottomTabs.Visible then Active := FBottomTabs.ActiveTab;
  for I := 0 to High(FPanelTabs) do
  begin
    FPanelDirty[I] := True;
    (* only the panel on show works now; the others catch up when shown *)
    if (FPanelTabs[I] = Active) and (FPanelCtls[I] <> nil) then
    begin
      P := GetPanel(I);
      FPanelDirty[I] := False;
      if Assigned(P.OnDocChanged) then
      try
        P.OnDocChanged(FHost, FPanelCtls[I]);
      except
        on E: Exception do Msg(P.Caption + ': ' + E.Message);
      end;
    end;
  end;
end;

procedure TMainForm.BottomTabsChange(Sender: TObject);
var
  I: Integer;
  P: TFPPanel;
begin
  if FBottomTabs.ActiveTab = nil then Exit;
  if FBottomTabs.ActiveTab = FBrushTab then FBrushPanel.Build; (* start20: built on first show *)
  for I := 0 to High(FPanelTabs) do
    if FPanelTabs[I] = FBottomTabs.ActiveTab then
    begin
      EnsurePanel(I);
      if FPanelDirty[I] and (FPanelCtls[I] <> nil) then
      begin
        P := GetPanel(I);
        FPanelDirty[I] := False;
        if Assigned(P.OnDocChanged) then
        try
          P.OnDocChanged(FHost, FPanelCtls[I]);
        except
          on E: Exception do Msg(P.Caption + ': ' + E.Message);
        end;
      end;
    end;
end;

procedure TMainForm.CmdTogglePanel(Sender: TObject);
var
  I: Integer;
begin
  I := Round(TMenuItem(Sender).TagFloat);
  if (I < 0) or (I > High(FPanelItems)) then Exit;
  FPanelItems[I].IsChecked := not FPanelItems[I].IsChecked;
  LayoutRightPanel;
  if FPanelItems[I].IsChecked then
  begin
    FBottomTabs.ActiveTab := FPanelTabs[I];
    BottomTabsChange(FBottomTabs);
  end;
  SaveSettings;
end;

(* ====================================================================== *)
(* rulers, guides and grid (guides workstream)                             *)
(* ====================================================================== *)

procedure TMainForm.SyncGuideMenu;
begin
  if FRulerItem = nil then Exit;
  FRulerItem.IsChecked := GuidePrefs.ShowRulers;
  FGuideShowItem.IsChecked := GuidePrefs.ShowGuides;
  FGuideLockItem.IsChecked := GuidePrefs.LockGuides;
  FGuideSnapItem.IsChecked := GuidePrefs.SnapToGuides;
  FGridSnapItem.IsChecked := GuidePrefs.SnapToGrid;
end;

(* GuidePrefs changed: menus, every view, settings.ini *)
procedure TMainForm.GuidePrefsApply;
var
  T: TDocTab;
begin
  SyncGuideMenu;
  for T in FDocs do T.View.GuidePrefsChanged;
  SaveGuidePrefs(SettingsFileName);
end;

procedure TMainForm.ViewGuideEdit(Sender: TObject; const Desc: string);
var
  T: TDocTab;
begin
  T := Current;
  if (T <> nil) and (Sender = T.View) then T.Undo.Push(Desc);
end;

procedure TMainForm.ViewGuidesChanged(Sender: TObject);
var
  T: TDocTab;
begin
  T := Current;
  if (T = nil) or (Sender <> T.View) then Exit;
  (* guides are document data, but no pixels changed: no recomposite *)
  T.Doc.Modified := True;
  SyncGuideMenu;
  FNeedStatus := True;
  FNeedCmds := True;
end;

procedure TMainForm.ViewRulerMenu(Sender: TObject; Button: TMouseButton; Shift: TShiftState; const S: TPointF);
begin
  PopupRulerUnits(Self, TControl(Sender).LocalToScreen(S), RulerUnitsChanged);
end;

procedure TMainForm.ViewGuideStatus(Sender: TObject; const Desc: string);
begin
  Msg(Desc);
end;

procedure TMainForm.RulerUnitsChanged(Sender: TObject);
begin
  GuidePrefsApply;
  (* the marquee size fields show the current unit *)
  if FTools.Tool in [ltMaskRect, ltMaskEllipse, ltCrop] then SelectTool(FTools.Tool);
  Msg('Ruler units: ' + RulerUnitNames[GuidePrefs.Units]);
end;

procedure TMainForm.MarqueeOptionsChanged(Sender: TObject);
begin
  SaveGuidePrefs(SettingsFileName);
end;

procedure TMainForm.CmdRulers(Sender: TObject);
begin
  GuidePrefs.ShowRulers := not GuidePrefs.ShowRulers;
  GuidePrefsApply;
end;

procedure TMainForm.CmdShowGuides(Sender: TObject);
begin
  GuidePrefs.ShowGuides := not GuidePrefs.ShowGuides;
  GuidePrefsApply;
end;

procedure TMainForm.CmdLockGuides(Sender: TObject);
begin
  GuidePrefs.LockGuides := not GuidePrefs.LockGuides;
  GuidePrefsApply;
end;

procedure TMainForm.CmdSnapToGuides(Sender: TObject);
begin
  GuidePrefs.SnapToGuides := not GuidePrefs.SnapToGuides;
  GuidePrefsApply;
end;

procedure TMainForm.CmdSnapToGrid(Sender: TObject);
begin
  GuidePrefs.SnapToGrid := not GuidePrefs.SnapToGrid;
  GuidePrefsApply;
end;

procedure TMainForm.CmdNewGuide(Sender: TObject);
var
  P: TNewGuideParams;
  L: TGuideList;
begin
  if not RequireDoc then Exit;
  L := DocGuides(CurDoc);
  P.Orientation := goHorizontal;
  P.Units := GuidePrefs.Units;
  (* default: the middle of the image *)
  P.Position := StrToFloatDef(FormatUnitValue(PixelsToUnits(CurDoc.Height / 2 - L.OriginY,
    P.Units, CurDoc.DPI), 2), 0);
  if not DlgNewGuide(CurDoc, P) then Exit;
  Current.Undo.Push('New Guide');
  ApplyNewGuide(CurDoc, P);
  GuidePrefs.ShowGuides := True;
  GuidePrefsApply;
  CurDoc.Modified := True;
  FNeedStatus := True;
end;

procedure TMainForm.CmdClearGuides(Sender: TObject);
begin
  if not RequireDoc then Exit;
  if DocGuideCount(CurDoc) = 0 then
  begin
    Msg('There are no guides');
    Exit;
  end;
  Current.Undo.Push('Clear Guides');
  DocGuides(CurDoc).Clear;
  CurDoc.Modified := True;
  Current.View.Repaint;
  FNeedStatus := True;
end;

procedure TMainForm.CmdGuideSettings(Sender: TObject);
var
  P: TGuidePrefs;
begin
  P := GuidePrefs;
  if not DlgGuideSettings(CurDoc, P) then Exit;
  GuidePrefs := P;
  RulerUnitsChanged(nil);
end;

(* ====================================================================== *)
(* layers: groups, layer masks, clipping masks (menu, palette, PSD option) *)
(* ====================================================================== *)

type
  (* one Object-menu layer command: the ImgMacro command and its parameter *)
  TLayerMenuCmd = record
    Id, Key, Value, Undo: string;
  end;

const
  LayerMenuCmds: array[0..19] of TLayerMenuCmd = (
    (Id: 'object.group'; Key: ''; Value: ''; Undo: 'Group Objects'),
    (Id: 'object.ungroup'; Key: ''; Value: ''; Undo: 'Ungroup'),
    (Id: 'object.new-group'; Key: ''; Value: ''; Undo: 'New Group'),
    (Id: 'object.delete-group'; Key: 'contents'; Value: 'false'; Undo: 'Delete Group'),
    (Id: 'object.merge-group'; Key: ''; Value: ''; Undo: 'Merge Group'),
    (Id: 'object.move-group'; Key: 'to'; Value: 'in'; Undo: 'Move into Group'),
    (Id: 'object.move-group'; Key: 'to'; Value: 'out'; Undo: 'Move out of Group'),
    (Id: 'object.clipping-mask'; Key: 'mode'; Value: 'toggle'; Undo: 'Clipping Mask'),
    (Id: 'object.mask-add'; Key: 'init'; Value: 'reveal'; Undo: 'Add Layer Mask'),
    (Id: 'object.mask-add'; Key: 'init'; Value: 'hide'; Undo: 'Add Layer Mask'),
    (Id: 'object.mask-add'; Key: 'init'; Value: 'selection'; Undo: 'Add Layer Mask'),
    (Id: 'object.mask-add'; Key: 'init'; Value: 'hide-selection'; Undo: 'Add Layer Mask'),
    (Id: 'object.mask-enable'; Key: 'on'; Value: '*'; Undo: 'Enable Layer Mask'),
    (Id: 'object.mask-link'; Key: 'on'; Value: '*'; Undo: 'Link Layer Mask'),
    (Id: 'object.mask-to-selection'; Key: ''; Value: ''; Undo: 'Layer Mask to Selection'),
    (Id: 'object.mask-apply'; Key: ''; Value: ''; Undo: 'Apply Layer Mask'),
    (Id: 'object.mask-delete'; Key: ''; Value: ''; Undo: 'Delete Layer Mask'),
    (* ---- maskcmd ---- *)
    (Id: 'object.mask-invert'; Key: ''; Value: ''; Undo: 'Invert Layer Mask'),
    (Id: 'object.mask-from-selection'; Key: ''; Value: ''; Undo: 'Layer Mask from Selection'),
    (Id: 'object.mask-reset'; Key: ''; Value: ''; Undo: 'Reset Layer Mask'));
    (* ---- end maskcmd ---- *)

procedure TMainForm.CmdLayerItem(Sender: TObject);
var
  K: Integer;
  C: TLayerMenuCmd;
  P: TMacroParams;
  L: TImgObject;
begin
  if not RequireDoc or not (Sender is TMenuItem) then Exit;
  K := Round(TMenuItem(Sender).TagFloat); (* Tag is the dispatcher's handler index *)
  if (K < Low(LayerMenuCmds)) or (K > High(LayerMenuCmds)) then Exit;
  C := LayerMenuCmds[K];
  L := CurDoc.ActiveLayer;
  if L = nil then Exit;
  (* several selected rows: Group and Move into Group take them all *)
  if (K = 0) and LayerRunOnSelection('object.group', 'Group Objects') then Exit;
  if (K = 5) and LayerRunOnSelection('object.move-group', 'Move into Group') then Exit;
  (* maskcmd: an adjustment layer's mask is its own raster: Load as
     Selection, Mask from Selection, Invert and Reset work on it too *)
  if (K >= 12) and (K <> 18) and (L.LayerMask = nil) and
    not (L.IsAdjustment and (K in [14, 17, 19])) then
  begin
    Msg('The active object has no layer mask');
    Exit;
  end;
  if ((K = 1) or (K = 3) or (K = 4)) and not L.IsGroup then
  begin
    Msg('The active object is not a group');
    Exit;
  end;
  if ((K = 8) or (K = 9) or (K = 10) or (K = 11)) and (L.LayerMask <> nil) then
  begin
    Msg('The active object already has a layer mask');
    Exit;
  end;
  if ((K = 10) or (K = 11) or (K = 18)) and not CurDoc.HasSelection then
  begin
    Msg('Select an area first');
    Exit;
  end;
  P := TMacroParams.Create;
  try
    if C.Key <> '' then
    begin
      if C.Value = '*' then
      begin
        (* a toggle: the current state decides *)
        if K = 12 then P.SetBool(C.Key, not L.LayerMask.Enabled)
        else P.SetBool(C.Key, not L.LayerMask.Linked);
      end
      else if (C.Value = 'true') or (C.Value = 'false') then P.SetBool(C.Key, C.Value = 'true')
      else P.SetStr(C.Key, C.Value);
    end;
    if RunCmd(C.Id, P, C.Undo) then
    begin
      if K in [8, 9, 10, 11] then
      begin
        CurDoc.MaskTarget := True; (* a new mask is ready to be painted *)
        Msg('Layer mask added: painting now changes the mask (black hides, white shows)');
      end;
      if (K = 15) or (K = 16) then CurDoc.MaskTarget := False;
    end;
  finally
    P.Free;
  end;
  Current.View.InvalidateAll;
  FNeedObj := True;
  FNeedCmds := True;
  FNeedHist := True;
end;

procedure TMainForm.CmdMaskEditToggle(Sender: TObject);
var
  D: TImgDocument;
begin
  if not RequireDoc then Exit;
  D := CurDoc;
  if D.ActiveLayer.LayerMask = nil then
  begin
    Msg('The active object has no layer mask');
    Exit;
  end;
  D.MaskTarget := not D.MaskTarget;
  if D.MaskTarget then Msg('Painting changes the layer mask (black hides, white shows)')
  else Msg('Editing the object''s pixels');
  FNeedObj := True;
  FNeedCmds := True;
  UpdateThumbs;
end;

procedure TMainForm.CmdMaskViewToggle(Sender: TObject);
var
  D: TImgDocument;
begin
  if not RequireDoc then Exit;
  D := CurDoc;
  if not D.MaskView and (D.ActiveLayer.LayerMask = nil) and
    not D.ActiveLayer.IsAdjustment then (* shapemask: an adjustment's own mask *)
  begin
    Msg('The active object has no layer mask');
    Exit;
  end;
  D.MaskView := not D.MaskView;
  D.Changed;
  Current.View.InvalidateAll;
  FNeedObj := True;
end;

procedure TMainForm.ObjDiscloseClick(Sender: TObject);
var
  D: TImgDocument;
  I: Integer;
begin
  D := CurDoc;
  if (D = nil) or not (Sender is TControl) then Exit;
  I := TControl(Sender).Tag;
  if (I < 0) or (I >= D.Count) or not D[I].IsGroup then Exit;
  (* view state like a scroll position: not undone *)
  TImgGroup(D[I]).Collapsed := not TImgGroup(D[I]).Collapsed;
  if IsHiddenByCollapse(D, D.ActiveIndex) then D.ActiveIndex := I;
  FNeedObj := True;
end;

procedure TMainForm.ObjMaskThumbDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState;
  X, Y: Single);
var
  D: TImgDocument;
  I: Integer;
  P: TMacroParams;
begin
  D := CurDoc;
  if (D = nil) or not (Sender is TControl) or (Button <> TMouseButton.mbLeft) then Exit;
  I := TControl(Sender).Tag;
  if (I < 0) or (I >= D.Count) or (D[I].LayerMask = nil) then Exit;
  if D.ActiveIndex <> I then
  begin
    D.ActiveIndex := I;
    FOpacitySession := nil;
  end;
  if ssShift in Shift then
  begin
    P := TMacroParams.Create;
    try
      P.SetBool('on', not D[I].LayerMask.Enabled);
      if P.Bool('on') then RunCmd('object.mask-enable', P, 'Enable Layer Mask')
      else RunCmd('object.mask-enable', P, 'Disable Layer Mask');
    finally
      P.Free;
    end;
  end
  else if ssAlt in Shift then
  begin
    D.MaskView := not D.MaskView;
    D.MaskTarget := D.MaskView or D.MaskTarget;
    D.Changed;
  end
  else
  begin
    D.MaskTarget := True;
    Msg('Painting changes the layer mask (black hides, white shows)');
  end;
  Current.View.InvalidateAll;
  FNeedObj := True;
  FNeedCmds := True;
  UpdateThumbs;
end;

procedure TMainForm.FillBlendCombo(ForGroup: Boolean);
var
  I: Integer;
  Old: Boolean;
begin
  Old := FFillingObj;
  FFillingObj := True;
  try
    FObjBlend.Items.BeginUpdate;
    try
      FObjBlend.Items.Clear;
      SetLength(FBlendMap, 0);
      for I := 0 to BlendMenuCount - 1 do
      begin
        if (BlendMenuOrder[I] = bmPassThrough) and not ForGroup then Continue;
        SetLength(FBlendMap, Length(FBlendMap) + 1);
        FBlendMap[High(FBlendMap)] := BlendMenuOrder[I];
        FObjBlend.Items.Add(BlendModeName(BlendMenuOrder[I]));
      end;
    finally
      FObjBlend.Items.EndUpdate;
    end;
    FBlendForGroup := ForGroup;
    FObjBlend.ItemIndex := BlendComboIndex(bmNormal);
  finally
    FFillingObj := Old;
  end;
end;

function TMainForm.BlendComboIndex(M: TBlendMode): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FBlendMap) do
    if FBlendMap[I] = M then Exit(I);
  Result := -1;
end;

(* not a method: TObjIndexArray (ImgLayers) is not known in the interface *)
function LayerSelectionOf(F: TMainForm; D: TImgDocument): TObjIndexArray;
var
  I, N: Integer;
begin
  (* the active object first, then the other selected rows, top first *)
  SetLength(Result, 0);
  if (D = nil) or (D.ActiveLayer = nil) then Exit;
  SetLength(Result, D.Count);
  Result[0] := D.ActiveIndex;
  N := 1;
  if (F.FSelDoc = D) and (F.FSelObjs <> nil) then
    for I := D.Count - 1 downto 0 do
      if (I <> D.ActiveIndex) and F.FSelObjs.Contains(D[I]) then
      begin
        Result[N] := I;
        Inc(N);
      end;
  SetLength(Result, N);
end;

procedure TMainForm.LayerDrop(D: TImgDocument; FromRow, Gap: Integer);
var
  Top, Before, Depth, A: Integer;
  Above: TImgObject;
begin
  (* rows show objects top first and skip collapsed contents; Gap is the
     line above row Gap. The unit lands directly under the row above the
     gap: inside an open group when that row is the group, otherwise next
     to that row's unit at its depth. *)
  Top := FObjRows[FromRow].Item.Tag;
  if Gap <= 0 then
  begin
    Before := D.Count;
    Depth := 0;
  end
  else
  begin
    A := FObjRows[Gap - 1].Item.Tag;
    Above := D[A];
    if Above.IsGroup and not TImgGroup(Above).Collapsed then
    begin
      Before := A;
      Depth := Above.Depth + 1;
    end
    else
    begin
      Before := UnitStart(D, A);
      Depth := Above.Depth;
    end;
  end;
  if (Before >= UnitStart(D, Top)) and (Before <= Top) then
  begin
    Msg('A group cannot go inside itself');
    Exit;
  end;
  (* a dragged row that is one of several selected rows takes them all *)
  if (LayerSelCount(D) > 1) and ((D[Top] = D.ActiveLayer) or
    ((FSelDoc = D) and (FSelObjs <> nil) and FSelObjs.Contains(D[Top]))) then
  begin
    Current.Undo.Push('Move Objects');
    if MoveUnits(D, LayerSelectionOf(Self, D), Before, Depth) then
    begin
      FOpacitySession := nil;
      Current.View.InvalidateAll;
      Msg(Format('Moved %d objects', [Length(SelectedUnits(D, LayerSelectionOf(Self, D)))]));
    end
    else
    begin
      Current.Undo.Undo;
      Msg('The selected objects cannot go there');
    end;
    Exit;
  end;
  Current.Undo.Push('Move Object');
  if MoveUnit(D, Top, Before, Depth) then
  begin
    FOpacitySession := nil;
    Current.View.InvalidateAll;
    Msg('Moved ' + D.ActiveLayer.Name);
  end
  else
  begin
    Current.Undo.Undo;
    Msg('');
  end;
end;

(* ---- several selected rows (Ctrl-click toggles, Shift-click a range) ---- *)

function TMainForm.LayerSelCount(D: TImgDocument): Integer;
begin
  Result := Length(LayerSelectionOf(Self, D));
end;

function TMainForm.LayerSelList(D: TImgDocument): string;
var
  Sel: TObjIndexArray;
  I: Integer;
begin
  (* indices (0 = bottom) in stacking order, topmost first *)
  Sel := SelectedUnits(D, LayerSelectionOf(Self, D));
  Result := '';
  for I := 0 to High(Sel) do
  begin
    if I > 0 then Result := Result + ',';
    Result := Result + IntToStr(Sel[I]);
  end;
end;

procedure TMainForm.LayerSelClear;
begin
  if FSelObjs <> nil then FSelObjs.Clear;
  FSelDoc := nil;
end;

function TMainForm.LayerRunOnSelection(const Id, UndoName: string): Boolean;
var
  D: TImgDocument;
  P: TMacroParams;
begin
  (* a command on all the selected rows, recorded with their list *)
  Result := False;
  D := CurDoc;
  if (D = nil) or (Length(SelectedUnits(D, LayerSelectionOf(Self, D))) < 2) then Exit;
  Result := True;
  P := TMacroParams.Create;
  try
    P.SetStr('objects', LayerSelList(D));
    if Id = 'object.move-group' then P.SetStr('to', 'in');
    RunCmd(Id, P, UndoName);
  finally
    P.Free;
  end;
  LayerSelClear;
  FOpacitySession := nil;
  Current.View.InvalidateAll;
  FNeedObj := True;
  FNeedCmds := True;
  FNeedHist := True;
end;

(* the line above row Row where a click would clip (pointer within 5 px of
   it); -1 = not on such a line *)
function TMainForm.LayerClipGapAt(const AbsPt: TPointF): Integer;
var
  I: Integer;
  R: TRectF;
begin
  Result := -1;
  if not FObjList.AbsoluteRect.Contains(AbsPt) then Exit;
  for I := 1 to High(FObjRows) do
  begin
    R := FObjRows[I].Item.AbsoluteRect;
    if Abs(AbsPt.Y - R.Top) <= 5 then Exit(I);
  end;
end;

(* the object Alt-clicking the line above row GapRow clips or releases: the
   row above the line, when the row below it is the unit directly under it
   in the same group; else -1 *)
function TMainForm.LayerClipTarget(D: TImgDocument; GapRow: Integer): Integer;
var
  T, L: Integer;
begin
  Result := -1;
  if (D = nil) or (GapRow < 1) or (GapRow > High(FObjRows)) then Exit;
  T := FObjRows[GapRow - 1].Item.Tag;
  L := FObjRows[GapRow].Item.Tag;
  if (T <= 0) or (T >= D.Count) or (L < 0) or (L >= D.Count) then Exit;
  if L <> UnitStart(D, T) - 1 then Exit;
  if D[L].Depth <> D[T].Depth then Exit;
  Result := T;
end;

procedure TMainForm.LayerClipHover(const AbsPt: TPointF; Shift: TShiftState);
var
  G, T: Integer;
  L, R: TRectF;
begin
  G := -1;
  T := -1;
  if (ssAlt in Shift) and not FRowDragging then
  begin
    G := LayerClipGapAt(AbsPt);
    T := LayerClipTarget(CurDoc, G);
  end;
  if T < 0 then
  begin
    if FClipLine <> nil then FClipLine.Visible := False;
    if FClipGapRow >= 0 then
    begin
      FClipGapRow := -1;
      FObjList.Cursor := crDefault;
      for G := 0 to High(FObjRows) do FObjRows[G].Item.Cursor := crDefault;
    end;
    Exit;
  end;
  if FClipLine = nil then
  begin
    FClipLine := TRectangle.Create(Self);
    FClipLine.Parent := Self;
    FClipLine.HitTest := False;
    FClipLine.Fill.Color := $FFE07B00;
    FClipLine.Stroke.Kind := TBrushKind.None;
  end;
  L := FObjList.AbsoluteRect;
  R := FObjRows[G].Item.AbsoluteRect;
  FClipLine.SetBounds(L.Left + 2, R.Top - 2, L.Width - 4, 4);
  FClipLine.Visible := True;
  FClipLine.BringToFront;
  if FClipGapRow <> G then
  begin
    FClipGapRow := G;
    FObjRows[G - 1].Item.Cursor := crHandPoint;
    FObjRows[G].Item.Cursor := crHandPoint;
    if CurDoc[T].Clipped then
      Msg('Click: release ' + CurDoc[T].Name + ' from its clipping mask')
    else
      Msg('Click: clip ' + CurDoc[T].Name + ' to ' + CurDoc[FObjRows[G].Item.Tag].Name);
  end;
end;

procedure TMainForm.ObjRowMouseLeave(Sender: TObject);
begin
  if FClipLine <> nil then FClipLine.Visible := False;
  FClipGapRow := -1;
end;

(* Alt-click (Ctrl+Alt-click where the window manager takes Alt-click) on
   the line between two rows creates or releases a clipping mask; Ctrl-click
   toggles a row in the selection, Shift-click selects the range from the
   active row; a plain click selects one row. True: handled here, the
   active object stays. *)
function TMainForm.LayerRowClick(Row: Integer; Shift: TShiftState; const AbsPt: TPointF): Boolean;
var
  D: TImgDocument;
  G, T, I, A, Lo, Hi: Integer;
  Keep: TImgObject;
  P: TMacroParams;
  Obj: TImgObject;
begin
  Result := False;
  FRowClickKeep := False;
  D := CurDoc;
  if D = nil then Exit;
  if FSelObjs = nil then FSelObjs := TList<TImgObject>.Create;
  if FSelDoc <> D then
  begin
    FSelObjs.Clear;
    FSelDoc := D;
  end;
  (* the list box may already have made the clicked row active (it selects
     on its own mouse-down, before this handler): for a modifier click,
     undo that, so the active object stays where it was *)
  if (Shift * [ssCtrl, ssShift, ssAlt] <> []) and (FListPrevActive <> nil) and
    (TThread.GetTickCount - FListPrevTick < 500) and (D.ActiveLayer = FObjRows[Row].Obj) then
  begin
    for I := 0 to D.Count - 1 do
      if D[I] = FListPrevActive then D.ActiveIndex := I;
    FNeedObj := True;
  end;
  FListPrevActive := nil;
  if ssAlt in Shift then
  begin
    G := LayerClipGapAt(AbsPt);
    T := LayerClipTarget(D, G);
    if T < 0 then
    begin
      if G >= 0 then Msg('Nothing to clip to here: the row below is not directly under it in its group');
      Result := G >= 0;
      FRowClickKeep := Result;
      Exit;
    end;
    Result := True;
    FRowClickKeep := True;
    Keep := D.ActiveLayer;
    D.ActiveIndex := T;
    P := TMacroParams.Create;
    try
      if D[T].Clipped then P.SetStr('mode', 'release') else P.SetStr('mode', 'create');
      if P.Str('mode') = 'release' then RunCmd('object.clipping-mask', P, 'Release Clipping Mask')
      else RunCmd('object.clipping-mask', P, 'Create Clipping Mask');
    finally
      P.Free;
    end;
    (* Photoshop keeps the active layer *)
    if Keep <> nil then
      for I := 0 to D.Count - 1 do
        if D[I] = Keep then D.ActiveIndex := I;
    if FClipLine <> nil then FClipLine.Visible := False;
    FClipGapRow := -1;
    if D[T].Clipped then Msg('Clipped ' + D[T].Name + ' to the object below')
    else Msg('Released ' + D[T].Name + ' from its clipping mask');
    Current.View.InvalidateAll;
    FNeedObj := True;
    FNeedCmds := True;
    FNeedHist := True;
    Exit;
  end;
  Obj := FObjRows[Row].Obj;
  if ssCtrl in Shift then
  begin
    Result := True;
    FRowClickKeep := True;
    if Obj = D.ActiveLayer then
      Msg('The active object stays selected (click another row to change it)')
    else if FSelObjs.Contains(Obj) then FSelObjs.Remove(Obj)
    else FSelObjs.Add(Obj);
    Msg(Format('%d objects selected', [LayerSelCount(D)]));
    FNeedObj := True;
    FNeedCmds := True;
    Exit;
  end;
  if ssShift in Shift then
  begin
    Result := True;
    FRowClickKeep := True;
    A := -1;
    for I := 0 to High(FObjRows) do
      if FObjRows[I].Obj = D.ActiveLayer then A := I;
    if A < 0 then A := Row;
    Lo := Min(A, Row);
    Hi := Max(A, Row);
    FSelObjs.Clear;
    for I := Lo to Hi do FSelObjs.Add(FObjRows[I].Obj);
    Msg(Format('%d objects selected', [LayerSelCount(D)]));
    FNeedObj := True;
    FNeedCmds := True;
    Exit;
  end;
  (* a plain click: one row *)
  if FSelObjs.Count > 0 then
  begin
    FSelObjs.Clear;
    FNeedObj := True;
  end;
end;

(* the PSD open option: Photoshop's flattened preview or editable layers *)
function PsdAskAppearance(const FileName, Reasons: string): Boolean;
var
  R: TModalResult;
begin
  R := mrNo;
  TDialogService.MessageDialog('This Photoshop file uses things that editable objects cannot show:' +
    #13#10#13#10 + StringReplace(Trim(Reasons), #10, #13#10, [rfReplaceAll]) + #13#10#13#10 +
    'Yes: use Photoshop''s flattened preview for the appearance (the editable layers come too, ' +
    'in a hidden group).'#13#10 +
    (* ---- fxpsd ---- layer effects are drawn now; what is listed differs *)
    'No: editable layers (what is listed above is left out or drawn differently).',
    (* ---- end fxpsd ---- *)
    TMsgDlgType.mtConfirmation, [TMsgDlgBtn.mbYes, TMsgDlgBtn.mbNo], TMsgDlgBtn.mbYes, 0,
    procedure(const AResult: TModalResult)
    begin
      R := AResult;
    end);
  Result := R = mrYes;
end;

(* ---- end layers ---- *)

initialization
  PsdAppearanceHook := PsdAskAppearance; (* layers: PSD open option *)

end.
