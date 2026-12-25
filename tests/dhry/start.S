#include "r3k_test.inc"
	.text
	.globl	test_main
test_main:
	li	$sp, 0x80100000
	la	$t0, bench
	jalr	$t0
	nop
	bnez	$v0, 1f
	nop
	PASS
1:	la	$t0, test_fail
	jr	$t0
	li	$a0, 1
