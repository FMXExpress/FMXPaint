(* TestAcquire body, shared by tests/TestAcquire.dpr (FPC) and
   harness/acquire/TestAcquireWin.dpr (Delphi Win32/Win64). *)

var
  Passed, Failed: Integer;
  WorkDir: string;

procedure Check(Cond: Boolean; const Name: string);
begin
  if Cond then
    Inc(Passed)
  else
  begin
    Inc(Failed);
    WriteLn('FAIL: ', Name);
  end;
end;

function SamePx(const A, B: TPixel): Boolean;
begin
  Result := (A.R = B.R) and (A.G = B.G) and (A.B = B.B) and (A.A = B.A);
end;

function PxStr(const P: TPixel): string;
begin
  Result := Format('(%d,%d,%d,%d)', [P.R, P.G, P.B, P.A]);
end;

function SameRaster(A, B: TRaster; const Name: string): Boolean;
var
  X, Y: Integer;
begin
  Result := (A <> nil) and (B <> nil) and (A.Width = B.Width) and (A.Height = B.Height);
  if not Result then
  begin
    WriteLn('  ', Name, ': size differs');
    Exit;
  end;
  for Y := 0 to A.Height - 1 do
    for X := 0 to A.Width - 1 do
      if not SamePx(A[X, Y], B[X, Y]) then
      begin
        WriteLn('  ', Name, Format(': pixel %d,%d is %s, expected %s', [X, Y, PxStr(A[X, Y]), PxStr(B[X, Y])]));
        Exit(False);
      end;
end;

(* ---------- layout ---------- *)

procedure TestLayout;
var
  Id: TW_IDENTITY;
  Cap: TW_CAPABILITY;
  One: TW_ONEVALUE;
  En: TW_ENUMERATION;
  Ra: TW_RANGE;
  Ev: TW_EVENT;
  UI: TW_USERINTERFACE;
  PX: TW_PENDINGXFERS;
  II: TW_IMAGEINFO;
  Mem: TW_MEMORY;
  MX: TW_IMAGEMEMXFER;
  CB: TW_CALLBACK;
  EP: TW_ENTRYPOINT;
  Pal: TW_PALETTE8;
  P64: Boolean;

  function Ofs(Base, Field: Pointer): Integer;
  begin
    Ofs := Integer(NativeUInt(Field) - NativeUInt(Base));
  end;

  procedure Sz(Actual, Want32, Want64: Integer; const Name: string);
  var
    W: Integer;
  begin
    if P64 then W := Want64 else W := Want32;
    Check(Actual = W, Format('layout %s = %d, twain.h says %d', [Name, Actual, W]));
  end;

begin
  P64 := SizeOf(Pointer) = 8;
  (* values from twain.h: gcc x86-64 and clang -m32, pack(2) *)
  Sz(SizeOf(TW_FIX32), 4, 4, 'TW_FIX32');
  Sz(SizeOf(TW_FRAME), 16, 16, 'TW_FRAME');
  Sz(SizeOf(TW_VERSION), 42, 42, 'TW_VERSION');
  Sz(SizeOf(TW_IDENTITY), 156, 156, 'TW_IDENTITY');
  Sz(SizeOf(TW_CAPABILITY), 8, 12, 'TW_CAPABILITY');
  Sz(SizeOf(TW_ONEVALUE), 6, 6, 'TW_ONEVALUE');
  Sz(SizeOf(TW_ENUMERATION), 16, 16, 'TW_ENUMERATION');
  Sz(SizeOf(TW_ARRAY), 8, 8, 'TW_ARRAY');
  Sz(SizeOf(TW_RANGE), 22, 22, 'TW_RANGE');
  Sz(SizeOf(TW_EVENT), 6, 10, 'TW_EVENT');
  Sz(SizeOf(TW_USERINTERFACE), 8, 12, 'TW_USERINTERFACE');
  Sz(SizeOf(TW_PENDINGXFERS), 6, 6, 'TW_PENDINGXFERS');
  Sz(SizeOf(TW_STATUS), 4, 4, 'TW_STATUS');
  Sz(SizeOf(TW_IMAGEINFO), 42, 42, 'TW_IMAGEINFO');
  Sz(SizeOf(TW_IMAGELAYOUT), 28, 28, 'TW_IMAGELAYOUT');
  Sz(SizeOf(TW_MEMORY), 12, 16, 'TW_MEMORY');
  Sz(SizeOf(TW_IMAGEMEMXFER), 38, 42, 'TW_IMAGEMEMXFER');
  Sz(SizeOf(TW_SETUPMEMXFER), 12, 12, 'TW_SETUPMEMXFER');
  Sz(SizeOf(TW_ELEMENT8), 4, 4, 'TW_ELEMENT8');
  Sz(SizeOf(TW_PALETTE8), 1028, 1028, 'TW_PALETTE8');
  Sz(SizeOf(TW_CALLBACK), 10, 14, 'TW_CALLBACK');
  Sz(SizeOf(TW_ENTRYPOINT), 24, 44, 'TW_ENTRYPOINT');

  Sz(Ofs(@Id, @Id.Version), 4, 4, 'TW_IDENTITY.Version');
  Sz(Ofs(@Id, @Id.ProtocolMajor), 46, 46, 'TW_IDENTITY.ProtocolMajor');
  Sz(Ofs(@Id, @Id.SupportedGroups), 50, 50, 'TW_IDENTITY.SupportedGroups');
  Sz(Ofs(@Id, @Id.Manufacturer), 54, 54, 'TW_IDENTITY.Manufacturer');
  Sz(Ofs(@Id, @Id.ProductName), 122, 122, 'TW_IDENTITY.ProductName');
  Sz(Ofs(@Cap, @Cap.hContainer), 4, 4, 'TW_CAPABILITY.hContainer');
  Sz(Ofs(@One, @One.Item), 2, 2, 'TW_ONEVALUE.Item');
  Sz(Ofs(@En, @En.NumItems), 2, 2, 'TW_ENUMERATION.NumItems');
  Sz(Ofs(@En, @En.CurrentIndex), 6, 6, 'TW_ENUMERATION.CurrentIndex');
  Sz(Ofs(@En, @En.ItemList), 14, 14, 'TW_ENUMERATION.ItemList');
  Sz(Ofs(@Ra, @Ra.CurrentValue), 18, 18, 'TW_RANGE.CurrentValue');
  Sz(Ofs(@Ev, @Ev.TWMessage), 4, 8, 'TW_EVENT.TWMessage');
  Sz(Ofs(@UI, @UI.hParent), 4, 4, 'TW_USERINTERFACE.hParent');
  Sz(Ofs(@PX, @PX.EOJ), 2, 2, 'TW_PENDINGXFERS.EOJ');
  Sz(Ofs(@II, @II.ImageWidth), 8, 8, 'TW_IMAGEINFO.ImageWidth');
  Sz(Ofs(@II, @II.SamplesPerPixel), 16, 16, 'TW_IMAGEINFO.SamplesPerPixel');
  Sz(Ofs(@II, @II.BitsPerPixel), 34, 34, 'TW_IMAGEINFO.BitsPerPixel');
  Sz(Ofs(@II, @II.PixelType), 38, 38, 'TW_IMAGEINFO.PixelType');
  Sz(Ofs(@II, @II.Compression), 40, 40, 'TW_IMAGEINFO.Compression');
  Sz(Ofs(@Mem, @Mem.TheMem), 8, 8, 'TW_MEMORY.TheMem');
  Sz(Ofs(@MX, @MX.BytesPerRow), 2, 2, 'TW_IMAGEMEMXFER.BytesPerRow');
  Sz(Ofs(@MX, @MX.BytesWritten), 22, 22, 'TW_IMAGEMEMXFER.BytesWritten');
  Sz(Ofs(@MX, @MX.Memory), 26, 26, 'TW_IMAGEMEMXFER.Memory');
  Sz(Ofs(@CB, @CB.RefCon), 4, 8, 'TW_CALLBACK.RefCon');
  Sz(Ofs(@CB, @CB.Message), 8, 12, 'TW_CALLBACK.Message');
  Sz(Ofs(@EP, @EP.DSM_Entry), 4, 4, 'TW_ENTRYPOINT.DSM_Entry');
  Sz(Ofs(@EP, @EP.DSM_MemUnlock), 20, 36, 'TW_ENTRYPOINT.DSM_MemUnlock');
  Sz(Ofs(@Pal, @Pal.Colors), 4, 4, 'TW_PALETTE8.Colors');
end;

procedure TestFix32;
var
  F: TW_FIX32;
  S: TW_STR32;
begin
  F := FloatToFix32(300);
  Check((F.Whole = 300) and (F.Frac = 0), 'fix32 300');
  F := FloatToFix32(8.5);
  Check((F.Whole = 8) and (F.Frac = 32768), 'fix32 8.5');
  Check(Abs(Fix32ToFloat(FloatToFix32(11.69)) - 11.69) < 0.0001, 'fix32 round trip');
  F := FloatToFix32(-1.25);
  Check(Abs(Fix32ToFloat(F) + 1.25) < 0.0001, 'fix32 negative');
  Check(Fix32ToCard(FloatToFix32(300)) = 300, 'fix32 as ONEVALUE item');
  Check(Abs(Fix32ToFloat(CardToFix32(Fix32ToCard(FloatToFix32(72.5)))) - 72.5) < 0.0001, 'fix32 card round trip');
  SetTwStr(S, 'A name that is far longer than thirty-three characters');
  Check((Length(TwStr(S)) = 33) and (S[33] = #0), 'TW_STR32 truncated with NUL');
end;

(* ---------- DIBs ---------- *)

type
  TByteBuf = record
    B: TBytes;
    N: Integer;
  end;

procedure BufU8(var Buf: TByteBuf; V: Integer);
begin
  if Buf.N >= Length(Buf.B) then SetLength(Buf.B, Max(256, Buf.N * 2));
  Buf.B[Buf.N] := Byte(V);
  Inc(Buf.N);
end;

procedure BufU16(var Buf: TByteBuf; V: Integer);
begin
  BufU8(Buf, V and $FF);
  BufU8(Buf, (V shr 8) and $FF);
end;

procedure BufU32(var Buf: TByteBuf; V: Cardinal);
begin
  BufU16(Buf, V and $FFFF);
  BufU16(Buf, V shr 16);
end;

procedure BufPad(var Buf: TByteBuf; RowStart: Integer);
begin
  while (Buf.N - RowStart) mod 4 <> 0 do BufU8(Buf, 0);
end;

function PalColor(I: Integer): TPixel;
begin
  Result := MakePixel(Byte(I * 53 + 7), Byte(255 - I * 29), Byte(I * 17));
end;

function TestRGB(X, Y: Integer): TPixel;
begin
  Result := MakePixel(Byte(X * 9 + Y), Byte(Y * 7 + 1), Byte(X + Y * 2));
end;

function Idx(X, Y, NColors: Integer): Integer;
begin
  Result := (X * 5 + Y * 3) mod NColors;
end;

(* Builds a DIB with a 40-byte header (or 12 when Core) and its expected
   raster. Kind: bits per pixel; Variant: 0 plain, 1 565 bitfields,
   2 32-bit V5 with alpha, 3 32-bit V5 with alpha all zero *)
function BuildDib(W, H, Bpp, Variant: Integer; TopDown, Core: Boolean; out Expected: TRaster): TBytes;
var
  Buf: TByteBuf;
  NPal, I, X, Y, Row, RowStart, V, HdrSize: Integer;
  P: TPixel;
  Acc, AccBits: Integer;
begin
  Buf.N := 0;
  SetLength(Buf.B, 0);
  if Bpp <= 8 then NPal := 1 shl Bpp else NPal := 0;
  if Core then HdrSize := 12
  else if Variant >= 2 then HdrSize := 124
  else HdrSize := 40;
  BufU32(Buf, HdrSize);
  if Core then
  begin
    BufU16(Buf, W);
    BufU16(Buf, H);
    BufU16(Buf, 1);
    BufU16(Buf, Bpp);
  end
  else
  begin
    BufU32(Buf, Cardinal(W));
    if TopDown then BufU32(Buf, Cardinal(-H)) else BufU32(Buf, Cardinal(H));
    BufU16(Buf, 1);
    BufU16(Buf, Bpp);
    if Variant >= 1 then BufU32(Buf, 3) else BufU32(Buf, 0);
    BufU32(Buf, 0);
    BufU32(Buf, 11811);   (* 300 dpi *)
    BufU32(Buf, 7874);    (* 200 dpi *)
    BufU32(Buf, 0);
    BufU32(Buf, 0);
    if Variant = 1 then
    begin
      BufU32(Buf, $F800);
      BufU32(Buf, $07E0);
      BufU32(Buf, $001F);
    end
    else if Variant >= 2 then
    begin
      BufU32(Buf, $00FF0000);
      BufU32(Buf, $0000FF00);
      BufU32(Buf, $000000FF);
      BufU32(Buf, $FF000000);
      while Buf.N < HdrSize do BufU8(Buf, 0);
    end;
  end;
  for I := 0 to NPal - 1 do
  begin
    P := PalColor(I);
    BufU8(Buf, P.B);
    BufU8(Buf, P.G);
    BufU8(Buf, P.R);
    if not Core then BufU8(Buf, 0);
  end;
  Expected := TRaster.Create(W, H);
  for Row := 0 to H - 1 do
  begin
    if TopDown then Y := Row else Y := H - 1 - Row;
    RowStart := Buf.N;
    Acc := 0;
    AccBits := 0;
    for X := 0 to W - 1 do
    begin
      if Bpp <= 8 then
      begin
        V := Idx(X, Y, NPal);
        Expected[X, Y] := PalColor(V);
        Acc := (Acc shl Bpp) or V;
        Inc(AccBits, Bpp);
        if AccBits = 8 then
        begin
          BufU8(Buf, Acc);
          Acc := 0;
          AccBits := 0;
        end;
      end
      else
      begin
        P := TestRGB(X, Y);
        case Bpp of
          16:
            if Variant = 1 then
            begin
              BufU16(Buf, ((P.R shr 3) shl 11) or ((P.G shr 2) shl 5) or (P.B shr 3));
              P.R := ((P.R shr 3) * 255 + 15) div 31;
              P.G := ((P.G shr 2) * 255 + 31) div 63;
              P.B := ((P.B shr 3) * 255 + 15) div 31;
            end
            else
            begin
              BufU16(Buf, ((P.R shr 3) shl 10) or ((P.G shr 3) shl 5) or (P.B shr 3));
              P.R := ((P.R shr 3) * 255 + 15) div 31;
              P.G := ((P.G shr 3) * 255 + 15) div 31;
              P.B := ((P.B shr 3) * 255 + 15) div 31;
            end;
          24:
            begin
              BufU8(Buf, P.B);
              BufU8(Buf, P.G);
              BufU8(Buf, P.R);
            end;
          32:
            begin
              BufU8(Buf, P.B);
              BufU8(Buf, P.G);
              BufU8(Buf, P.R);
              if Variant = 2 then
              begin
                P.A := Byte(X * 20 + Y);
                BufU8(Buf, P.A);
              end
              else
              begin
                (* reserved byte, or an alpha mask that is all zero *)
                BufU8(Buf, 0);
                P.A := 255;
              end;
            end;
        end;
        Expected[X, Y] := P;
      end;
    end;
    if AccBits > 0 then BufU8(Buf, Acc shl (8 - AccBits));
    BufPad(Buf, RowStart);
  end;
  SetLength(Buf.B, Buf.N);
  Result := Buf.B;
end;

function ReadBmpBytes(const Dib: TBytes; out Dpi: Integer): TRaster;
var
  M: TMemoryStream;
  V: Cardinal;
  HdrSize, NPal, Bpp, Masks, ClrUsed: Integer;
begin
  HdrSize := Dib[0] or (Dib[1] shl 8);
  if HdrSize = 12 then Bpp := Dib[10] else Bpp := Dib[14];
  if Bpp <= 8 then NPal := 1 shl Bpp else NPal := 0;
  ClrUsed := 0;
  if HdrSize >= 40 then ClrUsed := Dib[32] or (Dib[33] shl 8);
  if ClrUsed > 0 then NPal := ClrUsed;
  Masks := 0;
  if (HdrSize = 40) and (Dib[16] = 3) then Masks := 12;
  M := TMemoryStream.Create;
  try
    M.WriteBuffer(AnsiString('BM')[1], 2);
    V := 14 + Length(Dib);
    M.WriteBuffer(V, 4);
    V := 0;
    M.WriteBuffer(V, 4);
    if HdrSize = 12 then V := 14 + HdrSize + NPal * 3
    else V := 14 + HdrSize + Masks + NPal * 4;
    M.WriteBuffer(V, 4);
    M.WriteBuffer(Dib[0], Length(Dib));
    M.Position := 0;
    Result := ReadBMP(M, Dpi);
  finally
    M.Free;
  end;
end;

procedure DibCase(W, H, Bpp, Variant: Integer; TopDown, Core: Boolean; CrossCheck: Boolean);
var
  Dib: TBytes;
  Exp, R, R2: TRaster;
  DX, DY, D2: Integer;
  Name: string;
  X, Y: Integer;
  Same: Boolean;
begin
  Name := Format('dib %dx%d %dbpp v%d td=%d core=%d', [W, H, Bpp, Variant, Ord(TopDown), Ord(Core)]);
  Dib := BuildDib(W, H, Bpp, Variant, TopDown, Core, Exp);
  R := nil;
  R2 := nil;
  try
    try
      R := DibToRaster(@Dib[0], Length(Dib), DX, DY);
      Check(SameRaster(R, Exp, Name), Name);
      if not Core then Check((DX = 300) and (DY = 200), Name + ' dpi');
      Check(DibTotalSize(@Dib[0]) = Length(Dib), Name + ' total size');
      (* the same bytes with an unknown size (global handle) *)
      R.Free;
      R := DibToRaster(@Dib[0], -1, DX, DY);
      Check(SameRaster(R, Exp, Name + ' unknown size'), Name + ' unknown size');
      if CrossCheck then
      begin
        R2 := ReadBmpBytes(Dib, D2);
        Same := (R2.Width = R.Width) and (R2.Height = R.Height);
        if Same then
          for Y := 0 to R.Height - 1 do
            for X := 0 to R.Width - 1 do
              if (R[X, Y].R <> R2[X, Y].R) or (R[X, Y].G <> R2[X, Y].G) or (R[X, Y].B <> R2[X, Y].B) then
                Same := False;
        Check(Same, Name + ' matches ImgFile.ReadBMP');
      end;
      (* truncated: one byte short *)
      try
        DibToRaster(@Dib[0], Length(Dib) - 1, DX, DY).Free;
        Check(False, Name + ' truncated raises');
      except
        on E: EDibError do Check(True, Name + ' truncated raises');
      end;
    except
      on E: Exception do Check(False, Name + ': ' + E.ClassName + ' ' + E.Message);
    end;
  finally
    Exp.Free;
    R.Free;
    R2.Free;
  end;
end;

procedure TestRle8;
var
  Buf: TByteBuf;
  I, X, Y, DX, DY: Integer;
  R: TRaster;
  Ok: Boolean;
begin
  Buf.N := 0;
  SetLength(Buf.B, 0);
  BufU32(Buf, 40);
  BufU32(Buf, 6);
  BufU32(Buf, 3);
  BufU16(Buf, 1);
  BufU16(Buf, 8);
  BufU32(Buf, 1);      (* BI_RLE8 *)
  BufU32(Buf, 0);      (* SizeImage, patched below *)
  BufU32(Buf, 3937);   (* 100 dpi *)
  BufU32(Buf, 3937);
  BufU32(Buf, 4);
  BufU32(Buf, 0);
  for I := 0 to 3 do
  begin
    BufU8(Buf, PalColor(I).B);
    BufU8(Buf, PalColor(I).G);
    BufU8(Buf, PalColor(I).R);
    BufU8(Buf, 0);
  end;
  (* bottom-up rows: row y has index y for 3 pixels then index 3 for 3 *)
  for Y := 0 to 2 do
  begin
    BufU8(Buf, 3); BufU8(Buf, Y);
    BufU8(Buf, 3); BufU8(Buf, 3);
    BufU8(Buf, 0); BufU8(Buf, 0);
  end;
  BufU8(Buf, 0); BufU8(Buf, 1);
  I := Buf.N - 56;
  Buf.B[20] := Byte(I);
  SetLength(Buf.B, Buf.N);
  try
    R := DibToRaster(@Buf.B[0], Buf.N, DX, DY);
    try
      Ok := (R.Width = 6) and (R.Height = 3);
      if Ok then
        for Y := 0 to 2 do
          for X := 0 to 5 do
            if X < 3 then Ok := Ok and SamePx(R[X, 2 - Y], PalColor(Y))
            else Ok := Ok and SamePx(R[X, 2 - Y], PalColor(3));
      Check(Ok, 'RLE8 DIB decodes');
      Check(DX = 100, 'RLE8 DIB dpi');
    finally
      R.Free;
    end;
  except
    on E: Exception do Check(False, 'RLE8 DIB: ' + E.Message);
  end;
end;

procedure ExpectDibError(const B: TBytes; const Name: string);
var
  DX, DY: Integer;
begin
  try
    DibToRaster(@B[0], Length(B), DX, DY).Free;
    Check(False, Name);
  except
    on E: EDibError do Check(True, Name);
    on E: Exception do Check(False, Name + ' raised ' + E.ClassName);
  end;
end;

procedure TestDibs;
var
  Bpp, V: Integer;
  TD: Boolean;
  Dib: TBytes;
  Exp: TRaster;
begin
  for TD := False to True do
  begin
    for Bpp := 0 to 5 do
    begin
      case Bpp of
        0: V := 1;
        1: V := 2;
        2: V := 4;
        3: V := 8;
        4: V := 24;
      else
        V := 32;
      end;
      DibCase(13, 7, V, 0, TD, False, V <> 2);
      DibCase(1, 1, V, 0, TD, False, False);
      DibCase(33, 5, V, 0, TD, False, False);
    end;
    DibCase(11, 6, 16, 0, TD, False, True);
    DibCase(11, 6, 16, 1, TD, False, True);
    DibCase(9, 4, 32, 2, TD, False, False);
    DibCase(9, 4, 32, 3, TD, False, False);
  end;
  DibCase(10, 5, 24, 0, False, True, True);
  DibCase(10, 5, 8, 0, False, True, True);
  DibCase(10, 5, 1, 0, False, True, True);
  TestRle8;

  Dib := BuildDib(4, 4, 24, 0, False, False, Exp);
  Exp.Free;
  Dib[0] := 7;
  ExpectDibError(Dib, 'dib bad header size');
  Dib := BuildDib(4, 4, 24, 0, False, False, Exp);
  Exp.Free;
  Dib[14] := 3;
  ExpectDibError(Dib, 'dib 3 bpp refused');
  Dib := BuildDib(4, 4, 24, 0, False, False, Exp);
  Exp.Free;
  Dib[4] := 0;
  ExpectDibError(Dib, 'dib zero width');
  Dib := BuildDib(4, 4, 24, 0, False, False, Exp);
  Exp.Free;
  Dib[16] := 4;
  ExpectDibError(Dib, 'dib JPEG compression refused');
  Dib := BuildDib(4, 4, 24, 0, False, False, Exp);
  Exp.Free;
  Dib[4] := $FF; Dib[5] := $FF; Dib[6] := $FF; Dib[7] := $7F;
  ExpectDibError(Dib, 'dib huge width');
  Dib := BuildDib(4, 4, 24, 0, False, False, Exp);
  Exp.Free;
  Dib[12] := 2;
  ExpectDibError(Dib, 'dib two planes refused');
  SetLength(Dib, 20);
  ExpectDibError(Dib, 'dib header truncated');
end;

(* ---------- strips ---------- *)

procedure TestStrips;
var
  L: TRawLayout;
  W: TRasterStripWriter;
  R: TRaster;
  Buf: array[0..63] of Byte;
  I: Integer;
  Raised: Boolean;
begin
  (* unknown length grows and is cut to the rows sent *)
  DefaultRawLayout(L, rpGray, 8);
  W := TRasterStripWriter.Create(4, -1, L);
  try
    for I := 0 to 63 do Buf[I] := I * 4;
    W.PutStrip(@Buf[0], 16, 4, 4, 4, 0, 0);
    W.PutStrip(@Buf[0], 8, 4, 4, 2, 0, 4);
    R := W.Finish;
    try
      Check((R.Width = 4) and (R.Height = 6), 'strip writer: unknown length cut to 6 rows');
      Check(SamePx(R[1, 5], MakePixel(20, 20, 20)), 'strip writer: second strip placed');
    finally
      R.Free;
    end;
  finally
    W.Free;
  end;
  (* short buffer *)
  W := TRasterStripWriter.Create(4, 4, L);
  try
    Raised := False;
    try
      W.PutStrip(@Buf[0], 7, 4, 4, 2, 0, 0);
    except
      on E: EDibError do Raised := True;
    end;
    Check(Raised, 'strip writer: short buffer raises');
    Raised := False;
    try
      W.PutStrip(@Buf[0], 64, 3, 4, 2, 0, 0);
    except
      on E: EDibError do Raised := True;
    end;
    Check(Raised, 'strip writer: rows shorter than the columns raise');
    (* strips beyond the right edge or the known length are clipped *)
    W.PutStrip(@Buf[0], 64, 4, 4, 4, 2, 2);
    R := W.Finish;
    try
      Check(SamePx(R[3, 3], MakePixel(20, 20, 20)) and SamePx(R[1, 1], MakePixel(255, 255, 255)),
        'strip writer: clipped strip, untouched area white');
    finally
      R.Free;
    end;
  finally
    W.Free;
  end;
  (* 2-bit grey LSB first *)
  DefaultRawLayout(L, rpGray, 2);
  L.LsbFirst := True;
  W := TRasterStripWriter.Create(4, 1, L);
  try
    Buf[0] := (3 shl 0) or (0 shl 2) or (1 shl 4) or (2 shl 6);
    W.PutStrip(@Buf[0], 1, 1, 4, 1, 0, 0);
    R := W.Finish;
    try
      Check(SamePx(R[0, 0], MakePixel(255, 255, 255)) and SamePx(R[1, 0], MakePixel(0, 0, 0)) and
        SamePx(R[2, 0], MakePixel(85, 85, 85)) and SamePx(R[3, 0], MakePixel(170, 170, 170)),
        'strip writer: 2-bit LSB-first grey');
    finally
      R.Free;
    end;
  finally
    W.Free;
  end;
  Raised := False;
  try
    DefaultRawLayout(L, rpRGB, 4);
    TRasterStripWriter.Create(4, 4, L).Free;
  except
    on E: EDibError do Raised := True;
  end;
  Check(Raised, 'strip writer: 4-bit RGB refused');
end;

(* ---------- TWAIN with the fake DSM ---------- *)

type
  TTestPump = class(TTwainPump)
  public
    Clock: Cardinal;
    Waits, Dispatched, QuitAfter: Integer;
    Dummy: array[0..47] of Byte;
    function WaitMessage(out Msg: Pointer): Boolean; override;
    procedure DispatchMessage(Msg: Pointer); override;
    function ElapsedMs: Cardinal; override;
  end;

function TTestPump.WaitMessage(out Msg: Pointer): Boolean;
begin
  Inc(Waits);
  Inc(Clock, 1000);
  Msg := @Dummy[0];
  Result := not ((QuitAfter > 0) and (Waits >= QuitAfter)) and (Waits < 100000);
end;

procedure TTestPump.DispatchMessage(Msg: Pointer);
begin
  Inc(Dispatched);
end;

function TTestPump.ElapsedMs: Cardinal;
begin
  Result := Clock;
end;

type
  TTwainRun = record
    Outcome: TAcquireOutcome;
    Raised: Boolean;
    Kind: TAcquireErrorKind;
    Msg: string;
    Pages: TAcquiredPages;
    Pump: TTestPump;
    Mech: Integer;
  end;

procedure DumpFake;
var
  I: Integer;
begin
  for I := 0 to FakeErrors.Count - 1 do WriteLn('    fake: ', FakeErrors[I]);
end;

procedure CheckClean(const Name: string);
begin
  Check(FakeSeqErrors = 0, Name + ': no TWAIN sequence errors');
  Check(FakeErrors.Count = 0, Name + ': no TWAIN contract errors');
  if FakeErrors.Count > 0 then DumpFake;
  Check(FakeHeapLive = 0, Format('%s: no leaked handles (%d live)', [Name, FakeHeapLive]));
  Check(FakeLockDepth = 0, Name + ': no handle left locked');
  Check(not FakeDSMOpen and (FakeDSState = 3), Name + ': DSM and source closed');
end;

function RunTwain(const S: TAcquireSettings; ShowUI: Boolean; NoFallbackMem: Boolean = False;
  QuitAfter: Integer = 0): TTwainRun;
var
  Sess: TTwainSession;
  Mem: TTwainMemFuncs;
  M: string;
begin
  FillChar(Mem, SizeOf(Mem), 0);
  if not NoFallbackMem then Mem := FakeMemFuncs;
  Result.Pages := TAcquiredPages.Create;
  Result.Pump := TTestPump.Create;
  Result.Pump.QuitAfter := QuitAfter;
  Result.Raised := False;
  Result.Kind := aeFailed;
  Result.Outcome := aoFailed;
  Result.Msg := '';
  Sess := TTwainSession.Create(FakeDSMEntry, Mem);
  try
    try
      Result.Outcome := TwainAcquire(Sess, Result.Pump, S, ShowUI, Pointer(NativeUInt($1234)),
        Result.Pages, M, 30000);
      Result.Msg := M;
    except
      on E: EAcquireError do
      begin
        Result.Raised := True;
        Result.Kind := E.Kind;
        Result.Msg := E.Message;
      end;
    end;
    Result.Mech := Sess.XferMech;
  finally
    Sess.Free;
  end;
end;

procedure FreeRun(var R: TTwainRun);
begin
  R.Pages.Free;
  R.Pump.Free;
end;

function PageMatches(R: TRaster; Page: Integer; const Name: string): Boolean;
var
  X, Y: Integer;
  E: TPixel;
begin
  Result := (R <> nil) and (R.Width = FakeScenario.Width) and (R.Height = FakeScenario.Height);
  if not Result then
  begin
    if R <> nil then WriteLn(Format('  %s: size %dx%d', [Name, R.Width, R.Height]))
    else WriteLn('  ', Name, ': no raster');
    Exit;
  end;
  for Y := 0 to R.Height - 1 do
    for X := 0 to R.Width - 1 do
    begin
      E := FakeExpectedPixel(Page, X, Y);
      if not SamePx(R[X, Y], E) then
      begin
        WriteLn(Format('  %s: page %d pixel %d,%d is %s, expected %s',
          [Name, Page, X, Y, PxStr(R[X, Y]), PxStr(E)]));
        Exit(False);
      end;
    end;
end;

function DefSettings: TAcquireSettings;
begin
  DefaultAcquireSettings(Result);
end;

procedure TestTwainList;
var
  Sess: TTwainSession;
  L: TTwainSourceArray;
  Src: TTwainSource;
begin
  FakeReset;
  FakeScenario.SourceCount := 3;
  Sess := TTwainSession.Create(FakeDSMEntry, FakeMemFuncs);
  try
    L := TwainListSources(Sess, nil);
    Check(Length(L) = 3, 'twain: three sources listed');
    if Length(L) = 3 then
      Check((L[0].Name = 'Fake Flatbed') and (L[1].Name = 'Fake Feeder') and
        (L[2].Manufacturer = 'Fake Devices'), 'twain: source names');
    CheckClean('list');
    FakeScenario.UserSelectCancels := True;
    Sess.OpenDSM(nil);
    Check(not Sess.UserSelect(Src), 'twain: chooser cancelled');
    FakeScenario.UserSelectCancels := False;
    Check(Sess.UserSelect(Src) and (Src.Name = 'Fake Flatbed'), 'twain: chooser picks the default');
    Check(Sess.FindSource('fake feeder', Src), 'twain: find by name ignores case');
    Sess.Shutdown;
    CheckClean('user select');
  finally
    Sess.Free;
  end;
end;

procedure TestTwainNative;
const
  BppList: array[0..5] of Integer = (1, 4, 8, 16, 24, 32);
var
  I: Integer;
  TD: Boolean;
  R: TTwainRun;
  Name: string;
  S: TAcquireSettings;
begin
  for I := 0 to High(BppList) do
    for TD := False to True do
    begin
      FakeReset;
      FakeScenario.DibBpp := BppList[I];
      FakeScenario.DibTopDown := TD;
      Name := Format('native %d bpp td=%d', [BppList[I], Ord(TD)]);
      S := DefSettings;
      S.Xfer := axNative;
      R := RunTwain(S, True);
      try
        Check(not R.Raised and (R.Outcome = aoDone), Name + ' done: ' + R.Msg);
        Check(R.Pages.Count = 1, Name + ' one page');
        if R.Pages.Count = 1 then
        begin
          Check(PageMatches(R.Pages[0].Raster, 1, Name), Name + ' pixels');
          Check(R.Pages[0].DPI = 150, Name + ' dpi');
        end;
        Check(R.Mech = TWSX_NATIVE, Name + ' native mechanism');
        Check(FakeLastShowUI = 1, Name + ' source UI shown');
        CheckClean(Name);
      finally
        FreeRun(R);
      end;
    end;
end;

procedure MemCase(PixelType, Bits: Integer; Vanilla: Boolean; Tile, Pad: Integer;
  UnknownLength: Boolean; PrefBuf: Cardinal);
var
  R: TTwainRun;
  S: TAcquireSettings;
  Name: string;
begin
  FakeReset;
  FakeScenario.PixelType := PixelType;
  FakeScenario.BitsPerSample := Bits;
  FakeScenario.Vanilla := Vanilla;
  FakeScenario.TileColumns := Tile;
  FakeScenario.RowPad := Pad;
  FakeScenario.UnknownLength := UnknownLength;
  FakeScenario.PrefBuf := PrefBuf;
  FakeScenario.Width := 29;
  FakeScenario.Height := 17;
  S := DefSettings;
  S.Xfer := axMemory;
  Name := Format('memory pt%d %dbit van=%d tile=%d pad=%d unk=%d buf=%d',
    [PixelType, Bits, Ord(Vanilla), Tile, Pad, Ord(UnknownLength), PrefBuf]);
  R := RunTwain(S, True);
  try
    Check(not R.Raised and (R.Outcome = aoDone), Name + ' done: ' + R.Msg);
    Check(R.Mech = TWSX_MEMORY, Name + ' memory mechanism');
    if R.Pages.Count = 1 then
    begin
      Check(PageMatches(R.Pages[0].Raster, 1, Name), Name + ' pixels');
      Check(R.Pages[0].DPI = 150, Name + ' dpi from IMAGEINFO');
    end
    else
      Check(False, Name + ' one page');
    Check(FakeBuffersSent > 1, Name + ' several buffers');
    CheckClean(Name);
  finally
    FreeRun(R);
  end;
end;

procedure TestTwainMemory;
begin
  MemCase(TWPT_RGB, 8, False, 0, 0, False, 4096);
  MemCase(TWPT_RGB, 8, False, 0, 3, False, 4096);
  MemCase(TWPT_RGB, 16, False, 0, 0, False, 4096);
  MemCase(TWPT_GRAY, 8, False, 0, 0, False, 4096);
  MemCase(TWPT_GRAY, 8, True, 0, 0, False, 4096);
  MemCase(TWPT_GRAY, 16, False, 0, 0, False, 4096);
  MemCase(TWPT_GRAY, 4, False, 0, 1, False, 4096);
  MemCase(TWPT_BW, 1, False, 0, 0, False, 4096);
  MemCase(TWPT_BW, 1, True, 0, 2, False, 4096);
  MemCase(TWPT_PALETTE, 8, False, 0, 0, False, 4096);
  MemCase(TWPT_PALETTE, 4, False, 0, 0, False, 4096);
  MemCase(TWPT_RGB, 8, False, 10, 0, False, 4096);       (* tiles *)
  MemCase(TWPT_RGB, 8, False, 0, 0, True, 4096);         (* unknown length *)
  MemCase(TWPT_GRAY, 8, False, 7, 1, True, 4096);
  MemCase(TWPT_RGB, 8, False, 0, 0, False, TWON_DONTCARE32);  (* app picks the size *)
  MemCase(TWPT_RGB, 8, False, 0, 0, False, 100);         (* below MinBufSize: app raises it *)
end;

procedure TestTwainPages;
var
  R: TTwainRun;
  S: TAcquireSettings;
  I: Integer;
  Ok: Boolean;
  Mech: Integer;
begin
  for Mech := 0 to 1 do
  begin
    FakeReset;
    FakeScenario.Pages := 5;
    FakeScenario.HasFeeder := True;
    FakeScenario.UnknownCount := Mech = 1;
    S := DefSettings;
    if Mech = 1 then S.Xfer := axMemory;
    S.UseFeeder := True;
    R := RunTwain(S, False);
    try
      Check(not R.Raised and (R.Outcome = aoDone), 'feeder: done ' + R.Msg);
      Check(R.Pages.Count = 5, Format('feeder mech %d: five pages (%d)', [Mech, R.Pages.Count]));
      Ok := True;
      for I := 0 to R.Pages.Count - 1 do
        Ok := Ok and PageMatches(R.Pages[I].Raster, I + 1, 'feeder page');
      Check(Ok, 'feeder: every page has its own content');
      Check((R.Pages.Count = 5) and (R.Pages[4].Name = 'Page 5'), 'feeder: page names');
      Check(FakeCaps.Values[IntToHex(CAP_FEEDERENABLED, 4)] = '1', 'feeder: CAP_FEEDERENABLED set');
      Check(FakeCaps.Values[IntToHex(CAP_XFERCOUNT, 4)] = IntToStr($FFFF), 'feeder: CAP_XFERCOUNT -1');
      Check(FakeLastShowUI = 0, 'feeder: no source UI');
      CheckClean('feeder');
    finally
      FreeRun(R);
    end;
  end;
end;

procedure TestTwainCancelFail;
var
  R: TTwainRun;
  S: TAcquireSettings;
  Mech: Integer;
begin
  for Mech := 0 to 1 do
  begin
    FakeReset;
    FakeScenario.Pages := 3;
    FakeScenario.CancelAtPage := 2;
    FakeScenario.FailAfterStrips := 2;
    S := DefSettings;
    if Mech = 1 then S.Xfer := axMemory else S.Xfer := axNative;
    R := RunTwain(S, True);
    try
      Check(not R.Raised and (R.Outcome = aoCancelled), Format('cancel %d: cancelled', [Mech]));
      Check(R.Pages.Count = 1, Format('cancel %d: first page kept', [Mech]));
      CheckClean(Format('cancel %d', [Mech]));
    finally
      FreeRun(R);
    end;

    FakeReset;
    FakeScenario.Pages := 3;
    FakeScenario.FailAtPage := 2;
    FakeScenario.FailAfterStrips := Mech * 2;
    if Mech = 1 then S.Xfer := axMemory else S.Xfer := axNative;
    R := RunTwain(S, True);
    try
      Check(not R.Raised and (R.Outcome = aoFailed), Format('jam %d: failed', [Mech]));
      Check(Pos('jammed', R.Msg) > 0, Format('jam %d: message says jammed: %s', [Mech, R.Msg]));
      Check(R.Pages.Count = 1, Format('jam %d: first page kept', [Mech]));
      CheckClean(Format('jam %d', [Mech]));
    finally
      FreeRun(R);
    end;
  end;
  (* the failure on the first buffer of the first page *)
  FakeReset;
  FakeScenario.FailAtPage := 1;
  S := DefSettings;
  S.Xfer := axMemory;
  R := RunTwain(S, True);
  try
    Check(not R.Raised and (R.Outcome = aoFailed) and (R.Pages.Count = 0), 'jam on first buffer');
    CheckClean('jam on first buffer');
  finally
    FreeRun(R);
  end;
end;

procedure TestTwainErrors;
var
  R: TTwainRun;
  S: TAcquireSettings;
begin
  FakeReset;
  FakeScenario.CloseInsteadOfScan := True;
  R := RunTwain(DefSettings, True);
  try
    Check(not R.Raised and (R.Outcome = aoCancelled) and (R.Pages.Count = 0), 'user closes the source window');
    CheckClean('close request');
  finally
    FreeRun(R);
  end;

  FakeReset;
  FakeScenario.NeverReady := True;
  R := RunTwain(DefSettings, False);
  try
    Check(not R.Raised and (R.Outcome = aoFailed) and (Pos('did not start', R.Msg) > 0),
      'no-UI timeout: ' + R.Msg);
    CheckClean('no-UI timeout');
  finally
    FreeRun(R);
  end;

  FakeReset;
  FakeScenario.NeverReady := True;
  R := RunTwain(DefSettings, True, False, 5);
  try
    Check(not R.Raised and (R.Outcome = aoCancelled), 'program closing while the source UI is open');
    CheckClean('quit');
  finally
    FreeRun(R);
  end;

  FakeReset;
  FakeScenario.OpenFailCC := TWCC_MAXCONNECTIONS;
  R := RunTwain(DefSettings, True);
  try
    Check(R.Raised and (R.Kind = aeBusy) and (Pos('in use', R.Msg) > 0), 'busy source: ' + R.Msg);
    CheckClean('busy');
  finally
    FreeRun(R);
  end;

  FakeReset;
  FakeScenario.OpenBusyRC := True;
  R := RunTwain(DefSettings, True);
  try
    Check(R.Raised and (R.Kind = aeBusy), 'TWRC_BUSY source: ' + R.Msg);
    CheckClean('busy rc');
  finally
    FreeRun(R);
  end;

  FakeReset;
  FakeScenario.SourceCount := 0;
  FakeScenario.DefaultIndex := -1;
  R := RunTwain(DefSettings, True);
  try
    Check(R.Raised and (R.Kind = aeNoDevice), 'no sources: ' + R.Msg);
    CheckClean('no sources');
  finally
    FreeRun(R);
  end;

  FakeReset;
  S := DefSettings;
  S.Api := aaTwain;
  S.DeviceId := 'Scanner That Is Gone';
  R := RunTwain(S, True);
  try
    Check(R.Raised and (R.Kind = aeNoDevice) and (Pos('Scanner That Is Gone', R.Msg) > 0),
      'saved source missing: ' + R.Msg);
    CheckClean('missing source');
  finally
    FreeRun(R);
  end;

  FakeReset;
  S.DeviceId := 'Fake Feeder';
  R := RunTwain(S, True);
  try
    Check(not R.Raised and (R.Outcome = aoDone), 'saved source by name');
    CheckClean('named source');
  finally
    FreeRun(R);
  end;

  FakeReset;
  FakeScenario.Online := False;
  R := RunTwain(DefSettings, True);
  try
    Check(R.Raised and (R.Kind = aeNoDevice) and (Pos('switched off', R.Msg) > 0), 'offline: ' + R.Msg);
    CheckClean('offline');
  finally
    FreeRun(R);
  end;

  FakeReset;
  FakeScenario.EnableFailCC := TWCC_CHECKDEVICEONLINE;
  R := RunTwain(DefSettings, True);
  try
    Check(R.Raised and (R.Kind = aeNoDevice), 'enable fails offline: ' + R.Msg);
    CheckClean('enable fails');
  finally
    FreeRun(R);
  end;

  FakeReset;
  FakeScenario.EnableFailCC := TWCC_BUMMER;
  R := RunTwain(DefSettings, True);
  try
    Check(R.Raised and (R.Kind = aeFailed) and (Pos('general failure', R.Msg) > 0), 'enable fails: ' + R.Msg);
    CheckClean('enable bummer');
  finally
    FreeRun(R);
  end;

  (* feeder asked for on a flatbed-only source *)
  FakeReset;
  S := DefSettings;
  S.UseFeeder := True;
  R := RunTwain(S, False);
  try
    Check(R.Raised and (Pos('no document feeder', R.Msg) > 0), 'no feeder: ' + R.Msg);
    CheckClean('no feeder');
  finally
    FreeRun(R);
  end;

  FakeReset;
  FakeScenario.HasFeeder := True;
  FakeScenario.FeederLoaded := False;
  R := RunTwain(S, False);
  try
    Check(R.Raised and (Pos('feeder is empty', R.Msg) > 0), 'feeder empty: ' + R.Msg);
    CheckClean('feeder empty');
  finally
    FreeRun(R);
  end;
end;

procedure TestTwainNegotiation;
var
  R: TTwainRun;
  S: TAcquireSettings;
  F: TW_FIX32;
begin
  FakeReset;
  S := DefSettings;
  S.DPI := 300;
  S.Color := acGray;
  S.AreaLeft := 0.5;
  S.AreaTop := 1;
  S.AreaWidth := 4;
  S.AreaHeight := 2.25;
  R := RunTwain(S, False);
  try
    Check(not R.Raised and (R.Outcome = aoDone), 'no-UI settings: done');
    Check(FakeLastShowUI = 0, 'no-UI: ShowUI false');
    Check(FakeCaps.Values[IntToHex(ICAP_PIXELTYPE, 4)] = IntToStr(TWPT_GRAY), 'no-UI: grey pixel type');
    Check(FakeCaps.Values[IntToHex(ICAP_XRESOLUTION, 4)] = IntToStr(Fix32ToCard(FloatToFix32(300))),
      'no-UI: resolution as FIX32');
    Check(FakeCaps.Values[IntToHex(ICAP_UNITS, 4)] = IntToStr(TWUN_INCHES), 'no-UI: inches');
    Check(FakeCaps.Values[IntToHex(CAP_FEEDERENABLED, 4)] = '0', 'no-UI: flatbed');
    Check(FakeFrameSet, 'no-UI: frame set');
    F := FakeFrame.Right;
    Check(Abs(Fix32ToFloat(F) - 4.5) < 0.001, 'no-UI: frame right = left + width');
    Check(Abs(Fix32ToFloat(FakeFrame.Bottom) - 3.25) < 0.001, 'no-UI: frame bottom');
    Check(Abs(Fix32ToFloat(FakeFrame.Left) - 0.5) < 0.001, 'no-UI: frame left');
    CheckClean('negotiation');
  finally
    FreeRun(R);
  end;

  (* with its own UI the image settings are left to the source *)
  FakeReset;
  R := RunTwain(S, True);
  try
    Check(FakeCaps.IndexOfName(IntToHex(ICAP_PIXELTYPE, 4)) < 0, 'UI: pixel type left alone');
    Check(not FakeFrameSet, 'UI: frame left alone');
  finally
    FreeRun(R);
  end;

  (* the source cannot hide its UI *)
  FakeReset;
  FakeScenario.UIControllable := False;
  R := RunTwain(DefSettings, False);
  try
    Check(not R.Raised and (R.Outcome = aoDone) and (Pos('own window', R.Msg) > 0),
      'UI not controllable: ' + R.Msg);
    Check(FakeLastShowUI = 1, 'UI not controllable: enabled with UI');
    CheckClean('ui not controllable');
  finally
    FreeRun(R);
  end;

  (* memory asked for, the source only does native *)
  FakeReset;
  FakeScenario.SupportsMemory := False;
  S := DefSettings;
  S.Xfer := axMemory;
  R := RunTwain(S, True);
  try
    Check(not R.Raised and (R.Outcome = aoDone) and (R.Mech = TWSX_NATIVE), 'memory refused: native used');
    CheckClean('memory refused');
  finally
    FreeRun(R);
  end;

  (* auto, native refused *)
  FakeReset;
  FakeScenario.SupportsNative := False;
  FakeScenario.PixelType := TWPT_RGB;
  S.Xfer := axAuto;
  R := RunTwain(S, True);
  try
    Check(not R.Raised and (R.Outcome = aoDone) and (R.Mech = TWSX_MEMORY), 'native refused: memory used');
    if R.Pages.Count = 1 then Check(PageMatches(R.Pages[0].Raster, 1, 'fallback'), 'fallback pixels');
    CheckClean('native refused');
  finally
    FreeRun(R);
  end;

  (* MSG_SET refused: the current value is read *)
  FakeReset;
  FakeScenario.RefuseXferMechSet := True;
  R := RunTwain(S, True);
  try
    Check(not R.Raised and (R.Outcome = aoDone) and (R.Mech = TWSX_NATIVE), 'XFERMECH set refused');
    CheckClean('xfermech refused');
  finally
    FreeRun(R);
  end;

  (* events that are not for the source reach the application *)
  FakeReset;
  FakeScenario.EventDelay := 4;
  R := RunTwain(DefSettings, True);
  try
    Check(not R.Raised and (R.Outcome = aoDone), 'event delay: done');
    Check(R.Pump.Dispatched >= 4, 'event delay: other messages dispatched');
    CheckClean('event delay');
  finally
    FreeRun(R);
  end;
end;

procedure TestTwain2;
var
  R: TTwainRun;
  S: TAcquireSettings;
begin
  (* DSM 2: memory functions from DAT_ENTRYPOINT (no fallback given) *)
  FakeReset;
  FakeScenario.DSM2 := True;
  R := RunTwain(DefSettings, True, True);
  try
    Check(not R.Raised and (R.Outcome = aoDone) and (R.Pages.Count = 1), 'DSM2 entry point memory: ' + R.Msg);
    CheckClean('dsm2');
  finally
    FreeRun(R);
  end;
  (* legacy DSM without fallback memory: a clean refusal *)
  FakeReset;
  R := RunTwain(DefSettings, True, True);
  try
    Check(R.Raised and (R.Kind = aeNotAvailable), 'no memory functions: refused');
    CheckClean('no memory');
  finally
    FreeRun(R);
  end;
  (* TWAIN 2 source with callback, several pages *)
  FakeReset;
  FakeScenario.DSM2 := True;
  FakeScenario.DS2Callback := True;
  FakeScenario.Pages := 3;
  S := DefSettings;
  S.Xfer := axMemory;
  R := RunTwain(S, True);
  try
    Check(not R.Raised and (R.Outcome = aoDone) and (R.Pages.Count = 3), 'callback: three pages');
    Check(FakeCallbacksMade = 1, Format('the event came through the callback (%d)', [FakeCallbacksMade]));
    CheckClean('callback');
  finally
    FreeRun(R);
  end;
end;

(* ---------- WIA with a mock backend ---------- *)

type
  TMockWia = class(TWiaBackend)
  public
    IsAvailable: Boolean;
    Devs: TWiaDeviceArray;
    HasFeeder: Boolean;
    FeederPages: Integer;          (* pages in the feeder *)
    ChooseCancels: Boolean;
    ChosenDevice: Integer;
    DialogItems: TWiaIdArray;
    DialogCancels: Boolean;
    FailAtTransfer: Integer;       (* 1-based transfer number, 0 = never *)
    FailCode: Cardinal;
    Transfers: Integer;
    ChooserCalls: Integer;
    Props: TStringList;
    Files: TStringList;
    ProgressShown: Boolean;
    constructor Create;
    destructor Destroy; override;
    function Available(out Reason: string): Boolean; override;
    function Devices: TWiaDeviceArray; override;
    function ChooseDevice(Kind: TWiaDeviceKind; out Id: string): Boolean; override;
    function ChooseScanItems(const DeviceId: string; out ItemIds: TWiaIdArray): Boolean; override;
    function ScanItem(const DeviceId: string; Feeder: Boolean): string; override;
    function IsFeederItem(const DeviceId, ItemId: string): Boolean; override;
    function SetProperty(const DeviceId, ItemId: string; PropId, Value: Integer): Boolean; override;
    function Children(const DeviceId, ItemId: string): TWiaItemArray; override;
    function Transfer(const DeviceId, ItemId, FormatId: string; ShowProgress: Boolean): TWiaTransfer; override;
  end;

constructor TMockWia.Create;
begin
  inherited Create;
  IsAvailable := True;
  Props := TStringList.Create;
  Files := TStringList.Create;
  SetLength(Devs, 1);
  Devs[0].Id := '{dev-scan}\0001';
  Devs[0].Name := 'Mock Scanner';
  Devs[0].Kind := wdScanner;
end;

destructor TMockWia.Destroy;
begin
  Props.Free;
  Files.Free;
  inherited;
end;

function TMockWia.Available(out Reason: string): Boolean;
begin
  Result := IsAvailable;
  if not Result then Reason := 'Windows Image Acquisition (WIA) is not available on this computer.';
end;

function TMockWia.Devices: TWiaDeviceArray;
begin
  Result := Devs;
end;

function TMockWia.ChooseDevice(Kind: TWiaDeviceKind; out Id: string): Boolean;
begin
  Inc(ChooserCalls);
  Result := not ChooseCancels;
  if Result then Id := Devs[ChosenDevice].Id;
end;

function TMockWia.ChooseScanItems(const DeviceId: string; out ItemIds: TWiaIdArray): Boolean;
begin
  Result := not DialogCancels;
  ItemIds := DialogItems;
end;

function TMockWia.ScanItem(const DeviceId: string; Feeder: Boolean): string;
begin
  if Feeder then
  begin
    if HasFeeder then Result := 'feeder' else Result := '';
  end
  else
    Result := 'flatbed';
end;

function TMockWia.IsFeederItem(const DeviceId, ItemId: string): Boolean;
begin
  Result := ItemId = 'feeder';
end;

function TMockWia.SetProperty(const DeviceId, ItemId: string; PropId, Value: Integer): Boolean;
begin
  Props.Values[ItemId + ':' + IntToStr(PropId)] := IntToStr(Value);
  Result := PropId <> WIA_IPS_XPOS + 1000;
end;

function MkItem(const Id, Name: string; Folder, Image: Boolean): TWiaItem;
begin
  Result.Id := Id;
  Result.Name := Name;
  Result.Path := '';
  Result.IsFolder := Folder;
  Result.IsImage := Image;
  Result.Size := 1000;
end;

function TMockWia.Children(const DeviceId, ItemId: string): TWiaItemArray;
begin
  Result := nil;
  if ItemId = '' then
  begin
    SetLength(Result, 2);
    Result[0] := MkItem('dcim', 'DCIM', True, False);
    Result[1] := MkItem('top.jpg', 'TOP.JPG', False, True);
  end
  else if ItemId = 'dcim' then
  begin
    SetLength(Result, 3);
    Result[0] := MkItem('100cam', '100CAM', True, False);
    Result[1] := MkItem('empty', 'EMPTY', True, False);
    Result[2] := MkItem('clip.mov', 'CLIP.MOV', False, False);
  end
  else if ItemId = '100cam' then
  begin
    SetLength(Result, 2);
    Result[0] := MkItem('img1', 'IMG_0001.JPG', False, True);
    Result[1] := MkItem('img2', 'IMG_0002.JPG', False, True);
  end;
end;

function TMockWia.Transfer(const DeviceId, ItemId, FormatId: string; ShowProgress: Boolean): TWiaTransfer;
var
  R: TRaster;
  FS: TFileStream;
  DPI, X, Y: Integer;
begin
  Inc(Transfers);
  if ShowProgress then ProgressShown := True;
  if (FailAtTransfer > 0) and (Transfers = FailAtTransfer) then
    raise EWiaError.CreateCode(FailCode, 'mock failure');
  if (ItemId = 'feeder') and (Transfers > FeederPages) then
    raise EWiaError.CreateCode(WIA_ERROR_PAPER_EMPTY, 'empty');
  if ItemId = 'img2' then raise EWiaError.CreateCode(WIA_ERROR_ITEM_DELETED, 'gone');
  DPI := StrToIntDef(Props.Values[ItemId + ':' + IntToStr(WIA_IPS_XRES)], 0);
  R := TRaster.Create(8 + Transfers, 6);
  try
    for Y := 0 to R.Height - 1 do
      for X := 0 to R.Width - 1 do
        R[X, Y] := MakePixel(Byte(X * 20 + Transfers), Byte(Y * 30), 77);
    Result.FileName := WorkDir + Format('wia_%d.bmp', [Transfers]);
    FS := TFileStream.Create(Result.FileName, fmCreate);
    try
      WriteBMP(R, FS, 72);
    finally
      FS.Free;
    end;
  finally
    R.Free;
  end;
  Files.Add(Result.FileName);
  Result.DPI := DPI;
end;

function LoadBmpFile(const FileName: string; out DPI: Integer): TRaster;
var
  FS: TFileStream;
begin
  FS := TFileStream.Create(FileName, fmOpenRead or fmShareDenyWrite);
  try
    Result := ReadBMP(FS, DPI);
  finally
    FS.Free;
  end;
end;

function NoFilesLeft(M: TMockWia): Boolean;
var
  I: Integer;
begin
  Result := True;
  for I := 0 to M.Files.Count - 1 do
    if FileExists(M.Files[I]) then Result := False;
end;

procedure TestWia;
var
  M: TMockWia;
  A: TWiaAcquirer;
  P: TAcquiredPages;
  S: TAcquireSettings;
  O: TAcquireOutcome;
  Msg: string;
  Raised: Boolean;
  Kind: TAcquireErrorKind;
  Items: TWiaItemArray;

  procedure Fresh;
  begin
    A.Free;
    M.Free;
    P.Clear;
    M := TMockWia.Create;
    A := TWiaAcquirer.Create(M, LoadBmpFile);
    S := DefSettings;
    Raised := False;
    Msg := '';
  end;

  procedure Run(ShowUI: Boolean);
  begin
    Raised := False;
    O := aoFailed;
    try
      O := A.Scan(S, ShowUI, P, Msg);
    except
      on E: EAcquireError do
      begin
        Raised := True;
        Kind := E.Kind;
        Msg := E.Message;
      end;
    end;
  end;

begin
  M := nil;
  A := nil;
  P := TAcquiredPages.Create;
  try
    Fresh;
    M.IsAvailable := False;
    Run(True);
    Check(Raised and (Kind = aeNotAvailable) and (Pos('not available', Msg) > 0), 'wia: not available');

    Fresh;
    SetLength(M.Devs, 0);
    Run(True);
    Check(Raised and (Kind = aeNoDevice) and (Pos('No WIA scanner', Msg) > 0), 'wia: no device');

    (* no dialog: settings become properties *)
    Fresh;
    S.DPI := 200;
    S.Color := acGray;
    S.AreaLeft := 1;
    S.AreaTop := 0.5;
    S.AreaWidth := 2;
    S.AreaHeight := 3;
    Run(False);
    Check(not Raised and (O = aoDone) and (P.Count = 1), 'wia no-UI: one page ' + Msg);
    Check(M.Props.Values['flatbed:' + IntToStr(WIA_IPS_CUR_INTENT)] = '2', 'wia no-UI: grey intent');
    Check(M.Props.Values['flatbed:' + IntToStr(WIA_IPS_XRES)] = '200', 'wia no-UI: x resolution');
    Check(M.Props.Values['flatbed:' + IntToStr(WIA_IPS_YRES)] = '200', 'wia no-UI: y resolution');
    Check(M.Props.Values['flatbed:' + IntToStr(WIA_IPS_XPOS)] = '200', 'wia no-UI: area x in pixels');
    Check(M.Props.Values['flatbed:' + IntToStr(WIA_IPS_YPOS)] = '100', 'wia no-UI: area y');
    Check(M.Props.Values['flatbed:' + IntToStr(WIA_IPS_XEXTENT)] = '400', 'wia no-UI: area width');
    Check(M.Props.Values['flatbed:' + IntToStr(WIA_IPS_YEXTENT)] = '600', 'wia no-UI: area height');
    Check((P.Count = 1) and (P[0].DPI = 200), 'wia no-UI: page DPI from the scan');
    Check((P.Count = 1) and SamePx(P[0].Raster[3, 2], MakePixel(61, 60, 77)), 'wia no-UI: pixels loaded');
    Check(not M.ProgressShown, 'wia no-UI: no progress window');
    Check(NoFilesLeft(M), 'wia: temporary files deleted');
    Check((S.Api = aaWia) and (S.DeviceId = '{dev-scan}\0001') and (S.DeviceName = 'Mock Scanner'),
      'wia: device remembered in the settings');

    (* feeder: three pages, then empty *)
    Fresh;
    M.HasFeeder := True;
    M.FeederPages := 3;
    S.UseFeeder := True;
    Run(False);
    Check(not Raised and (O = aoDone) and (P.Count = 3), Format('wia feeder: three pages (%d) %s', [P.Count, Msg]));
    Check(M.Props.Values[':' + IntToStr(WIA_DPS_DOCUMENT_HANDLING_SELECT)] = '1', 'wia feeder: feeder selected');
    Check((P.Count = 3) and (P[2].Raster.Width = 11), 'wia feeder: third page is the third transfer');

    Fresh;
    M.HasFeeder := True;
    M.FeederPages := 0;
    S.UseFeeder := True;
    Run(False);
    Check(Raised and (Pos('feeder is empty', Msg) > 0), 'wia feeder empty: ' + Msg);

    Fresh;
    S.UseFeeder := True;
    Run(False);
    Check(Raised and (Pos('no document feeder', Msg) > 0), 'wia no feeder: ' + Msg);

    (* WIA's dialog *)
    Fresh;
    M.DialogCancels := True;
    Run(True);
    Check(not Raised and (O = aoCancelled) and (P.Count = 0), 'wia dialog cancelled');

    Fresh;
    SetLength(M.DialogItems, 1);
    M.DialogItems[0] := 'flatbed';
    Run(True);
    Check(not Raised and (O = aoDone) and (P.Count = 1) and M.ProgressShown, 'wia dialog: flatbed page');
    Check((P.Count = 1) and (P[0].DPI = 72), 'wia dialog: DPI from the file');

    Fresh;
    SetLength(M.DialogItems, 1);
    M.DialogItems[0] := 'feeder';
    M.FeederPages := 2;
    Run(True);
    Check(not Raised and (O = aoDone) and (P.Count = 2), 'wia dialog: feeder pages');

    (* errors *)
    Fresh;
    SetLength(M.DialogItems, 1);
    M.DialogItems[0] := 'flatbed';
    M.FailAtTransfer := 1;
    M.FailCode := WIA_ERROR_BUSY;
    Run(True);
    Check(Raised and (Kind = aeBusy) and (Pos('busy', Msg) > 0), 'wia busy: ' + Msg);

    Fresh;
    M.FailAtTransfer := 1;
    M.FailCode := WIA_ERROR_OFFLINE;
    Run(False);
    Check(Raised and (Kind = aeNoDevice) and (Pos('switched off', Msg) > 0), 'wia offline: ' + Msg);

    Fresh;
    M.HasFeeder := True;
    M.FeederPages := 5;
    S.UseFeeder := True;
    M.FailAtTransfer := 2;
    M.FailCode := WIA_ERROR_PAPER_JAM;
    Run(False);
    Check(not Raised and (O = aoFailed) and (P.Count = 1) and (Pos('jammed', Msg) > 0), 'wia jam: ' + Msg);

    Fresh;
    M.FailAtTransfer := 1;
    M.FailCode := WIA_ERROR_USER_CANCELLED;
    Run(False);
    Check(not Raised and (O = aoCancelled), 'wia transfer cancelled');

    (* several devices: the saved one, else the chooser *)
    Fresh;
    SetLength(M.Devs, 2);
    M.Devs[1].Id := '{dev-scan}\0002';
    M.Devs[1].Name := 'Second Scanner';
    M.Devs[1].Kind := wdScanner;
    S.Api := aaWia;
    S.DeviceId := '{dev-scan}\0002';
    SetLength(M.DialogItems, 1);
    M.DialogItems[0] := 'flatbed';
    Run(True);
    Check(not Raised and (M.ChooserCalls = 0) and (S.DeviceName = 'Second Scanner'), 'wia: saved device used');
    S.DeviceId := 'gone';
    M.ChooseCancels := True;
    Run(True);
    Check(Raised and (Kind = aeCancelled) and (M.ChooserCalls = 1), 'wia: chooser cancelled');
    M.ChooseCancels := False;
    M.ChosenDevice := 1;
    P.Clear;
    Run(True);
    Check(not Raised and (S.DeviceId = '{dev-scan}\0002'), 'wia: chooser picks a device');
    P.Clear;
    S.DeviceId := 'gone';
    Run(False);
    Check(not Raised and (S.DeviceId = '{dev-scan}\0001'), 'wia: without a dialog the first scanner');

    (* camera *)
    Fresh;
    M.Devs[0].Kind := wdCamera;
    Items := A.CameraImages(M.Devs[0].Id);
    Check(Length(Items) = 3, 'wia camera: three pictures found');
    if Length(Items) = 3 then
    begin
      Check((Items[0].Name = 'IMG_0001.JPG') and (Items[0].Path = 'DCIM/100CAM'), 'wia camera: folder path');
      Check((Items[2].Name = 'TOP.JPG') and (Items[2].Path = ''), 'wia camera: root picture');
    end;
    O := A.ImportItems(M.Devs[0].Id, Items, P, Msg);
    Check((O = aoDone) and (P.Count = 2), 'wia camera: two imported');
    Check(Pos('1 of 3', Msg) > 0, 'wia camera: the failed picture is named: ' + Msg);
    Check((P.Count = 2) and (P[0].Name = 'IMG_0001'), 'wia camera: page named after the file');
    Check(NoFilesLeft(M), 'wia camera: temporary files deleted');
    S := DefSettings;
    Raised := False;
    try
      A.ResolveDevice(S, wdScanner, True);
    except
      on E: EAcquireError do Raised := E.Kind = aeNoDevice;
    end;
    Check(Raised, 'wia: a camera is not offered as a scanner');
    Check(A.ResolveDevice(S, wdCamera, True) = M.Devs[0].Id, 'wia: camera found for import');

    Fresh;
    M.FailAtTransfer := 1;
    M.FailCode := WIA_ERROR_USER_CANCELLED;
    SetLength(Items, 1);
    Items[0] := MkItem('img1', 'IMG_0001.JPG', False, True);
    O := A.ImportItems(M.Devs[0].Id, Items, P, Msg);
    Check((O = aoCancelled) and (P.Count = 0), 'wia camera: import cancelled');

    Check(Pos('not installed', WiaErrorText(HRESULT_CO_E_CLASSSTRING)) > 0, 'wia: class missing text');
    Check(WiaErrorKind(HRESULT_REGDB_E_CLASSNOTREG) = aeNotAvailable, 'wia: class not registered kind');
    Check(Pos('0x80211234', LowerCase(WiaErrorText($80211234))) > 0, 'wia: unknown code shown');
  finally
    A.Free;
    M.Free;
    P.Free;
  end;
end;

(* ---------- settings and documents ---------- *)

procedure TestSettings;
var
  S, T: TAcquireSettings;
  L: TStringList;
  X, Y, W, H: Integer;
begin
  DefaultAcquireSettings(S);
  S.Api := aaTwain;
  S.DeviceId := 'Fake=Flatbed';
  S.DeviceName := 'Fake Flatbed';
  S.DPI := 600;
  S.Color := acBW;
  S.AreaLeft := 0.25;
  S.AreaTop := 1.5;
  S.AreaWidth := 3.125;
  S.AreaHeight := 4;
  S.UseFeeder := True;
  S.PagesAs := apObjects;
  S.Xfer := axMemory;
  L := TStringList.Create;
  try
    AcquireSettingsToStrings(S, L);
    DefaultAcquireSettings(T);
    AcquireSettingsFromStrings(T, L);
    Check((T.Api = aaTwain) and (T.DeviceName = 'Fake Flatbed') and (T.DPI = 600) and (T.Color = acBW) and
      (Abs(T.AreaWidth - 3.125) < 1e-9) and (Abs(T.AreaTop - 1.5) < 1e-9) and T.UseFeeder and
      (T.PagesAs = apObjects) and (T.Xfer = axMemory), 'settings round trip');
    L.Clear;
    L.Add('DPI=999999');
    L.Add('Color=77');
    L.Add('AreaWidth=-3');
    L.Add('Api=junk');
    DefaultAcquireSettings(T);
    AcquireSettingsFromStrings(T, L);
    Check((T.DPI = 4800) and (T.Color = acColor) and (T.AreaWidth = 0) and (T.Api = aaNone),
      'settings: bad values are clamped');
  finally
    L.Free;
  end;
  Check(AcquireAreaPixels(S, X, Y, W, H) and (X = 150) and (Y = 900) and (W = 1875) and (H = 2400),
    'settings: area in pixels');
  S.AreaWidth := 0;
  Check(not AcquireAreaPixels(S, X, Y, W, H), 'settings: no area = whole bed');
end;

procedure TestDocuments;
var
  P: TAcquiredPages;
  R: TRaster;
  Docs: TImgDocumentArray;
  D: TImgDocument;
  I: Integer;
begin
  P := TAcquiredPages.Create;
  try
    R := TRaster.Create(10, 5, MakePixel(10, 20, 30));
    R[0, 0] := clTransparentPx;
    P.Add(R, 300, 'Page 1');
    P.Add(TRaster.Create(4, 12, MakePixel(1, 2, 3)), 0, '');
    Docs := PagesToDocuments(P);
    try
      Check((Length(Docs) = 2) and (P.Count = 0), 'pages to documents');
      Check((Docs[0].Width = 10) and (Docs[0].Height = 5) and (Docs[0].DPI = 300), 'document keeps size and DPI');
      Check(SamePx(Docs[0][0].Raster[0, 0], clWhitePx), 'transparent scan pixel over white');
      Check(SamePx(Docs[0][0].Raster[1, 1], MakePixel(10, 20, 30)), 'document pixels');
      Check(Docs[1].DPI = 96, 'unknown DPI keeps the default');
    finally
      for I := 0 to High(Docs) do Docs[I].Free;
    end;

    P.Add(TRaster.Create(10, 5, MakePixel(10, 20, 30)), 150, 'Page 1');
    P.Add(TRaster.Create(4, 12, MakePixel(1, 2, 3)), 150, '');
    D := PagesToObjectDocument(P);
    try
      Check((D.Width = 10) and (D.Height = 12) and (D.Count = 3) and (D.DPI = 150), 'pages as objects');
      Check((D[1].Name = 'Page 1') and (D[2].Name = 'Page 2'), 'page objects named');
      Check(P.Count = 0, 'pages moved');
      P.Add(TRaster.Create(3, 3, MakePixel(9, 9, 9)), 0, 'Scan');
      Check((AddPagesToDocument(D, P) = 1) and (D.Count = 4) and (D[3].Name = 'Scan'), 'pages into an open document');
    finally
      D.Free;
    end;
    try
      PagesToObjectDocument(P).Free;
      Check(False, 'no pages raises');
    except
      on E: EAcquireError do Check(True, 'no pages raises');
    end;
  finally
    P.Free;
  end;
end;

begin
  WorkDir := IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0))) + 'acquire_work' + PathDelim;
  if ParamCount > 0 then WorkDir := IncludeTrailingPathDelimiter(ParamStr(1));
  ForceDirectories(WorkDir);
  TestLayout;
  TestFix32;
  TestDibs;
  TestStrips;
  TestTwainList;
  TestTwainNative;
  TestTwainMemory;
  TestTwainPages;
  TestTwainCancelFail;
  TestTwainErrors;
  TestTwainNegotiation;
  TestTwain2;
  TestWia;
  TestSettings;
  TestDocuments;
  WriteLn(Format('TestAcquire: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
