// Main's CD module (support/dec) for tb_scsi: its files and its HPS bus.
//   cdm_mount: a disc by its path, "" ejects; the size the core is told
//   cdm_put, cdm_get: a byte of the block; cdm_request: 1 read, 2 write
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#include "user_io.h"
#include "file_io.h"
#include "spi.h"
#include "support/chd/mister_chd.h"
#include "support/dec/dec_cd.h"

static uint8_t  block[16384];
static fileTYPE image;
static int      n_words;

fileTYPE::fileTYPE() { memset((void *)this, 0, sizeof(*this)); }
fileTYPE::~fileTYPE() {}
int FileOpen(fileTYPE *f, const char *name, char)
{
	if (!(f->filp = fopen(name, "r"))) return 0;
	fseeko(f->filp, 0, SEEK_END);
	f->size = ftello(f->filp);
	rewind(f->filp);
	return 1;
}
int FileClose(fileTYPE *f) { if (f->filp) fclose(f->filp); f->filp = 0; return 1; }
int FileExists(const char *name, int) { return !access(name, F_OK); }
int FileSeek(fileTYPE *f, __off64_t o, int w) { return f->filp && !fseeko(f->filp, o, w); }
int FileReadAdv(fileTYPE *f, void *p, int n, int) { return fread(p, 1, n, f->filp); }
int FileLoad(const char *name, void *p, int n)
{
	FILE *h = fopen(name, "r");
	if (!h) return 0;
	int r = fread(p, 1, n, h);
	fclose(h);
	return r;
}
chd_error mister_load_chd(const char *, toc_t *) { return CHDERR_FILE_NOT_FOUND; }
chd_error mister_chd_read_sector(chd_file *, int, uint32_t, uint32_t, int, uint8_t *, uint8_t *, int *) { return CHDERR_READ_ERROR; }
extern "C" void chd_close(chd_file *) {}

int  user_io_get_width() { return 1; }
void diskled_on() {}
void EnableIO() {}
void DisableIO() {}
uint16_t fpga_spi(uint16_t) { return 0; }
void spi_block_read(uint8_t *a, int, int n) { memcpy(a, block, n); n_words = n; }
void spi_block_write(const uint8_t *a, int, int n) { memcpy(block, a, n); n_words = n; }

extern "C" int cdm_mount(const char *path)
{
	FileClose(&image);
	dec_cd_close();
	image.size = 0;
	if (!*path || !FileOpen(&image, path, 0) || !dec_cd_mount(path, &image)) return 0;
	return image.size;
}
extern "C" void cdm_put(int i, int v) { block[i] = v; }
extern "C" int  cdm_get(int i) { return block[i]; }
extern "C" void cdm_request(int op, int lba, int sz)
{
	n_words = 0;
	if (dec_cd_service(op, (uint32_t)lba, sz, 0)) return;
	// Main's own code reads the image
	memset(block, 0, sz);
	FileSeek(&image, (__off64_t)lba * 512, SEEK_SET);
	if (op == 1 && FileReadAdv(&image, block, sz, 0) < 0) return;
}
