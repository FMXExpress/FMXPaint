unit ImgHeif;

(*
  FMXPaint - HEIF / ISOBMFF container reader and writer (codec agnostic).

  Written from the public descriptions of ISO/IEC 14496-12 (ISOBMFF),
  ISO/IEC 23008-12 (HEIF), MIAF and the AVIF specification. Used by
  ImgAvif for AVIF (AV1 items); it also recognises HEVC (HEIC) items.

  Reading (THeifFile.LoadFromBytes)
  - ftyp (major + compatible brands), meta (hdlr, pitm, iloc v0..2 with
    offset/length/base_offset/index sizes 0/4/8, construction_method 0
    (file offset) and 1 (idat), multiple extents, extent_length 0 = to the
    end), iinf (infe v0..3), iref (v0 16-bit and v1 32-bit ids, any
    reference type: auxl, dimg, thmb, cdsc, prem, ...), iprp/ipco/ipma
    (essential flag, 1- and 2-byte property indices), idat, mdat
    (32- and 64-bit sizes, size 0 = to end of file).
  - Properties parsed: ispe, pixi, av1C, hvcC (kept as raw payload), colr
    (nclx and rICC/prof ICC), auxC, irot, imir, clap, pasp. Anything else
    (a1lx, lsel, a1op, clli, mdcv, ...) is kept as a raw property and
    ignored by the AVIF layer.
  - moov/trak (for image sequences, 'avis'): tkhd, tref, mdia/hdlr,
    minf/stbl/stsd (first sample entry and its av1C / hvcC / colr),
    stsz, stco / co64, stsc: enough to locate the first sample of each
    track.
  - Every read is bounds checked; corrupt input raises EImgFormat only.

  Writing (THeifWriter)
  - ftyp, meta (hdlr 'pict', pitm, iloc v0 with 32-bit offsets/lengths,
    iinf/infe v2, iref v0, iprp/ipco/ipma with property de-duplication),
    then one mdat holding the item payloads.

  Compiles with Free Pascal ({$MODE DELPHI}) and Delphi 11+.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, ImgGif;

const
  (* FourCCs are stored as big-endian Cardinals: 'av01' = $61763031 *)
  FCC_ftyp = $66747970;
  FCC_meta = $6D657461;
  FCC_hdlr = $68646C72;
  FCC_pitm = $7069746D;
  FCC_iloc = $696C6F63;
  FCC_iinf = $69696E66;
  FCC_infe = $696E6665;
  FCC_iref = $69726566;
  FCC_iprp = $69707270;
  FCC_ipco = $6970636F;
  FCC_ipma = $69706D61;
  FCC_idat = $69646174;
  FCC_mdat = $6D646174;
  FCC_moov = $6D6F6F76;
  FCC_trak = $7472616B;
  FCC_tkhd = $746B6864;
  FCC_tref = $74726566;
  FCC_mdia = $6D646961;
  FCC_minf = $6D696E66;
  FCC_stbl = $7374626C;
  FCC_stsd = $73747364;
  FCC_stsz = $7374737A;
  FCC_stco = $7374636F;
  FCC_co64 = $636F3634;
  FCC_stsc = $73747363;
  FCC_uuid = $75756964;
  FCC_pict = $70696374;
  FCC_vide = $76696465;
  FCC_auxv = $61757876;
  (* item types *)
  FCC_av01 = $61763031;
  FCC_grid = $67726964;
  FCC_hvc1 = $68766331;
  FCC_hev1 = $68657631;
  FCC_mime = $6D696D65;
  FCC_Exif = $45786966;
  (* properties *)
  FCC_ispe = $69737065;
  FCC_pixi = $70697869;
  FCC_av1C = $61763143;
  FCC_hvcC = $68766343;
  FCC_colr = $636F6C72;
  FCC_auxC = $61757843;
  FCC_irot = $69726F74;
  FCC_imir = $696D6972;
  FCC_clap = $636C6170;
  FCC_pasp = $70617370;
  FCC_a1lx = $61316C78;
  FCC_lsel = $6C73656C;
  FCC_a1op = $61316F70;
  FCC_nclx = $6E636C78;
  FCC_rICC = $72494343;
  FCC_prof = $70726F66;
  (* references *)
  FCC_auxl = $6175786C;
  FCC_dimg = $64696D67;
  FCC_thmb = $74686D62;
  FCC_cdsc = $63647363;
  FCC_prem = $7072656D;
  (* brands *)
  FCC_avif = $61766966;
  FCC_avis = $61766973;
  FCC_mif1 = $6D696631;
  FCC_msf1 = $6D736631;
  FCC_miaf = $6D696166;
  FCC_heic = $68656963;
  FCC_heix = $68656978;
  FCC_heim = $6865696D;
  FCC_heis = $68656973;
  FCC_hevc = $68657663;
  FCC_hevx = $68657678;

type
  TCardinalArray = array of Cardinal;

  THeifPropKind = (hpkOther, hpkIspe, hpkPixi, hpkAv1C, hpkHvcC, hpkColrNclx, hpkColrIcc,
    hpkAuxC, hpkIrot, hpkImir, hpkClap, hpkPasp);

  THeifProperty = record
    BoxType: Cardinal;
    Kind: THeifPropKind;
    Payload: TBytes;            (* box contents after the 8/16-byte header *)
    (* ispe *)
    Width, Height: Cardinal;
    (* pixi *)
    BitsPerChannel: TBytes;
    (* colr nclx *)
    ColourPrimaries, TransferCharacteristics, MatrixCoefficients: Integer;
    FullRange: Boolean;
    (* colr ICC *)
    Icc: TBytes;
    (* auxC *)
    AuxType: string;
    AuxSubtype: TBytes;
    (* irot: angle * 90 degrees anti-clockwise; imir: 0 = top/bottom
       exchanged (vertical flip), 1 = left/right exchanged *)
    Angle, Axis: Integer;
    (* clap: widthN/D, heightN/D, horizOffN/D, vertOffN/D (offsets signed) *)
    ClapWN, ClapWD, ClapHN, ClapHD, ClapHOffN, ClapHOffD, ClapVOffN, ClapVOffD: Integer;
    (* pasp *)
    HSpacing, VSpacing: Cardinal;
  end;
  THeifPropertyArray = array of THeifProperty;

  THeifPropAssoc = record
    PropIndex: Integer;         (* 0-based into THeifFile.Properties *)
    Essential: Boolean;
  end;
  THeifPropAssocArray = array of THeifPropAssoc;

  THeifExtent = record
    Offset, Length: Int64;      (* Length 0 = to the end of the source *)
  end;
  THeifExtentArray = array of THeifExtent;

  THeifItem = record
    Id: Cardinal;
    ItemType: Cardinal;         (* 0 for infe v0/v1 *)
    Name, ContentType: string;
    Hidden: Boolean;
    HasLocation: Boolean;
    ConstructionMethod: Integer;(* 0 = file, 1 = idat, 2 = item *)
    DataRefIndex: Integer;
    BaseOffset: Int64;
    Extents: THeifExtentArray;
    Props: THeifPropAssocArray;
  end;
  THeifItemArray = array of THeifItem;

  THeifRef = record
    RefType: Cardinal;
    FromId: Cardinal;
    ToIds: TCardinalArray;
  end;
  THeifRefArray = array of THeifRef;

  THeifTrack = record
    TrackId: Cardinal;
    HandlerType: Cardinal;
    Width, Height: Integer;     (* tkhd, integer part *)
    RefType: Cardinal;          (* first tref entry type (e.g. auxl), 0 = none *)
    RefTrackIds: TCardinalArray;
    SampleEntryType: Cardinal;  (* av01, hvc1, ... *)
    SampleEntryWidth, SampleEntryHeight: Integer;
    SampleProps: THeifPropertyArray; (* av1C/colr/pasp/auxi... in the sample entry *)
    SampleCount: Integer;
    FirstSampleOffset, FirstSampleSize: Int64; (* -1 if unknown *)
  end;
  THeifTrackArray = array of THeifTrack;

  THeifFile = class
  private
    FData: TBytes;
    procedure ParseTop;
    procedure ParseMeta(P, Lim: Integer);
    procedure ParseIloc(P, Lim: Integer);
    procedure ParseIinf(P, Lim: Integer);
    procedure ParseInfe(P, Lim: Integer);
    procedure ParseIref(P, Lim: Integer);
    procedure ParseIprp(P, Lim: Integer);
    procedure ParseIpma(P, Lim: Integer);
    procedure ParseMoov(P, Lim: Integer);
    procedure ParseTrak(P, Lim: Integer);
    function ItemIndexOrAdd(Id: Cardinal): Integer;
  public
    MajorBrand, MinorVersion: Cardinal;
    CompatibleBrands: TCardinalArray;
    HasFtyp, HasMeta, HasMoov: Boolean;
    HandlerType: Cardinal;
    PrimaryId: Cardinal;
    HasPrimary: Boolean;
    Items: THeifItemArray;
    Properties: THeifPropertyArray;
    Refs: THeifRefArray;
    IdatOfs, IdatLen: Integer;  (* -1 when there is no idat *)
    Tracks: THeifTrackArray;
    procedure LoadFromBytes(const AData: TBytes);
    procedure LoadFromStream(S: TStream);
    property Data: TBytes read FData;
    function HasBrand(Brand: Cardinal): Boolean;
    function FindItem(Id: Cardinal): Integer;      (* index into Items or -1 *)
    function PrimaryIndex: Integer;                (* -1 if none *)
    (* index into Properties of the first property of that type associated
       with item ItemIndex, -1 if none *)
    function ItemProperty(ItemIndex: Integer; BoxType: Cardinal): Integer;
    function ItemPropertyEssential(ItemIndex: Integer; BoxType: Cardinal): Boolean;
    (* the item's payload: the concatenation of its extents *)
    function ItemData(ItemIndex: Integer): TBytes;
    function ItemDataSize(ItemIndex: Integer): Int64;
    (* ids referenced by item FromId with RefType, in file order *)
    function RefsFrom(FromId, RefType: Cardinal): TCardinalArray;
    (* ids of items that reference ToId with RefType *)
    function RefsTo(ToId, RefType: Cardinal): TCardinalArray;
    function TrackSampleData(TrackIndex: Integer): TBytes;
  end;

  (* writer *)
  THeifWItem = record
    Id: Cardinal;
    ItemType: Cardinal;
    Name: string;
    Hidden: Boolean;
    Data: TBytes;
    PropIdx: TCardinalArray;   (* 1-based ipco indices *)
    PropEss: TBytes;           (* 0/1 per PropIdx *)
  end;
  THeifWItemArray = array of THeifWItem;

  THeifWBox = record
    BoxType: Cardinal;
    Payload: TBytes;
  end;
  THeifWBoxArray = array of THeifWBox;

  THeifWriter = class
  private
    FMajor: Cardinal;
    FBrands: TCardinalArray;
    FItems: THeifWItemArray;
    FProps: THeifWBoxArray;
    FRefs: THeifRefArray;
    FPrimary: Cardinal;
    FNextId: Cardinal;
    function ItemIdx(Id: Cardinal): Integer;
    function BuildMeta(MdatPayloadStart: Int64): TBytes;
  public
    constructor Create;
    procedure SetBrands(Major: Cardinal; const Compatible: array of Cardinal);
    function AddItem(ItemType: Cardinal; const Name: string; const Data: TBytes;
      Hidden: Boolean = False): Cardinal;
    (* Adds (or reuses an identical) property box; returns its 1-based index *)
    function AddProperty(BoxType: Cardinal; const Payload: TBytes): Integer;
    procedure Associate(ItemId: Cardinal; PropIndex: Integer; Essential: Boolean);
    procedure AddReference(RefType, FromId: Cardinal; const ToIds: array of Cardinal);
    procedure SetPrimary(Id: Cardinal);
    procedure SaveToStream(S: TStream);
    function SaveToBytes: TBytes;
  end;

(* payload builders for THeifWriter.AddProperty *)
function HeifIspePayload(W, H: Cardinal): TBytes;
function HeifPixiPayload(const Bits: array of Integer): TBytes;
function HeifColrNclxPayload(Primaries, Transfer, Matrix: Integer; FullRange: Boolean): TBytes;
function HeifColrIccPayload(const Icc: TBytes): TBytes;
function HeifAuxCPayload(const AuxType: string): TBytes;
function HeifIrotPayload(Angle: Integer): TBytes;
function HeifImirPayload(Axis: Integer): TBytes;
function HeifClapPayload(WN, WD, HN, HD, HOffN, HOffD, VOffN, VOffD: Integer): TBytes;
function HeifGridPayload(Rows, Cols: Integer; OutW, OutH: Cardinal): TBytes;

(* item type of the primary item ('av01', 'hvc1', 'grid', ...), '' when the
   stream is not a HEIF file with a primary item. Restores S.Position and
   never raises. *)
function HeifPrimaryItemType(S: TStream): string;
(* for a 'grid' primary item: the type of its first tile, else the same as
   HeifPrimaryItemType *)
function HeifPrimaryCodedItemType(S: TStream): string;

(* parses an ImageGrid item payload *)
function HeifParseGrid(const D: TBytes; out Rows, Cols: Integer; out OutW, OutH: Cardinal): Boolean;

function FourCCToStr(V: Cardinal): string;
function StrToFourCC(const S: string): Cardinal;
(* reads the ftyp box from the first bytes of a file; False if absent *)
function HeifReadFtyp(const Header: TBytes; out Major: Cardinal; out Brands: TCardinalArray): Boolean;

const
  AuxTypeAlphaAvif = 'urn:mpeg:mpegB:cicp:systems:auxiliary:alpha';
  AuxTypeAlphaHevc = 'urn:mpeg:hevc:2015:auxid:1';

implementation

const
  MaxItems = 65536 * 4;
  MaxExtents = 65536;
  MaxProps = 65536;

procedure Fail(const Msg: string);
begin
  raise EImgFormat.Create('HEIF: ' + Msg);
end;

function FourCCToStr(V: Cardinal): string;
var
  I: Integer;
  C: Cardinal;
begin
  Result := '';
  for I := 3 downto 0 do
  begin
    C := (V shr (I * 8)) and $FF;
    if (C >= 32) and (C < 127) then
      Result := Result + Char(C)
    else
      Result := Result + '?';
  end;
end;

function StrToFourCC(const S: string): Cardinal;
var
  I: Integer;
begin
  Result := 0;
  for I := 1 to 4 do
    if I <= Length(S) then
      Result := (Result shl 8) or (Ord(S[I]) and $FF)
    else
      Result := (Result shl 8) or $20;
end;

(* ---------------------------------------------------------------------- *)
(* bounded big-endian reader                                              *)
(* ---------------------------------------------------------------------- *)

type
  TRd = record
    D: TBytes;
    P, Lim: Integer;
  end;

procedure RdInit(out R: TRd; const D: TBytes; P, Lim: Integer);
begin
  R.D := D;
  R.P := P;
  R.Lim := Lim;
  if (P < 0) or (Lim > Length(D)) or (P > Lim) then Fail('bad box bounds');
end;

procedure Need(const R: TRd; N: Integer);
begin
  if (N < 0) or (R.Lim - R.P < N) then Fail('truncated box');
end;

function RdU8(var R: TRd): Cardinal;
begin
  Need(R, 1);
  Result := R.D[R.P];
  Inc(R.P);
end;

function RdU16(var R: TRd): Cardinal;
begin
  Need(R, 2);
  Result := (Cardinal(R.D[R.P]) shl 8) or R.D[R.P + 1];
  Inc(R.P, 2);
end;

function RdU32(var R: TRd): Cardinal;
begin
  Need(R, 4);
  Result := (Cardinal(R.D[R.P]) shl 24) or (Cardinal(R.D[R.P + 1]) shl 16) or
    (Cardinal(R.D[R.P + 2]) shl 8) or R.D[R.P + 3];
  Inc(R.P, 4);
end;

function RdU64(var R: TRd): Int64;
var
  Hi, Lo: Cardinal;
begin
  Hi := RdU32(R);
  Lo := RdU32(R);
  if Hi > $7FFFFFFF then Fail('64-bit value out of range');
  Result := (Int64(Hi) shl 32) or Lo;
end;

(* N = 0, 4 or 8 bytes (iloc fields); 2 accepted too *)
function RdN(var R: TRd; N: Integer): Int64;
begin
  case N of
    0: Result := 0;
    2: Result := RdU16(R);
    4: Result := RdU32(R);
    8: Result := RdU64(R);
  else
    begin
      Fail('bad field size');
      Result := 0;
    end;
  end;
end;

function RdCStr(var R: TRd): string;
var
  S: AnsiString;
  Q: Integer;
begin
  Q := R.P;
  while (Q < R.Lim) and (R.D[Q] <> 0) do Inc(Q);
  SetLength(S, Q - R.P);
  if Q > R.P then Move(R.D[R.P], S[1], Q - R.P);
  Result := string(S);
  if Q < R.Lim then R.P := Q + 1 else R.P := Q;
end;

procedure RdSkip(var R: TRd; N: Integer);
begin
  Need(R, N);
  Inc(R.P, N);
end;

function RdBytes(var R: TRd; N: Integer): TBytes;
begin
  Need(R, N);
  SetLength(Result, N);
  if N > 0 then Move(R.D[R.P], Result[0], N);
  Inc(R.P, N);
end;

type
  TBoxHdr = record
    BoxType: Cardinal;
    Start, Body, BoxEnd: Integer;
  end;

(* reads the box header at R.P; on return R.P = start of the next box.
   False when there is no room for another box header. *)
function NextBox(var R: TRd; out H: TBoxHdr): Boolean;
var
  Size: Int64;
  Remain: Integer;
begin
  Result := False;
  Remain := R.Lim - R.P;
  if Remain <= 0 then Exit;
  if Remain < 8 then Fail('truncated box header');
  H.Start := R.P;
  Size := RdU32(R);
  H.BoxType := RdU32(R);
  if Size = 1 then
    Size := RdU64(R)
  else if Size = 0 then
    Size := Int64(R.Lim) - H.Start;
  if H.BoxType = FCC_uuid then RdSkip(R, 16);
  if (Size < R.P - H.Start) or (Size > Int64(R.Lim) - H.Start) then
    Fail('box ''' + FourCCToStr(H.BoxType) + ''' size out of bounds');
  H.Body := R.P;
  H.BoxEnd := H.Start + Integer(Size);
  R.P := H.BoxEnd;
  Result := True;
end;

(* ---------------------------------------------------------------------- *)
(* property parsing                                                       *)
(* ---------------------------------------------------------------------- *)

function ParseProperty(const D: TBytes; const H: TBoxHdr): THeifProperty;
var
  R: TRd;
  N, I: Integer;
  CT: Cardinal;
begin
  Result := Default(THeifProperty);
  Result.BoxType := H.BoxType;
  Result.Kind := hpkOther;
  RdInit(R, D, H.Body, H.BoxEnd);
  Result.Payload := RdBytes(R, H.BoxEnd - H.Body);
  RdInit(R, D, H.Body, H.BoxEnd);
  case H.BoxType of
    FCC_ispe:
      begin
        RdU32(R); (* version, flags *)
        Result.Width := RdU32(R);
        Result.Height := RdU32(R);
        Result.Kind := hpkIspe;
      end;
    FCC_pixi:
      begin
        RdU32(R);
        N := RdU8(R);
        SetLength(Result.BitsPerChannel, N);
        for I := 0 to N - 1 do Result.BitsPerChannel[I] := RdU8(R);
        Result.Kind := hpkPixi;
      end;
    FCC_av1C:
      begin
        if H.BoxEnd - H.Body < 4 then Fail('av1C too short');
        Result.Kind := hpkAv1C;
      end;
    FCC_hvcC:
      Result.Kind := hpkHvcC;
    FCC_colr:
      begin
        CT := RdU32(R);
        if CT = FCC_nclx then
        begin
          Result.ColourPrimaries := RdU16(R);
          Result.TransferCharacteristics := RdU16(R);
          Result.MatrixCoefficients := RdU16(R);
          Result.FullRange := (RdU8(R) and $80) <> 0;
          Result.Kind := hpkColrNclx;
        end
        else if (CT = FCC_rICC) or (CT = FCC_prof) then
        begin
          Result.Icc := RdBytes(R, R.Lim - R.P);
          Result.Kind := hpkColrIcc;
        end;
        (* other colour types (e.g. 'nclc') are ignored *)
      end;
    FCC_auxC:
      begin
        RdU32(R);
        Result.AuxType := RdCStr(R);
        Result.AuxSubtype := RdBytes(R, R.Lim - R.P);
        Result.Kind := hpkAuxC;
      end;
    FCC_irot:
      begin
        Result.Angle := RdU8(R) and 3;
        Result.Kind := hpkIrot;
      end;
    FCC_imir:
      begin
        Result.Axis := RdU8(R) and 1;
        Result.Kind := hpkImir;
      end;
    FCC_clap:
      begin
        Result.ClapWN := Integer(RdU32(R));
        Result.ClapWD := Integer(RdU32(R));
        Result.ClapHN := Integer(RdU32(R));
        Result.ClapHD := Integer(RdU32(R));
        Result.ClapHOffN := Integer(RdU32(R));
        Result.ClapHOffD := Integer(RdU32(R));
        Result.ClapVOffN := Integer(RdU32(R));
        Result.ClapVOffD := Integer(RdU32(R));
        Result.Kind := hpkClap;
      end;
    FCC_pasp:
      begin
        Result.HSpacing := RdU32(R);
        Result.VSpacing := RdU32(R);
        Result.Kind := hpkPasp;
      end;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* THeifFile                                                              *)
(* ---------------------------------------------------------------------- *)

procedure THeifFile.LoadFromStream(S: TStream);
var
  N: Int64;
  D: TBytes;
begin
  N := S.Size - S.Position;
  if N < 0 then N := 0;
  if N > MaxInt - 16 then Fail('file too large');
  SetLength(D, N);
  if N > 0 then S.ReadBuffer(D[0], N);
  LoadFromBytes(D);
end;

procedure THeifFile.LoadFromBytes(const AData: TBytes);
begin
  FData := AData;
  MajorBrand := 0;
  MinorVersion := 0;
  CompatibleBrands := nil;
  HasFtyp := False;
  HasMeta := False;
  HasMoov := False;
  HandlerType := 0;
  PrimaryId := 0;
  HasPrimary := False;
  Items := nil;
  Properties := nil;
  Refs := nil;
  IdatOfs := -1;
  IdatLen := -1;
  Tracks := nil;
  ParseTop;
end;

procedure THeifFile.ParseTop;
var
  R, B: TRd;
  H: TBoxHdr;
  N: Integer;
begin
  RdInit(R, FData, 0, Length(FData));
  while NextBox(R, H) do
  begin
    case H.BoxType of
      FCC_ftyp:
        if not HasFtyp then
        begin
          HasFtyp := True;
          RdInit(B, FData, H.Body, H.BoxEnd);
          MajorBrand := RdU32(B);
          MinorVersion := RdU32(B);
          N := 0;
          while B.Lim - B.P >= 4 do
          begin
            SetLength(CompatibleBrands, N + 1);
            CompatibleBrands[N] := RdU32(B);
            Inc(N);
          end;
        end;
      FCC_meta:
        if not HasMeta then
        begin
          HasMeta := True;
          ParseMeta(H.Body, H.BoxEnd);
        end;
      FCC_moov:
        if not HasMoov then
        begin
          HasMoov := True;
          ParseMoov(H.Body, H.BoxEnd);
        end;
    end;
  end;
  if not HasFtyp then Fail('no ftyp box (not an ISOBMFF file)');
end;

function THeifFile.HasBrand(Brand: Cardinal): Boolean;
var
  I: Integer;
begin
  Result := MajorBrand = Brand;
  for I := 0 to High(CompatibleBrands) do
    if CompatibleBrands[I] = Brand then Result := True;
end;

function THeifFile.ItemIndexOrAdd(Id: Cardinal): Integer;
var
  N: Integer;
begin
  Result := FindItem(Id);
  if Result >= 0 then Exit;
  N := Length(Items);
  if N >= MaxItems then Fail('too many items');
  SetLength(Items, N + 1);
  FillChar(Items[N], SizeOf(Items[N]), 0);
  Items[N].Id := Id;
  Result := N;
end;

function THeifFile.FindItem(Id: Cardinal): Integer;
var
  I: Integer;
begin
  for I := 0 to High(Items) do
    if Items[I].Id = Id then Exit(I);
  Result := -1;
end;

function THeifFile.PrimaryIndex: Integer;
begin
  if HasPrimary then Result := FindItem(PrimaryId) else Result := -1;
end;

procedure THeifFile.ParseMeta(P, Lim: Integer);
var
  R, B: TRd;
  H: TBoxHdr;
  Ver: Cardinal;
begin
  RdInit(R, FData, P, Lim);
  RdU32(R); (* version + flags *)
  while NextBox(R, H) do
  begin
    RdInit(B, FData, H.Body, H.BoxEnd);
    case H.BoxType of
      FCC_hdlr:
        begin
          RdU32(B);
          RdU32(B); (* pre_defined *)
          HandlerType := RdU32(B);
        end;
      FCC_pitm:
        begin
          Ver := RdU32(B) shr 24;
          if Ver = 0 then PrimaryId := RdU16(B) else PrimaryId := RdU32(B);
          HasPrimary := True;
        end;
      FCC_iloc: ParseIloc(H.Body, H.BoxEnd);
      FCC_iinf: ParseIinf(H.Body, H.BoxEnd);
      FCC_iref: ParseIref(H.Body, H.BoxEnd);
      FCC_iprp: ParseIprp(H.Body, H.BoxEnd);
      FCC_idat:
        if IdatOfs < 0 then
        begin
          IdatOfs := H.Body;
          IdatLen := H.BoxEnd - H.Body;
        end;
    end;
  end;
end;

procedure THeifFile.ParseIloc(P, Lim: Integer);
var
  R: TRd;
  Ver, B1, B2: Cardinal;
  OffSz, LenSz, BaseSz, IdxSz, Count, I, J, NExt, Idx: Integer;
  Id: Cardinal;
begin
  RdInit(R, FData, P, Lim);
  Ver := RdU32(R) shr 24;
  if Ver > 2 then Fail('unsupported iloc version');
  B1 := RdU8(R);
  B2 := RdU8(R);
  OffSz := B1 shr 4;
  LenSz := B1 and 15;
  BaseSz := B2 shr 4;
  if Ver >= 1 then IdxSz := B2 and 15 else IdxSz := 0;
  if not (OffSz in [0, 4, 8]) or not (LenSz in [0, 4, 8]) or not (BaseSz in [0, 4, 8]) or
    not (IdxSz in [0, 4, 8]) then
    Fail('bad iloc field sizes');
  if Ver < 2 then Count := RdU16(R) else Count := Integer(RdU32(R) and $7FFFFFFF);
  if Count > MaxItems then Fail('too many iloc items');
  for I := 0 to Count - 1 do
  begin
    if Ver < 2 then Id := RdU16(R) else Id := RdU32(R);
    Idx := ItemIndexOrAdd(Id);
    if Items[Idx].HasLocation then Fail('duplicate iloc entry');
    Items[Idx].HasLocation := True;
    if Ver >= 1 then
      Items[Idx].ConstructionMethod := RdU16(R) and 15
    else
      Items[Idx].ConstructionMethod := 0;
    Items[Idx].DataRefIndex := RdU16(R);
    Items[Idx].BaseOffset := RdN(R, BaseSz);
    NExt := RdU16(R);
    if NExt > MaxExtents then Fail('too many extents');
    SetLength(Items[Idx].Extents, NExt);
    for J := 0 to NExt - 1 do
    begin
      if IdxSz > 0 then RdN(R, IdxSz);
      Items[Idx].Extents[J].Offset := RdN(R, OffSz);
      Items[Idx].Extents[J].Length := RdN(R, LenSz);
    end;
  end;
end;

procedure THeifFile.ParseIinf(P, Lim: Integer);
var
  R: TRd;
  H: TBoxHdr;
  Ver: Cardinal;
begin
  RdInit(R, FData, P, Lim);
  Ver := RdU32(R) shr 24;
  if Ver = 0 then RdU16(R) else RdU32(R); (* entry_count; we read what is there *)
  while NextBox(R, H) do
    if H.BoxType = FCC_infe then ParseInfe(H.Body, H.BoxEnd);
end;

procedure THeifFile.ParseInfe(P, Lim: Integer);
var
  R: TRd;
  VF, Ver, Id, T: Cardinal;
  Idx: Integer;
  Name, CT: string;
begin
  RdInit(R, FData, P, Lim);
  VF := RdU32(R);
  Ver := VF shr 24;
  T := 0;
  CT := '';
  if Ver <= 1 then
  begin
    Id := RdU16(R);
    RdU16(R); (* protection index *)
    Name := RdCStr(R);
    CT := RdCStr(R);
    if CT <> '' then T := FCC_mime;
  end
  else
  begin
    if Ver = 2 then Id := RdU16(R) else Id := RdU32(R);
    RdU16(R);
    T := RdU32(R);
    Name := RdCStr(R);
    if T = FCC_mime then CT := RdCStr(R);
  end;
  Idx := ItemIndexOrAdd(Id);
  Items[Idx].ItemType := T;
  Items[Idx].Name := Name;
  Items[Idx].ContentType := CT;
  Items[Idx].Hidden := (VF and 1) <> 0;
end;

procedure THeifFile.ParseIref(P, Lim: Integer);
var
  R, B: TRd;
  H: TBoxHdr;
  Ver: Cardinal;
  N, I, K: Integer;
begin
  RdInit(R, FData, P, Lim);
  Ver := RdU32(R) shr 24;
  while NextBox(R, H) do
  begin
    RdInit(B, FData, H.Body, H.BoxEnd);
    K := Length(Refs);
    if K >= MaxItems then Fail('too many references');
    SetLength(Refs, K + 1);
    Refs[K].RefType := H.BoxType;
    if Ver = 0 then Refs[K].FromId := RdU16(B) else Refs[K].FromId := RdU32(B);
    N := RdU16(B);
    SetLength(Refs[K].ToIds, N);
    for I := 0 to N - 1 do
      if Ver = 0 then Refs[K].ToIds[I] := RdU16(B) else Refs[K].ToIds[I] := RdU32(B);
  end;
end;

procedure THeifFile.ParseIprp(P, Lim: Integer);
var
  R, C: TRd;
  H, HC: TBoxHdr;
  N: Integer;
  HaveIpco: Boolean;
begin
  RdInit(R, FData, P, Lim);
  HaveIpco := False;
  (* ipco first (ipma indices refer to it), then every ipma *)
  while NextBox(R, H) do
    if (H.BoxType = FCC_ipco) and not HaveIpco then
    begin
      HaveIpco := True;
      RdInit(C, FData, H.Body, H.BoxEnd);
      while NextBox(C, HC) do
      begin
        N := Length(Properties);
        if N >= MaxProps then Fail('too many properties');
        SetLength(Properties, N + 1);
        Properties[N] := ParseProperty(FData, HC);
      end;
    end;
  RdInit(R, FData, P, Lim);
  while NextBox(R, H) do
    if H.BoxType = FCC_ipma then ParseIpma(H.Body, H.BoxEnd);
end;

procedure THeifFile.ParseIpma(P, Lim: Integer);
var
  R: TRd;
  VF, Ver, Id, V: Cardinal;
  Count, I, J, NA, Idx, K, PI: Integer;
  Ess: Boolean;
begin
  RdInit(R, FData, P, Lim);
  VF := RdU32(R);
  Ver := VF shr 24;
  Count := Integer(RdU32(R) and $7FFFFFFF);
  if Count > MaxItems then Fail('too many ipma entries');
  for I := 0 to Count - 1 do
  begin
    if Ver < 1 then Id := RdU16(R) else Id := RdU32(R);
    Idx := ItemIndexOrAdd(Id);
    NA := RdU8(R);
    for J := 0 to NA - 1 do
    begin
      if (VF and 1) <> 0 then
      begin
        V := RdU16(R);
        Ess := (V and $8000) <> 0;
        PI := V and $7FFF;
      end
      else
      begin
        V := RdU8(R);
        Ess := (V and $80) <> 0;
        PI := V and $7F;
      end;
      if PI = 0 then Continue;
      if PI > Length(Properties) then Fail('ipma property index out of range');
      K := Length(Items[Idx].Props);
      if K >= 255 * 4 then Fail('too many property associations');
      SetLength(Items[Idx].Props, K + 1);
      Items[Idx].Props[K].PropIndex := PI - 1;
      Items[Idx].Props[K].Essential := Ess;
    end;
  end;
end;

function THeifFile.ItemProperty(ItemIndex: Integer; BoxType: Cardinal): Integer;
var
  I: Integer;
begin
  Result := -1;
  if (ItemIndex < 0) or (ItemIndex > High(Items)) then Exit;
  for I := 0 to High(Items[ItemIndex].Props) do
    if Properties[Items[ItemIndex].Props[I].PropIndex].BoxType = BoxType then
      Exit(Items[ItemIndex].Props[I].PropIndex);
end;

function THeifFile.ItemPropertyEssential(ItemIndex: Integer; BoxType: Cardinal): Boolean;
var
  I: Integer;
begin
  Result := False;
  if (ItemIndex < 0) or (ItemIndex > High(Items)) then Exit;
  for I := 0 to High(Items[ItemIndex].Props) do
    if Properties[Items[ItemIndex].Props[I].PropIndex].BoxType = BoxType then
      Exit(Items[ItemIndex].Props[I].Essential);
end;

(* absolute [Start, Start+Len) range of extent J inside FData *)
procedure ExtentRange(F: THeifFile; ItemIndex, J: Integer; out Start, Len: Integer);
var
  SrcOfs, SrcLen: Int64;
  O, L: Int64;
begin
  with F.Items[ItemIndex] do
  begin
    case ConstructionMethod of
      0:
        begin
          if DataRefIndex <> 0 then Fail('external data references are not supported');
          SrcOfs := 0;
          SrcLen := Length(F.Data);
        end;
      1:
        begin
          if F.IdatOfs < 0 then Fail('item refers to a missing idat box');
          SrcOfs := F.IdatOfs;
          SrcLen := F.IdatLen;
        end;
    else
      begin
        Fail('unsupported iloc construction method');
        SrcOfs := 0;
        SrcLen := 0;
      end;
    end;
    O := BaseOffset + Extents[J].Offset;
    L := Extents[J].Length;
  end;
  if (O < 0) or (O > SrcLen) then Fail('item extent out of bounds');
  if L = 0 then L := SrcLen - O;
  if (L < 0) or (L > SrcLen - O) then Fail('item extent out of bounds');
  Start := Integer(SrcOfs + O);
  Len := Integer(L);
end;

function THeifFile.ItemDataSize(ItemIndex: Integer): Int64;
var
  J, S, L: Integer;
begin
  Result := 0;
  if (ItemIndex < 0) or (ItemIndex > High(Items)) then Fail('bad item index');
  if not Items[ItemIndex].HasLocation then Fail('item ' + IntToStr(Items[ItemIndex].Id) + ' has no location');
  for J := 0 to High(Items[ItemIndex].Extents) do
  begin
    ExtentRange(Self, ItemIndex, J, S, L);
    Inc(Result, L);
  end;
end;

function THeifFile.ItemData(ItemIndex: Integer): TBytes;
var
  J, Si, Li: Integer;
  P, Total: Int64;
begin
  Total := ItemDataSize(ItemIndex);
  if Total > MaxInt - 16 then Fail('item too large');
  SetLength(Result, Total);
  P := 0;
  for J := 0 to High(Items[ItemIndex].Extents) do
  begin
    ExtentRange(Self, ItemIndex, J, Si, Li);
    if Li > 0 then Move(FData[Si], Result[P], Li);
    Inc(P, Li);
  end;
end;

function THeifFile.RefsFrom(FromId, RefType: Cardinal): TCardinalArray;
var
  I, J, N: Integer;
begin
  Result := nil;
  N := 0;
  for I := 0 to High(Refs) do
    if (Refs[I].FromId = FromId) and (Refs[I].RefType = RefType) then
      for J := 0 to High(Refs[I].ToIds) do
      begin
        SetLength(Result, N + 1);
        Result[N] := Refs[I].ToIds[J];
        Inc(N);
      end;
end;

function THeifFile.RefsTo(ToId, RefType: Cardinal): TCardinalArray;
var
  I, J, N: Integer;
begin
  Result := nil;
  N := 0;
  for I := 0 to High(Refs) do
    if Refs[I].RefType = RefType then
      for J := 0 to High(Refs[I].ToIds) do
        if Refs[I].ToIds[J] = ToId then
        begin
          SetLength(Result, N + 1);
          Result[N] := Refs[I].FromId;
          Inc(N);
          Break;
        end;
end;

(* ---- moov (image sequences) ---- *)

procedure THeifFile.ParseMoov(P, Lim: Integer);
var
  R: TRd;
  H: TBoxHdr;
begin
  RdInit(R, FData, P, Lim);
  while NextBox(R, H) do
    if H.BoxType = FCC_trak then
    begin
      if Length(Tracks) >= 1024 then Fail('too many tracks');
      ParseTrak(H.Body, H.BoxEnd);
    end;
end;

procedure THeifFile.ParseTrak(P, Lim: Integer);
var
  T: THeifTrack;
  ChunkOfs: Int64;
  HaveChunk: Boolean;

  procedure ParseStbl(P2, Lim2: Integer);
  var
    R, B, E: TRd;
    H, HE, HC: TBoxHdr;
    SampleSize: Cardinal;
    Cnt, N: Integer;
  begin
    RdInit(R, FData, P2, Lim2);
    while NextBox(R, H) do
    begin
      RdInit(B, FData, H.Body, H.BoxEnd);
      case H.BoxType of
        FCC_stsd:
          begin
            RdU32(B);
            Cnt := RdU32(B);
            if (Cnt > 0) and NextBox(B, HE) then
            begin
              T.SampleEntryType := HE.BoxType;
              RdInit(E, FData, HE.Body, HE.BoxEnd);
              (* SampleEntry: 6 reserved + data_reference_index;
                 VisualSampleEntry: 16 bytes, width, height, 50 bytes *)
              RdSkip(E, 8 + 16);
              T.SampleEntryWidth := RdU16(E);
              T.SampleEntryHeight := RdU16(E);
              RdSkip(E, 50);
              while NextBox(E, HC) do
              begin
                N := Length(T.SampleProps);
                if N >= 64 then Break;
                SetLength(T.SampleProps, N + 1);
                T.SampleProps[N] := ParseProperty(FData, HC);
              end;
            end;
          end;
        FCC_stsz:
          begin
            RdU32(B);
            SampleSize := RdU32(B);
            T.SampleCount := Integer(RdU32(B) and $7FFFFFFF);
            if T.SampleCount > 0 then
            begin
              if SampleSize <> 0 then
                T.FirstSampleSize := SampleSize
              else
                T.FirstSampleSize := RdU32(B);
            end;
          end;
        FCC_stco, FCC_co64:
          begin
            RdU32(B);
            Cnt := Integer(RdU32(B) and $7FFFFFFF);
            if Cnt > 0 then
            begin
              if H.BoxType = FCC_stco then ChunkOfs := RdU32(B) else ChunkOfs := RdU64(B);
              HaveChunk := True;
            end;
          end;
        FCC_stsc:
          begin
            RdU32(B);
            Cnt := RdU32(B);
            (* the first sample is always the first sample of chunk 1 *)
            if Cnt > 0 then
              if RdU32(B) <> 1 then Fail('stsc does not start at chunk 1');
          end;
      end;
    end;
  end;

  procedure ParseContainer(P2, Lim2: Integer);
  var
    R, B: TRd;
    H, HR: TBoxHdr;
    Ver: Cardinal;
    N, I: Integer;
  begin
    RdInit(R, FData, P2, Lim2);
    while NextBox(R, H) do
    begin
      RdInit(B, FData, H.Body, H.BoxEnd);
      case H.BoxType of
        FCC_tkhd:
          begin
            Ver := RdU32(B) shr 24;
            if Ver = 1 then RdSkip(B, 16) else RdSkip(B, 8);
            T.TrackId := RdU32(B);
            RdSkip(B, 4);
            if Ver = 1 then RdSkip(B, 8) else RdSkip(B, 4);
            RdSkip(B, 8 + 2 + 2 + 2 + 2 + 36);
            T.Width := Integer(RdU32(B) shr 16);
            T.Height := Integer(RdU32(B) shr 16);
          end;
        FCC_tref:
          while NextBox(B, HR) do
            if T.RefType = 0 then
            begin
              T.RefType := HR.BoxType;
              N := (HR.BoxEnd - HR.Body) div 4;
              SetLength(T.RefTrackIds, N);
              for I := 0 to N - 1 do
                T.RefTrackIds[I] := Cardinal(FData[HR.Body + I * 4]) shl 24 or
                  Cardinal(FData[HR.Body + I * 4 + 1]) shl 16 or
                  Cardinal(FData[HR.Body + I * 4 + 2]) shl 8 or FData[HR.Body + I * 4 + 3];
            end;
        FCC_mdia, FCC_minf:
          ParseContainer(H.Body, H.BoxEnd);
        FCC_hdlr:
          begin
            RdU32(B);
            RdU32(B);
            T.HandlerType := RdU32(B);
          end;
        FCC_stbl:
          ParseStbl(H.Body, H.BoxEnd);
      end;
    end;
  end;

var
  N: Integer;
begin
  FillChar(T, SizeOf(T), 0);
  T.FirstSampleOffset := -1;
  T.FirstSampleSize := -1;
  ChunkOfs := 0;
  HaveChunk := False;
  ParseContainer(P, Lim);
  if HaveChunk then T.FirstSampleOffset := ChunkOfs;
  N := Length(Tracks);
  SetLength(Tracks, N + 1);
  Tracks[N] := T;
end;

function THeifFile.TrackSampleData(TrackIndex: Integer): TBytes;
var
  O, L: Int64;
begin
  if (TrackIndex < 0) or (TrackIndex > High(Tracks)) then Fail('bad track index');
  O := Tracks[TrackIndex].FirstSampleOffset;
  L := Tracks[TrackIndex].FirstSampleSize;
  if (O < 0) or (L <= 0) or (O > Length(FData)) or (L > Length(FData) - O) then
    Fail('track sample out of bounds');
  SetLength(Result, L);
  Move(FData[O], Result[0], L);
end;

(* ---------------------------------------------------------------------- *)
(* misc                                                                   *)
(* ---------------------------------------------------------------------- *)

function HeifReadFtyp(const Header: TBytes; out Major: Cardinal; out Brands: TCardinalArray): Boolean;
var
  Size: Cardinal;
  P, N, Lim: Integer;
begin
  Result := False;
  Major := 0;
  Brands := nil;
  if Length(Header) < 16 then Exit;
  Size := (Cardinal(Header[0]) shl 24) or (Cardinal(Header[1]) shl 16) or
    (Cardinal(Header[2]) shl 8) or Header[3];
  if (Header[4] <> Ord('f')) or (Header[5] <> Ord('t')) or (Header[6] <> Ord('y')) or
    (Header[7] <> Ord('p')) then Exit;
  if Size < 16 then Exit;
  Major := (Cardinal(Header[8]) shl 24) or (Cardinal(Header[9]) shl 16) or
    (Cardinal(Header[10]) shl 8) or Header[11];
  Lim := Length(Header);
  if Int64(Size) < Lim then Lim := Integer(Size);
  P := 16;
  N := 0;
  while P + 4 <= Lim do
  begin
    SetLength(Brands, N + 1);
    Brands[N] := (Cardinal(Header[P]) shl 24) or (Cardinal(Header[P + 1]) shl 16) or
      (Cardinal(Header[P + 2]) shl 8) or Header[P + 3];
    Inc(N);
    Inc(P, 4);
  end;
  Result := True;
end;

function PrimaryType(S: TStream; Coded: Boolean): string;
var
  Pos0: Int64;
  F: THeifFile;
  P, K: Integer;
  T: TCardinalArray;
begin
  Result := '';
  Pos0 := S.Position;
  F := THeifFile.Create;
  try
    try
      F.LoadFromStream(S);
      P := F.PrimaryIndex;
      if P >= 0 then
      begin
        if Coded and (F.Items[P].ItemType = FCC_grid) then
        begin
          T := F.RefsFrom(F.Items[P].Id, FCC_dimg);
          if Length(T) > 0 then
          begin
            K := F.FindItem(T[0]);
            if K >= 0 then P := K;
          end;
        end;
        if F.Items[P].ItemType <> 0 then Result := FourCCToStr(F.Items[P].ItemType);
      end;
    except
      Result := '';
    end;
  finally
    F.Free;
    try
      S.Position := Pos0;
    except
    end;
  end;
end;

function HeifPrimaryItemType(S: TStream): string;
begin
  Result := PrimaryType(S, False);
end;

function HeifPrimaryCodedItemType(S: TStream): string;
begin
  Result := PrimaryType(S, True);
end;

function HeifParseGrid(const D: TBytes; out Rows, Cols: Integer; out OutW, OutH: Cardinal): Boolean;
var
  R: TRd;
  Flags: Cardinal;
begin
  Result := False;
  Rows := 0;
  Cols := 0;
  OutW := 0;
  OutH := 0;
  if Length(D) < 8 then Exit;
  RdInit(R, D, 0, Length(D));
  if RdU8(R) <> 0 then Exit; (* version *)
  Flags := RdU8(R);
  Rows := RdU8(R) + 1;
  Cols := RdU8(R) + 1;
  if (Flags and 1) <> 0 then
  begin
    if Length(D) < 12 then Exit;
    OutW := RdU32(R);
    OutH := RdU32(R);
  end
  else
  begin
    OutW := RdU16(R);
    OutH := RdU16(R);
  end;
  Result := (OutW > 0) and (OutH > 0);
end;

(* ---------------------------------------------------------------------- *)
(* writer                                                                 *)
(* ---------------------------------------------------------------------- *)

type
  TBW = record
    B: TBytes;
    N: Integer;
  end;

procedure WGrow(var W: TBW; Extra: Integer);
var
  C: Integer;
begin
  if W.N + Extra > Length(W.B) then
  begin
    C := Length(W.B) * 2;
    if C < W.N + Extra then C := W.N + Extra + 256;
    SetLength(W.B, C);
  end;
end;

procedure W8(var W: TBW; V: Cardinal);
begin
  WGrow(W, 1);
  W.B[W.N] := Byte(V);
  Inc(W.N);
end;

procedure W16(var W: TBW; V: Cardinal);
begin
  W8(W, V shr 8);
  W8(W, V);
end;

procedure W32(var W: TBW; V: Cardinal);
begin
  W8(W, V shr 24);
  W8(W, V shr 16);
  W8(W, V shr 8);
  W8(W, V);
end;

procedure WBytes(var W: TBW; const D: TBytes);
begin
  if Length(D) = 0 then Exit;
  WGrow(W, Length(D));
  Move(D[0], W.B[W.N], Length(D));
  Inc(W.N, Length(D));
end;

procedure WStr(var W: TBW; const S: string);
var
  I: Integer;
begin
  for I := 1 to Length(S) do W8(W, Ord(S[I]) and $FF);
  W8(W, 0);
end;

function WDone(var W: TBW): TBytes;
begin
  SetLength(W.B, W.N);
  Result := W.B;
end;

(* returns a complete box: size, type, payload *)
function MakeBox(BoxType: Cardinal; const Payload: TBytes): TBytes;
var
  W: TBW;
begin
  W.N := 0;
  W.B := nil;
  W32(W, 8 + Length(Payload));
  W32(W, BoxType);
  WBytes(W, Payload);
  Result := WDone(W);
end;

function HeifIspePayload(W, H: Cardinal): TBytes;
var
  B: TBW;
begin
  B.N := 0;
  B.B := nil;
  W32(B, 0);
  W32(B, W);
  W32(B, H);
  Result := WDone(B);
end;

function HeifPixiPayload(const Bits: array of Integer): TBytes;
var
  B: TBW;
  I: Integer;
begin
  B.N := 0;
  B.B := nil;
  W32(B, 0);
  W8(B, Length(Bits));
  for I := 0 to High(Bits) do W8(B, Bits[I]);
  Result := WDone(B);
end;

function HeifColrNclxPayload(Primaries, Transfer, Matrix: Integer; FullRange: Boolean): TBytes;
var
  B: TBW;
begin
  B.N := 0;
  B.B := nil;
  W32(B, FCC_nclx);
  W16(B, Primaries);
  W16(B, Transfer);
  W16(B, Matrix);
  if FullRange then W8(B, $80) else W8(B, 0);
  Result := WDone(B);
end;

function HeifColrIccPayload(const Icc: TBytes): TBytes;
var
  B: TBW;
begin
  B.N := 0;
  B.B := nil;
  W32(B, FCC_prof);
  WBytes(B, Icc);
  Result := WDone(B);
end;

function HeifAuxCPayload(const AuxType: string): TBytes;
var
  B: TBW;
begin
  B.N := 0;
  B.B := nil;
  W32(B, 0);
  WStr(B, AuxType);
  Result := WDone(B);
end;

function HeifIrotPayload(Angle: Integer): TBytes;
begin
  SetLength(Result, 1);
  Result[0] := Angle and 3;
end;

function HeifImirPayload(Axis: Integer): TBytes;
begin
  SetLength(Result, 1);
  Result[0] := Axis and 1;
end;

function HeifClapPayload(WN, WD, HN, HD, HOffN, HOffD, VOffN, VOffD: Integer): TBytes;
var
  B: TBW;
begin
  B.N := 0;
  B.B := nil;
  W32(B, Cardinal(WN));
  W32(B, Cardinal(WD));
  W32(B, Cardinal(HN));
  W32(B, Cardinal(HD));
  W32(B, Cardinal(HOffN));
  W32(B, Cardinal(HOffD));
  W32(B, Cardinal(VOffN));
  W32(B, Cardinal(VOffD));
  Result := WDone(B);
end;

function HeifGridPayload(Rows, Cols: Integer; OutW, OutH: Cardinal): TBytes;
var
  B: TBW;
  Big: Boolean;
begin
  B.N := 0;
  B.B := nil;
  Big := (OutW > $FFFF) or (OutH > $FFFF);
  W8(B, 0);
  if Big then W8(B, 1) else W8(B, 0);
  W8(B, Rows - 1);
  W8(B, Cols - 1);
  if Big then
  begin
    W32(B, OutW);
    W32(B, OutH);
  end
  else
  begin
    W16(B, OutW);
    W16(B, OutH);
  end;
  Result := WDone(B);
end;

constructor THeifWriter.Create;
begin
  inherited Create;
  FMajor := FCC_avif;
  SetLength(FBrands, 3);
  FBrands[0] := FCC_avif;
  FBrands[1] := FCC_mif1;
  FBrands[2] := FCC_miaf;
  FNextId := 1;
  FPrimary := 0;
end;

procedure THeifWriter.SetBrands(Major: Cardinal; const Compatible: array of Cardinal);
var
  I: Integer;
begin
  FMajor := Major;
  SetLength(FBrands, Length(Compatible));
  for I := 0 to High(Compatible) do FBrands[I] := Compatible[I];
end;

function THeifWriter.ItemIdx(Id: Cardinal): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FItems) do
    if FItems[I].Id = Id then Exit(I);
  Result := -1;
  Fail('writer: unknown item id');
end;

function THeifWriter.AddItem(ItemType: Cardinal; const Name: string; const Data: TBytes;
  Hidden: Boolean): Cardinal;
var
  N: Integer;
begin
  N := Length(FItems);
  if FNextId > $FFFF then Fail('writer: too many items');
  SetLength(FItems, N + 1);
  FItems[N].Id := FNextId;
  FItems[N].ItemType := ItemType;
  FItems[N].Name := Name;
  FItems[N].Hidden := Hidden;
  FItems[N].Data := Data;
  FItems[N].PropIdx := nil;
  FItems[N].PropEss := nil;
  Result := FNextId;
  Inc(FNextId);
  if FPrimary = 0 then FPrimary := Result;
end;

function SameBytes(const A, B: TBytes): Boolean;
begin
  Result := (Length(A) = Length(B)) and ((Length(A) = 0) or CompareMem(@A[0], @B[0], Length(A)));
end;

function THeifWriter.AddProperty(BoxType: Cardinal; const Payload: TBytes): Integer;
var
  I, N: Integer;
begin
  for I := 0 to High(FProps) do
    if (FProps[I].BoxType = BoxType) and SameBytes(FProps[I].Payload, Payload) then
      Exit(I + 1);
  N := Length(FProps);
  if N >= 127 * 256 then Fail('writer: too many properties');
  SetLength(FProps, N + 1);
  FProps[N].BoxType := BoxType;
  FProps[N].Payload := Payload;
  Result := N + 1;
end;

procedure THeifWriter.Associate(ItemId: Cardinal; PropIndex: Integer; Essential: Boolean);
var
  I, N: Integer;
begin
  I := ItemIdx(ItemId);
  N := Length(FItems[I].PropIdx);
  if N >= 255 then Fail('writer: too many associations');
  SetLength(FItems[I].PropIdx, N + 1);
  SetLength(FItems[I].PropEss, N + 1);
  FItems[I].PropIdx[N] := PropIndex;
  if Essential then FItems[I].PropEss[N] := 1 else FItems[I].PropEss[N] := 0;
end;

procedure THeifWriter.AddReference(RefType, FromId: Cardinal; const ToIds: array of Cardinal);
var
  N, I: Integer;
begin
  N := Length(FRefs);
  SetLength(FRefs, N + 1);
  FRefs[N].RefType := RefType;
  FRefs[N].FromId := FromId;
  SetLength(FRefs[N].ToIds, Length(ToIds));
  for I := 0 to High(ToIds) do FRefs[N].ToIds[I] := ToIds[I];
end;

procedure THeifWriter.SetPrimary(Id: Cardinal);
begin
  FPrimary := Id;
end;

function THeifWriter.BuildMeta(MdatPayloadStart: Int64): TBytes;
var
  M, B, C: TBW;
  I, J: Integer;
  Ofs: Int64;
  Big: Boolean;
begin
  M.N := 0;
  M.B := nil;
  W32(M, 0); (* meta version + flags *)
  (* hdlr *)
  B.N := 0;
  B.B := nil;
  W32(B, 0);
  W32(B, 0);
  W32(B, FCC_pict);
  W32(B, 0);
  W32(B, 0);
  W32(B, 0);
  W8(B, 0); (* empty name *)
  WBytes(M, MakeBox(FCC_hdlr, WDone(B)));
  (* pitm *)
  B.N := 0;
  B.B := nil;
  W32(B, 0);
  W16(B, FPrimary);
  WBytes(M, MakeBox(FCC_pitm, WDone(B)));
  (* iloc v0, offset_size 4, length_size 4, base_offset_size 0 *)
  B.N := 0;
  B.B := nil;
  W32(B, 0);
  W8(B, $44);
  W8(B, $00);
  W16(B, Length(FItems));
  Ofs := MdatPayloadStart;
  for I := 0 to High(FItems) do
  begin
    W16(B, FItems[I].Id);
    W16(B, 0); (* data_reference_index *)
    W16(B, 1); (* extent count *)
    if Ofs + Length(FItems[I].Data) > High(Cardinal) then Fail('writer: file too large');
    W32(B, Cardinal(Ofs));
    W32(B, Length(FItems[I].Data));
    Inc(Ofs, Length(FItems[I].Data));
  end;
  WBytes(M, MakeBox(FCC_iloc, WDone(B)));
  (* iinf *)
  B.N := 0;
  B.B := nil;
  W32(B, 0);
  W16(B, Length(FItems));
  for I := 0 to High(FItems) do
  begin
    C.N := 0;
    C.B := nil;
    if FItems[I].Hidden then W32(C, $02000001) else W32(C, $02000000);
    W16(C, FItems[I].Id);
    W16(C, 0);
    W32(C, FItems[I].ItemType);
    WStr(C, FItems[I].Name);
    WBytes(B, MakeBox(FCC_infe, WDone(C)));
  end;
  WBytes(M, MakeBox(FCC_iinf, WDone(B)));
  (* iref *)
  if Length(FRefs) > 0 then
  begin
    B.N := 0;
    B.B := nil;
    W32(B, 0);
    for I := 0 to High(FRefs) do
    begin
      C.N := 0;
      C.B := nil;
      W16(C, FRefs[I].FromId);
      W16(C, Length(FRefs[I].ToIds));
      for J := 0 to High(FRefs[I].ToIds) do W16(C, FRefs[I].ToIds[J]);
      WBytes(B, MakeBox(FRefs[I].RefType, WDone(C)));
    end;
    WBytes(M, MakeBox(FCC_iref, WDone(B)));
  end;
  (* iprp *)
  B.N := 0;
  B.B := nil;
  C.N := 0;
  C.B := nil;
  for I := 0 to High(FProps) do
    WBytes(C, MakeBox(FProps[I].BoxType, FProps[I].Payload));
  WBytes(B, MakeBox(FCC_ipco, WDone(C)));
  Big := Length(FProps) > 127;
  C.N := 0;
  C.B := nil;
  if Big then W32(C, 1) else W32(C, 0);
  W32(C, Length(FItems));
  for I := 0 to High(FItems) do
  begin
    W16(C, FItems[I].Id);
    W8(C, Length(FItems[I].PropIdx));
    for J := 0 to High(FItems[I].PropIdx) do
      if Big then
        W16(C, FItems[I].PropIdx[J] or (Cardinal(FItems[I].PropEss[J]) shl 15))
      else
        W8(C, FItems[I].PropIdx[J] or (Cardinal(FItems[I].PropEss[J]) shl 7));
  end;
  WBytes(B, MakeBox(FCC_ipma, WDone(C)));
  WBytes(M, MakeBox(FCC_iprp, WDone(B)));
  Result := MakeBox(FCC_meta, WDone(M));
end;

function THeifWriter.SaveToBytes: TBytes;
var
  F, Meta: TBytes;
  W: TBW;
  I: Integer;
  MdatLen: Int64;
begin
  W.N := 0;
  W.B := nil;
  W32(W, FMajor);
  W32(W, 0);
  for I := 0 to High(FBrands) do W32(W, FBrands[I]);
  F := MakeBox(FCC_ftyp, WDone(W));
  MdatLen := 8;
  for I := 0 to High(FItems) do Inc(MdatLen, Length(FItems[I].Data));
  Meta := BuildMeta(0);
  Meta := BuildMeta(Length(F) + Length(Meta) + 8);
  if Int64(Length(F)) + Length(Meta) + MdatLen > MaxInt - 16 then Fail('writer: file too large');
  W.N := 0;
  W.B := nil;
  WGrow(W, Length(F) + Length(Meta) + Integer(MdatLen));
  WBytes(W, F);
  WBytes(W, Meta);
  W32(W, Cardinal(MdatLen));
  W32(W, FCC_mdat);
  for I := 0 to High(FItems) do WBytes(W, FItems[I].Data);
  Result := WDone(W);
end;

procedure THeifWriter.SaveToStream(S: TStream);
var
  B: TBytes;
begin
  B := SaveToBytes;
  if Length(B) > 0 then S.WriteBuffer(B[0], Length(B));
end;

end.
