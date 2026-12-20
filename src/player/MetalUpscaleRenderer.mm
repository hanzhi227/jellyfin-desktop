// MetalFX Spatial 2x upscaling for the mpv video item (macOS only).
// mpv renders at half the output size into an IOSurface shared by GL and Metal,
// MTLFXSpatialScaler upscales it into a full size IOSurface, which is blitted
// into Qt's FBO. Ported from VScaler's MetalFXScaler.
#define GL_SILENCE_DEPRECATION

#include "MetalUpscaleRenderer.h"
#include "MpvVideoItem.h"
#include "mpvabstractitem_p.h"

#include <QOpenGLContext>
#include <QOpenGLExtraFunctions>
#include <QOpenGLFramebufferObject>
#include <QDebug>

#import <Metal/Metal.h>
#import <MetalFX/MetalFX.h>
#import <IOSurface/IOSurface.h>
#include <OpenGL/OpenGL.h>
#include <OpenGL/CGLIOSurface.h>

#ifndef GL_TEXTURE_RECTANGLE
#define GL_TEXTURE_RECTANGLE 0x84F5
#endif
#ifndef GL_UNSIGNED_INT_8_8_8_8_REV
#define GL_UNSIGNED_INT_8_8_8_8_REV 0x8367
#endif
#ifndef GL_BGRA
#define GL_BGRA 0x80E1
#endif

namespace
{
// One IOSurface seen as both a GL rectangle texture (in an FBO) and a Metal texture.
struct SharedSurface
{
  IOSurfaceRef surface = nullptr;
  GLuint tex = 0;
  GLuint fbo = 0;
  id<MTLTexture> mtl = nil;
  int w = 0, h = 0;

  void release(QOpenGLExtraFunctions* gl)
  {
    if (fbo) gl->glDeleteFramebuffers(1, &fbo);
    if (tex) gl->glDeleteTextures(1, &tex);
    if (surface) CFRelease(surface);
    *this = SharedSurface();
  }

  bool create(QOpenGLExtraFunctions* gl, id<MTLDevice> device, int width, int height, MTLTextureUsage usage)
  {
    w = width;
    h = height;
    NSDictionary* props = @{
      (__bridge NSString*)kIOSurfaceWidth : @(w),
      (__bridge NSString*)kIOSurfaceHeight : @(h),
      (__bridge NSString*)kIOSurfaceBytesPerElement : @4,
      (__bridge NSString*)kIOSurfacePixelFormat : @(static_cast<uint32_t>('BGRA')),
    };
    surface = IOSurfaceCreate((__bridge CFDictionaryRef)props);
    if (!surface)
      return false;

    gl->glGenTextures(1, &tex);
    gl->glBindTexture(GL_TEXTURE_RECTANGLE, tex);
    CGLError err = CGLTexImageIOSurface2D(CGLGetCurrentContext(), GL_TEXTURE_RECTANGLE, GL_RGBA8, w, h,
                                          GL_BGRA, GL_UNSIGNED_INT_8_8_8_8_REV, surface, 0);
    gl->glBindTexture(GL_TEXTURE_RECTANGLE, 0);
    if (err != kCGLNoError)
      return false;

    gl->glGenFramebuffers(1, &fbo);
    gl->glBindFramebuffer(GL_FRAMEBUFFER, fbo);
    gl->glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_RECTANGLE, tex, 0);
    bool complete = gl->glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE;
    if (!complete)
      return false;

    MTLTextureDescriptor* d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                 width:w height:h mipmapped:NO];
    d.usage = usage;
    mtl = [device newTextureWithDescriptor:d iosurface:surface plane:0];
    return mtl != nil;
  }
};
}

struct MetalUpscaleRenderer::State
{
  id<MTLDevice> device = nil;
  id<MTLCommandQueue> queue = nil;
  id scaler = nil; // id<MTLFXSpatialScaler>, typed loosely for the @available guard
  SharedSurface in, out;
  bool failed = false;
};

MetalUpscaleRenderer::MetalUpscaleRenderer() : m_state(new State) {}

MetalUpscaleRenderer::~MetalUpscaleRenderer()
{
  if (auto* ctx = QOpenGLContext::currentContext())
  {
    m_state->in.release(ctx->extraFunctions());
    m_state->out.release(ctx->extraFunctions());
  }
  delete m_state;
}

void MetalUpscaleRenderer::synchronize(QQuickFramebufferObject* item)
{
  MpvRenderer::synchronize(item);
  auto* video = static_cast<MpvVideoItem*>(item);
  m_enabled = video->upscaleEnabled();
  if (!m_resources)
    m_resources = video->resourceManager();
}

void MetalUpscaleRenderer::render()
{
  if (!m_enabled || m_state->failed || !renderUpscaled())
    MpvRenderer::render();
}

bool MetalUpscaleRenderer::renderUpscaled()
{
  if (@available(macOS 13.0, *))
  {
    State& s = *m_state;
    QOpenGLFramebufferObject* target = framebufferObject();
    auto* gl = QOpenGLContext::currentContext()->extraFunctions();
    if (!m_resources || !m_resources->mpvRenderContext)
      return false;

    const int outW = target->width(), outH = target->height();
    const int inW = qMax(1, outW / 2), inH = qMax(1, outH / 2);

    if (!s.device)
    {
      s.device = MTLCreateSystemDefaultDevice();
      s.queue = [s.device newCommandQueue];
      if (!s.queue || ![MTLFXSpatialScalerDescriptor supportsDevice:s.device])
      {
        qWarning() << "MetalFX upscaling unavailable on this GPU, using normal rendering";
        s.failed = true;
        return false;
      }
    }

    if (s.out.w != outW || s.out.h != outH)
    {
      s.in.release(gl);
      s.out.release(gl);
      MTLFXSpatialScalerDescriptor* d = [MTLFXSpatialScalerDescriptor new];
      d.inputWidth = inW;
      d.inputHeight = inH;
      d.outputWidth = outW;
      d.outputHeight = outH;
      d.colorTextureFormat = MTLPixelFormatBGRA8Unorm;
      d.outputTextureFormat = MTLPixelFormatBGRA8Unorm;
      // mpv outputs display-ready gamma-encoded RGB, which MetalFX calls perceptual
      d.colorProcessingMode = MTLFXSpatialScalerColorProcessingModePerceptual;
      id<MTLFXSpatialScaler> scaler = [d newSpatialScalerWithDevice:s.device];
      bool ok = scaler
        && s.in.create(gl, s.device, inW, inH, scaler.colorTextureUsage)
        && s.out.create(gl, s.device, outW, outH, scaler.outputTextureUsage);
      target->bind();
      if (!ok)
      {
        qWarning() << "MetalFX upscaler setup failed for" << outW << "x" << outH << ", using normal rendering";
        s.in.release(gl);
        s.out.release(gl);
        s.failed = true;
        return false;
      }
      scaler.colorTexture = s.in.mtl;
      scaler.outputTexture = s.out.mtl;
      s.scaler = scaler;
      qInfo() << "MetalFX upscaling" << inW << "x" << inH << "->" << outW << "x" << outH;
    }

    mpv_opengl_fbo mpfbo{static_cast<int>(s.in.fbo), inW, inH, 0};
    int flipY = 0;
    mpv_render_param params[] = {{MPV_RENDER_PARAM_OPENGL_FBO, &mpfbo},
                                 {MPV_RENDER_PARAM_FLIP_Y, &flipY},
                                 {MPV_RENDER_PARAM_INVALID, nullptr}};
    int result = mpv_render_context_render(m_resources->mpvRenderContext, params);
    if (result < 0)
    {
      target->bind();
      return false;
    }
    gl->glFlush(); // IOSurface contents must reach the GPU before Metal reads them

    id<MTLFXSpatialScaler> scaler = s.scaler;
    id<MTLCommandBuffer> cb = [s.queue commandBuffer];
    [scaler encodeToCommandBuffer:cb];
    [cb commit];
    [cb waitUntilCompleted]; // GL reads the output right after; ~1 ms for 1080p -> 4K

    gl->glBindFramebuffer(GL_READ_FRAMEBUFFER, s.out.fbo);
    gl->glBindFramebuffer(GL_DRAW_FRAMEBUFFER, target->handle());
    gl->glBlitFramebuffer(0, 0, outW, outH, 0, 0, outW, outH, GL_COLOR_BUFFER_BIT, GL_NEAREST);
    target->bind();
    return true;
  }
  return false;
}

// MpvVideoItem pieces that need the MpvQt private header live here (mac static MpvQt only).
std::shared_ptr<MpvResourceManager> MpvVideoItem::resourceManager() const
{
  return d_ptr->m_mpvResourceManager;
}

QQuickFramebufferObject::Renderer* MpvVideoItem::createRenderer() const
{
  return new MetalUpscaleRenderer();
}
