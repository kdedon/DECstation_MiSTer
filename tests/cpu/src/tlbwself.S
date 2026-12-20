# A TLB write from mapped code that moves its own page to another frame.
# The two instructions behind it may come from either frame and are the
# same in both; the refetch after them looks up the page in the cycle the
# write reaches the TLB RAM, and must see the new entry.
#   v0 = 1 from the old frame, 2 from the new one
#include "../r3k_test.inc"

	.equ	ASID,   3 << 6
	.equ	PAGE,   0x00500000
	.equ	FRAMEA, 0x00041000
	.equ	FRAMEB, 0x00042000

	.text
	.globl	test_main
test_main:
	mtc0	$zero, $12
	li	$t0, 0
	li	$t1, 0x80000000		# unique kseg0 VPNs never match
1:	mtc0	$t1, $10
	mtc0	$zero, $2
	sll	$t2, $t0, 8
	mtc0	$t2, $0
	nop
	tlbwi
	addiu	$t0, 1
	addiu	$t1, 0x1000
	sltiu	$t2, $t0, 64
	bnez	$t2, 1b
	nop
	# frame A: tlbwi; nop; nop; li v0,1; jr ra; nop    frame B: li v0,2
	la	$t0, code
	li	$t1, 0xa0000000 + FRAMEA
	li	$t2, 0xa0000000 + FRAMEB
	li	$t3, 6
1:	lw	$t4, 0($t0)
	lw	$t5, 24($t0)
	sw	$t4, 0($t1)
	sw	$t5, 0($t2)
	addiu	$t0, 4
	addiu	$t1, 4
	addiu	$t3, -1
	bnez	$t3, 1b
	addiu	$t2, 4

	li	$s1, 0			# entry index, row 0 then row 7
	li	$s2, 2
2:	li	$t0, PAGE | ASID	# PAGE -> frame A
	mtc0	$t0, $10
	li	$t0, FRAMEA | 0x200
	mtc0	$t0, $2
	sll	$t1, $s1, 8
	mtc0	$t1, $0
	nop
	tlbwi
	li	$t0, FRAMEB | 0x200	# the write made from the page: PAGE -> frame B
	mtc0	$t0, $2
	li	$v0, 0
	li	$t0, PAGE
	jalr	$t0
	nop
	CHECK	$v0, 2, 1
	mfc0	$t1, $12		# one entry for the page: SR.TS clear
	li	$t2, 1 << 21
	and	$t1, $t1, $t2
	CHECK	$t1, 0, 2
	sll	$t1, $s1, 12		# entry back to its kseg0 VPN
	li	$t0, 0x80000000
	or	$t0, $t0, $t1
	mtc0	$t0, $10
	mtc0	$zero, $2
	sll	$t1, $s1, 8
	mtc0	$t1, $0
	nop
	tlbwi
	addiu	$s2, -1
	bnez	$s2, 2b
	li	$s1, 63
	PASS

code:	tlbwi
	nop
	nop
	li	$v0, 1
	jr	$ra
	nop
	nop
	nop
	nop
	li	$v0, 2
	jr	$ra
	nop
