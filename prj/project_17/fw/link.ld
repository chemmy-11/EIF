ENTRY(_reset)
MEMORY { local_ram (rwx) : ORIGIN = 0, LENGTH = 64K }
SECTIONS {
    .vectors 0 : { KEEP(*(.vectors.reset)) } > local_ram
    .text 0x50 : { *(.text.start) *(.text*) } > local_ram
    .rodata : { *(.rodata*) *(.sdata2*) } > local_ram
    .data : { *(.data*) *(.sdata*) } > local_ram
    .bss (NOLOAD) : {
        . = ALIGN(4);
        __bss_start = .;
        *(.bss*) *(.sbss*) *(COMMON)
        . = ALIGN(4);
        __bss_end = .;
    } > local_ram
    ASSERT(__bss_end < 0xe000, "Firmware overlaps stack")
}
