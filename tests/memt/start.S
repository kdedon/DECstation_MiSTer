# Entry, exception vectors, cache flush and calls to the ROM.
	.set	noreorder
	.set	noat

	.section .head, "ax"
	.globl	_start, st
_start:	b	1f				# a0-a3 as the ROM or the first copy left them
	nop
	.balign	16
st:	.space	256				# struct state, kept from one copy to the next
1:	mfc0	$t0, $12
	nop
	lui	$sp, %hi(stack_top)
	addiu	$sp, $sp, %lo(stack_top)
	mtc0	$zero, $12			# interrupts off, vectors in memory
	la	$t1, __bss_start
	la	$t2, _end
2:	sw	$zero, 0($t1)
	addiu	$t1, $t1, 4
	bne	$t1, $t2, 2b
	nop
	j	memt_main
	sw	$t0, 16($sp)			# fifth argument

	.text
# Copied to the UTLB and general vectors.
	.globl	vec_code
vec_code:
	lui	$k0, %hi(exc_entry)
	addiu	$k0, $k0, %lo(exc_entry)
	jr	$k0
	nop

# Any exception: note it and return 1 from the last catch().
exc_entry:
	lui	$k1, %hi(exc)
	addiu	$k1, $k1, %lo(exc)
	mfc0	$k0, $13
	nop
	sw	$k0, 0($k1)
	mfc0	$k0, $14
	nop
	sw	$k0, 4($k1)
	mfc0	$k0, $8
	nop
	sw	$k0, 8($k1)
	mtc0	$zero, $12
	la	$a0, jmp
	lw	$s0, 0($a0)
	lw	$s1, 4($a0)
	lw	$s2, 8($a0)
	lw	$s3, 12($a0)
	lw	$s4, 16($a0)
	lw	$s5, 20($a0)
	lw	$s6, 24($a0)
	lw	$s7, 28($a0)
	lw	$fp, 32($a0)
	lw	$sp, 36($a0)
	lw	$ra, 40($a0)
	nop
	jr	$ra
	li	$v0, 1

# int catch(void): 0 now, 1 after an exception.
	.globl	catch
catch:	la	$a0, jmp
	sw	$s0, 0($a0)
	sw	$s1, 4($a0)
	sw	$s2, 8($a0)
	sw	$s3, 12($a0)
	sw	$s4, 16($a0)
	sw	$s5, 20($a0)
	sw	$s6, 24($a0)
	sw	$s7, 28($a0)
	sw	$fp, 32($a0)
	sw	$sp, 36($a0)
	sw	$ra, 40($a0)
	jr	$ra
	move	$v0, $zero

# void flush(unsigned sr, unsigned from, unsigned to): invalidate D-cache
# lines (sr IsC) or, running from kseg1, I-cache lines (IsC | SwC).
	.globl	flush
flush:
	la	$t0, 1f
	lui	$t2, 2				# SwC, as kseg1's bit
	and	$t2, $t2, $a0
	sll	$t2, $t2, 12
	or	$t0, $t0, $t2
	mfc0	$t3, $12
	jr	$t0
	nop
1:	bc0f	1b				# the write buffer first
	nop
	mtc0	$a0, $12
	nop
	nop
	nop
2:	sb	$zero, 0($a1)
	sb	$zero, 4($a1)
	sb	$zero, 8($a1)
	sb	$zero, 12($a1)
	addiu	$a1, $a1, 16
	bne	$a1, $a2, 2b
	nop
	nop
	nop
	mtc0	$t3, $12
	nop
	nop
	nop
	jr	$ra
	nop

# unsigned prom(sr, fn, a0, a1): call the ROM with its own status register.
	.globl	prom
prom:	addiu	$sp, $sp, -32
	sw	$ra, 28($sp)
	sw	$s0, 24($sp)
	sw	$gp, 20($sp)
	move	$t9, $a1
	mtc0	$a0, $12
	move	$a0, $a2
	jalr	$t9
	move	$a1, $a3
	mtc0	$zero, $12
	lw	$gp, 20($sp)
	lw	$s0, 24($sp)
	lw	$ra, 28($sp)
	nop
	jr	$ra
	addiu	$sp, $sp, 32

	.section .tail, "aw"
	.globl	copy2, copy2_end
copy2:
#ifdef COPY2
	.incbin COPY2
#endif
	.balign	4
copy2_end:
	.bss
	.balign	16
	.space	8192
stack_top:
	.space	64
	.globl	jmp, exc
jmp:	.space	44
exc:	.space	12
