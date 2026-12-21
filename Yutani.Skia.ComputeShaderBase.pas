unit Yutani.Skia.ComputeShaderBase;

{*******************************************************************************
  SkiaCompute4Delphi - platform-agnostic core. v1.0
 *  Author : Lara Miriam Tamy Reschke / LamitaOne
  The Skia counterpart of Yutani.Raylib.ComputeShaderBase.pas: the same
  backend-neutral compute shader API, but for the offscreen world of
  FMX/Skia4Delphi. Where the Raylib unit hooks into the host's ALREADY
  ACTIVE context, a Skia compute component runs inside a background render
  thread (uSkiaCustomThreadedBase) - so here the ENGINE OWNS its graphics
  context: it creates an offscreen context on the calling thread, keeps it
  thread-affine and releases it on shutdown. Everything else mirrors the
  Raylib architecture 1:1 so code reads the same on both sides:

    - backend-agnostic enums (buffer usage, memory barriers, image
      access/format) plus their conversions to GL 4.3 numeric values,
    - the GL-aligned numeric constants used by the public API defaults
      (identical on every backend; non-GL backends translate them
      internally),
    - abstract base classes TSkiaComputeEngine / TSkiaComputeKernel /
      TSkiaComputeBufferBase,
    - the generic typed SSBO wrapper TSkiaComputeBuffer<T>,
    - the backend registration layer (a backend unit registers its engine
      class from its initialization section; the application creates the
      engine ON ITS RENDER THREAD and calls Initialize there).

  Usage (inside a TSkiaCustomThreadedBase.RenderEffect, i.e. the
  background render thread):
    1. Engine := CreateSkiaComputeEngine;  (nil when no backend supported)
    2. Engine.Initialize;                   (creates the offscreen context)
    3. Kernel := Engine.CreateKernel;
       Kernel.LoadFromSource(GLSL);
       Buf := TSkiaComputeBuffer<TRec>.Create(Engine, Count);
    4. Per frame: Engine.MakeContextCurrent, bind/dispatch/barrier, then
       read back the output image and wrap it via TSkImage.MakeFromRaster.
    5. On shutdown: free kernels/buffers WHILE the context is current on
       the same thread, then Engine.Shutdown, then free the engine.

  Thread affinity: an engine and every object created from it belong to
  the thread that called Initialize. Cross-thread use is not supported
  (GL contexts are thread-affine; other backends have equivalent rules).

  Win64 target required by the OpenGL backend when buffers exceed 2 GB
  (NativeInt is 32-bit on Win32 and the glBufferData size argument
  overflows above 2 GB).
*******************************************************************************}

interface

uses
  System.SysUtils;

const
  { Public GL-aligned constants used as default parameter values of the
    backend-neutral API. All backends accept these numeric values (GLES
    uses the same numbers; Metal/Vulkan backends translate them). }

  { Buffer usage tokens (glBufferData usage argument). }
  GL_STREAM_DRAW  = $88E0;
  GL_STREAM_READ  = $88E1;
  GL_STREAM_COPY  = $88E2;
  GL_STATIC_DRAW  = $88E4;
  GL_STATIC_READ  = $88E5;
  GL_STATIC_COPY  = $88E6;
  GL_DYNAMIC_DRAW = $88E8;
  GL_DYNAMIC_READ = $88E9;
  GL_DYNAMIC_COPY = $88EA;

  { Memory barrier bits (glMemoryBarrier argument). }
  GL_VERTEX_ATTRIB_ARRAY_BARRIER_BIT  = $00000001;
  GL_ELEMENT_ARRAY_BARRIER_BIT        = $00000002;
  GL_UNIFORM_BARRIER_BIT              = $00000004;
  GL_TEXTURE_FETCH_BARRIER_BIT        = $00000008;
  GL_SHADER_IMAGE_ACCESS_BARRIER_BIT  = $00000020;
  GL_COMMAND_BARRIER_BIT              = $00000040;
  GL_TEXTURE_UPDATE_BARRIER_BIT       = $00000100;
  GL_BUFFER_UPDATE_BARRIER_BIT        = $00000200;
  GL_FRAMEBUFFER_BARRIER_BIT          = $00000400;
  GL_SHADER_STORAGE_BARRIER_BIT       = $00002000;
  GL_CLIENT_MAPPED_BUFFER_BARRIER_BIT = $00004000;
  GL_QUERY_BUFFER_BARRIER_BIT         = $00008000;
  GL_ALL_BARRIER_BITS                 = Cardinal($FFFFFFFF);

  { Shader image access modes (glBindImageTexture access argument). }
  GL_READ_ONLY  = $88B8;
  GL_WRITE_ONLY = $88B9;
  GL_READ_WRITE = $88BA;

  { Image formats for glBindImageTexture (subset used with Skia compute
    images; RG16F is included because the curl-field pass of the reference
    liquid simulation stores its flow vectors in an RG16F image). }
  GL_RGBA8   = $8058;
  GL_RGBA32F = $8814;
  GL_RGBA16F = $881A;
  GL_RG32F   = $8230;
  GL_R32UI   = $8236;
  GL_R8      = $8229;
  GL_RG16F   = $822F;
  GL_RGBA8UI = $8D7C;
  GL_RGBA8I  = $8D8E;

type
  { Exceptions raised by the Skia compute layer. }
  ESkiaCompute = class(Exception);

  { Buffer usage hints, aligned 1:1 with the GL usage tokens above; the
    enum is the friendly spelling, SkiaUsageToGL yields the token. }
  TSkiaComputeUsage = (
    scuStreamDraw,   // Written once, read rarely
    scuStreamRead,   // Computed once, read back repeatedly
    scuStreamCopy,   // Computed once, used for further GPU work
    scuStaticDraw,   // Set once, read many times
    scuStaticRead,   // Computed once, read back many times
    scuStaticCopy,   // Computed once, used as GPU source many times
    scuDynamicDraw,  // Modified repeatedly, used many times (SSBO default)
    scuDynamicRead,  // Modified repeatedly, read back
    scuDynamicCopy   // GPU read/write across dispatches (ping-pong)
  );

  { Memory barrier scope as a friendly set; SkiaBarriersToBits yields the
    numeric mask accepted by TSkiaComputeKernel.MemoryBarrier. }
  TSkiaComputeBarrier = (
    scbVertexAttribArray,   // Vertex attrib data written by compute
    scbElementArray,        // Index data written by compute
    scbUniform,            // Uniform buffer writes must be visible
    scbTextureFetch,       // Texture data written by compute
    scbShaderImageAccess,  // image2D writes must be visible
    scbCommand,            // Indirect command data written by compute
    scbTextureUpdate,      // Texture uploads visible to the GPU itself
    scbBufferUpdate,       // Buffer writes visible to readback APIs
    scbFramebuffer,        // Framebuffer writes visible to CPU reads
    scbClientMappedBuffers,// Persistent-mapped ranges flushed to GPU
    scbShaderStorage,      // SSBO writes must be visible
    scbQueryBuffer,        // Query results written by compute
    scbAll                 // Conservatively sync everything
  );
  TSkiaComputeBarriers = set of TSkiaComputeBarrier;

  { Shader image access modes for BindImageTexture. }
  TSkiaImageAccess = (
    siaReadOnly,
    siaWriteOnly,
    siaReadWrite
  );

  { Internal image formats for image2D binding; ordinals equal the GL
    enum values. Only the common subset used by Skia compute images. }
  TSkiaImageFormat = (
    sifRGBA8   = $8058,
    sifRGBA8UI = $8D7C,
    sifRGBA8I  = $8D8E,
    sifRGBA16F = $881A,
    sifRGBA32F = $8814,
    sifRG32F   = $8230,
    sifR32UI   = $8236,
    sifR8      = $8229,
    sifRG16F   = $822F
  );

  { Hardware limits reported by the engine after Initialize. }
  TSkiaComputeCaps = record
    MaxWorkGroupCountX: Integer;      // Max dispatch groups, X axis
    MaxWorkGroupCountY: Integer;
    MaxWorkGroupCountZ: Integer;
    MaxWorkGroupSizeX: Integer;       // Max local_size, X axis
    MaxWorkGroupSizeY: Integer;
    MaxWorkGroupSizeZ: Integer;
    MaxWorkGroupInvocations: Integer; // Max total invocations per group
    MaxSSBOSize: Int64;                // Max shader storage buffer bytes
    MaxImageUnits: Integer;            // Max bindable image2D units
    RendererName: string;               // GPU name, e.g. 'NVIDIA GeForce RTX 2060'
    BackendName: string;               // e.g. 'OpenGL'
    ComputeSupport: Boolean;            // True after successful init
  end;

  { Abstract buffer base; concrete backends implement the actual GPU
    resource. AUsage parameters take the GL usage tokens declared above;
    SkiaUsageToGL converts the friendly enum when preferred. Count is
    Int64 because the reference liquid simulation addresses up to 1B
    particles in a single SSBO (Int32 would cap at ~2.1B records but the
    byte-size arithmetic overflows far earlier on 32-bit NativeInt). }
  TSkiaComputeBufferBase = class abstract(TObject)
  protected
    FUsage: Cardinal;   // GL usage token chosen at Allocate time
    FCount: Int64;      // Number of T-sized records allocated
    FItemSize: Integer; // SizeOf(T) in bytes
  public
    { Allocates storage for ACount records of FItemSize bytes each.
      Calling Allocate twice reallocate the buffer (the old GPU object
      is destroyed first), so a changed particle count can be applied
      without recreating the wrapper object. }
    procedure Allocate(ACount: Int64; AUsage: Cardinal); virtual; abstract;

    { Binds the buffer to the given SSBO binding point for compute access. }
    procedure Bind(ABindingIndex: Cardinal); virtual; abstract;

    { Uploads Count records starting at AData into the whole buffer. }
    procedure Upload(const AData); virtual; abstract;

    { Uploads ACount records starting at AData into buffer record
      AStartIndex. }
    procedure UploadSlice(AStartIndex, ACount: Int64; const AData); virtual; abstract;

    { Downloads ACount records starting at buffer record AStartIndex into
      AData. }
    procedure Download(AStartIndex, ACount: Int64; out AData); virtual; abstract;

    { Maps the whole buffer for CPU write access (invalidate + write). }
    function MapWrite: Pointer; virtual; abstract;

    { Unmaps a previously mapped buffer. }
    procedure Unmap; virtual; abstract;

    { Zeroes the whole buffer ON THE GPU without any host-side memory
      traffic. Used together with lazy in-shader seeding (pcgHash) so
      hundreds of millions of records can be initialized in milliseconds
      - no multi-second CPU loop, no host RAM spike. }
    procedure ClearToZero; virtual; abstract;

    property Count: Int64 read FCount;
    property ItemSize: Integer read FItemSize;
    property Usage: Cardinal read FUsage;
  end;

  { Abstract compute kernel (shader program); concrete backends implement
    compilation, cached uniforms, dispatch and image binding. AFormat and
    AAccess take the GL numeric values declared above; SkiaImageFormatToGL
    / SkiaImageAccessToGL convert the friendly enums when preferred. }
  TSkiaComputeKernel = class abstract(TObject)
  protected
    FLastError: string;
  public
    { Compiles a compute kernel from GLSL source text. Returns True on
      success; on failure LastError holds the driver info log. }
    function LoadFromSource(const ASource: string): Boolean; virtual; abstract;

    { Compiles a compute kernel from a UTF-8 source file. }
    function LoadFromFile(const AFileName: string): Boolean; virtual; abstract;

    { Activates the program for uniform setup and dispatch. Requires the
      engine context to be current on the calling thread. }
    procedure Bind; virtual; abstract;

    { Deactivates the program. }
    procedure Unbind; virtual; abstract;

    { Cached uniform setters: the location is looked up once per name and
      remembered; unknown names return False and change nothing. SetUInt
      exists because reference simulations compare against a uint
      particle count - glUniform1i would cap at ~2.1B and force sign
      handling in the shader. }
    function SetInt(const AName: string; AValue: Integer): Boolean; virtual; abstract;
    function SetUInt(const AName: string; AValue: Cardinal): Boolean; virtual; abstract;
    function SetFloat(const AName: string; AValue: Single): Boolean; virtual; abstract;
    function SetVec2(const AName: string; AX, AY: Single): Boolean; virtual; abstract;
    function SetVec3(const AName: string; AX, AY, AZ: Single): Boolean; virtual; abstract;
    function SetVec4(const AName: string; AX, AY, AZ, AW: Single): Boolean; virtual; abstract;
    function SetMat4(const AName: string; const AValue: array of Single): Boolean; virtual; abstract;

    { Binds a texture id as a shader-writable image2D at the given image
      unit. Returns True on success. }
    function BindImageTexture(AUnit: Cardinal; ATextureId: Cardinal;
      AFormat: Cardinal = GL_RGBA8;
      AAccess: Cardinal = GL_WRITE_ONLY): Boolean; virtual; abstract;

    { Binds a texture id for SAMPLING (texture()) at the given sampler
      unit. Needed for the two-role pattern of the reference simulation:
      one texture object written as image2D by a precompute pass and then
      read back with hardware bilinear filtering by the main pass (e.g.
      the 256x256 RG16F curl field). Sampler unit and image unit stay
      fully separated, which some drivers require. }
    function BindSamplerTexture(AUnit: Cardinal; ATextureId: Cardinal): Boolean; virtual; abstract;

    { Launches AGroupsX * AGroupsY * AGroupsZ work groups. }
    procedure Dispatch(AGroupsX: Cardinal; AGroupsY: Cardinal = 1;
      AGroupsZ: Cardinal = 1); virtual; abstract;

    { Places a memory barrier so subsequent reads see compute writes. }
    procedure MemoryBarrier(ABarriers: Cardinal = GL_SHADER_STORAGE_BARRIER_BIT or
      GL_SHADER_IMAGE_ACCESS_BARRIER_BIT); virtual; abstract;

    property LastError: string read FLastError;
  end;

  { Abstract compute image: an engine-owned 2D texture that compute
    passes write via image2D (Bind through the kernel) and the host reads
    back asynchronously. This replaces Raylib's renderable TTexture2D in
    the Skia world: Skia cannot composite a GL texture directly, so the
    finished frame is copied out to system memory and wrapped via
    TSkImage.MakeFromRaster on the render thread.

    Readback model (async PBO ping-pong, as in the reference liquid
    component): BeginAsyncReadback issues the GPU->RAM transfer for the
    CURRENT frame and returns immediately (the DMA overlaps with the
    next frame's compute); EndAsyncReadback collects the transfer issued
    ONE FRAME EARLIER into the image's internal host buffer and returns
    a pointer to it. The pointer stays valid until the next
    EndAsyncReadback or destruction; AHasData is False for the very
    first frame after creation/resize (the demo then shows the zeroed
    buffer instead). }
  TSkiaComputeImage = class abstract(TObject)
  protected
    FWidth: Integer;
    FHeight: Integer;
    FFormat: Cardinal;
  public
    { Issues the async GPU->RAM transfer for the just-computed frame.
      Call AFTER the compute passes and their memory barriers, once per
      frame. Returns False when the image is not usable. }
    function BeginAsyncReadback: Boolean; virtual; abstract;

    { Collects the transfer issued in the PREVIOUS frame into the image's
      internal host buffer and returns it. Row stride is Width * 4 bytes
      (RGBA8/BGRA8 data); AHasData is False until one transfer has
      completed. }
    function EndAsyncReadback(out AHasData: Boolean): Pointer; virtual; abstract;

    { Raw backend texture handle for TSkiaComputeKernel.BindImageTexture
      / BindSamplerTexture. 0 before a successful creation. }
    function TextureId: Cardinal; virtual; abstract;

    property Width: Integer read FWidth;
    property Height: Integer read FHeight;
    property Format: Cardinal read FFormat;
  end;

  { Abstract compute engine: OWNS the offscreen graphics context. Unlike
    the Raylib backend (which hooks the host's active context), the Skia
    engine creates its own context on the calling thread and every object
    created from the engine (kernel, buffer, image) is thread-affine to
    that thread. The engine is the factory for kernels and buffers. }
  TSkiaComputeEngine = class abstract(TObject)
  protected
    FCaps: TSkiaComputeCaps;
    FLastError: string;
  public
    { Creates the offscreen context ON THE CALLING THREAD and queries the
      hardware caps. Returns True on success; on failure LastError holds
      the reason (e.g. 'OpenGL 4.3 Compute Shader nicht unterstuetzt').
      After a failed Initialize the engine must not be used again; free
      it and create a new one. }
    function Initialize: Boolean; virtual; abstract;

    { Releases the context. Must be called from the SAME thread as
      Initialize and only after every kernel/buffer/image created from
      the engine has been freed (their destructors need a current
      context to delete their GPU objects). Safe to call twice. }
    procedure Shutdown; virtual; abstract;

    { Makes the owned context current on the calling thread. Cheap
      insurance: the render thread calls this once per frame before any
      GL work, exactly like the reference's wglMakeCurrent in
      DispatchLiquid. Returns False when the context is gone. }
    function MakeContextCurrent: Boolean; virtual; abstract;

    { Releases the context binding of the calling thread. }
    procedure ReleaseContext; virtual; abstract;

    { True when the owned context is current on the calling thread. }
    function ContextIsCurrent: Boolean; virtual; abstract;

    { Kernel factory (requires a successfully initialized engine). }
    function CreateKernel: TSkiaComputeKernel; virtual; abstract;

    { Buffer factory (requires a successfully initialized engine). }
    function CreateBuffer: TSkiaComputeBufferBase; virtual; abstract;

    { Image factory (requires a successfully initialized engine). An image
      is an engine-owned 2D texture of the given internal format that
      compute passes write via image2D and the host reads back into
      system memory - the offscreen replacement for Raylib's renderable
      TTexture2D: Skia has no shareable GPU texture, so the frame gets
      copied out asynchronously (PBO ping-pong on GL) and wrapped via
      TSkImage.MakeFromRaster on the render thread. }
    function CreateImage(AWidth, AHeight: Integer;
      AFormat: Cardinal = GL_RGBA8): TSkiaComputeImage; virtual; abstract;

    { Hardware limits (zeroed before Initialize); RendererName carries
      the GPU name for HUD display. }
    property Caps: TSkiaComputeCaps read FCaps;
    property LastError: string read FLastError;
  end;

  TSkiaComputeEngineClass = class of TSkiaComputeEngine;



  { Cheap support check a backend registers with the core; it must not
    create any context (e.g. 'is opengl32.dll present?'). The real
    capability check happens inside TSkiaComputeEngine.Initialize. }
  TSkiaBackendSupportedFunc = function: Boolean;

  { Generic SSBO wrapper: one strongly-typed record layout on top of an
    engine buffer. T must be a plain record without managed fields
    because the buffer is raw GPU memory (std430-style flat layout).
    Large counts (hundreds of millions) should be initialized with
    ClearToZero + in-shader lazy seeding instead of Upload: a TArray<T>
    cannot hold more than MaxInt div ItemSize records anyway. }
  TSkiaComputeBuffer<T: record> = class(TObject)
  private
    FBuffer: TSkiaComputeBufferBase;
    FCount: Int64;
    function GetItemSize: Integer;
  public
    { Creates the SSBO with storage for ACount records of T on the given
      engine (which must be initialized on the CALLING thread). AUsage
      defaults to GL_DYNAMIC_DRAW; use GL_DYNAMIC_COPY for GPU-resident
      ping-pong buffers. }
    constructor Create(AEngine: TSkiaComputeEngine; ACount: Int64;
      AUsage: Cardinal = GL_DYNAMIC_DRAW);
    destructor Destroy; override;

    { Reallocates the underlying GPU buffer for a new record count (the
      old GPU object is destroyed). The contents are undefined after
      this call; use ClearToZero for deterministic lazy GPU seeding. }
    procedure Reallocate(ACount: Int64; AUsage: Cardinal = GL_DYNAMIC_DRAW);

    { Binds the buffer to SSBO binding index ABindingIndex. }
    procedure Bind(ABindingIndex: Cardinal);

    { Uploads a full array of T; length must not exceed the allocated
      count. }
    procedure Upload(const AData: TArray<T>);

    { Uploads ACount records from AData (the slice itself) into the buffer
      starting at record index AStartIndex. }
    procedure UploadSlice(AStartIndex, ACount: Int64; const AData: TArray<T>);

    { Downloads the whole buffer into AData (resized automatically).
      Raises when the buffer is too large for one host array - use
      DownloadSlice or keep huge buffers GPU-resident. }
    procedure Download(var AData: TArray<T>);

    { GPU-side zeroing of the whole buffer (no host memory traffic). }
    procedure ClearToZero;

    { Maps the whole buffer for CPU writes; the returned pointer is valid
      only until Unmap is called. }
    function MapWrite: Pointer;
    procedure Unmap;

    { Raw backend buffer for advanced use (direct GL, extra barriers). }
    property Buffer: TSkiaComputeBufferBase read FBuffer;
    property Count: Int64 read FCount;
    property ItemSize: Integer read GetItemSize;
  end;

{ Backend registration. Backend units call this from their initialization
  section. When several backends can run, the one registered LAST wins:
  register generic backends first, specialized ones last. }
procedure RegisterSkiaComputeBackend(const AName: string;
  ASupported: TSkiaBackendSupportedFunc; AEngineClass: TSkiaComputeEngineClass);

{ Number of registered backends (diagnostics). }
function SkiaComputeBackendCount: Integer;

{ Name of the registered backend at AIndex ('' when out of range). }
function SkiaComputeBackendName(AIndex: Integer): string;

{ Creates an instance of the last registered backend that declares
  itself supported. Returns nil when no backend can run here. The caller
  owns the engine and must call Initialize ON ITS RENDER THREAD. }
function CreateSkiaComputeEngine: TSkiaComputeEngine;

{ Converts the friendly barrier set to the numeric GL mask. }
function SkiaBarriersToBits(ABarriers: TSkiaComputeBarriers): Cardinal;

{ Converts the friendly buffer usage enum to the GL usage token. }
function SkiaUsageToGL(AUsage: TSkiaComputeUsage): Cardinal;

{ Converts the friendly image format enum to the GL format value. }
function SkiaImageFormatToGL(AFormat: TSkiaImageFormat): Cardinal;

{ Converts the friendly image access enum to the GL access value. }
function SkiaImageAccessToGL(AAccess: TSkiaImageAccess): Cardinal;

implementation

type
  TSkiaBackendInfo = record
    Name: string;
    Supported: TSkiaBackendSupportedFunc;
    EngineClass: TSkiaComputeEngineClass;
  end;

var
  Backends: array of TSkiaBackendInfo;

procedure RegisterSkiaComputeBackend(const AName: string;
  ASupported: TSkiaBackendSupportedFunc; AEngineClass: TSkiaComputeEngineClass);
var
  N: Integer;
begin
  { Replace an existing registration of the same name so re-registration
    never duplicates entries. }
  for N := 0 to High(Backends) do
    if SameText(Backends[N].Name, AName) then
    begin
      Backends[N].Supported := ASupported;
      Backends[N].EngineClass := AEngineClass;
      Exit;
    end;
  N := Length(Backends);
  SetLength(Backends, N + 1);
  Backends[N].Name := AName;
  Backends[N].Supported := ASupported;
  Backends[N].EngineClass := AEngineClass;
end;

function SkiaComputeBackendCount: Integer;
begin
  Result := Length(Backends);
end;

function SkiaComputeBackendName(AIndex: Integer): string;
begin
  if (AIndex >= 0) and (AIndex <= High(Backends)) then
    Result := Backends[AIndex].Name
  else
    Result := '';
end;

function CreateSkiaComputeEngine: TSkiaComputeEngine;
var
  I: Integer;
  Idx: Integer;
begin
  Result := nil;
  { Pick the LAST registered backend that declares itself supported -
    identical selection order to the Raylib core. }
  Idx := -1;
  for I := 0 to High(Backends) do
    if Assigned(Backends[I].Supported) and Backends[I].Supported() then
      Idx := I;
  if Idx < 0 then
    Exit;
  Result := Backends[Idx].EngineClass.Create;
end;

function SkiaBarriersToBits(ABarriers: TSkiaComputeBarriers): Cardinal;
begin
  Result := 0;
  if scbVertexAttribArray in ABarriers then Result := Result or $00000001;
  if scbElementArray in ABarriers then Result := Result or $00000002;
  if scbUniform in ABarriers then Result := Result or $00000004;
  if scbTextureFetch in ABarriers then Result := Result or $00000008;
  if scbShaderImageAccess in ABarriers then Result := Result or $00000020;
  if scbCommand in ABarriers then Result := Result or $00000040;
  if scbTextureUpdate in ABarriers then Result := Result or $00000100;
  if scbBufferUpdate in ABarriers then Result := Result or $00000200;
  if scbFramebuffer in ABarriers then Result := Result or $00000400;
  if scbClientMappedBuffers in ABarriers then Result := Result or $00004000;
  if scbShaderStorage in ABarriers then Result := Result or $00002000;
  if scbQueryBuffer in ABarriers then Result := Result or $00008000;
  if scbAll in ABarriers then Result := $FFFFFFFF;
end;

function SkiaUsageToGL(AUsage: TSkiaComputeUsage): Cardinal;
begin
  case AUsage of
    scuStreamDraw:  Result := GL_STREAM_DRAW;
    scuStreamRead:  Result := GL_STREAM_READ;
    scuStreamCopy:  Result := GL_STREAM_COPY;
    scuStaticDraw:  Result := GL_STATIC_DRAW;
    scuStaticRead:  Result := GL_STATIC_READ;
    scuStaticCopy:  Result := GL_STATIC_COPY;
    scuDynamicDraw: Result := GL_DYNAMIC_DRAW;
    scuDynamicRead: Result := GL_DYNAMIC_READ;
    scuDynamicCopy: Result := GL_DYNAMIC_COPY;
  else
    Result := GL_DYNAMIC_DRAW;
  end;
end;

function SkiaImageFormatToGL(AFormat: TSkiaImageFormat): Cardinal;
begin
  Result := Cardinal(AFormat); // enum ordinals are the GL values already
end;

function SkiaImageAccessToGL(AAccess: TSkiaImageAccess): Cardinal;
begin
  case AAccess of
    siaReadOnly:  Result := GL_READ_ONLY;
    siaWriteOnly: Result := GL_WRITE_ONLY;
    siaReadWrite: Result := GL_READ_WRITE;
  else
    Result := GL_WRITE_ONLY;
  end;
end;

{ TSkiaComputeBuffer<T> }

constructor TSkiaComputeBuffer<T>.Create(AEngine: TSkiaComputeEngine;
  ACount: Int64; AUsage: Cardinal);
begin
  inherited Create;
  if AEngine = nil then
    raise ESkiaCompute.Create('TSkiaComputeBuffer requires an initialized engine.');
  if ACount < 1 then
    raise ESkiaCompute.Create('TSkiaComputeBuffer requires a positive record count.');
  FBuffer := AEngine.CreateBuffer();
  FBuffer.FItemSize := SizeOf(T);
  FBuffer.Allocate(ACount, AUsage);
  FCount := FBuffer.Count;
end;

destructor TSkiaComputeBuffer<T>.Destroy;
begin
  FreeAndNil(FBuffer);
  inherited;
end;

function TSkiaComputeBuffer<T>.GetItemSize: Integer;
begin
  if FBuffer <> nil then
    Result := FBuffer.ItemSize
  else
    Result := SizeOf(T);
end;

procedure TSkiaComputeBuffer<T>.Reallocate(ACount: Int64; AUsage: Cardinal);
begin
  if FBuffer = nil then
    raise ESkiaCompute.Create('TSkiaComputeBuffer is not allocated.');
  if ACount < 1 then
    raise ESkiaCompute.Create('TSkiaComputeBuffer.Reallocate requires a positive record count.');
  FBuffer.Allocate(ACount, AUsage);
  FCount := FBuffer.Count;
end;

procedure TSkiaComputeBuffer<T>.Bind(ABindingIndex: Cardinal);
begin
  if FBuffer = nil then
    raise ESkiaCompute.Create('TSkiaComputeBuffer is not allocated.');
  FBuffer.Bind(ABindingIndex);
end;

procedure TSkiaComputeBuffer<T>.Upload(const AData: TArray<T>);
begin
  if Length(AData) = 0 then
    raise ESkiaCompute.Create('TSkiaComputeBuffer.Upload requires a non-empty array.');
  if Int64(Length(AData)) > FCount then
    raise ESkiaCompute.CreateFmt('TSkiaComputeBuffer.Upload: %d records exceed the allocated %d.', [Length(AData), FCount]);

  if Int64(Length(AData)) = FCount then
    FBuffer.Upload(AData[0])
  else
    FBuffer.UploadSlice(0, Length(AData), AData[0]);
end;

procedure TSkiaComputeBuffer<T>.UploadSlice(AStartIndex, ACount: Int64;
  const AData: TArray<T>);
begin
  if (ACount < 1) or (Int64(Length(AData)) < ACount) then
    raise ESkiaCompute.Create('TSkiaComputeBuffer.UploadSlice: slice count exceeds the supplied array.');
  if (AStartIndex < 0) or (AStartIndex + ACount > FCount) then
    raise ESkiaCompute.CreateFmt('TSkiaComputeBuffer.UploadSlice: range %d..%d exceeds the allocated %d records.', [AStartIndex, AStartIndex + ACount - 1, FCount]);
  FBuffer.UploadSlice(AStartIndex, ACount, AData[0]);
end;

procedure TSkiaComputeBuffer<T>.Download(var AData: TArray<T>);
var
  MaxHostCount: Int64;
begin
  if (FBuffer = nil) or (FCount = 0) then
    raise ESkiaCompute.Create('TSkiaComputeBuffer.Download requires an allocated buffer.');
  { A dynamic array cannot hold more than MaxInt bytes; for the huge
    GPU-resident buffers use in-shader seeding and skip host readback. }
  MaxHostCount := Int64(MaxInt) div ItemSize;
  if FCount > MaxHostCount then
    raise ESkiaCompute.CreateFmt('TSkiaComputeBuffer.Download: %d records do not fit into one host array (max %d). Keep such buffers GPU-resident.', [FCount, MaxHostCount]);
  SetLength(AData, Integer(FCount));
  FBuffer.Download(0, FCount, AData[0]);
end;

procedure TSkiaComputeBuffer<T>.ClearToZero;
begin
  if FBuffer = nil then
    raise ESkiaCompute.Create('TSkiaComputeBuffer is not allocated.');
  FBuffer.ClearToZero;
end;

function TSkiaComputeBuffer<T>.MapWrite: Pointer;
begin
  if FBuffer = nil then
    raise ESkiaCompute.Create('TSkiaComputeBuffer is not allocated.');
  Result := FBuffer.MapWrite;
end;

procedure TSkiaComputeBuffer<T>.Unmap;
begin
  if FBuffer <> nil then
    FBuffer.Unmap;
end;

end.
