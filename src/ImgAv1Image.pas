unit ImgAv1Image;

(* Shared types for the native AV1 / AVIF stack.
   A decoded or to-be-encoded still picture as planar YUV samples.
   Samples are stored as Word for every bit depth (8, 10, 12).
   Plane 0 = Y, 1 = U (Cb), 2 = V (Cr). A monochrome picture has only plane 0.
   Owned by the lead: agents must not change the existing declarations. *)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

interface

uses
  SysUtils;

type
  TAv1Samples = array of Word;

  TAv1Plane = record
    Width, Height: Integer; (* in samples *)
    Stride: Integer;        (* samples per row, >= Width *)
    Data: TAv1Samples;      (* Stride * Height samples *)
  end;

  TAv1Image = record
    Width, Height: Integer; (* luma size after any superres upscaling *)
    BitDepth: Integer;      (* 8, 10 or 12 *)
    Mono: Boolean;
    SubX, SubY: Integer;    (* chroma subsampling: 1,1 = 4:2:0; 1,0 = 4:2:2; 0,0 = 4:4:4 *)
    Planes: array[0..2] of TAv1Plane;
    (* colour description from the sequence header (CICP codes);
       2 = unspecified *)
    ColorPrimaries: Integer;
    TransferCharacteristics: Integer;
    MatrixCoefficients: Integer;
    FullRange: Boolean;
    ChromaSamplePosition: Integer;
  end;

  (* What an AVIF av1C box needs to describe a coded AV1 stream.
     Filled by the encoder for the stream it wrote, and by the decoder's
     sequence-header parser. *)
  TAv1StreamInfo = record
    SeqProfile: Integer;       (* 0 = main, 1 = high (4:4:4), 2 = professional *)
    SeqLevelIdx: Integer;      (* seq_level_idx[0]; 31 = no level *)
    SeqTier: Integer;          (* seq_tier[0] *)
    BitDepth: Integer;
    Mono: Boolean;
    SubX, SubY: Integer;
    ChromaSamplePosition: Integer;
    SeqHeaderObu: TBytes;      (* complete OBU_SEQUENCE_HEADER incl. its OBU header *)
  end;

procedure Av1InitPlane(var P: TAv1Plane; W, H: Integer);
procedure Av1InitImage(var Img: TAv1Image; W, H, BitDepth: Integer; Mono: Boolean;
  SubX, SubY: Integer);
function Av1PlaneSample(const P: TAv1Plane; X, Y: Integer): Word;

implementation

procedure Av1InitPlane(var P: TAv1Plane; W, H: Integer);
begin
  if W < 0 then W := 0;
  if H < 0 then H := 0;
  P.Width := W;
  P.Height := H;
  P.Stride := W;
  SetLength(P.Data, 0);
  SetLength(P.Data, W * H);
end;

procedure Av1InitImage(var Img: TAv1Image; W, H, BitDepth: Integer; Mono: Boolean;
  SubX, SubY: Integer);
var
  CW, CH: Integer;
begin
  Img.Width := W;
  Img.Height := H;
  Img.BitDepth := BitDepth;
  Img.Mono := Mono;
  Img.SubX := SubX;
  Img.SubY := SubY;
  Img.ColorPrimaries := 2;
  Img.TransferCharacteristics := 2;
  Img.MatrixCoefficients := 2;
  Img.FullRange := False;
  Img.ChromaSamplePosition := 0;
  Av1InitPlane(Img.Planes[0], W, H);
  if Mono then
  begin
    Av1InitPlane(Img.Planes[1], 0, 0);
    Av1InitPlane(Img.Planes[2], 0, 0);
  end
  else
  begin
    CW := (W + SubX) shr SubX;
    CH := (H + SubY) shr SubY;
    Av1InitPlane(Img.Planes[1], CW, CH);
    Av1InitPlane(Img.Planes[2], CW, CH);
  end;
end;

function Av1PlaneSample(const P: TAv1Plane; X, Y: Integer): Word;
begin
  if X < 0 then X := 0;
  if Y < 0 then Y := 0;
  if X >= P.Width then X := P.Width - 1;
  if Y >= P.Height then Y := P.Height - 1;
  if (X < 0) or (Y < 0) then
    Result := 0
  else
    Result := P.Data[Y * P.Stride + X];
end;

end.
