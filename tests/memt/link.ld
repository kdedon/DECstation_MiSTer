OUTPUT_ARCH(mips)
ENTRY(_start)
SECTIONS
{
	. = LOAD;
	.text : { *(.head) *(.text*) *(.rodata*) *(.data*) *(.sdata*) *(.tail) . = ALIGN(16); }
	.bss : { __bss_start = .; *(.bss*) *(.sbss*) *(COMMON) . = ALIGN(16); }
	_end = .;
	/DISCARD/ : { *(.note*) *(.MIPS.abiflags) *(.reginfo) *(.pdr) *(.comment) *(.gnu.attributes) }
}
