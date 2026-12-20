add_sources(PlayerComponent.cpp PlayerComponent.h)
add_sources(AlbumArtProvider.cpp AlbumArtProvider.h)
add_sources(MpvVideoItem.cpp MpvVideoItem.h)
add_sources(OpenGLDetect.cpp OpenGLDetect.h)
add_sources(QtHelper.h)

if(APPLE AND USE_STATIC_MPVQT)
  add_sources(MetalUpscaleRenderer.mm MetalUpscaleRenderer.h)
endif()
