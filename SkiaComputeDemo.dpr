program SkiaComputeDemo;

uses
  System.StartUpCopy,
  System.Skia,
  FMX.Forms,
  FMX.Skia,
  uMainForm in 'uMainForm.pas' {MainForm},
  uSkiaCustomThreadedBase in 'uSkiaCustomThreadedBase.pas',
  Yutani.Skia.ComputeShaderBase in 'Yutani.Skia.ComputeShaderBase.pas',
  Yutani.Skia.ComputeShaderBase.OpenGL in 'Yutani.Skia.ComputeShaderBase.OpenGL.pas';

{$R *.res}

begin
  GlobalUseSkia := True;
  Application.Initialize;
  Application.CreateForm(TMainForm, MainForm);
  Application.Run;
end.

