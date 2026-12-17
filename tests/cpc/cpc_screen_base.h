// Screen setup for a test built with another screen base
// (make CPC_SCREEN_BASE=<addr>, as cpc-screenbase-check does): clear that
// screen and point the CRTC at it, so the picture matches the 0xC000 refs.
// The default 0xC000 screen is the firmware's, already clear and displayed.
#if JSP_CPC_SCREEN_BASE != 0xC000
#include <string.h>
static void cpc_screen_base_setup( void ) {
    memset( (void *) JSP_CPC_SCREEN_BASE, 0, 0x4000 );
    __asm
    ld bc,0xbc0c            ; CRTC R12: the 16 KB page of the screen, offset 0
    out (c),c
    ld bc,0xbd00 + ( JSP_CPC_SCREEN_BASE >> 10 )
    out (c),c
    ld bc,0xbc0d            ; CRTC R13: offset 0
    out (c),c
    ld bc,0xbd00
    out (c),c
    __endasm;
}
#else
#define cpc_screen_base_setup()
#endif
