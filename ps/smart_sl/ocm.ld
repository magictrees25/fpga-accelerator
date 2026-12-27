ENTRY(_start)
MEMORY {
    OCM (rwx) : ORIGIN = 0x00010000, LENGTH = 0x00010000
}
SECTIONS {
    .text : { KEEP(*(.text.start)) *(.text*) } > OCM
    .rodata : { *(.rodata*) } > OCM
    .data : { *(.data*) } > OCM
    .bss : { *(.bss*) *(COMMON) } > OCM
    /DISCARD/ : { *(.ARM.exidx*) *(.ARM.extab*) *(.comment) }
}
