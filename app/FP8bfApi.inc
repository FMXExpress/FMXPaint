(*
  FMXPaint - binary interface for third-party filter plug-ins (.8bf).

  Shared by the host (app/FP8bf.pas) and the test plug-in
  (harness/pshost/TestFilter.dpr). Written from public descriptions of the
  filter plug-in interface; the names are our own, only the binary layout
  (field order, sizes, packing) follows the published interface.

  Layout notes
  - The main filter record is packed to 4 bytes on Windows, on both Win32
    and Win64 (so on Win64 a pointer may sit on a 4-byte boundary).
  - The callback suites, pixel maps and the colour-services record use the
    compiler's natural alignment.
  - Booleans are one byte, error codes are 16-bit, "Fixed" is 16.16 in an
    Int32, four-character codes are Int32 values ('kind' = $6B696E64).
  - Every callback and the plug-in entry point use the C calling convention.
  - Rect16 is (top, left, bottom, right), Point16 is (v, h): vertical first.
*)

const
  (* selectors passed to the entry point *)
  psSelAbout = 0;
  psSelParameters = 1;
  psSelPrepare = 2;
  psSelStart = 3;
  psSelContinue = 4;
  psSelFinish = 5;

  (* result codes *)
  psNoErr = 0;
  psParamErr = -50;
  psMemFullErr = -108;
  psUserCanceled = -128;
  psErrBadParameters = -30100;
  psErrBadMode = -30101;
  psErrHostInsufficient = -30900;
  psErrPropertyUndefined = -30901;
  psErrReportString = -30904;

  (* image modes *)
  psModeBitmap = 0;
  psModeGray = 1;
  psModeIndexed = 2;
  psModeRGB = 3;
  psModeCMYK = 4;
  psModeRGB48 = 11;          (* hiperf: 16-bit RGB, samples 0..32768 *)

  (* filter cases (index into the 'flly' property, 1-based) *)
  psCaseUnsupported = -1;
  psCaseFlatNoSel = 1;
  psCaseFlatSel = 2;
  psCaseFloating = 3;
  psCaseEditTranspNoSel = 4;
  psCaseEditTranspSel = 5;
  psCaseProtTranspNoSel = 6;
  psCaseProtTranspSel = 7;

  (* input/output handling bytes in a 'flly' entry; 0 = cannot filter *)
  psHandleCantFilter = 0;
  psHandleStraight = 1;

  (* padding requests (inputPadding etc.) *)
  psPadReplicateEdge = -1;
  psPadNone = -2;
  psPadErrorOnBounds = -3;

  (* colour services *)
  psCsChooseColor = 0;
  psCsConvertColor = 1;
  psCsSamplePoint = 2;
  psCsGetSpecialColor = 3;
  psSpaceChosen = -1;
  psSpaceRGB = 0;
  psSpaceHSB = 1;
  psSpaceCMYK = 2;
  psSpaceLab = 3;
  psSpaceGray = 4;
  psSpaceHSL = 5;
  psSpaceXYZ = 6;
  psSpecialForeground = 0;
  psSpecialBackground = 1;

  (* four-character codes as Int32 *)
  ps4cVendor = $3842494D;     (* '8BIM' vendor of the standard properties *)
  ps4cKind = $6B696E64;       (* 'kind' *)
  ps4cKindFilter = $3842464D; (* '8BFM' *)
  ps4cName = $6E616D65;       (* 'name' (Pascal string) *)
  ps4cCategory = $63617467;   (* 'catg' (Pascal string) *)
  ps4cEntryX86 = $77783836;   (* 'wx86' (C string) *)
  ps4cEntryX64 = $38363634;   (* '8664' (C string) *)
  ps4cCaseInfo = $666C6C79;   (* 'flly' *)
  ps4cVersion = $76657273;    (* 'vers' *)
  ps4cChannels = $6E756368;   (* 'nuch' property: number of channels *)
  ps4cHostSig = $464D5850;    (* 'FMXP' our host signature *)
  ps4cSuiteNotFound = $21466E64; (* '!Fnd' *)

type
  PsInt16 = SmallInt;
  PsInt32 = Integer;
  PsFixed = Integer;
  PsBool = Byte;
  PsOSErr = SmallInt;
  PsHandle = Pointer;  (* a pointer to a pointer to the data *)
  PPsHandle = ^PsHandle;

  TPsRect16 = record
    Top, Left, Bottom, Right: SmallInt;
  end;
  PPsRect16 = ^TPsRect16;

  TPsPoint16 = record
    V, H: SmallInt;
  end;

  TPsRect32 = record
    Top, Left, Bottom, Right: Integer;
  end;
  PPsRect32 = ^TPsRect32;

  TPsRGB16 = record
    Red, Green, Blue: Word;
  end;

  TPsColor4 = array[0..3] of Byte;

  TPsMonitor = record
    Gamma: PsFixed;
    RedX, RedY, GreenX, GreenY, BlueX, BlueY, WhiteX, WhiteY: PsFixed;
    Ambient: PsFixed;
  end;

  (* callbacks handed to the plug-in *)
  TPsAbortFn = function: PsBool; cdecl;
  TPsProgressFn = procedure(Done, Total: Integer); cdecl;
  TPsHostFn = procedure(Selector: SmallInt; Data: PNativeInt); cdecl;
  TPsEventFn = procedure(Event: Pointer); cdecl;
  TPsAdvanceFn = function: PsOSErr; cdecl;
  TPsGetPropFn = function(Signature, Key: Integer; Index: Integer;
    SimpleValue: PNativeInt; ComplexValue: PPsHandle): PsOSErr; cdecl;
  TPsSetPropFn = function(Signature, Key: Integer; Index: Integer;
    SimpleValue: NativeInt; ComplexValue: PsHandle): PsOSErr; cdecl;

  (* buffer suite *)
  TPsBufAllocFn = function(Size: Integer; BufferID: PPointer): PsOSErr; cdecl;
  TPsBufLockFn = function(BufferID: Pointer; MoveHigh: PsBool): Pointer; cdecl;
  TPsBufUnlockFn = procedure(BufferID: Pointer); cdecl;
  TPsBufFreeFn = procedure(BufferID: Pointer); cdecl;
  TPsBufSpaceFn = function: Integer; cdecl;

  TPsBufferSuite = record
    Version: SmallInt;
    Count: SmallInt;
    Allocate: TPsBufAllocFn;
    Lock: TPsBufLockFn;
    Unlock: TPsBufUnlockFn;
    Free: TPsBufFreeFn;
    Space: TPsBufSpaceFn;
  end;
  PPsBufferSuite = ^TPsBufferSuite;

  (* handle suite *)
  TPsHNewFn = function(Size: Integer): PsHandle; cdecl;
  TPsHDisposeFn = procedure(H: PsHandle); cdecl;
  TPsHGetSizeFn = function(H: PsHandle): Integer; cdecl;
  TPsHSetSizeFn = function(H: PsHandle; NewSize: Integer): PsOSErr; cdecl;
  TPsHLockFn = function(H: PsHandle; MoveHigh: PsBool): Pointer; cdecl;
  TPsHUnlockFn = procedure(H: PsHandle); cdecl;
  TPsHRecoverFn = procedure(Size: Integer); cdecl;

  TPsHandleSuite = record
    Version: SmallInt;
    Count: SmallInt;
    NewH: TPsHNewFn;
    DisposeH: TPsHDisposeFn;
    GetSize: TPsHGetSizeFn;
    SetSize: TPsHSetSizeFn;
    LockH: TPsHLockFn;
    UnlockH: TPsHUnlockFn;
    RecoverSpace: TPsHRecoverFn;
    DisposeRegular: TPsHDisposeFn;
  end;
  PPsHandleSuite = ^TPsHandleSuite;

  (* pseudo-resource suite *)
  TPsResCountFn = function(ResType: Integer): SmallInt; cdecl;
  TPsResGetFn = function(ResType: Integer; Index: SmallInt): PsHandle; cdecl;
  TPsResDeleteFn = procedure(ResType: Integer; Index: SmallInt); cdecl;
  TPsResAddFn = function(ResType: Integer; Data: PsHandle): PsOSErr; cdecl;

  TPsResourceSuite = record
    Version: SmallInt;
    Count: SmallInt;
    CountRes: TPsResCountFn;
    GetRes: TPsResGetFn;
    DeleteRes: TPsResDeleteFn;
    AddRes: TPsResAddFn;
  end;
  PPsResourceSuite = ^TPsResourceSuite;

  TPsPropertySuite = record
    Version: SmallInt;
    Count: SmallInt;
    GetProp: TPsGetPropFn;
    SetProp: TPsSetPropFn;
  end;
  PPsPropertySuite = ^TPsPropertySuite;

  (* minimal plug-in component architecture basic suite *)
  TSpAcquireFn = function(Name: PAnsiChar; Version: Integer; Suite: PPointer): Integer; cdecl;
  TSpReleaseFn = function(Name: PAnsiChar; Version: Integer): Integer; cdecl;
  TSpIsEqualFn = function(A, B: PAnsiChar): PsBool; cdecl;
  TSpAllocFn = function(Size: NativeUInt; Block: PPointer): Integer; cdecl;
  TSpFreeFn = function(Block: Pointer): Integer; cdecl;
  TSpReallocFn = function(Block: Pointer; NewSize: NativeUInt; NewBlock: PPointer): Integer; cdecl;
  TSpUndefinedFn = function: Integer; cdecl;

  TSpBasicSuite = record
    Acquire: TSpAcquireFn;
    Release: TSpReleaseFn;
    IsEqual: TSpIsEqualFn;
    AllocBlock: TSpAllocFn;
    FreeBlock: TSpFreeFn;
    ReallocBlock: TSpReallocFn;
    Undefined: TSpUndefinedFn;
  end;
  PSpBasicSuite = ^TSpBasicSuite;

  TPsPlatform = record
    Wnd: NativeInt;   (* HWND of the host window *)
  end;
  PPsPlatform = ^TPsPlatform;

  (* pixel map for the display-pixels callback *)
  TPsPixelMap = record
    Version: Integer;
    Bounds: TPsRect32;
    ImageMode: Integer;
    RowBytes: Integer;
    ColBytes: Integer;
    PlaneBytes: Integer;
    BaseAddr: Pointer;
    (* version 1+ *)
    MatteMask: Pointer;
    Masks: Pointer;
    MaskPhaseRow: Integer;
    MaskPhaseCol: Integer;
  end;
  PPsPixelMap = ^TPsPixelMap;
  TPsDisplayFn = function(Source: PPsPixelMap; SrcRect: PPsRect32;
    DstRow, DstCol: Integer; PlatformContext: Pointer): PsOSErr; cdecl;

  TPsColorInfo = record
    InfoSize: Integer;
    Selector: SmallInt;
    SourceSpace: SmallInt;
    ResultSpace: SmallInt;
    GamutValid: PsBool;
    InGamut: PsBool;
    ReservedSrc: Pointer;
    ReservedDst: Pointer;
    Components: array[0..3] of SmallInt;
    Reserved: Pointer;
    SelectorParam: Pointer;  (* prompt Str255*, sample Point*, or special id *)
  end;
  PPsColorInfo = ^TPsColorInfo;
  TPsColorFn = function(Info: PPsColorInfo): PsOSErr; cdecl;

  (* the about selector receives this instead of the filter record *)
  TPsAboutRec = record
    PlatformData: Pointer;
    BasicSuite: PSpBasicSuite;
    PlugInRef: Pointer;
    Reserved: array[0..243] of Byte;
  end;
  PPsAboutRec = ^TPsAboutRec;

{$ALIGN 4}
  TPsFilterRec = record
    SerialNo: Integer;
    TestAbort: TPsAbortFn;
    UpdateProgress: TPsProgressFn;
    Parameters: PsHandle;
    ImageSize: TPsPoint16;
    Planes: SmallInt;
    FilterRect: TPsRect16;
    Background: TPsRGB16;
    Foreground: TPsRGB16;
    MaxSpace: Integer;
    BufferSpace: Integer;
    InRect: TPsRect16;
    InLoPlane: SmallInt;
    InHiPlane: SmallInt;
    OutRect: TPsRect16;
    OutLoPlane: SmallInt;
    OutHiPlane: SmallInt;
    InData: Pointer;
    InRowBytes: Integer;
    OutData: Pointer;
    OutRowBytes: Integer;
    IsFloating: PsBool;
    HaveMask: PsBool;
    AutoMask: PsBool;
    MaskRect: TPsRect16;
    MaskData: Pointer;
    MaskRowBytes: Integer;
    BackColor: TPsColor4;
    ForeColor: TPsColor4;
    HostSig: Integer;
    HostProc: TPsHostFn;
    ImageMode: SmallInt;
    ImageHRes: PsFixed;
    ImageVRes: PsFixed;
    FloatCoord: TPsPoint16;
    WholeSize: TPsPoint16;
    Monitor: TPsMonitor;
    PlatformData: PPsPlatform;
    BufferProcs: PPsBufferSuite;
    ResourceProcs: PPsResourceSuite;
    ProcessEvent: TPsEventFn;
    DisplayPixels: TPsDisplayFn;
    HandleProcs: PPsHandleSuite;
    (* interface version 3 *)
    SupportsDummyPlanes: PsBool;
    SupportsAltLayouts: PsBool;
    WantLayout: SmallInt;
    FilterCase: SmallInt;
    DummyPlaneValue: SmallInt;
    PremiereHook: Pointer;
    AdvanceState: TPsAdvanceFn;
    SupportsAbsolute: PsBool;
    WantsAbsolute: PsBool;
    GetPropertyOld: TPsGetPropFn;
    CannotUndo: PsBool;
    SupportsPadding: PsBool;
    InputPadding: SmallInt;
    OutputPadding: SmallInt;
    MaskPadding: SmallInt;
    SamplingSupport: Byte;
    ReservedByte: Byte;
    InputRate: PsFixed;
    MaskRate: PsFixed;
    ColorServices: TPsColorFn;
    (* layer information *)
    InLayerPlanes, InTransparencyMask, InLayerMasks, InInvLayerMasks, InNonLayerPlanes: SmallInt;
    OutLayerPlanes, OutTransparencyMask, OutLayerMasks, OutInvLayerMasks, OutNonLayerPlanes: SmallInt;
    AbsLayerPlanes, AbsTransparencyMask, AbsLayerMasks, AbsInvLayerMasks, AbsNonLayerPlanes: SmallInt;
    InPreDummy, InPostDummy, OutPreDummy, OutPostDummy: SmallInt;
    InColumnBytes, InPlaneBytes, OutColumnBytes, OutPlaneBytes: Integer;
    (* interface version 4 *)
    ImageServices: Pointer;
    PropertyProcs: PPsPropertySuite;
    InTileHeight, InTileWidth: SmallInt;
    InTileOrigin: TPsPoint16;
    AbsTileHeight, AbsTileWidth: SmallInt;
    AbsTileOrigin: TPsPoint16;
    OutTileHeight, OutTileWidth: SmallInt;
    OutTileOrigin: TPsPoint16;
    MaskTileHeight, MaskTileWidth: SmallInt;
    MaskTileOrigin: TPsPoint16;
    (* later additions; we leave them empty *)
    DescriptorParams: Pointer;
    ErrorString: PByte;         (* points to a 256-byte Pascal string buffer *)
    ChannelPorts: Pointer;
    DocumentInfo: Pointer;
    BasicSuite: PSpBasicSuite;
    PlugInRef: Pointer;
    Depth: Integer;
    IccData: PsHandle;
    IccSize: Integer;
    CanUseIcc: Integer;
    (* generous zero tail: newer plug-ins may read fields beyond this point *)
    Tail: array[0..1023] of Byte;
  end;
{$ALIGN 8}
  PPsFilterRec = ^TPsFilterRec;

  (* entry point exported by every filter plug-in *)
  TPsEntryFn = procedure(Selector: SmallInt; FilterRec: Pointer; Data: PNativeInt;
    var Result: SmallInt); cdecl;
