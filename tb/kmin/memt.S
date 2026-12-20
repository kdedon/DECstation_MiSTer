# Boot ROM for the memory test (tb_dec5k +memt): sets up the memory banks,
# loads the test as a ROM would, MODEL 1 (KN01), 2 (KN02) or 3 (KN02-BA),
# with ARGS, and gives it the ROM calls it uses. Characters go to PUTC and
# the end to DONE, for the bench.
	.set	noreorder
	.equ	LOAD, 0x80030000
	.equ	PUTC, 0xa0000ff0
	.equ	DONE, 0xa0000ff4

	.text
	.globl	_start
_start:
	b	start
	nop
	.org	0x10				# the KN01's entries
	b	halt
	nop
	.org	0x88
	b	printf
	nop

	.org	0x180				# an exception before the test has its vectors
	li	$t0, DONE
	li	$t1, 2
	sw	$t1, 0($t0)
1:	b	1b
	nop

start:	mtc0	$zero, $13
#if MODEL == 2
	li	$t0, 0xbff00000
	li	$t1, 0x400			# 32 MB banks
	sw	$t1, 0($t0)
#elif MODEL == 3
	li	$t0, 0xac800000
	li	$t1, 0x2000			# 16 MB banks
	sw	$t1, 0($t0)
#endif
	la	$t0, 1f				# run cached
	li	$t1, 0x20000000
	subu	$t0, $t0, $t1
	jr	$t0
	nop
1:	la	$t0, image
	la	$t1, image_end
	li	$t2, LOAD | 0x20000000
2:	lw	$t3, 0($t0)
	addiu	$t0, 4
	sw	$t3, 0($t2)
	bne	$t0, $t1, 2b
	addiu	$t2, 4

	li	$a0, 2
	la	$a1, argv
#if MODEL == 1
	move	$a2, $zero
	move	$a3, $zero
#else
	li	$a2, 0x30464354
	la	$a3, calls
#endif
	li	$t0, LOAD
	jr	$t0
	nop

printf:	li	$t0, PUTC			# only ever "%s"
1:	lbu	$t1, 0($a1)
	addiu	$a1, 1
	beqz	$t1, 2f
	nop
	b	1b
	sw	$t1, 0($t0)
2:	jr	$ra
	nop

getsysid:
	jr	$ra
	lui	$v0, 0x8200 + MODEL

halt:	li	$t0, DONE
	li	$t1, 1
	sw	$t1, 0($t0)
1:	b	1b
	nop

	.balign	4
argv:	.word	arg0, arg1
calls:	.org	calls + 0x30
	.word	printf
	.org	calls + 0x80
	.word	getsysid
	.org	calls + 0x9c
	.word	halt
arg0:	.asciz	"memt"
arg1:	.asciz	ARGS
	.balign	4
image:	.incbin	IMAGE
	.balign	4
image_end:
