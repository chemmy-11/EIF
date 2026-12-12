.section .vectors.reset, "ax"
.global _reset
_reset:
    bri _start

.section .text.start, "ax"
.global _start
_start:
    addik r1,r0,0xfff0
    addik r13,r0,0
    addik r2,r0,0
    addik r3,r0,__bss_start
    addik r4,r0,__bss_end
clear_bss:
    xor r5,r3,r4
    beqi r5,enter_firmware
    swi r0,r3,0
    addik r3,r3,4
    bri clear_bss
enter_firmware:
    brlid r15,run_firmware
    nop
    bri enter_firmware
