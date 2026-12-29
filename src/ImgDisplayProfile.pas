unit ImgDisplayProfile;

(*
  FMXPaint - which monitor profile the display conversion uses.

  TDisplayProfileTracker follows the monitor the main window is on and the
  profile assigned to it. The platform part is a TDisplayMonitorSource (the
  app's Windows source uses MonitorFromWindow and the WCS / ICM APIs; tests
  use a fake one). Poll is cheap and meant to run from a UI timer:
    - it asks the source which monitor the window is on every call;
    - it asks for that monitor's profile file when the monitor changed, when
      Invalidate was called (display or settings change) or every RecheckMs
      (a profile reassigned in the system settings);
    - it re-reads the file only when the file name or its stamp (time and
      size) changed, and reports a change only when the profile bytes did,
      so the caller rebuilds the display transform and redraws only then.
  An sRGB-equivalent monitor profile counts as none (Profile empty) but
  keeps its name; a file that is not a usable RGB profile is ignored.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgIcc;

type
  TDisplayMonitorSource = class
  public
    (* the monitor the window is on now ('' or False when unknown) *)
    function CurrentMonitor(out Id: string): Boolean; virtual; abstract;
    (* the profile file used for that monitor; False / '' when none *)
    function MonitorProfile(const Id: string; out FileName: string): Boolean; virtual; abstract;
    (* the file's bytes; the default reads the file *)
    function ReadProfile(const FileName: string; out Data: TBytes): Boolean; virtual;
    (* changes when the file changes; the default is time and size *)
    function ProfileStamp(const FileName: string): Int64; virtual;
  end;

  TDisplayProfileTracker = class
  private
    FSource: TDisplayMonitorSource;
    FOwnsSource: Boolean;
    FValid: Boolean;
    FLoaded: Boolean;
    FMonitor: string;
    FFile: string;
    FStamp: Int64;
    FLastCheck: Int64;
    FProfile: TBytes;
    FName: string;
    FReads: Integer;
  public
    RecheckMs: Int64;
    constructor Create(ASource: TDisplayMonitorSource; AOwnsSource: Boolean = True);
    destructor Destroy; override;
    (* NowMs: any millisecond clock. True when Profile changed (the name
       alone may change silently, e.g. between two sRGB profiles). *)
    function Poll(NowMs: Int64): Boolean;
    (* the next Poll asks the source again (display / settings changed) *)
    procedure Invalidate;
    property Profile: TBytes read FProfile;          (* empty = none or sRGB *)
    property ProfileName: string read FName;         (* '' = no usable profile *)
    property ProfileFile: string read FFile;
    property MonitorId: string read FMonitor;
    property FileReads: Integer read FReads;         (* for tests *)
  end;

(* 'Description (file.icm)', or '' when B is not a usable RGB profile *)
function DisplayProfileLabel(const B: TBytes; const FileName: string): string;

implementation

function TDisplayMonitorSource.ReadProfile(const FileName: string; out Data: TBytes): Boolean;
var
  FS: TFileStream;
begin
  Data := nil;
  Result := False;
  if (FileName = '') or not FileExists(FileName) then Exit;
  try
    FS := TFileStream.Create(FileName, fmOpenRead or fmShareDenyWrite);
    try
      if (FS.Size < 132) or (FS.Size > 64 * 1024 * 1024) then Exit;
      SetLength(Data, FS.Size);
      FS.ReadBuffer(Data[0], FS.Size);
      Result := True;
    finally
      FS.Free;
    end;
  except
    Data := nil;
    Result := False;
  end;
end;

function TDisplayMonitorSource.ProfileStamp(const FileName: string): Int64;
var
  SR: TSearchRec;
  DT: TDateTime;
begin
  Result := 0;
  if FileName = '' then Exit;
  if FindFirst(FileName, faAnyFile, SR) = 0 then
  begin
    Result := SR.Size;
    FindClose(SR);
  end;
  if FileAge(FileName, DT) then Result := Result xor (Round(DT * 86400000.0) shl 20);
end;

function DisplayProfileLabel(const B: TBytes; const FileName: string): string;
var
  P: TIccProfile;
begin
  Result := '';
  if not IccIsValid(B) or (IccColorSpaceOf(B) <> IccSigRGB) then Exit;
  P := TIccProfile.FromBytes(B);
  if P = nil then Exit;
  P.Free;
  Result := IccDescription(B);
  if Result = '' then Result := 'Unnamed profile';
  if IccIsSRGB(B) and (Pos('sRGB', Result) = 0) then Result := Result + ' (sRGB)';
  if FileName <> '' then Result := Result + ' (' + ExtractFileName(FileName) + ')';
end;

function SameBytes(const A, B: TBytes): Boolean;
begin
  Result := (Length(A) = Length(B)) and ((Length(A) = 0) or CompareMem(@A[0], @B[0], Length(A)));
end;

constructor TDisplayProfileTracker.Create(ASource: TDisplayMonitorSource; AOwnsSource: Boolean);
begin
  inherited Create;
  FSource := ASource;
  FOwnsSource := AOwnsSource;
  RecheckMs := 2000;
end;

destructor TDisplayProfileTracker.Destroy;
begin
  if FOwnsSource then FSource.Free;
  inherited;
end;

procedure TDisplayProfileTracker.Invalidate;
begin
  FValid := False;
end;

function TDisplayProfileTracker.Poll(NowMs: Int64): Boolean;
var
  Id, FN, NewName: string;
  Stamp: Int64;
  B, NewProfile: TBytes;
begin
  Result := False;
  if FSource = nil then Exit;
  if not FSource.CurrentMonitor(Id) then Id := '';
  if FValid and (Id = FMonitor) and (NowMs - FLastCheck < RecheckMs) and (NowMs >= FLastCheck) then Exit;
  FValid := True;
  FLastCheck := NowMs;
  FMonitor := Id;
  if not FSource.MonitorProfile(Id, FN) then FN := '';
  Stamp := FSource.ProfileStamp(FN);
  if FLoaded and (FN = FFile) and (Stamp = FStamp) then Exit;
  FLoaded := True;
  FFile := FN;
  FStamp := Stamp;
  NewProfile := nil;
  NewName := '';
  if FN <> '' then
  begin
    Inc(FReads);
    if FSource.ReadProfile(FN, B) then
    begin
      NewName := DisplayProfileLabel(B, FN);
      if (NewName <> '') and not IccIsSRGB(B) then NewProfile := B;
    end;
  end;
  Result := not SameBytes(NewProfile, FProfile);
  FProfile := NewProfile;
  FName := NewName;
end;

end.
