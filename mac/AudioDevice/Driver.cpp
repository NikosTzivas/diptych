// "Diptych Tablet": a sound output that appears in the Mac's Sound menu.
// It throws the samples away on purpose. Diptych captures the system sound with
// ScreenCaptureKit and sends it to the tablet while this device is selected.
#include <aspl/Driver.hpp>

#include <CoreAudio/AudioServerPlugIn.h>

namespace {

std::shared_ptr<aspl::Driver> makeDriver()
{
    auto context = std::make_shared<aspl::Context>();

    aspl::DeviceParameters params;
    params.Name = "Diptych Tablet";
    params.Manufacturer = "Diptych";
    params.DeviceUID = "app.diptych.audio.tablet";   // the app looks for this
    params.SampleRate = 48000;
    params.ChannelCount = 2;

    auto device = std::make_shared<aspl::Device>(context, params);
    // The volume and mute controls make the Mac's volume keys work.
    device->AddStreamWithControlsAsync(aspl::Direction::Output);

    auto plugin = std::make_shared<aspl::Plugin>(context);
    plugin->AddDevice(device);

    return std::make_shared<aspl::Driver>(context, plugin);
}

} // namespace

extern "C" void* DiptychAudioEntryPoint(CFAllocatorRef, CFUUIDRef type)
{
    if (!CFEqual(type, kAudioServerPlugInTypeUUID)) {
        return nullptr;
    }
    static std::shared_ptr<aspl::Driver> driver = makeDriver();
    return driver->GetReference();
}
