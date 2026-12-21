unit Yutani.Skia.ComputeShaderBase.OpenGL;

{*******************************************************************************
  SkiaCompute4Delphi - Windows offscreen OpenGL 4.3 compute backend.
 *  Author : Lara Miriam Tamy Reschke / LamitaOne
  The Skia counterpart of Yutani.Raylib.ComputeShaderBase.OpenGL.pas.
  Where the Raylib backend hooks Raylib's ACTIVE WGL context, this unit
  creates its OWN offscreen context exactly like the reference component
  uSkiaGPULiquid.pas does: a hidden WS_POPUP window + ChoosePixelFormat +
  a temporary GL 1.x context, then wglCreateContextAttribsARB with a 4.3
  core profile. No sharing with any host context - the compute world is
  fully self-contained and thread-affine to the render thread that
  called TSkiaComputeEngineOpenGL.Initialize.

  All GL 4.3 entry points are resolved dynamically with
  wglGetProcAddress, falling back to GetProcAddress('opengl32.dll') for
  GL 1.x core exports (glActiveTexture additionally falls back to
  LoadLibrary + GetProcAddress because some Windows installs do not
  expose it through either path until a context exists) - the proven
  loader pattern of uSkiaGPULiquid.pas and uDataSetGPUFilter.pas.

  Public API (identical on every backend, from the base unit):
    TSkiaComputeEngineOpenGL - offscreen context owner + object factory
    TSkiaComputeKernelOpenGL - LoadFromSource/LoadFromFile, Bind/Unbind,
                               SetInt/SetUInt/SetFloat/SetVec2/3/4/SetMat4
                               (cached uniforms), BindImageTexture,
                               BindSamplerTexture, Dispatch,
                               MemoryBarrier.
    TSkiaComputeImageOpenGL - RGBA8 image2D output + async PBO ping-pong
                               readback (glGetTexImage into alternating
                               GL_PIXEL_PACK_BUFFERs).
    TSkiaBufferOpenGL       - SSBO backing TSkiaComputeBuffer<T>, with
                               Int64 counts and GPU-side ClearToZero via
                               glClearBufferData.

  Registers the engine class 'OpenGL' with the base unit at unit
  initialization; application code just calls CreateSkiaComputeEngine on
  its render thread.

  Win64 target required for buffers above 2 GB: NativeInt is 32-bit on
  Win32 and the glBufferData size argument would overflow.
*******************************************************************************}

interface

uses
  System.SysUtils,
  System.Generics.Collections,
  Winapi.Windows,
  Yutani.Skia.ComputeShaderBase;

const
  { GL constants needed by users of this unit; values verified against
    the Khronos glcorearb.h registry. The GL-aligned usage/barrier/
    access/format constants for the public API defaults live in the base
    unit. }
  GL_COMPUTE_SHADER                     = $91B9;
  GL_COMPILE_STATUS                     = $8B81;
  GL_LINK_STATUS                        = $8B82;
  GL_INFO_LOG_LENGTH                    = $8B84;
  GL_TRUE                               = 1;
  GL_FALSE                              = 0;
  GL_NO_ERROR                           = 0;

  GL_SHADER_STORAGE_BUFFER              = $90D2;
  GL_SHADER_STORAGE_BARRIER_BIT         = $00002000;
  GL_SHADER_IMAGE_ACCESS_BARRIER_BIT    = $00000020;
  GL_BUFFER_UPDATE_BARRIER_BIT          = $00000200;
  GL_TEXTURE_FETCH_BARRIER_BIT          = $00000008;

  GL_STREAM_DRAW                        = $88E0;
  GL_STATIC_DRAW                        = $88E4;
  GL_DYNAMIC_DRAW                       = $88E8;
  GL_DYNAMIC_COPY                       = $88EA;

  GL_MAP_READ_BIT                       = $0001;
  GL_MAP_WRITE_BIT                      = $0002;
  GL_MAP_INVALIDATE_BUFFER_BIT          = $0008;

  GL_READ_ONLY                          = $88B8;
  GL_WRITE_ONLY                         = $88B9;
  GL_READ_WRITE                         = $88BA;

  GL_RGBA8                              = $8058;
  GL_RG16F                              = $822F;
  GL_TEXTURE_2D                         = $0DE1;
  GL_BGRA                                = $80E1;
  GL_UNSIGNED_BYTE                      = $1401;
  GL_RED_INTEGER                        = $8D94;
  GL_UNSIGNED_INT                       = $1405;
  GL_R32UI                              = $8234;
  GL_PIXEL_PACK_BUFFER                  = $88EB;
  GL_STREAM_READ                        = $88E1;
  GL_LINEAR                             = $2601;
  GL_NEAREST                            = $2600;
  GL_TEXTURE_MIN_FILTER                 = $2801;
  GL_TEXTURE_MAG_FILTER                 = $2800;
  GL_TEXTURE_WRAP_S                     = $2802;
  GL_TEXTURE_WRAP_T                     = $2803;
  GL_CLAMP_TO_EDGE                      = $812F;
  GL_TEXTURE0                           = $84C0;
  GL_UNPACK_ALIGNMENT                   = $0CF5;

  GL_MAX_COMPUTE_WORK_GROUP_COUNT       = $91BE;
  GL_MAX_COMPUTE_WORK_GROUP_SIZE        = $91BF;
  GL_MAX_COMPUTE_WORK_GROUP_INVOCATIONS = $90EB;
  GL_MAX_SHADER_STORAGE_BLOCK_SIZE      = $90C0;
  GL_MAX_IMAGE_UNITS                    = $88F2;
  GL_RENDERER                           = $1F01;
  GL_VENDOR                             = $1F00;

type
  { Concrete OpenGL 4.3 compute engine: owns the hidden window, the DC
    and the 4.3 core context, resolves all entry points and acts as the
    factory for kernels, buffers and images. }
  TSkiaComputeEngineOpenGL = class(TSkiaComputeEngine)
  private
    FWnd: HWND;
    FDC: HDC;
    FGL: HGLRC;
    FInitialized: Boolean;
    FFailed: Boolean;
  public
    constructor Create;
    destructor Destroy; override;

    function Initialize: Boolean; override;
    procedure Shutdown; override;
    function MakeContextCurrent: Boolean; override;
    procedure ReleaseContext; override;
    function ContextIsCurrent: Boolean; override;
    function CreateKernel: TSkiaComputeKernel; override;
    function CreateBuffer: TSkiaComputeBufferBase; override;
    function CreateImage(AWidth, AHeight: Integer;
      AFormat: Cardinal = GL_RGBA8): TSkiaComputeImage; override;
  end;

  { Concrete OpenGL 4.3 compute kernel (shader program). }
  TSkiaComputeKernelOpenGL = class(TSkiaComputeKernel)
  private
    FProgram: Cardinal;
    FUniformCache: TDictionary<string, Integer>; // name -> location
    function GetUniformLocation(const AName: string): Integer;
    function CompileAndLink(const ASource: UTF8String; out AError: string): Boolean;
    procedure ReleaseProgram;
  public
    constructor Create;
    destructor Destroy; override;

    function LoadFromSource(const ASource: string): Boolean; override;
    function LoadFromFile(const AFileName: string): Boolean; override;

    procedure Bind; override;
    procedure Unbind; override;

    function SetInt(const AName: string; AValue: Integer): Boolean; override;
    function SetUInt(const AName: string; AValue: Cardinal): Boolean; override;
    function SetFloat(const AName: string; AValue: Single): Boolean; override;
    function SetVec2(const AName: string; AX, AY: Single): Boolean; override;
    function SetVec3(const AName: string; AX, AY, AZ: Single): Boolean; override;
    function SetVec4(const AName: string; AX, AY, AZ, AW: Single): Boolean; override;
    function SetMat4(const AName: string; const AValue: array of Single): Boolean; override;

    function BindImageTexture(AUnit: Cardinal; ATextureId: Cardinal;
      AFormat: Cardinal = GL_RGBA8;
      AAccess: Cardinal = GL_WRITE_ONLY): Boolean; override;
    function BindSamplerTexture(AUnit: Cardinal; ATextureId: Cardinal): Boolean; override;

    procedure Dispatch(AGroupsX: Cardinal; AGroupsY: Cardinal = 1;
      AGroupsZ: Cardinal = 1); override;

    procedure MemoryBarrier(ABarriers: Cardinal = GL_SHADER_STORAGE_BARRIER_BIT or
      GL_SHADER_IMAGE_ACCESS_BARRIER_BIT); override;

    { GL program object name (0 before a successful Load). }
    property ProgramId: Cardinal read FProgram;
  end;

  { Concrete OpenGL SSBO backing TSkiaComputeBuffer<T>. Int64 counts; a
    second Allocate destroys the previous GPU buffer first so changing
    particle counts stays cheap. }
  TSkiaBufferOpenGL = class(TSkiaComputeBufferBase)
  private
    FBufferId: Cardinal; // GL buffer object name
  public
    constructor Create;
    destructor Destroy; override;

    procedure Allocate(ACount: Int64; AUsage: Cardinal); override;
    procedure Bind(ABindingIndex: Cardinal); override;
    procedure Upload(const AData); override;
    procedure UploadSlice(AStartIndex, ACount: Int64; const AData); override;
    procedure Download(AStartIndex, ACount: Int64; out AData); override;
    function MapWrite: Pointer; override;
    procedure Unmap; override;
    procedure ClearToZero; override;

    { GL buffer object name (0 before Allocate). }
    property BufferId: Cardinal read FBufferId;
  end;

  { Concrete OpenGL compute image: RGBA8 (or RG16F) texture written via
    image2D, read back through two alternating GL_PIXEL_PACK_BUFFERs so
    the glGetTexImage DMA of frame N overlaps with the compute work of
    frame N+1. The host buffer holds BGRA8 data ready for
    TSkImage.MakeFromRaster (TSkColorType.BGRA8888). }
  TSkiaComputeImageOpenGL = class(TSkiaComputeImage)
  private
    FTextureId: Cardinal;
    FPBOs: array[0..1] of Cardinal;
    FPBOSize: NativeInt;
    FPBOIndex: Integer;    // PBO we issue glGetTexImage into THIS frame
    FPBOHasData: Boolean;  // False until at least one transfer completed
    FHostBuffer: TBytes;   // Collected BGRA8 pixels of the previous frame
    procedure CreateResources;
    procedure DestroyResources;
  public
    constructor Create(AWidth, AHeight: Integer; AFormat: Cardinal);
    destructor Destroy; override;

    function BeginAsyncReadback: Boolean; override;
    function EndAsyncReadback(out AHasData: Boolean): Pointer; override;
    function TextureId: Cardinal; override;
  end;

{ True when the OpenGL 4.3 compute entry points are loaded and this
  unit's context is current on the calling thread. }
function SkiaComputeOpenGLReady: Boolean;

{ Exposes the raw GL error code for advanced use by other units. }
function GL_SK_GetError: Cardinal;

{ Name of the GPU renderer reported by the active driver ('' before
  Initialize) - cached at Initialize time because glGetString must be
  called with a current context. }
function SkiaComputeOpenGLRenderer: string;

implementation

uses
  System.Classes;

{ wgl / GL 1.x static imports from opengl32.dll. }
function wglGetProcAddress(name: PAnsiChar): Pointer; stdcall; external 'opengl32.dll';
function wglCreateContext(hdc: HDC): HGLRC; stdcall; external 'opengl32.dll';
function wglDeleteContext(hglrc: HGLRC): BOOL; stdcall; external 'opengl32.dll';
function wglMakeCurrent(hdc: HDC; hglrc: HGLRC): BOOL; stdcall; external 'opengl32.dll';
function wglGetCurrentContext: HGLRC; stdcall; external 'opengl32.dll';

procedure glGenTextures(n: Integer; textures: PCardinal); stdcall; external 'opengl32.dll';
procedure glDeleteTextures(n: Integer; textures: PCardinal); stdcall; external 'opengl32.dll';
procedure glBindTexture(target: Cardinal; texture: Cardinal); stdcall; external 'opengl32.dll';
procedure glTexParameteri(target: Cardinal; pname: Cardinal; param: Integer); stdcall; external 'opengl32.dll';
procedure glGetTexImage(target: Cardinal; level: Integer; format: Cardinal; type_: Cardinal; pixels: Pointer); stdcall; external 'opengl32.dll';

const
  WGL_CONTEXT_MAJOR_VERSION_ARB     = $2091;
  WGL_CONTEXT_MINOR_VERSION_ARB     = $2092;
  WGL_CONTEXT_PROFILE_MASK_ARB      = $9126;
  WGL_CONTEXT_CORE_PROFILE_BIT_ARB   = $00000001;
  GL43_ATTRIBS: array[0..6] of Integer = (WGL_CONTEXT_MAJOR_VERSION_ARB, 4,
    WGL_CONTEXT_MINOR_VERSION_ARB, 3, WGL_CONTEXT_PROFILE_MASK_ARB,
    WGL_CONTEXT_CORE_PROFILE_BIT_ARB, 0);

type
  PFNWGLCREATECONTEXTATTRIBSARBPROC = function(hDC: HDC; hShareContext: HGLRC;
    const attribList: PInteger): HGLRC; stdcall;

  { Entry point signatures - the GL 4.3 compute set plus the GL 1.x
    helpers this unit needs. stdcall matches the Windows GL ABI. }
  TPFN_glCreateShader         = function(shaderType: Cardinal): Cardinal; stdcall;
  TPFN_glShaderSource         = procedure(shader: Cardinal; count: Integer; str: PPAnsiChar; len: PInteger); stdcall;
  TPFN_glCompileShader        = procedure(shader: Cardinal); stdcall;
  TPFN_glGetShaderiv          = procedure(shader: Cardinal; pname: Cardinal; params: PInteger); stdcall;
  TPFN_glGetShaderInfoLog     = procedure(shader: Cardinal; bufSize: Integer; length: PInteger; infoLog: PAnsiChar); stdcall;
  TPFN_glCreateProgram        = function: Cardinal; stdcall;
  TPFN_glAttachShader         = procedure(programObj: Cardinal; shader: Cardinal); stdcall;
  TPFN_glLinkProgram          = procedure(programObj: Cardinal); stdcall;
  TPFN_glGetProgramiv         = procedure(programObj: Cardinal; pname: Cardinal; params: PInteger); stdcall;
  TPFN_glGetProgramInfoLog    = procedure(programObj: Cardinal; bufSize: Integer; length: PInteger; infoLog: PAnsiChar); stdcall;
  TPFN_glUseProgram           = procedure(programObj: Cardinal); stdcall;
  TPFN_glDeleteProgram        = procedure(programObj: Cardinal); stdcall;
  TPFN_glDeleteShader         = procedure(shader: Cardinal); stdcall;
  TPFN_glDispatchCompute      = procedure(num_groups_x, num_groups_y, num_groups_z: Cardinal); stdcall;
  TPFN_glMemoryBarrier        = procedure(barriers: Cardinal); stdcall;
  TPFN_glGenBuffers           = procedure(n: Integer; buffers: PCardinal); stdcall;
  TPFN_glDeleteBuffers        = procedure(n: Integer; buffers: PCardinal); stdcall;
  TPFN_glBindBuffer           = procedure(target: Cardinal; buffer: Cardinal); stdcall;
  TPFN_glBufferData           = procedure(target: Cardinal; size: NativeInt; data: Pointer; usage: Cardinal); stdcall;
  TPFN_glBufferSubData        = procedure(target: Cardinal; offset: NativeInt; size: NativeInt; data: Pointer); stdcall;
  TPFN_glBindBufferBase       = procedure(target: Cardinal; index: Cardinal; buffer: Cardinal); stdcall;
  TPFN_glMapBufferRange       = function(target: Cardinal; offset: NativeInt; length: NativeInt; access: Cardinal): Pointer; stdcall;
  TPFN_glUnmapBuffer          = function(target: Cardinal): Byte; stdcall;
  TPFN_glBindImageTexture     = procedure(unit_: Cardinal; texture: Cardinal; level: Integer; layered: Byte; layer: Integer; access: Cardinal; format: Cardinal); stdcall;
  TPFN_glGetUniformLocation   = function(programObj: Cardinal; name: PAnsiChar): Integer; stdcall;
  TPFN_glUniform1i            = procedure(location: Integer; v: Integer); stdcall;
  TPFN_glUniform1ui           = procedure(location: Integer; v: Cardinal); stdcall;
  TPFN_glUniform1f            = procedure(location: Integer; v: Single); stdcall;
  TPFN_glUniform2f            = procedure(location: Integer; x: Single; y: Single); stdcall;
  TPFN_glUniform3f            = procedure(location: Integer; x, y, z: Single); stdcall;
  TPFN_glUniform4f            = procedure(location: Integer; x, y, z, w: Single); stdcall;
  TPFN_glUniformMatrix4fv     = procedure(location: Integer; count: Integer; transpose: Byte; value: PSingle); stdcall;
  TPFN_glGetIntegeri_v        = procedure(target: Cardinal; index: Cardinal; data: PInteger); stdcall;
  TPFN_glGetIntegerv          = procedure(pname: Cardinal; params: PInteger); stdcall;
  TPFN_glGetError             = function: Cardinal; stdcall;
  TPFN_glGetBufferSubData     = procedure(target: Cardinal; offset: NativeInt; size: NativeInt; data: Pointer); stdcall;
  TPFN_glClearBufferData      = procedure(target: Cardinal; internalformat: Cardinal; format: Cardinal; type_: Cardinal; data: Pointer); stdcall;
  TPFN_glTexStorage2D         = procedure(target: Cardinal; levels: Integer; internalformat: Cardinal; width, height: Integer); stdcall;
  TPFN_glActiveTexture        = procedure(texture: Cardinal); stdcall;
  TPFN_glGetString            = function(name: Cardinal): PAnsiChar; stdcall;

var
  glCreateShader: TPFN_glCreateShader = nil;
  glShaderSource: TPFN_glShaderSource = nil;
  glCompileShader: TPFN_glCompileShader = nil;
  glGetShaderiv: TPFN_glGetShaderiv = nil;
  glGetShaderInfoLog: TPFN_glGetShaderInfoLog = nil;
  glCreateProgram: TPFN_glCreateProgram = nil;
  glAttachShader: TPFN_glAttachShader = nil;
  glLinkProgram: TPFN_glLinkProgram = nil;
  glGetProgramiv: TPFN_glGetProgramiv = nil;
  glGetProgramInfoLog: TPFN_glGetProgramInfoLog = nil;
  glUseProgram: TPFN_glUseProgram = nil;
  glDeleteProgram: TPFN_glDeleteProgram = nil;
  glDeleteShader: TPFN_glDeleteShader = nil;
  glDispatchCompute: TPFN_glDispatchCompute = nil;
  glMemoryBarrier: TPFN_glMemoryBarrier = nil;
  glGenBuffers: TPFN_glGenBuffers = nil;
  glDeleteBuffers: TPFN_glDeleteBuffers = nil;
  glBindBuffer: TPFN_glBindBuffer = nil;
  glBufferData: TPFN_glBufferData = nil;
  glBufferSubData: TPFN_glBufferSubData = nil;
  glBindBufferBase: TPFN_glBindBufferBase = nil;
  glMapBufferRange: TPFN_glMapBufferRange = nil;
  glUnmapBuffer: TPFN_glUnmapBuffer = nil;
  glBindImageTexture: TPFN_glBindImageTexture = nil;
  glGetUniformLocation: TPFN_glGetUniformLocation = nil;
  glUniform1i: TPFN_glUniform1i = nil;
  glUniform1ui: TPFN_glUniform1ui = nil;
  glUniform1f: TPFN_glUniform1f = nil;
  glUniform2f: TPFN_glUniform2f = nil;
  glUniform3f: TPFN_glUniform3f = nil;
  glUniform4f: TPFN_glUniform4f = nil;
  glUniformMatrix4fv: TPFN_glUniformMatrix4fv = nil;
  glGetIntegeri_v: TPFN_glGetIntegeri_v = nil;
  glGetIntegerv: TPFN_glGetIntegerv = nil;
  glGetError: TPFN_glGetError = nil;
  glGetBufferSubData: TPFN_glGetBufferSubData = nil;
  glClearBufferData: TPFN_glClearBufferData = nil;
  glTexStorage2D: TPFN_glTexStorage2D = nil;
  glActiveTexture: TPFN_glActiveTexture = nil;
  glGetString: TPFN_glGetString = nil;

  GLEntriesLoaded: Boolean = False;
  CachedRenderer: string = '';

{ -------------------------------------------------------------------------- }
{ Entry point loading                                                         }
{ -------------------------------------------------------------------------- }

{ Resolve one entry point: wglGetProcAddress first (GL 2+ exports live in
  the driver ICD), GetProcAddress(opengl32.dll) as fallback (GL 1.x core
  exports). Returns nil when both fail. }
function GetProcGL(const AName: AnsiString): Pointer;
begin
  Result := wglGetProcAddress(PAnsiChar(AName));
  if Result = nil then
    Result := GetProcAddress(GetModuleHandleA('opengl32.dll'), PAnsiChar(AName));
end;

{ Loads the full GL 4.3 compute entry set. REQUIRES a current context on
  the calling thread - wglGetProcAddress only resolves driver ICD exports
  while a context is bound. glActiveTexture additionally falls back to
  LoadLibrary+GetProcAddress because on some Windows systems neither the
  static import nor wglGetProcAddress exposes it (the DLL forwards it via
  the ICD; see uSkiaGPULiquid.pas v0.2 changelog). }
function LoadOpenGL43EntryPoints: Boolean;
begin
  if GLEntriesLoaded then
    Exit(True);

  glCreateShader := GetProcGL('glCreateShader');
  glShaderSource := GetProcGL('glShaderSource');
  glCompileShader := GetProcGL('glCompileShader');
  glGetShaderiv := GetProcGL('glGetShaderiv');
  glGetShaderInfoLog := GetProcGL('glGetShaderInfoLog');
  glCreateProgram := GetProcGL('glCreateProgram');
  glAttachShader := GetProcGL('glAttachShader');
  glLinkProgram := GetProcGL('glLinkProgram');
  glGetProgramiv := GetProcGL('glGetProgramiv');
  glGetProgramInfoLog := GetProcGL('glGetProgramInfoLog');
  glUseProgram := GetProcGL('glUseProgram');
  glDeleteProgram := GetProcGL('glDeleteProgram');
  glDeleteShader := GetProcGL('glDeleteShader');
  glDispatchCompute := GetProcGL('glDispatchCompute');
  glMemoryBarrier := GetProcGL('glMemoryBarrier');
  glGenBuffers := GetProcGL('glGenBuffers');
  glDeleteBuffers := GetProcGL('glDeleteBuffers');
  glBindBuffer := GetProcGL('glBindBuffer');
  glBufferData := GetProcGL('glBufferData');
  glBufferSubData := GetProcGL('glBufferSubData');
  glBindBufferBase := GetProcGL('glBindBufferBase');
  glMapBufferRange := GetProcGL('glMapBufferRange');
  glUnmapBuffer := GetProcGL('glUnmapBuffer');
  glBindImageTexture := GetProcGL('glBindImageTexture');
  glGetUniformLocation := GetProcGL('glGetUniformLocation');
  glUniform1i := GetProcGL('glUniform1i');
  glUniform1ui := GetProcGL('glUniform1ui');
  glUniform1f := GetProcGL('glUniform1f');
  glUniform2f := GetProcGL('glUniform2f');
  glUniform3f := GetProcGL('glUniform3f');
  glUniform4f := GetProcGL('glUniform4f');
  glUniformMatrix4fv := GetProcGL('glUniformMatrix4fv');
  glGetIntegeri_v := GetProcGL('glGetIntegeri_v');
  glGetIntegerv := GetProcGL('glGetIntegerv');
  glGetError := GetProcGL('glGetError');
  glGetBufferSubData := GetProcGL('glGetBufferSubData');
  glClearBufferData := GetProcGL('glClearBufferData');
  glTexStorage2D := GetProcGL('glTexStorage2D');
  glGetString := GetProcGL('glGetString');
  glActiveTexture := GetProcGL('glActiveTexture');
  if not Assigned(glActiveTexture) then
    glActiveTexture := GetProcAddress(LoadLibraryA('opengl32.dll'), 'glActiveTexture');

  GLEntriesLoaded := (wglGetCurrentContext <> 0)
    and Assigned(glCreateShader)
    and Assigned(glShaderSource)
    and Assigned(glCompileShader)
    and Assigned(glGetShaderiv)
    and Assigned(glGetShaderInfoLog)
    and Assigned(glCreateProgram)
    and Assigned(glAttachShader)
    and Assigned(glLinkProgram)
    and Assigned(glGetProgramiv)
    and Assigned(glGetProgramInfoLog)
    and Assigned(glUseProgram)
    and Assigned(glDeleteProgram)
    and Assigned(glDeleteShader)
    and Assigned(glDispatchCompute)
    and Assigned(glMemoryBarrier)
    and Assigned(glGenBuffers)
    and Assigned(glDeleteBuffers)
    and Assigned(glBindBuffer)
    and Assigned(glBufferData)
    and Assigned(glBufferSubData)
    and Assigned(glBindBufferBase)
    and Assigned(glMapBufferRange)
    and Assigned(glUnmapBuffer)
    and Assigned(glBindImageTexture)
    and Assigned(glGetUniformLocation)
    and Assigned(glUniform1i)
    and Assigned(glUniform1ui)
    and Assigned(glUniform1f)
    and Assigned(glUniform2f)
    and Assigned(glUniform3f)
    and Assigned(glUniform4f)
    and Assigned(glUniformMatrix4fv)
    and Assigned(glGetIntegeri_v)
    and Assigned(glGetIntegerv)
    and Assigned(glGetError)
    and Assigned(glGetBufferSubData)
    and Assigned(glClearBufferData)
    and Assigned(glTexStorage2D)
    and Assigned(glActiveTexture)
    and Assigned(glGetString);
  Result := GLEntriesLoaded;
end;

function SkiaComputeOpenGLReady: Boolean;
begin
  Result := GLEntriesLoaded and (wglGetCurrentContext <> 0);
end;

function GL_SK_GetError: Cardinal;
begin
  if not GLEntriesLoaded then
    Exit(GL_NO_ERROR);
  Result := glGetError();
end;

function SkiaComputeOpenGLRenderer: string;
begin
  Result := CachedRenderer;
end;

{ -------------------------------------------------------------------------- }
{ Backend registration                                                         }
{ -------------------------------------------------------------------------- }

function SKOpenGLBackendSupported: Boolean;
begin
  { Cheap check only - no context is created here. opengl32.dll present
    means a GL driver stack exists; the real 4.3 capability check happens
    inside TSkiaComputeEngineOpenGL.Initialize on the render thread. }
  Result := GetModuleHandleA('opengl32.dll') <> 0;
end;

{ -------------------------------------------------------------------------- }
{ TSkiaComputeEngineOpenGL                                                    }
{ -------------------------------------------------------------------------- }

constructor TSkiaComputeEngineOpenGL.Create;
begin
  inherited Create;
  FWnd := 0;
  FDC := 0;
  FGL := 0;
  FInitialized := False;
  FFailed := False;
end;

destructor TSkiaComputeEngineOpenGL.Destroy;
begin
  Shutdown;
  inherited;
end;

function TSkiaComputeEngineOpenGL.Initialize: Boolean;
var
  PFD: TPixelFormatDescriptor;
  PF: Integer;
  TempCtx: HGLRC;
  wglCreateContextAttribsARB: PFNWGLCREATECONTEXTATTRIBSARBPROC;
  V: array[0..2] of Integer;
  I: Integer;
  RendererA: PAnsiChar;
begin
  Result := False;
  if FInitialized then
    Exit(True);
  if FFailed then
    Exit(False);
  FLastError := '';

  try
    { Hidden carrier window - a WS_POPUP STATIC, never shown, exactly the
      proven pattern of uSkiaGPULiquid.InitOffscreenGL. }
    FWnd := CreateWindowExA(0, 'STATIC', 'SkiaComputeGLDummy', WS_POPUP,
      0, 0, 16, 16, 0, 0, HInstance, nil);
    if FWnd = 0 then
      raise ESkiaCompute.Create('CreateWindowEx failed');
    FDC := GetDC(FWnd);
    FillChar(PFD, SizeOf(PFD), 0);
    PFD.nSize := SizeOf(PFD);
    PFD.nVersion := 1;
    PFD.dwFlags := PFD_DRAW_TO_WINDOW or PFD_SUPPORT_OPENGL or PFD_DOUBLEBUFFER;
    PFD.iPixelType := PFD_TYPE_RGBA;
    PFD.cColorBits := 32;
    PF := ChoosePixelFormat(FDC, @PFD);
    if PF = 0 then
      raise ESkiaCompute.Create('ChoosePixelFormat failed');
    SetPixelFormat(FDC, PF, @PFD);

    { A 4.3 core context needs a current GL 1.x context first to reach
      wglCreateContextAttribsARB. The temporary context is destroyed as
      soon as the real one exists. }
    TempCtx := wglCreateContext(FDC);
    if TempCtx = 0 then
      raise ESkiaCompute.Create('wglCreateContext (temporary) failed');
    wglMakeCurrent(FDC, TempCtx);
    try
      wglCreateContextAttribsARB := wglGetProcAddress('wglCreateContextAttribsARB');
      if Assigned(wglCreateContextAttribsARB) then
        FGL := wglCreateContextAttribsARB(FDC, 0, @GL43_ATTRIBS)
      else
        raise ESkiaCompute.Create('wglCreateContextAttribsARB not available');
    finally
      wglMakeCurrent(0, 0);
      wglDeleteContext(TempCtx);
    end;
    if FGL = 0 then
      raise ESkiaCompute.Create('OpenGL 4.3 core context creation failed (driver too old?)');
    wglMakeCurrent(FDC, FGL);

    if not LoadOpenGL43EntryPoints then
      raise ESkiaCompute.Create('OpenGL 4.3 Compute Shader nicht unterstuetzt');
    if not Assigned(glDispatchCompute) or not Assigned(glBindImageTexture) then
      raise ESkiaCompute.Create('OpenGL 4.3 Compute Shader nicht unterstuetzt');
    if not Assigned(glMapBufferRange) or not Assigned(glUnmapBuffer) then
      raise ESkiaCompute.Create('OpenGL PBO (glMapBufferRange) nicht unterstuetzt');
    if not Assigned(glClearBufferData) then
      raise ESkiaCompute.Create('glClearBufferData nicht unterstuetzt (OpenGL 4.3 erforderlich)');
    if not Assigned(glUniform1ui) then
      raise ESkiaCompute.Create('glUniform1ui nicht unterstuetzt (OpenGL 3.0 erforderlich)');
    if not Assigned(glActiveTexture) then
      raise ESkiaCompute.Create('glActiveTexture nicht unterstuetzt (OpenGL 1.3 erforderlich)');

    { Query the hardware limits so dispatches can be validated client-side.
      glGetIntegeri_v enumerates X, Y, Z via the index argument for both
      the work group count and size targets. }
    FCaps := Default(TSkiaComputeCaps);
    for I := 0 to 2 do
      glGetIntegeri_v(GL_MAX_COMPUTE_WORK_GROUP_COUNT, Cardinal(I), @V[I]);
    FCaps.MaxWorkGroupCountX := V[0];
    FCaps.MaxWorkGroupCountY := V[1];
    FCaps.MaxWorkGroupCountZ := V[2];
    for I := 0 to 2 do
      glGetIntegeri_v(GL_MAX_COMPUTE_WORK_GROUP_SIZE, Cardinal(I), @V[I]);
    FCaps.MaxWorkGroupSizeX := V[0];
    FCaps.MaxWorkGroupSizeY := V[1];
    FCaps.MaxWorkGroupSizeZ := V[2];
    glGetIntegerv(GL_MAX_COMPUTE_WORK_GROUP_INVOCATIONS, @I);
    FCaps.MaxWorkGroupInvocations := I;
    glGetIntegerv(GL_MAX_IMAGE_UNITS, @I);
    FCaps.MaxImageUnits := I;
    { GL_MAX_SHADER_STORAGE_BLOCK_SIZE is >= 2GB on 64-bit drivers and
      reported as a possibly-clamped 32-bit query result. }
    glGetIntegerv(GL_MAX_SHADER_STORAGE_BLOCK_SIZE, @I);
    FCaps.MaxSSBOSize := Int64(Cardinal(I));

    RendererA := glGetString(GL_RENDERER);
    if RendererA <> nil then
      CachedRenderer := string(RendererA);
    FCaps.RendererName := CachedRenderer;
    FCaps.BackendName := 'OpenGL';
    FCaps.ComputeSupport := True;

    { Keep the context current: the caller (render thread) continues to
      create kernels/buffers/images immediately after Initialize. }
    FInitialized := True;
    Result := True;
  except
    on E: Exception do
    begin
      FLastError := E.Message;
      FFailed := True;
      Result := False;
    end;
  end;
end;

procedure TSkiaComputeEngineOpenGL.Shutdown;
begin
  if FGL <> 0 then
  begin
    wglMakeCurrent(FDC, FGL);
    wglMakeCurrent(0, 0);
    wglDeleteContext(FGL);
    FGL := 0;
  end;
  if (FWnd <> 0) and (FDC <> 0) then
    ReleaseDC(FWnd, FDC);
  if FWnd <> 0 then
    DestroyWindow(FWnd);
  FWnd := 0;
  FDC := 0;
  FInitialized := False;
end;

function TSkiaComputeEngineOpenGL.MakeContextCurrent: Boolean;
begin
  Result := (FGL <> 0) and wglMakeCurrent(FDC, FGL);
end;

procedure TSkiaComputeEngineOpenGL.ReleaseContext;
begin
  if wglGetCurrentContext <> 0 then
    wglMakeCurrent(0, 0);
end;

function TSkiaComputeEngineOpenGL.ContextIsCurrent: Boolean;
begin
  Result := (FGL <> 0) and (wglGetCurrentContext = FGL);
end;

function TSkiaComputeEngineOpenGL.CreateKernel: TSkiaComputeKernel;
begin
  if not FInitialized then
    raise ESkiaCompute.Create('TSkiaComputeEngineOpenGL.CreateKernel: engine is not initialized.');
  Result := TSkiaComputeKernelOpenGL.Create;
end;

function TSkiaComputeEngineOpenGL.CreateBuffer: TSkiaComputeBufferBase;
begin
  if not FInitialized then
    raise ESkiaCompute.Create('TSkiaComputeEngineOpenGL.CreateBuffer: engine is not initialized.');
  Result := TSkiaBufferOpenGL.Create;
end;

function TSkiaComputeEngineOpenGL.CreateImage(AWidth, AHeight: Integer;
  AFormat: Cardinal): TSkiaComputeImage;
begin
  if not FInitialized then
    raise ESkiaCompute.Create('TSkiaComputeEngineOpenGL.CreateImage: engine is not initialized.');
  Result := TSkiaComputeImageOpenGL.Create(AWidth, AHeight, AFormat);
end;

{ -------------------------------------------------------------------------- }
{ TSkiaComputeKernelOpenGL                                                    }
{ -------------------------------------------------------------------------- }

constructor TSkiaComputeKernelOpenGL.Create;
begin
  inherited Create;
  FProgram := 0;
  FUniformCache := TDictionary<string, Integer>.Create;
end;

destructor TSkiaComputeKernelOpenGL.Destroy;
begin
  ReleaseProgram;
  FreeAndNil(FUniformCache);
  inherited;
end;

procedure TSkiaComputeKernelOpenGL.ReleaseProgram;
begin
  if (FProgram <> 0) and GLEntriesLoaded and (wglGetCurrentContext <> 0) then
    glDeleteProgram(FProgram);
  FProgram := 0;
end;

function TSkiaComputeKernelOpenGL.CompileAndLink(const ASource: UTF8String;
  out AError: string): Boolean;
var
  Shader: Cardinal;
  SrcPtr: PAnsiChar;
  SrcLen: Integer;
  Status: Integer;
  LogLen: Integer;
  LogBufA: RawByteString;
begin
  Result := False;
  AError := '';
  if not GLEntriesLoaded then
  begin
    AError := 'OpenGL compute entry points are not loaded.';
    Exit;
  end;

  Shader := glCreateShader(GL_COMPUTE_SHADER);
  if Shader = 0 then
  begin
    AError := 'glCreateShader(GL_COMPUTE_SHADER) returned 0.';
    Exit;
  end;
  try
    SrcPtr := PAnsiChar(ASource);
    SrcLen := Length(ASource);
    glShaderSource(Shader, 1, @SrcPtr, @SrcLen);
    glCompileShader(Shader);

    glGetShaderiv(Shader, GL_COMPILE_STATUS, @Status);
    if Status = GL_FALSE then
    begin
      glGetShaderiv(Shader, GL_INFO_LOG_LENGTH, @LogLen);
      if LogLen > 0 then
      begin
        SetLength(LogBufA, LogLen);
        FillChar(Pointer(LogBufA)^, LogLen, 0);
        glGetShaderInfoLog(Shader, LogLen, nil, PAnsiChar(LogBufA));
        AError := 'Compute shader compile failed: ' + string(PAnsiChar(LogBufA));
      end
      else
        AError := 'Compute shader compile failed (no info log).';
      Exit;
    end;

    FProgram := glCreateProgram();
    if FProgram = 0 then
    begin
      AError := 'glCreateProgram() returned 0.';
      Exit;
    end;
    glAttachShader(FProgram, Shader);
    glLinkProgram(FProgram);

    glGetProgramiv(FProgram, GL_LINK_STATUS, @Status);
    if Status = GL_FALSE then
    begin
      glGetProgramiv(FProgram, GL_INFO_LOG_LENGTH, @LogLen);
      if LogLen > 0 then
      begin
        SetLength(LogBufA, LogLen);
        FillChar(Pointer(LogBufA)^, LogLen, 0);
        glGetProgramInfoLog(FProgram, LogLen, nil, PAnsiChar(LogBufA));
        AError := 'Compute program link failed: ' + string(PAnsiChar(LogBufA));
      end
      else
        AError := 'Compute program link failed (no info log).';
      glDeleteProgram(FProgram);
      FProgram := 0;
      Exit;
    end;
    Result := True;
  finally
    { The shader object can be detached and deleted once the program is
      linked (GL keeps its own reference for the linked program). }
    glDeleteShader(Shader);
  end;
end;

function TSkiaComputeKernelOpenGL.LoadFromSource(const ASource: string): Boolean;
var
  Err: string;
begin
  ReleaseProgram;
  FUniformCache.Clear;
  Result := CompileAndLink(UTF8String(ASource), Err);
  FLastError := Err;
end;

function TSkiaComputeKernelOpenGL.LoadFromFile(const AFileName: string): Boolean;
var
  Src: TStringList;
  Err: string;
begin
  if not FileExists(AFileName) then
  begin
    FLastError := 'Compute shader file not found: ' + AFileName;
    Exit(False);
  end;
  Src := TStringList.Create;
  try
    Src.LoadFromFile(AFileName, TEncoding.UTF8);
    ReleaseProgram;
    FUniformCache.Clear;
    Result := CompileAndLink(UTF8String(Src.Text), Err);
    FLastError := Err;
  finally
    Src.Free;
  end;
end;

function TSkiaComputeKernelOpenGL.GetUniformLocation(const AName: string): Integer;
var
  NameA: RawByteString;
  Loc: Integer;
begin
  { Cached lookup: -1 results (uniform not present or optimized out) are
    cached too, so repeated calls never hit the driver again. }
  if FUniformCache.TryGetValue(AName, Result) then
    Exit;
  if FProgram = 0 then
    Exit(-1);
  NameA := UTF8String(AName);
  Loc := glGetUniformLocation(FProgram, PAnsiChar(NameA));
  FUniformCache.Add(AName, Loc);
  Result := Loc;
end;

procedure TSkiaComputeKernelOpenGL.Bind;
begin
  if FProgram = 0 then
    raise ESkiaCompute.Create('TSkiaComputeKernelOpenGL.Bind: no compiled program. Call LoadFromSource first.');
  if not GLEntriesLoaded then
    raise ESkiaCompute.Create('OpenGL compute entry points are not loaded.');
  glUseProgram(FProgram);
end;

procedure TSkiaComputeKernelOpenGL.Unbind;
begin
  if GLEntriesLoaded then
    glUseProgram(0);
end;

function TSkiaComputeKernelOpenGL.SetInt(const AName: string; AValue: Integer): Boolean;
var
  Loc: Integer;
begin
  Loc := GetUniformLocation(AName);
  Result := Loc >= 0;
  if Result then
    glUniform1i(Loc, AValue);
end;

function TSkiaComputeKernelOpenGL.SetUInt(const AName: string; AValue: Cardinal): Boolean;
var
  Loc: Integer;
begin
  { uint uniforms: glUniform1i would cap at ~2.1B and force shader-side
    sign handling near 1B particle counts - see uSkiaGPULiquid v0.2. }
  Loc := GetUniformLocation(AName);
  Result := Loc >= 0;
  if Result then
    glUniform1ui(Loc, AValue);
end;

function TSkiaComputeKernelOpenGL.SetFloat(const AName: string; AValue: Single): Boolean;
var
  Loc: Integer;
begin
  Loc := GetUniformLocation(AName);
  Result := Loc >= 0;
  if Result then
    glUniform1f(Loc, AValue);
end;

function TSkiaComputeKernelOpenGL.SetVec2(const AName: string; AX, AY: Single): Boolean;
var
  Loc: Integer;
begin
  Loc := GetUniformLocation(AName);
  Result := Loc >= 0;
  if Result then
    glUniform2f(Loc, AX, AY);
end;

function TSkiaComputeKernelOpenGL.SetVec3(const AName: string; AX, AY, AZ: Single): Boolean;
var
  Loc: Integer;
begin
  Loc := GetUniformLocation(AName);
  Result := Loc >= 0;
  if Result then
    glUniform3f(Loc, AX, AY, AZ);
end;

function TSkiaComputeKernelOpenGL.SetVec4(const AName: string; AX, AY, AZ, AW: Single): Boolean;
var
  Loc: Integer;
begin
  Loc := GetUniformLocation(AName);
  Result := Loc >= 0;
  if Result then
    glUniform4f(Loc, AX, AY, AZ, AW);
end;

function TSkiaComputeKernelOpenGL.SetMat4(const AName: string;
  const AValue: array of Single): Boolean;
var
  Loc: Integer;
begin
  if Length(AValue) < 16 then
    Exit(False);
  Loc := GetUniformLocation(AName);
  Result := Loc >= 0;
  if Result then
    glUniformMatrix4fv(Loc, 1, GL_FALSE, @AValue[0]);
end;

function TSkiaComputeKernelOpenGL.BindImageTexture(AUnit: Cardinal;
  ATextureId: Cardinal; AFormat: Cardinal; AAccess: Cardinal): Boolean;
begin
  if not GLEntriesLoaded then
    Exit(False);
  { level 0, not layered, layer 0: compute images here are plain 2D
    textures (glTexStorage2D), so any TextureId binds directly as
    image2D. }
  glBindImageTexture(AUnit, ATextureId, 0, GL_FALSE, 0, AAccess, AFormat);
  Result := glGetError() = GL_NO_ERROR;
end;

function TSkiaComputeKernelOpenGL.BindSamplerTexture(AUnit: Cardinal;
  ATextureId: Cardinal): Boolean;
begin
  if not GLEntriesLoaded then
    Exit(False);
  { Sampler path for the curl-field pattern: the precompute pass writes
    the texture as image2D, the main pass reads it with hardware bilinear
    filtering via texture(). Sampler unit and image unit stay separate -
    some drivers require that. }
  glActiveTexture(Cardinal(GL_TEXTURE0 + AUnit));
  glBindTexture(GL_TEXTURE_2D, ATextureId);
  Result := glGetError() = GL_NO_ERROR;
end;

procedure TSkiaComputeKernelOpenGL.Dispatch(AGroupsX: Cardinal;
  AGroupsY: Cardinal; AGroupsZ: Cardinal);
begin
  if FProgram = 0 then
    raise ESkiaCompute.Create('TSkiaComputeKernelOpenGL.Dispatch: no compiled program.');
  if not GLEntriesLoaded then
    raise ESkiaCompute.Create('OpenGL compute entry points are not loaded.');
  glDispatchCompute(AGroupsX, AGroupsY, AGroupsZ);
end;

procedure TSkiaComputeKernelOpenGL.MemoryBarrier(ABarriers: Cardinal);
begin
  if not GLEntriesLoaded then
    Exit;
  glMemoryBarrier(ABarriers);
end;

{ -------------------------------------------------------------------------- }
{ TSkiaBufferOpenGL                                                           }
{ -------------------------------------------------------------------------- }

constructor TSkiaBufferOpenGL.Create;
begin
  inherited Create;
  FBufferId := 0;
end;

destructor TSkiaBufferOpenGL.Destroy;
begin
  if (FBufferId <> 0) and GLEntriesLoaded and (wglGetCurrentContext <> 0) then
    glDeleteBuffers(1, @FBufferId);
  FBufferId := 0;
  inherited;
end;

procedure TSkiaBufferOpenGL.Allocate(ACount: Int64; AUsage: Cardinal);
begin
  if not GLEntriesLoaded then
    raise ESkiaCompute.Create('OpenGL compute entry points are not loaded.');
  if ACount < 1 then
    raise ESkiaCompute.Create('TSkiaBufferOpenGL.Allocate requires a positive record count.');
  if FBufferId <> 0 then
    glDeleteBuffers(1, @FBufferId);
  FCount := ACount;
  FUsage := AUsage;
  glGenBuffers(1, @FBufferId);
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, FBufferId);
  { Null data allocation reserves the VRAM without an upload. The Int64
    product is computed before the NativeInt cast: at >= 268M records the
    byte size exceeds what 32-bit NativeInt can hold on Win32 - Win64 is
    required for such buffer sizes. }
  glBufferData(GL_SHADER_STORAGE_BUFFER,
    NativeInt(Int64(ACount) * Int64(FItemSize)), nil, AUsage);
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, 0);
end;

procedure TSkiaBufferOpenGL.Bind(ABindingIndex: Cardinal);
begin
  if FBufferId = 0 then
    raise ESkiaCompute.Create('TSkiaBufferOpenGL is not allocated.');
  glBindBufferBase(GL_SHADER_STORAGE_BUFFER, ABindingIndex, FBufferId);
end;

procedure TSkiaBufferOpenGL.Upload(const AData);
begin
  if FBufferId = 0 then
    raise ESkiaCompute.Create('TSkiaBufferOpenGL is not allocated.');
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, FBufferId);
  glBufferData(GL_SHADER_STORAGE_BUFFER, NativeInt(Int64(FCount) * FItemSize),
    @AData, FUsage);
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, 0);
end;

procedure TSkiaBufferOpenGL.UploadSlice(AStartIndex, ACount: Int64; const AData);
begin
  if FBufferId = 0 then
    raise ESkiaCompute.Create('TSkiaBufferOpenGL is not allocated.');
  if (AStartIndex < 0) or (AStartIndex + ACount > FCount) then
    raise ESkiaCompute.Create('TSkiaBufferOpenGL.UploadSlice: range exceeds allocation.');
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, FBufferId);
  glBufferSubData(GL_SHADER_STORAGE_BUFFER,
    NativeInt(Int64(AStartIndex) * FItemSize),
    NativeInt(Int64(ACount) * FItemSize), @AData);
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, 0);
end;

procedure TSkiaBufferOpenGL.Download(AStartIndex, ACount: Int64; out AData);
begin
  if FBufferId = 0 then
    raise ESkiaCompute.Create('TSkiaBufferOpenGL is not allocated.');
  if (AStartIndex < 0) or (AStartIndex + ACount > FCount) then
    raise ESkiaCompute.Create('TSkiaBufferOpenGL.Download: range exceeds allocation.');
  { Make compute writes visible to the CPU read below (the spec requires
    a buffer-update barrier before glGetBufferSubData reads SSBO data). }
  if GLEntriesLoaded then
    glMemoryBarrier(GL_BUFFER_UPDATE_BARRIER_BIT);
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, FBufferId);
  glGetBufferSubData(GL_SHADER_STORAGE_BUFFER,
    NativeInt(Int64(AStartIndex) * FItemSize),
    NativeInt(Int64(ACount) * FItemSize), @AData);
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, 0);
end;

function TSkiaBufferOpenGL.MapWrite: Pointer;
begin
  if FBufferId = 0 then
    raise ESkiaCompute.Create('TSkiaBufferOpenGL is not allocated.');
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, FBufferId);
  Result := glMapBufferRange(GL_SHADER_STORAGE_BUFFER, 0,
    NativeInt(Int64(FCount) * FItemSize),
    GL_MAP_WRITE_BIT or GL_MAP_INVALIDATE_BUFFER_BIT);
  { The binding stays held so the mapping stays alive; Unmap releases it.
    glUnmapBuffer implicitly publishes the CPU writes to the GPU. }
end;

procedure TSkiaBufferOpenGL.Unmap;
begin
  if FBufferId = 0 then
    Exit;
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, FBufferId);
  glUnmapBuffer(GL_SHADER_STORAGE_BUFFER);
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, 0);
end;

procedure TSkiaBufferOpenGL.ClearToZero;
var
  Zero: Cardinal;
begin
  if FBufferId = 0 then
    raise ESkiaCompute.Create('TSkiaBufferOpenGL is not allocated.');
  { Zero-CPU GPU-side seeding: glClearBufferData zeroes the VRAM in
    milliseconds. The particle shader's first-frame lazy init (the
    `if (pos.x == 0.0 ...)` branch) then seeds positions via pcgHash on
    the GPU itself - no multi-second CPU loop, no host RAM spike at
    hundreds of millions of records (uSkiaGPULiquid v0.2 pattern). }
  Zero := 0;
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, FBufferId);
  glClearBufferData(GL_SHADER_STORAGE_BUFFER, GL_R32UI, GL_RED_INTEGER,
    GL_UNSIGNED_INT, @Zero);
  glBindBuffer(GL_SHADER_STORAGE_BUFFER, 0);
end;

{ -------------------------------------------------------------------------- }
{ TSkiaComputeImageOpenGL                                                      }
{ -------------------------------------------------------------------------- }

constructor TSkiaComputeImageOpenGL.Create(AWidth, AHeight: Integer;
  AFormat: Cardinal);
begin
  inherited Create;
  FWidth := AWidth;
  FHeight := AHeight;
  FFormat := AFormat;
  FTextureId := 0;
  FPBOs[0] := 0;
  FPBOs[1] := 0;
  FPBOSize := 0;
  FPBOIndex := 0;
  FPBOHasData := False;
  if (AWidth < 1) or (AHeight < 1) then
    raise ESkiaCompute.CreateFmt('TSkiaComputeImageOpenGL: invalid size %dx%d.', [AWidth, AHeight]);
  if AFormat <> GL_RGBA8 then
    raise ESkiaCompute.Create('TSkiaComputeImageOpenGL: only GL_RGBA8 readback images are supported (BGRA8 host path).');
  CreateResources;
end;

destructor TSkiaComputeImageOpenGL.Destroy;
begin
  DestroyResources;
  inherited;
end;

procedure TSkiaComputeImageOpenGL.CreateResources;
var
  I: Integer;
  NewSize: NativeInt;
begin
  if not GLEntriesLoaded then
    raise ESkiaCompute.Create('OpenGL compute entry points are not loaded.');

  { Output texture: immutable RGBA8 storage, LINEAR filtering for the
    eventual Skia upscale, exactly like EnsureOutputTexture in the
    reference. }
  glGenTextures(1, @FTextureId);
  glBindTexture(GL_TEXTURE_2D, FTextureId);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
  glTexStorage2D(GL_TEXTURE_2D, 1, GL_RGBA8, FWidth, FHeight);
  glBindTexture(GL_TEXTURE_2D, 0);

  { Two GL_PIXEL_PACK_BUFFERs alternate: glGetTexImage for frame N runs
    while frame N+1 is being computed. STREAM_READ = GPU writes, CPU
    reads. The first frame has no data yet - EndAsyncReadback reports
    that via AHasData and the caller shows the zeroed host buffer. }
  NewSize := NativeInt(FWidth) * NativeInt(FHeight) * 4;
  FPBOSize := NewSize;
  SetLength(FHostBuffer, NewSize);
  FillChar(Pointer(FHostBuffer)^, NewSize, 0);
  for I := 0 to 1 do
  begin
    if FPBOs[I] <> 0 then
      glDeleteBuffers(1, @FPBOs[I]);
    glGenBuffers(1, @FPBOs[I]);
    glBindBuffer(GL_PIXEL_PACK_BUFFER, FPBOs[I]);
    { NULL data ptr = allocate only, GPU fills via glGetTexImage. }
    glBufferData(GL_PIXEL_PACK_BUFFER, NewSize, nil, GL_STREAM_READ);
  end;
  glBindBuffer(GL_PIXEL_PACK_BUFFER, 0);
  FPBOIndex := 0;
  FPBOHasData := False;
end;

procedure TSkiaComputeImageOpenGL.DestroyResources;
var
  I: Integer;
begin
  if not GLEntriesLoaded then
    Exit;
  if wglGetCurrentContext = 0 then
    Exit;
  if FTextureId <> 0 then
  begin
    glDeleteTextures(1, @FTextureId);
    FTextureId := 0;
  end;
  for I := 0 to 1 do
    if FPBOs[I] <> 0 then
      glDeleteBuffers(1, @FPBOs[I]);
  FPBOs[0] := 0;
  FPBOs[1] := 0;
end;

function TSkiaComputeImageOpenGL.TextureId: Cardinal;
begin
  Result := FTextureId;
end;

function TSkiaComputeImageOpenGL.BeginAsyncReadback: Boolean;
begin
  Result := False;
  if (FTextureId = 0) or (not GLEntriesLoaded) then
    Exit;
  { pixels = nil with a bound GL_PIXEL_PACK_BUFFER routes the transfer
    into the PBO and returns immediately; the GPU DMA continues in the
    background while the next frame's compute runs. The result is
    consumed one frame later in EndAsyncReadback. BGRA readback matches
    TSkColorType.BGRA8888 so the host buffer can be wrapped zero-copy
    via TSkImage.MakeFromRaster. }
  glBindBuffer(GL_PIXEL_PACK_BUFFER, FPBOs[FPBOIndex]);
  glBindTexture(GL_TEXTURE_2D, FTextureId);
  glGetTexImage(GL_TEXTURE_2D, 0, GL_BGRA, GL_UNSIGNED_BYTE, nil);
  glBindTexture(GL_TEXTURE_2D, 0);
  glBindBuffer(GL_PIXEL_PACK_BUFFER, 0);
  { Ping-pong: the NEXT call targets the other PBO, and the transfer
    issued above completes while the next frame computes. }
  FPBOIndex := FPBOIndex xor 1;
  { The transfer issued now completes during the next frame; the FIRST
    EndAsyncReadback (before any BeginAsyncReadback) has no data. }
  FPBOHasData := True;
  Result := True;
end;

function TSkiaComputeImageOpenGL.EndAsyncReadback(out AHasData: Boolean): Pointer;
var
  ReadPBO: Cardinal;
  Mapped: Pointer;
begin
  AHasData := False;
  Result := Pointer(FHostBuffer);
  if (FTextureId = 0) or (not GLEntriesLoaded) then
    Exit;
  if not FPBOHasData then
    Exit;
  { The glGetTexImage for this PBO was issued one frame ago and the GPU
    DMA has been running during the Skia composite + frame pacing wait.
    glMapBufferRange blocks only until that DMA finishes - it does NOT
    wait for the current frame's compute (which runs afterwards). This
    is what removes the pipeline stall vs. synchronous glGetTexImage. }
  ReadPBO := FPBOs[FPBOIndex xor 1];
  glBindBuffer(GL_PIXEL_PACK_BUFFER, ReadPBO);
  Mapped := glMapBufferRange(GL_PIXEL_PACK_BUFFER, 0, FPBOSize, GL_MAP_READ_BIT);
  if Mapped <> nil then
  begin
    System.Move(Mapped^, Pointer(FHostBuffer)^, FPBOSize);
    glUnmapBuffer(GL_PIXEL_PACK_BUFFER);
    AHasData := True;
  end;
  glBindBuffer(GL_PIXEL_PACK_BUFFER, 0);
  { From now on every frame has a completed predecessor. }
  FPBOHasData := True;
end;

{ -------------------------------------------------------------------------- }
{ Unit initialization: register the OpenGL engine class with the base unit.   }
{ -------------------------------------------------------------------------- }

initialization
  RegisterSkiaComputeBackend('OpenGL', SKOpenGLBackendSupported,
    TSkiaComputeEngineOpenGL);

end.
