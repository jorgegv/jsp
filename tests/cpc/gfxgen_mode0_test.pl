#!/usr/bin/env perl
#
# gfxgen Mode 0 pen layout unit test (host-side).
#
# Draws an 8x8 PNG whose top line holds pens 1..8 (eight colours, first seen in
# that order, so gfxgen gives them pens 1..8; black = pen 0), runs
# `gfxgen.pl --platform cpc --mode 0 --multicolor -g tile` on it and checks the
# emitted bytes against the Gate Array's Mode 0 layout, worked out by hand:
#
#   pixel 0 pen bits 0,1,2,3 at byte bits 7,3,5,1; pixel 1 at bits 6,2,4,0.
#
#   byte 0: pen 1 | pen 2 = 0x80 | 0x04 = 0x84
#   byte 1: pen 3 | pen 4 = 0x88 | 0x10 = 0x98
#   byte 2: pen 5 | pen 6 = 0xA0 | 0x14 = 0xB4
#   byte 3: pen 7 | pen 8 = 0xA8 | 0x01 = 0xA9
#
# The tile is column-major (4 byte-columns x 8 lines), so these are lines 0 of
# columns 0..3; every other line is pen 0 (0x00).
#
# Usage: gfxgen_mode0_test.pl <scratch dir>

use strict;
use warnings;
use GD;

my $dir = shift // 'build';
my $png = "$dir/gfxgen_mode0_test.png";

my @colours = ( [0,0,255], [0,255,0], [255,255,0], [255,255,255],
                [0,255,255], [255,0,255], [128,128,128], [255,128,0] );
my $img = GD::Image->new( 8, 8, 1 );
$img->filledRectangle( 0, 0, 7, 7, $img->colorAllocate( 0, 0, 0 ) );
$img->setPixel( $_, 0, $img->colorAllocate( @{ $colours[$_] } ) ) for 0 .. 7;
open( my $fh, '>', $png ) or die "cannot write $png: $!\n";
binmode $fh;
print $fh $img->png;
close $fh;

my @got = map { hex } ( `tools/gfxgen.pl --platform cpc -i $png -x 0 -y 0 --width 8 --height 8 -b 000000 --mode 0 --multicolor -s _t -g tile` =~ /^\tdb\t\$([0-9a-f]{2})/mg );
$? == 0 or die "gfxgen.pl failed\n";

my @want = ( 0 ) x 32;
@want[ 0, 8, 16, 24 ] = ( 0x84, 0x98, 0xB4, 0xA9 );

printf "JSP-CPC gfxgen Mode 0 pen layout unit test\n";
my $fails = 0;
if ( @got != @want ) {
    printf "  FAIL: %d bytes emitted, expected %d\n", scalar @got, scalar @want;
    $fails++;
} else {
    foreach my $i ( 0 .. $#want ) {
        next if $got[$i] == $want[$i];
        printf "  FAIL: byte-col %d line %d = %02X, expected %02X\n", $i >> 3, $i & 7, $got[$i], $want[$i];
        $fails++;
    }
}
printf "[1] gfxgen --mode 0 --multicolor pens 1..8 vs Gate Array layout: %d bytes\n", scalar @want;
if ( $fails == 0 ) { print "RESULT: PASS\n"; exit 0; }
print "RESULT: FAIL ($fails mismatches)\n";
exit 1;
