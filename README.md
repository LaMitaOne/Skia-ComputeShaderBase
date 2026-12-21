# Skia-ComputeShaderBase v1.0

**A zero-dependency, multi-backend-ready Compute Shader, Storage Buffer, and `ISkCanvas` output base library for Skia4Delphi (`Delphi 11 / 12 / 13`, FMX & VCL).**
            
[![Ask DeepWiki](https://deepwiki.com/badge.svg)](https://deepwiki.com/LaMitaOne/Skia-ComputeShaderBase)    
      
<img height="400" alt="Unbenannt" src="https://github.com/user-attachments/assets/fe808a60-06bb-4409-b307-c87236105ec5" />


Skia4Delphi excels at high-DPI vector graphics, typography, and hardware-accelerated 2D rendering, but does not expose general-purpose GPU Compute Shaders or Shader Storage Buffer Objects (SSBOs). **Skia-ComputeShaderBase** bridges that gap in pure Object Pascal—running compute shaders on an offscreen GPU context (`RGBA8` `image2D` output) and blitting the result onto any FMX or VCL `ISkCanvas` via async double-buffered PBO readback and `TSkImage.MakeFromRaster`.

*(Compiled demo `.exe` and full sample project included—nothing to install.)*

---

## ✨ Key Features

- **Zero External Third-Party Packages:** Uses only standard Delphi RTL units and `System.Skia` plus dynamic runtime API loading (`opengl32.dll` / `wglGetProcAddress`)—no external OpenGL headers or extra DLLs required.
- **Async PBO Readback & `ISkCanvas` Output (`TSkiaComputeImage`):** Renders compute output (`RGBA8` `image2D`) via non-blocking double-buffered PBO ping-pong (`BeginAsyncReadback` / `EndAsyncReadback`) and zero-copy `TSkImage.MakeFromRaster` directly onto any FMX or VCL `ISkCanvas`.
- **Type-Safe Generic Storage Buffers (`TSkiaComputeBuffer<T: record>`):** Easy `Upload`, `UploadSlice`, `Download`, and `MapWrite` / `Unmap` for structured GPU buffers (`std430`).
- **Cached Uniform Helpers & Explicit Barriers:** Fast uniform updates (`SetInt`, `SetUInt`, `SetFloat`, `SetVec2`, `SetVec3`, `SetVec4`, `SetMat4`) with location caching and clean `MemoryBarrier` synchronization.
- **Multi-Backend-Ready Architecture:** Decoupled platform-agnostic core (`Yutani.Skia.ComputeShaderBase.pas`) with pluggable backend registration (`CreateSkiaComputeEngine`)—shipping with **OpenGL 4.3** (`Yutani.Skia.ComputeShaderBase.OpenGL.pas`) and ready for future Vulkan, GLES 3.1, and Metal backends.

---

## 🛠 Requirements

- **Delphi 11 / 12 / 13** (Win32 or Win64, with built-in **Skia4Delphi** enabled)
- GPU & driver supporting **OpenGL 4.3+** (supported on virtually all NVIDIA, AMD, and Intel GPUs since ~2012, including Intel HD 500+ iGPUs)

---

## 📄 License

Apache License 2.0 — Part of the [Yutani](https://github.com/LaMitaOne/Yutani-Building-better-worlds) ecosystem.
