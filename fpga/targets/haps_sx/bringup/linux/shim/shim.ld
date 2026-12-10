/* megasoc_el3_shim: flat binary at the monitor's RAM load address */
ENTRY(_start)
SECTIONS
{
    . = 0x80000000;
    .text   : { *(.text*) }
    .rodata : { *(.rodata*) . = ALIGN(8); }
    /DISCARD/ : { *(.note*) *(.comment) *(.eh_frame*) }
}
