#ifndef _JSP_ROTTBL_FORMULA_H
#define _JSP_ROTTBL_FORMULA_H

// Single source of truth for the rotation-table entries, shared by
// lib/jsp_init.c (jsp_init_rottbl) and the host shift unit tests
// (tests/cpc/shift_test_mode*.c) so the production code and its tests cannot
// drift apart.
//
// For shift phase i and source byte val, a sprite byte shifted right by i
// pixels splits across a 16-bit (two-byte) window: the "in-byte" part stays in
// this byte, the "carry" part spills into the next byte to the right.  The
// compositor combines this column's in-byte with the LEFT column's carry:
//
//     out_byte = JSP_ROTTBL_IN( this ) | JSP_ROTTBL_CARRY( left )
//
// The split is mode-dependent (it must be a true 1-pixel-per-step horizontal
// shift in the mode's pixel encoding), so the IN/CARRY macros are selected by
// the active CPC mode guard; ZX / Mode 2 is the default 1bpp-linear form.

#if defined( CPC_MODE0 ) || defined( CPC_MODE0_IMASK )

// ---- Mode 0: 2 px/byte, 4 interleaved planes, single 1-px shift phase -------
// A Mode-0 byte holds 2 pixels (4 bits each).  Pixel 0 (left) occupies the odd
// bit positions {7,5,3,1} (mask 0xAA); pixel 1 (right) the even positions
// {6,4,2,0} (mask 0x55).  A 1-pixel right shift moves pixel 0 -> pixel 1
// (odd bits -> even bits, i.e. >>1) and spills pixel 1 into the next byte's
// pixel 0 (even bits -> odd bits, i.e. <<1).  Only one phase exists (xrot 1;
// xrot 0 is the aligned/no-shift case), so the i argument is unused.
//   in    = (val & 0xAA) >> 1     ; pixel 0 -> pixel 1 within this byte
//   carry = (val & 0x55) << 1     ; pixel 1 -> next byte's pixel 0
// Verified bit-exact against an independent pixel-array shift by
// make cpc-run-test TEST=shift MODE=0.
#define JSP_ROTTBL_IN(val,i)    ( ( (val) & 0xAA ) >> 1 )
#define JSP_ROTTBL_CARRY(val,i) ( ( (val) & 0x55 ) << 1 )

#elif defined( CPC_MODE1 ) || defined( CPC_MODE1_IMASK )

// ---- Mode 1: 4 px/byte, two interleaved nibble-planes ----------------------
// A Mode-1 byte holds 4 pixels (2 bits each).  Pixel p (0 = leftmost) has its
// plane-0 bit at position (7-p) in the high nibble and its plane-1 bit at
// position (3-p) in the low nibble.  A 1-pixel right shift moves every pixel
// one slot right; phase i (1..3) shifts by i pixels.  The (4-i) leftmost
// pixels of each nibble stay in-byte; the i rightmost pixels spill as carry.
//
//   in-byte mask  = the (4-i) high bits of each nibble  = ((0x0F<<i)&0x0F)*0x11
//   carry   mask  = the i      low  bits of each nibble = 0xFF ^ in-byte mask
//                   (not written as 0x0F>>(4-i): the sdcc 4.6.0 of z88dk 2.5 loses
//                   the count of that shift, sdcc bug #4307, and the whole carry
//                   table is 0; jsp #37)
//   in    = (val & in-mask) >> i        ; pixels move i slots right, within byte
//   carry = (val & carry-mask) << (4-i) ; spilled pixels land in the left slots
//
// Closed forms: i=1 in=(v&0xEE)>>1 carry=(v&0x11)<<3; i=2 in=(v&0xCC)>>2
// carry=(v&0x33)<<2; i=3 in=(v&0x88)>>3 carry=(v&0x77)<<1.  Verified bit-exact
// against an independent pixel-array shift by make cpc-run-test TEST=shift MODE=1.
#define JSP_ROTTBL_IN(val,i)    ( ( (val) & ( ( ( 0x0F << (i) ) & 0x0F ) * 0x11 ) ) >> (i) )
#define JSP_ROTTBL_CARRY(val,i) ( ( (val) & ( 0xFF ^ ( ( ( 0x0F << (i) ) & 0x0F ) * 0x11 ) ) ) << ( 4 - (i) ) )

#else

// ---- ZX / Mode 2, and Mode 1 MONO: 1 bpp linear (8 px/byte) ----------------
// MONO (1bpp assets on a Mode-1 screen) shifts the 1bpp bytes themselves
// (phases 1..3) and takes a nibble of the result (lib/cpc/jsp_draw_mono.asm,
// stage C5; checked against the C4 Mode-1-table pipeline by
// tests/cpc/shift_test_mode1_mono.c).
// Written as the 16-bit-window shift (256*val >> i) so the arithmetic is
// visibly a right shift; equals (val >> i) and (val << (8-i))&0xFF.
#define JSP_ROTTBL_IN(val,i)    ( ( ( 256 * (val) ) >> (i) ) / 256 )
#define JSP_ROTTBL_CARRY(val,i) ( ( ( 256 * (val) ) >> (i) ) % 256 )

#endif

// ---------------------------------------------------------------------------
// Implicit-mask LUT (CPC _IMASK modes): graph byte -> derived mask byte.
//
// In an _IMASK sprite, pen 0 is transparent and only the graph bytes are stored;
// the per-pixel mask is derived at composite time from the graph byte via this
// 256-entry table (jsp_imask_tbl, built in lib/jsp_init.c).  A pixel is
// transparent iff ALL its plane bits are 0; the mask sets ALL plane bits of
// every transparent pixel (so `bg & mask` keeps the background there) and clears
// them for opaque pixels.  The composite is then `screen = (bg & mask) | graph`.
//
// Mode-selected, matching the pixel encodings above.  See doc/CPC-IMASK-*.md.
//   M1 (nibble planes 0xF0/0x0F): occupancy per pixel = (g | (g>>4) | (g<<4)),
//      mask = ~occupancy.
//   M0 (odd/even planes 0xAA/0x55): pixel 0 opaque iff (g&0xAA), pixel 1 iff
//      (g&0x55); set the whole plane group of each transparent pixel.
#if defined( CPC_MODE1_IMASK )
#define JSP_IMASK(g)  ( (uint8_t)( ~( (g) | ( (g) << 4 ) | ( (g) >> 4 ) ) ) )
#elif defined( CPC_MODE0_IMASK )
#define JSP_IMASK(g)  ( (uint8_t)( ( ( (g) & 0xAA ) ? 0 : 0xAA ) | \
                                   ( ( (g) & 0x55 ) ? 0 : 0x55 ) ) )
#endif

#endif // _JSP_ROTTBL_FORMULA_H
