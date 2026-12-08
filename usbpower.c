// Reads bMaxPower from a USB device's configuration descriptor (no device open needed).
#include <IOKit/IOKitLib.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/usb/IOUSBLib.h>
int usb_max_power_mA(unsigned int service, int curConfig) {
    IOCFPlugInInterface **plug = NULL; SInt32 score = 0;
    if (IOCreatePlugInInterfaceForService(service, kIOUSBDeviceUserClientTypeID, kIOCFPlugInInterfaceID, &plug, &score) != kIOReturnSuccess || !plug) return -1;
    IOUSBDeviceInterface **dev = NULL;
    HRESULT r = (*plug)->QueryInterface(plug, CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID), (LPVOID *)&dev);
    (*plug)->Release(plug);
    if (r || !dev) return -1;
    int mA = -1; UInt8 n = 0, speed = 0;
    (*dev)->GetDeviceSpeed(dev, &speed);
    int unit = speed >= kUSBDeviceSpeedSuper ? 8 : 2;
    if ((*dev)->GetNumberOfConfigurations(dev, &n) == kIOReturnSuccess) {
        for (UInt8 i = 0; i < n; i++) {
            IOUSBConfigurationDescriptorPtr cfg = NULL;
            if ((*dev)->GetConfigurationDescriptorPtr(dev, i, &cfg) != kIOReturnSuccess || !cfg) continue;
            if (mA < 0 || cfg->bConfigurationValue == curConfig) mA = cfg->MaxPower * unit;
            if (cfg->bConfigurationValue == curConfig) break;
        }
    }
    (*dev)->Release(dev);
    return mA;
}
