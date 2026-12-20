# J and JAL in the last word of a 256 MB region: the target's top bits
# come from the delay slot's address. Two mapped pages, 0x0FFFF000 and
# 0x10000000, uncached; a J, then a JAL, at 0x0FFFFFFC goes to 0x10000100.
#include "../r3k_test.inc"
	.text
	.globl	test_main
test_main:
	# physical 0x30000 and 0x31000 through kseg1
	li	$t0, 0xa0030ff0
	sw	$zero, 8($t0)			# 0x0FFFFFF8: nop
	li	$t1, 0x08000040			# 0x0FFFFFFC: j 0x10000100
	sw	$t1, 12($t0)
	li	$t0, 0xa0031000
	sw	$zero, 0($t0)			# 0x10000000: nop (delay slot)
	li	$t1, 0x02e00008			# 0x10000100: jr s7
	sw	$t1, 0x100($t0)
	sw	$zero, 0x104($t0)

	li	$t2, 0x00030000 | 0xb00		# N V G
	mtc0	$t2, $2
	li	$t3, 0x0ffff000
	mtc0	$t3, $10
	mtc0	$zero, $0
	nop
	tlbwi
	li	$t2, 0x00031000 | 0xb00
	mtc0	$t2, $2
	li	$t3, 0x10000000
	mtc0	$t3, $10
	li	$t3, 1 << 8
	mtc0	$t3, $0
	nop
	tlbwi

	# J
	la	$s7, 1f
	li	$t0, 0x0ffffff8
	jr	$t0
	nop
1:	# JAL: ra is the address after its delay slot
	li	$t1, 0x0c000040			# 0x0FFFFFFC: jal 0x10000100
	li	$t0, 0xa0030ffc
	sw	$t1, 0($t0)
	la	$s7, 2f
	li	$t0, 0x0ffffff8
	jr	$t0
	nop
2:	li	$t1, 0x10000004
	bne	$ra, $t1, 9f
	nop
	PASS
9:	FAIL	1
