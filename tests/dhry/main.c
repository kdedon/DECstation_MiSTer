/* Bench driver for Dhrystone 2.1: a warm-up pass, then RUNS runs between
   two MARK writes. */
#include "ubench.h"

#define MARK (*(volatile unsigned *)0xbff0001c)

unsigned long ub_limit;
static char heap[256], *brk = heap;
static unsigned long done;

void *malloc(n) unsigned n; { char *p = brk; brk += (n + 7) & ~7u; return p; }
void free(p) void *p; { }

char *strcpy(d, s) char *d, *s;
{
	char *r = d;
	while ((*d++ = *s++) != 0) ;
	return r;
}

int strcmp(a, b) char *a, *b;
{
	while (*a == *b) { if (*a == 0) return 0; a++; b++; }
	return *(unsigned char *)a - *(unsigned char *)b;
}

void ub_mark() { MARK = 0; }

extern void ub_dhry2reg();
extern int Int_Glob;

int bench()
{
	ub_sample s;
	s.error = 0;
	ub_limit = 20;
	ub_dhry2reg(0, &s);
	brk = heap;
	ub_limit = RUNS;
	ub_dhry2reg(0, &s);
	return s.error || Int_Glob != 5;
}
