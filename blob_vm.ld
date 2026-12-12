ENTRY(blob_vm_main)

SECTIONS
{
    . = 0x43000000;

    .text : {
        *(.text.entry)
        *(.text*)
    }

    .rodata : ALIGN(16) {
        *(.rodata*)
    }

    .data : ALIGN(16) {
        *(.data*)
    }

    .bss (NOLOAD) : ALIGN(16) {
        *(.bss*)
        *(COMMON)
    }

    /DISCARD/ : { *(.comment) *(.note*) *(.eh_frame*) }
}
