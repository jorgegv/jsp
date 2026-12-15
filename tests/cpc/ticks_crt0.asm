;; ticks_crt0.asm - startup for CPC programs run under z88dk-ticks, without a CPC.
;;
;; A `zcc +cpc -crt0=tests/cpc/ticks_crt0.asm` build is an ordinary CPC build of
;; the program and of the library (same target, same clib, same CPC_CFLAGS: the
;; same code as in a .dsk), with this startup instead of the firmware one: no
;; firmware call, no ROM, nothing to load.  The binary (org CRT_ORG_CODE, 0x1200
;; as on the CPC) is loaded into the 64K of z88dk-ticks at its origin and run
;; from `start` until the program reaches `ticks_exit` (-end ticks_exit).
;;
;; What the program sees: 64K of RAM, zeros where the binary is not; the CPC
;; screen at 0xC000 is plain RAM; IN and OUT reach no device, except the port
;; that `z88dk-ticks -iochar <port>` turns into a character output on stdout.
;; Interrupts: none unless z88dk-ticks is given -int; the program installs its
;; own IM 1 routine at 0x0038 if it wants them.
;;
;; Used by `make cpc-bench-profile` (tests/cpc/bench_cpc.c) and `make cpc-stress`
;; (tests/cpc/test_cpc_stress.c).

	MODULE	ticks_crt0

	defc	crt0 = 1
	INCLUDE	"zcc_opt.def"

	EXTERN	_main

	PUBLIC	__Exit
	PUBLIC	l_dcal
	PUBLIC	ticks_exit

	defc	TAR__no_ansifont = 1
	defc	TAR__register_sp = 0xA000	; fallback, below the JSP data block in every mode (CPC_CFLAGS sets the block start)
	defc	TAR__clib_exit_stack_size = 0
	defc	TAR__crt_enable_eidi = 0	; the program decides about interrupts
	defc	CRT_KEY_DEL = 12
	defc	__CPU_CLOCK = 4000000
	INCLUDE	"crt/classic/crt_rules.inc"

IF !DEFINED_CRT_ORG_CODE
	defc	CRT_ORG_CODE = 0x1200
ENDIF
	org	CRT_ORG_CODE

start:
	di
	INCLUDE	"crt/classic/crt_init_sp.inc"
	call	crt0_init
	call	_main
__Exit:
ticks_exit:				; z88dk-ticks -end ticks_exit stops here
	di
	jr	ticks_exit

l_dcal:
	jp	(hl)

;; The clib's firmware interposer needs these two; under z88dk-ticks there is no
;; firmware, so a call to it is a bug of the program: it prints FIRMWARE on the
;; character port (TICKS_IOCHAR) and stops.
	PUBLIC	cpc_enable_fw_exx_set
	PUBLIC	cpc_enable_process_exx_set
	PUBLIC	TICKS_IOCHAR
	defc	TICKS_IOCHAR = 0x23		; z88dk-ticks -iochar 35
cpc_enable_fw_exx_set:
cpc_enable_process_exx_set:
	ld	hl,ticks_fw_msg
	ld	bc,TICKS_IOCHAR
ticks_fw_loop:
	ld	a,(hl)
	or	a
	jr	z,ticks_exit
	out	(c),a
	inc	hl
	jr	ticks_fw_loop
ticks_fw_msg:
	defm	"FIRMWARE CALLED", 10, 0

	INCLUDE	"crt/classic/crt_runtime_selection.inc"
	INCLUDE	"crt/classic/crt_section.inc"
