OUTPUT_ARCH(mips)
ENTRY(_start)
SECTIONS
{
	. = 0xbfc00000;
	.reset : { *(.reset) *crt0*(.text*) }
	. = 0x80020000;              /* the program, loaded into RAM, runs cached */
	.text : AT(0x00020000) { *(.text*) *(.rodata*) *(.data*) *(.sdata*) *(.bss*) *(.sbss*) *(COMMON) }
	/DISCARD/ : { *(.note*) *(.MIPS.abiflags) *(.reginfo) *(.pdr) *(.comment) *(.gnu.attributes) }
}
