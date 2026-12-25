# Runs a statically linked user program (pages preloaded by the bench) in
# user mode: TLB entries from page_tab, the stack the bench prepared, and a
# system-call handler that returns 0 (write: its length; getpagesize: 4096).
# Any other exception fails the test.
#include "r3k_test.inc"
	.text
	.globl	test_main
test_main:
	la	$t0, page_tab
	li	$t1, 0
1:	lw	$t2, 0($t0)		# EntryHi; 0 ends the table
	lw	$t3, 4($t0)		# EntryLo
	beqz	$t2, 2f
	sll	$t4, $t1, 8
	mtc0	$t4, $0
	mtc0	$t2, $10
	mtc0	$t3, $2
	nop
	tlbwi
	addiu	$t0, $t0, 8
	b	1b
	addiu	$t1, $t1, 1
2:	mtc0	$zero, $10
	lui	$t9, %hi(EXC_HOOK)
	la	$t0, sys_entry
	sw	$t0, %lo(EXC_HOOK)($t9)
	la	$t0, user_sp
	lw	$sp, 0($t0)
	lw	$t1, 4($t0)		# entry
	li	$t0, SR_BEV | SR_CU1 | SR_KUp
	mtc0	$t0, $12
	nop
	jr	$t1
	rfe

sys_entry:
	mfc0	$k0, $13
	li	$k1, 8 << 2
	andi	$k0, $k0, 0x7c
	bne	$k0, $k1, 9f
	mfc0	$k0, $14
	li	$k1, 4			# write
	beq	$v0, $k1, 3f
	li	$k1, 64			# getpagesize
	beq	$v0, $k1, 4f
	nop
	li	$v0, 0
5:	li	$a3, 0
	addiu	$k0, $k0, 4
	jr	$k0
	rfe
3:	b	5b
	move	$v0, $a2
4:	b	5b
	li	$v0, 4096
9:	mfc0	$a1, $13
	mfc0	$a2, $14
	mfc0	$a3, $8
	la	$k0, test_fail
	jr	$k0
	li	$a0, 2

	.globl	page_tab, user_sp
user_sp:
	.word	0, 0			# stack pointer, entry
page_tab:
	.space	8 * 64			# EntryHi, EntryLo per page
