# Boot ROM for the CPU reset test (tb_dec5k +rstrom). Reads back what
# earlier runs left in memory, for the bench to check, then loops: writes
# half of it through the D-cache, checks it uncached and after a refill,
# and stores the pass count, bit 31 set after an error, at REPORT.
	.set	noreorder
	.set	noat
	.equ	BASE,   0x00100000
	.equ	SIZE,   0x200
	.equ	ALIAS,  0x00020000		# same D-cache lines
	.equ	REPORT, 0xa00ff000

	.text
	.globl	_start
_start:
	li	$t0, 0x00400000			# BEV
	mtc0	$t0, $12
	mtc0	$zero, $13
	la	$t0, 1f				# run cached
	li	$t1, 0x20000000
	subu	$t0, $t0, $t1
	jr	$t0
	nop
1:	li	$t0, 0xa0000000 | BASE
	addiu	$t1, $t0, SIZE
2:	lw	$zero, 0($t0)
	addiu	$t0, 4
	bne	$t0, $t1, 2b
	nop
	li	$s0, 0				# passes
	li	$s1, 0				# error flag
	li	$s2, 0x9e3779b9
	mfc0	$s3, $1				# Random: patterns differ between runs
	sll	$s3, 7

pass:	addiu	$s0, 1
	addu	$s3, $s3, $s2
	andi	$t9, $s0, 1			# the half written in this pass
	sll	$t9, 8
	li	$t0, 0x80000000 | BASE
	addu	$t9, $t9, $t0
	addiu	$t8, $t9, SIZE / 2
	move	$t0, $t9
1:	xor	$t2, $t0, $s3
	sw	$t2, 0($t0)
	addiu	$t0, 4
	bne	$t0, $t8, 1b
	nop

	li	$t3, 0x20000000			# uncached
	move	$t0, $t9
2:	addu	$t4, $t0, $t3
	lw	$t2, 0($t4)
	xor	$t4, $t0, $s3
	beq	$t2, $t4, 3f
	addiu	$t0, 4
	lui	$s1, 0x8000
3:	bne	$t0, $t8, 2b
	nop

	li	$t3, ALIAS			# evict, then refill
	move	$t0, $t9
4:	addu	$t4, $t0, $t3
	lw	$zero, 0($t4)
	addiu	$t0, 4
	bne	$t0, $t8, 4b
	nop
	move	$t0, $t9
5:	lw	$t2, 0($t0)
	xor	$t4, $t0, $s3
	beq	$t2, $t4, 6f
	addiu	$t0, 4
	lui	$s1, 0x8000
6:	bne	$t0, $t8, 5b
	nop

	li	$t0, REPORT
	or	$t1, $s0, $s1
	b	pass
	sw	$t1, 0($t0)
