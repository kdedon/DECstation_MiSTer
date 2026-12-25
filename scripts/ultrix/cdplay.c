/* cdplay: CD audio on Ultrix through the rz driver's ioctls. cc -o cdplay cdplay.c
 * cdplay toc | play t1 [t2] | msf m s f m s f | pause | resume | stop
 *        | st [n] (status n times, a second apart) | vol l r (0-255) | pbs
 * Device /dev/rrz4c, or $CDROM, opened read-write (else read-only): rz
 * refuses vol and stop (EROFS) on a read-only open. */
#include <stdio.h>
#include <sys/types.h>
#include <sys/ioctl.h>
#include <sys/file.h>
#include <sys/cdrom.h>
#define STOP _IO('p', 15)
int f;
x(r, w) char *w; { if (r < 0) { perror(w); exit(1); } }
main(c, v) char **v; {
	char *d = (char *)getenv("CDROM"); int i, n;
	struct cd_toc_header h; struct cd_toc t; u_char b[4 + 101 * 8];
	struct cd_play_audio_ti ti; struct cd_play_audio_msf ms;
	struct cd_sub_channel s; struct cd_subc_information si;
	struct cd_playback pb; struct cd_playback_control pc; struct cd_playback_status ps;
	if (c < 2) { printf("toc|play t1 [t2]|msf m s f m s f|pause|resume|stop|st [n]|vol l r|pbs\n"); exit(2); }
	if (!d) d = "/dev/rrz4c";
	if ((f = open(d, O_RDWR)) < 0) f = open(d, O_RDONLY); x(f, "open");
	if (!strcmp(v[1], "toc")) {
		x(ioctl(f, CDROM_TOC_HEADER, &h), "toc");
		n = h.th_ending_track - h.th_starting_track + 2;
		/* the drive's READ TOC data as is: the 4-byte header, then 8 per
		 * entry (ADR/control, track, MSF at 5-7) */
		t.toc_address_format = CDROM_MSF_FORMAT; t.toc_starting_track = 0;
		t.toc_alloc_length = 4 + n * 8; t.toc_buffer = (caddr_t)b;
		x(ioctl(f, CDROM_TOC_ENTRYS, &t), "entries");
		for (i = 0; i < n; i++) {
			u_char *p = b + 4 + i * 8;
			printf("%3d %02d:%02d:%02d %s\n", p[2], p[5], p[6], p[7], p[1] & 4 ? "data" : "audio");
		}
	} else if (!strcmp(v[1], "play")) {
		ti.ti_starting_track = atoi(v[2]); ti.ti_starting_index = 1;
		ti.ti_ending_track = c > 3 ? atoi(v[3]) : atoi(v[2]); ti.ti_ending_index = 1;
		x(ioctl(f, CDROM_PLAY_AUDIO_TI, &ti), "play");
	} else if (!strcmp(v[1], "msf")) {
		ms.msf_starting_M_unit = atoi(v[2]); ms.msf_starting_S_unit = atoi(v[3]);
		ms.msf_starting_F_unit = atoi(v[4]); ms.msf_ending_M_unit = atoi(v[5]);
		ms.msf_ending_S_unit = atoi(v[6]); ms.msf_ending_F_unit = atoi(v[7]);
		x(ioctl(f, CDROM_PLAY_AUDIO_MSF, &ms), "msf");
	} else if (!strcmp(v[1], "pause")) x(ioctl(f, CDROM_PAUSE_PLAY, 0), "pause");
	else if (!strcmp(v[1], "resume")) x(ioctl(f, CDROM_RESUME_PLAY, 0), "resume");
	else if (!strcmp(v[1], "stop")) x(ioctl(f, STOP, 0), "stop");
	else if (!strcmp(v[1], "st")) {
		for (n = c > 2 ? atoi(v[2]) : 1; n > 0; n--) {
			s.sch_address_format = CDROM_MSF_FORMAT; s.sch_data_format = CDROM_CURRENT_POSITION;
			s.sch_track_number = 0; s.sch_alloc_length = sizeof(si); s.sch_buffer = (caddr_t)&si;
			x(ioctl(f, CDROM_READ_SUBCHANNEL, &s), "subchannel");
#define P si.sci_data.sci_position_data
			printf("status %x track %d %02d:%02d:%02d rel %02d:%02d:%02d\n",
			    si.sci_header.sh_audio_status, P.scp_track_number,
			    P.scp_absmsf.m_units, P.scp_absmsf.s_units, P.scp_absmsf.f_units,
			    P.scp_relmsf.m_units, P.scp_relmsf.s_units, P.scp_relmsf.f_units);
			if (n > 1) sleep(1);
		}
	} else if (!strcmp(v[1], "vol")) {
		bzero((char *)&pc, sizeof(pc));
		pc.pc_chan0_select = CDROM_CHANNEL_0; pc.pc_chan0_volume = atoi(v[2]);
		pc.pc_chan1_select = CDROM_CHANNEL_1; pc.pc_chan1_volume = atoi(v[3]);
		pb.pb_alloc_length = sizeof(pc); pb.pb_buffer = (caddr_t)&pc;
		x(ioctl(f, CDROM_PLAYBACK_CONTROL, &pb), "vol");
	} else if (!strcmp(v[1], "pbs")) {
		pb.pb_alloc_length = sizeof(ps); pb.pb_buffer = (caddr_t)&ps;
		x(ioctl(f, CDROM_PLAYBACK_STATUS, &pb), "pbs");
		printf("status %x ports %d/%d volumes %d/%d\n", ps.ps_audio_status,
		    ps.ps_chan0_select, ps.ps_chan1_select, ps.ps_chan0_volume, ps.ps_chan1_volume);
	} else { printf("?\n"); exit(2); }
	exit(0);
}
