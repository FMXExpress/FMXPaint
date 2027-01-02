program FMXPaint;

(*
  FMXPaint - an object-and-mask raster image editor (FMX).
*)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

{$IFDEF MSWINDOWS}
{$R 'FMXPaintVer.res' 'FMXPaintVer.rc'} (* version resource, read by the installer *)
{$ENDIF}

uses
  System.StartUpCopy,
  ImgStartLog in '..\src\ImgStartLog.pas', (* start20: first, so its time stamp is the start of unit initialization *)
  {$IFDEF MSWINDOWS}
  Winapi.Windows,
  {$ENDIF}
  System.SysUtils,
  System.Classes, (* start20 *)
  FMX.Types,
  FMX.Forms,
  ImgCore in '..\src\ImgCore.pas',
  ImgMask in '..\src\ImgMask.pas',
  ImgFilters in '..\src\ImgFilters.pas',
  ImgPaint in '..\src\ImgPaint.pas',
  ImgHeal in '..\src\ImgHeal.pas',
  ImgUndo in '..\src\ImgUndo.pas',
  ImgGif in '..\src\ImgGif.pas',
  ImgFile in '..\src\ImgFile.pas',
  ImgTransform in '..\src\ImgTransform.pas',
  ImgBrushPresets in '..\src\ImgBrushPresets.pas',
  ImgZlib in '..\src\ImgZlib.pas',
  ImgPng in '..\src\ImgPng.pas',
  ImgPsd in '..\src\ImgPsd.pas',
  ImgBlend in '..\src\ImgBlend.pas',  (* layers: blend modes *)
  ImgLayers in '..\src\ImgLayers.pas',  (* layers: groups, masks, clipping *)
  ImgLayersHi in '..\src\ImgLayersHi.pas',  (* layers: the compositor at 16 bits *)
  ImgHiPar in '..\src\ImgHiPar.pas',  (* hiperf: row-band threads for the 16-bit compositor *)
  ImgFxEdge in '..\src\ImgFxEdge.pas',  (* fxedge: the edges of strokes, shadows and glows *)
  ImgFxGlow in '..\src\ImgFxGlow.pas',  (* fxglow: inner glows and shadows, satin, gradient glows *)
  ImgFxStroke in '..\src\ImgFxStroke.pas',  (* shapestroke: stroke knockout, Classic turning stops, half-turn patterns *)
  ImgNoiseGrad in '..\src\ImgNoiseGrad.pas',  (* pat13: Photoshop's noise gradients *)
  ImgFxPrep in '..\src\ImgFxPrep.pas',  (* hifx16: layer effects prepared before the row bands *)
  ImgBatchHi in '..\src\ImgBatchHi.pas',  (* hiperf: batch at 16 bits *)
  Img8bfHi in '..\src\Img8bfHi.pas',  (* hiperf: 16-bit plug-in data *)
  ImgHealMacro in '..\src\ImgHealMacro.pas',  (* hiperf: Content-Aware Fill macro command *)
  ImgPsdLayers in '..\src\ImgPsdLayers.pas',  (* layers: PSD fidelity *)
  ImgWorkSpace in '..\src\ImgWorkSpace.pas',  (* labmix: Lab / CMYK working spaces *)
  ImgWorkSpaceAdj in '..\src\ImgWorkSpaceAdj.pas',  (* labmix: adjustments in the working space *)
  ImgLabStore in '..\src\ImgLabStore.pas',  (* lab12: Lab pixel storage in the compositors *)
  ImgLabPlane in '..\src\ImgLabPlane.pas',  (* lab13: the layers' own Lab values *)
  ImgLabFill in '..\src\ImgLabFill.pas',  (* lab13: Lab fill layers *)
  ImgLabGrad in '..\src\ImgLabGrad.pas',  (* lab14: Lab gradients *)
  ImgLabFx in '..\src\ImgLabFx.pas',
  ImgLabFillX in '..\src\ImgLabFillX.pas',  (* lab14: Lab fills *)  (* lab14: layer effects in Lab *)
  ImgLabAdj in '..\src\ImgLabAdj.pas',  (* lab14: adjustments in Lab *)
  ImgLabAdjX in '..\src\ImgLabAdjX.pas',  (* lab15: more adjustments in Lab *)
  ImgAdjVecMask in '..\src\ImgAdjVecMask.pas',  (* lab15: adjustment vector masks *)
  ImgCmykPlane in '..\src\ImgCmykPlane.pas',  (* cmykdata: each layer's own CMYK channels *)
  ImgCmykComp in '..\src\ImgCmykComp.pas',  (* cmykdata: CMYK compositing from the inks *)
  ImgCmykFill in '..\src\ImgCmykFill.pas',  (* cmyk12: CMYK fill layers in inks *)
  ImgCmykGrad in '..\src\ImgCmykGrad.pas',  (* cmyk13: CMYK gradients and patterns in inks *)
  ImgCmykFx in '..\src\ImgCmykFx.pas',  (* cmyk12: layer effects on the inks *)
  ImgCmykFxMix in '..\src\ImgCmykFxMix.pas',  (* cmyk14: Darker / Lighter Color effects on the inks *)
  ImgWorkSpaceCmd in '..\src\ImgWorkSpaceCmd.pas',  (* labmix: mode.working-space *)
  ImgLinear32 in '..\src\ImgLinear32.pas',  (* compose32: linear-light working space *)
  ImgChanBlend in '..\src\ImgChanBlend.pas',  (* compose2: per-channel blending, split special fill *)
  ImgIco in '..\src\ImgIco.pas',
  ImgTiff in '..\src\ImgTiff.pas',
  ImgFormatsExtra in '..\src\ImgFormatsExtra.pas',
  ImgWebPLossless in '..\src\ImgWebPLossless.pas',
  ImgWebPLossy in '..\src\ImgWebPLossy.pas',
  ImgWebP in '..\src\ImgWebP.pas',
  ImgWeb in '..\src\ImgWeb.pas',
  ImgFrames in '..\src\ImgFrames.pas',
  ImgChannels in '..\src\ImgChannels.pas',
  ImgAnim in '..\src\ImgAnim.pas',
  ImgTone in '..\src\ImgTone.pas',
  ImgAdjust in '..\src\ImgAdjust.pas',
  ImgPsdDesc in '..\src\ImgPsdDesc.pas', (* smartadj *)
  ImgAdjustMore in '..\src\ImgAdjustMore.pas', (* smartadj *)
  ImgAdjustPs in '..\src\ImgAdjustPs.pas', (* curvesbc *)
  ImgVibrance in '..\src\ImgVibrance.pas', (* comp12 *)
  ImgPhotoFilter in '..\src\ImgPhotoFilter.pas', (* comp12 *)
  ImgColorBalancePs in '..\src\ImgColorBalancePs.pas', (* comp12 *)
  ImgClipFill in '..\src\ImgClipFill.pas', (* comp12 *)
  ImgComp13 in '..\src\ImgComp13.pas', (* comp13 *)
  ImgPrec14 in '..\src\ImgPrec14.pas', (* prec14 *)
  ImgComp15 in '..\src\ImgComp15.pas', (* comp15 *)
  ImgHueSat in '..\src\ImgHueSat.pas', (* huesat *)
  (* ---- adjmore ---- *)
  ImgGradMap in '..\src\ImgGradMap.pas',
  ImgGradMapFx in '..\src\ImgGradMapFx.pas',
  ImgShadowHigh in '..\src\ImgShadowHigh.pas',
  ImgExposure in '..\src\ImgExposure.pas',
  ImgLevelsPs in '..\src\ImgLevelsPs.pas', (* greyadj *)
  ImgGreyMode in '..\src\ImgGreyMode.pas', (* greyadj *)
  (* ---- end adjmore ---- *)
  ImgPsdAdjMore in '..\src\ImgPsdAdjMore.pas', (* smartadj *)
  ImgSmartObj in '..\src\ImgSmartObj.pas', (* smartadj *)
  (* ---- smartplus ---- *)
  ImgSmartFx in '..\src\ImgSmartFx.pas',
  ImgSmartFx2 in '..\src\ImgSmartFx2.pas', (* smartfx2 *)
  ImgSmartWarp in '..\src\ImgSmartWarp.pas',
  ImgSelCmd in '..\src\ImgSelCmd.pas',
  (* ---- end smartplus ---- *)
  ImgHiBit in '..\src\ImgHiBit.pas',
  ImgHiPaint in '..\src\ImgHiPaint.pas',
  ImgHiHeal in '..\src\ImgHiHeal.pas',
  ImgHiFx in '..\src\ImgHiFx.pas',  (* hifx: effects and resampling at 16 bits *)
  ImgBatch in '..\src\ImgBatch.pas',
  ImgMacro in '..\src\ImgMacro.pas',
  ImgWarp in '..\src\ImgWarp.pas',
  ImgPrintLayout in '..\src\ImgPrintLayout.pas',
  ImgHeifOrient in '..\src\ImgHeifOrient.pas',
  ImgAv1Image in '..\src\ImgAv1Image.pas',
  ImgAv1Tables in '..\src\ImgAv1Tables.pas',
  ImgAv1Recon in '..\src\ImgAv1Recon.pas',
  ImgAv1Post in '..\src\ImgAv1Post.pas',
  ImgAv1Dec in '..\src\ImgAv1Dec.pas',
  ImgAv1Enc in '..\src\ImgAv1Enc.pas',
  ImgHeif in '..\src\ImgHeif.pas',
  ImgAvif in '..\src\ImgAvif.pas',
  ImgGuides in '..\src\ImgGuides.pas',
  ImgAcquire in '..\src\ImgAcquire.pas',
  ImgDib in '..\src\ImgDib.pas',
  ImgTwain in '..\src\ImgTwain.pas',
  ImgWia in '..\src\ImgWia.pas',
  ImgIcc in '..\src\ImgIcc.pas',
  ImgIccIO in '..\src\ImgIccIO.pas',
  ImgJpegDec in '..\src\ImgJpegDec.pas',
  ImgCmyk in '..\src\ImgCmyk.pas',
  ImgJpegCmyk in '..\src\ImgJpegCmyk.pas',
  ImgDisplayProfile in '..\src\ImgDisplayProfile.pas',
  ImgJpegEnc in '..\src\ImgJpegEnc.pas',
  ImgPdfCrypt in '..\src\ImgPdfCrypt.pas',
  ImgPdfParser in '..\src\ImgPdfParser.pas',
  ImgPdf in '..\src\ImgPdf.pas',
  (* ---- pdf14 ---- *)
  ImgPdfFunc in '..\src\ImgPdfFunc.pas',
  ImgPdfGlyphs in '..\src\ImgPdfGlyphs.pas',
  ImgCff in '..\src\ImgCff.pas',
  ImgType1Font in '..\src\ImgType1Font.pas',
  ImgPdfFont in '..\src\ImgPdfFont.pas',
  ImgPdfShade in '..\src\ImgPdfShade.pas',
  ImgPdfRender in '..\src\ImgPdfRender.pas',
  ImgPdfText in '..\src\ImgPdfText.pas',
  (* ---- end pdf14 ---- *)
  (* ---- pdf15 ---- *)
  ImgPdfCcitt in '..\src\ImgPdfCcitt.pas',
  ImgPdfJbig2 in '..\src\ImgPdfJbig2.pas',
  ImgPdfCMaps in '..\src\ImgPdfCMaps.pas',
  (* ---- end pdf15 ---- *)
  ImgPdfJpx in '..\src\ImgPdfJpx.pas',   (* pdf17 *)
  ImgSvgRaster in '..\src\ImgSvgRaster.pas',
  (* ---- svgplus ---- *)
  ImgSvgFilter in '..\src\ImgSvgFilter.pas',
  (* ---- end svgplus ---- *)
  ImgSvg in '..\src\ImgSvg.pas',
  (* AI (Effects > AI) *)
  ImgJson in '..\src\ImgJson.pas',
  ImgAi in '..\src\ImgAi.pas',
  ImgAiReplicate in '..\src\ImgAiReplicate.pas',
  ImgSse in '..\src\ImgSse.pas', (* chat21 *)
  ImgAgent in '..\src\ImgAgent.pas',
  ImgMarkdown in '..\src\ImgMarkdown.pas', (* ui20 *)
  ImgOnnx in '..\src\ImgOnnx.pas',
  FPBridge in 'FPBridge.pas',
  FPCanvas in 'FPCanvas.pas',
  FPTools in 'FPTools.pas',
  FPDialogs in 'FPDialogs.pas',
  FPBrushPanel in 'FPBrushPanel.pas',
  FPPlugins in 'FPPlugins.pas',
  FPImageMap in 'FPImageMap.pas',
  FPFrames in 'FPFrames.pas',
  FPChannels in 'FPChannels.pas',
  FPAnimation in 'FPAnimation.pas',
  FPGifOpen in 'FPGifOpen.pas',
  FPTone in 'FPTone.pas',
  FPAdjust in 'FPAdjust.pas',
  FPAdjustMore in 'FPAdjustMore.pas', (* smartadj *)
  FPHueSat in 'FPHueSat.pas', (* huesat *)
  FPGradMap in 'FPGradMap.pas', (* adjmore *)
  FPShadowHigh in 'FPShadowHigh.pas', (* adjmore *)
  FPSmartObj in 'FPSmartObj.pas', (* smartadj *)
  FPShapePaint in 'FPShapePaint.pas', (* shapemask *)
  FPHiBit in 'FPHiBit.pas',
  FPMixing in 'FPMixing.pas', (* layers: Lab mixing, text gamma *)
  FPBrowser in 'FPBrowser.pas',
  FPMacro in 'FPMacro.pas',
  FPWarp in 'FPWarp.pas',
  FPPrint in 'FPPrint.pas',
  FP8bf in 'FP8bf.pas',
  FPOsCodecs in 'FPOsCodecs.pas',
  FPGuides in 'FPGuides.pas',
  FPTwainWin in 'FPTwainWin.pas',
  FPWiaCom in 'FPWiaCom.pas',
  FPAcquire in 'FPAcquire.pas',
  FPColour in 'FPColour.pas',
  FPHeal in 'FPHeal.pas',
  FPPdfSvg in 'FPPdfSvg.pas',
  FPAiNet in 'FPAiNet.pas',
  FPAi in 'FPAi.pas',
  FPAgent in 'FPAgent.pas',
  FPMarkdown in 'FPMarkdown.pas', (* ui20 *)
  FPMenuNative in 'FPMenuNative.pas', (* chat21 *)
  (* ---- livetext ---- *)
  ImgEngineData in '..\src\ImgEngineData.pas',
  ImgTextLayer in '..\src\ImgTextLayer.pas',
  ImgPsdText in '..\src\ImgPsdText.pas',
  ImgPsdTxt2 in '..\src\ImgPsdTxt2.pas', (* text18 *)
  ImgTextCmds in '..\src\ImgTextCmds.pas',
  FPTextRender in 'FPTextRender.pas',
  FPTextEdit in 'FPTextEdit.pas',
  (* ---- end livetext ---- *)
  (* ---- textplus ---- *)
  ImgTextBidi in '..\src\ImgTextBidi.pas',
  ImgOtKern in '..\src\ImgOtKern.pas',
  ImgUniCompose in '..\src\ImgUniCompose.pas',
  ImgOtGsub in '..\src\ImgOtGsub.pas', (* rtl14 *)
  ImgGlyphOutline in '..\src\ImgGlyphOutline.pas', (* rtl14 *)
  ImgTextShape in '..\src\ImgTextShape.pas', (* text15 *)
  ImgTxGrapheme in '..\src\ImgTxGrapheme.pas', (* rtl14 *)
  ImgTextWarp in '..\src\ImgTextWarp.pas',
  ImgTextGeom in '..\src\ImgTextGeom.pas',
  FPTextWarp in 'FPTextWarp.pas',
  (* ---- end textplus ---- *)
  (* ---- text4 ---- *)
  ImgFontFiles in '..\src\ImgFontFiles.pas',
  FPFontFiles in 'FPFontFiles.pas',
  (* ---- end text4 ---- *)
  (* ---- fxpsd: layer effects ---- *)
  ImgLayerFx in '..\src\ImgLayerFx.pas',
  ImgFxBevel in '..\src\ImgFxBevel.pas', (* fxbevel *)
  ImgLayerFxPsd in '..\src\ImgLayerFxPsd.pas',
  ImgPsdVector in '..\src\ImgPsdVector.pas',
  ImgVecMask in '..\src\ImgVecMask.pas', (* vecshape *)
  ImgVecFill in '..\src\ImgVecFill.pas', (* vecshape *)
  ImgLayerFxCmd in '..\src\ImgLayerFxCmd.pas',
  ImgAdjustCmd in '..\src\ImgAdjustCmd.pas', (* adjmacro *)
  ImgMaskCmd in '..\src\ImgMaskCmd.pas', (* maskcmd *)
  (* ---- maskfeather ---- *)
  ImgMaskFx in '..\src\ImgMaskFx.pas',
  FPMaskProps in 'FPMaskProps.pas',
  (* ---- end maskfeather ---- *)
  (* ---- blendopt ---- *)
  ImgBlendOpts in '..\src\ImgBlendOpts.pas',
  ImgBlendOptsCmd in '..\src\ImgBlendOptsCmd.pas',
  (* ---- end blendopt ---- *)
  (* ---- shapeedit ---- *)
  ImgShapeEdit in '..\src\ImgShapeEdit.pas',
  ImgArtboard in '..\src\ImgArtboard.pas', (* shapemask *)
  ImgShapeMask in '..\src\ImgShapeMask.pas', (* shapemask *)
  ImgShapeMaskCmd in '..\src\ImgShapeMaskCmd.pas', (* shapemask *)
  FPGradEdit in 'FPGradEdit.pas',
  FPContourEdit in 'FPContourEdit.pas',
  FPShapeProps in 'FPShapeProps.pas',
  (* ---- end shapeedit ---- *)
  FPLayerFx in 'FPLayerFx.pas',
  (* ---- end fxpsd ---- *)
  (* ---- smartui ---- *)
  ImgLiquify in '..\src\ImgLiquify.pas',
  ImgSmartUiCmd in '..\src\ImgSmartUiCmd.pas',
  FPLiquify in 'FPLiquify.pas',
  FPArtboard in 'FPArtboard.pas',
  (* ---- end smartui ---- *)
  (* ---- frame12 ---- *)
  ImgFrameHook in '..\src\ImgFrameHook.pas',
  ImgFrame in '..\src\ImgFrame.pas',
  ImgFrameCmd in '..\src\ImgFrameCmd.pas',
  ImgSmartPlace in '..\src\ImgSmartPlace.pas', (* smart13 *)
  ImgSmartResample in '..\src\ImgSmartResample.pas', (* smart15 *)
  ImgSmartSh in '..\src\ImgSmartSh.pas', (* smart13 *)
  ImgFrameSmart in '..\src\ImgFrameSmart.pas', (* smart13 *)
  ImgPsdGuides in '..\src\ImgPsdGuides.pas',
  ImgArtboardPresets in '..\src\ImgArtboardPresets.pas',
  ImgArtboardCmd in '..\src\ImgArtboardCmd.pas',
  FPFrameTool in 'FPFrameTool.pas',
  (* ---- end frame12 ---- *)
  FPMain in 'FPMain.pas';

(* Wine's Direct2D is incomplete: FMX then draws nothing for bitmaps and
   styled controls. Detect Wine via ntdll's wine_get_version export and fall
   back to the GDI+ canvas there, unless FMXPAINT_D2D=1 forces Direct2D. *)
function RunningUnderWine: Boolean;
{$IFDEF MSWINDOWS}
var
  H: HMODULE;
begin
  H := GetModuleHandle('ntdll.dll');
  Result := (H <> 0) and (GetProcAddress(H, 'wine_get_version') <> nil);
end;
{$ELSE}
begin
  Result := False;
end;
{$ENDIF}

(* ---- start20: start-up log (FMXPAINT_STARTLOG=1): the first idle turn
   of the message loop comes after the first paint of the main window ---- *)
type
  TStartIdle = class
    class procedure Idle(Sender: TObject; var Done: Boolean);
  end;

class procedure TStartIdle.Idle(Sender: TObject; var Done: Boolean);
begin
  Application.OnIdle := nil;
  StartMark('first idle: main window shown and painted');
  StartLogFlush;
end;
(* ---- end start20 ---- *)

begin
  StartMark('units initialised'); (* start20 *)
  ReportMemoryLeaksOnShutdown := False;
  if RunningUnderWine and (GetEnvironmentVariable('FMXPAINT_D2D') <> '1') then
  begin
    GlobalUseDirect2D := False;
    GlobalUseGPUCanvas := False;
  end;
  HiParallelInstall(0); (* hiperf: the 16-bit compositor on every CPU *)
  Application.Initialize;
  Application.Title := 'FMXPaint';
  StartMark('Application.Initialize done'); (* start20 *)
  Application.CreateForm(TMainForm, MainForm);
  (* ---- start20: the first message-loop turn after the form was shown ---- *)
  StartMark('CreateForm done');
  if StartLogOn then
  begin
    TThread.ForceQueue(nil, procedure
      begin
        StartMark('message loop running');
      end);
    Application.OnIdle := TStartIdle.Idle;
  end;
  (* ---- end start20 ---- *)
  Application.Run;
end.
