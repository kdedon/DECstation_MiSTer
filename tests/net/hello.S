// Network boot test image: loaded by the KN02-BA ROM ("boot 3/tftp" or "boot 3/mop"), it
// prints through the ROM's callback vector and stays in a loop. The ROM
// starts it with a2 = the REX magic and a3 = the callback vector, whose
// entry 0x30 is printf.
	.set	noreorder
	.text
	.globl	_start
_start:
	lui	$t0, 0x3046
	ori	$t0, $t0, 0x4354		// "TCF0"
	bne	$a2, $t0, 1f
	move	$s0, $a3
	lw	$t9, 0x30($s0)
	lui	$a0, %hi(msg)
	jalr	$t9
	addiu	$a0, $a0, %lo(msg)
	lw	$t9, 0x30($s0)
	lui	$a0, %hi(msg2)
	addiu	$a0, $a0, %lo(msg2)
	jalr	$t9
	move	$a1, $sp
1:	b	1b
	nop

msg:	.asciz	"\nhello from the network\n"
msg2:	.asciz	"loaded by the ROM, sp %x\n"
