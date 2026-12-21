unit uMainForm;

interface

uses
  System.SysUtils, System.Types, System.UITypes, System.Classes, System.Math,
  System.Skia, FMX.Types, FMX.Controls, FMX.Forms, FMX.StdCtrls, FMX.Layouts,
  FMX.Controls.Presentation, FMX.Skia, uSkiaCustomThreadedBase,
  Yutani.Skia.ComputeShaderBase, Yutani.Skia.ComputeShaderBase.OpenGL;

type
  TParticle = packed record
    PosX, PosY: Single;
    VelX, VelY: Single;
    ColR, ColG, ColB, ColA: Single;
  end;

  TSkiaComputeViewport = class(TSkiaCustomThreadedBase)
  private
    FEngine: TSkiaComputeEngine;
    FBuffer: TSkiaComputeBuffer<TParticle>;
    FFadeKernel: TSkiaComputeKernel;
    FParticleKernel: TSkiaComputeKernel;
    FOutputImage: TSkiaComputeImage;
    FMousePos: TPointF;
    FMouseDown: Boolean;
    FInitialized: Boolean;
    FInitError: string;
    FSimTime: Single;
    FResetRequested: Boolean;
    FHudFont: ISkFont;
    FHudPaint: ISkPaint;
    procedure InitComputeOnThread;
    procedure ReleaseComputeOnThread;
    procedure UploadInitialParticles;
  protected
    procedure UpdateLogic(const DeltaTime: Double); override;
    procedure RenderEffect(const ACanvas: ISkCanvas; const ADest: TRectF; const ATime: Double); override;
    procedure MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Single); override;
    procedure MouseMove(Shift: TShiftState; X, Y: Single); override;
    procedure MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Single); override;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
    procedure ResetParticles;
  end;

  TMainForm = class(TForm)
    procedure FormCreate(Sender: TObject);
    procedure FormDestroy(Sender: TObject);
  private
    FTopBar: TLayout;
    FViewport: TSkiaComputeViewport;
    FBtnReset: TButton;
    procedure OnResetClick(Sender: TObject);
  end;

var
  MainForm: TMainForm;

implementation

{$R *.fmx}

const
  PARTICLE_COUNT = 100000;
  FADE_GLSL = '#version 430 core' + #10 + 'layout(local_size_x = 16, local_size_y = 16, local_size_z = 1) in;' + #10 + 'layout(rgba8, binding = 0) uniform image2D destImage;' + #10 + 'uniform int uWidth;' + #10 + 'uniform int uHeight;' + #10 + 'void main() {' + #10 + '    ivec2 px = ivec2(gl_GlobalInvocationID.xy);' + #10 + '    if (px.x >= uWidth || px.y >= uHeight) return;' + #10 + '    vec4 c = imageLoad(destImage, px);' + #10 + '    c.rgb *= 0.91;' + #10 + '    imageStore(destImage, px, vec4(c.rgb, 1.0));' + #10 + '}';
  PARTICLE_GLSL = '#version 430 core' + #10 + 'layout(local_size_x = 256, local_size_y = 1, local_size_z = 1) in;' + #10 + 'struct Particle { vec2 pos; vec2 vel; vec4 color; };' + #10 + 'layout(std430, binding = 0) buffer ParticleBuffer { Particle particles[]; };' + #10 + 'layout(rgba8, binding = 0) writeonly uniform image2D destImage;' + #10 + 'uniform uint  uCount;' + #10 + 'uniform float uDelta;' + #10 + 'uniform float uTime;' + #10 + 'uniform vec2  uMouse;' + #10 + 'uniform float uAttract;' + #10 +
    'uniform int   uWidth;' + #10 + 'uniform int   uHeight;' + #10 + 'void main() {' + #10 + '    uint id = gl_GlobalInvocationID.x;' + #10 + '    if (id >= uCount) return;' + #10 + '    Particle p = particles[id];' + #10 + '    vec2 d = uMouse - p.pos;' + #10 + '    float dist2 = dot(d, d) + 64.0;' + #10 + '    vec2 acc = d * (uAttract * 1800.0 / dist2);' + #10 + '    acc += vec2(sin(p.pos.y * 0.012 + uTime), cos(p.pos.x * 0.012 - uTime)) * 18.0;' + #10 + '    p.vel = (p.vel + acc * uDelta) * 0.985;' + #10
    + '    p.pos += p.vel * uDelta;' + #10 + '    if (p.pos.x < 0.0) p.pos.x += float(uWidth);' + #10 + '    if (p.pos.x >= float(uWidth)) p.pos.x -= float(uWidth);' + #10 + '    if (p.pos.y < 0.0) p.pos.y += float(uHeight);' + #10 + '    if (p.pos.y >= float(uHeight)) p.pos.y -= float(uHeight);' + #10 + '    particles[id] = p;' + #10 + '    ivec2 px = ivec2(p.pos);' + #10 + '    if (px.x >= 0 && px.x < uWidth && px.y >= 0 && px.y < uHeight)' + #10 + '        imageStore(destImage, px, vec4(p.color.rgb, 1.0));' + #10 + '}';

constructor TSkiaComputeViewport.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  HitTest := True;
  TargetFPS := 120;
  FHudFont := TSkFont.Create(TSkTypeface.MakeDefault, 15);
  FHudPaint := TSkPaint.Create;
  FHudPaint.Color := TAlphaColors.White;
  FHudPaint.AntiAlias := True;
end;

destructor TSkiaComputeViewport.Destroy;
begin
  Active := False;
  inherited;
end;

procedure TSkiaComputeViewport.InitComputeOnThread;
begin
  if FInitialized or (FInitError <> '') then
    Exit;
  try
    FEngine := CreateSkiaComputeEngine;
    if FEngine = nil then
      raise ESkiaCompute.Create('No compute backend registered.');
    if not FEngine.Initialize then
      raise ESkiaCompute.Create(FEngine.LastError);

    FBuffer := TSkiaComputeBuffer<TParticle>.Create(FEngine, PARTICLE_COUNT);
    UploadInitialParticles;

    FFadeKernel := FEngine.CreateKernel;
    if not FFadeKernel.LoadFromSource(FADE_GLSL) then
      raise ESkiaCompute.Create(FFadeKernel.LastError);

    FParticleKernel := FEngine.CreateKernel;
    if not FParticleKernel.LoadFromSource(PARTICLE_GLSL) then
      raise ESkiaCompute.Create(FParticleKernel.LastError);

    FInitialized := True;
  except
    on E: Exception do
    begin
      FInitError := E.Message;
      ReleaseComputeOnThread;
    end;
  end;
end;

procedure TSkiaComputeViewport.ReleaseComputeOnThread;
begin
  if FEngine <> nil then
    FEngine.MakeContextCurrent;
  FreeAndNil(FOutputImage);
  FreeAndNil(FParticleKernel);
  FreeAndNil(FFadeKernel);
  FreeAndNil(FBuffer);
  if FEngine <> nil then
  begin
    FEngine.Shutdown;
    FreeAndNil(FEngine);
  end;
  FInitialized := False;
end;

procedure TSkiaComputeViewport.UploadInitialParticles;
var
  Data: TArray<TParticle>;
  I: Integer;
  W, H: Single;
begin
  if FBuffer = nil then
    Exit;
  W := Max(128, Width);
  H := Max(128, Height);
  SetLength(Data, PARTICLE_COUNT);
  for I := 0 to PARTICLE_COUNT - 1 do
  begin
    Data[I].PosX := Random * W;
    Data[I].PosY := Random * H;
    Data[I].VelX := (Random - 0.5) * 40.0;
    Data[I].VelY := (Random - 0.5) * 40.0;
    Data[I].ColR := 0.5 + 0.5 * Sin(I * 0.00017);
    Data[I].ColG := 0.5 + 0.5 * Sin(I * 0.00017 + 2.094);
    Data[I].ColB := 0.5 + 0.5 * Sin(I * 0.00017 + 4.189);
    Data[I].ColA := 1.0;
  end;
  FBuffer.Upload(Data);
  FResetRequested := False;
end;

procedure TSkiaComputeViewport.ResetParticles;
begin
  FResetRequested := True;
end;

procedure TSkiaComputeViewport.UpdateLogic(const DeltaTime: Double);
begin
  FSimTime := FSimTime + Min(DeltaTime, 0.033);
end;

procedure TSkiaComputeViewport.RenderEffect(const ACanvas: ISkCanvas; const ADest: TRectF; const ATime: Double);
var
  W, H: Integer;
  Attract: Single;
  HasData: Boolean;
  Pixels: Pointer;
  ImgInfo: TSkImageInfo;
  SkImg: ISkImage;
begin
  InitComputeOnThread;
  if not FInitialized then
  begin
    ACanvas.Clear($FF0A0D14);
    ACanvas.DrawSimpleText('Compute Init Error: ' + FInitError, 16, 32, FHudFont, FHudPaint);
    Exit;
  end;

  if not FEngine.MakeContextCurrent then
    Exit;

  W := Max(64, Round(ADest.Width));
  H := Max(64, Round(ADest.Height));

  if (FOutputImage = nil) or (FOutputImage.Width <> W) or (FOutputImage.Height <> H) then
  begin
    FreeAndNil(FOutputImage);
    FOutputImage := FEngine.CreateImage(W, H, GL_RGBA8);
  end;

  if FResetRequested then
    UploadInitialParticles;

  { 1. Collect previous frame's async PBO readback while GPU is idle }
  Pixels := FOutputImage.EndAsyncReadback(HasData);
  if HasData and (Pixels <> nil) then
  begin
    ImgInfo := TSkImageInfo.Create(W, H, TSkColorType.BGRA8888, TSkAlphaType.Premul);
    SkImg := TSkImage.MakeFromRaster(ImgInfo, Pixels, W * 4);
    if SkImg <> nil then
      ACanvas.DrawImageRect(SkImg, ADest, TSkSamplingOptions.Medium);
  end
  else
    ACanvas.Clear($FF050810);

  if FMouseDown then
    Attract := 8.0
  else
    Attract := 1.0;

  { 2. Fade pass }
  FFadeKernel.Bind;
  try
    FFadeKernel.BindImageTexture(0, FOutputImage.TextureId, GL_RGBA8, GL_READ_WRITE);
    FFadeKernel.SetInt('uWidth', W);
    FFadeKernel.SetInt('uHeight', H);
    FFadeKernel.Dispatch(Cardinal((W + 15) div 16), Cardinal((H + 15) div 16));
    FFadeKernel.MemoryBarrier(GL_SHADER_IMAGE_ACCESS_BARRIER_BIT);
  finally
    FFadeKernel.Unbind;
  end;

  { 3. Particle physics + imageStore pass }
  FParticleKernel.Bind;
  try
    FBuffer.Bind(0);
    FParticleKernel.BindImageTexture(0, FOutputImage.TextureId, GL_RGBA8, GL_WRITE_ONLY);
    FParticleKernel.SetUInt('uCount', PARTICLE_COUNT);
    FParticleKernel.SetFloat('uDelta', 0.016);
    FParticleKernel.SetFloat('uTime', FSimTime);
    FParticleKernel.SetVec2('uMouse', FMousePos.X, FMousePos.Y);
    FParticleKernel.SetFloat('uAttract', Attract);
    FParticleKernel.SetInt('uWidth', W);
    FParticleKernel.SetInt('uHeight', H);
    FParticleKernel.Dispatch((PARTICLE_COUNT + 255) div 256);
    FParticleKernel.MemoryBarrier(GL_SHADER_STORAGE_BARRIER_BIT or GL_SHADER_IMAGE_ACCESS_BARRIER_BIT);
  finally
    FParticleKernel.Unbind;
  end;

  { 4. Start async PBO readback for next frame }
  FOutputImage.BeginAsyncReadback;

  ACanvas.DrawSimpleText(Format('Skia-ComputeShaderBase | %s | %d Particles | %d FPS', [FEngine.Caps.RendererName, PARTICLE_COUNT, RealFPS]), 14, 26, FHudFont, FHudPaint);

end;

procedure TSkiaComputeViewport.MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Single);
begin
  inherited;
  FMousePos := PointF(X, Y);
  FMouseDown := True;
end;

procedure TSkiaComputeViewport.MouseMove(Shift: TShiftState; X, Y: Single);
begin
  inherited;
  FMousePos := PointF(X, Y);
end;

procedure TSkiaComputeViewport.MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Single);
begin
  inherited;
  FMouseDown := False;
end;

procedure TMainForm.FormCreate(Sender: TObject);
begin
  OnDestroy := FormDestroy;
  Caption := 'Skia-ComputeShaderBase Demo';
  Width := 1280;
  Height := 720;
  Position := TFormPosition.ScreenCenter;
  FTopBar := TLayout.Create(Self);
  FTopBar.Parent := Self;
  FTopBar.Align := TAlignLayout.Top;
  FTopBar.Height := 38;
  FTopBar.Margins.Rect := RectF(8, 6, 8, 4);
  FBtnReset := TButton.Create(Self);
  FBtnReset.Parent := FTopBar;
  FBtnReset.Align := TAlignLayout.Left;
  FBtnReset.Width := 110;
  FBtnReset.Text := 'Reset Particles';
  FBtnReset.OnClick := OnResetClick;
  FViewport := TSkiaComputeViewport.Create(Self);
  FViewport.Parent := Self;
  FViewport.Align := TAlignLayout.Client;
  FViewport.Active := True;
end;

procedure TMainForm.FormDestroy(Sender: TObject);
begin
  if FViewport <> nil then
    FViewport.Active := False;
end;

procedure TMainForm.OnResetClick(Sender: TObject);
begin
  if FViewport <> nil then
    FViewport.ResetParticles;
end;

end.

