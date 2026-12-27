#ifndef MPVVIDEOITEM_H
#define MPVVIDEOITEM_H

#include <MpvAbstractItem>

class PlayerComponent;

class MpvVideoItem : public MpvAbstractItem
{
    Q_OBJECT
    QML_ELEMENT

public:
    explicit MpvVideoItem(QQuickItem *parent = nullptr);
    void setPlayerComponent(PlayerComponent* player);

    MpvController* controller() { return mpvController(); }

#ifdef HAVE_METAL_UPSCALE
    Renderer* createRenderer() const override;
    std::shared_ptr<MpvResourceManager> resourceManager() const;
    bool upscaleEnabled() const { return m_upscale; }
#endif

private:
    void initialize();

    PlayerComponent* m_player = nullptr;
    bool m_initialized = false;
    bool m_ready = false;
    bool m_upscale = false;
};

#endif // MPVVIDEOITEM_H
