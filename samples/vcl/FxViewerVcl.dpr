program FxViewerVcl;

(*
  FxViewerVcl - VCL sample for the FMXPaint codecs.

  Adding FxCodecs.VCL to the project registers TAvifImage, TWebPImage,
  TPsdImage and the other classes with TPicture: TImage and
  TOpenPictureDialog then know the formats.

    FxViewerVcl [file]

  Licence: MIT.
*)

uses
  Vcl.Forms,
  FxViewerVclMain in 'FxViewerVclMain.pas';

begin
  Application.Initialize;
  Application.CreateForm(TViewerForm, ViewerForm);
  Application.Run;
end.
