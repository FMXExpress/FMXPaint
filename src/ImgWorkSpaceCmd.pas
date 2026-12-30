unit ImgWorkSpaceCmd;

(*
  FMXPaint - the macro command that sets the document's working colour
  space (ImgWorkSpace): Image > Mode > Working Space, batch jobs and the
  agent panel run it through ImgMacro.

    mode.working-space space=rgb|lab|cmyk [profile=<file.icc>]

  CMYK without a profile keeps the profile the document already has (the
  one its CMYK file came with), else FMXPaint's generic CMYK profile; a
  profile that is not a usable CMYK profile is refused. The pixels are not
  changed; only how layers mix.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, ImgCore, ImgMacro, ImgWorkSpace;

const
  WorkSpaceCommandId = 'mode.working-space';

type
  (* the command's parameters, separate from any dialog *)
  TWorkSpaceParams = record
    Space: TWorkSpace;
    ProfileFile: string;   (* CMYK only; '' = keep the document's / generic *)
  end;

function WorkSpaceParamsToMacro(const W: TWorkSpaceParams): TMacroParams;
(* sets it on Doc (no undo, no Changed); raises EMacroError *)
procedure ApplyWorkSpace(Doc: TImgDocument; const W: TWorkSpaceParams);
(* the macro space name: 'rgb', 'lab', 'cmyk' *)
function WorkSpaceKey(WS: TWorkSpace): string;

implementation

uses
  ImgCmyk;

function WorkSpaceKey(WS: TWorkSpace): string;
begin
  Result := LowerCase(WorkSpaceNames[WS]);
end;

function WorkSpaceParamsToMacro(const W: TWorkSpaceParams): TMacroParams;
begin
  Result := TMacroParams.Create;
  Result.SetStr('space', WorkSpaceKey(W.Space));
  if (W.Space = wsCmyk) and (W.ProfileFile <> '') then Result.SetStr('profile', W.ProfileFile);
end;

function ReadFileBytes(const FileName: string): TBytes;
var
  F: TFileStream;
begin
  Result := nil;
  F := TFileStream.Create(FileName, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(Result, F.Size);
    if F.Size > 0 then F.ReadBuffer(Result[0], F.Size);
  finally
    F.Free;
  end;
end;

procedure ApplyWorkSpace(Doc: TImgDocument; const W: TWorkSpaceParams);
var
  Icc: TBytes;
begin
  Icc := nil;
  if W.Space = wsCmyk then
  begin
    if W.ProfileFile <> '' then
    begin
      if not FileExists(W.ProfileFile) then
        raise EMacroError.CreateFmt('Profile not found: %s', [W.ProfileFile]);
      Icc := ReadFileBytes(W.ProfileFile);
      if not CmykProfileUsable(Icc) then
        raise EMacroError.CreateFmt('Not a usable CMYK profile: %s', [W.ProfileFile]);
    end
    else
      Icc := Doc.CmykBlendIcc;
  end;
  SetDocWorkSpace(Doc, W.Space, Icc);
end;

procedure ExecWorkSpace(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  W: TWorkSpaceParams;
begin
  if not WorkSpaceFromName(P.Str('space'), W.Space) then
    raise EMacroError.CreateFmt('Unknown working space "%s"', [P.Str('space')]);
  W.ProfileFile := '';
  if P.Has('profile') then W.ProfileFile := P.Str('profile');
  ApplyWorkSpace(Doc, W);
end;

initialization
  RegisterMacroCommand(WorkSpaceCommandId, 'Working Space', 'Mode',
    [MPStr('space', 'Space', 'rgb', 'rgb|lab|cmyk|linear'),
     MPOptional(MPStr('profile', 'CMYK profile (.icc)', ''))], ExecWorkSpace);
end.
