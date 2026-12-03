// HotSpot symbols referenced by the Zero-on-iOS build but only defined in os_cpu/bsd_aarch64
// (MACOS_AARCH64). iOS gives us no MAP_JIT, so W^X toggling is a no-op. See spikes/M0-results.md.
#include <TargetConditionals.h>
#if !TARGET_OS_SIMULATOR
#include <stdbool.h>
int DefaultWXWriteMode = 0; // WXWrite
__thread _Bool os_jit_exec_enabled __asm__("__ZN2os17_jit_exec_enabledE") = 0;
void os_thread_wx_enable_write_impl(void) __asm__("__ZN2os27thread_wx_enable_write_implEv");
void os_thread_wx_enable_write_impl(void) {}
bool Thread_wx_enable_write(void *self) __asm__("__ZN6Thread15wx_enable_writeEv");
bool Thread_wx_enable_write(void *self) { (void)self; return false; }
#endif
