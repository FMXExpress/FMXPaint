unit FakeTwain;

(*
  FMXPaint tests - a fake TWAIN data source manager with fake sources.

  FakeDSMEntry has the DSM_Entry signature. It answers the triplets the
  application side (ImgTwain) sends, keeps the TWAIN state of the DSM and
  of the one open source, and counts every call made in the wrong state
  (FakeSeqErrors) so a test can prove the state machine is followed.

  The scenario record decides what the "scanner" does: how many sources,
  whether the user cancels the chooser, whether opening fails (busy), the
  transfer mechanisms and pixel layout, the number of pages (feeder),
  cancel or paper jam at a given page, the user closing the source window,
  a source that never becomes ready, a TWAIN 2 callback, and so on.

  Pages are drawn from FakeExpectedPixel so a test can compare what the
  application received with what was "scanned". Containers and native DIBs
  come from a counting heap (FakeMemAlloc ...); FakeHeapLive must be 0 at
  the end of a session, or the application leaked or double-freed.

  Pure Object Pascal; also wrapped as a DLL (FakeTwainDsm.dpr) to drive
  the real application under Wine.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$POINTERMATH ON}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgTwain;

type
  TFakeScenario = record
    SourceCount: Integer;
    DefaultIndex: Integer;        (* -1 = no default *)
    UserSelectCancels: Boolean;
    OpenFailCC: Integer;          (* 0 = opens; else FAILURE with this code *)
    OpenBusyRC: Boolean;          (* answer OPENDS with TWRC_BUSY *)
    EnableFailCC: Integer;
    DSM2: Boolean;                (* DSM reports DF_DSM2 and gives DAT_ENTRYPOINT *)
    DS2Callback: Boolean;         (* source reports DF_DS2 and uses the callback *)
    SupportsNative, SupportsMemory: Boolean;
    RefuseXferMechSet: Boolean;   (* MSG_SET of ICAP_XFERMECH fails *)
    UIControllable: Boolean;
    Online: Boolean;
    HasFeeder: Boolean;
    FeederLoaded: Boolean;
    Pages: Integer;
    UnknownCount: Boolean;        (* PENDINGXFERS answers -1 while pages remain *)
    Width, Height: Integer;
    DPI: Integer;
    (* native transfer: DIB format *)
    DibBpp: Integer;              (* 1, 4, 8, 16, 24, 32 *)
    DibTopDown: Boolean;
    (* memory transfer: raw layout *)
    PixelType: Integer;           (* TWPT_* *)
    BitsPerSample: Integer;
    Vanilla: Boolean;
    StripRows: Integer;           (* rows per buffer (also limited by the buffer) *)
    RowPad: Integer;              (* extra bytes per row in buffers *)
    UnknownLength: Boolean;       (* IMAGEINFO.ImageLength = -1 *)
    TileColumns: Integer;         (* > 0: split every strip into tiles this wide *)
    MinBuf, MaxBuf, PrefBuf: Cardinal;
    CancelAtPage: Integer;        (* 1-based, 0 = never *)
    FailAtPage: Integer;
    FailAfterStrips: Integer;     (* memory: failure after this many buffers of FailAtPage *)
    CloseInsteadOfScan: Boolean;  (* the user closes the source window *)
    NeverReady: Boolean;
    EventDelay: Integer;          (* PROCESSEVENT calls before the event fires *)
  end;

var
  FakeScenario: TFakeScenario;
  FakeLog: TStringList;
  FakeSeqErrors: Integer;
  FakeErrors: TStringList;        (* descriptions of sequence/contract errors *)
  FakeHeapLive: Integer;
  FakeHeapAllocs: Integer;
  FakeLockDepth: Integer;
  FakeDSMOpen: Boolean;
  FakeDSState: Integer;           (* 3 = no source open, 4..7 *)
  FakeLastShowUI: Integer;
  FakeLastParent: Pointer;
  FakeProcessEvents: Integer;
  FakeCaps: TStringList;          (* 'CAP=value' set by the application *)
  FakeFrame: TW_FRAME;
  FakeFrameSet: Boolean;
  FakeBuffersSent: Integer;
  FakeCallbacksMade: Integer;     (* events delivered through the TWAIN 2 callback *)
  (* optional: called when the source becomes ready (the DLL posts a
     window message so GetMessage wakes up) *)
  FakeWake: procedure(Parent: Pointer);

procedure FakeReset;
function FakeDSMEntry(pOrigin, pDest: pTW_IDENTITY; DG: TW_UINT32; DAT: TW_UINT16;
  MSG: TW_UINT16; pData: TW_MEMREF): TW_UINT16; stdcall;
function FakeMemFuncs: TTwainMemFuncs;
(* the colour the fake scanner puts at (X, Y) of page Page (1-based) for
   the current scenario, as the application should receive it *)
function FakeExpectedPixel(Page, X, Y: Integer): TPixel;
function FakeSourceName(I: Integer): string;

implementation

type
  PFakeBlock = ^TFakeBlock;
  TFakeBlock = record
    Magic: Cardinal;
    Size: Cardinal;
    Locks: Integer;
  end;

const
  BlockMagic = $FA4E0B10;
  FreedMagic = $DEADBEEF;

var
  GPagesLeft: Integer;
  GPageNo: Integer;          (* page being transferred, 1-based *)
  GRowsSent: Integer;        (* memory transfer progress of this page *)
  GStripsSent: Integer;
  GXferMech: Integer;
  GPixelFlavorSet: Integer;
  GCallback: TDSMEntryProc;
  GPending: Integer;
  GDelay: Integer;
  GLastCC: Integer;
  GOpenIndex: Integer;
  GXferCount: Integer;

{ ---------- heap ---------- }

function BlockOf(H: TW_HANDLE): PFakeBlock;
begin
  Result := PFakeBlock(PByte(H) - SizeOf(TFakeBlock));
end;

function FakeMemAlloc(Size: TW_UINT32): TW_HANDLE; stdcall;
var
  B: PFakeBlock;
begin
  GetMem(B, SizeOf(TFakeBlock) + Size);
  B^.Magic := BlockMagic;
  B^.Size := Size;
  B^.Locks := 0;
  Result := PByte(B) + SizeOf(TFakeBlock);
  FillChar(Result^, Size, 0);
  Inc(FakeHeapLive);
  Inc(FakeHeapAllocs);
end;

procedure FakeMemFree(H: TW_HANDLE); stdcall;
var
  B: PFakeBlock;
begin
  if H = nil then Exit;
  B := BlockOf(H);
  if B^.Magic <> BlockMagic then
  begin
    FakeErrors.Add('free of a bad or already freed handle');
    Exit;
  end;
  if B^.Locks <> 0 then FakeErrors.Add('free of a locked handle');
  B^.Magic := FreedMagic;
  FreeMem(B);
  Dec(FakeHeapLive);
end;

function FakeMemLock(H: TW_HANDLE): TW_MEMREF; stdcall;
var
  B: PFakeBlock;
begin
  Result := nil;
  if H = nil then Exit;
  B := BlockOf(H);
  if B^.Magic <> BlockMagic then
  begin
    FakeErrors.Add('lock of a bad handle');
    Exit;
  end;
  Inc(B^.Locks);
  Inc(FakeLockDepth);
  Result := H;
end;

procedure FakeMemUnlock(H: TW_HANDLE); stdcall;
var
  B: PFakeBlock;
begin
  if H = nil then Exit;
  B := BlockOf(H);
  if B^.Magic <> BlockMagic then
  begin
    FakeErrors.Add('unlock of a bad handle');
    Exit;
  end;
  if B^.Locks <= 0 then FakeErrors.Add('unlock without lock');
  Dec(B^.Locks);
  Dec(FakeLockDepth);
end;

function FakeMemFuncs: TTwainMemFuncs;
begin
  Result.Alloc := FakeMemAlloc;
  Result.Free := FakeMemFree;
  Result.Lock := FakeMemLock;
  Result.Unlock := FakeMemUnlock;
end;

{ ---------- scenario ---------- }

procedure FakeReset;
begin
  FillChar(FakeScenario, SizeOf(FakeScenario), 0);
  FakeScenario.SourceCount := 2;
  FakeScenario.DefaultIndex := 0;
  FakeScenario.SupportsNative := True;
  FakeScenario.SupportsMemory := True;
  FakeScenario.UIControllable := True;
  FakeScenario.Online := True;
  FakeScenario.FeederLoaded := True;
  FakeScenario.Pages := 1;
  FakeScenario.Width := 37;
  FakeScenario.Height := 23;
  FakeScenario.DPI := 150;
  FakeScenario.DibBpp := 24;
  FakeScenario.PixelType := TWPT_RGB;
  FakeScenario.BitsPerSample := 8;
  FakeScenario.StripRows := 5;
  FakeScenario.MinBuf := 256;
  FakeScenario.MaxBuf := TWON_DONTCARE32;
  FakeScenario.PrefBuf := 4096;
  if FakeLog = nil then FakeLog := TStringList.Create;
  if FakeErrors = nil then FakeErrors := TStringList.Create;
  if FakeCaps = nil then FakeCaps := TStringList.Create;
  FakeLog.Clear;
  FakeErrors.Clear;
  FakeCaps.Clear;
  FakeSeqErrors := 0;
  FakeHeapLive := 0;
  FakeHeapAllocs := 0;
  FakeLockDepth := 0;
  FakeDSMOpen := False;
  FakeDSState := 3;
  FakeLastShowUI := -1;
  FakeLastParent := nil;
  FakeProcessEvents := 0;
  FakeFrameSet := False;
  FillChar(FakeFrame, SizeOf(FakeFrame), 0);
  FakeBuffersSent := 0;
  FakeCallbacksMade := 0;
  GPagesLeft := 0;
  GPageNo := 0;
  GRowsSent := 0;
  GStripsSent := 0;
  GXferMech := TWSX_NATIVE;
  GPixelFlavorSet := -1;
  GCallback := nil;
  GPending := 0;
  GDelay := 0;
  GLastCC := 0;
  GOpenIndex := -1;
  GXferCount := -1;
end;

function FakeSourceName(I: Integer): string;
begin
  case I of
    0: Result := 'Fake Flatbed';
    1: Result := 'Fake Feeder';
  else
    Result := 'Fake Scanner ' + IntToStr(I + 1);
  end;
end;

{ ---------- picture ---------- }

function PatternRGB(Page, X, Y: Integer): TPixel;
begin
  Result := MakePixel(Byte(X * 7 + Page * 40), Byte(Y * 5 + 3), Byte((X + Y) * 3 + Page));
end;

function PatternGray(Page, X, Y: Integer): Byte;
begin
  Result := Byte(X * 3 + Y * 5 + Page * 16);
end;

function PatternBit(Page, X, Y: Integer): Boolean;   (* True = white *)
begin
  Result := ((X div 3) + (Y div 2) + Page) mod 2 = 0;
end;

function PaletteColor(I: Integer): TPixel;
begin
  Result := MakePixel(Byte(I * 37), Byte(255 - I * 11), Byte(I * 3 + 50));
end;

function PatternIndex(Page, X, Y, NumColors: Integer): Integer;
begin
  Result := (X + Y * 3 + Page) mod NumColors;
end;

function Expand4(V: Integer): Byte;  (* 4-bit sample to 8 bits *)
begin
  Result := (V * 255) div 15;
end;

function FakeExpectedPixel(Page, X, Y: Integer): TPixel;
var
  G: Byte;
  V: Integer;
begin
  if GXferMech = TWSX_MEMORY then
  begin
    case FakeScenario.PixelType of
      TWPT_BW:
        if PatternBit(Page, X, Y) then Result := MakePixel(255, 255, 255)
        else Result := MakePixel(0, 0, 0);
      TWPT_GRAY:
        begin
          G := PatternGray(Page, X, Y);
          if FakeScenario.BitsPerSample = 4 then G := Expand4(G shr 4);
          Result := MakePixel(G, G, G);
        end;
      TWPT_PALETTE:
        Result := PaletteColor(PatternIndex(Page, X, Y, 1 shl FakeScenario.BitsPerSample));
    else
      Result := PatternRGB(Page, X, Y);
    end;
  end
  else
    case FakeScenario.DibBpp of
      1: if PatternBit(Page, X, Y) then Result := MakePixel(255, 255, 255)
         else Result := MakePixel(0, 0, 0);
      4: Result := PaletteColor(PatternIndex(Page, X, Y, 16));
      8: Result := PaletteColor(PatternIndex(Page, X, Y, 256));
      16:
        begin
          Result := PatternRGB(Page, X, Y);
          (* 5 bits per channel, expanded the rounding way *)
          V := Result.R shr 3; Result.R := (V * 255 + 15) div 31;
          V := Result.G shr 3; Result.G := (V * 255 + 15) div 31;
          V := Result.B shr 3; Result.B := (V * 255 + 15) div 31;
        end;
    else
      Result := PatternRGB(Page, X, Y);
    end;
end;

{ ---------- DIB writer (independent of ImgDib) ---------- }

procedure PutU16(P: PByte; Ofs: Integer; V: Cardinal);
begin
  Inc(P, Ofs);
  P^ := Byte(V);
  Inc(P);
  P^ := Byte(V shr 8);
end;

procedure PutU32(P: PByte; Ofs: Integer; V: Cardinal);
begin
  PutU16(P, Ofs, V and $FFFF);
  PutU16(P, Ofs + 2, V shr 16);
end;

function MakeDib(Page: Integer): TW_HANDLE;
var
  S: TFakeScenario;
  W, H, Bpp, Stride, NPal, HdrOfs, X, Y, Row, I, Idx: Integer;
  P, R: PByte;
  Px: TPixel;
  V: Cardinal;
begin
  S := FakeScenario;
  W := S.Width;
  H := S.Height;
  Bpp := S.DibBpp;
  if Bpp <= 8 then NPal := 1 shl Bpp else NPal := 0;
  Stride := ((W * Bpp + 31) div 32) * 4;
  HdrOfs := 40 + NPal * 4;
  Result := FakeMemAlloc(HdrOfs + Stride * H);
  P := PByte(Result);
  PutU32(P, 0, 40);
  PutU32(P, 4, Cardinal(W));
  if S.DibTopDown then PutU32(P, 8, Cardinal(-H)) else PutU32(P, 8, Cardinal(H));
  PutU16(P, 12, 1);
  PutU16(P, 14, Bpp);
  PutU32(P, 16, 0);
  PutU32(P, 20, Cardinal(Stride * H));
  PutU32(P, 24, Cardinal(Round(S.DPI / 0.0254)));
  PutU32(P, 28, Cardinal(Round(S.DPI / 0.0254)));
  PutU32(P, 32, 0);
  PutU32(P, 36, 0);
  (* palette: for 1 bit, entry 0 is WHITE so the decoder must use the table *)
  for I := 0 to NPal - 1 do
  begin
    if Bpp = 1 then
    begin
      if I = 0 then Px := MakePixel(255, 255, 255) else Px := MakePixel(0, 0, 0);
    end
    else
      Px := PaletteColor(I);
    R := P;
    Inc(R, 40 + I * 4);
    R^ := Px.B; Inc(R);
    R^ := Px.G; Inc(R);
    R^ := Px.R; Inc(R);
    R^ := 0;
  end;
  for Y := 0 to H - 1 do
  begin
    if S.DibTopDown then Row := Y else Row := H - 1 - Y;
    R := P;
    Inc(R, HdrOfs + Row * Stride);
    for X := 0 to W - 1 do
      case Bpp of
        1:
          if not PatternBit(Page, X, Y) then
            PByte(R + X div 8)^ := PByte(R + X div 8)^ or ($80 shr (X mod 8));
        4:
          begin
            Idx := PatternIndex(Page, X, Y, 16);
            if X mod 2 = 0 then PByte(R + X div 2)^ := PByte(R + X div 2)^ or (Idx shl 4)
            else PByte(R + X div 2)^ := PByte(R + X div 2)^ or Idx;
          end;
        8: PByte(R + X)^ := PatternIndex(Page, X, Y, 256);
        16:
          begin
            Px := PatternRGB(Page, X, Y);
            V := (Cardinal(Px.R shr 3) shl 10) or (Cardinal(Px.G shr 3) shl 5) or Cardinal(Px.B shr 3);
            PutU16(R, X * 2, V);
          end;
        24:
          begin
            Px := PatternRGB(Page, X, Y);
            PByte(R + X * 3)^ := Px.B;
            PByte(R + X * 3 + 1)^ := Px.G;
            PByte(R + X * 3 + 2)^ := Px.R;
          end;
        32:
          begin
            Px := PatternRGB(Page, X, Y);
            PByte(R + X * 4)^ := Px.B;
            PByte(R + X * 4 + 1)^ := Px.G;
            PByte(R + X * 4 + 2)^ := Px.R;
            PByte(R + X * 4 + 3)^ := 0;  (* reserved byte: must not become alpha *)
          end;
      end;
  end;
end;

{ ---------- raw rows for memory transfers ---------- }

function RawBytesPerRow(Columns: Integer): Integer;
var
  Spp: Integer;
begin
  if FakeScenario.PixelType in [TWPT_RGB] then Spp := 3 else Spp := 1;
  if FakeScenario.PixelType = TWPT_BW then
    Result := (Columns + 7) div 8
  else
    Result := (Columns * Spp * FakeScenario.BitsPerSample + 7) div 8;
end;

procedure WriteRawRow(Dst: PByte; Page, Y, X0, Count: Integer);
var
  I, X, Bits, V: Integer;
  Px: TPixel;
  Black: Boolean;
  G: Byte;
  Q: PByte;
begin
  Bits := FakeScenario.BitsPerSample;
  FillChar(Dst^, RawBytesPerRow(Count), 0);
  for I := 0 to Count - 1 do
  begin
    X := X0 + I;
    case FakeScenario.PixelType of
      TWPT_BW:
        begin
          Black := not PatternBit(Page, X, Y);
          (* chocolate: 0 = black, so white pixels get the 1 bit *)
          if Black = FakeScenario.Vanilla then
          begin
            Q := Dst;
            Inc(Q, I div 8);
            Q^ := Q^ or ($80 shr (I mod 8));
          end;
        end;
      TWPT_GRAY:
        begin
          G := PatternGray(Page, X, Y);
          if FakeScenario.Vanilla then G := 255 - G;
          case Bits of
            4:
              begin
                Q := Dst;
                Inc(Q, I div 2);
                if I mod 2 = 0 then Q^ := Q^ or (G and $F0) else Q^ := Q^ or (G shr 4);
              end;
            16:
              begin
                Q := Dst;
                Inc(Q, I * 2);
                Q^ := Byte(I * 13);  (* low byte: noise that must be ignored *)
                Inc(Q);
                Q^ := G;
              end;
          else
            Q := Dst;
            Inc(Q, I);
            Q^ := G;
          end;
        end;
      TWPT_PALETTE:
        begin
          V := PatternIndex(Page, X, Y, 1 shl Bits);
          Q := Dst;
          if Bits = 8 then
          begin
            Inc(Q, I);
            Q^ := V;
          end
          else
          begin
            Inc(Q, I div 2);
            if I mod 2 = 0 then Q^ := Q^ or (V shl 4) else Q^ := Q^ or V;
          end;
        end;
    else
      Px := PatternRGB(Page, X, Y);
      if Bits = 16 then
      begin
        Q := Dst;
        Inc(Q, I * 6);
        Q^ := 1; Inc(Q); Q^ := Px.R; Inc(Q);
        Q^ := 2; Inc(Q); Q^ := Px.G; Inc(Q);
        Q^ := 3; Inc(Q); Q^ := Px.B;
      end
      else
      begin
        Q := Dst;
        Inc(Q, I * 3);
        Q^ := Px.R; Inc(Q);
        Q^ := Px.G; Inc(Q);
        Q^ := Px.B;
      end;
    end;
  end;
end;

{ ---------- the entry point ---------- }

function Seq(const What: string): TW_UINT16;
begin
  Inc(FakeSeqErrors);
  FakeErrors.Add(Format('sequence: %s in DS state %d', [What, FakeDSState]));
  GLastCC := TWCC_SEQERROR;
  Result := TWRC_FAILURE;
end;

function FFail(CC: Integer): TW_UINT16;
begin
  GLastCC := CC;
  Result := TWRC_FAILURE;
end;

function CapName(Cap: Integer): string;
begin
  Result := IntToHex(Cap, 4);
end;

function ReadOneValue(const C: TW_CAPABILITY; out ItemType: Integer; out Item: Cardinal): Boolean;
var
  P: pTW_ONEVALUE;
begin
  Result := False;
  if (C.ConType <> TWON_ONEVALUE) or (C.hContainer = nil) then
  begin
    FakeErrors.Add('MSG_SET without a ONEVALUE container');
    Exit;
  end;
  P := pTW_ONEVALUE(FakeMemLock(C.hContainer));
  if P = nil then Exit;
  ItemType := P^.ItemType;
  Item := P^.Item;
  FakeMemUnlock(C.hContainer);
  Result := True;
end;

function ExpectType(Cap, ItemType: Integer): Boolean;
var
  Want: Integer;
begin
  case Cap of
    CAP_XFERCOUNT: Want := TWTY_INT16;
    ICAP_XFERMECH, ICAP_PIXELTYPE, ICAP_UNITS, ICAP_COMPRESSION, ICAP_PLANARCHUNKY,
    ICAP_BITDEPTH, ICAP_PIXELFLAVOR, ICAP_BITORDER: Want := TWTY_UINT16;
    ICAP_XRESOLUTION, ICAP_YRESOLUTION: Want := TWTY_FIX32;
    CAP_FEEDERENABLED, CAP_AUTOFEED, CAP_INDICATORS: Want := TWTY_BOOL;
  else
    Want := -1;
  end;
  Result := (Want < 0) or (Want = ItemType);
  if not Result then
    FakeErrors.Add(Format('cap %s set with item type %d, expected %d', [CapName(Cap), ItemType, Want]));
end;

function CapSet(var C: TW_CAPABILITY): TW_UINT16;
var
  T: Integer;
  V: Cardinal;
begin
  if FakeDSState <> 4 then Exit(Seq('CAPABILITY/SET'));
  if not ReadOneValue(C, T, V) then Exit(FFail(TWCC_BADVALUE));
  if not ExpectType(C.Cap, T) then Exit(FFail(TWCC_BADVALUE));
  case C.Cap of
    ICAP_XFERMECH:
      begin
        if FakeScenario.RefuseXferMechSet then Exit(FFail(TWCC_CAPBADOPERATION));
        if (V = TWSX_NATIVE) and FakeScenario.SupportsNative then GXferMech := TWSX_NATIVE
        else if (V = TWSX_MEMORY) and FakeScenario.SupportsMemory then GXferMech := TWSX_MEMORY
        else Exit(FFail(TWCC_BADVALUE));
      end;
    CAP_XFERCOUNT: GXferCount := SmallInt(Word(V));
    CAP_FEEDERENABLED, CAP_AUTOFEED:
      if (V <> 0) and not FakeScenario.HasFeeder then Exit(FFail(TWCC_CAPUNSUPPORTED));
    ICAP_PIXELTYPE, ICAP_UNITS, ICAP_COMPRESSION, ICAP_PLANARCHUNKY, ICAP_BITDEPTH,
    ICAP_XRESOLUTION, ICAP_YRESOLUTION, CAP_INDICATORS: ;
  else
    Exit(FFail(TWCC_CAPUNSUPPORTED));
  end;
  FakeCaps.Values[CapName(C.Cap)] := IntToStr(V);
  Result := TWRC_SUCCESS;
end;

function CapGetCurrent(var C: TW_CAPABILITY): TW_UINT16;
var
  P: pTW_ONEVALUE;
  E: pTW_ENUMERATION;
  V: Cardinal;
  Q: PWord;
begin
  if FakeDSState < 4 then Exit(Seq('CAPABILITY/GETCURRENT'));
  case C.Cap of
    CAP_UICONTROLLABLE: V := Ord(FakeScenario.UIControllable);
    CAP_DEVICEONLINE: V := Ord(FakeScenario.Online);
    CAP_FEEDERLOADED: V := Ord(FakeScenario.FeederLoaded);
    ICAP_BITORDER: V := TWBO_MSBFIRST;
    ICAP_XFERMECH: V := GXferMech;
    ICAP_PIXELFLAVOR:
      begin
        (* answered as an enumeration to exercise that path *)
        C.ConType := TWON_ENUMERATION;
        C.hContainer := FakeMemAlloc(SizeOf(TW_ENUMERATION) + 4);
        E := pTW_ENUMERATION(FakeMemLock(C.hContainer));
        E^.ItemType := TWTY_UINT16;
        E^.NumItems := 2;
        E^.DefaultIndex := 0;
        E^.CurrentIndex := Ord(FakeScenario.Vanilla);
        Q := PWord(@E^.ItemList[0]);
        Q^ := TWPF_CHOCOLATE;
        Inc(Q);
        Q^ := TWPF_VANILLA;
        FakeMemUnlock(C.hContainer);
        Exit(TWRC_SUCCESS);
      end;
  else
    Exit(FFail(TWCC_CAPUNSUPPORTED));
  end;
  C.ConType := TWON_ONEVALUE;
  C.hContainer := FakeMemAlloc(SizeOf(TW_ONEVALUE));
  P := pTW_ONEVALUE(FakeMemLock(C.hContainer));
  if C.Cap = ICAP_XFERMECH then P^.ItemType := TWTY_UINT16 else
  if C.Cap = ICAP_BITORDER then P^.ItemType := TWTY_UINT16 else P^.ItemType := TWTY_BOOL;
  P^.Item := V;
  FakeMemUnlock(C.hContainer);
  Result := TWRC_SUCCESS;
end;

procedure Fire(Msg: Integer);
begin
  GPending := Msg;
  GDelay := FakeScenario.EventDelay;
end;

function ProcessEvent(E: pTW_EVENT): TW_UINT16;
var
  M: Integer;
begin
  Inc(FakeProcessEvents);
  E^.TWMessage := MSG_NULL;
  Result := TWRC_NOTDSEVENT;
  if FakeDSState < 5 then Exit(Seq('EVENT/PROCESSEVENT'));
  if GPending = 0 then Exit;
  if GDelay > 0 then
  begin
    Dec(GDelay);
    Exit;
  end;
  M := GPending;
  GPending := 0;
  if M = MSG_XFERREADY then FakeDSState := 6;
  if Assigned(GCallback) then
  begin
    (* TWAIN 2 source: tells the application through its callback *)
    Inc(FakeCallbacksMade);
    GCallback(nil, nil, DG_CONTROL, DAT_NULL, M, nil);
    Exit(TWRC_NOTDSEVENT);
  end;
  E^.TWMessage := M;
  Result := TWRC_DSEVENT;
end;

function PageFails(Page: Integer): Boolean;
begin
  Result := (FakeScenario.FailAtPage > 0) and (Page = FakeScenario.FailAtPage);
end;

function PageCancels(Page: Integer): Boolean;
begin
  Result := (FakeScenario.CancelAtPage > 0) and (Page = FakeScenario.CancelAtPage);
end;

function NativeXfer(PH: Pointer): TW_UINT16;
var
  Page: Integer;
begin
  if FakeDSState <> 6 then Exit(Seq('IMAGENATIVEXFER/GET'));
  if GXferMech <> TWSX_NATIVE then Exit(Seq('IMAGENATIVEXFER with memory mechanism'));
  Page := GPageNo;
  if PageCancels(Page) then
  begin
    FakeDSState := 7;
    Exit(TWRC_CANCEL);
  end;
  if PageFails(Page) then Exit(FFail(TWCC_PAPERJAM));
  PPointer(PH)^ := MakeDib(Page);
  FakeDSState := 7;
  Result := TWRC_XFERDONE;
end;

function ImageInfo(I: pTW_IMAGEINFO): TW_UINT16;
begin
  if (FakeDSState <> 6) and (FakeDSState <> 7) then Exit(Seq('IMAGEINFO/GET'));
  FillChar(I^, SizeOf(I^), 0);
  I^.XResolution := FloatToFix32(FakeScenario.DPI);
  I^.YResolution := FloatToFix32(FakeScenario.DPI);
  I^.ImageWidth := FakeScenario.Width;
  if FakeScenario.UnknownLength and (GXferMech = TWSX_MEMORY) then I^.ImageLength := -1
  else I^.ImageLength := FakeScenario.Height;
  if GXferMech = TWSX_MEMORY then
  begin
    I^.PixelType := FakeScenario.PixelType;
    if FakeScenario.PixelType = TWPT_RGB then
    begin
      I^.SamplesPerPixel := 3;
      I^.BitsPerSample[0] := FakeScenario.BitsPerSample;
      I^.BitsPerSample[1] := FakeScenario.BitsPerSample;
      I^.BitsPerSample[2] := FakeScenario.BitsPerSample;
      I^.BitsPerPixel := 3 * FakeScenario.BitsPerSample;
    end
    else
    begin
      I^.SamplesPerPixel := 1;
      if FakeScenario.PixelType = TWPT_BW then I^.BitsPerSample[0] := 1
      else I^.BitsPerSample[0] := FakeScenario.BitsPerSample;
      I^.BitsPerPixel := I^.BitsPerSample[0];
    end;
  end
  else
  begin
    I^.PixelType := TWPT_RGB;
    I^.SamplesPerPixel := 3;
    I^.BitsPerSample[0] := 8;
    I^.BitsPerPixel := 24;
  end;
  I^.Planar := 0;
  I^.Compression := TWCP_NONE;
  Result := TWRC_SUCCESS;
end;

function MemXfer(X: pTW_IMAGEMEMXFER): TW_UINT16;
var
  BPR, Rows, Y, Page, Cols, Col0, TileW: Integer;
  Dst: PByte;
begin
  if (FakeDSState <> 6) and (FakeDSState <> 7) then Exit(Seq('IMAGEMEMXFER/GET'));
  if GXferMech <> TWSX_MEMORY then Exit(Seq('IMAGEMEMXFER with native mechanism'));
  if (FakeDSState = 6) then
  begin
    GRowsSent := 0;
    GStripsSent := 0;
  end;
  Page := GPageNo;
  if (X^.Memory.Flags and TWMF_POINTER) = 0 then
  begin
    FakeErrors.Add('memory buffer without TWMF_POINTER');
    Exit(FFail(TWCC_BADVALUE));
  end;
  if X^.Memory.TheMem = nil then Exit(FFail(TWCC_BADVALUE));
  if (FakeScenario.MinBuf <> TWON_DONTCARE32) and (X^.Memory.Length < FakeScenario.MinBuf) then
  begin
    FakeErrors.Add('buffer smaller than MinBufSize');
    Exit(FFail(TWCC_BADVALUE));
  end;
  if PageCancels(Page) and (GStripsSent >= FakeScenario.FailAfterStrips) then
  begin
    FakeDSState := 7;
    Exit(TWRC_CANCEL);
  end;
  if PageFails(Page) and (GStripsSent >= FakeScenario.FailAfterStrips) then
    Exit(FFail(TWCC_PAPERJAM));
  TileW := FakeScenario.TileColumns;
  if (TileW <= 0) or (TileW > FakeScenario.Width) then TileW := FakeScenario.Width;
  (* strips go left to right, then down; GStripsSent counts tiles *)
  Col0 := (GStripsSent mod ((FakeScenario.Width + TileW - 1) div TileW)) * TileW;
  Cols := Min(TileW, FakeScenario.Width - Col0);
  BPR := RawBytesPerRow(Cols) + FakeScenario.RowPad;
  Rows := Min(FakeScenario.StripRows, Integer(X^.Memory.Length) div BPR);
  Rows := Min(Rows, FakeScenario.Height - GRowsSent);
  if Rows <= 0 then Exit(FFail(TWCC_LOWMEMORY));
  Dst := PByte(X^.Memory.TheMem);
  FillChar(Dst^, BPR * Rows, $A5);
  for Y := 0 to Rows - 1 do
    WriteRawRow(Dst + Y * BPR, Page, GRowsSent + Y, Col0, Cols);
  X^.Compression := TWCP_NONE;
  X^.BytesPerRow := BPR;
  X^.Columns := Cols;
  X^.Rows := Rows;
  X^.XOffset := Col0;
  X^.YOffset := GRowsSent;
  X^.BytesWritten := BPR * Rows;
  Inc(GStripsSent);
  Inc(FakeBuffersSent);
  if Col0 + Cols >= FakeScenario.Width then Inc(GRowsSent, Rows);
  FakeDSState := 7;
  if GRowsSent >= FakeScenario.Height then Result := TWRC_XFERDONE
  else Result := TWRC_SUCCESS;
end;

function Palette8(P: pTW_PALETTE8): TW_UINT16;
var
  I: Integer;
  C: TPixel;
begin
  if FakeDSState < 4 then Exit(Seq('PALETTE8/GET'));
  FillChar(P^, SizeOf(P^), 0);
  P^.NumColors := 1 shl FakeScenario.BitsPerSample;
  P^.PaletteType := TWPA_RGB;
  for I := 0 to P^.NumColors - 1 do
  begin
    C := PaletteColor(I);
    P^.Colors[I].Index := I;
    P^.Colors[I].Channel1 := C.R;
    P^.Colors[I].Channel2 := C.G;
    P^.Colors[I].Channel3 := C.B;
  end;
  Result := TWRC_SUCCESS;
end;

function PendingCount: Word;
begin
  if GPagesLeft <= 0 then Result := 0
  else if FakeScenario.UnknownCount then Result := $FFFF
  else Result := GPagesLeft;
end;

function SourceEntry(pDest: pTW_IDENTITY; DG: TW_UINT32; DAT, MSG: TW_UINT16; pData: TW_MEMREF): TW_UINT16;
var
  UI: pTW_USERINTERFACE;
  PX: pTW_PENDINGXFERS;
  SM: pTW_SETUPMEMXFER;
  CB: pTW_CALLBACK;
  Lay: pTW_IMAGELAYOUT;
begin
  if (FakeDSState < 4) or (pDest = nil) or (Integer(pDest^.Id) <> 100 + GOpenIndex) then
  begin
    FakeErrors.Add(Format('call to a source that is not open (%x/%x)', [DAT, MSG]));
    GLastCC := TWCC_BADDEST;
    Exit(TWRC_FAILURE);
  end;
  case DAT of
    DAT_CAPABILITY:
      case MSG of
        MSG_SET: Result := CapSet(pTW_CAPABILITY(pData)^);
        MSG_GETCURRENT, MSG_GET: Result := CapGetCurrent(pTW_CAPABILITY(pData)^);
      else
        Result := FFail(TWCC_BADPROTOCOL);
      end;
    DAT_IMAGELAYOUT:
      begin
        if FakeDSState <> 4 then Exit(Seq('IMAGELAYOUT'));
        Lay := pTW_IMAGELAYOUT(pData);
        if MSG = MSG_GET then
        begin
          FillChar(Lay^, SizeOf(Lay^), 0);
          Lay^.Frame.Right := FloatToFix32(8.5);
          Lay^.Frame.Bottom := FloatToFix32(11.69);
          Lay^.DocumentNumber := 1;
          Result := TWRC_SUCCESS;
        end
        else if MSG = MSG_SET then
        begin
          FakeFrame := Lay^.Frame;
          FakeFrameSet := True;
          Result := TWRC_SUCCESS;
        end
        else Result := FFail(TWCC_BADPROTOCOL);
      end;
    DAT_CALLBACK:
      begin
        if FakeDSState <> 4 then Exit(Seq('CALLBACK'));
        if not FakeScenario.DS2Callback then Exit(FFail(TWCC_BADPROTOCOL));
        CB := pTW_CALLBACK(pData);
        GCallback := TDSMEntryProc(CB^.CallBackProc);
        Result := TWRC_SUCCESS;
      end;
    DAT_USERINTERFACE:
      begin
        UI := pTW_USERINTERFACE(pData);
        if MSG = MSG_ENABLEDS then
        begin
          if FakeDSState <> 4 then Exit(Seq('ENABLEDS'));
          if FakeScenario.EnableFailCC <> 0 then Exit(FFail(FakeScenario.EnableFailCC));
          FakeLastShowUI := UI^.ShowUI;
          FakeLastParent := UI^.hParent;
          FakeDSState := 5;
          GPagesLeft := FakeScenario.Pages;
          GPageNo := 1;
          if FakeScenario.CloseInsteadOfScan then Fire(MSG_CLOSEDSREQ)
          else if not FakeScenario.NeverReady then Fire(MSG_XFERREADY);
          if Assigned(FakeWake) then FakeWake(FakeLastParent);
          if (UI^.ShowUI = 0) and not FakeScenario.UIControllable then Result := TWRC_CHECKSTATUS
          else Result := TWRC_SUCCESS;
        end
        else if MSG = MSG_DISABLEDS then
        begin
          if FakeDSState <> 5 then Exit(Seq('DISABLEDS'));
          FakeDSState := 4;
          GPending := 0;
          Result := TWRC_SUCCESS;
        end
        else Result := FFail(TWCC_BADPROTOCOL);
      end;
    DAT_EVENT:
      if MSG = MSG_PROCESSEVENT then Result := ProcessEvent(pTW_EVENT(pData))
      else Result := FFail(TWCC_BADPROTOCOL);
    DAT_SETUPMEMXFER:
      begin
        if (FakeDSState < 4) or (FakeDSState > 6) then Exit(Seq('SETUPMEMXFER'));
        SM := pTW_SETUPMEMXFER(pData);
        SM^.MinBufSize := FakeScenario.MinBuf;
        SM^.MaxBufSize := FakeScenario.MaxBuf;
        SM^.Preferred := FakeScenario.PrefBuf;
        Result := TWRC_SUCCESS;
      end;
    DAT_IMAGEINFO: Result := ImageInfo(pTW_IMAGEINFO(pData));
    DAT_IMAGENATIVEXFER: Result := NativeXfer(pData);
    DAT_IMAGEMEMXFER: Result := MemXfer(pTW_IMAGEMEMXFER(pData));
    DAT_PALETTE8: Result := Palette8(pTW_PALETTE8(pData));
    DAT_PENDINGXFERS:
      begin
        PX := pTW_PENDINGXFERS(pData);
        if MSG = MSG_ENDXFER then
        begin
          if (FakeDSState <> 6) and (FakeDSState <> 7) then Exit(Seq('ENDXFER'));
          (* from 7: the page is done; from 6: the next page is dropped *)
          Dec(GPagesLeft);
          Inc(GPageNo);
          GRowsSent := 0;
          GStripsSent := 0;
          PX^.Count := PendingCount;
          if GPagesLeft > 0 then FakeDSState := 6 else FakeDSState := 5;
          Result := TWRC_SUCCESS;
        end
        else if MSG = MSG_RESET then
        begin
          if FakeDSState <> 6 then Exit(Seq('RESET'));
          GPagesLeft := 0;
          PX^.Count := 0;
          FakeDSState := 5;
          Result := TWRC_SUCCESS;
        end
        else if MSG = MSG_GET then
        begin
          PX^.Count := PendingCount;
          Result := TWRC_SUCCESS;
        end
        else Result := FFail(TWCC_BADPROTOCOL);
      end;
  else
    Result := FFail(TWCC_BADPROTOCOL);
  end;
end;

function FakeDSMEntry(pOrigin, pDest: pTW_IDENTITY; DG: TW_UINT32; DAT: TW_UINT16;
  MSG: TW_UINT16; pData: TW_MEMREF): TW_UINT16; stdcall;
var
  Id: pTW_IDENTITY;
  St: pTW_STATUS;
  EP: pTW_ENTRYPOINT;
  I: Integer;
  Name: string;
begin
  if FakeLog <> nil then FakeLog.Add(Format('%x/%x', [DAT, MSG]));
  if pOrigin = nil then
  begin
    FakeErrors.Add('call without origin');
    Exit(TWRC_FAILURE);
  end;
  (* status is answered by both the DSM and the source *)
  if DAT = DAT_STATUS then
  begin
    St := pTW_STATUS(pData);
    St^.ConditionCode := GLastCC;
    St^.Data := 0;
    GLastCC := 0;
    Exit(TWRC_SUCCESS);
  end;
  if (DAT = DAT_PARENT) and (MSG = MSG_OPENDSM) then
  begin
    if FakeDSMOpen then Exit(Seq('OPENDSM twice'));
    FakeDSMOpen := True;
    FakeLastParent := PPointer(pData)^;
    pOrigin^.Id := 1;
    if FakeScenario.DSM2 and ((pOrigin^.SupportedGroups and DF_APP2) <> 0) then
      pOrigin^.SupportedGroups := pOrigin^.SupportedGroups or DF_DSM2;
    Exit(TWRC_SUCCESS);
  end;
  if not FakeDSMOpen then Exit(Seq('call before OPENDSM'));
  if pOrigin^.Id <> 1 then FakeErrors.Add('origin identity lost its Id');
  if pDest <> nil then
  begin
    Result := SourceEntry(pDest, DG, DAT, MSG, pData);
    Exit;
  end;
  case DAT of
    DAT_PARENT:
      if MSG = MSG_CLOSEDSM then
      begin
        if FakeDSState <> 3 then Exit(Seq('CLOSEDSM with a source open'));
        FakeDSMOpen := False;
        Result := TWRC_SUCCESS;
      end
      else Result := FFail(TWCC_BADPROTOCOL);
    DAT_ENTRYPOINT:
      begin
        if not FakeScenario.DSM2 then Exit(FFail(TWCC_BADPROTOCOL));
        EP := pTW_ENTRYPOINT(pData);
        if EP^.Size <> SizeOf(TW_ENTRYPOINT) then FakeErrors.Add('TW_ENTRYPOINT.Size is wrong');
        EP^.DSM_Entry := @FakeDSMEntry;
        EP^.DSM_MemAllocate := @FakeMemAlloc;
        EP^.DSM_MemFree := @FakeMemFree;
        EP^.DSM_MemLock := @FakeMemLock;
        EP^.DSM_MemUnlock := @FakeMemUnlock;
        Result := TWRC_SUCCESS;
      end;
    DAT_IDENTITY:
      begin
        Id := pTW_IDENTITY(pData);
        case MSG of
          MSG_GETFIRST, MSG_GETNEXT, MSG_GETDEFAULT, MSG_USERSELECT:
            begin
              if MSG = MSG_GETFIRST then GOpenIndex := -1;
              if MSG = MSG_GETFIRST then I := 0
              else if MSG = MSG_GETNEXT then I := StrToIntDef(FakeCaps.Values['enum'], 0) + 1
              else I := FakeScenario.DefaultIndex;
              if (MSG = MSG_USERSELECT) and FakeScenario.UserSelectCancels then Exit(TWRC_CANCEL);
              if (MSG = MSG_GETFIRST) or (MSG = MSG_GETNEXT) then
              begin
                FakeCaps.Values['enum'] := IntToStr(I);
                if I >= FakeScenario.SourceCount then Exit(TWRC_ENDOFLIST);
              end
              else if (I < 0) or (I >= FakeScenario.SourceCount) then
                Exit(FFail(TWCC_NODS));
              FillChar(Id^, SizeOf(Id^), 0);
              Id^.Id := 100 + I;
              Id^.ProtocolMajor := 2;
              Id^.ProtocolMinor := 4;
              Id^.SupportedGroups := DG_CONTROL or DG_IMAGE;
              if FakeScenario.DS2Callback then Id^.SupportedGroups := Id^.SupportedGroups or DF_DS2;
              SetTwStr(Id^.Manufacturer, 'Fake Devices');
              SetTwStr(Id^.ProductFamily, 'Test');
              SetTwStr(Id^.ProductName, FakeSourceName(I));
              Result := TWRC_SUCCESS;
            end;
          MSG_OPENDS:
            begin
              if FakeDSState <> 3 then Exit(Seq('OPENDS with a source open'));
              Name := TwStr(Id^.ProductName);
              I := 0;
              while (I < FakeScenario.SourceCount) and (FakeSourceName(I) <> Name) do Inc(I);
              if I >= FakeScenario.SourceCount then Exit(FFail(TWCC_NODS));
              if FakeScenario.OpenBusyRC then Exit(TWRC_BUSY);
              if FakeScenario.OpenFailCC <> 0 then Exit(FFail(FakeScenario.OpenFailCC));
              Id^.Id := 100 + I;
              Id^.SupportedGroups := DG_CONTROL or DG_IMAGE;
              if FakeScenario.DS2Callback then Id^.SupportedGroups := Id^.SupportedGroups or DF_DS2;
              GOpenIndex := I;
              FakeDSState := 4;
              GXferMech := TWSX_NATIVE;
              Result := TWRC_SUCCESS;
            end;
          MSG_CLOSEDS:
            begin
              if FakeDSState <> 4 then Exit(Seq('CLOSEDS'));
              FakeDSState := 3;
              GCallback := nil;
              GOpenIndex := -1;
              Result := TWRC_SUCCESS;
            end;
        else
          Result := FFail(TWCC_BADPROTOCOL);
        end;
      end;
  else
    Result := FFail(TWCC_BADPROTOCOL);
  end;
end;

initialization
  FakeReset;

finalization
  FreeAndNil(FakeLog);
  FreeAndNil(FakeErrors);
  FreeAndNil(FakeCaps);

end.
