#ifndef METALUPSCALERENDERER_H
#define METALUPSCALERENDERER_H

#include "mpvrenderer.h"

// MpvRenderer that can upscale 2x with MetalFX Spatial (toggled by MpvVideoItem::upscaleEnabled).
class MetalUpscaleRenderer : public MpvRenderer
{
public:
  MetalUpscaleRenderer();
  ~MetalUpscaleRenderer() override;

  void synchronize(QQuickFramebufferObject* item) override;
  void render() override;

private:
  bool renderUpscaled();

  struct State;
  State* m_state;
  bool m_enabled = false;
  std::shared_ptr<MpvResourceManager> m_resources;
};

#endif // METALUPSCALERENDERER_H
