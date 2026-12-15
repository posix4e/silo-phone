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
        _vm_bss_start = .;
        *(.bss*)
        *(COMMON)
        . = ALIGN(16);
        _vm_bss_end = .;
    }

    /DISCARD/ : { *(.comment) *(.note*) *(.eh_frame*) }
}
