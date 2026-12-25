/* Stand-in for the UnixBench harness: the loop ends after ub_limit runs. */
typedef struct { int error; unsigned long runs; } ub_sample;
extern unsigned long ub_limit;
#define ub_stop (Run_Index > ub_limit)
void ub_mark();
#define ub_timed_begin(sec) ub_mark()
#define ub_timed_end(s, n) ub_mark()
