# Boot ROM for the 3100's write errors (tb_dec5k +rstrom): a write to an
# empty I/O slot sets MEMERR, ERRADR and Int4, polled and then taken as an
# interrupt; CpCond0 is low until the write has left the buffer. Stores the
# pass count at REPORT, or bit 31 and the number of the failed check.
	.set	noreorder
	.set	noat
	.equ	CSR,    0xbe000000
	.equ	ERRADR, 0xb7000000
	.equ	SLOT3,  0xb3000000
	.equ	REPORT, 0xa00ff000
	.equ	MEMERR, 0x400
	.equ	IP4,    0x4000			# Cause and Status bit of Int4
	.equ	BEV,    0x00400000

	.macro	CHECK reg, want, code
	li	$at, \want
	bne	\reg, $at, fail
	li	$v0, \code
	.endm

	# MEMERR and Int4 are both as given
	.macro	ERRSTATE want, code
	lw	$t0, 0($s1)
	nop
	andi	$t0, MEMERR
	CHECK	$t0, MEMERR * \want, \code
	mfc0	$t0, $13
	nop
	andi	$t0, IP4
	CHECK	$t0, IP4 * \want, \code + 1
	.endm

	.text
	.globl	_start
_start:
	b	main
	nop

	.org	0x180				# general exception vector
	mfc0	$k0, $13
	nop
	andi	$k0, 0x7c
	CHECK	$k0, 0, 0x70			# an interrupt
	ERRSTATE 1, 0x72
	sh	$s5, 0($s1)
	ERRSTATE 0, 0x74
	lw	$t0, 0($s2)
	nop
	CHECK	$t0, 0x13000021, 0x76
	li	$s6, 1
	mfc0	$k0, $14
	nop
	jr	$k0
	rfe

main:	li	$t0, BEV
	mtc0	$t0, $12
	mtc0	$zero, $13
	li	$s0, 0				# passes
	li	$s1, CSR
	li	$s2, ERRADR
	li	$s3, SLOT3
	li	$s4, REPORT
	li	$s5, MEMERR
	sh	$s5, 0($s1)
	la	$t0, pass			# run cached
	li	$t1, 0x20000000
	subu	$t0, $t0, $t1
	jr	$t0
	nop

pass:	addiu	$s0, 1
	ERRSTATE 0, 0x10
	sw	$zero, 0x10($s3)
	nop
	nop
	bc0t	early				# still in the buffer
	li	$v0, 0x20
7:	li	$t1, 1000
1:	bc0t	2f
	addiu	$t1, -1
	bnez	$t1, 1b
	li	$v0, 0x22
	b	fail
	nop
2:	bc0f	fail
	li	$v0, 0x23
	ERRSTATE 1, 0x30
	sh	$s5, 0($s1)			# clear with a 1
	ERRSTATE 0, 0x40
	lw	$t0, 0($s2)
	nop
	CHECK	$t0, 0x13000010, 0x50

	li	$s6, 0				# set by the handler
	li	$t0, BEV | IP4 | 1
	mtc0	$t0, $12
	sb	$zero, 0x21($s3)
	li	$t1, 1000
3:	bnez	$s6, 4f
	addiu	$t1, -1
	bnez	$t1, 3b
	li	$v0, 0x60
	b	fail
	nop
4:	li	$t0, BEV
	mtc0	$t0, $12
	b	pass
	sw	$s0, 0($s4)

	# in the first pass the fetches miss, and wait for the write
early:	li	$t0, 1
	beq	$s0, $t0, 7b
	nop
fail:	lui	$t0, 0x8000
	or	$v0, $v0, $t0
	sw	$v0, 0($s4)
5:	b	5b
	nop
