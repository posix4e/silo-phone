.section .rodata.blob_vm, "a"
.balign 4096
.global _blob_vm_start
.global _blob_vm_end
_blob_vm_start:
    .incbin "build/blob_vm.bin"
_blob_vm_end:
