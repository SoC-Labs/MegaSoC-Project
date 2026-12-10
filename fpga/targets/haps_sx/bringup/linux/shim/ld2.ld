ENTRY(_start)
SECTIONS
{
    . = 0x80020000;
    .text   : { *(.text*) }
    .rodata : { *(.rodata*) . = ALIGN(8); }
    /DISCARD/ : { *(.note*) *(.comment) *(.eh_frame*) }
}
