#!/usr/bin/env perl
#
# cpc-stress-layouts.pl - the link layouts of `make cpc-stress-layouts`.
#
# The CPC port of tools/zx-stress-layouts.pl (same algorithm, same output; only
# the table of swept entries below is the CPC library's).  The CPC stress
# scenario (tests/cpc/test_cpc_stress.c) lays out by hand, across page
# boundaries, the data it hands to the library.  Where the library's own data
# falls is up to the linker: in one build its tables may all sit inside a page,
# and code that steps a pointer into one of them with an 8-bit increment, or
# drops the carry of an index, then passes.  `make cpc-stress-layouts` links the
# same objects again at other origins (-pragma-define:CRT_ORG_CODE), which moves
# every one of those objects by the same number of bytes, and runs the scenario
# once per origin (tools/cpc-stress.sh -l).  This script works out the origins
# from the map of the normal build.
#
# An object is a label of a library source (lib/...) in a data or bss section;
# it extends up to the next label of the map (the last one: to the end of its
# section, __<section>_tail).  For every object of two bytes or
# more there is one layout per byte offset k = 1 .. K, in which the object lies
# across a page boundary after its first k bytes:
#   - a table listed in %sweep: K = the size of one entry, so the boundary
#     falls inside its first entry at every offset, then between its first two
#     (jsp_frame_sprites: two entries, so it falls inside the second one too);
#   - any other object: K = its extent - 1 (every offset inside it), 16 at most.
# A layout that serves several objects is run once.
#
# When a table is added to the library or the size of its entries changes, add
# or update its line in %sweep; without one it is swept as "any other object",
# which is right for a variable or a buffer and partial for a table whose
# entries are longer than 16 bytes.  Not covered: data kept in a code section
# (the map cannot tell it from code) and self-modified operands.
#
# Usage
#   cpc-stress-layouts.pl MAP               one line per layout:
#                                            <shift> <origin> <object>+<k> ...
#                                          (origin = the origin of MAP + shift)
#   cpc-stress-layouts.pl MAP SHIFT...      the same, for those shifts only ("-":
#                                          nothing lies across a boundary there)
#   cpc-stress-layouts.pl --check MAP <object>+<k> ...
#                                          exit 1 unless, in MAP (the map of a
#                                          layout), every <object>+<k> is the
#                                          first byte of a page
#
# z88dk map format, one symbol per line:
#   <name> = $<hex> ; <type>, <scope>, <def>, <module>, <section>, <source>:<line>
#
# Project convention: core Perl 5, no CPAN.

use strict;
use warnings;

# the tables of the library: bytes per entry
my %sweep = (
    _jsp_frame_sprites   => 32, # two entries: the boundary inside entry 1 too (a list scan
                                # past entry 0 steps the fields of a later entry)
    _jsp_sprite_registry => 2,
    _jsp_tile_table      => 2,
    cc_scratch           => 32, # the compositing buffer, COLBYTES * 8 bytes: every offset inside it
    mr_rowptr            => 1,  # a word; the map shows it longer (the next module starts with unlabelled padding)
    rd_chg               => 26, # the row list's change map, one byte per row 0 .. 25: every offset inside it
);
my $MAX_SWEEP = 16;

# returns the origin and { object => address, extent } of a map
sub read_map {
    my ( $file ) = @_;
    open( my $fh, '<', $file ) or die "$0: $file: $!\n";
    my ( $org, @labels, @objects, %tail );
    while ( <$fh> ) {
        my ( $name, $hex, $rest ) = /^(\S+)\s*=\s*\$([0-9A-Fa-f]+)\s*;\s*(.*?)\s*$/ or next;
        my ( $type, undef, undef, $module, $section, $src ) = split /\s*,\s*/, $rest, 6;
        $org = hex( $hex ) if $name eq 'CRT_ORG_CODE';
        $tail{ $1 } = hex( $hex ) if $name =~ /^__(\w+)_tail$/;
        next unless defined( $type ) && $type eq 'addr';
        push @labels, hex( $hex );
        push @objects, { name => $name, module => $module, addr => hex( $hex ), section => $section }
            if defined( $src ) && $src =~ m{^lib/} && $section !~ /^code/i;
    }
    close( $fh );
    defined( $org ) or die "$0: $file: no CRT_ORG_CODE\n";
    @objects or die "$0: $file: no library data object (is it the map of a stress build?)\n";

    @labels = sort { $a <=> $b } @labels;
    my ( %count, %obj );
    $count{ $_->{name} }++ for @objects;
    for my $o ( @objects ) {
        my ( $next ) = grep { $_ > $o->{addr} } @labels;
        # the last object (no label follows it) ends where its section does
        $next //= $tail{ $o->{section} };
        # a local label of the same name in two modules: tell them apart
        my $key = $count{ $o->{name} } > 1 ? "$o->{name}\@$o->{module}" : $o->{name};
        $obj{ $key } = { name => $o->{name}, addr => $o->{addr},
                         extent => defined( $next ) ? $next - $o->{addr} : 1 };
    }
    return ( $org, \%obj );
}

if ( @ARGV && $ARGV[0] eq '--check' ) {
    shift @ARGV;
    my $map = shift @ARGV or die "usage: $0 --check MAP <object>+<k> ...\n";
    my ( undef, $obj ) = read_map( $map );
    my $bad = 0;
    for my $what ( grep { $_ ne '-' } @ARGV ) {
        my ( $key, $k ) = $what =~ /^(.+)\+(\d+)$/ or die "$0: bad argument '$what'\n";
        if ( !$obj->{ $key } ) {
            warn "$0: $map: no library data object $key\n";
            $bad = 1;
        } elsif ( ( $obj->{ $key }{addr} + $k ) & 0xFF ) {
            warn sprintf( "%s: %s: %s+%d is at \$%04X, not at a page boundary (does %s not move with the origin?)\n",
                          $0, $map, $key, $k, $obj->{ $key }{addr} + $k, $key );
            $bad = 1;
        }
    }
    exit $bad;
}

my $map = shift @ARGV or die "usage: $0 MAP [SHIFT...] | --check MAP <object>+<k> ...\n";
my ( $org, $obj ) = read_map( $map );

# shift => the <object>+<k> it puts on a page boundary
my %layout;
for my $key ( sort { $obj->{ $a }{addr} <=> $obj->{ $b }{addr} } keys %$obj ) {
    my $o    = $obj->{ $key };
    my $last = $sweep{ $o->{name} } // $MAX_SWEEP;
    $last = $o->{extent} - 1 if $last > $o->{extent} - 1;
    push @{ $layout{ -( $o->{addr} + $_ ) & 0xFF } }, "$key+$_" for 1 .. $last;
}

my @shifts = @ARGV ? @ARGV : sort { $a <=> $b } keys %layout;
for my $s ( @shifts ) {
    $s =~ /^\d+$/ && $s < 256 or die "$0: shift '$s': a number from 0 to 255 is expected\n";
    printf "%d %d %s\n", $s, $org + $s, join( ' ', @{ $layout{ $s + 0 } // [ '-' ] } );
}
