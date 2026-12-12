/* host_hooks.h -- 主机侧离线回放用的最小钩子（只替换 UART 与寄存器 I/O）
 *
 * 与 PC1 的复验方法一致：编译 prj17 生产 C 协议处理函数，把 UART 换成内存捕获、
 * 把 AXI-Lite 寄存器换成普通数组，然后用 PC1 的原始帧回放。
 */
#ifndef HOST_HOOKS_H
#define HOST_HOOKS_H

#include <stdint.h>

void host_capture(char c);
int  host_getc(void);
void host_pl_step(void);

#define REG_BASE   ((uint32_t)(uintptr_t)host_regs)
#define UART_BASE  ((uint32_t)(uintptr_t)host_uart)

#endif
