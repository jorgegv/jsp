# CPC MONO sprites in pens: from one colour to three

How the sprites of `CPC_MODE1_MONO` get their colours, at the level of the bits and
the instructions. There are three steps, each one on top of the one before:

| Build | Colours of a sprite, besides transparent |
|---|---|
| `CPC_MODE1_MONO` | pen 0 and pen 1 |
| + `JSP_MONO_PENS` | pen 0 and the sprite's own pen: 1, 2 or 3 |
| + `JSP_MONO_SECOND_PEN` | pen 0, the sprite's own pen and a second pen, the same for all the sprites |

The graphics are the same 1bpp bytes in the three. How to turn the options on and
use them is in [CPC-USAGE.md](CPC-USAGE.md) §3; the measured cost, in
[CPC-SPEED-OPTIMIZATION.md](CPC-SPEED-OPTIMIZATION.md), "Coloured MONO sprites" and
"A second pen".

## 1. The Mode 1 screen byte

A byte of a Mode 1 screen has 4 pixels of 2 bits, but the 2 bits of a pixel are not
together: the high nibble has bit 0 of the 4 pens, and the low nibble has bit 1.

```
bit      7   6   5   4   3   2   1   0
pixel    0   1   2   3   0   1   2   3
         bit 0 of pens   bit 1 of pens
```

So a pixel is in pen 1 if only its bit in the high nibble is set, in pen 2 if only
the one in the low nibble is, and in pen 3 if both are.

A byte of a 1bpp graphic is 8 pixels, so it takes two bytes of the screen.

## 2. `CPC_MODE1_MONO`: pens 0 and 1

A line of a MASK2 sprite has two bytes for each 8 pixels: the mask M and the graphic
g. With the byte of the tile below, the result is the usual one, still in 1bpp:

```
v = ( tile & M ) | g
```

and it is expanded as it goes to the screen, the bit 1 of every pen being 0:

```
first byte  = v & 0xF0
second byte = v << 4
```

The kernels are in `lib/cpc/jsp_draw_mono.asm`. If the sprite is not aligned to the
byte, M and g are first shifted, each one by itself, with the rotation tables; a
column outside the sprite has M = 0xFF and g = 0, transparent. The other two steps
do the same, so below M and g are always the shifted ones.

## 3. `JSP_MONO_PENS`: a pen for each sprite

To have pens 2 and 3 the low nibble has to have something. A line of 8 pixels is now
two 1bpp bytes, one for each bit of the pens, called planes:

- P0, the bit 0: set in the pixels in pens 1 and 3.
- P1, the bit 1: set in the pixels in pens 2 and 3.

A tile is always in pen 1: P0 is its byte and P1 is 0. A sprite leaves its pixels
with g = 1 in the planes of its pen, and takes them out of the other one:

```
P0 = ( P0 & M ) | g    then ^ g if the pen is 2
P1 = ( P1 & M ) | g    then ^ g if the pen is 1
```

and the screen bytes take a nibble of each plane:

```
first byte  = ( P0 & 0xF0 ) | ( P1 >> 4 )
second byte = ( P0 << 4 )   | ( P1 & 0x0F )
```

The pen is the low 2 bits of the sprite's `color`; 0 counts as 1. The kernels of
`lib/cpc/jsp_draw_mono.asm` are replaced by those of `lib/cpc/jsp_mono_pens.inc`.
With only one sprite over the tile, P1 is just g or 0, and the pen is one instruction
of the kernel, patched before it runs: `NOP` for pen 3, `XOR L` for pen 2 and
`LD L,B` (B = 0) for pen 1.

## 4. `JSP_MONO_SECOND_PEN`: one more pen in the same bytes

### 4.1 The free combination

M and g are 2 bits for each pixel, so there are 4 combinations, but the two steps
above only have 3 results: in `( tile & M ) | g` the mask does not matter if g is 1.
The option gives a meaning of its own to the one that was repeated:

| M | g | Without the option | With it |
|---|---|---|---|
| 1 | 0 | transparent | transparent |
| 0 | 0 | pen 0 | pen 0 |
| 0 | 1 | the sprite's pen | the sprite's pen |
| 1 | 1 | the sprite's pen | **the second pen** |

The sprite takes the same memory, and the rotation does not change: M and g are
shifted as before, and each pixel keeps its two bits.

The second pen is the variable `jsp_mono_second_pen`, 0 to 3, one for all the
sprites. It is 1 at the start.

A LOAD1 sprite has no mask, so it has no second pen.

### 4.2 The rule for a plane

Take one of the planes, and call A the bit of the sprite's pen in that plane and B
the bit of the second pen. The plane P must end like this:

| M | g | P |
|---|---|---|
| 1 | 0 | as it was |
| 0 | 0 | 0 |
| 0 | 1 | A |
| 1 | 1 | B |

It takes three operations. The first one is always `P = P | g`. The other two depend
on A and B:

| A | B | Then | Instructions |
|---|---|---|---|
| 1 | 1 | `& M`, `\| g` | `AND C`, `OR L` |
| 1 | 0 | `& M`, `^ g` | `AND C`, `XOR L` |
| 0 | 1 | `& M` | `NOP`, `AND C` |
| 0 | 0 | `^ g`, `& M` | `XOR L`, `AND C` |

with P in A (the register), M in C and g in L.

For example, with A = 1 and B = 0: a pixel with g = 1 is 1 after the `OR`. If M is 0,
the `AND` makes it 0 and the `XOR` makes it 1, which is A. If M is 1, the `AND`
leaves it as 1 and the `XOR` makes it 0, which is B. A pixel with g = 0 only sees the
`AND`, so it is the tile's or 0, by its mask.

If only one sprite covers the tile, P1 is 0 before it, so `P1 | g` is g: the kernel
starts from g and saves the `OR`.

### 4.3 The kernels are patched

The two instructions are always 2 bytes, for any A and B. So each kernel has 2 free
bytes in the code of each plane, and the pair is written there before it runs. There
is no test in the loop, and the time does not depend on the pens. The line of a
kernel is:

```
	(M, shifted)
	ld c,a			; C = M
	(g, shifted)
	ld l,a			; L = g
	defb 0, 0		; patched: plane 1, from P1 = g
	ld b,a			; B = P1
	(the byte of the tile)
	or l
	defb 0, 0		; patched: plane 0
	ld c,a			; C = P0
	(the two bytes to the screen)
```

- `mp_pens` puts the two pens together in a byte: the sprite's in bits 1-0 and the
  second one in bits 3-2.
- `mp_ops` gives the pair of each plane for that byte, from the table `mp_optab`. The
  index is A + 4 * B, and the four pairs overlap, so the table takes 7 bytes:

```
	0      1      2      3      4      5      6
	XOR L  AND C  XOR L  NOP    NOP    AND C  OR L
	0: XOR L, AND C    1: AND C, XOR L    4: NOP, AND C    5: AND C, OR L
```

- The kernels that draw straight to the screen keep the byte of the pens they have
  (`mp_last`, and `lo_pens` in `jsp_lone.asm`), and are patched again only if the next
  sprite has other pens. Those that composite several sprites are patched for each one.

The same rule is in the three places that draw a MONO sprite:

| Case | Where | How |
|---|---|---|
| A cell with one sprite | `MP_KERNEL`, `jsp_mono_pens.inc` | straight to the screen; 4 kernels: rotated or not, even or odd nibble |
| A cell with several sprites | `mp_sprite`, `jsp_mono_pens.inc` | the 8 lines of P0 and the 8 of P1 are in `mp_p0`, 16 bytes. The tile, then each sprite in its order, then to the screen |
| `JSP_LONE_SPRITES` | `LO_KERNEL` and `lg_ops`, `jsp_lone.asm` | a lone sprite, straight to the screen in strips; those that touch each other, in a buffer with both planes |

Where several sprites are composited, P1 is not 0 before each one, so there the `OR`
is in both planes. The sprites on top cover those below: a pixel in pen 0, in the
sprite's pen or in the second one replaces both bits.

### 4.4 An example

A sprite in pen 2, with the second pen 1, over a tile of 0x00. In plane 0, A = 0 and
B = 1: `NOP`, `AND C`. In plane 1, A = 1 and B = 0: `AND C`, `XOR L`.

```
M  = 1 1 1 0 0 0 1 1   0xE3
g  = 0 0 1 1 0 1 1 0   0x36

P0 = ( 0x00 | 0x36 ) & 0xE3 = 0x22
P1 = ( 0x36 & 0xE3 ) ^ 0x36 = 0x14

pens = 0 0 1 2 0 2 1 0

first byte  = ( 0x22 & 0xF0 ) | ( 0x14 >> 4 )   = 0x21
second byte = ( 0x22 << 4 )   | ( 0x14 & 0x0F ) = 0x24
```

`CPC_MODE1_MONO` alone draws 0x30, 0x60 with the same bytes: pens 0 0 1 1 0 1 1 0.

## 5. Changing the pens

`jsp_sprite_set_color()` and `jsp_mono_second_pen` only change what the next drawing
of each sprite does: nothing on the screen changes until then. To see a change at
once, call `jsp_move_sprite()` for every active sprite with the place where it is, and
then `jsp_redraw()`.

This allows a trick for a game that changes the inks of the pens and wants its
sprites to keep their colours. If pens 1 and 2 exchange their inks, so that the tiles
change colour, exchange them in the sprites as well: a sprite in pen 2 with the second
pen 1 goes to pen 1 with the second pen 2. The screen has wrong colours from the change
of the inks to the end of the redraw, so give both pens the same ink meanwhile.

## 6. The limits

- `JSP_MONO_SECOND_PEN` needs `JSP_MONO_PENS`, and this one needs `CPC_MODE1_MONO`: it
  is an error at build time without them.
- Only for MASK2 sprites. LOAD1 sprites work, in their own pen.
- One second pen at a time. A game can change it between two redraws, but a sprite
  that is drawn again later takes the new one.
- The tiles are always in pen 1 on pen 0.
- Art with M = 1 and g = 1 in some pixels, which nothing told from M = 0 and g = 1
  before, changes colour. Look for such pixels before you turn the option on.

## 7. The checks

`make cpc-pens-check SECOND=1`, with `LONE=1` too, compares every pixel of random
scenes with a model in Python (`tools/cpc-oracle/pens.py`), which has the table of
4.1 and none of the operations of 4.2. `PENS_OPTS=--mutants` plants bugs in the
library to see that they are caught.
