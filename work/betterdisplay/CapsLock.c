#include <stdbool.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/hidsystem/IOHIDLib.h>
#include <IOKit/hidsystem/IOHIDParameter.h>
static kern_return_t openKeyboard(io_connect_t *connection) {
    io_service_t service=IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching("IOHIDSystem"));
    if (!service) return kIOReturnNotFound;
    kern_return_t result=IOServiceOpen(service,mach_task_self(),kIOHIDParamConnectType,connection);
    IOObjectRelease(service);return result;
}
int UUCapsRead(int *value) {
    io_connect_t connection=IO_OBJECT_NULL; kern_return_t result=openKeyboard(&connection);
    if(result!=KERN_SUCCESS) return result;
    bool state=false;result=IOHIDGetModifierLockState(connection,kIOHIDCapsLockState,&state);
    IOServiceClose(connection);if(result==KERN_SUCCESS)*value=state?1:0;return result;
}
int UUCapsSet(int value) {
    io_connect_t connection=IO_OBJECT_NULL;kern_return_t result=openKeyboard(&connection);
    if(result!=KERN_SUCCESS) return result;
    result=IOHIDSetModifierLockState(connection,kIOHIDCapsLockState,value!=0);
    IOServiceClose(connection);return result;
}
